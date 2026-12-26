import XCTest
@testable import DC

final class ReaderCameraTests: XCTestCase {
    private let page = CGSize(width: 1000, height: 1500)
    private let wide = CGSize(width: 2000, height: 1500)

    private func camera(_ sizes: [CGSize], _ mode: ReadingMode, rtl: Bool = false, fit: PageFit = .page,
                        firstAlone: Bool = true, view: CGSize = CGSize(width: 1200, height: 900)) -> ReaderCamera {
        let c = ReaderCamera()
        c.setPages(sizes)
        c.resize(to: view)
        c.configure(mode: mode, isRTL: rtl, fit: fit, firstAlone: firstAlone)
        return c
    }

    private func finish(_ c: ReaderCamera) { for _ in 0..<600 where c.tick(1 / 120) {} }

    // MARK: Pairing

    func testCoverStandsAloneAndLaterPagesFaceEachOther() {
        XCTAssertEqual(SpreadBuilder.spreads(wide: Array(repeating: false, count: 6), double: true, firstAlone: true),
                       [[0], [1, 2], [3, 4], [5]])
        XCTAssertEqual(SpreadBuilder.spreads(wide: Array(repeating: false, count: 4), double: true, firstAlone: false),
                       [[0, 1], [2, 3]])
    }

    func testWideScansStandAlone() {
        XCTAssertEqual(SpreadBuilder.spreads(wide: [false, false, false, true, false, false], double: true, firstAlone: true),
                       [[0], [1, 2], [3], [4, 5]])
    }

    func testForwardAndBackVisitTheSamePairs() {
        let c = camera([page, page, page, wide, page, page, page], .doublePage)
        var there: [Int] = [c.currentPage]
        while c.turn(1), !c.isAtEndCard { there.append(c.currentPage) }
        var back: [Int] = []
        while c.turn(-1) { back.append(c.currentPage) }
        XCTAssertEqual(back.reversed(), there)
    }

    // MARK: Fit

    func testPageFitsInsideTheWindowAndIsCentred() {
        let r = camera([page], .singlePage).visiblePages()[0].rect
        XCTAssertEqual(r.height, 900, accuracy: 0.01)
        XCTAssertEqual(r.midX, 600, accuracy: 0.01)
    }

    func testFacingPagesTouchAndShareOneHeight() {
        let c = camera([page, page, CGSize(width: 900, height: 1500)], .doublePage)
        c.turn(1, animated: false)
        let v = c.visiblePages()
        XCTAssertEqual(v.map(\.page), [1, 2])
        XCTAssertEqual(v[0].rect.maxX, v[1].rect.minX, accuracy: 0.01)
        XCTAssertEqual(v[0].rect.height, v[1].rect.height, accuracy: 0.01)
    }

    func testRightToLeftPutsTheFirstPageOnTheRight() {
        let c = camera([page, page, page], .doublePage, rtl: true)
        c.turn(1, animated: false)
        let v = Dictionary(uniqueKeysWithValues: c.visiblePages().map { ($0.page, $0.rect) })
        XCTAssertGreaterThan(v[1]!.minX, v[2]!.minX)
    }

    func testFitWidthStartsAtTheTopAndSpaceReadsDownBeforeTurning() {
        let c = camera([page, page], .singlePage, fit: .width)
        XCTAssertEqual(c.visiblePages()[0].rect.minY, 0, accuracy: 0.01)
        c.advance(1); finish(c)
        XCTAssertEqual(c.currentPage, 0)
        XCTAssertLessThan(c.visiblePages()[0].rect.minY, 0)
        while c.currentPage == 0 { c.advance(1); finish(c) }
        XCTAssertEqual(c.visiblePages()[0].rect.minY, 0, accuracy: 0.5, "the next page starts at its top")
    }

    // MARK: Zoom

    func testZoomKeepsThePointUnderTheCursor() {
        let c = camera([page], .singlePage)
        let p = CGPoint(x: 700, y: 300)
        let before = c.page(at: p)!.point
        c.zoom(by: 3, at: p, animated: false)
        let after = c.page(at: p)!.point
        XCTAssertEqual(before.x, after.x, accuracy: 0.001)
        XCTAssertEqual(before.y, after.y, accuracy: 0.001)
    }

    func testPinchingPastFitSpringsBack() {
        let c = camera([page], .singlePage)
        c.zoom(by: 0.8, at: CGPoint(x: 600, y: 450), animated: false)
        XCTAssertLessThan(c.zoom, 1)
        c.endZoomGesture(); finish(c)
        XCTAssertEqual(c.zoom, 1, accuracy: 0.001)
    }

    func testVerticalZoomKeepsTheLineBeingRead() {
        let c = camera(Array(repeating: page, count: 8), .verticalScroll)
        c.scroll(to: 4000, animated: false)
        let p = CGPoint(x: 600, y: 400)
        let before = c.page(at: p)!
        c.zoom(by: 0.6, at: p, animated: false)
        let after = c.page(at: p)!
        XCTAssertEqual(before.page, after.page)
        XCTAssertEqual(before.point.y, after.point.y, accuracy: 0.001)
    }

    // MARK: Staying put

    func testResizingKeepsTheLineBeingRead() {
        let c = camera(Array(repeating: page, count: 10), .verticalScroll)
        c.scroll(to: 7000, animated: false)
        let before = c.anchor
        c.resize(to: CGSize(width: 700, height: 1000))
        XCTAssertEqual(c.anchor.page, before.page)
        XCTAssertEqual(c.anchor.fraction, before.fraction, accuracy: 0.001)
    }

    func testEveryModeSwitchKeepsThePage() {
        for from in ReadingMode.allCases {
            for to in ReadingMode.allCases {
                let c = camera(Array(repeating: page, count: 20), from)
                c.go(toPage: 9, animated: false)
                let start = c.currentPage
                c.configure(mode: to, isRTL: false, fit: .page, firstAlone: true)
                XCTAssertTrue(c.currentPages.contains(start), "\(from) → \(to): was on \(start), now \(c.currentPages)")
            }
        }
    }

    // MARK: Ends

    func testEndCardFollowsTheLastPageInEveryMode() {
        for mode in ReadingMode.allCases {
            let c = camera(Array(repeating: page, count: 5), mode)
            var steps = 0
            while c.turn(1), steps < 50 { finish(c); steps += 1 }
            XCTAssertTrue(c.isAtEndCard, "\(mode)")
            XCTAssertNotNil(c.endCardRect, "\(mode)")
            XCTAssertFalse(c.turn(1), "\(mode) goes no further than the card")
            c.turn(-1); finish(c)
            XCTAssertEqual(c.currentPages.last, 4, "\(mode)")
        }
    }

    func testLastPageCountsAsReachedWhenScrolledToTheBottom() {
        let c = camera(Array(repeating: CGSize(width: 1500, height: 1000), count: 6), .verticalScroll)
        c.scroll(to: c.contentHeight - 900, animated: false)
        XCTAssertEqual(c.currentPage, 5)
    }

    // MARK: Swiping

    func testShortSlowSwipeReturnsAndLongSwipeTurns() {
        let c = camera(Array(repeating: page, count: 4), .singlePage)
        c.dragStrip(by: -100); c.endStripDrag(from: 0, velocity: 0); finish(c)
        XCTAssertEqual(c.currentPage, 0)
        c.dragStrip(by: -500); c.endStripDrag(from: 0, velocity: 0); finish(c)
        XCTAssertEqual(c.currentPage, 1)
        c.dragStrip(by: -80); c.endStripDrag(from: 1, velocity: -1500); finish(c)
        XCTAssertEqual(c.currentPage, 2, "a quick flick is enough")
    }

    func testSwipeDirectionFollowsReadingDirection() {
        let c = camera(Array(repeating: page, count: 4), .singlePage, rtl: true)
        c.dragStrip(by: 500); c.endStripDrag(from: 0, velocity: 0); finish(c)
        XCTAssertEqual(c.currentPage, 1)
    }

    // MARK: Panels

    func testPanelFillsTheWindow() {
        let c = camera([page], .singlePage)
        c.show(panel: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.25), of: 0, animated: false)
        let r = c.visiblePages()[0].rect
        let panel = CGRect(x: r.minX + r.width * 0.5, y: r.minY, width: r.width * 0.5, height: r.height * 0.25)
        XCTAssertEqual(panel.midX, 600, accuracy: 0.5)
        XCTAssertEqual(panel.midY, 450, accuracy: 0.5)
        XCTAssertEqual(max(panel.width / 1200, panel.height / 900), 0.94, accuracy: 0.01)
    }

    func testMovementSettlesQuickly() {
        let c = camera(Array(repeating: page, count: 4), .singlePage)
        c.turn(1)
        var t: CGFloat = 0
        while c.tick(1 / 120) { t += 1 / 120 }
        XCTAssertLessThan(t, 0.6)
    }
}
