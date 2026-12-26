import Foundation
import AppKit
import PDFKit
import ZIPFoundation
import os

/// Loads a comic from disk into a `Comic` model.
/// Pages are NOT decoded into memory at load time — only file URLs / PDF page refs are stored.
/// Decoding happens lazily via `PageSource.decode()` when the reader needs a specific page.
enum ComicLoader {

    enum LoadError: LocalizedError {
        case unsupportedFormat(String)
        case missingFile(String)
        case noImagesFound
        case extractionFailed(String)
        /// Archive declares more entries than `maxArchiveEntries` (entry-count
        /// bomb) — the associated value is the declared count.
        case tooManyEntries(Int)
        /// Archive's declared uncompressed size exceeds `maxUncompressedBytes`
        /// (decompression bomb) — associated value is the declared total.
        case archiveTooLarge(Int64)
        /// An entry's path would escape the extraction directory (absolute
        /// path, `..` traversal, or an escaping symlink) — i.e. a zip-slip /
        /// tar-slip attack. Associated value is the offending entry name.
        case unsafeEntryPath(String)

        var errorDescription: String? {
            switch self {
            case .unsupportedFormat(let ext):
                return "Open Comic can’t read .\(ext) files. It opens CBZ, CBR, CB7, CBT and PDF."
            case .missingFile(let name):
                return "“\(name)” isn’t there any more. It may have been moved, or its drive isn’t connected."
            case .noImagesFound:
                return "There are no pages in this file."
            case .extractionFailed(let why):
                return "This comic couldn’t be opened. \(why)"
            case .tooManyEntries(let n):
                return "This file claims to hold \(n) items, which isn’t a comic. It wasn’t opened."
            case .archiveTooLarge(let bytes):
                return "This file would unpack to \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)), so it wasn’t opened."
            case .unsafeEntryPath:
                return "This file tries to write outside its own folder, so it wasn’t opened."
            }
        }
    }

    /// Persistent directory where extracted comic pages are cached.
    /// Keyed by a hash of the comic URL so re-opening is instant.
    static let pageCacheDir: URL = AppPaths.directory("Pages")

    /// Resolves the path to a bundled tool (unar or lsar).
    /// Checks the app bundle's Resources/bin first, then falls back to common Homebrew locations.
    private static func bundledToolPath(_ name: String) -> String {
        // 1. Bundled binary inside Open Comic.app/Contents/Resources/bin/
        if let resourcePath = Bundle.main.resourcePath {
            let bundled = (resourcePath as NSString).appendingPathComponent("bin/\(name)")
            if FileManager.default.fileExists(atPath: bundled) { return bundled }
        }
        // 2. Homebrew on Apple Silicon
        let arm = "/opt/homebrew/bin/\(name)"
        if FileManager.default.fileExists(atPath: arm) { return arm }
        // 3. Homebrew on Intel
        let intel = "/usr/local/bin/\(name)"
        if FileManager.default.fileExists(atPath: intel) { return intel }
        // 4. PATH fallback (will fail gracefully if not found)
        return name
    }

    static func load(url: URL) async throws -> Comic {
        guard FileManager.default.fileExists(atPath: url.path) else { throw LoadError.missingFile(url.lastPathComponent) }
        guard let format = ComicFormat.detect(url: url) else {
            throw LoadError.unsupportedFormat(url.pathExtension)
        }
        switch format {
        case .cbz:
            return try loadCBZ(url: url)
        case .pdf:
            return try await loadPDF(url: url)
        case .cbr, .cb7:
            return try loadWithUnar(url: url)
        case .cbt:
            return try loadTAR(url: url)
        }
    }

    // MARK: - CBZ (ZIP)

    private static func loadCBZ(url: URL) throws -> Comic {
        let archiveData: Data
        do {
            // .mappedIfSafe lets the OS page the file in lazily on local
            // storage (no upfront full-file RAM copy); it transparently falls
            // back to a normal read on network/removable volumes where mmap is
            // unsafe. Page decodes then read from the mapped bytes on demand.
            archiveData = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            dcLog("[CBZ] Data(contentsOf:) failed for \(url.lastPathComponent): \(error)")
            throw LoadError.extractionFailed("The file can’t be read.")
        }
        let archive: Archive
        do {
            archive = try Archive(data: archiveData, accessMode: .read)
        } catch {
            dcLog("[CBZ] Archive(data:) failed for \(url.lastPathComponent): \(error)")
            throw LoadError.extractionFailed("The archive is damaged.")
        }
        // Pre-flight validation (zip-slip + entry-count + declared-size bomb).
        // CBZ defers actual decompression to decode time, so this only trusts
        // the central directory; a lying central directory is caught at first
        // decode by the streaming counter in `Comic.swift`'s `.zipData` path.
        try validateCBZ(archive)
        let entries = archive
            .filter { $0.type == .file && ComicImage.isPage($0.path) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        guard !entries.isEmpty else { throw LoadError.noImagesFound }
        let zip = ZipPages(data: archiveData, entries: entries)
        let pages = ComicPage.pages(from: entries.indices.map { .zip(zip, $0) })
        return Comic(url: url, format: .cbz, pages: pages)
    }

    // MARK: - PDF

    private static func loadPDF(url: URL) async throws -> Comic {
        guard let doc = PDFDocument(url: url) else {
            throw LoadError.extractionFailed("The PDF is damaged or locked.")
        }
        // All PDFKit access goes through the gate. Page count and per-page
        // natural size are read on the gate's serial executor, then injected
        // into each `ComicPage` so the (non-thread-safe) `PageSource.naturalSize`
        // `.pdf` branch is never invoked at runtime.
        let count = await PDFKitGate.shared.pageCount(doc)
        var pages: [ComicPage] = []
        for i in 0..<count {
            let sz = await PDFKitGate.shared.naturalSize(doc, index: i)
            pages.append(ComicPage(id: i, source: PageSource.pdf(doc, i), naturalSize: sz))
        }
        guard !pages.isEmpty else { throw LoadError.noImagesFound }
        return Comic(url: url, format: .pdf, pages: pages)
    }

    // MARK: - Pre-extraction validation (zip-slip + decompression-bomb caps)

    /// True if a member NAME alone is unsafe — i.e. it would write outside the
    /// extraction directory. Catches absolute paths and any `..` traversal
    /// component. Reused at the cover paths (`loadCoverTAR`) where the chosen
    /// entry name is attacker-controlled.
    private static func isUnsafeEntryName(_ name: String) -> Bool {
        if name.hasPrefix("/") { return true }                 // absolute
        // Normalise to forward-slash components and reject any `..` segment.
        let components = name.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        return components.contains("..")
    }

    /// True if a SYMLINK escapes the extraction directory. Resolves the link
    /// target relative to the link's own directory and rejects a target that is
    /// absolute or climbs above the root. The link entry's own name is assumed
    /// already checked via `isUnsafeEntryName`.
    private static func symlinkEscapes(entryName: String, target: String) -> Bool {
        if target.hasPrefix("/") { return true }               // absolute target
        let entryDir = (entryName as NSString).deletingLastPathComponent
        // Resolve the target relative to the link's own directory, then walk the
        // components keeping a running depth below the extraction root. A `..`
        // that pops the depth below zero at any point means the link escapes the
        // root — regardless of where in the path it appears (so
        // `pages/../../etc/passwd` is caught, not just a leading `..`).
        let joined = entryDir.isEmpty ? target : entryDir + "/" + target
        var depth = 0
        for component in joined.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true).map(String.init) {
            if component == "." { continue }
            if component == ".." {
                depth -= 1
                if depth < 0 { return true }   // climbed above the root
            } else {
                depth += 1
            }
        }
        return false
    }

    /// Validates a tar (CBT) archive before extraction: lists entry NAMES with
    /// `tar -tf` (robust — never parses the locale/space-fragile `-tv` size
    /// columns), enforces the entry-count cap, and rejects any zip-slip name.
    /// tar listings do not reliably expose per-entry uncompressed size, so the
    /// size bomb cap is NOT enforced here (documented limitation — entry-count
    /// cap only for CBT).
    private static func validateTAR(url: URL) throws {
        guard let listing = shellOutputFull(systemTarPath, args: ["-tf", url.path]) else {
            throw LoadError.extractionFailed("The archive is damaged.")
        }
        let names = listing.components(separatedBy: "\n").filter { !$0.isEmpty }
        if names.count > ReaderConstants.maxArchiveEntries {
            throw LoadError.tooManyEntries(names.count)
        }
        for name in names where isUnsafeEntryName(name) {
            throw LoadError.unsafeEntryPath(name)
        }
        // CBT: per-entry size not reliably available from tar; entry-count cap
        // is the only bomb guard. Streaming size is still bounded at decode of
        // the extracted files via the OS image decoder's own limits.
    }

    /// Validates a CBR/CB7 archive before extraction using `lsar -j` JSON:
    /// entry-count cap, zip-slip names, escaping symlinks, and the uncompressed
    /// size cap (sum of `XADFileSize`). Solid-RAR fallback: if total size sums
    /// to 0 while entries exist (lsar can omit `XADFileSize` for solid blocks),
    /// fall back to a tighter 1_000-entry cap and log.
    private static func validateUnar(url: URL) throws {
        let lsarPath = bundledToolPath("lsar")
        guard let jsonStr = shellOutputFull(lsarPath, args: ["-j", url.path]),
              let jsonData = jsonStr.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let contents = root["lsarContents"] as? [[String: Any]]
        else {
            // lsar unavailable/unparseable — let extraction proceed (it will
            // fail loudly if the archive is genuinely broken). Logged for audit.
            dcLog("[CBR] lsar -j listing unavailable/unparseable for \(url.lastPathComponent) — skipping pre-flight validation")
            return
        }
        if contents.count > ReaderConstants.maxArchiveEntries {
            throw LoadError.tooManyEntries(contents.count)
        }
        var totalSize: Int64 = 0
        for entry in contents {
            guard let name = entry["XADFileName"] as? String else { continue }
            if isUnsafeEntryName(name) { throw LoadError.unsafeEntryPath(name) }
            // Symlink escape test.
            let isSymlink = (entry["XADIsSymbolicLink"] as? NSNumber)?.boolValue
                ?? (entry["XADIsSymbolicLink"] as? Bool) ?? false
            if isSymlink, let target = entry["XADLinkDestination"] as? String,
               symlinkEscapes(entryName: name, target: target) {
                throw LoadError.unsafeEntryPath(name)
            }
            if let size = entry["XADFileSize"] as? Int64 {
                totalSize += size
            } else if let size = (entry["XADFileSize"] as? NSNumber)?.int64Value {
                totalSize += size
            }
        }
        if totalSize == 0 && !contents.isEmpty {
            // Solid-RAR or a format where lsar omits per-entry sizes. We can't
            // sum a bomb cap, so apply a tighter entry-count cap instead.
            if contents.count > 1_000 {
                dcLog("[CBR] solid-archive size unavailable for \(url.lastPathComponent); applying 1_000-entry cap (\(contents.count) entries)")
                throw LoadError.tooManyEntries(contents.count)
            }
            dcLog("[CBR] solid-archive size unavailable for \(url.lastPathComponent); proceeding under 1_000-entry cap (\(contents.count) entries)")
        } else if totalSize > ReaderConstants.maxUncompressedBytes {
            throw LoadError.archiveTooLarge(totalSize)
        }
    }

    /// Validates a CBZ archive before its (deferred) decode by walking the
    /// central directory: entry-count cap, zip-slip names, escaping symlinks,
    /// and the uncompressed size cap (sum of central-dir `uncompressedSize`).
    /// NOTE: because `loadCBZ` defers extraction to decode time, this pre-flight
    /// sum trusts the central directory; a *lying* central directory is caught
    /// only at first decode by the streaming byte counter in `Comic.swift`.
    private static func validateCBZ(_ archive: Archive) throws {
        var count = 0
        var totalSize: Int64 = 0
        for entry in archive {
            count += 1
            if count > ReaderConstants.maxArchiveEntries {
                throw LoadError.tooManyEntries(count)
            }
            let path = entry.path
            if isUnsafeEntryName(path) { throw LoadError.unsafeEntryPath(path) }
            if entry.type == .symlink {
                // Read the link target (stored as the entry's content) and test
                // for escape. Cheap — symlink bodies are a few bytes; the cap
                // guards against a malicious .symlink entry with a huge body.
                let targetData = (try? archive.extractEntryData(
                    entry, cap: ReaderConstants.maxUncompressedBytes, skipCRC32: true)) ?? Data()
                if let target = String(data: targetData, encoding: .utf8),
                   symlinkEscapes(entryName: path, target: target) {
                    throw LoadError.unsafeEntryPath(path)
                }
            }
            totalSize += Int64(entry.uncompressedSize)
        }
        if totalSize > ReaderConstants.maxUncompressedBytes {
            throw LoadError.archiveTooLarge(totalSize)
        }
    }

    // MARK: - TAR (CBT)

    private static func loadTAR(url: URL) throws -> Comic {
        let cacheDir = persistentPageCacheDir(for: url)

        if !isCacheStale(cacheDir: cacheDir, sourceURL: url) {
            let pages = try pagesFromDirectory(cacheDir)
            if !pages.isEmpty { touch(cacheDir); return Comic(url: url, format: .cbt, pages: pages) }
        }

        // Pre-extraction validation (zip-slip + entry-count bomb) — BEFORE we
        // write anything to disk.
        try validateTAR(url: url)

        makeReadable(cacheDir)
        try? FileManager.default.removeItem(at: cacheDir)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        // Clean up the cacheDir on any failure AFTER this point. `success` is
        // flipped immediately after the non-empty page check below (BEFORE the
        // best-effort manifest write); the manifest is not a success condition,
        // and the pages point INTO cacheDir so a premature delete corrupts a
        // good load.
        var success = false
        defer { if !success { try? FileManager.default.removeItem(at: cacheDir) } }

        let result = shellFull(systemTarPath, args: ["-xf", url.path, "-C", cacheDir.path])
        guard result == 0 else { throw LoadError.extractionFailed("The archive is damaged.") }

        makeReadable(cacheDir)
        let pages = try pagesFromDirectory(cacheDir)
        guard !pages.isEmpty else { throw LoadError.noImagesFound }
        success = true
        let comic = Comic(url: url, format: .cbt, pages: pages)
        saveManifest(for: cacheDir, sourceURL: url)
        Task.detached(priority: .background) { prunePageCache() }
        return comic
    }

    // MARK: - CBR / CB7 via unar

    private static func loadWithUnar(url: URL) throws -> Comic {
        let unarPath = bundledToolPath("unar")

        let cacheDir = persistentPageCacheDir(for: url)

        if !isCacheStale(cacheDir: cacheDir, sourceURL: url) {
            let pages = try pagesFromDirectory(cacheDir)
            if !pages.isEmpty {
                touch(cacheDir)
                return Comic(url: url, format: ComicFormat.detect(url: url) ?? .cbr, pages: pages)
            }
        }

        // Pre-extraction validation (zip-slip + entry-count + size bomb) —
        // BEFORE we write anything to disk.
        try validateUnar(url: url)

        makeReadable(cacheDir)
        try? FileManager.default.removeItem(at: cacheDir)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        // Clean up cacheDir on any failure after this point. success flips
        // immediately after the non-empty page check (before the manifest).
        var success = false
        defer { if !success { try? FileManager.default.removeItem(at: cacheDir) } }

        let result = shellFull(unarPath, args: ["-o", cacheDir.path, "-force-overwrite", url.path])
        guard result == 0 else {
            throw LoadError.extractionFailed(
                "The archive is damaged or protected by a password."
            )
        }

        makeReadable(cacheDir)
        let pages = try pagesFromDirectory(cacheDir)
        guard !pages.isEmpty else { throw LoadError.noImagesFound }
        success = true
        let comic = Comic(url: url, format: ComicFormat.detect(url: url) ?? .cbr, pages: pages)
        saveManifest(for: cacheDir, sourceURL: url)
        Task.detached(priority: .background) { prunePageCache() }
        return comic
    }

    // MARK: - Persistent cache helpers

    /// FNV-1a hash — stable across processes (unlike Swift's hashValue).
    private static func stablePageHash(_ string: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return hash
    }

    /// Returns the persistent cache directory for a comic's extracted pages.
    static func persistentPageCacheDir(for url: URL) -> URL {
        let hash = stablePageHash(url.path)
        return pageCacheDir.appendingPathComponent("\(hash)")
    }

    /// Keeps only the N most-recently-modified cache directories, deletes the rest.
    static func prunePageCache(keepCount: Int = 12) {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: pageCacheDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else { return }
        let sorted = entries
            .compactMap { url -> (URL, Date)? in
                guard let d = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                else { return nil }
                return (url, d)
            }
            .sorted { $0.1 > $1.1 }
        for (url, _) in sorted.dropFirst(keepCount) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Cache manifest (content-based staleness)

    /// Identifies the archive an extracted folder came from.
    struct CacheManifest: Codable, Equatable {
        let sourcePath: String
        let sourceMtime: Double
        let sourceSize: Int64

        init?(_ url: URL) {
            guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
            sourcePath = url.path
            sourceMtime = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            sourceSize = (a[.size] as? NSNumber)?.int64Value ?? 0
        }
    }

    /// Path to the manifest file inside a cache directory.
    private static func manifestURL(for cacheDir: URL) -> URL {
        cacheDir.appendingPathComponent(".dc_cache_manifest.json")
    }

    private static func saveManifest(for cacheDir: URL, sourceURL: URL) {
        guard let manifest = CacheManifest(sourceURL), let data = try? JSONEncoder().encode(manifest) else { return }
        try? data.write(to: manifestURL(for: cacheDir))
    }

    /// True when there is no extracted copy, or the archive has changed since.
    private static func isCacheStale(cacheDir: URL, sourceURL: URL) -> Bool {
        guard let data = try? Data(contentsOf: manifestURL(for: cacheDir)),
              let saved = try? JSONDecoder().decode(CacheManifest.self, from: data) else { return true }
        return saved != CacheManifest(sourceURL)
    }

    /// Marks an extracted copy as recently used, so pruning removes the oldest.
    private static func touch(_ dir: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: dir.path)
    }

    /// Pages from the images in a folder, in reading order.
    private static func pagesFromDirectory(_ dir: URL) throws -> [ComicPage] {
        guard let enumerator = FileManager.default.enumerator(
            at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return [] }
        let files = enumerator.compactMap { $0 as? URL }
            .filter { ComicImage.isPage($0.path) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return ComicPage.pages(from: files.map { .file($0) })
    }

    /// Archives keep the permissions of the files packed into them, and some
    /// came from systems where folders can't be entered or pages can't be read.
    private static func makeReadable(_ folder: URL) {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        _ = shellFull("/bin/chmod", args: ["-R", "u+rwX", folder.path])
    }

    // MARK: - Shell helpers

    /// Absolute path to the system tar. We invoke this directly rather than via
    /// `/usr/bin/env tar` so a poisoned `PATH` can never substitute a different
    /// `tar` binary. (`unar`/`lsar` are likewise resolved to absolute paths via
    /// `bundledToolPath`.)
    private static let systemTarPath = "/usr/bin/tar"

    // NOTE on the two helpers below: each does `try task.run()` inside a
    // do/catch rather than `try?`. Reading `terminationStatus` (or calling
    // `waitUntilExit`) on a Process that never launched raises an ObjC
    // `NSInvalidArgumentException` — an uncatchable crash. `run()` throws when
    // the executable is missing, which is exactly the `bundledToolPath`
    // bare-name fallback case (`unar`/`lsar` neither bundled nor in Homebrew).
    // Returning a failure sentinel here lets callers fall back gracefully.
    //
    // Both arm a watchdog (see `armWatchdog`) BEFORE the blocking
    // `waitUntilExit()`/`readDataToEndOfFile()`. A malicious or corrupt archive
    // can wedge the child forever; the watchdog terminates then kills it after
    // `ReaderConstants.subprocessTimeout`. Killing the child closes its stdout,
    // so a parent blocked in `readDataToEndOfFile()` (an UNBOUNDED sync read
    // that no semaphore could interrupt) gets EOF and returns.

    /// Arms a one-shot watchdog that terminates+kills `task` after
    /// `subprocessTimeout`, and returns the lock the caller's
    /// `terminationHandler` uses to cancel the kill on normal exit.
    ///
    /// The `Bool` state is the single-shot flag: whichever of {normal exit,
    /// watchdog} flips it from `false` to `true` first wins, and the loser is a
    /// no-op. `terminationHandler` must set it to `true` (under the lock) before
    /// the watchdog fires to cancel the kill; the watchdog only kills if it was
    /// still `false`. The flag is read/written exclusively under the unfair
    /// lock, so there is no race between the two callbacks.
    private static func armWatchdog(_ task: Process) -> OSAllocatedUnfairLock<Bool> {
        // false = not-yet-handled; the first writer to flip it to true wins.
        let handled = OSAllocatedUnfairLock<Bool>(initialState: false)
        DispatchQueue.global().asyncAfter(deadline: .now() + ReaderConstants.subprocessTimeout) {
            let shouldKill = handled.withLock { state -> Bool in
                if state { return false }   // already exited normally — stand down
                state = true
                return true
            }
            guard shouldKill else { return }
            task.terminate()                // SIGTERM first
            if task.isRunning {
                kill(task.processIdentifier, SIGKILL)   // closes child stdout → unblocks read
            }
            dcLog("[SUBPROC] watchdog killed a subprocess after \(ReaderConstants.subprocessTimeout)s timeout")
        }
        return handled
    }

    @discardableResult
    private static func shellFull(_ executablePath: String, args: [String]) -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executablePath)
        task.arguments = args
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return -1 }
        // Arm the watchdog BEFORE the blocking wait. terminationHandler claims
        // the single-shot flag on normal exit, cancelling the kill.
        let handled = armWatchdog(task)
        task.terminationHandler = { _ in handled.withLock { $0 = true } }
        task.waitUntilExit()
        return task.terminationStatus
    }

    /// Runs a full-path executable and returns its stdout as a String, or nil on failure.
    private static func shellOutputFull(_ executablePath: String, args: [String]) -> String? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executablePath)
        task.arguments = args
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        // Arm the watchdog BEFORE the blocking read. A child that writes more
        // than the pipe buffer (~64 KB — e.g. `lsar -j` on a many-page archive,
        // or `tar -tf` on a large CBT) blocks on write() until the buffer is
        // read; reading first (rather than waiting first) avoids that deadlock.
        // readDataToEndOfFile is an unbounded sync read — if the child wedges,
        // only the watchdog's SIGKILL (which closes the child's stdout) can
        // unblock it. terminationHandler cancels the kill on normal exit.
        let handled = armWatchdog(task)
        task.terminationHandler = { _ in handled.withLock { $0 = true } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
