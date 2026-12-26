import SwiftUI

/// The page slider. Hovering shows the page under the pointer, dragging goes there.
struct PageSlider: View {
    @ObservedObject var model: ReaderModel
    @State private var hoverX: CGFloat?
    @State private var isDragging = false

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.24)).frame(height: 4)
                Capsule().fill(.white.opacity(0.92)).frame(width: max(4, fill * width), height: 4)
                    .frame(maxWidth: .infinity, alignment: model.isRTL ? .trailing : .leading)
                ForEach(model.bookmarks, id: \.self) { page in
                    Circle().fill(Color.accentColor).frame(width: 7, height: 7).offset(x: x(of: page, width) - 3.5, y: -9)
                }
                Circle().fill(.white).shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .frame(width: isDragging ? 17 : 13, height: isDragging ? 17 : 13)
                    .offset(x: x(of: model.page, width) - (isDragging ? 8.5 : 6.5))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let p) = phase { hoverX = p.x } else { hoverX = nil }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    isDragging = true
                    hoverX = value.location.x
                    let page = page(at: value.location.x, width)
                    if page != model.page, !model.shownPages.contains(page) { model.go(to: page, animated: false) }
                }
                .onEnded { _ in isDragging = false })
            .overlay(alignment: .topLeading) { if let hoverX { bubble(at: hoverX, width) } }
        }
        .frame(height: 24)
        .padding(.horizontal, 16)
        .modifier(GlassSurface(shape: Capsule()))
        .accessibilityElement()
        .accessibilityLabel("Page")
        .accessibilityValue("\(model.pageLabel) of \(model.pageCount)")
        .accessibilityAdjustableAction { $0 == .increment ? model.next() : model.previous() }
    }

    private var fill: CGFloat { model.pageCount > 1 ? CGFloat(model.page) / CGFloat(model.pageCount - 1) : 1 }

    private func x(of page: Int, _ width: CGFloat) -> CGFloat { PageSlider.position(page, model.pageCount, model.isRTL) * width }
    private func page(at x: CGFloat, _ width: CGFloat) -> Int { PageSlider.page(at: x / max(width, 1), model.pageCount, model.isRTL) }

    static func position(_ page: Int, _ count: Int, _ rtl: Bool) -> CGFloat {
        guard count > 1 else { return 0 }
        let f = CGFloat(page.clamped(to: 0...(count - 1))) / CGFloat(count - 1)
        return rtl ? 1 - f : f
    }

    static func page(at fraction: CGFloat, _ count: Int, _ rtl: Bool) -> Int {
        guard count > 1 else { return 0 }
        let f = rtl ? 1 - fraction : fraction
        return Int((f.clamped(to: 0...1) * CGFloat(count - 1)).rounded())
    }

    private func bubble(at x: CGFloat, _ width: CGFloat) -> some View {
        let page = page(at: x, width)
        let size = model.comic.pages[page].naturalSize
        let height: CGFloat = 168, w = min(height * size.width / max(size.height, 1), 250)
        return VStack(spacing: 6) {
            Group {
                if let image = model.textures?.previews[page] {
                    Image(decorative: image, scale: 1).resizable().interpolation(.high)
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .frame(width: w, height: w * size.height / max(size.width, 1))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            Text("\(page + 1)").font(.caption.monospacedDigit().weight(.medium))
        }
        .padding(8)
        .modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: 12, style: .continuous)))
        .fixedSize()
        .offset(x: (x - w / 2 - 8).clamped(to: -12...max(-12, width - w - 4)), y: -(w * size.height / max(size.width, 1)) - 52)
        .allowsHitTesting(false)
    }
}
