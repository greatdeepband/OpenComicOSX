import XCTest
@testable import DC

/// Removing, moving, undoing, and what a rescan makes of it.
@MainActor
final class GalleryChangeTests: XCTestCase {
    private var folder: URL!
    private var library: LibraryViewModel!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("gallery-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        library = LibraryViewModel(userDefaults: UserDefaults(suiteName: "GalleryChangeTests.\(UUID().uuidString)")!)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func file(_ name: String, in sub: String? = nil) throws -> URL {
        let dir = sub.map { folder.appendingPathComponent($0) } ?? folder!
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        return url.standardizedFileURL
    }

    /// The undo manager puts everything of one turn of the run loop into one step.
    private func nextEvent() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }

    private func filledGallery(_ names: String...) async throws -> (UUID, [URL]) {
        let urls = try names.map { try file($0) }
        let id = library.createGallery(name: "Test", folders: [folder])
        await library.rescanGallery(id: id)
        nextEvent()
        return (id, urls)
    }

    func testRemovedComicsStayAwayAndUndoBringsThemBackInPlace() async throws {
        let (id, urls) = try await filledGallery("a 1.cbz", "a 2.cbz", "a 3.cbz")
        library.remove([urls[1]], from: .gallery(id))
        XCTAssertEqual(library.gallery(id)?.comics, [urls[0], urls[2]])
        await library.rescanGallery(id: id)
        XCTAssertEqual(library.gallery(id)?.comics, [urls[0], urls[2]])
        nextEvent()
        library.undo()
        XCTAssertEqual(library.gallery(id)?.comics, urls)
        library.undoManager?.redo()
        XCTAssertEqual(library.gallery(id)?.comics, [urls[0], urls[2]])
    }

    func testRemovingFromTheLibraryLastsThroughARescan() async throws {
        let (id, urls) = try await filledGallery("a 1.cbz", "a 2.cbz")
        library.remove([urls[0]], from: .library)
        await library.rescanGallery(id: id)
        library.resetGalleryOrder(id: id)
        XCTAssertEqual(library.gallery(id)?.comics, [urls[1]])
    }

    func testMovedComicsDoNotComeBack() async throws {
        let (id, urls) = try await filledGallery("a 1.cbz", "a 2.cbz")
        let other = library.createGallery(name: "Other")
        library.move([urls[0]], from: id, to: other)
        await library.rescanGallery(id: id)
        XCTAssertEqual(library.gallery(id)?.comics, [urls[1]])
        XCTAssertEqual(library.gallery(other)?.comics, [urls[0]])
    }

    func testUndoKeepsWhatWasFoundMeanwhile() async throws {
        let (id, urls) = try await filledGallery("a 1.cbz", "a 2.cbz")
        library.remove([urls[0]], from: .gallery(id))
        nextEvent()
        let late = try file("a 3.cbz")
        await library.rescanGallery(id: id)
        library.undo()
        XCTAssertEqual(library.gallery(id)?.comics, urls + [late])
    }

    func testDeletedGalleryComesBackWhereItWas() async throws {
        let (id, _) = try await filledGallery("a 1.cbz")
        library.createGallery(name: "After")
        nextEvent()
        let before = library.galleries
        library.deleteGallery(id: id)
        XCTAssertNil(library.gallery(id))
        nextEvent()
        library.undo()
        XCTAssertEqual(library.galleries, before)
        XCTAssertEqual(library.selectedSection, .gallery(id))
    }

    /// The list of all comics once depended on a count, and missed a swap.
    func testAllComicsFollowsASwap() {
        let a = URL(fileURLWithPath: "/comics/a.cbz"), b = URL(fileURLWithPath: "/comics/b.cbz")
        library.galleries = [Gallery(name: "G", comics: [a])]
        XCTAssertEqual(library.allComicURLs, [a])
        library.galleries[0].comics = [b]
        XCTAssertEqual(library.allComicURLs, [b])
    }

    // MARK: Order

    func testNewFilesJoinInOrderUnlessTheOrderIsTheUsersOwn() async throws {
        let (id, urls) = try await filledGallery("a 1.cbz", "a 10.cbz")
        let two = try file("a 2.cbz")
        await library.rescanGallery(id: id)
        XCTAssertEqual(library.gallery(id)?.comics, [urls[0], two, urls[1]])
        library.moveComics([urls[1]], in: id, before: urls[0])
        let three = try file("a 3.cbz")
        await library.rescanGallery(id: id)
        XCTAssertEqual(library.gallery(id)?.comics, [urls[1], urls[0], two, three])
        library.resetGalleryOrder(id: id)
        XCTAssertEqual(library.gallery(id)?.comics, [urls[0], two, three, urls[1]])
    }

    func testReordering() async throws {
        let (id, u) = try await filledGallery("1.cbz", "2.cbz", "3.cbz", "4.cbz")
        library.moveComics([u[3], u[0]], in: id, before: u[2])
        XCTAssertEqual(library.gallery(id)?.comics, [u[1], u[0], u[3], u[2]])
        library.moveComics([u[1]], in: id, before: nil)
        XCTAssertEqual(library.gallery(id)?.comics, [u[0], u[3], u[2], u[1]])
        library.moveComics([u[3], u[2]], in: id, before: u[3])      // onto itself: nothing moves
        XCTAssertEqual(library.gallery(id)?.comics, [u[0], u[3], u[2], u[1]])
    }

    // MARK: Scanning

    func testScanSkipsWhatIsNoComic() throws {
        let a = try file("a [x] 1.cbz", in: "Sub [complete]"), b = try file("b.PDF")
        _ = try file("notes.txt")
        _ = try file(".hidden.cbz")
        _ = try file("b.jpg")
        XCTAssertEqual(FolderScanner.comics(in: folder).map(\.url), [a, b])
    }

    func testScanSkipsSpareCopiesOfEarlierCompression() throws {
        let a = try file("a.cbz"), lone = try file("c-original.cbz")
        _ = try file("a-original.cbz")
        _ = try file("a-original-2.cbz")
        XCTAssertEqual(FolderScanner.comics(in: folder).map(\.url), [a, lone])
    }

    func testMissingFilesAreReportedNotRemoved() throws {
        let here = try file("a.cbz"), gone = folder.appendingPathComponent("gone.cbz")
        let g = Gallery(name: "G", sourceFolders: [folder], comics: [here, gone])
        let report = FolderScanner.scan([g])
        XCTAssertEqual(report.missing, [gone])
        XCTAssertNil(report.updates[g.id])
        XCTAssertNotNil(report.dates[here])
    }

    // MARK: Favorites and reading

    func testFavoritesForSeveralComics() {
        let a = URL(fileURLWithPath: "/comics/a.cbz"), b = URL(fileURLWithPath: "/comics/b.cbz")
        library.toggleFavorite(url: a)
        library.toggleFavorites([a, b])
        XCTAssertTrue(library.isFavorite(url: a) && library.isFavorite(url: b), "a mixed selection becomes all favorites")
        library.toggleFavorites([a, b])
        XCTAssertFalse(library.isFavorite(url: a) || library.isFavorite(url: b))
    }

    func testPreviousAndNextFollowTheListItWasOpenedFrom() async throws {
        let (_, _) = try await filledGallery("a.cbz")
        let copies = ["x 1", "x 2", "x 3"].map { folder.appendingPathComponent("\($0).pdf").standardizedFileURL }
        for c in copies { try onePagePDF().write(to: c) }
        library.galleries = [Gallery(name: "One", comics: copies), Gallery(name: "Two", comics: copies.reversed())]
        library.open(copies[1], from: copies.reversed())
        for _ in 0..<200 where library.openComic == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(library.openComic?.url, copies[1])
        XCTAssertEqual(library.adjacentComicURL(offset: 1), copies[0])
        XCTAssertEqual(library.adjacentComicURL(offset: -1), copies[2])
        XCTAssertEqual(library.recentComics.first?.url, copies[1], "a comic is recent as soon as it is opened")
        // Without a list: the first gallery that holds it.
        await library.load(url: copies[1])
        XCTAssertEqual(library.adjacentComicURL(offset: 1), copies[2])
        library.closeComic()
    }

    func testOpeningAMissingFileSaysSo() async {
        let gone = folder.appendingPathComponent("gone.cbz")
        library.galleries = [Gallery(name: "G", comics: [gone])]
        await library.load(url: gone)
        XCTAssertNil(library.openComic)
        XCTAssertTrue(library.errorMessage?.contains("gone.cbz") == true)
        XCTAssertEqual(library.galleries[0].comics, [gone])
    }

    private func onePagePDF() -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 100, height: 150)
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.fill(CGRect(x: 10, y: 10, width: 50, height: 50))
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }
}
