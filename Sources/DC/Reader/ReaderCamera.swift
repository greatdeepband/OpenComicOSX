import CoreGraphics
import Foundation

/// Where every page is on screen, and how that changes over time.
///
/// Pure geometry: no AppKit, no Metal, so all of it can be unit-tested. The
/// canvas feeds it gestures and time and draws what `visiblePages()` returns.
/// All coordinates are view points with a top-left origin.
///
/// Two layouts share one camera:
/// - paged: spreads sit side by side on a strip, `position` says which one is
///   in front (fractions are mid-turn); `zoom` and `pan` move inside a spread.
/// - vertical: spreads are stacked in a column, `scrollY` is the top edge.
final class ReaderCamera {
    struct Placed: Equatable {
        let page: Int
        let rect: CGRect
    }

    // MARK: Layout inputs

    private(set) var sizes: [CGSize] = []
    private(set) var spreads: [[Int]] = []
    private(set) var spreadOfPage: [Int] = []
    private(set) var mode: ReadingMode = .singlePage
    private(set) var isRTL = false
    private(set) var fit: PageFit = .page
    private(set) var viewport: CGSize = .zero

    // MARK: State. `x` is what is drawn now, `xTarget` is where it is heading.

    private(set) var position: CGFloat = 0
    private(set) var positionTarget: CGFloat = 0
    private(set) var zoom: CGFloat = 1
    private(set) var zoomTarget: CGFloat = 1
    private(set) var pan: CGPoint = .zero
    private(set) var panTarget: CGPoint = .zero
    private(set) var scrollY: CGFloat = 0
    private(set) var scrollTarget: CGFloat = 0
    /// Column width of the vertical modes, as a share of the window.
    private(set) var column: CGFloat = 1

    /// The panel being shown in panel-by-panel reading, if any.
    private(set) var focus: Placed?

    private var rows: [CGRect] = []          // vertical layout, one per spread
    private(set) var contentHeight: CGFloat = 0
    private var isDragging = false

    static let maxZoom: CGFloat = 10
    static let pageGap: CGFloat = 24
    static let columnRange: ClosedRange<CGFloat> = 0.25...4

    var spreadCount: Int { spreads.count }
    var isZoomed: Bool { !mode.isVertical && zoomTarget > 1.01 }

    // MARK: - Setup

    func setPages(_ sizes: [CGSize]) {
        self.sizes = sizes.map { CGSize(width: max($0.width, 1), height: max($0.height, 1)) }
    }

    /// Applies layout settings while keeping the reader on the same page, and in
    /// the scrolling modes on the same line of it.
    func configure(mode: ReadingMode, isRTL: Bool, fit: PageFit, firstAlone: Bool) {
        let anchor = self.anchor
        let changedMode = mode != self.mode
        self.mode = mode
        self.isRTL = isRTL
        self.fit = fit
        spreads = SpreadBuilder.spreads(wide: sizes.map { $0.width > $0.height * 1.2 },
                                        double: mode.isDouble, firstAlone: firstAlone)
        spreadOfPage = Array(repeating: 0, count: sizes.count)
        for (i, s) in spreads.enumerated() { for p in s { spreadOfPage[p] = i } }
        focus = nil
        rebuildRows()
        restore(changedMode && !mode.isVertical ? (anchor.page, 0) : anchor)
    }

    func resize(to size: CGSize) {
        guard size != viewport, size.width > 1, size.height > 1 else { return }
        let anchor = self.anchor
        let old = viewport
        viewport = size
        rebuildRows()
        if mode.isVertical {
            restore(anchor)
        } else {
            if old.width > 1 {   // keep looking at the same spot of a zoomed page
                pan = CGPoint(x: pan.x * size.width / old.width, y: pan.y * size.height / old.height)
            }
            if let focus { show(panel: focus.rect, of: focus.page, animated: false) } else { pan = clampedPan(pan, zoom); panTarget = pan }
        }
    }

    func setColumn(_ value: CGFloat) {
        column = value.clamped(to: Self.columnRange)
        rebuildRows()
    }

    // MARK: - Position in the comic

    /// The page being read, and in the scrolling modes how far down it the window starts.
    var anchor: (page: Int, fraction: CGFloat) {
        guard !spreads.isEmpty else { return (0, 0) }
        guard mode.isVertical else { return (spreads[currentSpread][0], 0) }
        guard !rows.isEmpty else { return (0, 0) }
        let i = row(at: scrollTarget)
        return (spreads[i][0], ((scrollTarget - rows[i].minY) / max(rows[i].height, 1)).clamped(to: 0...1))
    }

    func restore(_ anchor: (page: Int, fraction: CGFloat)) {
        guard !spreads.isEmpty else { return }
        let spread = spreadOfPage[anchor.page.clamped(to: 0...(sizes.count - 1))]
        zoom = 1; zoomTarget = 1; focus = nil
        if mode.isVertical {
            scrollY = clampedScroll(rows.isEmpty ? 0 : rows[spread].minY + rows[spread].height * anchor.fraction)
            scrollTarget = scrollY
            pan = .zero; panTarget = .zero
        } else {
            position = CGFloat(spread); positionTarget = position
            pan = startPan(of: spread, forward: true); panTarget = pan
        }
    }

    var currentSpread: Int {
        guard !spreads.isEmpty else { return 0 }
        if mode.isVertical {
            guard !rows.isEmpty else { return 0 }
            // The page a third of the way down is the one being read; at the very
            // end it is the last one, even if it never reaches that line.
            if scrollTarget >= max(0, contentHeight - viewport.height) - 1 { return spreads.count - 1 }
            return row(at: scrollTarget + viewport.height * 0.33)
        }
        return Int(positionTarget.rounded()).clamped(to: 0...(spreads.count - 1))
    }

    var currentPage: Int { spreads.isEmpty ? 0 : spreads[currentSpread][0] }

    /// Every page of the current spread, so page 3 of a 2–3 pair counts as reached.
    var currentPages: [Int] { spreads.isEmpty ? [] : spreads[currentSpread] }

    /// The card after the last page: its rectangle, once any of it is in view.
    var endCardRect: CGRect? {
        guard !spreads.isEmpty, viewport.width > 1 else { return nil }
        if mode.isVertical {
            let y = contentHeight - scrollY
            return y < viewport.height ? CGRect(x: 0, y: y, width: viewport.width, height: viewport.height) : nil
        }
        let offset = (CGFloat(spreads.count) - position) * direction * (viewport.width + Self.pageGap)
        return abs(offset) < viewport.width ? CGRect(x: offset, y: 0, width: viewport.width, height: viewport.height) : nil
    }

    var isAtEndCard: Bool {
        guard !spreads.isEmpty else { return false }
        return mode.isVertical ? scrollTarget > contentHeight - viewport.height * 0.5
                               : positionTarget > CGFloat(spreads.count) - 0.5
    }

    // MARK: - Commands

    /// Turns by whole spreads. Returns false when there is nowhere further to go.
    @discardableResult
    func turn(_ step: Int, animated: Bool = true) -> Bool {
        guard !spreads.isEmpty else { return false }
        if mode.isVertical {
            let here = row(at: scrollTarget + 2)
            // Going back from the middle of a page first returns to its top.
            let backInPage = step < 0 && scrollTarget - rows[here].minY > 24
            let next = backInPage ? here : here + step
            if next >= spreads.count { return scroll(to: contentHeight, animated: animated) }
            guard next >= 0 else { return scroll(to: 0, animated: animated) }
            return scroll(to: rows[next].minY, animated: animated)
        }
        let from = Int(positionTarget.rounded())
        let next = (from + step).clamped(to: 0...spreads.count)
        guard next != from else { return false }
        go(toSpread: next, forward: step > 0, animated: animated)
        return true
    }

    func go(toPage page: Int, animated: Bool = true) {
        guard !sizes.isEmpty else { return }
        let spread = spreadOfPage[page.clamped(to: 0...(sizes.count - 1))]
        if mode.isVertical { scroll(to: rows[spread].minY, animated: animated) }
        else { go(toSpread: spread, forward: true, animated: animated) }
    }

    private func go(toSpread spread: Int, forward: Bool, animated: Bool) {
        let distance = abs(CGFloat(spread) - position)
        positionTarget = CGFloat(spread)
        focus = nil
        zoomTarget = 1
        panTarget = startPan(of: spread, forward: forward)
        if !animated {
            position = positionTarget; zoom = 1; pan = panTarget
        } else {
            // The incoming page is already at its resting place; only the strip moves.
            zoom = 1; pan = panTarget
            // A long jump slides one page's width, not the whole book.
            if distance > 1.5 { position = positionTarget - (positionTarget > position ? 1 : -1) }
        }
    }

    /// Space bar: down the page, then across it, then on to the next one.
    @discardableResult
    func advance(_ step: Int) -> Bool {
        guard !spreads.isEmpty else { return false }
        let stride = viewport.height * 0.85 * CGFloat(step)
        if mode.isVertical {
            let target = scrollTarget + stride
            if step > 0, scrollTarget < contentHeight - viewport.height - 1 {
                return scroll(to: min(target, contentHeight - viewport.height), animated: true)
            }
            return scroll(to: step > 0 ? contentHeight : target, animated: true)
        }
        let limit = panLimit(zoomTarget)
        if limit.height > 1 {
            let y = (panTarget.y - stride).clamped(to: -limit.height...limit.height)
            if abs(y - panTarget.y) > 4 { panTarget.y = y; return true }
            // Bottom reached: a wide spread continues at the top of its other half.
            if limit.width > 1 {
                let toward = -direction * CGFloat(step) * limit.width
                if abs(toward - panTarget.x) > 4 {
                    panTarget = CGPoint(x: toward, y: limit.height * CGFloat(step)); return true
                }
            }
        }
        return turn(step)
    }

    @discardableResult
    func scroll(to y: CGFloat, animated: Bool) -> Bool {
        let clamped = clampedScroll(y)
        let moved = abs(clamped - scrollTarget) > 0.5
        scrollTarget = clamped
        if !animated { scrollY = clamped }
        return moved
    }

    /// Line-by-line scrolling with the arrow keys or a mouse wheel.
    func nudge(dx: CGFloat, dy: CGFloat) {
        if mode.isVertical {
            scroll(to: scrollTarget - dy, animated: true)
        } else {
            panTarget = clampedPan(CGPoint(x: panTarget.x + dx, y: panTarget.y + dy), zoomTarget)
        }
    }

    // MARK: - Zoom

    /// Multiplies the zoom, keeping whatever is under `point` where it is.
    func zoom(by factor: CGFloat, at point: CGPoint, animated: Bool) {
        focus = nil
        if mode.isVertical {
            let i = row(at: scrollTarget + point.y)
            guard !rows.isEmpty else { return }
            let within = (scrollTarget + point.y - rows[i].minY) / max(rows[i].height, 1)
            let before = column
            setColumn(column * factor)
            let applied = column / before
            pan.x = clampedPanX((pan.x + viewport.width / 2 - point.x) * applied - viewport.width / 2 + point.x)
            panTarget.x = pan.x
            scrollY = clampedScroll(rows[i].minY + rows[i].height * within - point.y)
            scrollTarget = scrollY
            return
        }
        // While the fingers are down the page may shrink a little past "fits";
        // it springs back when they lift.
        let next = (zoomTarget * factor).clamped(to: (animated ? 1 : 0.7)...Self.maxZoom)
        setZoom(next, at: point, animated: animated)
    }

    private func setZoom(_ next: CGFloat, at point: CGPoint, animated: Bool) {
        let c = CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        let r = next / zoomTarget
        var p = CGPoint(x: point.x - c.x - (point.x - c.x - panTarget.x) * r,
                        y: point.y - c.y - (point.y - c.y - panTarget.y) * r)
        p = clampedPan(p, next)
        zoomTarget = next; panTarget = p
        if !animated { zoom = next; pan = p }
    }

    func endZoomGesture() {
        guard !mode.isVertical, zoomTarget < 1.02 else { return }
        zoomTarget = 1
        panTarget = clampedPan(panTarget, 1)
    }

    func resetZoom(animated: Bool = true) {
        focus = nil
        if mode.isVertical {
            zoom(by: 1 / column, at: CGPoint(x: viewport.width / 2, y: viewport.height / 3), animated: animated)
            return
        }
        zoomTarget = 1
        panTarget = startPan(of: currentSpread, forward: true)
        if !animated { zoom = 1; pan = panTarget }
    }

    /// Moves in on part of a page (`rect` is 0…1 within it), as large as it fits.
    func show(panel rect: CGRect, of page: Int, animated: Bool = true, margin: CGFloat = 0.94) {
        guard !mode.isVertical, page < sizes.count else { return }
        let spread = spreadOfPage[page]
        guard let base = frames(of: spread, zoom: 1, pan: .zero, offset: 0).first(where: { $0.page == page })?.rect else { return }
        let r = CGRect(x: base.minX + rect.minX * base.width, y: base.minY + rect.minY * base.height,
                       width: max(rect.width * base.width, 1), height: max(rect.height * base.height, 1))
        let z = min(viewport.width * margin / r.width, viewport.height * margin / r.height).clamped(to: 0.5...Self.maxZoom)
        let c = CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        if spread != Int(positionTarget.rounded()) || position != positionTarget {
            position = CGFloat(spread); positionTarget = position
        }
        zoomTarget = z
        panTarget = CGPoint(x: -(r.midX - c.x) * z, y: -(r.midY - c.y) * z)
        focus = Placed(page: page, rect: rect)
        if !animated { zoom = z; pan = panTarget }
    }

    // MARK: - Trackpad

    /// Two-finger movement. Returns false when the camera could not use any of it.
    @discardableResult
    func drag(dx: CGFloat, dy: CGFloat) -> Bool {
        if mode.isVertical {
            scrollY = clampedScroll(scrollTarget - dy)
            scrollTarget = scrollY
            pan.x = clampedPanX(pan.x + dx); panTarget.x = pan.x
            return true
        }
        let p = clampedPan(CGPoint(x: panTarget.x + dx, y: panTarget.y + dy), zoomTarget)
        let moved = p != panTarget
        pan = p; panTarget = p
        if moved { focus = nil }
        return moved
    }

    var canPan: CGSize { panLimit(zoomTarget) }

    /// Follows the fingers between pages, with resistance past either end.
    func dragStrip(by dx: CGFloat) {
        guard !mode.isVertical, !spreads.isEmpty else { return }
        isDragging = true
        var delta = -dx / (viewport.width + Self.pageGap) * direction
        let last = CGFloat(spreads.count)
        if (position + delta) < 0 || (position + delta) > last { delta *= 0.3 }
        position = (position + delta).clamped(to: -0.25...(last + 0.25))
        positionTarget = position
    }

    /// Fingers lifted: settle on the page the movement was heading for.
    func endStripDrag(from start: Int, velocity: CGFloat) {
        guard isDragging else { return }
        isDragging = false
        let moved = position - CGFloat(start)
        let speed = -velocity / (viewport.width + Self.pageGap) * direction    // spreads per second
        var next = start
        if moved > 0.28 || (speed > 0.5 && moved > 0.02) { next = start + 1 }
        if moved < -0.28 || (speed < -0.5 && moved < -0.02) { next = start - 1 }
        next = next.clamped(to: 0...spreads.count)
        positionTarget = CGFloat(next)
        if next != start {
            zoom = 1; zoomTarget = 1; focus = nil
            pan = startPan(of: next, forward: next > start); panTarget = pan
        }
    }

    // MARK: - Time

    var isMoving: Bool {
        abs(position - positionTarget) > 0.0004 || abs(zoom - zoomTarget) > 0.0005
            || abs(pan.x - panTarget.x) > 0.2 || abs(pan.y - panTarget.y) > 0.2 || abs(scrollY - scrollTarget) > 0.2
    }

    /// Moves everything toward its target. Returns true while still moving.
    @discardableResult
    func tick(_ dt: CGFloat) -> Bool {
        guard isMoving else { settle(); return false }
        func ease(_ v: inout CGFloat, _ target: CGFloat, _ rate: CGFloat) { v += (target - v) * (1 - exp(-rate * dt)) }
        ease(&position, positionTarget, 17)
        let rate: CGFloat = focus == nil ? 20 : 11
        ease(&zoom, zoomTarget, rate)
        ease(&pan.x, panTarget.x, rate); ease(&pan.y, panTarget.y, rate)
        ease(&scrollY, scrollTarget, 16)
        if !isMoving { settle() }
        return true
    }

    func settle() { position = positionTarget; zoom = zoomTarget; pan = panTarget; scrollY = scrollTarget }

    // MARK: - What is on screen

    func visiblePages() -> [Placed] {
        guard viewport.width > 1, !spreads.isEmpty else { return [] }
        let screen = CGRect(origin: .zero, size: viewport)
        if mode.isVertical {
            guard !rows.isEmpty else { return [] }
            var out: [Placed] = []
            var i = row(at: scrollY)
            while i < rows.count, rows[i].minY - scrollY < viewport.height {
                out += verticalFrames(of: i).map { Placed(page: $0.page, rect: $0.rect.offsetBy(dx: pan.x, dy: -scrollY)) }
                i += 1
            }
            return out.filter { $0.rect.intersects(screen) }
        }
        let front = positionTarget.rounded()
        let low = Int(position.rounded(.down)).clamped(to: 0...(spreads.count - 1))
        let high = Int(position.rounded(.up)).clamped(to: 0...(spreads.count - 1))
        var out: [Placed] = []
        for s in low...high {
            let mine = CGFloat(s) == front
            let offset = (CGFloat(s) - position) * direction * (viewport.width + Self.pageGap)
            out += frames(of: s, zoom: mine ? zoom : 1, pan: mine ? pan : startPan(of: s, forward: CGFloat(s) > front), offset: offset)
        }
        return out.filter { $0.rect.intersects(screen) }
    }

    /// Pages worth having ready: on screen, then ahead, then just behind.
    func wantedPages(ahead: Int) -> [Int] {
        guard !spreads.isEmpty else { return [] }
        var order = visiblePages().map(\.page)
        let here = currentSpread
        for d in 0...ahead {
            if here + d < spreads.count { order += spreads[here + d] }
            if d == 1, here - d >= 0 { order += spreads[here - d] }
        }
        var seen = Set<Int>()
        return order.filter { seen.insert($0).inserted }
    }

    func page(at point: CGPoint) -> (page: Int, point: CGPoint)? {
        guard let hit = visiblePages().first(where: { $0.rect.contains(point) }) else { return nil }
        return (hit.page, CGPoint(x: (point.x - hit.rect.minX) / hit.rect.width, y: (point.y - hit.rect.minY) / hit.rect.height))
    }

    // MARK: - Geometry

    private var direction: CGFloat { isRTL ? -1 : 1 }

    /// Facing pages are drawn at the same height, as they are in print, even if
    /// their scans differ in size.
    private func aspect(of spread: Int) -> CGFloat {
        spreads[spread].reduce(0) { $0 + sizes[$1].width / sizes[$1].height }
    }

    private func baseSize(of spread: Int) -> CGSize {
        let a = aspect(of: spread)
        let height = fit == .width ? viewport.width / a : min(viewport.height, viewport.width / a)
        return CGSize(width: height * a, height: height)
    }

    private func frames(of spread: Int, zoom: CGFloat, pan: CGPoint, offset: CGFloat) -> [Placed] {
        let b = baseSize(of: spread)
        let size = CGSize(width: b.width * zoom, height: b.height * zoom)
        let origin = CGPoint(x: (viewport.width - size.width) / 2 + pan.x + offset, y: (viewport.height - size.height) / 2 + pan.y)
        return split(spread, into: CGRect(origin: origin, size: size))
    }

    private func split(_ spread: Int, into rect: CGRect) -> [Placed] {
        var x = rect.minX
        let pages = isRTL ? spreads[spread].reversed() : spreads[spread]
        return pages.map { p in
            let w = rect.height * sizes[p].width / sizes[p].height
            defer { x += w }
            return Placed(page: p, rect: CGRect(x: x, y: rect.minY, width: w, height: rect.height))
        }
    }

    private func panLimit(_ zoom: CGFloat) -> CGSize {
        guard !spreads.isEmpty else { return .zero }
        let b = baseSize(of: Int(positionTarget.rounded()).clamped(to: 0...(spreads.count - 1)))
        return CGSize(width: max(0, (b.width * zoom - viewport.width) / 2), height: max(0, (b.height * zoom - viewport.height) / 2))
    }

    private func clampedPan(_ p: CGPoint, _ zoom: CGFloat) -> CGPoint {
        let l = panLimit(zoom)
        return CGPoint(x: p.x.clamped(to: -l.width...l.width), y: p.y.clamped(to: -l.height...l.height))
    }

    private func clampedPanX(_ x: CGFloat) -> CGFloat {
        let l = max(0, (viewport.width * column - viewport.width) / 2)
        return x.clamped(to: -l...l)
    }

    /// Where a spread starts: its top reading corner, or its end when paging back.
    private func startPan(of spread: Int, forward: Bool) -> CGPoint {
        guard fit == .width, spread < spreads.count else { return .zero }
        let over = max(0, (baseSize(of: spread).height - viewport.height) / 2)
        return CGPoint(x: 0, y: forward ? over : -over)
    }

    private func rebuildRows() {
        rows = []; contentHeight = 0
        guard mode.isVertical, viewport.width > 1, !spreads.isEmpty else { return }
        let width = viewport.width * column
        // Webtoon strips are one drawing cut into pieces: no gaps between them.
        let strips = sizes.filter { $0.height > $0.width * 2.2 }.count * 2 > sizes.count
        let gap: CGFloat = strips ? 0 : 6
        var y: CGFloat = 0
        for i in spreads.indices {
            let lonelyHalf = mode.isDouble && spreads[i].count == 1 && sizes[spreads[i][0]].width <= sizes[spreads[i][0]].height * 1.2
            let w = lonelyHalf ? width / 2 : width
            let h = w / aspect(of: i)
            rows.append(CGRect(x: (viewport.width - w) / 2, y: y, width: w, height: h))
            y += h + gap
        }
        contentHeight = max(0, y - gap)
    }

    private func verticalFrames(of i: Int) -> [Placed] { split(i, into: rows[i]) }

    private func row(at y: CGFloat) -> Int {
        var lo = 0, hi = rows.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if rows[mid].minY <= y { lo = mid } else { hi = mid - 1 }
        }
        return max(lo, 0)
    }

    private func clampedScroll(_ y: CGFloat) -> CGFloat {
        // One window's worth past the last page belongs to the end card.
        y.clamped(to: 0...max(0, contentHeight))
    }
}
