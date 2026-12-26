import SwiftUI

/// The right side of the window: the selected section and its toolbar.
struct LibraryDetail: View {
    @EnvironmentObject private var library: LibraryViewModel
    @ObservedObject var searchStatus: SearchStatus
    @State private var isSearchOpen = false

    private var isReading: Bool { library.openComic != nil }

    var body: some View {
        pane
            .frame(minWidth: 480, maxWidth: .infinity, minHeight: 400, maxHeight: .infinity)
            .background { Color(nsColor: .textBackgroundColor).ignoresSafeArea() }
            .overlay { JumpLabel(grid: library.grid) }
            .overlay { QuickLookOverlay(grid: library.grid) }
            .overlay(alignment: .bottom) { SelectionBar(grid: library.grid) }
            .modifier(LibraryNotices())
            .modifier(Title(status: library.searchStatus))
            .toolbar { toolbar }
            .modifier(SearchField(search: library.search, isOpen: $isSearchOpen))
            .toolbar(isReading ? .hidden : .automatic, for: .windowToolbar)
            .background { shortcuts }
            .onChange(of: library.selectedSection) {
                library.grid.state = GridSelection()
                library.grid.preview = nil
                library.errorMessage = nil
            }
            .onChange(of: searchStatus.isActive) { _, isActive in
                library.grid.preview = nil
                if !isActive, !library.section.hasGrid { library.grid.state = GridSelection() }
            }
    }

    @ViewBuilder
    private var pane: some View {
        if library.section == .stickers, !library.isSearching {
            StickersPane()
        } else if library.section == .home, !library.isSearching {
            LibraryHome()
        } else {
            gridPane
        }
    }

    private var gridPane: some View {
        ComicGrid(topBar: hasScopeBar ? ScopeBar.height : 0, library: library)
            .ignoresSafeArea(.container, edges: .vertical)
            .overlay { EmptyGrid(grid: library.grid) }
            .overlay(alignment: .top) { if hasScopeBar { ScopeBar(search: library.search) } }
    }

    /// A search in a gallery can look there or everywhere.
    private var hasScopeBar: Bool { library.isSearching && library.section.hasGrid && library.section != .allComics }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if library.section.hasGrid || library.isSearching {
            ToolbarItem(placement: .primaryAction) {
                CardSizeSlider(size: library.cardSize)
            }
            space
            ToolbarItemGroup(placement: .primaryAction) {
                viewMenu
                filterMenu
            }
            space
        }
        ToolbarItem(placement: .primaryAction) {
            Button("Add Comics", systemImage: "plus") { library.pickComicsOrFolders(toGallery: library.section.galleryID) }
                .help("Add comics or folders")
        }
        space
    }

    @ToolbarContentBuilder
    private var space: some ToolbarContent {
        if #available(macOS 26, *) { ToolbarSpacer(.fixed, placement: .primaryAction) }
    }

    private var viewMenu: some View {
        let section = library.section
        return Menu {
            Picker("Sort By", selection: Binding(get: { library.sortOrder(for: section) }, set: { library.setSortOrder($0, for: section) })) {
                ForEach(library.sortOrders(for: section).filter { !(section == .recents && $0 == .recentlyRead) }, id: \.self) {
                    Text(library.sortLabel($0, for: section)).tag($0)
                }
            }
            .pickerStyle(.inline)
            if section != .recents {
                Divider()
                Toggle("Group by Series", isOn: Binding(get: { library.isGrouped(section) }, set: { library.setGrouped($0, for: section) }))
                if library.isGrouped(section) {
                    Button(library.hasCollapsedSeries ? "Expand All Series" : "Collapse All Series") {
                        library.setAllCollapsed(!library.hasCollapsedSeries)
                    }
                }
            }
        } label: {
            Label("Sort and Group", systemImage: "arrow.up.arrow.down")
        }
        .menuIndicator(.hidden)
        .help("Sorted by \(library.sortLabel(library.sortOrder(for: section), for: section).lowercased())")
    }

    private var filterMenu: some View {
        Menu {
            Picker("Show", selection: $library.libraryFilter.status) {
                ForEach(StatusFilter.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            Toggle("Favorites Only", isOn: $library.libraryFilter.favoritedOnly)
            Menu("File Format") {
                ForEach(["cbz", "cbr", "cb7", "cbt", "pdf"], id: \.self) { f in
                    Toggle(f.uppercased(), isOn: Binding(
                        get: { library.libraryFilter.formats.contains(f) },
                        set: { if $0 { library.libraryFilter.formats.insert(f) } else { library.libraryFilter.formats.remove(f) } }
                    ))
                }
            }
            if library.libraryFilter.isActive {
                Divider()
                Button("Show All") { library.libraryFilter = LibraryFilter() }
            }
        } label: {
            Label("Filter", systemImage: library.libraryFilter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .foregroundStyle(library.libraryFilter.isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        }
        .menuIndicator(.hidden)
        .help(library.libraryFilter.isActive ? "Showing \(library.libraryFilter.summary.lowercased())" : "Filter")
    }

    // MARK: - Shortcuts

    /// Off while a comic is open, when the reader has the same keys for itself.
    private var shortcuts: some View {
        Group {
            Button("Find") { isSearchOpen = true }.keyboardShortcut("f")
            Button("Larger Covers") { library.zoomCards(by: CardWidth.step) }.keyboardShortcut("+")
            Button("Larger Covers") { library.zoomCards(by: CardWidth.step) }.keyboardShortcut("=")
            Button("Smaller Covers") { library.zoomCards(by: 1 / CardWidth.step) }.keyboardShortcut("-")
        }
        .disabled(isReading)
        .opacity(0)
        .accessibilityHidden(true)
    }
}

private struct Title: ViewModifier {
    @EnvironmentObject private var library: LibraryViewModel
    @ObservedObject var status: SearchStatus
    private var isReading: Bool { library.openComic != nil }

    func body(content: Content) -> some View { content.navigationTitle(title).navigationSubtitle(subtitle) }

    private var title: String {
        if isReading { return "Open Comic" }
        if status.isActive, !library.section.hasGrid { return "All Comics" }
        switch library.section {
        case .home: return "Home"
        case .favorites: return "Favorites"
        case .recents: return "Recents"
        case .allComics: return "All Comics"
        case .stickers: return "Stickers"
        case .gallery(let id): return library.gallery(id)?.name ?? "Gallery"
        }
    }

    private var subtitle: String {
        guard !isReading, library.section.hasGrid || status.isActive else { return "" }
        let c = library.content
        if status.isActive { return status.found.map { "\($0.formatted()) found" } ?? "" }
        guard library.libraryFilter.isActive else { return LibraryViewModel.count(c.total) }
        return "\(library.libraryFilter.summary) · \(c.comics.count.formatted()) of \(c.total.formatted())"
    }
}

private struct SearchField: ViewModifier {
    @ObservedObject var search: LibrarySearch
    @Binding var isOpen: Bool

    func body(content: Content) -> some View {
        content.searchable(text: $search.query, isPresented: $isOpen, placement: .toolbar, prompt: "Search")
    }
}

/// What to say when there is nothing to show.
private struct EmptyGrid: View {
    @EnvironmentObject private var library: LibraryViewModel
    @ObservedObject var grid: GridState

    var body: some View { if grid.isEmpty { message(library.content) } }

    @ViewBuilder
    private func message(_ content: LibraryContent) -> some View {
        if case .gallery(let id) = library.section, library.scanning.contains(id) {
            ProgressView("Looking for comics…").controlSize(.small)
        } else if library.isSearching, !library.libraryFilter.isActive {
            ContentUnavailableView.search(text: library.searchQuery)
        } else if content.total > 0 {
            ContentUnavailableView {
                Label("No Matches", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("Nothing here is \(library.libraryFilter.summary.lowercased()).")
            } actions: {
                Button("Show All") { library.libraryFilter = LibraryFilter() }
            }
        } else {
            switch library.section {
            case .favorites:
                ContentUnavailableView("No Favorites", systemImage: "heart", description: Text("Click the heart below a cover to keep a comic here."))
            case .recents:
                ContentUnavailableView("Nothing Read Yet", systemImage: "clock", description: Text("Comics you open appear here."))
            default:
                ContentUnavailableView {
                    Label("No Comics", systemImage: "books.vertical")
                } description: {
                    Text("Drop comics or folders here, or choose them.")
                } actions: {
                    Button("Add Comics…") { library.pickComicsOrFolders(toGallery: library.section.galleryID) }
                }
            }
        }
    }
}

/// Small to large, live. The scale is logarithmic so each step looks like the last.
private struct CardSizeSlider: View {
    @ObservedObject var size: CardSize

    var body: some View {
        Slider(value: Binding(get: { log(size.width) }, set: { size.width = CardWidth.clamp(exp($0)) }),
               in: log(CardWidth.range.lowerBound)...log(CardWidth.range.upperBound)) {
            Text("Cover Size")
        } minimumValueLabel: {
            Image(systemName: "square.grid.3x3").font(.system(size: 10)).foregroundStyle(.secondary)
        } maximumValueLabel: {
            Image(systemName: "square.grid.2x2").font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .labelsHidden()
        .controlSize(.small)
        .frame(width: 130)
        .padding(.horizontal, 8)
        .help("Cover size (⌘+ and ⌘−)")
        .accessibilityLabel("Cover size")
    }
}

/// Below the toolbar while searching in a gallery: here, or everywhere.
private struct ScopeBar: View {
    static let height: CGFloat = 40
    @EnvironmentObject private var library: LibraryViewModel
    @ObservedObject var search: LibrarySearch

    var body: some View {
        HStack {
            Picker("Search in", selection: $search.scope) {
                Text("All Comics").tag(SearchScope.library)
                Text(sectionName).tag(SearchScope.section)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer()
        }
        .padding(.horizontal, GridLayout.sideInset)
        .frame(height: Self.height)
    }

    private var sectionName: String {
        switch library.section {
        case .favorites: return "Favorites"
        case .recents: return "Recents"
        case .gallery(let id): return "“\(library.gallery(id)?.name ?? "Gallery")”"
        default: return "This Section"
        }
    }
}

/// Large letters in the middle while typing to jump or dragging the scroll bar.
private struct JumpLabel: View {
    @ObservedObject var grid: GridState

    var body: some View {
        ZStack {
            if let jump = grid.jump {
                Text(jump)
                    .font(.title2.weight(.medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .padding(.horizontal, 24).padding(.vertical, 14)
                    .floating(in: Capsule())
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: grid.jump == nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Appears once two or more comics are selected; a single one has its menu.
private struct SelectionBar: View {
    @EnvironmentObject private var library: LibraryViewModel
    @ObservedObject var grid: GridState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var urls: [URL] { library.content.comics.map(\.url).filter(grid.selection.contains) }

    var body: some View {
        ZStack {
            if grid.selection.count > 1, library.toast == nil, library.section.hasGrid || library.isSearching {
                bar
                    .padding(.bottom, 20)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: grid.selection.count > 1 && library.toast == nil)
    }

    private var bar: some View {
        HStack(spacing: 4) {
            Text("\(grid.selection.count.formatted()) selected").monospacedDigit().padding(.trailing, 8)
            button("Favorite", grid.selection.allSatisfy(library.isFavorite) ? "heart.fill" : "heart") { library.toggleFavorites(urls) }
            button("Mark as Finished", "checkmark.circle") { library.mark(urls, as: .finished) }
            button("Mark as Unread", "circle") { library.mark(urls, as: .unread) }
            Menu {
                ForEach(library.galleries.filter { $0.id != library.section.galleryID }) { g in
                    Button(g.name) { library.add(urls, to: g.id) }
                }
                Divider()
                Button("New Gallery…") { library.gallerySheet = .create(with: urls) }
            } label: {
                Image(systemName: "folder.badge.plus").frame(width: 30, height: 28).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Add to gallery").accessibilityLabel("Add to gallery")
            button("Compress", "arrow.down.right.and.arrow.up.left") { library.requestCompression(of: urls) }
            button(library.removalLabel(library.removalPlace), "minus.circle") { library.remove(grid.selection, from: library.removalPlace) }
            Divider().frame(height: 18).padding(.horizontal, 4)
            button("Clear Selection", "xmark") { grid.selection = [] }
        }
        .padding(.leading, 20).padding(.trailing, 10).padding(.vertical, 6)
        .floating(in: Capsule())
    }

    private func button(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 30, height: 28).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help(title)
            .accessibilityLabel(title)
    }
}
