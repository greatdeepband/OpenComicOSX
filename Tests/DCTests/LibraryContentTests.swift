import XCTest
@testable import DC

final class LibraryContentTests: XCTestCase {
    private func records(_ names: String...) -> [ComicRecord] { names.map { ComicRecord(url: URL(fileURLWithPath: "/comics/\($0).cbz")) } }
    private func content(_ list: [ComicRecord], _ change: (inout LibraryContent.Options) -> Void = { _ in }) -> LibraryContent {
        var o = LibraryContent.Options()
        change(&o)
        return LibraryContent(list, options: o, isFavorite: { $0.name.contains("Lobo") }, lastRead: { $0.name == "Lobo #1" ? Date() : nil })
    }

    func testTitlesSortByNumber() {
        let c = content(records("Batman #10", "Batman #2", "Azrael #1", "Batman #1"))
        XCTAssertEqual(c.comics.map(\.name), ["Azrael #1", "Batman #1", "Batman #2", "Batman #10"])
    }

    func testCustomOrderIsLeftAlone() {
        let c = content(records("Batman #10", "Azrael #1")) { $0.sort = .manual }
        XCTAssertEqual(c.comics.map(\.name), ["Batman #10", "Azrael #1"])
    }

    /// The same comic can be in several galleries; sorting must cope with it.
    func testDuplicatesDoNotCrash() {
        let list = records("Lobo #1", "Batman #1", "Lobo #1")
        for order in LibrarySortOrder.allCases { XCTAssertEqual(content(list) { $0.sort = order }.comics.count, 3) }
        XCTAssertEqual(content(list) { $0.sort = .recentlyRead }.comics.first?.name, "Lobo #1")
    }

    func testDateAdded() {
        let list = records("Batman #1", "Batman #2", "Batman #3")
        list[1].dateAdded = Date()
        list[2].dateAdded = Date(timeIntervalSinceNow: -100)
        XCTAssertEqual(content(list) { $0.sort = .recentlyAdded }.comics.map(\.name), ["Batman #2", "Batman #3", "Batman #1"])
    }

    func testGroups() {
        let list = records("Batman #2", "Batman #1", "Lobo #1", "Azrael #1", "Azrael #2")
        let c = content(list) { $0.grouped = true; $0.collapsed = ["azrael|"] }
        XCTAssertEqual(c.sections.map(\.title), ["Azrael", "Batman", "Single Issues"])
        XCTAssertEqual(c.sections.map(\.isCollapsed), [true, false, false])
        XCTAssertEqual(c.sections.map(\.comics.count), [2, 2, 1])
        XCTAssertEqual(c.comics.count, 5, "reading order includes collapsed series")
    }

    func testRunsOfOneSeriesAreTheirOwnGroups() {
        let list = ["(1940) Batman/Batman #1", "(1940) Batman/Batman #2", "(2011) Batman/Batman #1", "(2011) Batman/Batman #2"]
            .map { ComicRecord(url: URL(fileURLWithPath: "/comics/\($0).cbz")) }
        XCTAssertEqual(content(list) { $0.grouped = true }.sections.map(\.volume), ["1940", "2011"])
    }

    // MARK: Search

    private func found(_ text: String, _ names: String...) -> [String] {
        content(names.map { ComicRecord(url: URL(fileURLWithPath: "/comics/\($0).cbz")) }) { $0.search = SearchQuery(text) }.comics.map(\.name)
    }

    func testEveryWordHasToMatch() {
        XCTAssertEqual(found("1940 BATMAN", "Batman #003 (1940)", "Batman #1 (2011)"), ["Batman #003 (1940)"])
        XCTAssertEqual(found("batman superman", "Batman #003 (1940)"), [])
        XCTAssertEqual(found("pokemon", "Pokémon #1"), ["Pokémon #1"])
    }

    func testANumberPutsThatIssueFirst() {
        XCTAssertEqual(found("batman 12", "Batman #112", "Batman #012", "Batman #120"), ["Batman #012", "Batman #112", "Batman #120"])
        XCTAssertEqual(found("batman #12", "Batman #112", "Batman #012", "Batman #120"), ["Batman #012"])
    }

    // MARK: Filter

    func testFilter() {
        XCTAssertFalse(LibraryFilter().isActive)
        var f = LibraryFilter()
        f.status = .inProgress
        XCTAssertTrue(f.matches(status: .inProgress(0.5), isFavorite: false, format: "cbz"))
        XCTAssertFalse(f.matches(status: .unread, isFavorite: false, format: "cbz"))
        XCTAssertFalse(f.matches(status: .finished, isFavorite: false, format: "cbz"))
        f = LibraryFilter()
        f.favoritedOnly = true
        f.formats = ["cbr"]
        XCTAssertTrue(f.isActive)
        XCTAssertTrue(f.matches(status: .unread, isFavorite: true, format: "cbr"))
        XCTAssertFalse(f.matches(status: .unread, isFavorite: false, format: "cbr"))
        XCTAssertFalse(f.matches(status: .unread, isFavorite: true, format: "cbz"))
    }
}
