import XCTest
@testable import DC

/// Names as they are found in real collections.
final class ComicTitleTests: XCTestCase {
    private func check(_ name: String, _ series: String, _ number: String?, _ year: String?, subtitle: String? = nil, volume: String? = nil,
                       line: UInt = #line) {
        let t = ComicTitle(fileName: name)
        XCTAssertEqual(t.series, series, "series of \(name)", line: line)
        XCTAssertEqual(t.number, number, "number of \(name)", line: line)
        XCTAssertEqual(t.year, year, "year of \(name)", line: line)
        XCTAssertEqual(t.subtitle, subtitle, "subtitle of \(name)", line: line)
        XCTAssertEqual(t.volume, volume, "run of \(name)", line: line)
    }

    func testIssues() {
        check("Batman - Legends of the Dark Knight #208 (2006)", "Batman - Legends of the Dark Knight", "#208", "2006")
        check("100 Bullets 001 (1999) (G85 & Megan-Empire)", "100 Bullets", "#1", "1999")
        check("Detective Comics #027 (1939)", "Detective Comics", "#27", "1939")
        check("Judge Dredd v1 001", "Judge Dredd", "#1", nil, volume: "v1")
        check("Daredevil 158 (1979) (Digital) (AnPymGold-Empire)", "Daredevil", "#158", "1979")
        check("Batman #000 (1994)", "Batman", "#0", "1994")
    }

    func testOddNumbers() {
        check("Avengers #1.MU (2017)", "Avengers", "#1.MU", "2017")
        check("Batman #023.1 (2013)", "Batman", "#23.1", "2013")
        check("Wizard Presents #½", "Wizard Presents", "#½", nil)
        XCTAssertEqual(ComicTitle(fileName: "Wizard Presents #½").order, 0.5)
        XCTAssertEqual(ComicTitle(fileName: "Batman #023.1 (2013)").order, 23.1)
    }

    func testVolumes() {
        check("Hellboy Omnibus v01 - Seed of Destruction (2018) (digital) (Son of Ultron-Empire)", "Hellboy Omnibus", "Vol. 1", "2018", subtitle: "Seed of Destruction")
        check("Batman: Arkham Knight Vol.2015 #001. (2, 2015)", "Batman: Arkham Knight", "#1", "2015", volume: "2015")
    }

    func testNamesWithoutANumber() {
        check("Batman - Hush", "Batman - Hush", nil, nil)
        check("Hellboy - Weird Tales (2022) (digital) (Son of Ultron-Empire)", "Hellboy - Weird Tales", nil, "2022")
        check("300", "300", nil, nil)
    }

    func testNumbersThatBelongToTheName() {
        XCTAssertEqual(ComicTitle(fileName: "Batman Year 100").series, "Batman Year 100")
        XCTAssertNil(ComicTitle(fileName: "Batman Year 100").issue)
    }

    func testTheFolderTellsTheRun() {
        let t = ComicTitle(url: URL(fileURLWithPath: "/comics/(1940) Batman/Batman #001 (1940).cbz"))
        XCTAssertEqual(t.volume, "1940")
    }

    func testLines() {
        let t = ComicTitle(fileName: "Batman - Legends of the Dark Knight #208 (2006)")
        XCTAssertEqual(t.detail, "#208 · 2006")
        XCTAssertEqual(t.short, "Batman - Legends of the Dark Knight #208")
    }
}
