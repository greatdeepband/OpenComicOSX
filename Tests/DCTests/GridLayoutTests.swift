import XCTest
@testable import DC

final class GridLayoutTests: XCTestCase {
    private func layout(_ counts: [Int], width: CGFloat = 1000, card: CGFloat = 150, headers: Bool = false) -> GridLayout {
        GridLayout(width: width, targetCardWidth: card, captionHeight: 48, counts: counts, hasHeaders: headers)
    }

    func testRowsFillTheWidth() {
        for width in stride(from: CGFloat(500), to: 2600, by: 37) {
            let l = layout([200], width: width)
            XCTAssertEqual(l.frame(0).minX, GridLayout.sideInset)
            XCTAssertEqual(l.frame(l.columns - 1).maxX, width - GridLayout.sideInset, accuracy: 1)
            XCTAssertGreaterThanOrEqual(l.cardWidth, 150)
            XCTAssertEqual(l.cardWidth, l.cardWidth.rounded(), "whole points keep covers sharp")
        }
    }

    func testCardsNeverOverlap() {
        let l = layout([7, 0, 12], headers: true)
        for a in 0..<l.count { for b in 0..<a { XCTAssertFalse(l.frame(a).intersects(l.frame(b)), "\(a) and \(b)") } }
        for h in 0..<3 { for c in 0..<l.count { XCTAssertFalse(l.headerFrame(h).intersects(l.frame(c))) } }
    }

    func testVisibleCardsAreExactlyThoseInTheBand() {
        let l = layout([7, 0, 12, 40], headers: true)
        for top in stride(from: CGFloat(-50), to: l.height, by: 83) {
            let found = Set(l.cards(from: top, to: top + 400))
            let touching = Set((0..<l.count).filter { l.frame($0).maxY > top && l.frame($0).minY < top + 400 })
            XCTAssertTrue(found.isSuperset(of: touching), "at \(top)")
            XCTAssertLessThanOrEqual(found.count, touching.count + 2 * l.columns)
        }
    }

    func testPointFindsItsCard() {
        let l = layout([30])
        for i in 0..<30 { XCTAssertEqual(l.card(at: CGPoint(x: l.frame(i).midX, y: l.frame(i).midY)), i) }
        XCTAssertNil(l.card(at: CGPoint(x: 5, y: 40)))
    }

    func testArrowsKeepTheColumnAcrossSections() {
        let l = layout([7, 0, 12], headers: true)          // five columns: 5 + 2, then 5 + 5 + 2
        XCTAssertEqual(l.columns, 5)
        XCTAssertEqual(l.neighbour(of: 0, .down), 5)
        XCTAssertEqual(l.neighbour(of: 4, .down), 6)       // short last row
        XCTAssertEqual(l.neighbour(of: 6, .down), 8)       // skips the collapsed section
        XCTAssertEqual(l.neighbour(of: 8, .up), 6)
        XCTAssertEqual(l.neighbour(of: 0, .up), 0)
        XCTAssertEqual(l.neighbour(of: 18, .down), 18)
        XCTAssertEqual(l.neighbour(of: 0, .left), 0)
        XCTAssertEqual(l.neighbour(of: 18, .right), 18)
    }

    func testDropLandsBetweenCards() {
        let l = layout([12])
        XCTAssertEqual(l.insertion(at: CGPoint(x: l.frame(3).minX + 2, y: l.frame(3).midY)), 3)
        XCTAssertEqual(l.insertion(at: CGPoint(x: l.frame(3).maxX - 2, y: l.frame(3).midY)), 4)
        XCTAssertEqual(l.insertion(at: CGPoint(x: 0, y: 0)), 0)
        XCTAssertEqual(l.insertion(at: CGPoint(x: 900, y: 5000)), 12)
    }

    func testEmpty() {
        let l = layout([])
        XCTAssertEqual(l.count, 0)
        XCTAssertTrue(l.cards(from: 0, to: 1000).isEmpty)
        XCTAssertNil(l.card(at: CGPoint(x: 100, y: 100)))
    }
}
