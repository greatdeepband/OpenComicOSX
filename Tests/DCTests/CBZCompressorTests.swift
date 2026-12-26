import ImageIO
import XCTest
import ZIPFoundation
@testable import DC

/// Compression replaces people's files, so most of this is about what must not happen.
final class CBZCompressorTests: XCTestCase {
    private var folder: URL!, bin: URL!
    private var trash: ((URL) throws -> URL?)!

    override func setUpWithError() throws {
        folder = try TestImages.folder()
        bin = try TestImages.folder()
        trash = CBZCompressor.discard
        let bin = bin!
        CBZCompressor.discard = { url in
            let place = bin.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: place)
            return place
        }
    }
    override func tearDown() {
        CBZCompressor.discard = trash
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: bin)
    }

    private var url: URL { folder.appendingPathComponent("comic.cbz") }
    private var files: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    func testCompressing() throws {
        let page = TestImages.data(TestImages.image(width: 1200, height: 1800), quality: 1), note = Data("<ComicInfo/>".utf8)
        let png = TestImages.data(TestImages.image(width: 400, height: 600), type: "public.png")
        try TestImages.zip([("01.jpg", page), ("02.png", png), ("sub/03.jpg", page), ("ComicInfo.xml", note)], to: url)
        let then = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: then, .creationDate: then], ofItemAtPath: url.path)
        let original = try Data(contentsOf: url)

        guard case .compressed(let before, let after) = try CBZCompressor.compress(url) else { return XCTFail("should have been worth it") }
        XCTAssertEqual(before, original.count)
        XCTAssertEqual(after, CBZCompressor.size(url))
        XCTAssertLessThan(after, before * 7 / 10)

        let archive = try XCTUnwrap(Archive.reading(url))
        let suffix = PageEncoder.canWriteAVIF ? "avif" : "jpg"
        XCTAssertEqual(archive.map(\.path), ["01.\(suffix)", "02.\(suffix)", "sub/03.\(suffix)", "ComicInfo.xml"], "same pages, same order")
        XCTAssertEqual(try archive.extractEntryData(archive["ComicInfo.xml"]!, cap: 1000), note)
        let small = try archive.extractEntryData(archive["01.\(suffix)"]!, cap: 1 << 26)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(small as CFData, nil))
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width, 1200, "full resolution")

        XCTAssertEqual(try Data(contentsOf: bin.appendingPathComponent("comic.cbz")), original, "the original is in the Trash, whole")
        XCTAssertEqual(files, ["comic.cbz"])
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.modificationDate] as? Date)?.timeIntervalSince(then) ?? 9, 0, accuracy: 1)
        XCTAssertEqual((attributes[.creationDate] as? Date)?.timeIntervalSince(then) ?? 9, 0, accuracy: 1)
    }

    func testCompactComicIsLeftAlone() throws {
        let page = TestImages.data(TestImages.image(width: 800, height: 1200), type: PageEncoder.canWriteAVIF ? "public.avif" : "public.jpeg", quality: 0.3)
        try TestImages.zip([("01.avif", page), ("02.avif", page)], to: url)
        let original = try Data(contentsOf: url)
        XCTAssertEqual(CBZCompressor.sample(url)?.isWorthwhile, false)
        XCTAssertEqual(try CBZCompressor.compress(url), .alreadyCompact)
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(files, ["comic.cbz"])
    }

    /// Encrypted archives show no entries at all.
    func testArchiveWithoutReadableEntriesIsLeftAlone() throws {
        let empty = Data([0x50, 0x4B, 0x05, 0x06] + Array(repeating: UInt8(0), count: 18))
        try empty.write(to: url)
        XCTAssertThrowsError(try CBZCompressor.compress(url)) { XCTAssertEqual($0 as? CBZCompressor.Failure, .unreadable) }
        XCTAssertEqual(try Data(contentsOf: url), empty)
        XCTAssertEqual(files, ["comic.cbz"])
    }

    func testDamagedPageStopsEverything() throws {
        let page = TestImages.data(TestImages.image(width: 900, height: 1300), quality: 1)
        try TestImages.zip([("01.jpg", page), ("02.jpg", page)], to: url)
        var bytes = try Data(contentsOf: url)
        bytes.replaceSubrange((bytes.count / 2 + 2000)..<(bytes.count / 2 + 2400), with: Data(count: 400))     // breaks the checksum
        try bytes.write(to: url)
        XCTAssertThrowsError(try CBZCompressor.compress(url))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(files, ["comic.cbz"])
    }

    func testNothingHappensWhenTheOriginalCannotBeKept() throws {
        try TestImages.zip([("01.jpg", TestImages.data(TestImages.image(width: 900, height: 1300), quality: 1))], to: url)
        let original = try Data(contentsOf: url)
        CBZCompressor.discard = { _ in throw CocoaError(.fileWriteNoPermission) }
        XCTAssertThrowsError(try CBZCompressor.compress(url)) { XCTAssertEqual($0 as? CBZCompressor.Failure, .noTrash) }
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(files, ["comic.cbz"])
    }

    func testARarCalledCBZIsRefused() throws {
        try Data("Rar!\u{1A}\u{7}\u{0}".utf8).write(to: url)
        XCTAssertThrowsError(try CBZCompressor.compress(url)) { XCTAssertEqual($0 as? CBZCompressor.Failure, .notZip) }
    }

    func testStoppingLeavesTheOriginal() async throws {
        let page = TestImages.data(TestImages.image(width: 1200, height: 1800), quality: 1)
        try TestImages.zip((0..<40).map { ("\($0).jpg", page) }, to: url)
        let original = try Data(contentsOf: url), url = url
        let task = Task.detached { try CBZCompressor.compress(url) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        if case .success = await task.result { throw XCTSkip("finished before it could be stopped") }
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(files, ["comic.cbz"])
    }

    func testPageColours() throws {
        for name in [CGColorSpace.displayP3, CGColorSpace.adobeRGB1998] {
            let space = CGColorSpace(name: name)!
            let page = try XCTUnwrap(PageEncoder.shrink(TestImages.data(TestImages.image(width: 900, height: 1300, space: space), quality: 1)))
            let source = CGImageSourceCreateWithData(page.data as CFData, nil)!
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(image.colorSpace?.isWideGamutRGB, true, "\(name) must not be flattened to sRGB")
        }
    }

    func testGarbageIsNotAPage() { XCTAssertNil(PageEncoder.shrink(Data([0, 1, 2, 3]))) }

    @MainActor
    func testServiceReportsHonestly() async throws {
        let big = folder.appendingPathComponent("big.cbz"), compact = folder.appendingPathComponent("compact.cbz"), broken = folder.appendingPathComponent("broken.cbz")
        try TestImages.zip([("1.jpg", TestImages.data(TestImages.image(width: 1200, height: 1800), quality: 1))], to: big)
        try TestImages.zip([("1.jpg", TestImages.data(TestImages.image(width: 300, height: 400), quality: 0.1))], to: compact)
        try Data("PK".utf8).write(to: broken)
        let estimate = await CompressionService.estimate([big])
        XCTAssertTrue(estimate.saves)
        let nothing = await CompressionService.estimate([compact])
        XCTAssertFalse(nothing.saves)

        let service = CompressionService()
        var changed: [URL] = []
        let summary = await withCheckedContinuation { c in service.run([big, compact, broken], changed: { changed.append($0) }, finished: { c.resume(returning: $0) }) }
        XCTAssertEqual(summary.compressed, 1)
        XCTAssertEqual(summary.compact, 1)
        XCTAssertEqual(summary.failures.count, 1)
        XCTAssertEqual(changed, [big])
        XCTAssertEqual(Double(estimate.after), Double(summary.after), accuracy: Double(summary.before) * 0.1)
        XCTAssertNil(service.progress)
    }
}
