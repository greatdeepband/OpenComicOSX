import XCTest
@testable import DC

/// The suite must never write to, prune or clear the real library's caches.
final class AppPathsTests: XCTestCase {
    func testTestRunsNeverUseTheRealLibraryFolder() {
        let real = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path
        for url in [AppPaths.support, CoverStore.shared.file(URL(fileURLWithPath: "/a.cbz")), ComicLoader.pageCacheDir] {
            XCTAssertFalse(url.path.hasPrefix(real), "\(url.path) is inside the real Application Support folder")
        }
    }

    func testOnlyTheShippingAppUsesTheShippingFolder() {
        XCTAssertEqual(AppPaths.folderName(bundleID: AppPaths.releaseBundleID), "DC")
        XCTAssertEqual(AppPaths.folderName(bundleID: "com.opencomic.preview"), "DC-preview")
        XCTAssertEqual(AppPaths.folderName(bundleID: nil), "DC-dev")
    }
}
