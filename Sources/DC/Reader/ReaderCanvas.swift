import AppKit
import Metal
import QuartzCore
import SwiftUI

/// The page area. One window-sized Metal layer: whatever the zoom or the length
/// of the comic, only the pixels on screen are drawn, and only when something
/// changes.
final class ReaderCanvasView: NSView {
    let model: ReaderModel
    let stickers: StickerSession
    private let metal = CAMetalLayer()
    private let renderer: PageRenderer?
    private var clock: FrameClock?
    private weak var enteredWindow: NSWindow?
    private var needsRender = false
    private var lastTick: CFTimeInterval = 0
    private var fadeStart: CFTimeInterval = 0
    /// GPU time of the last sharp frame; decides whether motion can stay sharp.
    private var gpuTime: CFTimeInterval = 0

    #if OC_DRIVER
    private var frameTimes: [Double] = []
    #endif

    // Gesture state, used by ReaderCanvas+Input.
    var press: Press?
    var loupe: LoupeState?
    var swipe = Swipe()
    var fingersDown = 0
    var lastWheelTurn: CFTimeInterval = 0
    var tracking: NSTrackingArea?

    /// The pointer moved; y is measured from the top.
    var pointerMoved: ((CGPoint) -> Void)?
    var clickedMiddle: (() -> Void)?
    var openAdjacentComic: ((Int) -> Void)?
    var command: ((ReaderCommand) -> Bool)?

    struct LoupeState {
        var centre: CGPoint
        var opacity: CGFloat = 0
        var isClosing = false
        static let radius: CGFloat = 270
        static var magnification: CGFloat {
            get { let m = UserDefaults.standard.double(forKey: "loupeMagnification"); return m > 0 ? m : 1.45 }
            set { UserDefaults.standard.set(Double(newValue.clamped(to: 1.15...5)), forKey: "loupeMagnification") }
        }
    }

    init(model: ReaderModel, stickers: StickerSession) {
        self.model = model
        self.stickers = stickers
        renderer = model.textures.flatMap { PageRenderer(device: $0.device) }
        super.init(frame: .zero)
        metal.device = model.textures?.device
        metal.pixelFormat = .bgra8Unorm
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.framebufferOnly = true
        metal.isOpaque = true
        metal.needsDisplayOnBoundsChange = false
        metal.backgroundColor = CGColor(gray: 0, alpha: 1)
        wantsLayer = true
        allowedTouchTypes = [.indirect]
        layerContentsRedrawPolicy = .never
        model.canvas = self
        model.textures?.onReady = { [weak self] _ in self?.setNeedsRender() }
        stickers.onChange = { [weak self] in self?.setNeedsRender() }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        #if OC_DRIVER
        installDriverHooks()
        #endif
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func makeBackingLayer() -> CALayer { metal }
    override func accessibilityLabel() -> String? { "\(model.title.short), page \(model.pageLabel) of \(model.pageCount)" }

    // MARK: - Window and size

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        clock?.stop()
        clock = nil
        if let window { TitleBarKeeper.enter(window) }
        if let old = enteredWindow { TitleBarKeeper.leave(old) }
        enteredWindow = window
        guard let window else { return }
        clock = FrameClock(view: self) { [weak self] in self?.tick($0) }
        window.acceptsMouseMovedEvents = true
        window.makeFirstResponder(self)
        // Opened from Home, the button that was pressed gets the keyboard back as SwiftUI finishes the update.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.firstResponder !== self else { return }
            window.makeFirstResponder(self)
        }
        matchScreen()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        matchScreen()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        guard changed else { return }
        matchScreen()
        model.viewportChanged(to: newSize)
        if window != nil { render(inStepWithWindow: true) }
    }

    /// Each display has its own pixel density; the layer follows the one it's on.
    private func matchScreen() {
        let scale = window?.backingScaleFactor ?? 2
        metal.contentsScale = scale
        let size = CGSize(width: max(1, (bounds.width * scale).rounded()), height: max(1, (bounds.height * scale).rounded()))
        if metal.drawableSize != size { metal.drawableSize = size }
        setNeedsRender()
    }

    // MARK: - Frames

    func setNeedsRender() {
        needsRender = true
        clock?.start()
    }

    /// Eases a page in after a cut, as when guided reading changes page.
    func fadeIn() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        fadeStart = CACurrentMediaTime()
        setNeedsRender()
    }

    private func tick(_ now: CFTimeInterval) {
        #if OC_DRIVER
        let began = CACurrentMediaTime()
        defer { frameTimes.append((CACurrentMediaTime() - began) * 1000) }
        #endif
        let dt = lastTick == 0 ? 1 / 60 : (now - lastTick).clamped(to: 0.001...0.05)
        lastTick = now
        let wasMoving = model.camera.isMoving
        if model.camera.tick(dt) { needsRender = true; model.cameraChanged() } else if wasMoving { needsRender = true }
        if stickers.tick(dt) { needsRender = true }
        if tickLoupe(dt) { needsRender = true }
        guard needsRender else {
            lastTick = 0
            clock?.pause()
            return
        }
        needsRender = false
        render()
    }

    private func tickLoupe(_ dt: CGFloat) -> Bool {
        guard var l = loupe else { return false }
        let target: CGFloat = l.isClosing ? 0 : 1
        guard l.opacity != target else { return false }
        l.opacity = (l.opacity + (l.isClosing ? -dt : dt) / 0.1).clamped(to: 0...1)
        loupe = l.isClosing && l.opacity == 0 ? nil : l
        return true
    }

    private func render(inStepWithWindow: Bool = false) {
        guard let renderer, let textures = model.textures, bounds.width > 1 else { return }
        metal.presentsWithTransaction = inStepWithWindow
        guard let drawable = metal.nextDrawable(), let commands = renderer.queue.makeCommandBuffer() else { setNeedsRender(); return }
        let now = CACurrentMediaTime()
        let scale = metal.contentsScale
        let moving = model.camera.isMoving || swipe.isActive
        let fast = moving && gpuTime > 0.005
        let fade = fadeStart > 0 ? Float((now - fadeStart) / 0.18).clamped(to: 0...1) : 1
        if fade < 1 { needsRender = true } else { fadeStart = 0 }

        func quads(_ transform: (CGRect) -> CGRect, clip: SIMD4<Float> = .zero, opacity: Float = 1) -> [PageRenderer.Quad] {
            var out: [PageRenderer.Quad] = []
            for placed in model.camera.visiblePages() {
                let rect = transform(placed.rect)
                var u = PageRenderer.PageUniforms()
                // Whole pixels at rest, so straight lines in the art stay straight.
                let snap: (CGFloat) -> Float = { moving ? Float($0 * scale) : Float(($0 * scale).rounded()) }
                let x = snap(rect.minX), y = snap(rect.minY)
                u.rect = [x, y, snap(rect.maxX) - x, snap(rect.maxY) - y]
                u.clip = clip
                u.fast = fast ? 1 : 0
                if model.whitensPaper, let paper = textures.paper[placed.page] { u.black = paper.black; u.white = paper.white }
                if model.isGuided, model.camera.focus != nil || model.panelIndex >= 0 {
                    let spot = model.camera.focus.flatMap { $0.page == placed.page ? $0.rect : nil }
                    u.spotlight = spot.map { [Float($0.minX), Float($0.minY), Float($0.width), Float($0.height)] } ?? [2, 2, 0, 0]
                    u.dim = model.camera.focus.map { $0.rect.width > 0.99 && $0.rect.height > 0.99 } == true ? 0 : 0.82
                }
                u.dim = max(u.dim, stickers.dimming)
                if stickers.dimming > 0 { u.spotlight = [2, 2, 0, 0] }

                let page = textures.full[placed.page]
                let age = page.map { Float((now - $0.readyAt) / 0.12).clamped(to: 0...1) } ?? 0
                if age < 1 {
                    if page != nil { needsRender = true }
                    u.opacity = opacity * fade
                    if let small = textures.small[placed.page] {
                        out.append(.init(texture: small, uniforms: u))
                    } else if let blank = textures.blank {
                        out.append(.init(texture: blank, uniforms: u))
                    }
                }
                if let page {
                    u.opacity = opacity * fade * age
                    out.append(.init(texture: page.texture, uniforms: u))
                }
                for cut in stickers.quads(on: placed.page, pageRect: rect) {
                    var s = PageRenderer.PageUniforms()
                    s.rect = [Float(cut.rect.minX * scale), Float(cut.rect.minY * scale), Float(cut.rect.width * scale), Float(cut.rect.height * scale)]
                    s.opacity = opacity * cut.opacity
                    s.clip = clip
                    s.cutout = 1
                    out.append(.init(texture: cut.texture, uniforms: s))
                }
            }
            return out
        }

        var lens: PageRenderer.Loupe?
        if let l = loupe {
            let m = LoupeState.magnification, c = l.centre
            let radius = LoupeState.radius * (0.9 + 0.1 * l.opacity)
            let centre = SIMD2<Float>(Float(c.x * scale), Float(c.y * scale))
            lens = .init(centre: centre, radius: Float(radius * scale), opacity: Float(l.opacity), quads: quads({
                CGRect(x: c.x + ($0.minX - c.x) * m, y: c.y + ($0.minY - c.y) * m, width: $0.width * m, height: $0.height * m)
            }, clip: [centre.x, centre.y, Float((radius - 2) * scale), 0], opacity: Float(l.opacity)))
        }
        let b = model.background.level
        renderer.encode(into: drawable.texture, background: MTLClearColor(red: b, green: b, blue: b, alpha: 1), quads: quads { $0 }, loupe: lens, commands: commands)
        if !fast {
            commands.addCompletedHandler { [weak self] c in
                let time = c.gpuEndTime - c.gpuStartTime
                DispatchQueue.main.async { self?.gpuTime = time }
            }
        }
        if inStepWithWindow {
            commands.commit()
            commands.waitUntilScheduled()
            drawable.present()
        } else {
            commands.present(drawable)
            commands.commit()
        }
        #if OC_DRIVER
        UIDriver.frameCount += 1
        #endif
        if needsRender { clock?.start() }
    }

    #if OC_DRIVER
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }    // its window is never key

    private func installDriverHooks() {
        UIDriver.on("frames") { [weak self] _ in
            guard let self else { return "none" }
            let t = self.frameTimes.sorted(); self.frameTimes = []
            guard !t.isEmpty else { return "no frames" }
            return String(format: "%d frames, median %.2f ms, 99%% %.2f ms, worst %.2f ms", t.count, t[t.count / 2], t[t.count * 99 / 100], t.last!)
        }
        UIDriver.on("pinch") { [weak self] arg in
            let p = arg.split(separator: " ")
            guard let self, p.count == 4, let x = Double(p[0]), let y = Double(p[1]), let f = Double(p[2]) else { return "bad" }
            self.pinch(by: CGFloat(f), at: CGPoint(x: x, y: y), ended: p[3] == "ended")
            return nil
        }
        UIDriver.on("window") { [weak self] _ in
            guard let w = self?.window else { return "none" }
            var out = "toolbar \(w.toolbar.map { "\($0.isVisible)" } ?? "nil") style \(w.styleMask.contains(.fullSizeContentView)) "
            var v: NSView? = w.standardWindowButton(.closeButton)
            while let u = v { out += "\n  \(type(of: u)) hidden \(u.isHidden) alpha \(u.alphaValue) frame \(u.frame)"; v = u.superview }
            out += "\n  order " + (w.contentView?.superview?.subviews.map { "\(type(of: $0))" }.joined(separator: ", ") ?? "")
            return out
        }
        UIDriver.on("menus") { _ in
            func dump(_ m: NSMenu, _ indent: String) -> String {
                m.items.map { i in indent + (i.isSeparatorItem ? "—" : i.title + (i.keyEquivalent.isEmpty ? "" : " [\(i.keyEquivalentModifierMask.contains(.shift) ? "⇧" : "")\(i.keyEquivalentModifierMask.contains(.command) ? "⌘" : "")\(i.keyEquivalent)]") + (i.isEnabled ? "" : " (off)"))
                    + (i.submenu.map { "\n" + dump($0, indent + "  ") } ?? "") }.joined(separator: "\n")
            }
            return "\n" + (NSApp.mainMenu.map { m in m.items.forEach { $0.submenu?.update() }; return dump(m, "") } ?? "")
        }
        UIDriver.on("whiten") { [weak self] a in self?.model.set(whitensPaper: a == "on"); return nil }
        UIDriver.on("fit") { [weak self] a in self?.model.set(fit: PageFit(rawValue: a) ?? .page); return nil }
        UIDriver.on("sticker") { [weak self] a in
            switch a { case "keep": self?.stickers.keep(); case "copy": self?.stickers.copy(); default: break }
            return self?.stickers.note
        }
        UIDriver.on("sharp") { [weak self] _ in
            guard let m = self?.model else { return "no" }
            return m.camera.visiblePages().allSatisfy { m.textures?.full[$0.page] != nil } && !m.camera.visiblePages().isEmpty ? "yes" : "no"
        }
        UIDriver.on("state") { [weak self] _ in
            guard let m = self?.model else { return "none" }
            return "page \(m.pageLabel)/\(m.pageCount) \(m.mode.rawValue) zoom \(m.zoomPercent)% end \(m.isAtEnd) panel \(m.panelIndex) "
                + "full \(m.textures?.full.keys.sorted() ?? []) \((m.textures?.full.values.reduce(0) { $0 + $1.bytes } ?? 0) >> 20) MB, metal \((m.textures?.device.currentAllocatedSize ?? 0) >> 20) MB decodes \(m.textures?.decodes ?? 0) previews \(m.textures?.small.count ?? 0) gpu \(String(format: "%.1f", (self?.gpuTime ?? 0) * 1000))ms anchor \(m.camera.anchor)"
        }
    }
    #endif
}

/// Hiding the library's toolbar takes the whole title bar with it, and with that
/// the close, minimise and zoom buttons. This keeps the bar, empty but for them.
@MainActor
private final class TitleBarKeeper {
    private weak var window: NSWindow?
    private var watch: [NSKeyValueObservation] = []
    private var updates: NSObjectProtocol?
    private var hidden: [NSView] = []
    private var readers = 0
    private static var keepers: [ObjectIdentifier: TitleBarKeeper] = [:]

    /// One comic replaces another before the first one leaves, so each window
    /// counts its open readers and is only given its title bar back by the last.
    static func enter(_ window: NSWindow) {
        let keeper = keepers[ObjectIdentifier(window)] ?? TitleBarKeeper(window)
        keepers[ObjectIdentifier(window)] = keeper
        keeper.readers += 1
        keeper.keep()
    }

    static func leave(_ window: NSWindow) {
        guard let keeper = keepers[ObjectIdentifier(window)] else { return }
        keeper.readers -= 1
        DispatchQueue.main.async {
            guard keeper.readers == 0 else { return }
            keepers[ObjectIdentifier(window)] = nil
            keeper.stop()
        }
    }

    private init(_ window: NSWindow) {
        self.window = window
        if let bar = window.standardWindowButton(.closeButton)?.superview?.superview {
            watch = [bar.observe(\.isHidden) { [weak self] _, _ in MainActor.assumeIsolated { self?.keep() } },
                     bar.observe(\.alphaValue) { [weak self] _, _ in MainActor.assumeIsolated { self?.keep() } }]
        }
        updates = NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: window, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.keep() }
        }
    }

    private func keep() {
        guard let window, !window.styleMask.contains(.fullScreen),
              let strip = window.standardWindowButton(.closeButton)?.superview, let bar = strip.superview else { return }
        let buttons: [NSView] = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
        for view in strip.subviews where !buttons.contains(where: { $0 === view }) && !view.isHidden {
            view.isHidden = true
            hidden.append(view)
        }
        if bar.isHidden { bar.isHidden = false }
        if bar.alphaValue < 1 { bar.alphaValue = 1 }
    }

    private func stop() {
        watch = []
        updates.map(NotificationCenter.default.removeObserver)
        updates = nil
        hidden.forEach { $0.isHidden = false }
        hidden = []
    }
}

/// Calls back once per screen refresh while running.
@MainActor
final class FrameClock: NSObject {
    private let action: (CFTimeInterval) -> Void
    private var link: CADisplayLink?
    #if OC_DRIVER
    private var timer: Timer?          // a covered window, as in most driver runs, gets no display refreshes
    #endif

    init(view: NSView, action: @escaping (CFTimeInterval) -> Void) {
        self.action = action
        super.init()
        #if OC_DRIVER
        guard ProcessInfo.processInfo.environment["OC_LINK"] != nil else { return }
        #endif
        let link = view.displayLink(target: self, selector: #selector(fire(_:)))
        link.add(to: .main, forMode: .common)
        link.isPaused = true
        self.link = link
    }

    @objc private func fire(_ link: CADisplayLink) { action(link.targetTimestamp) }

    func start() {
        #if OC_DRIVER
        if link == nil, timer == nil {
            let t = Timer(timeInterval: 1 / 120, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.action(CACurrentMediaTime()) } }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        #endif
        if link?.isPaused == true { link?.isPaused = false }
    }

    func pause() {
        link?.isPaused = true
        #if OC_DRIVER
        timer?.invalidate(); timer = nil
        #endif
    }

    func stop() { pause(); link?.invalidate(); link = nil }
}

struct ReaderCanvas: NSViewRepresentable {
    let model: ReaderModel
    let stickers: StickerSession
    let configure: (ReaderCanvasView) -> Void

    func makeNSView(context: Context) -> ReaderCanvasView {
        let view = ReaderCanvasView(model: model, stickers: stickers)
        configure(view)
        return view
    }

    func updateNSView(_ view: ReaderCanvasView, context: Context) {}
}
