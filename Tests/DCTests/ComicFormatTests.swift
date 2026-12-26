import XCTest
@testable import DC

final class ComicFormatTests: XCTestCase {

    func testKnownExtensions() {
        XCTAssertEqual(ComicFormat.from(url: URL(fileURLWithPath: "/tmp/a.cbz")), .cbz)
        XCTAssertEqual(ComicFormat.from(url: URL(fileURLWithPath: "/tmp/a.cbr")), .cbr)
        XCTAssertEqual(ComicFormat.from(url: URL(fileURLWithPath: "/tmp/a.cb7")), .cb7)
        XCTAssertEqual(ComicFormat.from(url: URL(fileURLWithPath: "/tmp/a.cbt")), .cbt)
        XCTAssertEqual(ComicFormat.from(url: URL(fileURLWithPath: "/tmp/a.pdf")), .pdf)
    }

    func testCaseInsensitive() {
        XCTAssertEqual(ComicFormat.from(url: URL(fileURLWithPath: "/tmp/A.CBZ")), .cbz)
        XCTAssertEqual(ComicFormat.from(url: URL(fileURLWithPath: "/tmp/A.PdF")), .pdf)
    }

    func testUnknownExtension() {
        XCTAssertNil(ComicFormat.from(url: URL(fileURLWithPath: "/tmp/a.jpg")))
        XCTAssertNil(ComicFormat.from(url: URL(fileURLWithPath: "/tmp/a")))
        XCTAssertNil(ComicFormat.from(url: URL(fileURLWithPath: "/tmp/a.zip")))
    }

    func testPathWithSpacesAndDots() {
        XCTAssertEqual(
            ComicFormat.from(url: URL(fileURLWithPath: "/tmp/My Comic Vol. 1.cbz")),
            .cbz
        )
    }

    func testDisplayName() {
        XCTAssertEqual(ComicFormat.cbz.displayName, "CBZ")
        XCTAssertEqual(ComicFormat.pdf.displayName, "PDF")
    }
}

final class ComicSniffingTests: XCTestCase {
    func testContentDecidesTheFormat() {
        XCTAssertEqual(ComicFormat.sniff(Data([0x50, 0x4B, 0x03, 0x04, 0, 0])), .cbz)
        XCTAssertEqual(ComicFormat.sniff(Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07])), .cbr)
        XCTAssertEqual(ComicFormat.sniff(Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C])), .cb7)
        XCTAssertEqual(ComicFormat.sniff(Data("%PDF-1.7".utf8)), .pdf)
        XCTAssertEqual(ComicFormat.sniff(Data(count: 257) + Data("ustar".utf8)), .cbt)
        XCTAssertNil(ComicFormat.sniff(Data("hello".utf8)))
    }

    /// A ZIP named .cbr is common and must open as a ZIP.
    func testMisnamedFileIsRecognised() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".cbr")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([0x50, 0x4B, 0x03, 0x04, 0, 0, 0, 0]).write(to: url)
        XCTAssertEqual(ComicFormat.detect(url: url), .cbz)
    }

    func testWhichFilesArePages() {
        XCTAssertTrue(ComicImage.isPage("a/001.JPG"))
        XCTAssertTrue(ComicImage.isPage("cover.avif"))
        XCTAssertFalse(ComicImage.isPage("__MACOSX/001.jpg"))
        XCTAssertFalse(ComicImage.isPage("a/._001.jpg"))
        XCTAssertFalse(ComicImage.isPage("ComicInfo.xml"))
    }
}
