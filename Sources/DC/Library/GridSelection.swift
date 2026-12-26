import Combine
import Foundation

/// Which comics are selected, and where the keyboard is. Works like Finder:
/// a click selects one, ⌘ adds or removes, ⇧ takes everything since the last click.
struct GridSelection: Equatable {
    var selected: Set<URL> = []
    /// Where a ⇧ range starts.
    var anchor: URL?
    /// Where the arrow keys go on from.
    var focus: URL?

    mutating func click(_ url: URL, in order: [URL], command: Bool = false, shift: Bool = false) {
        if shift, let range = Self.range(from: anchor, to: url, in: order) {
            selected = command ? selected.union(range) : range
            focus = url
            return
        }
        if command {
            if selected.remove(url) == nil { selected.insert(url) }
        } else {
            selected = [url]
        }
        anchor = url
        focus = url
    }

    /// Moves with the keyboard; `extend` is ⇧.
    mutating func move(to url: URL, in order: [URL], extend: Bool) {
        if extend, let range = Self.range(from: anchor ?? focus, to: url, in: order) {
            selected = range
            anchor = anchor ?? focus
        } else {
            selected = [url]
            anchor = url
        }
        focus = url
    }

    mutating func clear() { selected = []; anchor = nil }

    /// Forgets comics that are gone.
    mutating func keep(_ isShown: (URL) -> Bool) {
        selected = selected.filter(isShown)
        if let a = anchor, !isShown(a) { anchor = nil }
        if let f = focus, !isShown(f) { focus = nil }
    }

    private static func range(from a: URL?, to b: URL, in order: [URL]) -> Set<URL>? {
        guard let a, let i = order.firstIndex(of: a), let j = order.firstIndex(of: b) else { return nil }
        return Set(order[min(i, j)...max(i, j)])
    }
}

/// How large the covers are. On its own, so dragging the slider touches the grid and nothing else.
@MainActor
final class CardSize: ObservableObject {
    @Published var width = CardWidth.standard
}

/// The search being typed. On its own, so a keystroke redraws results and not the window around them.
@MainActor
final class LibrarySearch: ObservableObject {
    @Published var query = ""
    @Published var scope = SearchScope.library

    var isActive: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// Whether results are shown instead of the section, and how many. Changes when a
/// search begins, ends and pauses, so the window need not follow every keystroke.
@MainActor
final class SearchStatus: ObservableObject {
    @Published var isActive = false
    @Published var found: Int?
}

/// The grid's own state, observed only by what shows it.
@MainActor
final class GridState: ObservableObject {
    @Published var state = GridSelection()
    @Published var isEmpty = false
    /// The comic Space is showing larger.
    @Published var preview: URL?
    /// "394 · Detective Comics #394" while typing to jump or dragging the scroll bar.
    @Published var jump: String?
    /// Comic files from outside hover over the grid.
    @Published var isDropTarget = false
    /// Comics being dragged out of the grid.
    var dragged: [URL] = []

    let reloadCovers = PassthroughSubject<Void, Never>()
    /// Select and show a comic, wherever it is in the grid.
    let reveal = PassthroughSubject<URL, Never>()
    /// Give the grid the keyboard.
    let takeKeyboard = PassthroughSubject<Void, Never>()

    var selection: Set<URL> {
        get { state.selected }
        set { if state.selected != newValue { state.selected = newValue } }
    }
}

// MARK: - Typing to jump

/// Finds the comic meant by typed letters: "394", "det", "batman 404".
enum TypeSelect {
    static func match(_ typed: String, in comics: [ComicRecord], from current: ComicRecord?) -> ComicRecord? {
        let text = foldedForSearch(typed).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        if text.first!.isNumber || text.first == "#" {
            let number = text.first == "#" ? String(text.dropFirst()) : text
            // The series the reader is in comes first.
            let here = current.map { c in comics.filter { $0.seriesID == c.seriesID } } ?? []
            return issue(number, in: here) ?? issue(number, in: comics) ?? bySeries(text, in: comics)
        }
        if let hit = bySeries(text, in: comics) { return hit }
        // "batman 404": a series and a number.
        guard let space = text.lastIndex(where: { $0 == " " || $0 == "#" }), let first = text[text.index(after: space)...].first, first.isNumber else { return nil }
        let series = text[..<space].trimmingCharacters(in: CharacterSet(charactersIn: " #"))
        let number = String(text[text.index(after: space)...])
        let candidates = comics.filter { $0.seriesName.hasPrefix(series) }
        return issue(number, in: candidates) ?? issue(number, in: comics.filter { $0.seriesName.contains(series) })
    }

    private static func issue(_ number: String, in comics: [ComicRecord]) -> ComicRecord? {
        comics.first { $0.title.issue?.lowercased() == number } ?? comics.first { $0.title.issue?.lowercased().hasPrefix(number) == true }
    }

    private static func bySeries(_ text: String, in comics: [ComicRecord]) -> ComicRecord? {
        comics.first { $0.seriesName.hasPrefix(text) } ?? comics.first { $0.seriesName.contains(" " + text) }
    }
}
