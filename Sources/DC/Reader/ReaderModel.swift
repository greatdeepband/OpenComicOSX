import AppKit
import Combine
import Metal

/// State and commands of an open comic. The canvas draws it, the controls bind
/// to it, and everything the reader remembers is saved from here.
@MainActor
final class ReaderModel: ObservableObject {
    let comic: Comic
    let title: ComicTitle
    let camera = ReaderCamera()
    let textures: PageTextures?
    weak var canvas: ReaderCanvasView?

    // Published only when they really change, so controls don't redraw per frame.
    @Published private(set) var page = 0
    @Published private(set) var shownPages: [Int] = [0]
    @Published private(set) var zoomPercent = 100
    @Published private(set) var endCard: CGRect?
    @Published private(set) var isAtEnd = false
    @Published private(set) var bookmarks: [Int] = []

    @Published private(set) var mode: ReadingMode
    @Published private(set) var isRTL: Bool
    @Published private(set) var fit: PageFit
    @Published private(set) var firstPageAlone: Bool
    @Published private(set) var background: ReaderBackground
    @Published private(set) var whitensPaper: Bool

    /// Panel-by-panel reading.
    @Published private(set) var isGuided = false
    private(set) var panelIndex = -1
    private var panels: [Int: [CGRect]] = [:]
    private var panelTasks: [Int: Task<[CGRect], Never>] = [:]

    /// Going past the last page asks for the next comic.
    var openNext: (() -> Void)?
    /// Something was read: the controls may get out of the way.
    var didRead: (() -> Void)?

    private var saveTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    var pageCount: Int { comic.pages.count }
    var isBookmarked: Bool { shownPages.contains(where: bookmarks.contains) }

    /// "3" or "2–3" when two pages are showing.
    var pageLabel: String {
        guard let first = shownPages.first, let last = shownPages.last, last > first else { return "\(page + 1)" }
        return "\(first + 1)–\(last + 1)"
    }

    init(comic: Comic) {
        self.comic = comic
        title = ComicTitle(url: comic.url)
        let url = comic.url, defaults = UserDefaults.standard
        mode = (ReadingPositionStore.mode(for: url) ?? defaults.string(forKey: Keys.mode)).flatMap(ReadingMode.init(rawValue:)) ?? .singlePage
        // A folder of manga stays right-to-left without marking each volume.
        isRTL = (ReadingPositionStore.readingDirection(for: url) ?? ReadingPositionStore.directionOfNeighbours(of: url) ?? "ltr") == "rtl"
        fit = defaults.string(forKey: Keys.fit).flatMap(PageFit.init(rawValue:)) ?? .page
        firstPageAlone = ReadingPositionStore.firstPageAlone(for: url)
        background = defaults.string(forKey: Keys.background).flatMap(ReaderBackground.init(rawValue:)) ?? .black
        whitensPaper = defaults.bool(forKey: Keys.whiten)
        bookmarks = ReadingPositionStore.bookmarks(for: url)
        textures = MTLCreateSystemDefaultDevice().flatMap { PageTextures(pages: comic.pages, device: $0) }

        let saved = ReadingPositionStore.page(for: url).clamped(to: 0...max(0, comic.pages.count - 1))
        startAt = (saved, CGFloat(ReadingPositionStore.pageFraction(for: url)))
        camera.setPages(comic.pages.map(\.naturalSize))
        if let width = defaults.object(forKey: Keys.column) as? Double { camera.setColumn(CGFloat(width)) }
        camera.configure(mode: mode, isRTL: isRTL, fit: fit, firstAlone: firstPageAlone)
        camera.restore(startAt)
        ReadingPositionStore.save(pageCount: comic.pages.count, for: url)
        ReadingPositionStore.markOpened(url)
        page = camera.currentPage; shownPages = camera.currentPages

        textures?.loadPreviews(around: saved)
        textures?.want(camera.wantedPages(ahead: mode.isDouble ? 2 : 3))
        for name in [NSApplication.willTerminateNotification, NSApplication.didResignActiveNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.saveNow() }
            })
        }
    }

    /// Where reading resumes, held until the canvas knows its size.
    private var startAt: (page: Int, fraction: CGFloat)
    private var hasStarted = false

    func viewportChanged(to size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        camera.resize(to: size)
        if !hasStarted {
            hasStarted = true
            camera.restore(startAt)
        }
        cameraChanged()
    }

    /// Call when the comic leaves the screen.
    func close() {
        saveNow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        panelTasks.values.forEach { $0.cancel() }
        textures?.close()
    }

    enum Keys {
        static let mode = "lastReadingMode", fit = "pageFit", background = "readerBackground", whiten = "whitenOldPaper", column = "scrollColumnWidth"
    }

    // MARK: - Camera changes

    /// Publishes what the camera now shows, and asks for pages it needs.
    func cameraChanged() {
        guard hasStarted else { return }
        let pages = camera.currentPages
        if pages != shownPages {
            shownPages = pages
            page = pages.first ?? 0
            if NSWorkspace.shared.isVoiceOverEnabled { NSAccessibility.post(element: NSApp.mainWindow as Any, notification: .announcementRequested, userInfo: [
                .announcement: "Page \(pageLabel) of \(pageCount)", .priority: NSAccessibilityPriorityLevel.medium.rawValue]) }
        }
        let atEnd = camera.isAtEndCard
        if atEnd != isAtEnd { isAtEnd = atEnd }
        let card = camera.endCardRect
        if card != endCard { endCard = card }
        let percent = Int(((mode.isVertical ? camera.column : camera.zoomTarget) * 100).rounded())
        if percent != zoomPercent { zoomPercent = percent }
        textures?.want(camera.wantedPages(ahead: mode.isDouble ? 2 : 3))
        saveSoon()
        canvas?.setNeedsRender()
    }

    // MARK: - Moving through the comic

    private var animates: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func next() { step(1) }
    func previous() { step(-1) }

    private func step(_ direction: Int) {
        didRead?()
        if isGuided, !mode.isVertical { stepPanel(direction); return }
        if direction > 0, isAtEnd { openNext?(); return }
        camera.turn(direction, animated: animates)
        cameraChanged()
    }

    /// Left and right as pressed, whichever way the comic reads.
    func turn(towardRight right: Bool) { right != isRTL ? next() : previous() }

    /// Space bar and Page Down: the rest of this page first, then the next.
    func advance(_ direction: Int) {
        if isGuided, !mode.isVertical { step(direction); return }
        didRead?()
        if direction > 0, isAtEnd { openNext?(); return }
        camera.advance(direction)
        if !animates { camera.settle() }
        cameraChanged()
    }

    func scrollLine(dx: CGFloat, dy: CGFloat) {
        didRead?()
        camera.nudge(dx: dx, dy: dy)
        cameraChanged()
    }

    func go(to page: Int, animated: Bool = true) {
        panelIndex = -1
        camera.go(toPage: page, animated: animated && animates)
        cameraChanged()
        if isGuided { Task { await showPanel(0) } }
    }

    // MARK: - Zoom

    func zoom(by factor: CGFloat, at point: CGPoint? = nil, animated: Bool = true) {
        let centre = CGPoint(x: camera.viewport.width / 2, y: camera.viewport.height / 2)
        camera.zoom(by: factor, at: point ?? centre, animated: animated && animates)
        cameraChanged()
    }

    func resetZoom() {
        camera.resetZoom(animated: animates)
        cameraChanged()
    }

    /// One image pixel per screen pixel.
    func zoomToActualSize() {
        guard let shown = camera.visiblePages().first(where: { $0.page == page }), let scale = canvas?.window?.backingScaleFactor else { return }
        zoom(by: comic.pages[shown.page].naturalSize.width / scale / shown.rect.width)
    }

    /// Double-click: into the panel under the pointer, or back out.
    func toggleZoom(at point: CGPoint) {
        if mode.isVertical {
            abs(camera.column - 1) > 0.02 ? resetZoom() : zoom(by: 1.6, at: point)
            return
        }
        if camera.isZoomed { resetZoom(); return }
        guard let hit = camera.page(at: point) else { return }
        Task {
            let found = await panels(of: hit.page)
            if let panel = PanelDetector.panel(at: hit.point, in: found) {
                camera.show(panel: panel, of: hit.page, animated: animates)
            } else {
                camera.zoom(by: 2.2, at: point, animated: animates)
            }
            cameraChanged()
        }
    }

    // MARK: - View options

    func set(mode new: ReadingMode) {
        guard new != mode else { return }
        if new.isVertical { isGuided = false }
        mode = new
        ReadingPositionStore.save(mode: new.rawValue, for: comic.url)
        UserDefaults.standard.set(new.rawValue, forKey: Keys.mode)
        reconfigure()
    }

    func set(rtl: Bool) {
        guard rtl != isRTL else { return }
        isRTL = rtl
        ReadingPositionStore.saveReadingDirection(rtl ? "rtl" : "ltr", for: comic.url)
        panels = [:]; panelTasks = [:]
        reconfigure()
    }

    func set(fit new: PageFit) {
        fit = new
        UserDefaults.standard.set(new.rawValue, forKey: Keys.fit)
        reconfigure()
    }

    func set(firstPageAlone new: Bool) {
        firstPageAlone = new
        ReadingPositionStore.save(firstPageAlone: new, for: comic.url)
        reconfigure()
    }

    func set(background new: ReaderBackground) {
        background = new
        UserDefaults.standard.set(new.rawValue, forKey: Keys.background)
        canvas?.setNeedsRender()
    }

    func set(whitensPaper new: Bool) {
        whitensPaper = new
        UserDefaults.standard.set(new, forKey: Keys.whiten)
        canvas?.setNeedsRender()
    }

    private func reconfigure() {
        camera.configure(mode: mode, isRTL: isRTL, fit: fit, firstAlone: firstPageAlone)
        cameraChanged()
        if isGuided { panelIndex = -1; Task { await showPanel(0) } }
    }

    // MARK: - Bookmarks

    func toggleBookmark(_ target: Int? = nil) {
        let page = target ?? shownPages.first(where: bookmarks.contains) ?? self.page
        ReadingPositionStore.toggleBookmark(page: page, for: comic.url)
        bookmarks = ReadingPositionStore.bookmarks(for: comic.url)
    }

    // MARK: - Panel by panel

    func toggleGuided() {
        isGuided.toggle()
        panelIndex = -1
        if isGuided {
            if mode.isVertical { set(mode: .singlePage) }
            Task { await showPanel(0) }
        } else {
            resetZoom()
        }
    }

    /// Panels of a page in reading order, worked out once per page.
    func panels(of page: Int) async -> [CGRect] {
        if let known = panels[page] { return known }
        let task = panelTasks[page] ?? {
            let source = comic.pages[page].source, rtl = isRTL
            let t = Task.detached(priority: .userInitiated) {
                guard let image = await PageDecoder.preview(source, pixels: 960) else { return [CGRect]() }
                return PanelDetector.panels(in: image, rtl: rtl)
            }
            panelTasks[page] = t
            return t
        }()
        let found = await task.value
        panels[page] = found
        panelTasks[page] = nil
        return found
    }

    /// Every stop on the pages now showing: their panels, or the whole page.
    private func stops() async -> [(page: Int, rect: CGRect)] {
        var out: [(Int, CGRect)] = []
        for p in camera.currentPages {
            let found = await panels(of: p)
            out += found.isEmpty ? [(p, CGRect(x: 0, y: 0, width: 1, height: 1))] : found.map { (p, $0) }
        }
        return out
    }

    private func stepPanel(_ direction: Int) {
        if isAtEnd {
            if direction > 0 { openNext?() } else { camera.turn(-1, animated: false); cameraChanged(); Task { await showPanel(.max) } }
            return
        }
        Task {
            let count = await stops().count
            let next = panelIndex + direction
            if (0..<count).contains(next) { await showPanel(next); return }
            guard camera.turn(direction, animated: false) else { return }
            canvas?.fadeIn()
            cameraChanged()
            if isAtEnd { panelIndex = -1 } else { await showPanel(direction > 0 ? 0 : .max, animated: false) }
        }
    }

    private func showPanel(_ index: Int, animated: Bool = true) async {
        let all = await stops()
        guard isGuided, !all.isEmpty else { return }
        panelIndex = index.clamped(to: 0...(all.count - 1))
        let stop = all[panelIndex]
        camera.show(panel: stop.rect, of: stop.page, animated: animated && animates, margin: stop.rect.width > 0.99 ? 1 : 0.94)
        cameraChanged()
        // Have the next page's panels ready before they're needed.
        if let last = shownPages.last, last + 1 < pageCount { _ = await panels(of: last + 1) }
    }

    // MARK: - Remembering

    private func saveSoon() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        guard hasStarted, pageCount > 0 else { return }
        saveTask?.cancel()
        if mode.isVertical { UserDefaults.standard.set(Double(camera.column), forKey: Keys.column) }
        let anchor = camera.anchor
        // Reaching the last page counts as finishing, even as half of a pair.
        let reachedEnd = isAtEnd || shownPages.contains(pageCount - 1)
        let newPage = reachedEnd ? pageCount - 1 : anchor.page
        if ReadingPositionStore.page(for: comic.url) != newPage { ReadingPositionStore.save(page: newPage, for: comic.url) }
        let fraction = mode.isVertical && !isAtEnd && newPage == anchor.page ? Double(anchor.fraction) : 0
        if abs(ReadingPositionStore.pageFraction(for: comic.url) - fraction) > 0.001 {
            ReadingPositionStore.save(pageFraction: fraction, for: comic.url)
        }
    }
}

enum ReaderBackground: String, CaseIterable {
    case black, grey, white

    var title: String { rawValue.capitalized }
    var level: Double { switch self { case .black: return 0; case .grey: return 0.16; case .white: return 0.96 } }
}
