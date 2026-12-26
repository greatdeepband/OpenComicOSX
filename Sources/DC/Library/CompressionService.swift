import AppKit
import Foundation

/// What the user is asked before comics are rewritten.
struct CompressionRequest: Identifiable {
    let id = UUID()
    let urls: [URL]
    /// Comics in other formats, which stay as they are.
    let others: Int
}

/// Compresses comics one after another in the background, while the library stays usable.
@MainActor
final class CompressionService: ObservableObject {
    struct Estimate: Equatable {
        var before = 0, after = 0
        /// How long the real thing would take, going by the sample.
        var seconds = 0.0
        var saves: Bool { Double(after) < Double(before) * CBZCompressor.worthwhile }
    }

    struct Progress: Equatable {
        var done = 0, total = 0
        var current: URL?
        /// Share of the current comic.
        var fraction = 0.0
        var saved = 0
        var started = Date()
        var overall: Double { total == 0 ? 0 : (Double(done) + fraction) / Double(total) }

        /// "about 12 minutes left", once there is something to go by.
        var remaining: String? {
            let spent = Date().timeIntervalSince(started)
            guard spent > 8, overall > 0.01 else { return nil }
            let left = Duration.seconds(spent / overall * (1 - overall))
            return left.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide, maximumUnitCount: 1))
        }
    }

    struct Summary: Equatable {
        var compressed = 0, compact = 0, before = 0, after = 0
        var failures: [String] = []
        var wasStopped = false
        var saved: Int { before - after }

        var message: String {
            var text: String
            if compressed > 0 {
                text = "Compressed \(LibraryViewModel.count(compressed)) and saved \(Self.bytes(saved))"
            } else {
                text = wasStopped ? "Compression stopped" : failures.isEmpty ? "Already compact, nothing was changed" : "Nothing was compressed"
            }
            if compressed > 0, compact > 0 { text += ". \(compact.formatted()) were already compact" }
            return text
        }

        static func bytes(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
    }

    @Published private(set) var progress: Progress?
    private var task: Task<Void, Never>?

    init() {
        // Quitting in the middle leaves no half-written copy behind; the comic itself is untouched until its copy is complete.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stop()
                if let url = self?.progress?.current { try? FileManager.default.removeItem(at: CBZCompressor.partFile(url)) }
            }
        }
    }

    /// Judges a set of comics by a few pages out of up to `sample` of them, spread evenly.
    nonisolated static func estimate(_ urls: [URL], sample: Int = 24) async -> Estimate {
        let sizes = urls.map(CBZCompressor.size), total = sizes.reduce(0, +)
        let picks = urls.count <= sample ? Array(urls.indices) : (0..<sample).map { urls.count * (2 * $0 + 1) / (2 * sample) }
        let pages = urls.count == 1 ? 6 : 3
        var before = 0.0, after = 0.0, tried = 0
        let start = Date()
        await withTaskGroup(of: (Int, CBZCompressor.Sample?).self) { group in
            var waiting = picks.makeIterator()
            for _ in 0..<max(2, ProcessInfo.processInfo.activeProcessorCount / 2) {
                if let i = waiting.next() { group.addTask { (i, CBZCompressor.sample(urls[i], pages: pages)) } }
            }
            for await (i, sample) in group {
                if let sample {
                    tried += sample.before
                    before += Double(sizes[i])
                    after += Double(sizes[i]) * (sample.isWorthwhile ? sample.share : 1)
                }
                if !Task.isCancelled, let next = waiting.next() { group.addTask { (next, CBZCompressor.sample(urls[next], pages: pages)) } }
            }
        }
        guard before > 0, tried > 0 else { return Estimate(before: total, after: total) }
        return Estimate(before: total, after: Int(Double(total) * after / before), seconds: Date().timeIntervalSince(start) * Double(total) / Double(tried))
    }

    /// - Parameters:
    ///   - changed: called for each comic that was rewritten.
    ///   - finished: called once at the end, also after `stop`.
    func run(_ urls: [URL], changed: @escaping @MainActor (URL) -> Void, finished: @escaping @MainActor (Summary) -> Void) {
        guard task == nil, !urls.isEmpty else { return }
        progress = Progress(total: urls.count)
        // Not at background priority: on Apple silicon that means the slow cores only, and hours for a large library.
        task = Task.detached(priority: .medium) { [weak self] in
            var summary = Summary()
            for (i, url) in urls.enumerated() {
                if Task.isCancelled { summary.wasStopped = true; break }
                let saved = summary.saved
                await self?.update { $0.done = i; $0.current = url; $0.fraction = 0; $0.saved = saved }
                do {
                    // A quick look at three pages saves rewriting a comic for nothing.
                    guard FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileNoSuchFile) }
                    if CBZCompressor.sample(url)?.isWorthwhile == false { summary.compact += 1; continue }
                    let outcome = try CBZCompressor.compress(url, progress: { done, all in
                        Task { @MainActor [weak self] in self?.progress?.fraction = Double(done) / Double(max(all, 1)) }
                    })
                    switch outcome {
                    case .alreadyCompact: summary.compact += 1
                    case .compressed(let b, let a):
                        summary.compressed += 1
                        summary.before += b
                        summary.after += a
                        await changed(url)
                    }
                } catch is CancellationError {
                    summary.wasStopped = true
                    break
                } catch CBZCompressor.Failure.noSpace {
                    summary.wasStopped = true
                    summary.failures = [CBZCompressor.Failure.noSpace.localizedDescription]
                    break
                } catch {
                    summary.failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            let result = summary
            await self?.end()
            await finished(result)
        }
    }

    func stop() { task?.cancel() }

    private func update(_ change: (inout Progress) -> Void) { if progress != nil { change(&progress!) } }
    private func end() { progress = nil; task = nil }
}
