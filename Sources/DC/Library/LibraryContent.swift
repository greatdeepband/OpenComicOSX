import Foundation

/// One run of cards in the grid, with a header when the grid is grouped.
struct ComicSection {
    var id: String
    /// nil in the plain grid.
    var title: String?
    /// "1940", when the library holds more than one run of the series.
    var volume: String?
    var comics: [ComicRecord]
    var isCollapsed = false

    static let singlesID = "singles"
}

/// What the grid shows: the comics of a section after search, filter, sort and grouping.
struct LibraryContent {
    var sections: [ComicSection] = []
    /// Every comic that passed, collapsed groups included, in reading order.
    var comics: [ComicRecord] = []
    /// How many there were before search and filter.
    var total = 0

    struct Options: Equatable {
        var search = SearchQuery("")
        var filter = LibraryFilter()
        var sort = LibrarySortOrder.alphabetical
        var grouped = false
        var collapsed: Set<String> = []
    }

    init() {}

    /// - Parameter lastRead: when a comic was last opened; only asked for "Last Read".
    init(_ corpus: [ComicRecord], options: Options, isFavorite: (ComicRecord) -> Bool, lastRead: (ComicRecord) -> Date?) {
        total = corpus.count
        var list = corpus
        if !options.search.isEmpty { list = list.filter { options.search.matches($0) } }
        if options.filter.isActive {
            list = list.filter { options.filter.matches(status: $0.status, isFavorite: isFavorite($0), format: $0.format) }
        }
        list = LibrarySort.apply(options.sort, to: list, lastRead: lastRead)
        if options.search.hasNumber {
            let named = list.filter(options.search.namesIssue)
            if !named.isEmpty { list = named + list.filter { !options.search.namesIssue(of: $0) } }
        }
        if options.grouped {
            sections = Self.grouped(list, collapsed: options.collapsed)
            comics = sections.flatMap(\.comics)
        } else {
            sections = list.isEmpty ? [] : [ComicSection(id: "", comics: list)]
            comics = list
        }
    }

    /// Series in order of first appearance; series of one comic share a last section.
    static func grouped(_ list: [ComicRecord], collapsed: Set<String>) -> [ComicSection] {
        var order: [String] = []
        var groups: [String: [ComicRecord]] = [:]
        for r in list {
            if groups[r.seriesID] == nil { order.append(r.seriesID) }
            groups[r.seriesID, default: []].append(r)
        }
        var runs: [String: Int] = [:]
        for id in order { runs[groups[id]![0].seriesName, default: 0] += 1 }

        var result: [ComicSection] = [], singles: [ComicRecord] = []
        for id in order {
            let comics = groups[id]!
            if comics.count == 1 { singles += comics; continue }
            result.append(ComicSection(id: id, title: comics[0].title.series,
                                       volume: runs[comics[0].seriesName]! > 1 ? comics[0].title.volume : nil,
                                       comics: comics, isCollapsed: collapsed.contains(id)))
        }
        if !singles.isEmpty {
            result.append(ComicSection(id: ComicSection.singlesID, title: "Single Issues", volume: nil,
                                       comics: singles, isCollapsed: collapsed.contains(ComicSection.singlesID)))
        }
        return result
    }
}

enum LibrarySort {
    static func apply(_ order: LibrarySortOrder, to list: [ComicRecord], lastRead: (ComicRecord) -> Date?) -> [ComicRecord] {
        switch order {
        case .manual:
            return list
        case .alphabetical:
            return byTitle(list)
        case .year:
            // Undated comics last.
            return byTitle(list).stablySorted { ($0.title.year ?? "9999") < ($1.title.year ?? "9999") }
        case .recentlyAdded:
            return byTitle(list).stablySorted(on: { $0.dateAdded ?? .distantPast }, by: >)
        case .recentlyRead:
            return byTitle(list).stablySorted(on: { lastRead($0) ?? .distantPast }, by: >)
        case .progress:
            // What is being read, then what is new, then what is done.
            return byTitle(list).stablySorted(on: {
                switch $0.status { case .inProgress(let f): return 2 + f; case .unread: return 1; case .finished: return 0 }
            }, by: >)
        }
    }

    /// Series by name as Finder sorts it, then run, then number: #2 before #10.
    static func byTitle(_ list: [ComicRecord]) -> [ComicRecord] {
        guard list.count > 1 else { return list }
        let names = Set(list.map(\.seriesName)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let rank = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0) })
        struct Key { let series: Int, run: Int, kind: Int, number: Double, record: ComicRecord }
        let keys = list.map { r in
            Key(series: rank[r.seriesName]!, run: r.runNumber, kind: r.title.numbering == "#" ? 0 : 1, number: r.title.order, record: r)
        }
        return keys.sorted { a, b in
            if a.series != b.series { return a.series < b.series }
            if a.run != b.run { return a.run < b.run }
            if a.kind != b.kind { return a.kind < b.kind }
            if a.number != b.number { return a.number < b.number }
            return a.record.name.localizedStandardCompare(b.record.name) == .orderedAscending
        }.map(\.record)
    }
}

extension Array {
    /// Sorts on a key worked out once per element; equal keys keep their order.
    func stablySorted<K: Comparable>(on key: (Element) -> K, by areInOrder: (K, K) -> Bool) -> [Element] {
        let keys = map(key)
        return indices.sorted { a, b in
            if areInOrder(keys[a], keys[b]) { return true }
            if areInOrder(keys[b], keys[a]) { return false }
            return a < b
        }.map { self[$0] }
    }

    func stablySorted(by areInOrder: (Element, Element) -> Bool) -> [Element] {
        indices.sorted { a, b in
            if areInOrder(self[a], self[b]) { return true }
            if areInOrder(self[b], self[a]) { return false }
            return a < b
        }.map { self[$0] }
    }
}
