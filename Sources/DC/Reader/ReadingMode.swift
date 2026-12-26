import Foundation

/// How pages are laid out. Raw values are stored per comic; don't change them.
enum ReadingMode: String, CaseIterable {
    case singlePage     = "Single Page"
    case doublePage     = "Double Page"
    case verticalScroll = "Vertical Scroll"
    case verticalDouble = "Vertical Double"

    var isVertical: Bool { self == .verticalScroll || self == .verticalDouble }
    var isDouble: Bool { self == .doublePage || self == .verticalDouble }

    var title: String {
        switch self {
        case .singlePage:     return "Single page"
        case .doublePage:     return "Two pages"
        case .verticalScroll: return "Scroll"
        case .verticalDouble: return "Scroll, two pages"
        }
    }

    var symbol: String {
        switch self {
        case .singlePage:     return "rectangle.portrait"
        case .doublePage:     return "rectangle.portrait.split.2x1"
        case .verticalScroll: return "rectangle.split.1x2"
        case .verticalDouble: return "rectangle.split.2x2"
        }
    }
}

/// How a page fills the window in the paged modes.
enum PageFit: String, CaseIterable { case page, width }

/// Groups pages into what is shown together: one page, or a pair.
enum SpreadBuilder {
    /// - wide: per page, whether the scan is already a full two-page spread.
    /// - firstAlone: page 1 is a cover and stands alone, so 2–3, 4–5… face each
    ///   other as they do in print.
    static func spreads(wide: [Bool], double: Bool, firstAlone: Bool) -> [[Int]] {
        guard double else { return wide.indices.map { [$0] } }
        var out: [[Int]] = []
        var i = 0
        while i < wide.count {
            let alone = wide[i] || (i == 0 && firstAlone) || i + 1 >= wide.count || wide[i + 1]
            out.append(alone ? [i] : [i, i + 1])
            i += alone ? 1 : 2
        }
        return out
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
