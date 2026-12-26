import Foundation

/// Where the app keeps its files.
///
/// Only the shipping app may use `Application Support/DC`. Any other build
/// (preview, `swift run`, unit tests) gets a folder of its own, so a
/// development build can never prune, migrate or clear the real library's
/// caches.
enum AppPaths {
    static let releaseBundleID = "com.opencomic.open-comic"

    static let isRunningTests: Bool = NSClassFromString("XCTestCase") != nil

    /// Root folder for thumbnails, extracted pages and stickers.
    static let support: URL = {
        let fm = FileManager.default
        if isRunningTests {
            return ensure(fm.temporaryDirectory
                .appendingPathComponent("OpenComicTests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true))
        }
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        return ensure(base.appendingPathComponent(folderName(bundleID: Bundle.main.bundleIdentifier), isDirectory: true))
    }()

    static func folderName(bundleID: String?) -> String {
        guard let bundleID else { return "DC-dev" }
        if bundleID == releaseBundleID { return "DC" }
        return "DC-" + (bundleID.split(separator: ".").last.map(String.init) ?? "dev")
    }

    static func directory(_ name: String) -> URL {
        ensure(support.appendingPathComponent(name, isDirectory: true))
    }

    /// Covers were kept in "Thumbnails" up to 0.17, cropped and in another
    /// format. Nothing reads them any more, and they take hundreds of megabytes.
    static func removeOldCovers() {
        let old = support.appendingPathComponent("Thumbnails", isDirectory: true)
        DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: old) }
    }

    private static func ensure(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
