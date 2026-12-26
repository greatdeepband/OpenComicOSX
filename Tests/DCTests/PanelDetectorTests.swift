import XCTest
@testable import DC

final class PanelDetectorTests: XCTestCase {
    /// Draws panels (0…1, top-left origin) as dark boxes with some texture.
    private func page(_ panels: [CGRect], paper: CGFloat = 1, ink: CGFloat = 0.3) -> CGImage {
        let w = 600, h = 900
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                          bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        c.setFillColor(gray: paper, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for p in panels {
            let r = CGRect(x: p.minX * 600, y: (1 - p.maxY) * 900, width: p.width * 600, height: p.height * 900)
            c.setFillColor(gray: ink, alpha: 1); c.fill(r)
            c.setFillColor(gray: 0.55, alpha: 1); c.fillEllipse(in: r.insetBy(dx: r.width * 0.2, dy: r.height * 0.2))
        }
        return c.makeImage()!
    }

    private let grid = [CGRect(x: 0.05, y: 0.04, width: 0.42, height: 0.28), CGRect(x: 0.53, y: 0.04, width: 0.42, height: 0.28),
                        CGRect(x: 0.05, y: 0.36, width: 0.90, height: 0.28), CGRect(x: 0.05, y: 0.68, width: 0.42, height: 0.28),
                        CGRect(x: 0.53, y: 0.68, width: 0.42, height: 0.28)]

    private func check(_ found: [CGRect], _ expected: [CGRect], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(found.count, expected.count, file: file, line: line)
        for (a, b) in zip(found, expected) {
            XCTAssertEqual(a.midX, b.midX, accuracy: 0.02, file: file, line: line)
            XCTAssertEqual(a.midY, b.midY, accuracy: 0.02, file: file, line: line)
        }
    }

    func testReadsAGridInOrder() { check(PanelDetector.panels(in: page(grid)), grid) }

    func testRightToLeftReversesEachRow() {
        check(PanelDetector.panels(in: page(grid), rtl: true), [grid[1], grid[0], grid[2], grid[4], grid[3]])
    }

    func testYellowedPaperAndBlackGutters() {
        check(PanelDetector.panels(in: page(grid, paper: 0.8)), grid)
        check(PanelDetector.panels(in: page(grid, paper: 0, ink: 0.7)), grid)
    }

    func testTallPanelBesideAStack() {
        let layout = [CGRect(x: 0.05, y: 0.05, width: 0.3, height: 0.9), CGRect(x: 0.4, y: 0.05, width: 0.55, height: 0.42),
                      CGRect(x: 0.4, y: 0.53, width: 0.55, height: 0.42)]
        check(PanelDetector.panels(in: page(layout)), layout)
    }

    func testSplashPageHasNoPanels() {
        XCTAssertTrue(PanelDetector.panels(in: page([CGRect(x: 0, y: 0, width: 1, height: 1)])).isEmpty)
        XCTAssertTrue(PanelDetector.panels(in: page([])).isEmpty)
    }

    func testPanelUnderThePointer() {
        XCTAssertEqual(PanelDetector.panel(at: CGPoint(x: 0.6, y: 0.1), in: grid), grid[1])
        XCTAssertNil(PanelDetector.panel(at: CGPoint(x: 0.5, y: 0.34), in: grid))
    }
}

final class StickerStoreTests: XCTestCase {
    private func image() -> CGImage {
        let c = StickerLifter.canvas(40, 60)!
        c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); c.fillEllipse(in: CGRect(x: 5, y: 5, width: 30, height: 50))
        return c.makeImage()!
    }

    @MainActor func testStickersSurviveARestart() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let kept = try StickerStore(folder: folder).add(image(), comic: URL(fileURLWithPath: "/a/Batman: 1.cbz"), title: "Batman: Year/One #1", page: 3)
        let again = StickerStore(folder: folder)
        XCTAssertEqual(again.stickers, [kept])
        let file = try XCTUnwrap(CGImageSourceCreateWithURL(again.url(kept) as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        XCTAssertEqual(file.width, 40)
        XCTAssertNotEqual(file.alphaInfo, .none, "transparency is kept")
    }

    func testOutlineGrowsTheStickerAndIsWhiteOutsideTheFigure() throws {
        let out = try XCTUnwrap(StickerLifter.outlined(image()))
        XCTAssertGreaterThan(out.width, 44)
        let rep = NSBitmapImageRep(cgImage: out)
        let middle = try XCTUnwrap(rep.colorAt(x: out.width / 2, y: out.height / 2)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(middle.redComponent, 0.9); XCTAssertLessThan(middle.greenComponent, 0.2)
        let border = (0..<out.width).compactMap { rep.colorAt(x: $0, y: out.height / 2)?.usingColorSpace(.sRGB) }.first { $0.alphaComponent > 0.95 }
        XCTAssertGreaterThan(try XCTUnwrap(border).greenComponent, 0.9)
        XCTAssertLessThan(try XCTUnwrap(rep.colorAt(x: 0, y: 0)).alphaComponent, 0.05)
    }
}

final class PaperLevelsTests: XCTestCase {
    private func levels(paper: (UInt8, UInt8, UInt8), ink: UInt8 = 25) -> PaperLevels? {
        var px = [UInt8]()
        for i in 0..<(100 * 100) { px += i % 5 == 0 ? [ink, ink, ink, 255] : [paper.2, paper.1, paper.0, 255] }
        return px.withUnsafeBufferPointer { PaperLevels(bgra: $0, width: 100, height: 100, rowBytes: 400) }
    }

    func testYellowPaperIsMeasured() throws {
        let l = try XCTUnwrap(levels(paper: (230, 210, 170)))
        XCTAssertEqual(l.white.x, 230 / 255, accuracy: 0.02)
        XCTAssertEqual(l.white.z, 170 / 255, accuracy: 0.02)
        XCTAssertLessThan(l.black.x, 0.15)
    }

    func testCleanOrDarkOrBluePagesAreLeftAlone() {
        XCTAssertNil(levels(paper: (255, 255, 255)))
        XCTAssertNil(levels(paper: (60, 60, 60)))
        XCTAssertNil(levels(paper: (150, 180, 240)))
    }
}
