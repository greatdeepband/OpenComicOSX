import SwiftUI

/// The strip of controls at the top of an open comic.
struct ReaderTopBar: View {
    @ObservedObject var model: ReaderModel
    @ObservedObject var library: LibraryViewModel
    @ObservedObject var stickers: StickerSession
    @ObservedObject var screen: ReaderScreenState
    let width: CGFloat

    static let height: CGFloat = 52

    var body: some View {
        GlassGroup {
            ZStack {
                HStack(spacing: 0) { leading; Spacer(minLength: 0); trailing }
                    .padding(.leading, 92)        // window buttons
                    .padding(.trailing, 12)
                centre                            // the middle of the window, whatever is beside it
            }
            .frame(height: Self.height)
        }
    }

    private var leading: some View {
        Capsules {
            Button { model.saveNow(); library.closeComic() } label: {
                Label("Library", systemImage: "chevron.left").padding(.horizontal, 12).frame(height: 34).contentShape(Rectangle())
            }
            .help("Back to the library (Esc)")
            BarDivider()
            BarButton("Previous comic", "backward.end", key: "Q") { adjacent(-1) }.disabled(library.adjacentComicURL(offset: -1) == nil)
            BarButton("Next comic", "forward.end", key: "E") { adjacent(1) }.disabled(library.adjacentComicURL(offset: 1) == nil)
        }
    }

    private func adjacent(_ offset: Int) {
        model.saveNow()
        library.openAdjacentComic(offset: offset, currentMode: model.mode.rawValue)
    }

    private var centre: some View {
        Capsules {
            BarButton(model.isRTL ? "Next page" : "Previous page", "chevron.left", key: "←") { model.turn(towardRight: false) }
            Button { screen.panel = .overview } label: {
                HStack(spacing: 8) {
                    if width > 980 {
                        Text(model.title.short).lineLimit(1).truncationMode(.middle).frame(maxWidth: width > 1300 ? 420 : 240)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Text("\(model.pageLabel) of \(model.pageCount)").monospacedDigit().foregroundStyle(width > 980 ? .secondary : .primary)
                }
                .padding(.horizontal, 10).frame(height: 34).contentShape(Rectangle())
            }
            .help("All pages (P)")
            .accessibilityLabel("\(model.title.short), page \(model.pageLabel) of \(model.pageCount). Show all pages")
            BarButton(model.isRTL ? "Previous page" : "Next page", "chevron.right", key: "→") { model.turn(towardRight: true) }
        }
    }

    private var trailing: some View {
        Capsules {
            let url = model.comic.url, favorite = library.isFavorite(url: url)
            BarButton(favorite ? "Remove from Favorites" : "Add to Favorites", favorite ? "heart.fill" : "heart", tint: favorite ? .red : nil) {
                library.toggleFavorite(url: url)
            }
            BarButton(model.isBookmarked ? "Remove bookmark" : "Bookmark this page", model.isBookmarked ? "bookmark.fill" : "bookmark", key: "B") { model.toggleBookmark() }
            BarDivider()
            BarButton("Cut out a sticker", "scissors", key: "X") { stickers.begin() }
            BarButton("Read panel by panel", model.isGuided ? "viewfinder.rectangular" : "viewfinder", key: "G", tint: model.isGuided ? .accentColor : nil) { model.toggleGuided() }
            BarDivider()
            BarButton("View options", "textformat.size", symbolView: AnyView(Image(systemName: model.mode.symbol))) { screen.showsOptions.toggle() }
                .popover(isPresented: $screen.showsOptions, arrowEdge: .bottom) { ReaderOptions(model: model) }
        }
    }
}

// MARK: - View options

private struct ReaderOptions: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 6) {
                ForEach(ReadingMode.allCases, id: \.self) { mode in
                    let on = model.mode == mode
                    Button { model.set(mode: mode) } label: {
                        VStack(spacing: 6) {
                            Image(systemName: mode.symbol).font(.system(size: 19)).frame(height: 24)
                            Text(mode.title).font(.caption).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                                .frame(height: 28, alignment: .top)
                        }
                        .frame(width: 70, height: 72)
                        .foregroundStyle(on ? Color.accentColor : Color.primary)
                        .background(RoundedRectangle(cornerRadius: 9).fill(on ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    Text("Direction")
                    Picker("Direction", selection: Binding(get: { model.isRTL }, set: { model.set(rtl: $0) })) {
                        Text("Left to right").tag(false)
                        Text("Right to left").tag(true)
                    }
                }
                if !model.mode.isVertical {
                    GridRow {
                        Text("Fit")
                        Picker("Fit", selection: Binding(get: { model.fit }, set: { model.set(fit: $0) })) {
                            Text("Whole page").tag(PageFit.page)
                            Text("Width").tag(PageFit.width)
                        }
                    }
                }
                GridRow {
                    Text("Background")
                    Picker("Background", selection: Binding(get: { model.background }, set: { model.set(background: $0) })) {
                        ForEach(ReaderBackground.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                GridRow {
                    Text("Zoom")
                    HStack(spacing: 8) {
                        Button { model.zoom(by: 0.8); model.camera.endZoomGesture() } label: { Image(systemName: "minus").frame(width: 14, height: 14) }
                            .accessibilityLabel("Zoom out")
                        Text("\(model.zoomPercent)%").monospacedDigit().frame(width: 46)
                        Button { model.zoom(by: 1.25) } label: { Image(systemName: "plus").frame(width: 14, height: 14) }
                            .accessibilityLabel("Zoom in")
                        Spacer(minLength: 0)
                        Button("Reset") { model.resetZoom() }.disabled(model.zoomPercent == 100)
                    }
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            VStack(alignment: .leading, spacing: 8) {
                if model.mode.isDouble {
                    Toggle("Cover stands alone", isOn: Binding(get: { model.firstPageAlone }, set: { model.set(firstPageAlone: $0) }))
                        .help("Turn this off if facing pages don’t line up")
                }
                Toggle("Whiten yellowed paper", isOn: Binding(get: { model.whitensPaper }, set: { model.set(whitensPaper: $0) }))
            }
        }
        .padding(16)
        .frame(width: 334)
    }
}

// MARK: - Building blocks

/// Glass that belongs together shares one container on macOS 26.
struct GlassGroup<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        if #available(macOS 26.0, *) { GlassEffectContainer { content } } else { content }
    }
}

/// One capsule of buttons. On macOS 26 real glass, before that a blurred material.
struct Capsules<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 0) { content }
            .buttonStyle(.plain)
            .frame(height: 34)
            .padding(.horizontal, 3)
            .modifier(GlassSurface(shape: Capsule()))
    }
}

struct GlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.16), lineWidth: 0.75))      // over black there is nothing for glass to refract
        } else {
            content.background(.ultraThinMaterial, in: shape).overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
        }
    }
}

struct BarDivider: View {
    var body: some View { Rectangle().fill(.primary.opacity(0.14)).frame(width: 1, height: 18).padding(.horizontal, 3).accessibilityHidden(true) }
}

struct BarButton: View {
    let title: String, symbol: String, key: String?, tint: Color?, symbolView: AnyView?, action: () -> Void
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, _ symbol: String, key: String? = nil, tint: Color? = nil, symbolView: AnyView? = nil, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.key = key; self.tint = tint; self.symbolView = symbolView; self.action = action
    }

    var body: some View {
        Button(action: action) {
            (symbolView ?? AnyView(Image(systemName: symbol)))
                .foregroundStyle(tint ?? .primary)
                .frame(width: 32, height: 28)
                .background(Capsule().fill(.primary.opacity(isHovered && isEnabled ? 0.12 : 0)))
                .opacity(isEnabled ? 1 : 0.35)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(key.map { "\(title) (\($0))" } ?? title)
        .accessibilityLabel(title)
    }
}
