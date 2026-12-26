import AppKit

/// What a key or menu item asks the reader to do beyond moving the page.
enum ReaderCommand {
    case close, previousComic, nextComic, overview, stickers, shortcuts, escape
}

/// Mouse, trackpad and keyboard.
extension ReaderCanvasView {
    struct Press {
        var start: CGPoint
        var startedAt: CFTimeInterval
        var last: CGPoint
        var kind: Kind = .undecided
        var hold: Timer?
        enum Kind { case undecided, pan, loupe, stickerDrag }
    }

    struct Swipe {
        enum Axis { case undecided, strip, pan, turn, ignore }
        var axis: Axis = .undecided
        var total: CGPoint = .zero
        var velocity: CGFloat = 0
        var lastTime: CFTimeInterval = 0
        var startSpread = 0
        var isActive = false
        var ignoresMomentum = false
        var fingers = 2
        var hasTurned = false
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    // MARK: - Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let p = point(event)
        pointerMoved?(p)
        if stickers.isActive { stickers.hover(at: model.camera.page(at: p)) }
    }

    override func mouseExited(with event: NSEvent) {
        if stickers.isActive { stickers.hover(at: nil) }
    }

    override func resetCursorRects() {
        if stickers.isActive { addCursorRect(bounds, cursor: .pointingHand) }
    }

    // MARK: - Click, hold, drag

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = point(event)
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        press?.hold?.invalidate()
        press = Press(start: p, startedAt: CACurrentMediaTime(), last: p)
        guard !stickers.isActive, model.endCard?.contains(p) != true else { return }
        let hold = Timer(timeInterval: 0.18, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.openLoupe() }
        }
        RunLoop.main.add(hold, forMode: .common)
        press?.hold = hold
    }

    private func openLoupe() {
        guard var p = press, p.kind == .undecided, model.camera.page(at: p.last) != nil else { return }
        p.kind = .loupe
        press = p
        loupe = LoupeState(centre: p.last)
        NSCursor.hide()
        setNeedsRender()
    }

    override func mouseDragged(with event: NSEvent) {
        guard var p = press else { return }
        let now = point(event)
        defer { p.last = now; press?.last = now }
        if p.kind == .undecided {
            guard hypot(now.x - p.start.x, now.y - p.start.y) > 5 else { return }
            if stickers.isActive {
                p.kind = .stickerDrag
                press = p
                stickers.beginDrag(from: self, event: event, at: model.camera.page(at: p.start))
                return
            }
            // A zoomed page is held and moved; one that fits can only be looked at closer.
            let room = model.camera.canPan
            if model.mode.isVertical || room.width > 1 || room.height > 1 {
                p.hold?.invalidate()
                p.kind = .pan
                press = p
                NSCursor.closedHand.push()
            } else if hypot(now.x - p.start.x, now.y - p.start.y) > 14 {
                p.hold?.invalidate()
                press?.last = now
                openLoupe()
                return
            }
        }
        switch p.kind {
        case .pan:
            model.camera.drag(dx: now.x - p.last.x, dy: now.y - p.last.y)
            model.cameraChanged()
        case .loupe:
            loupe?.centre = now
            setNeedsRender()
        default: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let p = press else { return }
        p.hold?.invalidate()
        press = nil
        switch p.kind {
        case .loupe:
            loupe?.isClosing = true
            NSCursor.unhide()
            setNeedsRender()
        case .pan: NSCursor.pop()
        case .stickerDrag: break
        case .undecided: click(at: p.start, event)
        }
    }

    private func click(at p: CGPoint, _ event: NSEvent) {
        if stickers.isActive {
            stickers.click(at: model.camera.page(at: p), extending: event.modifierFlags.contains(.shift))
            return
        }
        let edge = bounds.width * 0.33
        let middle = model.mode.isVertical || (p.x > edge && p.x < bounds.width - edge)
        if middle {
            clickedMiddle?()
            if event.clickCount == 2 { model.toggleZoom(at: p) }
        } else {
            model.turn(towardRight: p.x > bounds.midX)
        }
    }

    // MARK: - Scrolling

    override func scrollWheel(with event: NSEvent) {
        let p = point(event)
        if loupe != nil, event.momentumPhase.isEmpty {
            LoupeState.magnification *= 1 + event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.004 : 0.06)
            setNeedsRender()
            return
        }
        if event.modifierFlags.contains(.command) {
            guard event.momentumPhase.isEmpty else { return }
            let precise = event.hasPreciseScrollingDeltas
            model.zoom(by: exp(event.scrollingDeltaY * (precise ? 0.006 : 0.12)), at: p, animated: !precise)
            if event.phase.contains(.ended) { model.camera.endZoomGesture(); model.cameraChanged() }
            return
        }
        model.didRead?()
        guard event.hasPreciseScrollingDeltas else { wheel(event); return }
        if model.mode.isVertical {
            model.camera.drag(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY)
            model.cameraChanged()
        } else {
            swipe(event)
        }
    }

    /// A mouse wheel scrolls where there is something to scroll, and otherwise turns pages.
    private func wheel(_ event: NSEvent) {
        let dy = event.scrollingDeltaY, dx = event.scrollingDeltaX
        guard dy != 0 || dx != 0 else { return }
        if model.mode.isVertical {
            model.scrollLine(dx: 0, dy: dy.clamped(to: -8...8) * 55)
            return
        }
        let before = model.camera.panTarget
        model.camera.nudge(dx: dx * 40, dy: dy.clamped(to: -8...8) * 45)
        if model.camera.panTarget != before { model.cameraChanged(); lastWheelTurn = CACurrentMediaTime(); return }
        guard !model.camera.isZoomed, CACurrentMediaTime() - lastWheelTurn > 0.22 else { return }
        lastWheelTurn = CACurrentMediaTime()
        if dy != 0 { dy < 0 ? model.next() : model.previous() } else { model.turn(towardRight: dx < 0) }
    }

    /// Two fingers sideways carry the page along and let go of it on the next
    /// one. When zoomed in they move the page instead, until its edge is reached.
    private func swipe(_ event: NSEvent) {
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY, now = event.timestamp
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            swipe = Swipe()
            swipe.startSpread = Int(model.camera.positionTarget.rounded())
            swipe.lastTime = now
            swipe.fingers = fingersDown
            if event.phase.contains(.mayBegin) { return }
        }
        if !event.momentumPhase.isEmpty {
            if swipe.axis == .pan, !swipe.ignoresMomentum, model.camera.drag(dx: dx, dy: dy) { model.cameraChanged() }
            return
        }
        swipe.total.x += dx; swipe.total.y += dy
        if swipe.axis == .undecided, hypot(swipe.total.x, swipe.total.y) > 4 {
            let sideways = abs(swipe.total.x) > abs(swipe.total.y) * 1.2
            let room = model.camera.canPan
            if swipe.fingers >= 3 {
                swipe.axis = .turn
            } else if sideways, room.width < 1 || isAtEdge(movingBy: swipe.total.x, room) {
                swipe.axis = model.isGuided ? .turn : .strip
                swipe.isActive = swipe.axis == .strip
            } else if room.width > 1 || room.height > 1 {
                swipe.axis = .pan
            } else {
                swipe.axis = .turn
            }
            if swipe.axis == .strip { model.camera.dragStrip(by: swipe.total.x); model.cameraChanged() }
        } else {
            switch swipe.axis {
            case .strip:
                let dt = max(now - swipe.lastTime, 0.001)
                swipe.velocity = swipe.velocity * 0.6 + CGFloat(dx / dt) * 0.4
                model.camera.dragStrip(by: dx)
                model.cameraChanged()
            case .pan:
                if model.camera.drag(dx: dx, dy: dy) { model.cameraChanged() }
            case .turn: turnBySwipe()
            case .undecided, .ignore: break
            }
        }
        swipe.lastTime = now
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            if swipe.axis == .strip {
                let limit = model.isAtEnd
                model.camera.endStripDrag(from: swipe.startSpread, velocity: event.phase.contains(.cancelled) ? 0 : swipe.velocity)
                // Pulling on past the end card opens the next comic.
                if limit, swipe.startSpread == model.camera.spreadCount, abs(swipe.total.x) > 120, (swipe.total.x < 0) != model.isRTL { model.openNext?() }
                swipe.isActive = false
                model.cameraChanged()
            }
            swipe.ignoresMomentum = swipe.axis != .pan
        }
    }

    private func isAtEdge(movingBy dx: CGFloat, _ room: CGSize) -> Bool {
        let x = model.camera.panTarget.x
        return dx > 0 ? x >= room.width - 1 : x <= -room.width + 1
    }

    /// Gestures that turn once per swipe: three fingers for comics, up and down for pages.
    private func turnBySwipe() {
        guard !swipe.hasTurned else { return }
        let t = swipe.total
        if abs(t.x) > 50, abs(t.x) > abs(t.y) * 1.5 {
            swipe.hasTurned = true
            if swipe.fingers >= 3 { openAdjacentComic?(t.x > 0 ? -1 : 1) } else { model.turn(towardRight: t.x < 0) }
        } else if abs(t.y) > 60, abs(t.y) > abs(t.x) * 1.5, swipe.fingers < 3 {
            swipe.hasTurned = true
            t.y < 0 ? model.next() : model.previous()
        }
    }

    // Fingers on the trackpad are counted from its touch events. Asking a scroll
    // event for its touches raises an exception when a mouse utility made it.
    override func touchesBegan(with event: NSEvent) { countFingers(event) }
    override func touchesMoved(with event: NSEvent) { countFingers(event) }
    override func touchesEnded(with event: NSEvent) { countFingers(event) }
    override func touchesCancelled(with event: NSEvent) { fingersDown = 0 }

    private func countFingers(_ event: NSEvent) {
        fingersDown = event.touches(matching: .touching, in: self).count
        if swipe.axis == .undecided { swipe.fingers = max(swipe.fingers, fingersDown) }
    }

    // MARK: - Pinch

    override func magnify(with event: NSEvent) {
        pinch(by: 1 + event.magnification, at: point(event), ended: !event.phase.isDisjoint(with: [.ended, .cancelled]))
    }

    func pinch(by factor: CGFloat, at p: CGPoint, ended: Bool) {
        if factor > 0 { model.zoom(by: factor, at: p, animated: false) }
        if ended { model.camera.endZoomGesture(); model.cameraChanged() }
    }

    override func smartMagnify(with event: NSEvent) { model.toggleZoom(at: point(event)) }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags.isEmpty || flags == .shift else { return false }
        let line: CGFloat = event.isARepeat ? 90 : 110
        let scrolls = model.mode.isVertical || model.camera.canPan.height > 1
        NSCursor.setHiddenUntilMouseMoves(true)
        switch event.keyCode {
        case 123: model.mode.isVertical ? model.previous() : pan(or: false, dx: line)
        case 124: model.mode.isVertical ? model.next() : pan(or: true, dx: -line)
        case 125: scrolls && !model.isGuided ? model.scrollLine(dx: 0, dy: -line) : model.next()
        case 126: scrolls && !model.isGuided ? model.scrollLine(dx: 0, dy: line) : model.previous()
        case 49: model.advance(flags == .shift ? -1 : 1)
        case 121: model.advance(1)
        case 116: model.advance(-1)
        case 115: model.go(to: 0)
        case 119: model.go(to: model.pageCount - 1)
        case 36, 76: if model.isAtEnd { model.openNext?() } else { return false }
        case 53: return command?(.escape) ?? false
        case 51: return command?(.close) ?? false
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": model.turn(towardRight: false)
            case "d": model.turn(towardRight: true)
            case "w", "+", "=": model.zoom(by: 1.25)
            case "s", "-": model.zoom(by: 0.8); model.camera.endZoomGesture()
            case "0": model.resetZoom()
            case "1": model.set(mode: .singlePage)
            case "2": model.set(mode: .doublePage)
            case "3": model.set(mode: .verticalScroll)
            case "4": model.set(mode: .verticalDouble)
            case "r": model.set(rtl: !model.isRTL)
            case "b": model.toggleBookmark()
            case "g": model.toggleGuided()
            case "f": window?.toggleFullScreen(nil)
            case "q": return command?(.previousComic) ?? false
            case "e": return command?(.nextComic) ?? false
            case "z": return command?(.close) ?? false
            case "p": return command?(.overview) ?? false
            case "x": return command?(.stickers) ?? false
            case "?", "/": return command?(.shortcuts) ?? false
            default: return false
            }
        }
        return true
    }

    /// Left and right move a zoomed page sideways first, then turn it.
    private func pan(or right: Bool, dx: CGFloat) {
        let before = model.camera.panTarget.x
        if model.camera.canPan.width > 1, !model.isGuided {
            model.scrollLine(dx: dx, dy: 0)
            if abs(model.camera.panTarget.x - before) > 1 { return }
        }
        model.turn(towardRight: right)
    }

    // MARK: - Context menu

    override func rightMouseDown(with event: NSEvent) {
        let p = point(event)
        guard let hit = model.camera.page(at: p) else { return }
        let menu = NSMenu()
        func add(_ title: String, _ symbol: String, _ action: @escaping () -> Void) {
            let item = ClosureMenuItem(title: title, action: action)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        add("Cut Out Sticker", "scissors") { [stickers] in stickers.lift(at: hit) }
        menu.addItem(.separator())
        let marked = model.bookmarks.contains(hit.page)
        add(marked ? "Remove Bookmark" : "Bookmark Page \(hit.page + 1)", marked ? "bookmark.slash" : "bookmark") { [model] in model.toggleBookmark(hit.page) }
        if !model.mode.isVertical { add(model.camera.isZoomed ? "Zoom Out" : "Zoom to Panel", "arrow.up.left.and.arrow.down.right") { [model] in model.toggleZoom(at: p) } }
        menu.addItem(.separator())
        add("Copy Page", "doc.on.doc") { [model] in model.copyPage(hit.page) }
        add("Save Page As…", "square.and.arrow.down") { [model, weak self] in model.savePage(hit.page, over: self?.window) }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void
    init(title: String, action: @escaping () -> Void) {
        run = action
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("not used") }
    @objc private func fire() { run() }
}
