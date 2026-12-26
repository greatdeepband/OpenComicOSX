import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ZIPFoundation

/// Makes a comic's cover picture from its first page, in its true proportions.
/// Blocking; call it from a background queue.
enum CoverLoader {
    /// Height of the stored covers: sharp at the largest card size on a Retina display.
    static let height = 720

    static func cover(of url: URL, height: Int = height) -> CGImage? {
        switch ComicFormat.detect(url: url) {
        case .cbz:             return firstImage(pagesInZip(url), height)
        case .cbr, .cb7:       return firstImage(pagesInRar(url), height)
        case .cbt:             return firstImage(pagesInTar(url), height)
        case .pdf:             return pdfCover(url, height)
        case nil:              return nil
        }
    }

    // MARK: - First page per container

    /// Pages in reading order, each read only when asked for.
    private typealias Pages = [() -> Data?]

    /// The first page that decodes; a damaged or odd first file does not cost the cover.
    private static func firstImage(_ pages: Pages, _ height: Int) -> CGImage? {
        for page in pages.prefix(3) {
            if let data = page(), let image = decode(data, height: height) { return image }
        }
        return nil
    }

    private static func pagesInZip(_ url: URL) -> Pages {
        guard let archive = Archive.reading(url) else { return [] }
        let entries = archive.filter { $0.type == .file && ComicImage.isPage($0.path) }
        return first(3, of: entries, path: \.path).map { entry in
            { try? archive.extractEntryData(entry, cap: ReaderConstants.maxUncompressedBytes) }
        }
    }

    private static func pagesInRar(_ url: URL) -> Pages {
        guard let entries = ArchiveTool.list(url)?.filter({ ComicImage.isPage($0.name) }) else { return [] }
        return first(3, of: entries, path: \.name).map { entry in { ArchiveTool.extract(entry, from: url) } }
    }

    private static func pagesInTar(_ url: URL) -> Pages {
        guard let names = ArchiveTool.listTar(url)?.filter(ComicImage.isPage) else { return [] }
        return first(3, of: names, path: \.self).map { name in { ArchiveTool.extractTar(name, from: url) } }
    }

    /// The first `n` in reading order, without sorting the rest.
    private static func first<T>(_ n: Int, of items: [T], path: (T) -> String) -> [T] {
        var best: [T] = []
        for item in items {
            let p = path(item)
            let at = best.firstIndex { ComicImage.comesBefore(p, path($0)) } ?? best.count
            if at < n { best.insert(item, at: at); if best.count > n { best.removeLast() } }
        }
        return best
    }

    private static func pdfCover(_ url: URL, _ height: Int) -> CGImage? {
        guard let doc = CGPDFDocument(url as CFURL), let page = doc.page(at: 1) else { return nil }
        var box = page.getBoxRect(.cropBox)
        if page.rotationAngle % 180 != 0 { box.size = CGSize(width: box.height, height: box.width) }
        guard box.width > 1, box.height > 1 else { return nil }
        let size = CGSize(width: (box.width / box.height * CGFloat(height)).rounded(), height: CGFloat(height))
        guard size.width < 8000, let ctx = context(Int(size.width), height) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.scaleBy(x: size.height / box.height, y: size.height / box.height)
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: box.size), rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }

    // MARK: - Pixels

    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    private static func context(_ w: Int, _ h: Int) -> CGContext? {
        // The layout and colour space the window server takes as they are. Anything
        // else would be converted on the main thread, in the middle of a scroll.
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                  bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)
    }

    static func decode(_ data: Data, height: Int) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary).flatMap { decode($0, height: height) }
    }

    /// A stored cover, at the size it is shown.
    static func decode(_ url: URL, box: CoverStore.Box) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let size = size(source) else { return nil }
        return decode(source, longest: longestEdge(size, in: box))
    }

    /// The same picture, drawn at the size it is shown.
    static func fit(_ image: CGImage, _ box: CoverStore.Box) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height), f = longestEdge(size, in: box) / max(size.width, size.height)
        guard f < 1 else { return image }
        return redraw(image, Int((size.width * f).rounded()), Int((size.height * f).rounded()))
    }

    private static func longestEdge(_ size: CGSize, in box: CoverStore.Box) -> CGFloat {
        let f = min(CGFloat(box.width) / size.width, CGFloat(box.height) / size.height, 1)
        return (max(size.width, size.height) * f).rounded()
    }

    private static func size(_ source: CGImageSource) -> CGSize? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat, let h = props[kCGImagePropertyPixelHeight] as? CGFloat,
              w > 0, h > 0 else { return nil }
        let isTurned = (props[kCGImagePropertyOrientation] as? Int ?? 1) > 4
        return isTurned ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    private static func decode(_ source: CGImageSource, height: Int) -> CGImage? {
        guard let size = size(source) else { return nil }
        let longest = max(size.width, size.height)
        return decode(source, longest: min(longest, (longest / size.height * CGFloat(height)).rounded(), 4000))
    }

    /// Decodes with the longer side at `longest` pixels, ready to draw.
    private static func decode(_ source: CGImageSource, longest: CGFloat) -> CGImage? {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceThumbnailMaxPixelSize: longest,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary) else { return nil }
        return redraw(image, image.width, image.height) ?? image
    }

    private static func redraw(_ image: CGImage, _ w: Int, _ h: Int) -> CGImage? {
        guard let ctx = context(max(w, 1), max(h, 1)) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// Stores a cover, stamped with the comic's own date so a changed comic gets a new cover.
    @discardableResult
    static func save(_ image: CGImage, to file: URL, stamp: Date?) -> Bool {
        let temporary = file.appendingPathExtension("part")
        guard let dest = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return false }
        if let stamp { try? FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: temporary.path) }
        return rename(temporary.path, file.path) == 0
    }
}

extension Archive {
    /// Opens an archive, or nil. `try?` alone picks an old initialiser that is on its way out.
    static func reading(_ url: URL) -> Archive? {
        do { return try Archive(url: url, accessMode: .read, pathEncoding: nil) } catch { return nil }
    }
}
