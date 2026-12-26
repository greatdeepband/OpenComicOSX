import CoreGraphics
import Foundation

/// Where every card and header sits. Cards stretch to fill the row, so both
/// edges line up at any window width. Rows are all the same height, which makes
/// every lookup arithmetic, whatever the number of comics.
struct GridLayout: Equatable {
    struct Section: Equatable {
        /// Cards in this section that are laid out; none when it is collapsed.
        let count: Int
        /// Number of the section's first card.
        let first: Int
        let headerY: CGFloat
        let cardsY: CGFloat
        let bottom: CGFloat
    }

    static let sideInset: CGFloat = 24
    static let gap: CGFloat = 20
    static let rowGap: CGFloat = 22
    static let headerHeight: CGFloat = 44
    /// Width to height of the space for a cover. Most covers fill it; others keep their shape and stand on the same line.
    static let coverRatio: CGFloat = 0.65

    let width: CGFloat
    let columns: Int
    let cardWidth: CGFloat
    /// From one card's left edge to the next.
    private let pitch: CGFloat
    let captionHeight: CGFloat
    let sections: [Section]
    let height: CGFloat
    let count: Int

    var coverHeight: CGFloat { (cardWidth / Self.coverRatio).rounded() }
    var cardHeight: CGFloat { coverHeight + captionHeight }

    /// - Parameter counts: cards per section, 0 for a collapsed one.
    init(width: CGFloat, targetCardWidth: CGFloat, captionHeight: CGFloat, counts: [Int], hasHeaders: Bool) {
        self.width = width
        self.captionHeight = captionHeight
        let room = max(width - 2 * Self.sideInset, 60)
        columns = max(1, Int((room + Self.gap) / (targetCardWidth + Self.gap)))
        // Whole points, so covers sit on whole pixels; what is left over goes between the cards.
        cardWidth = ((room - CGFloat(columns - 1) * Self.gap) / CGFloat(columns)).rounded(.down)
        pitch = columns > 1 ? (room - cardWidth) / CGFloat(columns - 1) : 0
        let step = (cardWidth / Self.coverRatio).rounded() + captionHeight + Self.rowGap

        var y: CGFloat = 12, first = 0
        var list: [Section] = []
        for n in counts {
            let headerY = y
            if hasHeaders { y += Self.headerHeight }
            let cardsY = y, rows = (n + columns - 1) / columns
            y += CGFloat(rows) * step
            if hasHeaders, rows > 0 { y += 6 }
            list.append(Section(count: n, first: first, headerY: headerY, cardsY: cardsY, bottom: y))
            first += n
        }
        sections = list
        count = first
        height = y + 12
    }

    private var step: CGFloat { cardHeight + Self.rowGap }

    private func section(of index: Int) -> Section? { sections.last { $0.first <= index && $0.count > 0 } }

    func frame(_ index: Int) -> CGRect {
        guard let s = section(of: index) else { return .zero }
        let i = index - s.first
        return CGRect(x: (Self.sideInset + CGFloat(i % columns) * pitch).rounded(),
                      y: s.cardsY + CGFloat(i / columns) * step, width: cardWidth, height: cardHeight)
    }

    func headerFrame(_ section: Int) -> CGRect {
        CGRect(x: 0, y: sections[section].headerY, width: width, height: Self.headerHeight)
    }

    /// Cards that touch the band between two heights.
    func cards(from top: CGFloat, to bottom: CGFloat) -> Range<Int> {
        var low = Int.max, high = 0
        for s in sections where s.count > 0 && s.bottom > top && s.cardsY < bottom {
            let firstRow = max(0, Int((top - s.cardsY) / step))
            let lastRow = max(0, Int((bottom - s.cardsY) / step))
            low = min(low, s.first + min(firstRow * columns, s.count))
            high = max(high, s.first + min((lastRow + 1) * columns, s.count))
        }
        return low < high ? low..<high : 0..<0
    }

    func headers(from top: CGFloat, to bottom: CGFloat) -> [Int] {
        sections.indices.filter { sections[$0].headerY < bottom && sections[$0].headerY + Self.headerHeight > top }
    }

    func card(at point: CGPoint) -> Int? {
        let near = cards(from: point.y, to: point.y + 1)
        return near.first { frame($0).contains(point) }
    }

    func cards(in rect: CGRect) -> [Int] { cards(from: rect.minY, to: rect.maxY).filter { frame($0).intersects(rect) } }

    enum Direction { case left, right, up, down }

    /// Where an arrow key leads from a card. Up and down keep the column across sections.
    func neighbour(of index: Int, _ direction: Direction) -> Int {
        guard count > 0 else { return 0 }
        switch direction {
        case .left: return max(0, index - 1)
        case .right: return min(count - 1, index + 1)
        case .up, .down:
            guard let s = section(of: index) else { return index }
            let i = index - s.first, column = i % columns
            if direction == .down {
                if i + columns < s.count { return index + columns }
                if i / columns < (s.count - 1) / columns { return s.first + s.count - 1 }     // short last row
                guard let next = sections.first(where: { $0.first >= s.first + s.count && $0.count > 0 }) else { return index }
                return next.first + min(column, next.count - 1)
            }
            if i >= columns { return index - columns }
            guard let previous = sections.last(where: { $0.first + $0.count <= s.first && $0.count > 0 }) else { return index }
            let lastRow = (previous.count - 1) / columns * columns
            return previous.first + min(lastRow + column, previous.count - 1)
        }
    }

    /// The gap a drop at `point` falls into: a card goes in front of the returned number.
    func insertion(at point: CGPoint) -> Int {
        guard count > 0 else { return 0 }
        let near = cards(from: point.y, to: point.y + 1)
        if near.isEmpty { return point.y < (sections.first?.cardsY ?? 0) ? 0 : count }
        return near.first { point.x < frame($0).midX && point.y < frame($0).maxY + Self.rowGap } ?? near.upperBound
    }
}
