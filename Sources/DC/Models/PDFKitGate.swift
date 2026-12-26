import Foundation
import CoreGraphics
import CoreVideo
import PDFKit

/// All PDFKit work goes through here, one job at a time.
///
/// PDFKit isn't thread-safe, not even across two documents, and pages, previews
/// and covers are drawn in parallel. This actor must never wait for anything
/// that could itself be waiting for the gate.
actor PDFKitGate {
    static let shared = PDFKitGate()

    private init() {}

    /// The page filling `pixelSize`, on white, limited to what the GPU takes.
    func renderPage(_ doc: PDFDocument, index: Int, pixelSize: CGSize) -> CVPixelBuffer? {
        guard let page = doc.page(at: index) else { return nil }
        let (width, height) = Self.cappedSize(width: Int(pixelSize.width.rounded()), height: Int(pixelSize.height.rounded()),
                                              maxDimension: Int(ReaderConstants.maxTextureDimension))
        let shown = Self.shownSize(page)
        let scale = CGFloat(width) / max(shown.width, 1)

        guard let buffer = Self.makePixelBuffer(width: width, height: height) else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width, height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: PageDecoder.sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        // White background (PDFs are opaque pages; the transparent pixel
        // buffer would otherwise show the reader's black behind clear areas).
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: ctx)
        return buffer
    }

    /// A small picture of the page, its longer side `pixels` long. PDFKit's own
    /// thumbnails come at twice the size asked for.
    func thumbnail(_ doc: PDFDocument, pageIndex: Int, pixels: Int = 450) -> CGImage? {
        guard let page = doc.page(at: pageIndex) else { return nil }
        let shown = Self.shownSize(page), scale = CGFloat(pixels) / max(shown.width, shown.height, 1)
        return renderPage(doc, index: pageIndex, pixelSize: CGSize(width: shown.width * scale, height: shown.height * scale))
            .flatMap(PageDecoder.image(from:))
    }

    /// The page's size at two pixels per point, for the layout.
    func naturalSize(_ doc: PDFDocument, index: Int) -> CGSize {
        guard let page = doc.page(at: index) else { return CGSize(width: 1, height: 1) }
        let shown = Self.shownSize(page)
        return CGSize(width: shown.width * 2, height: shown.height * 2)
    }

    /// The page as a reader sees it: without the print margins, and turned upright.
    private static func shownSize(_ page: PDFPage) -> CGSize {
        let box = page.bounds(for: .cropBox).size
        return page.rotation % 180 == 0 ? box : CGSize(width: box.height, height: box.width)
    }

    /// Number of pages in the document.
    func pageCount(_ doc: PDFDocument) -> Int {
        doc.pageCount
    }

    // MARK: - Pure helpers (no PDFKit state)

    /// Scales a source pixel size down proportionally so neither axis exceeds
    /// `maxDimension`; returns it unchanged when it already fits.
    private static func cappedSize(width: Int, height: Int, maxDimension: Int) -> (width: Int, height: Int) {
        guard width > maxDimension || height > maxDimension, width > 0, height > 0 else {
            return (max(width, 0), max(height, 0))
        }
        let scale = Double(maxDimension) / Double(max(width, height))
        return (max(1, Int((Double(width) * scale).rounded())),
                max(1, Int((Double(height) * scale).rounded())))
    }

    private static func makePixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferMetalCompatibilityKey: true
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess else { return nil }
        return pixelBuffer
    }
}
