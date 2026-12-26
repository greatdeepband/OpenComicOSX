import SwiftUI

/// What is open over the page, and whether the controls are showing.
@MainActor
final class ReaderScreenState: ObservableObject {
    enum Panel { case overview, shortcuts }

    @Published private(set) var showsControls = true
    @Published var panel: Panel?
    @Published var showsOptions = false
    /// The pointer rests on a control: leave them up.
    var isOverControls = false { didSet { if oldValue, !isOverControls { show() } } }

    private var hideTask: Task<Void, Never>?

    /// Shows the controls, and hides them again once left alone.
    func show(for seconds: Double = 2.5) {
        if !showsControls { showsControls = true }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    func hide() {
        guard showsControls, !isOverControls, !showsOptions, panel == nil, !NSWorkspace.shared.isVoiceOverEnabled else { return }
        hideTask?.cancel()
        showsControls = false
    }

    func toggle() { showsControls ? hide() : show(for: 6) }
}

/// An open comic: the page, and the controls that come and go over it.
struct ReaderView: View {
    @EnvironmentObject private var library: LibraryViewModel
    @StateObject private var model: ReaderModel
    @StateObject private var stickers: StickerSession
    @StateObject private var screen = ReaderScreenState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(comic: Comic) {
        // One model shared by both objects; StateObject only runs this once.
        let model = LazyModel(comic)
        _model = StateObject(wrappedValue: model.value)
        _stickers = StateObject(wrappedValue: StickerSession(model: model.value))
    }

    private var showsControls: Bool { screen.showsControls && screen.panel == nil && !stickers.isActive }

    var body: some View {
        ZStack {
            ReaderCanvas(model: model, stickers: stickers, configure: connect)
            EndCardLayer(model: model, library: library)
            ProgressLine(model: model).opacity(screen.showsControls ? 0 : 1)
            controls
            ReaderNotice(library: library)
            if stickers.isActive { StickerBar(stickers: stickers).transition(.opacity) }
            if screen.panel == .overview { PageOverview(model: model, isPresented: panelBinding).transition(.opacity) }
            if screen.panel == .shortcuts { ReaderShortcuts(isPresented: panelBinding).transition(.opacity) }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: screen.panel)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: stickers.isActive)
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
        .toolbar(.hidden, for: .windowToolbar)
        .navigationTitle(model.title.short)
        .onAppear { screen.show(for: 3.5); OpenReader.shared.show(model, stickers, screen) }
        .onDisappear { model.close(); OpenReader.shared.close(model) }
    }

    private var panelBinding: Binding<Bool> {
        Binding(get: { screen.panel != nil }, set: { if !$0 { screen.panel = nil; focusPage() } })
    }

    private var controls: some View {
        GeometryReader { geo in VStack(spacing: 0) {
            ReaderTopBar(model: model, library: library, stickers: stickers, screen: screen, width: geo.size.width)
                .padding(.bottom, 28)
                .background(Shade(edge: .top))
            Spacer(minLength: 0)
            PageSlider(model: model)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
                .padding(.top, 36)
                .background(Shade(edge: .bottom))
        } }
        .opacity(showsControls ? 1 : 0)
        .allowsHitTesting(showsControls)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: showsControls)
        .accessibilityHidden(!showsControls)
    }

    private func focusPage() {
        if let canvas = model.canvas { canvas.window?.makeFirstResponder(canvas) }
    }

    /// Wires the page to the library and the controls.
    private func connect(_ canvas: ReaderCanvasView) {
        let library = library, model = model, screen = screen, stickers = stickers
        func leave() { model.saveNow(); library.closeComic() }
        func adjacent(_ offset: Int) {
            model.saveNow()
            library.openAdjacentComic(offset: offset, currentMode: model.mode.rawValue)
        }
        model.openNext = { library.adjacentComicURL(offset: 1) == nil ? leave() : adjacent(1) }
        model.didRead = { screen.hide() }
        canvas.openAdjacentComic = adjacent
        canvas.clickedMiddle = { screen.toggle() }
        canvas.pointerMoved = { [weak canvas] p in
            let height = canvas?.bounds.height ?? 0
            screen.isOverControls = screen.showsControls && (p.y < 56 || p.y > height - 50)
            if p.y < 72 || p.y > height - 64 { screen.show() }
        }
        canvas.command = { command in
            switch command {
            case .close: leave()
            case .previousComic: adjacent(-1)
            case .nextComic: adjacent(1)
            case .overview: screen.panel = screen.panel == .overview ? nil : .overview
            case .shortcuts: screen.panel = screen.panel == .shortcuts ? nil : .shortcuts
            case .stickers: stickers.toggle()
            case .escape:
                if screen.panel != nil { screen.panel = nil }
                else if stickers.isActive { stickers.back() }
                else if model.isGuided { model.toggleGuided() }
                else if model.camera.isZoomed { model.resetZoom() }
                else { leave() }
            }
            return true
        }
    }
}

/// A short message over the page: a comic that wouldn't open, or the keys worth
/// knowing, shown once.
private struct ReaderNotice: View {
    @ObservedObject var library: LibraryViewModel
    @AppStorage("hasSeenReaderKeys") private var hasSeenKeys = false
    @State private var showsKeys = false

    private var text: String? { library.errorMessage ?? (showsKeys ? "Space reads on.  G goes panel by panel.  X cuts out a sticker.  ? shows every key." : nil) }

    var body: some View {
        VStack {
            Spacer()
            if let text {
                Text(text)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 18).padding(.vertical, 11).frame(maxWidth: 620)
                    .modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: 16, style: .continuous)))
                    .padding(.bottom, 58)
                    .transition(.opacity)
                    .task(id: text) {
                        try? await Task.sleep(for: .seconds(7))
                        guard !Task.isCancelled else { return }
                        showsKeys = false
                        library.errorMessage = nil
                    }
            }
        }
        .animation(.easeOut(duration: 0.25), value: text)
        .allowsHitTesting(false)
        .task {
            guard !hasSeenKeys else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            showsKeys = true
            hasSeenKeys = true
        }
    }
}

/// Lets two StateObjects share a model without building it on every init.
@MainActor private final class LazyModel {
    private let comic: Comic
    private(set) lazy var value = ReaderModel(comic: comic)
    init(_ comic: Comic) { self.comic = comic }
}

/// Darkens the art just enough behind the controls to keep them legible.
private struct Shade: View {
    let edge: VerticalEdge
    var body: some View {
        LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0)], startPoint: edge == .top ? .top : .bottom, endPoint: edge == .top ? .bottom : .top)
            .allowsHitTesting(false)
    }
}

/// A thin line at the very bottom: how far in, while the controls are hidden.
private struct ProgressLine: View {
    @ObservedObject var model: ReaderModel
    var body: some View {
        GeometryReader { geo in
            let done = model.pageCount > 1 ? CGFloat(model.shownPages.last ?? 0) / CGFloat(model.pageCount - 1) : 1
            Rectangle().fill(.white.opacity(0.55))
                .frame(width: geo.size.width * done, height: 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: model.isRTL ? .bottomTrailing : .bottomLeading)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - After the last page

/// Follows the last page in, wherever the canvas puts it.
private struct EndCardLayer: View {
    @ObservedObject var model: ReaderModel
    let library: LibraryViewModel

    var body: some View {
        if let rect = model.endCard {
            EndCard(model: model, library: library)
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
        }
    }
}

private struct EndCard: View {
    let model: ReaderModel
    @ObservedObject var library: LibraryViewModel

    var body: some View {
        let next = library.adjacentComicURL(offset: 1)
        VStack(spacing: 22) {
            if let next {
                let title = ComicTitle(url: next)
                Text("Up Next").font(.headline).foregroundStyle(.secondary)
                Button { model.openNext?() } label: {
                    VStack(spacing: 14) {
                        CoverImage(url: next, height: 720).frame(maxHeight: 340).shadow(color: .black.opacity(0.4), radius: 14, y: 6)
                        VStack(spacing: 3) {
                            Text(title.series).font(.title3.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                            if !title.detail.isEmpty { Text(title.detail).foregroundStyle(.secondary) }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Read next: \(title.short)")
                HStack(spacing: 12) {
                    Button("Back to Library") { model.saveNow(); library.closeComic() }
                    Button("Read Next") { model.openNext?() }.buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
            } else {
                Image(systemName: "checkmark.circle").font(.system(size: 44, weight: .light)).foregroundStyle(.secondary)
                Text("You’ve reached the end").font(.title3.weight(.semibold))
                Button("Back to Library") { model.saveNow(); library.closeComic() }.buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
        .frame(maxWidth: 380)
        .foregroundStyle(model.background == .white ? Color.black : Color.white)
    }
}
