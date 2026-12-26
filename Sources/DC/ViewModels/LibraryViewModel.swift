import AppKit
import Combine
import SwiftUI

/// The library: which comics there are, how they are organised and shown, and
/// which one is open. Changes to galleries live in `LibraryViewModel+Galleries`.
@MainActor
final class LibraryViewModel: ObservableObject {

    // MARK: - Contents

    @Published var galleries: [Gallery] = [] { didSet { galleriesRevision += 1 } }
    /// Newest first.
    @Published var recentComics: [RecentComic] = [] { didSet { recentsRevision += 1 } }
    /// Newest first.
    @Published var favoriteURLs: [URL] = [] {
        didSet {
            favoritePaths = Set(favoriteURLs.map(Self.key))
            favoritesRevision += 1
        }
    }
    private var favoritePaths: Set<String> = []

    let catalog = ComicCatalog()
    let covers: CoverStore

    // MARK: - The open comic

    @Published var openComic: Comic?
    @Published var isLoading = false
    @Published var errorMessage: String?
    /// The comic opened last; the grid returns to it when the reader closes.
    @Published var lastOpenedURL: URL?
    /// The list the open comic was opened from, in the order the reader saw it.
    private var readingList: [URL] = []
    private var readingIndex: Int?
    private var loadID = 0

    // MARK: - What is shown

    @Published var selectedSection: LibrarySection? = .home {
        didSet {
            guard selectedSection != oldValue else { return }
            if let s = selectedSection, let data = try? JSONEncoder().encode(s) { defaults.set(data, forKey: Keys.section) }
        }
    }
    @Published var libraryFilter = LibraryFilter()
    let search = LibrarySearch()
    let cardSize = CardSize()
    var searchQuery: String { get { search.query } set { if search.query != newValue { search.query = newValue } } }
    var cardWidth: Double { get { cardSize.width } set { cardSize.width = CardWidth.clamp(newValue) } }
    let searchStatus = SearchStatus()
    var isSearching: Bool { searchStatus.isActive }
    @Published private var sortPreferences: [String: LibrarySortOrder] = [:] {
        didSet { defaults.set(sortPreferences.mapValues(\.rawValue), forKey: Keys.sort) }
    }
    @Published private var groupedSections: Set<String> = [] {
        didSet { defaults.set(groupedSections.sorted(), forKey: Keys.grouped) }
    }
    @Published private var collapsedSeries: [String: Set<String>] = [:] {
        didSet { defaults.set(collapsedSeries.mapValues { $0.sorted() }, forKey: Keys.collapsed) }
    }

    /// Selection and keyboard position in the grid; separate, so a click redraws two cards and nothing else.
    let grid = GridState()

    // MARK: - Messages

    struct Toast: Equatable, Identifiable {
        let id = UUID()
        let text: String
        var canUndo = false
    }
    @Published var toast: Toast?
    @Published var galleryToDelete: Gallery?
    /// The sheet that asks for a gallery's name.
    enum GallerySheet: Identifiable {
        case create(with: [URL]), rename(Gallery)
        var id: String { if case .rename(let g) = self { return g.id.uuidString } else { return "create" } }
    }
    @Published var gallerySheet: GallerySheet?
    /// Galleries whose folders are being read for the first time.
    @Published var scanning: Set<UUID> = []

    /// The window's undo manager, so Edit ▸ Undo works on the library.
    var undoManager: UndoManager? = UndoManager()

    // MARK: - Compression

    let compressionService = CompressionService()
    @Published var compressionRequest: CompressionRequest?

    // MARK: - Signals

    /// A comic's read status has changed.
    let statusUpdates = PassthroughSubject<URL, Never>()

    // MARK: - Bookkeeping

    private(set) var galleriesRevision = 0
    private var favoritesRevision = 0, recentsRevision = 0, statusRevision = 0, datesRevision = 0
    private var allURLs: (revision: Int, urls: [URL], records: [ComicRecord]) = (-1, [], [])
    private(set) var knownDates: [String: Date] = [:]
    var lastScan = Date.distantPast
    var isScanning = false
    private var hasStarted = false
    private var subscriptions: Set<AnyCancellable> = []

    /// Tests pass a suite of their own, so they never touch the real library.
    let defaults: UserDefaults

    enum Keys {
        static let recents = "recentComics", galleries = "galleries_v1", favorites = "favoriteURLs_v1"
        static let section = "library.selectedSection", sort = "library.sortPreferences"
        static let cardWidth = "library.cardWidth", legacyCardSize = "library.cardSize"
        static let grouped = "library.groupedSections", collapsed = "library.collapsedSeries"
        static let normalized = "didNormalizeGalleryURLs_v1"
    }

    init(userDefaults: UserDefaults = .standard, covers: CoverStore = .shared) {
        defaults = userDefaults
        self.covers = covers
        loadRecents()
        loadGalleries()
        loadFavorites()
        loadViewState()
        statusUpdates.sink { [weak self] url in
            self?.catalog.refreshStatus(of: url)
            self?.statusRevision += 1
        }.store(in: &subscriptions)
        observeSearch()
        cardSize.$width.dropFirst().debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.defaults.set($0, forKey: Keys.cardWidth) }.store(in: &subscriptions)
    }

    private func observeSearch() {
        search.$query.dropFirst().sink { [weak self] text in
            guard let self else { return }
            let active = !text.trimmingCharacters(in: .whitespaces).isEmpty
            if active != isSearching { searchStatus.isActive = active }
            if !active {
                if search.scope != .library { search.scope = .library }
                if searchStatus.found != nil { searchStatus.found = nil }
            }
        }.store(in: &subscriptions)
        search.objectWillChange.debounce(for: .milliseconds(150), scheduler: DispatchQueue.main).sink { [weak self] in
            guard let self, isSearching else { return }
            let n = content.comics.count
            if searchStatus.found != n { searchStatus.found = n }
        }.store(in: &subscriptions)
    }

    /// Starts the quiet background work once there is a window: looking for new
    /// files, then making the covers that are missing.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        let center = NotificationCenter.default
        center.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in Task { await self?.rescan() } }.store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)
            .sink { [weak self] _ in Task { await self?.rescan(force: true) } }.store(in: &subscriptions)
        Task {
            knownDates = await Task.detached(priority: .utility) { DateAddedStore.load() }.value
            applyDates()
            await rescan(force: true)
            fillCovers()
        }
    }

    // MARK: - Lists

    /// Every comic in the galleries, once.
    var allComicURLs: [URL] { refreshAll(); return allURLs.urls }
    var allComics: [ComicRecord] { refreshAll(); return allURLs.records }

    private func refreshAll() {
        guard allURLs.revision != galleriesRevision else { return }
        var seen = Set<URL>()
        let urls = galleries.flatMap(\.comics).filter { seen.insert($0).inserted }
        let records = catalog.records(for: urls)
        for r in records where r.dateAdded == nil { r.dateAdded = knownDates[r.path] }
        allURLs = (galleriesRevision, urls, records)
    }

    /// The comics of a section, before search and filter.
    func corpus(of section: LibrarySection) -> [ComicRecord] {
        switch section {
        case .home, .stickers, .allComics: return allComics
        case .favorites: return catalog.records(for: favoriteURLs)
        case .recents: return catalog.records(for: recentComics.map(\.url))
        case .gallery(let id): return catalog.records(for: galleries.first { $0.id == id }?.comics ?? [])
        }
    }

    var section: LibrarySection { selectedSection ?? .home }
    /// Results may come from anywhere, not only from the selected section.
    var showsWholeLibrary: Bool { search.isActive && (search.scope == .library || !section.hasGrid) || !section.hasGrid }

    private struct ContentKey: Equatable {
        var section: LibrarySection, options: LibraryContent.Options
        var galleries, favorites, recents, status, dates: Int
    }
    private var contentCache: (key: ContentKey, content: LibraryContent)?

    /// What the grid shows now. Worked out once per change.
    var content: LibraryContent {
        let shown = showsWholeLibrary ? LibrarySection.allComics : section
        var options = displayOptions(of: section)
        options.search = SearchQuery(searchQuery)
        options.filter = libraryFilter
        if showsWholeLibrary, options.sort == .manual { options.sort = .alphabetical }
        if search.isActive { options.collapsed = [] }
        let key = ContentKey(section: shown, options: options, galleries: galleriesRevision, favorites: favoritesRevision,
                             recents: recentsRevision, status: statusRevision, dates: options.sort == .recentlyAdded ? datesRevision : 0)
        if let contentCache, contentCache.key == key { return contentCache.content }
        let content = makeContent(corpus(of: shown), options)
        contentCache = (key, content)
        contentRevision += 1
        return content
    }
    /// Goes up whenever `content` changes.
    private(set) var contentRevision = 0

    /// Cards can be dragged to new places: the order shown is the gallery's own.
    var canReorder: Bool {
        section.galleryID != nil && !search.isActive && !libraryFilter.isActive && sortOrder(for: section) == .manual && !isGrouped(section)
    }

    private func makeContent(_ corpus: [ComicRecord], _ options: LibraryContent.Options) -> LibraryContent {
        let order = Dictionary(recentComics.enumerated().map { ($1.url, $0) }, uniquingKeysWith: min)
        return LibraryContent(corpus, options: options, isFavorite: { self.favoritePaths.contains($0.path) }, lastRead: { r in
            // Comics read before opening dates were kept still have their place in Recents.
            ReadingPositionStore.lastOpened(r.url) ?? order[r.url].map { Date(timeIntervalSince1970: Double(1000 - $0)) }
        })
    }

    func displayOptions(of section: LibrarySection) -> LibraryContent.Options {
        LibraryContent.Options(sort: sortOrder(for: section), grouped: isGrouped(section),
                               collapsed: collapsedSeries[section.storageKey] ?? [])
    }

    // MARK: - View settings

    func sortOrder(for section: LibrarySection) -> LibrarySortOrder {
        if let stored = sortPreferences[section.storageKey], sortOrders(for: section).contains(stored) { return stored }
        switch section {
        case .home, .allComics, .stickers: return .alphabetical
        case .favorites, .recents, .gallery: return .manual
        }
    }

    func setSortOrder(_ order: LibrarySortOrder, for section: LibrarySection) { sortPreferences[section.storageKey] = order }

    /// Favorites, Recents and galleries have an order of their own.
    func sortOrders(for section: LibrarySection) -> [LibrarySortOrder] {
        switch section {
        case .favorites, .recents, .gallery: return LibrarySortOrder.allCases
        default: return LibrarySortOrder.allCases.filter { $0 != .manual }
        }
    }

    func sortLabel(_ order: LibrarySortOrder, for section: LibrarySection) -> String {
        guard order == .manual else { return order.label }
        switch section {
        case .favorites: return "Date Favorited"
        case .recents: return "Last Read"
        default: return order.label
        }
    }

    func isGrouped(_ section: LibrarySection) -> Bool { section != .recents && groupedSections.contains(section.storageKey) }
    func setGrouped(_ grouped: Bool, for section: LibrarySection) {
        if grouped { groupedSections.insert(section.storageKey) } else { groupedSections.remove(section.storageKey) }
    }

    func toggleCollapsed(_ series: String, all: Bool) {
        var set = collapsedSeries[section.storageKey] ?? []
        let collapse = !set.contains(series)
        if all { set = collapse ? Set(content.sections.map(\.id)) : [] } else if collapse { set.insert(series) } else { set.remove(series) }
        collapsedSeries[section.storageKey] = set
    }

    var hasCollapsedSeries: Bool { !(collapsedSeries[section.storageKey] ?? []).isEmpty }
    func setAllCollapsed(_ collapsed: Bool) { collapsedSeries[section.storageKey] = collapsed ? Set(content.sections.map(\.id)) : [] }

    func zoomCards(by factor: Double) { cardWidth *= factor }

    private func loadViewState() {
        if let data = defaults.data(forKey: Keys.section), let s = try? JSONDecoder().decode(LibrarySection.self, from: data) {
            selectedSection = s.galleryID.map { id in galleries.contains { $0.id == id } } == false ? .home : s
        }
        if let w = defaults.object(forKey: Keys.cardWidth) as? Double {
            cardWidth = w
        } else if let w = CardWidth.from(legacy: defaults.string(forKey: Keys.legacyCardSize)) {
            cardWidth = w
        }
        sortPreferences = (defaults.dictionary(forKey: Keys.sort) as? [String: String] ?? [:]).compactMapValues(LibrarySortOrder.init)
        groupedSections = Set(defaults.stringArray(forKey: Keys.grouped) ?? [])
        collapsedSeries = (defaults.dictionary(forKey: Keys.collapsed) as? [String: [String]] ?? [:]).mapValues(Set.init)
    }

    // MARK: - Dates and availability

    /// Takes in what a folder scan learned about the files themselves.
    func apply(dates: [String: Date], missing: Set<URL>) {
        knownDates = dates
        var changed = false
        for r in allComics + recentComics.map({ catalog[$0.url] }) {
            let isMissing = !missing.isEmpty && missing.contains(r.url)
            if r.isMissing != isMissing { r.isMissing = isMissing; changed = true }
        }
        applyDates()
        if changed { statusRevision += 1; objectWillChange.send() }
    }

    private func applyDates() {
        var changed = false
        for r in allComics where r.dateAdded == nil {
            if let d = knownDates[r.path] { r.dateAdded = d; changed = true }
        }
        if changed { datesRevision += 1; objectWillChange.send() }
    }

    // MARK: - Covers

    func fillCovers() {
        let urls = allComicURLs
        covers.removeAll(except: urls + recentComics.map(\.url))
        covers.fill(urls)
    }

    func clearImageCaches() {
        for f in (try? FileManager.default.contentsOfDirectory(at: ComicLoader.pageCacheDir, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: f)
        }
        covers.clear()
        grid.reloadCovers.send()
        fillCovers()
    }

    // MARK: - Opening

    static let comicContentTypes = FolderScanner.contentTypes

    func openFilePicker() {
        let panel = NSOpenPanel()
        panel.title = "Open Comic"
        panel.message = "Choose a CBZ, CBR, CB7, CBT or PDF file."
        panel.allowedContentTypes = Self.comicContentTypes
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importComics([url])
        Task { await load(url: url) }
    }

    /// Opens a comic from a list; previous and next comic then follow that list.
    func open(_ url: URL, from list: [URL]) {
        Task { await load(url, list: list) }
    }

    /// Opens a comic from the grid, with everything the grid shows as its list.
    func openFromGrid(_ url: URL) {
        open(url, from: section.hasGrid || isSearching ? content.comics.map(\.url) : readingOrder(around: catalog[url]))
    }

    /// Opens a comic that came from outside: previous and next follow the first
    /// gallery that holds it, in that gallery's order.
    func load(url: URL) async {
        let file = url.standardizedFileURL
        let home = galleries.first { $0.comics.contains(file) }
        await load(url, list: home.map(displayedOrder) ?? [])
    }

    /// The list to go on through from a comic opened on Home: its gallery, as shown there.
    func readingOrder(around comic: ComicRecord) -> [URL] {
        galleries.first { $0.comics.contains(comic.url) }.map(displayedOrder) ?? [comic.url]
    }

    func displayedOrder(of gallery: Gallery) -> [URL] {
        var options = displayOptions(of: .gallery(gallery.id))
        options.collapsed = []
        return makeContent(catalog.records(for: gallery.comics), options).comics.map(\.url)
    }

    private func load(_ url: URL, list: [URL]) async {
        loadID += 1
        let id = loadID
        errorMessage = nil
        guard FileManager.default.fileExists(atPath: url.path) else {
            isLoading = false
            setMissing(url, true)
            errorMessage = "“\(url.lastPathComponent)” is not there. It was moved or deleted, or its drive is not connected."
            return
        }
        setMissing(url, false)
        isLoading = true
        do {
            let comic = try await Task.detached(priority: .userInitiated) { try await ComicLoader.load(url: url) }.value
            guard id == loadID else { return }
            readingList = list
            readingIndex = list.firstIndex { Self.key($0) == Self.key(url) }
            openComic = comic
            lastOpenedURL = url
            ReadingPositionStore.markOpened(url)
            // "Unread" set by hand ends when the comic is opened again.
            if ReadingPositionStore.readStatusOverride(for: url) == .unread { ReadingPositionStore.setReadStatusOverride(nil, for: url) }
            addRecent(url)
        } catch {
            guard id == loadID else { return }
            errorMessage = "“\(url.lastPathComponent)” could not be opened. \(Self.reason(error, url))"
        }
        isLoading = false
    }

    /// Why a comic did not open, without the inner workings.
    private static func reason(_ error: Error, _ url: URL) -> String {
        guard ComicFormat.recognise(url) != nil else { return "It is damaged or not a comic." }
        if case ComicLoader.LoadError.extractionFailed = error { return "It may be damaged." }
        return error.localizedDescription
    }

    private func setMissing(_ url: URL, _ missing: Bool) {
        let r = catalog[url]
        guard r.isMissing != missing else { return }
        r.isMissing = missing
        statusUpdates.send(url)
        objectWillChange.send()
    }

    func closeComic() {
        openComic = nil
        if let lastOpenedURL { statusUpdates.send(lastOpenedURL) }
    }

    /// The comic before (-1) or after (+1) the open one, skipping files that are gone.
    func adjacentComicURL(offset: Int) -> URL? {
        guard let start = readingIndex, offset != 0 else { return nil }
        var i = start + offset
        while readingList.indices.contains(i) {
            if !catalog[readingList[i]].isMissing { return readingList[i] }
            i += offset.signum()
        }
        return nil
    }

    /// Opens the comic next to this one. It inherits the reading mode unless it has its own.
    func openAdjacentComic(offset: Int, currentMode: String) {
        guard let next = adjacentComicURL(offset: offset) else { return }
        if let lastOpenedURL { statusUpdates.send(lastOpenedURL) }
        if ReadingPositionStore.mode(for: next) == nil { ReadingPositionStore.save(mode: currentMode, for: next) }
        open(next, from: readingList)
    }

    // MARK: - Favorites

    /// One spelling per file, whichever way its URL was built.
    nonisolated static func key(_ url: URL) -> String { url.standardizedFileURL.path }

    func isFavorite(url: URL) -> Bool { favoritePaths.contains(url.path) || favoritePaths.contains(Self.key(url)) }

    func toggleFavorite(url: URL) { setFavorite([url], !isFavorite(url: url)) }

    /// Favorites all of them, or, when all are favorites already, none.
    func toggleFavorites(_ urls: [URL]) { setFavorite(urls, !urls.allSatisfy { isFavorite(url: $0) }) }

    func setFavorite(_ urls: [URL], _ favorite: Bool) {
        let keys = Set(urls.map(Self.key))
        var list = favoriteURLs
        if favorite {
            let have = Set(list.map(Self.key))
            list.insert(contentsOf: urls.filter { !have.contains(Self.key($0)) }, at: 0)
        } else {
            list.removeAll { keys.contains(Self.key($0)) }
        }
        guard list != favoriteURLs else { return }
        favoriteURLs = list
        saveFavorites()
    }

    private func loadFavorites() {
        guard let data = defaults.data(forKey: Keys.favorites), let stored = try? JSONDecoder().decode([String].self, from: data) else { return }
        // Early versions stored "file:///…", later ones plain paths.
        favoriteURLs = stored.compactMap { s in
            if let url = URL(string: s), url.scheme != nil { return url }
            return URL(fileURLWithPath: s)
        }
    }

    func saveFavorites() {
        if let data = try? JSONEncoder().encode(favoriteURLs.map(Self.key)) { defaults.set(data, forKey: Keys.favorites) }
    }

    // MARK: - Recents

    private static let recentsLimit = 40

    private func addRecent(_ url: URL) {
        let key = Self.key(url)
        guard recentComics.first.map({ Self.key($0.url) }) != key else { return }
        var list = recentComics.filter { Self.key($0.url) != key }
        list.insert(RecentComic(url: url.standardizedFileURL), at: 0)
        recentComics = Array(list.prefix(Self.recentsLimit))
        saveRecents()
    }

    func removeRecents(_ urls: Set<URL>) {
        let keys = Set(urls.map(Self.key))
        recentComics.removeAll { keys.contains(Self.key($0.url)) }
        saveRecents()
    }

    private func loadRecents() {
        guard let data = defaults.data(forKey: Keys.recents), let stored = try? JSONDecoder().decode([RecentComic].self, from: data) else { return }
        var seen = Set<String>()
        recentComics = stored.map { $0.url == $0.url.standardizedFileURL ? $0 : RecentComic(url: $0.url.standardizedFileURL) }
            .filter { seen.insert(Self.key($0.url)).inserted }
    }

    func saveRecents() {
        if let data = try? JSONEncoder().encode(recentComics) { defaults.set(data, forKey: Keys.recents) }
    }

    // MARK: - Read status

    func readingStatus(for url: URL) -> ReadingStatus { catalog[url].status }

    /// Marks comics finished, or unread, which also puts them back to page one. Undoable.
    func mark(_ urls: [URL], as status: ManualStatus) {
        struct Saved { let url: URL, override: ManualStatus?, page: Int, fraction: Double }
        let saved = urls.map {
            Saved(url: $0, override: ReadingPositionStore.readStatusOverride(for: $0),
                  page: ReadingPositionStore.page(for: $0), fraction: ReadingPositionStore.pageFraction(for: $0))
        }
        setOverrides(urls.map { ($0, status == .finished ? .finished : nil) })
        if status == .unread {
            for s in saved where s.page > 0 {
                ReadingPositionStore.save(page: 0, for: s.url)
                ReadingPositionStore.save(pageFraction: 0, for: s.url)
            }
        }
        refreshStatuses(urls)
        undoManager?.registerUndo(withTarget: self) { library in
            library.setOverrides(saved.map { ($0.url, $0.override) })
            for s in saved where s.page > 0 {
                ReadingPositionStore.save(page: s.page, for: s.url)
                ReadingPositionStore.save(pageFraction: s.fraction, for: s.url)
            }
            library.refreshStatuses(urls)
            library.undoManager?.registerUndo(withTarget: library) { $0.mark(urls, as: status) }
        }
        undoManager?.setActionName(status == .finished ? "Mark as Finished" : "Mark as Unread")
    }

    /// The store rewrites its whole list for every comic; long lists go in at once.
    private func setOverrides(_ changes: [(URL, ManualStatus?)]) {
        guard changes.count > 20 else {
            for (url, status) in changes { ReadingPositionStore.setReadStatusOverride(status, for: url) }
            return
        }
        let key = "readStatusOverrides"
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        for (url, status) in changes { all[Self.key(url)] = status?.rawValue }
        UserDefaults.standard.set(all, forKey: key)
        ReadingPositionStore.reloadFromDefaults()
    }

    private func refreshStatuses(_ urls: [URL]) {
        for url in urls { statusUpdates.send(url) }
        objectWillChange.send()
    }

    /// What "reset reading progress" removes. Bookmarks and status set by hand stay.
    nonisolated static let readingProgressKeys = [
        "readingPositions", "readingPageFractions", "scrollOffsets", "readingModes",
        "pageCounts", "scrollPagesPerRow", "recentComics", "lastOpened",
    ]

    nonisolated static func removeReadingProgress(from defaults: UserDefaults = .standard) {
        for k in readingProgressKeys { defaults.removeObject(forKey: k) }
        ReadingPositionStore.reloadFromDefaults()
    }

    func resetReadingProgress() {
        Self.removeReadingProgress(from: defaults)
        recentComics = []
        catalog.refreshAllStatuses()
        statusRevision += 1
        objectWillChange.send()
    }

    // MARK: - Home

    /// The comic to go on with: the last one opened that is not finished.
    var continueReading: ComicRecord? {
        let recent = catalog.records(for: recentComics.map(\.url)).filter { !$0.isMissing }
        return recent.first { if case .inProgress = $0.status { return true } else { return false } }
            ?? recent.first { $0.status == .unread }
    }

    /// The next unread issue of each series read lately, most recent series first.
    func upNext(limit: Int = 12) -> [ComicRecord] {
        let recent = catalog.records(for: recentComics.map(\.url))
        var series: [String: [ComicRecord]] = [:]
        let wanted = Set(recent.map(\.seriesID))
        for r in allComics where wanted.contains(r.seriesID) { series[r.seriesID, default: []].append(r) }
        var seen = Set<String>(), result: [ComicRecord] = []
        let current = continueReading?.url
        for r in recent where seen.insert(r.seriesID).inserted {
            let run = LibrarySort.byTitle(series[r.seriesID] ?? [])
            guard run.count > 1, let at = run.firstIndex(where: { $0.url == r.url }) else { continue }
            // Reading on from the furthest issue touched, not from an old one opened again.
            let furthest = run.lastIndex { $0.status != .unread } ?? at
            if let next = run[max(at, furthest)...].dropFirst().first(where: { $0.status == .unread && !$0.isMissing && $0.url != current }) {
                result.append(next)
            }
            if result.count == limit { break }
        }
        return result
    }

    func recentlyAdded(limit: Int = 20) -> [ComicRecord] {
        // The newest few, without sorting thousands.
        var newest: [ComicRecord] = []
        for r in allComics where !r.isMissing {
            guard let d = r.dateAdded else { continue }
            if newest.count == limit, let last = newest.last?.dateAdded, d <= last { continue }
            let at = newest.firstIndex { $0.dateAdded! < d } ?? newest.count
            newest.insert(r, at: at)
            if newest.count > limit { newest.removeLast() }
        }
        return newest
    }
}
