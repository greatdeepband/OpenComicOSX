import AppKit
import Foundation

/// Serves cover pictures to the library.
///
/// Memory first (limited by bytes), then the covers folder, then the comic
/// itself. What is on screen goes first, latest request first, and a request is
/// dropped when its card scrolls away. The rest of the library is filled in
/// afterwards at low priority.
final class CoverStore: @unchecked Sendable {
    static let shared = CoverStore()

    typealias Completion = @MainActor (CGImage?) -> Void

    /// The space a cover has to fit, in pixels. Covers are decoded at exactly this
    /// size, so they are drawn one to one and stay sharp on ordinary displays too.
    struct Box: Hashable {
        let width, height: Int
        init(_ size: CGSize, scale: CGFloat) {
            width = Int((size.width * scale).rounded())
            height = Int((size.height * scale).rounded())
        }
        func fits(_ image: CGImage) -> Bool {
            image.width <= width + 1 && image.height <= height + 1 && (abs(image.width - width) <= 1 || abs(image.height - height) <= 1)
        }
    }

    private struct Waiter { let ticket: Int, done: Completion }
    private struct Key: Hashable { let url: URL, box: Box }

    private let folder: URL
    private let lock = NSLock()
    private var memory = ByteLimitedCache<URL>(limit: 120 << 20)
    private var waiting: [Key: [Waiter]] = [:]
    private var tickets: [Int: Key] = [:]
    private var nextTicket = 1
    /// Stacks: the newest request is served first.
    private var toRead: [Key] = [], toMake: [Key] = []
    private var toFill: [URL] = []
    private var reading = 0, making = 0, filling = 0
    private var failed: Set<URL> = []
    private var delivered: [(Completion, CGImage?)] = []

    private let readers = DispatchQueue(label: "covers.read", qos: .userInitiated, attributes: .concurrent)
    private let makers = DispatchQueue(label: "covers.make", qos: .userInitiated, attributes: .concurrent)
    private let fillers = DispatchQueue(label: "covers.fill", qos: .utility, attributes: .concurrent)
    private let maxReading = 6, maxMaking = 4, maxFilling = 3

    init(folder: URL = AppPaths.directory("Covers")) {
        self.folder = folder
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: nil) { [weak self] _ in
            self?.trim(to: 60 << 20)
        }
    }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    // MARK: - Asking

    /// The cover if it is in memory at this size.
    func cached(_ url: URL, box: Box) -> CGImage? { locked { memory[url].flatMap { box.fits($0) ? $0 : nil } } }

    /// Any size that is in memory, to show until the right one arrives.
    func cachedAnySize(_ url: URL) -> CGImage? { locked { memory[url] } }

    /// Asks for a cover. `done` runs on the main thread, with nil when the comic
    /// has no readable first page. Returns a ticket for `cancel`.
    @discardableResult
    func request(_ url: URL, box: Box, done: @escaping Completion) -> Int {
        let key = Key(url: url, box: box)
        let ticket = locked { () -> Int in
            let t = nextTicket
            nextTicket += 1
            tickets[t] = key
            if waiting[key] == nil {
                waiting[key] = []
                toRead.append(key)
            } else if let i = toRead.lastIndex(of: key) {
                toRead.append(toRead.remove(at: i))
            } else if let i = toMake.lastIndex(of: key) {
                toMake.append(toMake.remove(at: i))
            }
            waiting[key]!.append(Waiter(ticket: t, done: done))
            return t
        }
        pump()
        return ticket
    }

    /// Drops a request; the work is skipped if nobody else waits for it and it has not begun.
    func cancel(_ ticket: Int) {
        locked {
            guard let key = tickets.removeValue(forKey: ticket) else { return }
            waiting[key]?.removeAll { $0.ticket == ticket }
            guard waiting[key]?.isEmpty == true else { return }
            if let i = toRead.lastIndex(of: key) { toRead.remove(at: i); waiting[key] = nil }
            if let i = toMake.lastIndex(of: key) { toMake.remove(at: i); waiting[key] = nil }
        }
    }

    /// Whether the comic turned out to have no readable first page.
    func hasNoCover(_ url: URL) -> Bool { locked { failed.contains(url) } }

    /// Makes the covers that do not exist yet, in this order, when nothing on screen needs any.
    func fill(_ urls: [URL]) {
        fillers.async { [self] in
            let have = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            let missing = urls.filter { !have.contains(fileName($0)) }
            locked { toFill = missing.reversed() }
            pump()
        }
    }

    // MARK: - Forgetting

    /// Drops a cover everywhere, after its comic was rewritten.
    func invalidate(_ url: URL) {
        locked {
            memory[url] = nil
            failed.remove(url)
        }
        try? FileManager.default.removeItem(at: file(url))
    }

    /// Lets comics that had no readable cover be tried again.
    func retryFailed() { locked { failed.removeAll() } }

    func clear() {
        locked { memory.removeAll(); failed.removeAll(); toFill.removeAll() }
        for f in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: f)
        }
    }

    /// Deletes stored covers of comics that are no longer in the library.
    func removeAll(except urls: [URL]) {
        fillers.async { [self] in
            let keep = Set(urls.map(fileName))
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !keep.contains(name) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    func trim(to bytes: Int) { locked { memory.trim(to: bytes) } }

    var stats: (count: Int, bytes: Int, toFill: Int, onDisk: Int) {
        let onDisk = (try? FileManager.default.contentsOfDirectory(atPath: folder.path).count) ?? 0
        return locked { (memory.count, memory.bytes, toFill.count + filling, onDisk) }
    }

    // MARK: - Working

    private func pump() {
        locked {
            while reading < maxReading, let key = toRead.popLast() {
                reading += 1
                readers.async { [self] in read(key) }
            }
            while making < maxMaking, let key = toMake.popLast() {
                making += 1
                makers.async { [self] in make(key) }
            }
            while filling < maxFilling, making == 0, toMake.isEmpty, let url = toFill.popLast() {
                filling += 1
                fillers.async { [self] in fillOne(url) }
            }
        }
    }

    private func read(_ key: Key) {
        let file = file(key.url), comicDate = date(key.url), coverDate = date(file)
        let isCurrent = coverDate != nil && (comicDate == nil || abs(coverDate!.timeIntervalSince(comicDate!)) < 1)
        if isCurrent, let image = CoverLoader.decode(file, box: key.box) {
            finish(key, image) { $0.reading -= 1 }
        } else {
            locked {
                reading -= 1
                if waiting[key]?.isEmpty == true { waiting[key] = nil }          // scrolled away meanwhile
                else if failed.contains(key.url) { deliver(key, nil) } else { toMake.append(key) }
            }
        }
        pump()
    }

    private func make(_ key: Key) {
        autoreleasepool {
            let cover = makeAndStore(key.url)
            let image = cover.flatMap { CoverLoader.fit($0, key.box) }
            finish(key, image) { $0.making -= 1 }
        }
        pump()
    }

    private func fillOne(_ url: URL) {
        autoreleasepool { if !FileManager.default.fileExists(atPath: file(url).path) { _ = makeAndStore(url) } }
        locked { filling -= 1 }
        pump()
    }

    private func makeAndStore(_ url: URL) -> CGImage? {
        let stamp = date(url)
        guard stamp != nil, let cover = CoverLoader.cover(of: url) else {
            if stamp != nil { locked { _ = failed.insert(url) } }
            return nil
        }
        CoverLoader.save(cover, to: file(url), stamp: stamp)
        return cover
    }

    private func finish(_ key: Key, _ image: CGImage?, _ update: (CoverStore) -> Void) {
        locked {
            update(self)
            if let image { memory[key.url] = image }
            deliver(key, image)
        }
    }

    /// Hands results over in batches, one hop to the main thread for everything that is ready.
    private func deliver(_ key: Key, _ image: CGImage?) {
        let waiters = waiting.removeValue(forKey: key) ?? []
        guard !waiters.isEmpty else { return }
        let isFirst = delivered.isEmpty
        for w in waiters { tickets[w.ticket] = nil; delivered.append((w.done, image)) }
        guard isFirst else { return }
        DispatchQueue.main.async { [self] in
            let batch = locked { defer { delivered = [] }; return delivered }
            MainActor.assumeIsolated {
                for (done, image) in batch { done(image) }
                #if OC_DRIVER
                ComicGridView.current?.noteProgress()
                #endif
            }
        }
    }

    // MARK: - Files

    private func fileName(_ url: URL) -> String { "\(Self.stableHash(url.path)).jpg" }
    func file(_ url: URL) -> URL { folder.appendingPathComponent(fileName(url)) }

    private func date(_ url: URL) -> Date? {
        var s = stat()
        guard stat(url.path, &s) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9)
    }

    /// FNV-1a. Swift's own hash changes with every launch.
    static func stableHash(_ string: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in string.utf8 { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
        return hash
    }
}

/// Keeps the most recently used pictures up to a number of bytes.
struct ByteLimitedCache<Key: Hashable> {
    private struct Item { let image: CGImage, bytes: Int; var used: Int }
    private var items: [Key: Item] = [:]
    private var clock = 0
    private(set) var bytes = 0
    let limit: Int

    init(limit: Int) { self.limit = limit }

    var count: Int { items.count }

    subscript(key: Key) -> CGImage? {
        mutating get {
            clock += 1
            items[key]?.used = clock
            return items[key]?.image
        }
        set {
            if let old = items.removeValue(forKey: key) { bytes -= old.bytes }
            guard let image = newValue else { return }
            clock += 1
            let size = image.bytesPerRow * image.height
            items[key] = Item(image: image, bytes: size, used: clock)
            bytes += size
            if bytes > limit { trim(to: limit * 7 / 8) }
        }
    }

    mutating func trim(to target: Int) {
        guard bytes > target else { return }
        for (key, item) in items.sorted(by: { $0.value.used < $1.value.used }) {
            items[key] = nil
            bytes -= item.bytes
            if bytes <= target { break }
        }
    }

    mutating func removeAll() { items = [:]; bytes = 0 }
}
