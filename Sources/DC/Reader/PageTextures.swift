import AppKit
import CoreVideo
import ImageIO
@preconcurrency import Metal
import simd

/// Decoded pages, ready to draw.
///
/// Decoding and uploading happen entirely off the main thread; the main actor
/// only decides what is wanted and receives finished textures. Each page exists
/// once in memory, as a GPU texture. Small previews of every page are kept as
/// well: they stand in until the real page is ready, and serve the page
/// overview, the scrubber and panel detection.
@MainActor
final class PageTextures {
    struct Page {
        let texture: MTLTexture
        let bytes: Int
        let readyAt: CFTimeInterval
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pages: [ComicPage]

    private(set) var full: [Int: Page] = [:]
    private(set) var small: [Int: MTLTexture] = [:]
    private(set) var previews: [Int: CGImage] = [:]
    private(set) var paper: [Int: PaperLevels] = [:]
    private(set) var failed: Set<Int> = []
    /// Stands in for a page nothing is known about yet.
    let blank: MTLTexture?

    /// A page's texture or preview arrived.
    var onReady: ((Int) -> Void)?
    var onPreview: ((Int) -> Void)?

    private var wanted: [Int] = []
    private var loading: Set<Int> = []
    /// What each page took when it was last in memory.
    private var sizes: [Int: Int] = [:]
    /// Pages decoded so far, for the tests.
    private(set) var decodes = 0
    private var previewTask: Task<Void, Never>?
    private var pressure: DispatchSourceMemoryPressure?
    private var isClosed = false

    private static let parallelDecodes = 3
    /// The most urgent pages stay whatever they take: they are on screen.
    nonisolated private static let alwaysKept = 2
    /// Memory for full pages: a share of the Mac's RAM, within sensible limits.
    private let budget = Int((ProcessInfo.processInfo.physicalMemory / 40).clamped(to: 200_000_000...400_000_000))

    init?(pages: [ComicPage], device: MTLDevice) {
        guard let queue = device.makeCommandQueue() else { return nil }
        self.pages = pages
        self.device = device
        self.queue = queue
        let grey = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        blank = device.makeTexture(descriptor: grey)
        blank?.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [UInt8](arrayLiteral: 34, 34, 34, 255), bytesPerRow: 4)

        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.trim(to: 0) } }
        source.activate()
        pressure = source
    }

    /// Stops all work. Anything still decoding is dropped when it lands.
    func close() {
        isClosed = true
        previewTask?.cancel()
        pressure?.cancel()
        wanted = []
        full = [:]; small = [:]; previews = [:]
    }

    // MARK: - Full pages

    /// Sets what should be ready, most urgent first.
    func want(_ order: [Int]) {
        guard order != wanted else { return }
        wanted = order
        fill()
    }

    private func fill() {
        guard !isClosed else { return }
        while loading.count < Self.parallelDecodes, let next = Self.next(of: wanted, held: Set(full.keys), loading: loading, failed: failed,
                                                                         budget: budget, bytes: { self.sizes[$0] ?? self.estimate($0) }) {
            loading.insert(next)
            decodes += 1
            let page = pages[next], device = device, queue = queue
            Task.detached(priority: .userInitiated) { [weak self] in
                let image = await PageDecoder.image(page.source, natural: page.naturalSize)
                var texture: MTLTexture?
                if let image { texture = await PageDecoder.texture(image, device: device, queue: queue, mipmaps: true) }
                await self?.finished(next, texture)
            }
        }
    }

    /// The next page worth decoding: the most urgent one that is missing, unless
    /// the more urgent ones already fill the memory. It would only be dropped
    /// again on arrival, and decoded again, for ever.
    nonisolated static func next(of wanted: [Int], held: Set<Int>, loading: Set<Int>, failed: Set<Int>, budget: Int, bytes: (Int) -> Int) -> Int? {
        var total = 0
        for (rank, page) in wanted.enumerated() where !failed.contains(page) {
            total += bytes(page)
            if total > budget, rank >= alwaysKept { return nil }
            if !held.contains(page), !loading.contains(page) { return page }
        }
        return nil
    }

    /// What a page will take, judging by its size: four bytes a pixel, and a third more for the smaller copies.
    private func estimate(_ index: Int) -> Int {
        var size = pages[index].naturalSize
        if case .pdf = pages[index].source { size = PageDecoder.pdfSize(size) }
        return Int(size.width * size.height * 4 * 1.34)
    }

    private func finished(_ index: Int, _ texture: MTLTexture?) {
        loading.remove(index)
        guard !isClosed else { return }
        if let texture {
            full[index] = Page(texture: texture, bytes: texture.allocatedSize, readyAt: CACurrentMediaTime())
            sizes[index] = texture.allocatedSize
            trim(to: budget)
        } else {
            failed.insert(index)
        }
        onReady?(index)
        fill()
    }

    /// Drops the pages furthest down the wanted list first; never one on screen.
    private func trim(to limit: Int) {
        var total = full.values.reduce(0) { $0 + $1.bytes }
        guard total > limit else { return }
        let rank = Dictionary(uniqueKeysWithValues: wanted.enumerated().map { ($0.element, $0.offset) })
        for index in full.keys.sorted(by: { (rank[$0] ?? .max, abs($0 - (wanted.first ?? 0))) > (rank[$1] ?? .max, abs($1 - (wanted.first ?? 0))) }) {
            guard total > limit, (rank[index] ?? .max) >= Self.alwaysKept else { break }
            total -= full.removeValue(forKey: index)?.bytes ?? 0
        }
    }

    // MARK: - Previews

    /// Makes a small version of every page, nearest to `page` first.
    func loadPreviews(around page: Int) {
        previewTask?.cancel()
        let todo = pages.indices.filter { previews[$0] == nil }.sorted { abs($0 - page) < abs($1 - page) }
        let pages = pages, device = device
        let pixels = pages.count <= 150 ? 480 : 360
        previewTask = Task.detached(priority: .utility) { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                var next = todo.makeIterator()
                func add() {
                    guard let i = next.next(), !Task.isCancelled else { return }
                    group.addTask {
                        guard let image = await PageDecoder.preview(pages[i].source, pixels: pixels),
                              let shared = PageDecoder.shared(image, device: device) else { return }
                        await self?.storePreview(i, shared.image, shared.texture, shared.paper)
                    }
                }
                for _ in 0..<3 { add() }
                for await _ in group { add() }
            }
        }
    }

    private func storePreview(_ index: Int, _ image: CGImage, _ texture: MTLTexture, _ levels: PaperLevels?) {
        guard !isClosed else { return }
        paper[index] = levels
        previews[index] = image
        small[index] = texture
        onPreview?(index)
    }
}

/// Turns page sources into images and textures. Safe from any thread.
enum PageDecoder {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// The page at full resolution (within what the GPU can hold).
    static func image(_ source: PageSource, natural: CGSize) async -> CGImage? {
        if case .pdf(let doc, let index) = source {
            return await PDFKitGate.shared.renderPage(doc, index: index, pixelSize: pdfSize(natural)).flatMap(image(from:))
        }
        guard let data = source.imageData(), let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let longest = max(properties?[kCGImagePropertyPixelWidth] as? Int ?? 0, properties?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        let turned = (properties?[kCGImagePropertyOrientation] as? UInt32 ?? 1) != 1
        let limit = Int(ReaderConstants.maxTextureDimension)
        if longest > limit || turned { return thumbnail(src, min(longest, limit)) }
        return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    /// PDF pages are drawn at about twice a tall screen's height, so text stays sharp when zoomed.
    static func pdfSize(_ natural: CGSize) -> CGSize {
        let scale = min(max(1, 3600 / max(natural.height, 1)), 3)
        return CGSize(width: natural.width * scale, height: natural.height * scale)
    }

    static func preview(_ source: PageSource, pixels: Int) async -> CGImage? {
        if case .pdf(let doc, let index) = source { return await PDFKitGate.shared.thumbnail(doc, pageIndex: index, pixels: pixels) }
        guard let data = source.imageData(), let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return thumbnail(src, pixels)
    }

    private static func thumbnail(_ src: CGImageSource, _ pixels: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: pixels
        ] as CFDictionary)
    }

    static func image(from buffer: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        return CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                         bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: sRGB,
                         bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.makeImage()
    }

    /// A small image and a texture over the same memory, so previews cost it once.
    static func shared(_ image: CGImage, device: MTLDevice) -> (image: CGImage, texture: MTLTexture, paper: PaperLevels?)? {
        let w = image.width, h = image.height
        let align = max(device.minimumLinearTextureAlignment(for: .bgra8Unorm), 16)
        let rowBytes = (w * 4 + align - 1) / align * align
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard w > 0, h > 0, let buffer = device.makeBuffer(length: rowBytes * h, options: .storageModeShared),
              let context = CGContext(data: buffer.contents(), width: w, height: h, bitsPerComponent: 8, bytesPerRow: rowBytes, space: sRGB, bitmapInfo: info)
        else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        let owner = Unmanaged.passRetained(buffer as AnyObject)
        guard let texture = buffer.makeTexture(descriptor: descriptor, offset: 0, bytesPerRow: rowBytes),
              let provider = CGDataProvider(dataInfo: owner.toOpaque(), data: buffer.contents(), size: rowBytes * h,
                                            releaseData: { info, _, _ in if let info { Unmanaged<AnyObject>.fromOpaque(info).release() } }),
              let out = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes, space: sRGB,
                                bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        let pixels = UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: UInt8.self), count: rowBytes * h)
        return (out, texture, PaperLevels(bgra: pixels, width: w, height: h, rowBytes: rowBytes))
    }

    /// Decodes straight into GPU-visible memory, then copies to a private texture.
    static func texture(_ image: CGImage, device: MTLDevice, queue: MTLCommandQueue, mipmaps: Bool) async -> MTLTexture? {
        let w = image.width, h = image.height
        let limit = Int(ReaderConstants.maxTextureDimension)
        guard w > 0, h > 0, w <= limit, h <= limit else { return nil }
        let rowBytes = (w * 4 + 255) & ~255
        guard let buffer = device.makeBuffer(length: rowBytes * h, options: .storageModeShared),
              let context = CGContext(data: buffer.contents(), width: w, height: h, bitsPerComponent: 8, bytesPerRow: rowBytes, space: sRGB,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        if image.alphaInfo != .none, image.alphaInfo != .noneSkipFirst, image.alphaInfo != .noneSkipLast {
            context.setFillColor(CGColor(gray: 1, alpha: 1))          // transparent pages are paper-white
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: mipmaps)
        if mipmaps { descriptor.mipmapLevelCount = min(descriptor.mipmapLevelCount, 5) }
        descriptor.storageMode = .private
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor), let commands = queue.makeCommandBuffer(),
              let blit = commands.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: rowBytes, sourceBytesPerImage: rowBytes * h,
                  sourceSize: MTLSize(width: w, height: h, depth: 1), to: texture, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        if descriptor.mipmapLevelCount > 1 { blit.generateMipmaps(for: texture) }
        blit.endEncoding()
        return await withCheckedContinuation { done in
            commands.addCompletedHandler { [buffer] c in
                _ = buffer                                            // keep alive until the copy is done
                done.resume(returning: c.status == .completed ? texture : nil)
            }
            commands.commit()
        }
    }
}

/// The colours of a page's bare paper and its darkest ink. Stretching between
/// them turns a yellowed scan back into black on white.
struct PaperLevels {
    var black: SIMD3<Float>
    var white: SIMD3<Float>

    /// Nil when the page isn't on visibly aged paper: dark art, painted pages, clean scans.
    init?(bgra: UnsafeBufferPointer<UInt8>, width: Int, height: Int, rowBytes: Int) {
        var histogram = [Int](repeating: 0, count: 256)
        func luma(_ i: Int) -> Int { (Int(bgra[i]) * 29 + Int(bgra[i + 1]) * 150 + Int(bgra[i + 2]) * 77) >> 8 }
        var total = 0
        for y in stride(from: 0, to: height, by: 2) {
            for x in stride(from: 0, to: width, by: 2) { histogram[luma(y * rowBytes + x * 4)] += 1; total += 1 }
        }
        func percentile(_ share: Double) -> Int {
            var left = Int(Double(total) * share)
            for (i, n) in histogram.enumerated() { left -= n; if left < 0 { return i } }
            return 255
        }
        let light = percentile(0.93), dark = percentile(0.01)
        guard light > 135 else { return nil }
        var sum = SIMD3<Float>.zero, inkSum = SIMD3<Float>.zero, n: Float = 0, inkN: Float = 0
        for y in stride(from: 0, to: height, by: 2) {
            for x in stride(from: 0, to: width, by: 2) {
                let i = y * rowBytes + x * 4, l = luma(i)
                let c = SIMD3<Float>(Float(bgra[i + 2]), Float(bgra[i + 1]), Float(bgra[i]))
                if abs(l - light) <= 6 { sum += c; n += 1 } else if l <= dark + 3 { inkSum += c; inkN += 1 }
            }
        }
        guard n > 0 else { return nil }
        let paper = sum / (n * 255)
        // Paper yellows; it doesn't turn blue, red or green. White paper needs no help.
        guard paper.x >= paper.y - 0.04, paper.y >= paper.z - 0.02, paper.x - paper.z < 0.45, paper.z < 0.95 else { return nil }
        white = paper
        let ink: SIMD3<Float> = inkN > 0 ? inkSum / (inkN * 255) : .zero
        black = simd_min(ink, SIMD3<Float>(repeating: 0.2))
    }
}
