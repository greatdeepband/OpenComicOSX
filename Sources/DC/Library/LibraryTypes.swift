import Foundation

/// The selected row in the sidebar.
enum LibrarySection: Hashable, Codable {
    case home
    case favorites
    case recents
    case allComics
    case stickers
    case gallery(UUID)

    var storageKey: String {
        switch self {
        case .home:         return "home"
        case .favorites:    return "favorites"
        case .recents:      return "recents"
        case .allComics:    return "allComics"
        case .stickers:     return "stickers"
        case .gallery(let id): return "gallery.\(id.uuidString)"
        }
    }

    var galleryID: UUID? { if case .gallery(let id) = self { return id } else { return nil } }

    /// Sections that show a grid of comics.
    var hasGrid: Bool { self != .home && self != .stickers }
}

/// Card widths, in points. The cards stretch from here to fill the row.
enum CardWidth {
    static let range: ClosedRange<Double> = 104...260
    static let standard = 148.0
    /// One press of ⌘+ or ⌘−.
    static let step = 1.18

    static func clamp(_ w: Double) -> Double { min(max(w, range.lowerBound), range.upperBound) }

    /// The four sizes of earlier versions.
    static func from(legacy name: String?) -> Double? {
        switch name {
        case "small": return 140
        case "medium": return 170
        case "large": return 215
        case "extraLarge": return 260
        default: return nil
        }
    }
}

enum LibrarySortOrder: String, CaseIterable, Codable {
    case manual
    case alphabetical
    case year
    case recentlyAdded
    case recentlyRead
    case progress

    var label: String {
        switch self {
        case .manual:         return "Custom Order"
        case .alphabetical:   return "Title"
        case .year:           return "Year"
        case .recentlyAdded:  return "Date Added"
        case .recentlyRead:   return "Last Read"
        case .progress:       return "Progress"
        }
    }
}
