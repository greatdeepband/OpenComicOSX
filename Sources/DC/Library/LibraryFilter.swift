import Foundation

// MARK: - Search

/// A typed search, split into words. Every word has to appear in the file name;
/// "#12" only matches issue 12, and a plain "12" puts issue 12 first.
struct SearchQuery: Equatable {
    private var words: [[UInt8]] = []
    private var exactIssues: [String] = []
    private var numbers: [String] = []

    init(_ text: String) {
        for word in foldedForSearch(text).split(whereSeparator: \.isWhitespace) {
            if word.first == "#", word.count > 1 {
                exactIssues.append(Self.withoutLeadingZeros(word.dropFirst()))
            } else {
                words.append(Array(word.utf8))
                if word.first?.isNumber == true { numbers.append(Self.withoutLeadingZeros(word)) }
            }
        }
    }

    var isEmpty: Bool { words.isEmpty && exactIssues.isEmpty }

    func matches(_ record: ComicRecord) -> Bool {
        matches(text: record.searchText, issue: record.title.issue)
    }

    func matches(text: String, issue: String?) -> Bool {
        guard exactIssues.allSatisfy({ $0 == issue?.lowercased() }) else { return false }
        guard !words.isEmpty else { return true }
        var text = text
        return text.withUTF8 { hay in
            words.allSatisfy { needle in memmem(hay.baseAddress!, hay.count, needle, needle.count) != nil }
        }
    }

    /// True when a typed number is this comic's issue number.
    func namesIssue(of record: ComicRecord) -> Bool {
        guard let issue = record.title.issue?.lowercased() else { return false }
        return numbers.contains(issue)
    }

    var hasNumber: Bool { !numbers.isEmpty }

    private static func withoutLeadingZeros(_ s: Substring) -> String {
        let trimmed = s.drop { $0 == "0" }
        return trimmed.first?.isNumber == true ? String(trimmed) : "0" + trimmed
    }
}

/// Where a search looks.
enum SearchScope: Hashable { case library, section }

// MARK: - Filter

enum StatusFilter: String, Codable, CaseIterable {
    case all, unread, inProgress, finished

    var label: String {
        switch self {
        case .all:        return "All"
        case .unread:     return "Unread"
        case .inProgress: return "In progress"
        case .finished:   return "Finished"
        }
    }
}

struct LibraryFilter: Codable, Equatable {
    var status: StatusFilter = .all
    var favoritedOnly: Bool = false
    /// Lowercased extensions; empty means every format.
    var formats: Set<String> = []

    var isActive: Bool { status != .all || favoritedOnly || !formats.isEmpty }

    func matches(status: ReadingStatus, isFavorite: Bool, format: String) -> Bool {
        switch (self.status, status) {
        case (.all, _), (.unread, .unread), (.inProgress, .inProgress), (.finished, .finished): break
        default: return false
        }
        if favoritedOnly && !isFavorite { return false }
        return formats.isEmpty || formats.contains(format.lowercased())
    }

    /// "Unread, favorites, CBR"
    var summary: String {
        var parts: [String] = []
        if status != .all { parts.append(status.label) }
        if favoritedOnly { parts.append("Favorites") }
        parts += formats.sorted().map { $0.uppercased() }
        return parts.joined(separator: ", ")
    }
}
