import XCTest
import ImageIO
import UniformTypeIdentifiers
import ZIPFoundation
@testable import DC

final class PageSourceTests: XCTestCase {

    private func makeJPEGData(width: Int, height: Int) -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: cs,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        for x in 0..<width {
            let f = CGFloat(x) / CGFloat(width)
            ctx.setFillColor(CGColor(red: f, green: 1 - f, blue: 0.5, alpha: 1))
            ctx.fill(CGRect(x: x, y: 0, width: 1, height: height))
        }
        let image = ctx.makeImage()!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    private func makeCBZData(entry name: String, image: Data) throws -> Data {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString + ".cbz")
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = try Archive(url: url, accessMode: .create)
        try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(image.count),
                             compressionMethod: .deflate) { pos, size in
            image.subdata(in: Int(pos)..<Int(pos) + size)
        }
        return try Data(contentsOf: url)
    }

    private func zip(_ cbz: Data) throws -> ZipPages {
        let archive = try Archive(data: cbz, accessMode: .read)
        return ZipPages(data: cbz, entries: Array(archive))
    }

    /// The size comes from the first bytes of the entry, without unpacking all of it.
    func testZipPageSizeIsReadFromTheHeader() throws {
        let pages = try zip(makeCBZData(entry: "001.jpg", image: makeJPEGData(width: 1200, height: 1600)))
        XCTAssertEqual(PageSource.zip(pages, 0).readSize(), CGSize(width: 1200, height: 1600))
    }

    func testUnreadablePageGetsAPageShapedPlaceholder() throws {
        let pages = try zip(makeCBZData(entry: "001.jpg", image: Data("not an image".utf8)))
        let size = PageSource.zip(pages, 0).readSize()
        XCTAssertGreaterThan(size.height, size.width)
        XCTAssertGreaterThan(size.width, 100)
    }

    func testZipPageDecodes() async throws {
        let pages = try zip(makeCBZData(entry: "001.jpg", image: makeJPEGData(width: 300, height: 400)))
        let image = await PageDecoder.image(.zip(pages, 0), natural: CGSize(width: 300, height: 400))
        XCTAssertEqual(image?.width, 300)
    }

    /// Pages are read from several threads at once while reading.
    func testZipPagesCanBeReadConcurrently() throws {
        let jpeg = makeJPEGData(width: 300, height: 400)
        let pages = try zip(makeCBZData(entry: "001.jpg", image: jpeg))
        let lock = NSLock()
        var good = 0
        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            if (try? pages.read(0)) == jpeg { lock.lock(); good += 1; lock.unlock() }
        }
        XCTAssertEqual(good, 64)
    }
}

/// Which page is decoded next, and when to stop.
final class PageLoadingTests: XCTestCase {
    private func next(_ wanted: [Int], held: Set<Int> = [], loading: Set<Int> = [], failed: Set<Int> = [], budget: Int = 100) -> Int? {
        PageTextures.next(of: wanted, held: held, loading: loading, failed: failed, budget: budget, bytes: { _ in 30 })
    }

    func testMostUrgentFirst() {
        XCTAssertEqual(next([5, 6, 4]), 5)
        XCTAssertEqual(next([5, 6, 4], held: [5], loading: [6]), 4)
        XCTAssertEqual(next([5, 6, 4], held: [6], failed: [5]), 4)
        XCTAssertNil(next([5, 6], held: [5, 6]))
    }

    func testStopsWhenMemoryIsFull() {
        XCTAssertNil(next([1, 2, 3, 4], held: [1, 2, 3]), "a fourth page would push itself out again")
        XCTAssertEqual(next([1, 2, 3, 4], held: [1, 2, 9]), 3, "pages nobody wants make room")
    }

    func testPagesOnScreenLoadHoweverBigTheyAre() {
        XCTAssertEqual(next([1, 2, 3], budget: 10), 1)
        XCTAssertEqual(next([1, 2, 3], held: [1], budget: 10), 2)
        XCTAssertNil(next([1, 2, 3], held: [1, 2], budget: 10))
    }

    /// Whatever the sizes, loading comes to rest.
    func testLoadingSettles() {
        for budget in stride(from: 10, to: 400, by: 7) {
            let wanted = Array(0..<12), bytes = { (i: Int) in 20 + i * 7 % 31 }
            var held: Set<Int> = [], decodes = 0
            while let page = PageTextures.next(of: wanted, held: held, loading: [], failed: [], budget: budget, bytes: bytes) {
                decodes += 1
                held.insert(page)
                XCTAssertLessThanOrEqual(decodes, 12)
                if decodes > 12 { return }
            }
        }
    }
}
