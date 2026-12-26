import CoreGraphics
import Foundation

/// Finds the panels on a comic page, in reading order.
///
/// Pages are drawn on a plain gutter, white or black. Everything reachable from
/// the page edge through gutter-coloured pixels is outside; what remains are
/// islands, and each island is a panel (or a few that touch, which are then cut
/// along straight gutters). Works on a small preview in a few milliseconds.
enum PanelDetector {
    /// Panels as rectangles in 0…1 page coordinates, top-left origin. Empty when
    /// the page has no clear layout: a splash page, a cover, painted full-bleed art.
    static func panels(in image: CGImage, rtl: Bool = false) -> [CGRect] {
        guard let page = Gray(image) else { return [] }
        var best: [Box] = []
        // The likelier gutter colour first; then the same with more allowance for
        // stained, uneven paper; then the other colour.
        let light = page.edgeIsLight
        for (white, slack) in light ? [(true, 1), (true, 2), (true, 3), (false, 1)] : [(false, 1), (true, 1)] {
            let found = islands(page, gutterIsWhite: white, slack: slack)
            if found.count > best.count { best = found }
            if best.count >= 3 { break }
        }
        guard best.count >= 2 else { return [] }
        let covered = best.reduce(0) { $0 + $1.area }
        guard Double(covered) > 0.35 * Double(page.width * page.height) else { return [] }
        return order(best, rtl: rtl).map {
            CGRect(x: CGFloat($0.x0) / CGFloat(page.width), y: CGFloat($0.y0) / CGFloat(page.height),
                   width: CGFloat($0.x1 - $0.x0) / CGFloat(page.width), height: CGFloat($0.y1 - $0.y0) / CGFloat(page.height))
        }
    }

    /// The panel under a point, allowing a little slack at its edges.
    static func panel(at p: CGPoint, in panels: [CGRect]) -> CGRect? {
        panels.filter { $0.insetBy(dx: -0.01, dy: -0.01).contains(p) }.min { $0.width * $0.height < $1.width * $1.height }
    }

    // MARK: - Implementation

    struct Box: Equatable {
        var x0: Int, y0: Int, x1: Int, y1: Int      // x1, y1 exclusive
        var w: Int { x1 - x0 }
        var h: Int { y1 - y0 }
        var area: Int { max(0, w) * max(0, h) }
        func overlap(_ o: Box) -> Int { max(0, min(x1, o.x1) - max(x0, o.x0)) * max(0, min(y1, o.y1) - max(y0, o.y0)) }
        func union(_ o: Box) -> Box { Box(x0: min(x0, o.x0), y0: min(y0, o.y0), x1: max(x1, o.x1), y1: max(y1, o.y1)) }
    }

    /// The page in grey, 0…255.
    struct Gray {
        let width: Int, height: Int
        let px: [UInt8]

        init?(_ image: CGImage) {
            let scale = min(1, 960 / CGFloat(max(image.width, image.height)))
            let w = max(1, Int(CGFloat(image.width) * scale)), h = max(1, Int(CGFloat(image.height) * scale))
            var data = [UInt8](repeating: 255, count: w * h)
            let ok = data.withUnsafeMutableBytes { raw -> Bool in
                guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                c.interpolationQuality = .medium
                c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard ok, w > 40, h > 40 else { return nil }
            width = w; height = h; px = data
        }

        /// Median of a thin frame just inside the page edge.
        private var edge: [UInt8] {
            var out: [UInt8] = []
            let m = max(2, width / 100)
            for x in stride(from: m, to: width - m, by: 2) { out.append(px[m * width + x]); out.append(px[(height - 1 - m) * width + x]) }
            for y in stride(from: m, to: height - m, by: 2) { out.append(px[y * width + m]); out.append(px[y * width + width - 1 - m]) }
            return out.sorted()
        }
        var edgeIsLight: Bool { let e = edge; return e[e.count / 2] > 110 }

        /// The gutter's own shade: old paper is yellow, not white.
        func paper(white: Bool) -> Int {
            let e = edge
            return white ? max(Int(e[e.count * 7 / 10]), 150) : min(Int(e[e.count * 3 / 10]), 60)
        }
    }

    private static func islands(_ page: Gray, gutterIsWhite: Bool, slack: Int) -> [Box] {
        let w = page.width, h = page.height
        let paper = page.paper(white: gutterIsWhite)
        var isGutter = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) { isGutter[i] = gutterIsWhite ? Int(page.px[i]) >= paper - 4 - 22 * slack : Int(page.px[i]) <= paper + 4 + 12 * slack }

        // Flood in from the edges through gutter pixels. A scan's own dark rim must
        // not wall the flood off, so it starts anywhere in a narrow border.
        var outside = [Bool](repeating: false, count: w * h)
        var stack: [Int] = []
        let rim = max(3, w / 40)
        for y in 0..<h {
            for x in 0..<w where (x < rim || y < rim || x >= w - rim || y >= h - rim) && isGutter[y * w + x] {
                outside[y * w + x] = true; stack.append(y * w + x)
            }
        }
        while let i = stack.popLast() {
            let x = i % w, y = i / w
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < w && ny < h {
                let n = ny * w + nx
                if !outside[n], isGutter[n] { outside[n] = true; stack.append(n) }
            }
        }

        // Connected islands of what is left.
        var seen = outside
        var boxes: [Box] = []
        for start in 0..<(w * h) where !seen[start] {
            seen[start] = true
            stack = [start]
            var b = Box(x0: w, y0: h, x1: 0, y1: 0)
            var count = 0
            while let i = stack.popLast() {
                let x = i % w, y = i / w
                count += 1
                b.x0 = min(b.x0, x); b.y0 = min(b.y0, y); b.x1 = max(b.x1, x + 1); b.y1 = max(b.y1, y + 1)
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < w && ny < h {
                    let n = ny * w + nx
                    if !seen[n] { seen[n] = true; stack.append(n) }
                }
            }
            if count > w * h / 4000 { boxes.append(b) }
        }

        // Panels that touch, or that a balloon bridges, come out as one island:
        // cut those along straight lines that are almost entirely gutter.
        var cut: [Box] = []
        for b in boxes { split(b, isGutter: outside, width: w, depth: 0, into: &cut) }

        // Captions, balloons and page numbers join the panel they sit on or beside.
        let minPanel = Double(w * h) * 0.012
        var panels = cut.filter { Double($0.area) >= minPanel && $0.w > w / 12 && $0.h > h / 22 }
        for bit in cut where !panels.contains(bit) {
            if let i = panels.indices.max(by: { panels[$0].overlap(bit) < panels[$1].overlap(bit) }), panels[i].overlap(bit) * 3 > bit.area {
                panels[i] = panels[i].union(bit)
            }
        }
        // Overlapping pieces of one drawing merge; an inset stays its own panel.
        var merged = true
        while merged {
            merged = false
            outer: for i in panels.indices {
                for j in panels.indices where j > i {
                    let common = panels[i].overlap(panels[j]), smaller = min(panels[i].area, panels[j].area)
                    if common * 10 > smaller * 9 || (common * 2 > smaller && smaller * 6 < max(panels[i].area, panels[j].area)) {
                        panels[i] = panels[i].union(panels[j]); panels.remove(at: j)
                        merged = true
                        break outer
                    }
                }
            }
        }
        // Panels have straight sides and stay apart. If much of what was found
        // doesn't, these are figures on a plain ground, not a layout.
        let total = panels.reduce(0) { $0 + $1.area }
        let ragged = panels.filter { straightness($0, outside: outside, width: w) < 0.5 }.reduce(0) { $0 + $1.area }
        var shared = 0
        for i in panels.indices { for j in panels.indices where j > i { shared += panels[i].overlap(panels[j]) } }
        guard total > 0, ragged * 100 < total * 22, shared * 100 < total * 9 else { return [] }
        // Nothing on the page may be left out of the panels.
        var art = 0, inside = 0
        for y in stride(from: 0, to: h, by: 3) {
            for x in stride(from: 0, to: w, by: 3) where !outside[y * w + x] {
                art += 1
                if panels.contains(where: { x >= $0.x0 && x < $0.x1 && y >= $0.y0 && y < $0.y1 }) { inside += 1 }
            }
        }
        guard inside * 100 >= art * 93 else { return [] }
        // One "panel" covering the page means the art runs to the edge.
        if panels.count == 1, panels[0].area * 10 > w * h * 8 { return [] }
        return panels
    }

    /// How much of a box's outline its contents really touch, 0…1: the average
    /// over its sides, leaving out the worst one (a figure may break one border).
    private static func straightness(_ b: Box, outside: [Bool], width w: Int) -> Double {
        let near = max(3, min(b.w, b.h) / 22)
        var sides = [Double](repeating: 0, count: 4)
        for y in b.y0..<b.y1 {
            if (0..<near).contains(where: { !outside[y * w + min(b.x0 + $0, b.x1 - 1)] }) { sides[0] += 1 }
            if (0..<near).contains(where: { !outside[y * w + max(b.x1 - 1 - $0, b.x0)] }) { sides[1] += 1 }
        }
        for x in b.x0..<b.x1 {
            if (0..<near).contains(where: { !outside[min(b.y0 + $0, b.y1 - 1) * w + x] }) { sides[2] += 1 }
            if (0..<near).contains(where: { !outside[max(b.y1 - 1 - $0, b.y0) * w + x] }) { sides[3] += 1 }
        }
        let shares = [sides[0] / Double(b.h), sides[1] / Double(b.h), sides[2] / Double(b.w), sides[3] / Double(b.w)].sorted()
        return (shares[1] + shares[2] + shares[3]) / 3
    }

    private static func split(_ b: Box, isGutter: [Bool], width: Int, depth: Int, into out: inout [Box]) {
        guard depth < 5, b.w > 40 || b.h > 40 else { out.append(b); return }
        func cutLines(horizontal: Bool) -> [(Int, Int)] {
            let along = horizontal ? b.w : b.h, across = horizontal ? b.h : b.w
            var runs: [(Int, Int)] = []
            var start: Int?
            for a in 0..<across {
                var gutter = 0
                for t in 0..<along where horizontal ? isGutter[(b.y0 + a) * width + b.x0 + t] : isGutter[(b.y0 + t) * width + b.x0 + a] { gutter += 1 }
                let open = gutter * 100 >= along * 88
                if open, start == nil { start = a }
                if !open || a == across - 1, let s = start { if a - s >= 2, s > across / 14, a < across - across / 14 { runs.append((s, a)) }; start = nil }
            }
            return runs
        }
        for horizontal in [true, false] {
            guard let gap = cutLines(horizontal: horizontal).max(by: { $0.1 - $0.0 < $1.1 - $1.0 }) else { continue }
            var first = b, second = b
            if horizontal { first.y1 = b.y0 + gap.0; second.y0 = b.y0 + gap.1 } else { first.x1 = b.x0 + gap.0; second.x0 = b.x0 + gap.1 }
            split(first, isGutter: isGutter, width: width, depth: depth + 1, into: &out)
            split(second, isGutter: isGutter, width: width, depth: depth + 1, into: &out)
            return
        }
        out.append(b)
    }

    /// Reading order: rows from the top, and across each row. A tall panel beside a
    /// stack of small ones is read in the column it starts.
    static func order(_ boxes: [Box], rtl: Bool) -> [Box] {
        guard boxes.count > 1 else { return boxes }
        // Split by a clear horizontal line if there is one, else by a vertical one.
        func parts(_ horizontal: Bool) -> ([Box], [Box])? {
            let edges = boxes.map { horizontal ? $0.y1 : $0.x1 }.sorted()
            for e in edges.dropLast() {
                let slack = 6
                let a = boxes.filter { (horizontal ? $0.y1 : $0.x1) <= e + slack }
                let rest = boxes.filter { (horizontal ? $0.y1 : $0.x1) > e + slack }
                if !a.isEmpty, !rest.isEmpty, rest.allSatisfy({ (horizontal ? $0.y0 : $0.x0) >= e - slack - (horizontal ? $0.h : $0.w) / 12 }) { return (a, rest) }
            }
            return nil
        }
        if let (top, bottom) = parts(true) { return order(top, rtl: rtl) + order(bottom, rtl: rtl) }
        if let (left, right) = parts(false) { return rtl ? order(right, rtl: rtl) + order(left, rtl: rtl) : order(left, rtl: rtl) + order(right, rtl: rtl) }
        let line = boxes.map(\.h).min()! / 2
        return boxes.sorted { abs($0.y0 - $1.y0) > line ? $0.y0 < $1.y0 : (rtl ? $0.x0 > $1.x0 : $0.x0 < $1.x0) }
    }
}
