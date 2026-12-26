import AppKit
import Foundation
import ImageIO
import PDFKit
import ZIPFoundation

/// A comic opened in the reader. Pages are read from it one at a time.
struct Comic: Identifiable, Equatable {
    static func == (lhs: Comic, rhs: Comic) -> Bool { lhs.id == rhs.id }
    let id = UUID()
    let url: URL
    let title: String
    let format: ComicFormat
    var pages: [ComicPage]

    init(url: URL, format: ComicFormat, pages: [ComicPage]) {
        self.url = url
        self.title = url.deletingPathExtension().lastPathComponent
        self.format = format
        self.pages = pages
    }
}

struct ComicPage: Identifiable {
    let id: Int          // page index, from 0
    let source: PageSource
    /// Pixel size, known before the page is decoded so layout never jumps.
    let naturalSize: CGSize

    init(id: Int, source: PageSource, naturalSize: CGSize? = nil) {
        self.id = id
        self.source = source
        self.naturalSize = naturalSize ?? source.readSize()
    }

    /// Builds pages with their sizes read in parallel.
    static func pages(from sources: [PageSource]) -> [ComicPage] {
        var sizes = [CGSize](repeating: .zero, count: sources.count)
        sizes.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            DispatchQueue.concurrentPerform(iterations: sources.count) { out[$0] = sources[$0].readSize() }
        }
        return zip(sources, sizes).enumerated().map { ComicPage(id: $0.offset, source: $0.element.0, naturalSize: $0.element.1) }
    }
}

/// Where a page's image comes from.
enum PageSource {
    case file(URL)
    case pdf(PDFDocument, Int)
    case zip(ZipPages, Int)

    /// The encoded image (nil for PDF pages, which are drawn instead).
    func imageData() -> Data? {
        switch self {
        case .file(let url): return try? Data(contentsOf: url, options: .mappedIfSafe)
        case .zip(let zip, let index): return try? zip.read(index)
        case .pdf: return nil
        }
    }

    /// Reads the pixel size from the image header. Falls back to a typical page
    /// shape so one unreadable page can't break the layout around it.
    func readSize() -> CGSize {
        let size: CGSize?
        switch self {
        case .file(let url): size = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(Self.size)
        case .zip(let zip, let index):
            size = (try? zip.read(index, limit: 65_536)).flatMap(Self.size(ofHeader:))
                ?? (try? zip.read(index)).flatMap(Self.size(ofHeader:))   // big embedded profile or preview
        case .pdf: size = nil                                              // supplied by the loader
        }
        return size ?? CGSize(width: 1000, height: 1540)
    }

    private static func size(ofHeader data: Data) -> CGSize? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap(size)
    }

    private static func size(_ source: CGImageSource) -> CGSize? {
        guard let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? CGFloat, let h = p[kCGImagePropertyPixelHeight] as? CGFloat,
              w > 0, h > 0 else { return nil }
        let sideways = (p[kCGImagePropertyOrientation] as? UInt32 ?? 1) > 4
        return sideways ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }
}

/// The image entries of a CBZ, indexed once. Any thread may read any entry:
/// each read opens its own cursor over the same memory-mapped file.
final class ZipPages: @unchecked Sendable {
    private let data: Data
    private let entries: [Entry]
    let names: [String]

    init(data: Data, entries: [Entry]) {
        self.data = data
        self.entries = entries
        names = entries.map(\.path)
    }

    private enum Stop: Error { case enough }

    /// - limit: stop after this many bytes; enough to read an image header.
    func read(_ index: Int, limit: Int? = nil) throws -> Data {
        let archive = try Archive(data: data, accessMode: .read)
        guard let limit else {
            return try archive.extractEntryData(entries[index], cap: ReaderConstants.maxUncompressedBytes, skipCRC32: true)
        }
        var out = Data()
        do {
            _ = try archive.extract(entries[index], bufferSize: limit, skipCRC32: true) { chunk in
                out.append(chunk)
                if out.count >= limit { throw Stop.enough }
            }
        } catch Stop.enough {}
        return out
    }
}

enum ComicFormat: String, CaseIterable {
    case cbz, cbr, cb7, cbt, pdf

    static func from(url: URL) -> ComicFormat? { ComicFormat(rawValue: url.pathExtension.lowercased()) }

    /// What the file really is. Plenty of .cbr files are ZIPs, and some .cbz are RARs.
    static func detect(url: URL) -> ComicFormat? { recognise(url) ?? from(url: url) }

    /// The format by the file's contents alone; nil when they aren't a comic's.
    static func recognise(_ url: URL) -> ComicFormat? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 265)).flatMap(sniff)
    }

    static func sniff(_ head: Data) -> ComicFormat? {
        let b = [UInt8](head)
        func starts(_ s: [UInt8]) -> Bool { b.count >= s.count && Array(b[0..<s.count]) == s }
        if starts([0x50, 0x4B, 0x03, 0x04]) || starts([0x50, 0x4B, 0x05, 0x06]) { return .cbz }
        if starts([0x52, 0x61, 0x72, 0x21]) { return .cbr }
        if starts([0x37, 0x7A, 0xBC, 0xAF]) { return .cb7 }
        if starts([0x25, 0x50, 0x44, 0x46]) { return .pdf }
        if b.count >= 262, Array(b[257..<262]) == Array("ustar".utf8) { return .cbt }
        return nil
    }

    var displayName: String { rawValue.uppercased() }
}

/// Which files inside an archive are pages.
enum ComicImage {
    static let extensions: Set<String> = ["jpg", "jpeg", "jpe", "jfif", "png", "webp", "gif", "bmp", "tif", "tiff", "avif", "heic", "heif", "jxl", "jp2"]

    static func isPage(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return extensions.contains((name as NSString).pathExtension.lowercased()) && !name.hasPrefix(".") && !path.contains("__MACOSX")
    }

    /// Reading order: page 2 before page 10.
    static func comesBefore(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }
}
