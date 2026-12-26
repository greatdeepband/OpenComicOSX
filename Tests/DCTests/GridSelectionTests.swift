import XCTest
@testable import DC

final class GridSelectionTests: XCTestCase {
    private let all = "abcdef".map { URL(fileURLWithPath: "/comics/\($0).cbz") }
    private func set(_ range: ClosedRange<Int>) -> Set<URL> { Set(all[range]) }

    func testClickSelectsOne() {
        var s = GridSelection()
        s.click(all[1], in: all)
        s.click(all[3], in: all)
        XCTAssertEqual(s.selected, [all[3]])
        XCTAssertEqual(s.focus, all[3])
    }

    func testCommandClickAddsAndRemoves() {
        var s = GridSelection()
        s.click(all[1], in: all)
        s.click(all[3], in: all, command: true)
        XCTAssertEqual(s.selected, [all[1], all[3]])
        s.click(all[1], in: all, command: true)
        XCTAssertEqual(s.selected, [all[3]])
    }

    func testShiftClickMeasuresFromTheSamePlaceEveryTime() {
        var s = GridSelection()
        s.click(all[2], in: all)
        s.click(all[5], in: all, shift: true)
        XCTAssertEqual(s.selected, set(2...5))
        s.click(all[0], in: all, shift: true)
        XCTAssertEqual(s.selected, set(0...2))
    }

    func testCommandShiftClickKeepsTheRest() {
        var s = GridSelection()
        s.click(all[0], in: all)
        s.click(all[3], in: all, command: true)
        s.click(all[5], in: all, command: true, shift: true)
        XCTAssertEqual(s.selected, set(3...5).union([all[0]]))
    }

    func testShiftArrowsGrowAndShrink() {
        var s = GridSelection()
        s.click(all[2], in: all)
        s.move(to: all[3], in: all, extend: true)
        s.move(to: all[4], in: all, extend: true)
        XCTAssertEqual(s.selected, set(2...4))
        s.move(to: all[3], in: all, extend: true)
        XCTAssertEqual(s.selected, set(2...3))
        s.move(to: all[4], in: all, extend: false)
        XCTAssertEqual(s.selected, [all[4]])
    }

    func testWhatIsNoLongerShownIsLetGo() {
        var s = GridSelection()
        s.click(all[1], in: all)
        s.click(all[4], in: all, shift: true)
        s.keep { $0 != all[4] && $0 != all[1] }
        XCTAssertEqual(s.selected, set(2...3))
        XCTAssertNil(s.focus)
        XCTAssertNil(s.anchor)
    }
}

final class TypeSelectTests: XCTestCase {
    private let comics = ["Batman #001 (1940)", "Batman #394 (1986)", "Batman #404 (1987)", "Detective Comics #027 (1939)", "Detective Comics #394 (1969)", "Lobo #1"]
        .map { ComicRecord(url: URL(fileURLWithPath: "/comics/\($0).cbz")) }

    func testNumberStaysInTheSeriesBeingLookedAt() {
        XCTAssertEqual(TypeSelect.match("394", in: comics, from: comics[3])?.name, "Detective Comics #394 (1969)")
        XCTAssertEqual(TypeSelect.match("394", in: comics, from: comics[0])?.name, "Batman #394 (1986)")
        XCTAssertEqual(TypeSelect.match("27", in: comics, from: comics[0])?.name, "Detective Comics #027 (1939)")
    }

    func testSeries() {
        XCTAssertEqual(TypeSelect.match("det", in: comics, from: nil)?.name, "Detective Comics #027 (1939)")
        XCTAssertEqual(TypeSelect.match("LO", in: comics, from: nil)?.name, "Lobo #1")
        XCTAssertNil(TypeSelect.match("xyz", in: comics, from: nil))
    }

    func testSeriesAndNumber() {
        XCTAssertEqual(TypeSelect.match("batman 404", in: comics, from: nil)?.name, "Batman #404 (1987)")
        XCTAssertEqual(TypeSelect.match("detective comics #394", in: comics, from: nil)?.name, "Detective Comics #394 (1969)")
    }
}
