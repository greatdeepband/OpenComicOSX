import Foundation

/// A preview build runs beside the installed app with its own settings. On its
/// first launch it takes a one-time copy of the installed app's library list,
/// positions and preferences, so it opens on a real library. The installed
/// app's settings are only ever read here, never written.
enum PreviewSeed {
    private static let flag = "didSeedFromInstalledApp_v1"

    static func runIfNeeded() {
        guard let id = Bundle.main.bundleIdentifier,
              id != AppPaths.releaseBundleID,
              !AppPaths.isRunningTests else { return }
        let mine = UserDefaults.standard
        guard !mine.bool(forKey: flag) else { return }
        if let installed = mine.persistentDomain(forName: AppPaths.releaseBundleID) {
            for (key, value) in installed where !key.hasPrefix("NS") && mine.object(forKey: key) == nil {
                mine.set(value, forKey: key)
            }
        }
        mine.set(true, forKey: flag)
    }
}
