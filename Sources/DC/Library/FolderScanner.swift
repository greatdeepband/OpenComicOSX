import Foundation

/// Looks through source folders for comics. Everything here runs off the main thread.
enum FolderScanner {
    static let extensions: Set<String> = ["cbz", "cbr", "cb7", "cbt", "pdf"]

    static func isComic(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    struct Found { let url: URL; let added: Date? }

    /// What a scan of a gallery concluded.
    struct Update {
        /// The gallery as it was when the scan began.
        let base: Gallery
        /// New files, placed where they belong.
        let comics: [URL]
        let new: [URL]
    }

    struct Report {
        var updates: [UUID: Update] = [:]
        var dates: [URL: Date] = [:]
        var missing: Set<URL> = []
    }

    private static let keys: Set<URLResourceKey> = [.isRegularFileKey, .addedToDirectoryDateKey, .creationDateKey]

    /// Every comic below `folder`, sorted by file name the way Finder does.
    static func comics(in folder: URL) -> [Found] {
        guard let walk = FileManager.default.enumerator(at: folder.standardizedFileURL, includingPropertiesForKeys: Array(keys),
                                                        options: [.skipsHiddenFiles]) else { return [] }
        var found: [Found] = []
        for case let url as URL in walk where isComic(url) {
            guard let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true else { continue }
            found.append(Found(url: url.standardizedFileURL, added: v.addedToDirectoryDate ?? v.creationDate))
        }
        // Earlier versions kept "<name>-original.cbz" beside a compressed comic. That is a spare copy, not a comic of its own.
        let names = Set(found.map(\.url.path))
        found.removeAll { f in
            guard let cut = f.url.path.range(of: "-original(-\\d+)?\\.cbz$", options: .regularExpression) else { return false }
            return names.contains(f.url.path.replacingCharacters(in: cut, with: ".cbz"))
        }
        return found.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
    }

    static func added(_ url: URL) -> Date? {
        let v = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
        return v?.addedToDirectoryDate ?? v?.creationDate
    }

    /// Scans every gallery's folders once and works out what changed.
    static func scan(_ galleries: [Gallery], loose: [URL] = []) -> Report {
        var report = Report()
        var byFolder: [URL: [Found]] = [:]
        for folder in Set(galleries.flatMap(\.sourceFolders)) { byFolder[folder] = comics(in: folder) }
        for found in byFolder.values.joined() { report.dates[found.url] = found.added }

        for g in galleries where !g.sourceFolders.isEmpty {
            var known = Set(g.comics).union(g.deletedComics)
            let new = g.sourceFolders.flatMap { byFolder[$0] ?? [] }.map(\.url).filter { known.insert($0).inserted }
            if new.isEmpty { continue }
            // A gallery still in its original order stays in order; a hand-made order gets new files at the end.
            let isInOrder = naturalOrder(g.comics, folders: g.sourceFolders) == g.comics
            let merged = isInOrder ? naturalOrder(g.comics + new, folders: g.sourceFolders) : g.comics + new
            report.updates[g.id] = Update(base: g, comics: merged, new: new)
        }

        for url in Set(galleries.flatMap(\.comics)).union(loose) where report.dates[url] == nil {
            if FileManager.default.fileExists(atPath: url.path) { report.dates[url] = added(url) } else { report.missing.insert(url) }
        }
        return report
    }

    /// Folder by folder in the order the folders were added, then by file name.
    static func naturalOrder(_ comics: [URL], folders: [URL]) -> [URL] {
        let roots = folders.map { f -> String in
            let p = f.standardizedFileURL.path
            return p.hasSuffix("/") ? p : p + "/"
        }
        struct Key { let folder: Int, name: String, url: URL }
        let keys = comics.map { url -> Key in
            let path = url.path
            return Key(folder: roots.firstIndex { path.hasPrefix($0) } ?? roots.count, name: url.lastPathComponent, url: url)
        }
        return keys.stablySorted { (a: Key, b: Key) -> Bool in
            if a.folder != b.folder { return a.folder < b.folder }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }.map(\.url)
    }
}

/// Remembers when each comic was first seen in its folder. Rewriting a file, as
/// compression does, gives it a new date on disk; the first one counts.
enum DateAddedStore {
    static let file = AppPaths.support.appendingPathComponent("DateAdded.plist")

    static func load() -> [String: Date] {
        (try? PropertyListDecoder().decode([String: Date].self, from: Data(contentsOf: file))) ?? [:]
    }

    /// Adds dates for comics not yet known and returns the full list.
    static func merge(_ dates: [URL: Date], into known: [String: Date]) -> [String: Date] {
        var all = known
        for (url, date) in dates where all[url.path] == nil { all[url.path] = date }
        guard all.count != known.count else { return known }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try? encoder.encode(all).write(to: file, options: .atomic)
        return all
    }
}
