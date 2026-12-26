import Foundation

/// One `[comic path: value]` dictionary in UserDefaults.
///
/// Reads are served from memory. The library asks for the page, page count and
/// status of every comic it shows, and `UserDefaults.dictionary(forKey:)`
/// re-bridges the whole dictionary on each call, which made a grid of a few
/// thousand comics do several full copies per card. Writes go straight through,
/// so nothing is lost if the app dies.
final class ComicDictionary<Value> {
    let key: String
    private var cache: [String: Value]?
    private let lock = NSLock()

    init(_ key: String) { self.key = key }

    private func load(_ defaults: UserDefaults) -> [String: Value] {
        (defaults.dictionary(forKey: key) as? [String: Value]) ?? [:]
    }

    /// Only the app's own defaults are cached; test suites read directly.
    func all(_ defaults: UserDefaults = .standard) -> [String: Value] {
        guard defaults === UserDefaults.standard, !AppPaths.isRunningTests else { return load(defaults) }
        lock.lock(); defer { lock.unlock() }
        if let cache { return cache }
        let loaded = load(defaults)
        cache = loaded
        return loaded
    }

    func value(_ path: String, _ defaults: UserDefaults = .standard) -> Value? { all(defaults)[path] }

    func set(_ value: Value?, _ path: String, _ defaults: UserDefaults = .standard) {
        var dict = all(defaults)
        dict[path] = value
        if defaults === UserDefaults.standard {
            lock.lock(); cache = dict; lock.unlock()
        }
        defaults.set(dict, forKey: key)
    }

    func forget() { lock.lock(); cache = nil; lock.unlock() }
}

/// What the app remembers about each comic: where you stopped, how you read it,
/// bookmarks and read status. Keyed by the comic's file path.
enum ReadingPositionStore {
    private static let pages = ComicDictionary<Int>("readingPositions")
    private static let pageFractions = ComicDictionary<Double>("readingPageFractions")
    private static let pageCounts = ComicDictionary<Int>("pageCounts")
    private static let modes = ComicDictionary<String>("readingModes")
    private static let directions = ComicDictionary<String>("readingDirection")
    private static let coverPairing = ComicDictionary<Bool>("firstPageAlone")
    private static let bookmarkLists = ComicDictionary<[Int]>("bookmarks")
    private static let statusOverrides = ComicDictionary<String>("readStatusOverrides")
    private static let lastOpened = ComicDictionary<Date>("lastOpened")
    private static let lastDirectionKey = "lastReadingDirection"

    /// Drops the in-memory copies after something else rewrote the defaults.
    static func reloadFromDefaults() {
        pages.forget(); pageFractions.forget(); pageCounts.forget(); modes.forget(); directions.forget()
        coverPairing.forget(); bookmarkLists.forget(); statusOverrides.forget(); lastOpened.forget()
    }

    // MARK: - Page

    static func save(page: Int, for url: URL) { pages.set(page, url.path) }
    static func page(for url: URL) -> Int { pages.value(url.path) ?? 0 }

    /// How far down that page the top of the window was (0…1), for the scrolling modes.
    static func save(pageFraction: Double, for url: URL) { pageFractions.set(pageFraction, url.path) }
    static func pageFraction(for url: URL) -> Double { pageFractions.value(url.path) ?? 0 }

    /// Returns reading progress as a fraction (0.0 – 1.0) for the given comic.
    static func progress(for url: URL, totalPages: Int) -> Double {
        guard totalPages > 1 else { return 0 }
        return Double(page(for: url)) / Double(totalPages - 1)
    }

    // MARK: - Page count

    static func save(pageCount: Int, for url: URL) {
        guard pageCount > 0 else { return }
        pageCounts.set(pageCount, url.path)
    }

    static func pageCount(for url: URL) -> Int { pageCounts.value(url.path) ?? 0 }
    static func totalPagesRead() -> Int { pageCounts.all().values.reduce(0, +) }

    // MARK: - Last opened

    static func markOpened(_ url: URL, at date: Date = Date()) { lastOpened.set(date, url.path) }
    static func lastOpened(_ url: URL) -> Date? { lastOpened.value(url.path) }

    // MARK: - Reading mode, direction, page pairing

    static func save(mode: String, for url: URL) { modes.set(mode, url.path) }
    static func mode(for url: URL) -> String? { modes.value(url.path) }

    static func readingDirection(for url: URL, defaults: UserDefaults = .standard) -> String? {
        directions.value(url.path, defaults)
    }

    static func saveReadingDirection(_ dir: String, for url: URL, defaults: UserDefaults = .standard) {
        directions.set(dir, url.path, defaults)
        defaults.set(dir, forKey: lastDirectionKey)
    }

    /// The direction another comic in the same folder was set to, if any.
    static func directionOfNeighbours(of url: URL) -> String? {
        let folder = url.deletingLastPathComponent().path + "/"
        return directions.all().first { $0.key.hasPrefix(folder) && !$0.key.dropFirst(folder.count).contains("/") }?.value
    }

    static func lastReadingDirection(defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: lastDirectionKey) ?? "ltr"
    }

    /// Whether page 1 stands alone in the two-page modes, as a cover does in print.
    static func firstPageAlone(for url: URL) -> Bool { coverPairing.value(url.path) ?? true }
    static func save(firstPageAlone: Bool, for url: URL) { coverPairing.set(firstPageAlone, url.path) }

    // MARK: - Bookmarks (user intent: never cleared with caches or progress)

    static func bookmarks(for url: URL, defaults: UserDefaults = .standard) -> [Int] {
        bookmarkLists.value(url.path, defaults) ?? []
    }

    static func isBookmarked(page: Int, for url: URL, defaults: UserDefaults = .standard) -> Bool {
        bookmarks(for: url, defaults: defaults).contains(page)
    }

    /// Adds `page` if absent, removes it if present. The stored list stays sorted.
    static func toggleBookmark(page: Int, for url: URL, defaults: UserDefaults = .standard) {
        var list = bookmarks(for: url, defaults: defaults)
        if let i = list.firstIndex(of: page) { list.remove(at: i) } else { list.append(page); list.sort() }
        bookmarkLists.set(list, url.path, defaults)
    }

    // MARK: - Read status set by hand (nil = worked out from the page)

    static func readStatusOverride(for url: URL, defaults: UserDefaults = .standard) -> ManualStatus? {
        statusOverrides.value(url.standardizedFileURL.path, defaults).flatMap(ManualStatus.init(rawValue:))
    }

    static func setReadStatusOverride(_ status: ManualStatus?, for url: URL, defaults: UserDefaults = .standard) {
        statusOverrides.set(status?.rawValue, url.standardizedFileURL.path, defaults)
    }
}
