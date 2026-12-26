import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

/// Finds figures on a page and cuts them out, using the same on-device subject
/// detection as Photos.
///
/// A whole page confuses it: figures in neighbouring panels are taken for one.
/// So each panel is looked at separately, and the page as a whole only when the
/// panel under the pointer gives nothing.
actor StickerLifter {
    /// One region of the page and the figures found in it.
    final class Scene: @unchecked Sendable {
        let page: Int
        let area: CGRect                 // 0…1 of the page
        let image: CGImage
        let handler: VNImageRequestHandler
        let result: VNInstanceMaskObservation?

        init(page: Int, area: CGRect, image: CGImage) {
            self.page = page; self.area = area; self.image = image
            handler = VNImageRequestHandler(cgImage: image)
            let request = VNGenerateForegroundInstanceMaskRequest()
            try? handler.perform([request])
            result = request.results?.first
        }

        /// The figure at a point (0…1 of the page), forgiving a near miss.
        func figure(at p: CGPoint) -> Int? {
            guard let result, area.contains(p) else { return nil }
            let map = result.instanceMask
            CVPixelBufferLockBaseAddress(map, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(map) else { return nil }
            let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map), row = CVPixelBufferGetBytesPerRow(map)
            let px = base.assumingMemoryBound(to: UInt8.self)
            let x = Int((p.x - area.minX) / area.width * CGFloat(w)), y = Int((p.y - area.minY) / area.height * CGFloat(h))
            for reach in [0, w / 60, w / 30] {
                for (dx, dy) in reach == 0 ? [(0, 0)] : [(-reach, 0), (reach, 0), (0, -reach), (0, reach)] {
                    let nx = x + dx, ny = y + dy
                    if nx >= 0, ny >= 0, nx < w, ny < h, px[ny * row + nx] > 0 { return Int(px[ny * row + nx]) }
                }
            }
            return nil
        }
    }

    private let source: (Int) -> PageSource
    private let size: (Int) -> CGSize
    private var pageImage: (page: Int, image: CGImage)?
    private var scenes: [String: Scene] = [:]
    private var order: [String] = []
    private static let context = CIContext(options: [.workingColorSpace: PageDecoder.sRGB, .cacheIntermediates: false])

    init(comic: Comic) {
        let pages = comic.pages
        source = { pages[$0].source }
        size = { pages[$0].naturalSize }
    }

    /// The figure under a point: looks in its panel, then on the whole page.
    func find(page: Int, at p: CGPoint, panel: CGRect?) async -> (scene: Scene, figure: Int)? {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        // A little beyond the panel, so a figure breaking its border isn't trimmed.
        let near = panel.map { $0.insetBy(dx: -0.012, dy: -0.012).intersection(whole) }
        for area in [near, whole].compactMap({ $0 }) {
            guard let scene = await scene(page, area) else { return nil }
            if let figure = scene.figure(at: p) { return (scene, figure) }
        }
        return nil
    }

    private func scene(_ page: Int, _ area: CGRect) async -> Scene? {
        let key = "\(page) \(area)"
        if let known = scenes[key] { return known }
        if pageImage?.page != page {
            guard let image = await PageDecoder.image(source(page), natural: size(page)) else { return nil }
            pageImage = (page, image)
        }
        guard let image = pageImage?.image else { return nil }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let pixels = CGRect(x: area.minX * w, y: area.minY * h, width: area.width * w, height: area.height * h).integral
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard pixels.width > 24, pixels.height > 24, let crop = image.cropping(to: pixels) else { return nil }
        let exact = CGRect(x: pixels.minX / w, y: pixels.minY / h, width: pixels.width / w, height: pixels.height / h)
        let scene = Scene(page: page, area: exact, image: crop)
        scenes[key] = scene
        order.append(key)
        if order.count > 24 { scenes[order.removeFirst()] = nil }
        return scene
    }

    /// One or more figures cut from a scene, trimmed to their outline.
    func cut(_ figures: IndexSet, from scene: Scene) -> Cutout? {
        guard let result = scene.result,
              let mask = try? result.generateScaledMaskForImage(forInstances: figures, from: scene.handler) else { return nil }
        let full = CGRect(x: 0, y: 0, width: scene.image.width, height: scene.image.height)
        // Pull the edge in half a pixel or so and firm it up: no fringe of background.
        let alpha = CIImage(cvPixelBuffer: mask)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 2.4, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 2.4, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 2.4, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: -0.9, y: -0.9, z: -0.9, w: 0)])
            .applyingFilter("CIColorClamp")
        let blend = CIFilter.blendWithMask()
        blend.inputImage = CIImage(cgImage: scene.image)
        blend.maskImage = alpha
        blend.backgroundImage = CIImage.empty()
        guard let box = Self.bounds(of: mask), let output = blend.outputImage else { return nil }
        let flipped = CGRect(x: box.minX, y: full.height - box.maxY, width: box.width, height: box.height)
        guard let image = Self.context.createCGImage(output, from: flipped, format: .BGRA8, colorSpace: PageDecoder.sRGB) else { return nil }
        let a = scene.area
        let rect = CGRect(x: a.minX + box.minX / full.width * a.width, y: a.minY + box.minY / full.height * a.height,
                          width: box.width / full.width * a.width, height: box.height / full.height * a.height)
        return Cutout(page: scene.page, rect: rect, image: image)
    }

    /// Pixel box around everything opaque in a float mask, top-left origin.
    private static func bounds(of mask: CVPixelBuffer) -> CGRect? {
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(mask) else { return nil }
        let w = CVPixelBufferGetWidth(mask), h = CVPixelBufferGetHeight(mask), row = CVPixelBufferGetBytesPerRow(mask)
        var x0 = w, y0 = h, x1 = -1, y1 = -1
        for y in 0..<h {
            let line = (base + y * row).assumingMemoryBound(to: Float32.self)
            for x in stride(from: 0, to: w, by: 2) where line[x] > 0.35 {
                if x < x0 { x0 = x }
                if x > x1 { x1 = x }
                if y < y0 { y0 = y }
                y1 = y
            }
        }
        guard x1 > x0 + 4, y1 > y0 + 4 else { return nil }
        return CGRect(x: max(0, x0 - 3), y: max(0, y0 - 3), width: min(w, x1 + 5) - max(0, x0 - 3), height: min(h, y1 + 4) - max(0, y0 - 3))
    }

    /// Several cut-outs of one page as a single picture, keeping their places.
    static func join(_ parts: [Cutout]) -> Cutout? {
        guard let first = parts.first else { return nil }
        guard parts.count > 1 else { return first }
        let box = parts.reduce(first.rect) { $0.union($1.rect) }
        let scale = parts.map { CGFloat($0.image.width) / $0.rect.width }.max()!
        let scaleY = parts.map { CGFloat($0.image.height) / $0.rect.height }.max()!
        let w = Int((box.width * scale).rounded()), h = Int((box.height * scaleY).rounded())
        guard w > 0, h > 0, w < 12_000, h < 12_000, let c = canvas(w, h) else { return nil }
        for part in parts {
            c.draw(part.image, in: CGRect(x: (part.rect.minX - box.minX) * scale, y: CGFloat(h) - (part.rect.maxY - box.minY) * scaleY,
                                          width: part.rect.width * scale, height: part.rect.height * scaleY))
        }
        return c.makeImage().map { Cutout(page: first.page, rect: box, image: $0) }
    }

    /// Adds the white border of a die-cut sticker.
    static func outlined(_ image: CGImage) -> CGImage? {
        let side = CGFloat(max(image.width, image.height))
        let r = max(4, side * 0.014).rounded()
        let pad = r + 3
        let source = CIImage(cgImage: image).transformed(by: CGAffineTransform(translationX: pad, y: pad))
        let extent = CGRect(x: 0, y: 0, width: CGFloat(image.width) + pad * 2, height: CGFloat(image.height) + pad * 2)
        let onClear = source.composited(over: CIImage(color: .clear).cropped(to: extent))
        let grown = onClear
            .applyingFilter("CIColorMatrix", parameters: [      // the shape, in white
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
            .applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: r])
            .applyingGaussianBlur(sigma: Double(r) * 0.3)      // rounds the corners a cutter couldn't follow
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 6), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 6),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 6), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 6),
                "inputBiasVector": CIVector(x: -2.5, y: -2.5, z: -2.5, w: -2.5)])
            .applyingFilter("CIColorClamp")
            .cropped(to: extent)
        return context.createCGImage(source.composited(over: grown), from: extent, format: .BGRA8, colorSpace: PageDecoder.sRGB)
    }

    static func canvas(_ w: Int, _ h: Int) -> CGContext? {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: PageDecoder.sRGB,
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        c?.interpolationQuality = .high
        return c
    }
}

/// A figure lifted off a page.
struct Cutout: @unchecked Sendable {
    let page: Int
    let rect: CGRect            // where it was, 0…1 of the page
    let image: CGImage
}
