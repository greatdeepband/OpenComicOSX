import Foundation

/// What the library knows about one file. There is one object per comic, shared
/// by every gallery that shows it, so names are parsed once and lists of
/// thousands sort and filter without touching the disk.
final class ComicRecord {
    let url: URL
    let path: String
    /// File name without its extension.
    let name: String
    /// Lowercased extension.
    let format: String
    let title: ComicTitle
    /// The series, folded for comparing: "batman".
    let seriesName: String
    /// Same series, same run: "batman|1940".
    let seriesID: String
    /// The run as a number: 1940, or 2 for "v2"; 0 when unknown.
    let runNumber: Int
    /// Lowercased, accents removed.
    let searchText: String

    /// When the file arrived in its folder. Filled in by the folder scan.
    var dateAdded: Date?
    /// The file was not there at the last look: moved, or its drive is away.
    var isMissing = false
    fileprivate(set) var status: ReadingStatus

    init(url: URL) {
        self.url = url
        path = url.path
        let file = url.lastPathComponent as NSString
        name = file.deletingPathExtension
        format = file.pathExtension.lowercased()
        title = ComicTitle(url: url)
        seriesName = foldedForSearch(title.series)
        seriesID = seriesName + "|" + (title.volume ?? "")
        runNumber = Int((title.volume ?? "").filter(\.isNumber)) ?? 0
        var text = foldedForSearch(name)
        text.makeContiguousUTF8()
        searchText = text
        status = ReadingStatus.current(for: url)
    }
}

/// All records, by URL.
@MainActor
final class ComicCatalog {
    private var records: [URL: ComicRecord] = [:]

    subscript(url: URL) -> ComicRecord {
        if let r = records[url] { return r }
        let r = ComicRecord(url: url)
        records[url] = r
        return r
    }

    /// Records for a list, parsing the new ones on all cores.
    func records(for urls: [URL]) -> [ComicRecord] {
        let new = urls.filter { records[$0] == nil }
        if new.count > 100 {
            let made = UnsafeMutableBufferPointer<ComicRecord?>.allocate(capacity: new.count)
            made.initialize(repeating: nil)
            nonisolated(unsafe) let slots = made
            DispatchQueue.concurrentPerform(iterations: new.count) { slots[$0] = ComicRecord(url: new[$0]) }
            for (url, record) in zip(new, made) { records[url] = record }
            made.deinitialize()
            made.deallocate()
        }
        return urls.map { self[$0] }
    }

    func refreshStatus(of url: URL) { records[url]?.status = ReadingStatus.current(for: url) }
    func refreshAllStatuses() { for (url, r) in records { r.status = ReadingStatus.current(for: url) } }
}

/// Lowercase, without accents: "Pokémon" → "pokemon".
func foldedForSearch(_ s: String) -> String {
    s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
}
