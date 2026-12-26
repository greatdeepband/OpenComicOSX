import AppKit
import Metal
import SwiftUI
import UniformTypeIdentifiers

/// Cutting stickers from the open comic: what the pointer is over, what has
/// been lifted, and what to do with it.
@MainActor
final class StickerSession: ObservableObject {
    @Published private(set) var isActive = false
    /// The finished sticker, as it will be copied or saved.
    @Published private(set) var result: CGImage?
    @Published private(set) var isWorking = false
    @Published private(set) var note: String?
    @Published private(set) var isKept = false
    /// The bar moves to the top when the sticker is at the bottom.
    @Published private(set) var barIsAtTop = false
    @Published var hasOutline: Bool = UserDefaults.standard.object(forKey: "stickerOutline") as? Bool ?? true {
        didSet { UserDefaults.standard.set(hasOutline, forKey: "stickerOutline"); Task { await finish() } }
    }

    struct Layer { let cutout: Cutout; let texture: MTLTexture; let key: String }
    struct Quad { let texture: MTLTexture; let rect: CGRect; let opacity: Float }

    var onChange: (() -> Void)?

    private let model: ReaderModel
    private let lifter: StickerLifter
    private var hovered: Layer?
    private var lifted: [Layer] = []
    private var hoverTask: Task<Void, Never>?
    private var hoverKey: String?

    // Animated in step with the canvas.
    private var shade: CGFloat = 0
    private var glow: CGFloat = 0
    private var pop: CGFloat = 0

    /// The sticker outlives the comic it came from in this folder name.
    private var comicName: String { model.title.short }

    init(model: ReaderModel) {
        self.model = model
        lifter = StickerLifter(comic: model.comic)
    }

    // MARK: - Mode

    func toggle() { isActive ? end() : begin() }

    func begin() {
        guard !isActive else { return }
        isActive = true
        note = "Click a character or object to cut it out"
        model.canvas?.window?.invalidateCursorRects(for: model.canvas!)
        onChange?()
    }

    func end() {
        isActive = false
        hoverTask?.cancel()
        hovered = nil; hoverKey = nil; lifted = []
        result = nil; note = nil; isKept = false
        glow = 0; pop = 0; barIsAtTop = false
        if let canvas = model.canvas { canvas.window?.invalidateCursorRects(for: canvas) }
        onChange?()
    }

    /// Escape: puts the sticker back first, then leaves.
    func back() {
        if lifted.isEmpty { end() } else { clear() }
    }

    func clear() {
        lifted = []; result = nil; isKept = false; pop = 0
        note = "Click a character or object to cut it out"
        onChange?()
    }

    // MARK: - Pointer

    typealias Hit = (page: Int, point: CGPoint)

    func hover(at hit: Hit?) {
        hoverTask?.cancel()
        guard isActive, let hit else { hovered = nil; hoverKey = nil; onChange?(); return }
        hoverTask = Task {
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled, let layer = await layer(at: hit), !Task.isCancelled else {
                if !Task.isCancelled { hovered = nil; hoverKey = nil; onChange?() }
                return
            }
            guard layer.key != hoverKey else { return }
            hovered = layer; hoverKey = layer.key; glow = 0
            onChange?()
        }
    }

    func click(at hit: Hit?, extending: Bool) {
        guard let hit else { return }
        Task { await take(at: hit, extending: extending) }
    }

    /// From the context menu: straight to a lifted sticker.
    func lift(at hit: Hit) {
        begin()
        Task { await take(at: hit, extending: false) }
    }

    private func take(at hit: Hit, extending: Bool) async {
        isWorking = true
        defer { isWorking = false }
        guard let layer = await layer(at: hit) else {
            if !extending { clear() }
            note = "Nothing to cut out there. Try another spot."
            return
        }
        guard isActive else { return }
        if extending, let i = lifted.firstIndex(where: { $0.key == layer.key }) {
            lifted.remove(at: i)
        } else if extending, lifted.first.map({ $0.cutout.page == layer.cutout.page }) ?? true {
            lifted.append(layer)
        } else {
            lifted = [layer]
        }
        pop = 0
        isKept = false
        await finish()
        onChange?()
    }

    private func layer(at hit: Hit) async -> Layer? {
        let panels = await model.panels(of: hit.page)
        let panel = PanelDetector.panel(at: hit.point, in: panels)
        guard let found = await lifter.find(page: hit.page, at: hit.point, panel: panel), !Task.isCancelled else { return nil }
        let key = "\(hit.page) \(found.scene.area) \(found.figure)"
        if let known = ([hovered].compactMap { $0 } + lifted).first(where: { $0.key == key }) { return known }
        guard let cutout = await lifter.cut(IndexSet(integer: found.figure), from: found.scene),
              let textures = model.textures,
              let texture = Self.texture(cutout.image, textures.device) else { return nil }
        return Layer(cutout: cutout, texture: texture, key: key)
    }

    /// Joins what was picked and adds the border.
    private func finish() async {
        let parts = lifted.map(\.cutout), outline = hasOutline
        guard !parts.isEmpty else { result = nil; return }
        let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let joined = StickerLifter.join(parts) else { return nil }
            return outline ? StickerLifter.outlined(joined.image) ?? joined.image : joined.image
        }.value
        guard !lifted.isEmpty else { return }
        result = image
        placeBar()
        note = lifted.count == 1 ? "Shift-click to add another figure" : nil
    }

    private func placeBar() {
        let height = model.camera.viewport.height
        let shown = model.camera.visiblePages()
        let bottoms = lifted.compactMap { l in shown.first { $0.page == l.cutout.page }.map { $0.rect.minY + l.cutout.rect.maxY * $0.rect.height } }
        let tops = lifted.compactMap { l in shown.first { $0.page == l.cutout.page }.map { $0.rect.minY + l.cutout.rect.minY * $0.rect.height } }
        guard let bottom = bottoms.max(), let top = tops.min() else { return }
        barIsAtTop = bottom > height - 130 && top > height - bottom
    }

    private static func texture(_ image: CGImage, _ device: MTLDevice) -> MTLTexture? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, w <= 16384, h <= 16384, let c = StickerLifter.canvas(w, h) else { return nil }
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        guard let data = c.data, let t = device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: c.bytesPerRow)
        return t
    }

    // MARK: - Drawing

    var dimming: Float { Float(shade) }

    /// Advances the animations. True while anything still moves.
    func tick(_ dt: CGFloat) -> Bool {
        let shadeTarget: CGFloat = isActive ? (hovered == nil && lifted.isEmpty ? 0.28 : 0.58) : 0
        func approach(_ v: inout CGFloat, _ target: CGFloat, _ rate: CGFloat) -> Bool {
            guard abs(v - target) > 0.002 else { if v != target { v = target; return true }; return false }
            v += (target - v) * (1 - exp(-rate * dt))
            return true
        }
        let a = approach(&shade, shadeTarget, 14)
        let b = approach(&glow, hovered == nil ? 0 : 1, 18)
        let c = approach(&pop, lifted.isEmpty ? 0 : 1, 12)
        return a || b || c
    }

    func quads(on page: Int, pageRect: CGRect) -> [Quad] {
        func place(_ r: CGRect, grow: CGFloat) -> CGRect {
            let q = CGRect(x: pageRect.minX + r.minX * pageRect.width, y: pageRect.minY + r.minY * pageRect.height,
                           width: r.width * pageRect.width, height: r.height * pageRect.height)
            return q.insetBy(dx: -q.width * grow / 2, dy: -q.height * grow / 2)
        }
        var out: [Quad] = []
        if let hovered, hovered.cutout.page == page, !lifted.contains(where: { $0.key == hovered.key }) {
            out.append(Quad(texture: hovered.texture, rect: place(hovered.cutout.rect, grow: 0), opacity: Float(glow)))
        }
        for layer in lifted where layer.cutout.page == page {
            out.append(Quad(texture: layer.texture, rect: place(layer.cutout.rect, grow: 0.045 * pop), opacity: 1))
        }
        return out
    }

    // MARK: - Using the sticker

    static func png(_ image: CGImage) -> Data? { NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) }

    private var fileName: String { StickerStore.safeName("\(comicName) – page \((lifted.first?.cutout.page ?? model.page) + 1)") }

    func copy() {
        guard let result, let png = Self.png(result) else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.setData(png, forType: .png)
        note = "Copied"
    }

    func save() {
        guard let result, let png = Self.png(result), let window = model.canvas?.window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = fileName + ".png"
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .OK, let url = panel.url else { return }
            do { try png.write(to: url, options: .atomic); self?.note = "Saved" } catch { self?.note = error.localizedDescription }
        }
    }

    func keep() {
        guard let result, !isKept else { return }
        do {
            try StickerStore.shared.add(result, comic: model.comic.url, title: comicName, page: lifted.first?.cutout.page ?? model.page)
            isKept = true
            note = "Added to your stickers"
        } catch {
            note = "The sticker couldn’t be saved. \(error.localizedDescription)"
        }
    }

    /// A file to share or drag, in a temporary folder of its own.
    func temporaryFile() -> URL? {
        guard let result, let png = Self.png(result) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Stickers", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(fileName + ".png")
        return (try? png.write(to: url, options: .atomic)) == nil ? nil : url
    }

    /// Drags the lifted sticker out of the window.
    func beginDrag(from view: ReaderCanvasView, event: NSEvent, at hit: Hit?) {
        guard result != nil, let hit, lifted.contains(where: { $0.cutout.page == hit.page && $0.cutout.rect.contains(hit.point) }),
              let file = temporaryFile(), let result else { return }
        let item = NSDraggingItem(pasteboardWriter: file as NSURL)
        let p = view.convert(event.locationInWindow, from: nil)
        let longest: CGFloat = 220, scale = min(1, longest / CGFloat(max(result.width, result.height)))
        let size = CGSize(width: CGFloat(result.width) * scale, height: CGFloat(result.height) * scale)
        item.setDraggingFrame(CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height),
                              contents: NSImage(cgImage: result, size: size))
        view.beginDraggingSession(with: [item], event: event, source: view)
    }
}

extension ReaderCanvasView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}
