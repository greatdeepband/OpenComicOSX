import XCTest
@testable import DC

final class CoverTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws { folder = try TestImages.folder() }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func comic(_ name: String = "a.cbz", width: Int, height: Int) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try TestImages.zip([("credits.txt", Data("x".utf8)), ("p2.jpg", TestImages.data(TestImages.image(width: 50, height: 50))),
                            ("p1.jpg", TestImages.data(TestImages.image(width: width, height: height)))], to: url)
        return url
    }

    func testCoversKeepTheirProportions() throws {
        for (w, h) in [(1000, 1500), (1600, 1000), (900, 900)] {
            let cover = try XCTUnwrap(CoverLoader.cover(of: comic("\(w).cbz", width: w, height: h)))
            XCTAssertEqual(cover.height, CoverLoader.height)
            XCTAssertEqual(Double(cover.width) / Double(cover.height), Double(w) / Double(h), accuracy: 0.005)
        }
    }

    func testSmallCoversAreNotEnlarged() throws {
        XCTAssertEqual(try CoverLoader.cover(of: comic(width: 200, height: 300))?.height, 300)
    }

    func testShownSizeFitsTheBoxExactly() throws {
        let image = TestImages.image(width: 480, height: 720)
        for box in [CGSize(width: 148, height: 228), CGSize(width: 260, height: 400), CGSize(width: 100, height: 400)] {
            let b = CoverStore.Box(box, scale: 2)
            XCTAssertTrue(b.fits(try XCTUnwrap(CoverLoader.fit(image, b))) || b.height > 720)
        }
    }

    func testAComicWithTheWrongExtension() throws {
        let zip = try comic(width: 300, height: 400), named = folder.appendingPathComponent("b.cbr")
        try FileManager.default.moveItem(at: zip, to: named)
        XCTAssertNotNil(CoverLoader.cover(of: named))
    }

    func testPagesInOrder() {
        XCTAssertTrue(ComicImage.isPage("a/01.JXL") && ComicImage.isPage("01.avif") && ComicImage.isPage("x.tif"))
        XCTAssertFalse(ComicImage.isPage("ComicInfo.xml") || ComicImage.isPage("__MACOSX/._01.jpg") || ComicImage.isPage("a/._01.jpg"))
        XCTAssertTrue(ComicImage.comesBefore("p2.jpg", "p10.jpg"))
    }

    func testMemoryStaysWithinItsLimit() {
        let image = TestImages.image(width: 100, height: 100), size = image.bytesPerRow * 100
        var cache = ByteLimitedCache<Int>(limit: size * 8)
        for i in 0..<8 { cache[i] = image }
        _ = cache[0]                                    // used just now, so it stays
        cache[8] = image
        XCTAssertLessThanOrEqual(cache.bytes, size * 8)
        XCTAssertNotNil(cache[0])
        XCTAssertNil(cache[1])
        XCTAssertNotNil(cache[8])
        cache.removeAll()
        XCTAssertEqual(cache.bytes, 0)
    }

    @MainActor
    func testStoreServesNewestFirstAndRemembers() async throws {
        let store = CoverStore(folder: folder.appendingPathComponent("covers", isDirectory: true))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("covers"), withIntermediateDirectories: true)
        let url = try comic(width: 600, height: 900), box = CoverStore.Box(CGSize(width: 100, height: 200), scale: 1)
        let image: CGImage? = await withCheckedContinuation { c in store.request(url, box: box) { c.resume(returning: $0) } }
        XCTAssertEqual(image?.width, 100)
        XCTAssertEqual(image?.height, 150)
        XCTAssertNotNil(store.cached(url, box: box))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.file(url).path))

        let broken = folder.appendingPathComponent("broken.cbz")
        try Data("nothing".utf8).write(to: broken)
        let none: CGImage? = await withCheckedContinuation { c in store.request(broken, box: box) { c.resume(returning: $0) } }
        XCTAssertNil(none)
        XCTAssertTrue(store.hasNoCover(broken))
    }
}
