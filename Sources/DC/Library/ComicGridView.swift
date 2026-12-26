import AppKit
import Combine

/// The grid of covers. It lays out only what is on screen and reuses the cards,
/// so a gallery of a thousand comics scrolls like one of ten. It handles the
/// mouse and the keyboard itself, the way Finder's icon view does.
final class ComicGridView: NSView, NSDraggingSource {
    private let library: LibraryViewModel
    private var grid: GridState { library.grid }

    /// Comics that have a card, in order; those in collapsed series have none.
    private(set) var comics: [ComicRecord] = []
    private var urls: [URL] = []
    private var positions: [URL: Int] = [:]
    private var sections: [ComicSection] = []
    private(set) var layout_ = GridLayout(width: 800, targetCardWidth: 150, captionHeight: ComicCardView.captionHeight, counts: [], hasHeaders: false)
    private var targetWidth: CGFloat = CardWidth.standard
    private var hasHeaders: Bool { sections.first?.title != nil }

    private var cards: [Int: ComicCardView] = [:]
    private var headers: [Int: SeriesHeaderView] = [:]
    private var spareCards: [ComicCardView] = [], spareHeaders: [SeriesHeaderView] = []

    private let insertionMark = CALayer(), marquee = CALayer()
    private var subscriptions: Set<AnyCancellable> = []
    private var shownRevision = -1
    private var shownPlace: AnyHashable?
    private var scrollMemory: [AnyHashable: CGFloat] = [:]
    init(library: LibraryViewModel) {
        self.library = library
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        for l in [insertionMark, marquee] {
            l.zPosition = 10
            l.isHidden = true
            l.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
            layer?.addSublayer(l)
        }
        insertionMark.cornerRadius = 1.5
        marquee.borderWidth = 1
        registerForDraggedTypes([.fileURL])
        setAccessibilityRole(.list)
        setAccessibilityLabel("Comics")

        grid.$state.removeDuplicates().dropFirst().sink { [weak self] s in self?.showSelection(s) }.store(in: &subscriptions)
        grid.reloadCovers.sink { [weak self] in self?.cards.values.forEach { $0.forgetCover() } }.store(in: &subscriptions)
        grid.reveal.sink { [weak self] in self?.reveal($0) }.store(in: &subscriptions)
        grid.takeKeyboard.sink { [weak self] in self?.takeKeyboard() }.store(in: &subscriptions)
        // Everything the grid shows is fetched here, past SwiftUI, so results and
        // sizes follow the keyboard and the slider without the window updating around them.
        for change in [library.objectWillChange, library.search.objectWillChange, library.cardSize.objectWillChange] {
            change.sink { [weak self] in self?.setNeedsUpdate() }.store(in: &subscriptions)
        }
        setNeedsUpdate()
    }

    private var isUpdateWaiting = false
    private func setNeedsUpdate() {
        guard !isUpdateWaiting else { return }
        isUpdateWaiting = true
        // The change is announced before it happens.
        RunLoop.main.perform(inModes: [.common]) { [weak self] in MainActor.assumeIsolated { self?.update() } }
    }

    func update() {
        isUpdateWaiting = false
        guard library.section.hasGrid || library.search.isActive else { return }
        let content = library.content
        let place = (library.showsWholeLibrary ? "all" : library.section.storageKey) + (library.search.isActive ? " search" : "")
        #if OC_DRIVER
        let t = CACurrentMediaTime()
        defer { Self.showTime += (CACurrentMediaTime() - t) * 1000 }
        #endif
        show(content, revision: library.contentRevision, place: place, cardWidth: library.cardWidth)
        if grid.isEmpty != content.comics.isEmpty { grid.isEmpty = content.comics.isEmpty }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { !isReading }
    override var focusRingType: NSFocusRingType { get { .none } set {} }
    override var undoManager: UndoManager? { library.undoManager ?? super.undoManager }
    private var isReading: Bool { library.openComic != nil }
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    // MARK: - Contents

    /// Shows new contents. `place` names the list; going to another one starts at its last position.
    func show(_ content: LibraryContent, revision: Int, place: AnyHashable, cardWidth: CGFloat) {
        let isNewPlace = place != shownPlace, isNewWidth = cardWidth != targetWidth
        let isNewContent = revision != shownRevision || isNewPlace
        guard isNewContent || isNewWidth else { return refreshAll() }

        let moved = isNewPlace ? nil : Snapshot(self)
        let anchor = isNewPlace ? nil : scrollAnchor()
        if isNewPlace, let shownPlace { scrollMemory[shownPlace] = visibleRect.minY }

        if isNewContent {
            sections = content.sections
            comics = sections.flatMap { $0.isCollapsed ? [] : $0.comics }
            urls = comics.map(\.url)
            positions = Dictionary(urls.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            shownRevision = revision
            // What is no longer shown must not be acted on.
            var kept = grid.state
            kept.keep { positions[$0] != nil }
            if kept != grid.state { grid.state = kept }
            if let p = grid.preview, positions[p] == nil { grid.preview = nil }
        }
        shownPlace = place
        targetWidth = cardWidth
        relayout()
        if isNewPlace {
            scroll(toY: scrollMemory[place] ?? -topInset)
        } else if let anchor {
            restore(anchor)
        }
        tile()
        moved?.animate(to: self)
    }

    private func relayout() {
        let width = max(enclosingScrollView?.contentView.bounds.width ?? bounds.width, 200)
        layout_ = GridLayout(width: width, targetCardWidth: targetWidth, captionHeight: ComicCardView.captionHeight,
                             counts: sections.map { $0.isCollapsed ? 0 : $0.comics.count }, hasHeaders: hasHeaders)
        let visible = enclosingScrollView.map { $0.contentView.bounds.height - topInset } ?? 0
        setFrameSize(CGSize(width: width, height: max(layout_.height, visible)))
    }

    /// The window changed width.
    func widthDidChange() {
        guard let clip = enclosingScrollView?.contentView, clip.bounds.width != layout_.width || frame.height < clip.bounds.height - topInset else { return }
        let columns = layout_.columns, anchor = scrollAnchor()
        let before = Snapshot(self)
        relayout()
        if let anchor { restore(anchor) }
        tile()
        if columns != layout_.columns, !inLiveResize { before?.animate(to: self) }
    }

    // MARK: - Tiling

    /// Gives every card on screen a view, and takes back the ones that have left.
    func tile() {
        let screen = visibleRect
        guard screen.height > 0 else { return }
        // Half a screen more on both sides, so a flick finds its covers loading already.
        let margin = screen.height * 0.5
        let wanted = layout_.cards(from: screen.minY - margin, to: screen.maxY + margin)
        for (i, card) in cards where !wanted.contains(i) || card.content?.url != urls[safe: i] {
            cards[i] = nil
            card.stopLoading()
            card.isHidden = true
            spareCards.append(card)
        }
        let selected = grid.selection
        // Asked for from the bottom up: the newest request is served first.
        for i in wanted.reversed() {
            let card = cards[i] ?? takeCard(i)
            let f = layout_.frame(i)
            if card.frame != f { card.frame = f }
            card.index = i
            card.isSelected = selected.contains(urls[i])
            card.show(CardContent(comics[i], library: library, inSeries: isInSeries(i)), store: library.covers)
            card.loadCover()
        }

        let bands = hasHeaders ? layout_.headers(from: screen.minY - margin, to: screen.maxY + margin) : []
        for (i, h) in headers where !bands.contains(i) { headers[i] = nil; h.isHidden = true; spareHeaders.append(h) }
        for i in bands {
            let h = headers[i] ?? takeHeader(i), s = sections[i]
            h.frame = layout_.headerFrame(i)
            h.content = .init(id: s.id, title: s.title ?? "", volume: s.volume, count: s.comics.count,
                              finished: s.comics.count { $0.status == .finished }, isCollapsed: s.isCollapsed)
        }
        setHovered(pointer: window?.mouseLocationOutsideOfEventStream)
        #if OC_DRIVER
        noteProgress()
        #endif
    }

    private func isInSeries(_ i: Int) -> Bool {
        hasHeaders && sections[layout_.sections.lastIndex { $0.first <= i && $0.count > 0 } ?? 0].id != ComicSection.singlesID
    }

    private func takeCard(_ i: Int) -> ComicCardView {
        let card = spareCards.popLast() ?? {
            let c = ComicCardView(frame: .zero)
            c.onPress = { [weak self, weak c] in if let url = c?.content?.url { self?.library.openFromGrid(url) } }
            c.onFavorite = { [weak self, weak c] in if let url = c?.content?.url { self?.library.toggleFavorites([url]) } }
            c.onMenu = { [weak self, weak c] in
                guard let self, let c, let url = c.content?.url else { return }
                self.select(only: url)
                self.menu(for: [url]).popUp(positioning: nil, at: CGPoint(x: c.frame.midX, y: c.frame.midY), in: self)
            }
            addSubview(c)
            return c
        }()
        card.isHidden = false
        card.isHovered = false
        cards[i] = card
        return card
    }

    private func takeHeader(_ i: Int) -> SeriesHeaderView {
        let h = spareHeaders.popLast() ?? {
            let h = SeriesHeaderView(frame: .zero)
            h.onToggle = { [weak self, weak h] all in if let id = h?.content?.id { self?.library.toggleCollapsed(id, all: all) } }
            addSubview(h)
            return h
        }()
        h.isHidden = false
        headers[i] = h
        return h
    }

    private func refresh(_ url: URL) {
        guard let i = positions[url], let card = cards[i] else { return }
        // The record is updated by the library's own subscription, which may run after this one.
        DispatchQueue.main.async { [self] in
            guard card.content?.url == url, comics.indices.contains(i) else { return }
            card.show(CardContent(comics[i], library: library, inSeries: isInSeries(i)), store: library.covers)
        }
    }

    private func refreshAll() {
        for (i, card) in cards where comics.indices.contains(i) {
            card.show(CardContent(comics[i], library: library, inSeries: isInSeries(i)), store: library.covers)
        }
    }

    private func showSelection(_ s: GridSelection) {
        for card in cards.values { card.isSelected = card.content.map { s.selected.contains($0.url) } ?? false }
    }

    // MARK: - Scrolling

    private var topInset: CGFloat { enclosingScrollView?.contentInsets.top ?? 0 }
    /// The part not covered by the toolbar.
    private var clearRect: CGRect {
        guard let scroll = enclosingScrollView else { return bounds }
        let b = scroll.contentView.bounds, i = scroll.contentInsets
        return CGRect(x: b.minX, y: b.minY + i.top, width: b.width, height: b.height - i.top - i.bottom)
    }

    private func scroll(toY y: CGFloat) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        let lowest = max(-topInset, frame.height - clip.bounds.height + scroll.contentInsets.bottom)
        clip.setBoundsOrigin(CGPoint(x: 0, y: min(max(y, -topInset), lowest)))
        scroll.reflectScrolledClipView(clip)
    }

    /// What should stay put when the layout changes: the focused card if it is on screen, else the first one.
    private func scrollAnchor() -> (url: URL, y: CGFloat)? {
        let clear = clearRect
        guard clear.height > 0, !urls.isEmpty, clear.minY > 1 else { return nil }
        if let f = grid.state.focus, let i = positions[f], layout_.frame(i).intersects(clear) { return (f, layout_.frame(i).minY - clear.minY) }
        guard let i = layout_.cards(from: clear.minY, to: clear.maxY).first(where: { layout_.frame($0).midY > clear.minY }) else { return nil }
        return (urls[i], layout_.frame(i).minY - clear.minY)
    }

    private func restore(_ anchor: (url: URL, y: CGFloat)) {
        guard let i = positions[anchor.url] else { return scroll(toY: visibleRect.minY) }
        scroll(toY: layout_.frame(i).minY - anchor.y - topInset)
    }

    /// Scrolls just enough to show a card whole.
    private func scrollToCard(_ i: Int, centered: Bool = false) {
        let f = layout_.frame(i).insetBy(dx: 0, dy: -12), clear = clearRect
        if clear.minY <= f.minY && f.maxY <= clear.maxY { return }
        if centered { scroll(toY: f.midY - clear.height / 2 - topInset) }
        else if f.minY < clear.minY { scroll(toY: f.minY - topInset) }
        else { scroll(toY: f.maxY - clear.height - topInset) }
        tile()
    }

    private func reveal(_ url: URL) {
        if positions[url] == nil, let s = sections.first(where: { $0.isCollapsed && $0.comics.contains { $0.url == url } }) {
            library.toggleCollapsed(s.id, all: false)
            DispatchQueue.main.async { [self] in if positions[url] != nil { reveal(url) } }
            return
        }
        guard let i = positions[url] else { return }
        select(only: url)
        scrollToCard(i, centered: true)
    }

    func takeKeyboard() {
        guard let window, window.firstResponder !== self, !isReading else { return }
        window.makeFirstResponder(self)
    }

    /// While the scroll bar is dragged, say where in the list we are.
    func scrollBarMoved(done: Bool) {
        guard !done else { grid.jump = nil; return }
        let clear = clearRect
        guard let i = layout_.cards(from: clear.minY, to: clear.maxY).first else { return }
        let r = comics[i]
        grid.jump = [r.title.short, r.title.year].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: - Selecting

    private func select(only url: URL) {
        var s = grid.state
        s.click(url, in: urls)
        grid.state = s
    }

    private func move(to i: Int, extend: Bool) {
        guard urls.indices.contains(i) else { return }
        var s = grid.state
        s.move(to: urls[i], in: urls, extend: extend)
        grid.state = s
        scrollToCard(i)
        if grid.preview != nil { grid.preview = urls[i] }
        if let card = cards[i] { NSAccessibility.post(element: card, notification: .focusedUIElementChanged) }
    }

    /// Selected comics in the order shown.
    private var selectedInOrder: [URL] {
        let s = grid.selection
        return s.count < 2 ? Array(s) : library.content.comics.map(\.url).filter(s.contains)
    }

    // MARK: - Mouse

    private enum Press { case none, card(Int, wasSelected: Bool), empty(CGPoint, base: Set<URL>), heart(Int) }
    private var press = Press.none
    private var pressedAt = CGPoint.zero

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard !isReading else { return }
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        pressedAt = p
        let command = event.modifierFlags.contains(.command), shift = event.modifierFlags.contains(.shift)
        guard let i = layout_.card(at: p), hits(i, p) else {
            if !command && !shift { grid.selection = [] }
            press = .empty(p, base: grid.selection)
            return
        }
        if let card = cards[i], card.convert(card.heartRect, to: self).insetBy(dx: -4, dy: -4).contains(p) {
            press = .heart(i)
            return
        }
        let url = urls[i]
        if event.clickCount == 2 {
            press = .none
            library.openFromGrid(url)
            return
        }
        press = .card(i, wasSelected: grid.selection.contains(url) && !command && !shift)
        // A press on a selected card may start dragging all of them; the click counts on release.
        if case .card(_, wasSelected: true) = press { return }
        var s = grid.state
        s.click(url, in: urls, command: command, shift: shift)
        grid.state = s
    }

    /// The empty space above a short cover belongs to the grid, not to the card.
    private func hits(_ i: Int, _ p: CGPoint) -> Bool {
        guard let card = cards[i] else { return true }
        let q = CGPoint(x: p.x - card.frame.minX, y: p.y - card.frame.minY)
        return card.coverRect.insetBy(dx: -4, dy: -4).contains(q) || q.y > card.coverRect.maxY
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        switch press {
        case .card(let i, _):
            guard hypot(p.x - pressedAt.x, p.y - pressedAt.y) > 5, urls.indices.contains(i) else { return }
            press = .none
            beginDrag(from: i, event)
        case .empty(let start, let base):
            autoscroll(with: event)
            let q = convert(event.locationInWindow, from: nil)
            let r = CGRect(x: min(start.x, q.x), y: min(start.y, q.y), width: abs(q.x - start.x), height: abs(q.y - start.y))
            guard r.width > 3 || r.height > 3 else { return }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                marquee.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
                marquee.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.6).cgColor
            }
            marquee.frame = r
            marquee.isHidden = false
            grid.selection = base.union(layout_.cards(in: r).map { urls[$0] })
        case .none, .heart:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { press = .none; marquee.isHidden = true }
        let p = convert(event.locationInWindow, from: nil)
        switch press {
        case .card(let i, wasSelected: true) where urls.indices.contains(i): select(only: urls[i])
        case .heart(let i) where urls.indices.contains(i) && layout_.card(at: p) == i: library.toggleFavorites([urls[i]])
        default: break
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) { setHovered(pointer: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { setHovered(pointer: nil) }

    private func setHovered(pointer: CGPoint?) {
        let p = pointer.map { convert($0, from: nil) }
        let i = p.flatMap { visibleRect.contains($0) && !isReading ? layout_.card(at: $0) : nil }
        for (k, card) in cards { card.isHovered = k == i }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard !isReading else { return nil }
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        guard let i = layout_.card(at: p), hits(i, p) else { return ComicMenu.background(library) }
        if !grid.selection.contains(urls[i]) { select(only: urls[i]) }
        return menu(for: selectedInOrder)
    }

    private func menu(for urls: [URL]) -> NSMenu { ComicMenu.comics(urls, library: library) }

    // MARK: - Keyboard

    private var typed = "", typedAt = Date.distantPast

    override func keyDown(with event: NSEvent) {
        guard !isReading else { return super.keyDown(with: event) }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let extend = flags.contains(.shift)
        let focus = grid.state.focus.flatMap { positions[$0] }
        func arrow(_ d: GridLayout.Direction) {
            guard let focus else { return move(to: layout_.cards(from: clearRect.minY, to: clearRect.maxY).first ?? 0, extend: false) }
            move(to: layout_.neighbour(of: focus, d), extend: extend)
        }
        switch (event.keyCode, flags.subtracting(.shift)) {
        case (123, []): arrow(.left)
        case (124, []): arrow(.right)
        case (125, []): arrow(.down)
        case (126, []): arrow(.up)
        case (125, .command), (36, []), (76, []): openSelection()
        case (53, []): escape()
        case (51, []), (117, []), (51, .command): removeSelection()
        case (115, []): scroll(toY: -topInset); tile()
        case (119, []): scroll(toY: .greatestFiniteMagnitude); tile()
        case (116, []): scroll(toY: visibleRect.minY - clearRect.height * 0.9); tile()
        case (121, []): scroll(toY: visibleRect.minY + clearRect.height * 0.9); tile()
        case (49, []) where typed.isEmpty || Date().timeIntervalSince(typedAt) > Self.typingPause: togglePreview()
        default:
            guard flags.subtracting(.shift).isEmpty, let c = event.characters, let first = c.unicodeScalars.first,
                  first.value >= 32, !(0xF700...0xF8FF).contains(first.value) else { return super.keyDown(with: event) }
            type(c)
        }
    }

    private static let typingPause = 1.0

    private func type(_ c: String) {
        typed = Date().timeIntervalSince(typedAt) > Self.typingPause ? c : typed + c
        typedAt = Date()
        let all = library.content.comics
        let here = grid.state.focus.map { library.catalog[$0] } ?? comics[safe: layout_.cards(from: clearRect.minY, to: clearRect.maxY).first ?? 0]
        let hit = TypeSelect.match(typed, in: all, from: here)
        if let hit { reveal(hit.url) }
        grid.jump = hit.map { "\(typed)  →  \($0.title.short)" } ?? "\(typed)  –  nothing found"
        let stamp = typedAt
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in if self?.typedAt == stamp { self?.grid.jump = nil } }
    }

    private func openSelection() {
        if let url = grid.state.focus.flatMap({ grid.selection.contains($0) ? $0 : nil }) ?? selectedInOrder.first {
            grid.preview = nil
            library.openFromGrid(url)
        }
    }

    private func togglePreview() {
        if grid.preview != nil { grid.preview = nil; return }
        grid.preview = grid.state.focus.flatMap { grid.selection.contains($0) ? $0 : nil } ?? selectedInOrder.first
    }

    private func escape() {
        if grid.preview != nil { grid.preview = nil }
        else if !grid.selection.isEmpty { grid.selection = [] }
        else if library.search.isActive { library.searchQuery = "" }
    }

    private func removeSelection() {
        let going = grid.selection
        guard !going.isEmpty else { return NSSound.beep() }
        // Leave the keyboard on the next card that stays.
        let last = going.compactMap { positions[$0] }.max() ?? 0
        let next = urls[min(last + 1, urls.count)...].first ?? urls[..<min(last, urls.count)].last { !going.contains($0) }
        library.remove(going, from: library.removalPlace)
        if let next { var s = grid.state; s.click(next, in: urls); grid.state = s }
    }

    @objc override func selectAll(_ sender: Any?) {
        guard !isReading else { return }
        grid.selection = Set(urls)
    }

    @objc func copy(_ sender: Any?) {
        let urls = selectedInOrder
        guard !urls.isEmpty, !isReading else { return }
        ComicMenu.copy(urls)
    }

    // MARK: - Dragging out and reordering

    private func beginDrag(from i: Int, _ event: NSEvent) {
        let dragged = selectedInOrder.isEmpty ? [urls[i]] : selectedInOrder
        grid.dragged = dragged
        // The pressed card first, a few behind it; hundreds of pictures would only blur.
        let shown = ([urls[i]] + dragged.filter { $0 != urls[i] })
        let items = shown.enumerated().map { n, url -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            if n < 12, let k = positions[url], let card = cards[k], let image = card.image {
                let r = card.coverRect.offsetBy(dx: card.frame.minX, dy: card.frame.minY)
                item.setDraggingFrame(r, contents: NSImage(cgImage: image, size: r.size))
            } else {
                item.setDraggingFrame(layout_.frame(i), contents: nil)
            }
            return item
        }
        let session = beginDraggingSession(with: items, event: event, source: self)
        session.draggingFormation = .pile
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.move, .copy, .generic] : .copy
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { grid.dragged = [] }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingSource as? ComicGridView === self {
            guard library.canReorder else { return [] }
            showInsertion(at: layout_.insertion(at: convert(sender.draggingLocation, from: nil)))
            return .move
        }
        if sender.draggingSource == nil { grid.isDropTarget = true; return .copy }
        return []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { insertionMark.isHidden = true; grid.isDropTarget = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { insertionMark.isHidden = true; grid.isDropTarget = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let p = convert(sender.draggingLocation, from: nil)
        if sender.draggingSource as? ComicGridView === self { return drop(grid.dragged, at: p) }
        let files = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        library.addComicsOrFolders(files, toGallery: library.isSearching ? nil : library.section.galleryID)
        return !files.isEmpty
    }

    @discardableResult
    func drop(_ dragged: [URL], at p: CGPoint) -> Bool {
        guard library.canReorder, let id = library.section.galleryID, !dragged.isEmpty else { return false }
        library.moveComics(dragged, in: id, before: urls[safe: layout_.insertion(at: p)])
        return true
    }

    private func showInsertion(at i: Int) {
        guard layout_.count > 0 else { return }
        let atEnd = i >= layout_.count, f = layout_.frame(atEnd ? layout_.count - 1 : i)
        effectiveAppearance.performAsCurrentDrawingAppearance { insertionMark.backgroundColor = NSColor.controlAccentColor.cgColor }
        insertionMark.frame = CGRect(x: (atEnd ? f.maxX + GridLayout.gap / 2 : f.minX - GridLayout.gap / 2) - 1.5, y: f.minY, width: 3, height: layout_.coverHeight)
        insertionMark.isHidden = false
    }

    // MARK: - Accessibility

    override func accessibilityChildren() -> [Any]? {
        var order: [(CGFloat, CGFloat, NSView)] = headers.values.map { ($0.frame.minY, 0, $0) }
        order += cards.values.map { ($0.frame.minY, $0.frame.minX, $0) }
        return order.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }

    // MARK: - Moving smoothly

    /// Remembers where the visible cards were, and slides them from there to where they are now.
    private struct Snapshot {
        private var frames: [URL: CGRect] = [:]

        init?(_ view: ComicGridView) {
            guard !view.reduceMotion, view.window?.isVisible == true, !view.isReading else { return nil }
            let origin = view.visibleRect.origin
            for card in view.cards.values where card.frame.intersects(view.visibleRect) {
                if let url = card.content?.url { frames[url] = card.frame.offsetBy(dx: -origin.x, dy: -origin.y) }
            }
        }

        func animate(to view: ComicGridView) {
            guard !frames.isEmpty else { return }
            let screen = view.visibleRect
            for card in view.cards.values where card.frame.intersects(screen) {
                guard let url = card.content?.url, let layer = card.layer else { continue }
                let now = card.frame.offsetBy(dx: -screen.minX, dy: -screen.minY)
                if let was = frames[url] {
                    guard was != now else { continue }
                    // Layers of views scale around their corner.
                    var t = CATransform3DMakeTranslation(was.minX - now.minX, was.minY - now.minY, 0)
                    t = CATransform3DScale(t, was.width / max(now.width, 1), was.height / max(now.height, 1), 1)
                    let a = CASpringAnimation(perceptualDuration: 0.32, bounce: 0)
                    a.keyPath = "transform"
                    a.fromValue = t
                    a.toValue = CATransform3DIdentity
                    a.duration = a.settlingDuration
                    layer.add(a, forKey: "move")
                } else {
                    let a = CABasicAnimation(keyPath: "opacity")
                    a.fromValue = 0
                    a.duration = 0.2
                    layer.add(a, forKey: "appear")
                }
            }
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
