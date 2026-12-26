import SwiftUI

/// Where to go on reading: the comic in hand, what follows, what is new.
struct LibraryHome: View {
    @EnvironmentObject private var library: LibraryViewModel

    var body: some View {
        let current = library.continueReading
        let upNext = library.upNext()
        let added = library.recentlyAdded()
        let favorites = library.catalog.records(for: Array(library.favoriteURLs.prefix(20)))
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                if let current { ContinueReading(comic: current) }
                else if library.allComicURLs.isEmpty { Welcome() }
                if !upNext.isEmpty { Shelf(title: "Up Next", comics: upNext) }
                if !added.isEmpty { Shelf(title: "Recently Added", comics: added) { showNewest() } }
                if !favorites.isEmpty { Shelf(title: "Favorites", comics: favorites) { library.selectedSection = .favorites } }
            }
            .padding(.vertical, 24)
        }
    }

    private func showNewest() {
        library.setSortOrder(.recentlyAdded, for: .allComics)
        library.selectedSection = .allComics
    }
}

/// The comic last read, ready to go on.
private struct ContinueReading: View {
    @EnvironmentObject private var library: LibraryViewModel
    let comic: ComicRecord

    var body: some View {
        let pages = ReadingPositionStore.pageCount(for: comic.url), page = ReadingPositionStore.page(for: comic.url) + 1
        HStack(alignment: .bottom, spacing: 28) {
            Button(action: open) { CoverImage(url: comic.url, height: 600).frame(maxHeight: 280) }
                .buttonStyle(.plain)
                .accessibilityLabel("Resume \(comic.title.short)")
            VStack(alignment: .leading, spacing: 0) {
                Text("Continue Reading").font(.subheadline).foregroundStyle(.secondary)
                Text(comic.title.series).font(.title.weight(.semibold)).lineLimit(2).padding(.top, 4)
                if !comic.title.detail.isEmpty { Text(comic.title.detail).font(.title3).foregroundStyle(.secondary).padding(.top, 2) }
                if pages > 1 {
                    ProgressView(value: Double(min(page, pages)), total: Double(pages)).frame(maxWidth: 260).padding(.top, 18)
                        .accessibilityHidden(true)
                    Text(status(page, pages)).font(.callout).foregroundStyle(.secondary).monospacedDigit().padding(.top, 6)
                }
                Button(action: open) { Text("Resume").frame(minWidth: 76) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.top, 18)
            }
            .frame(maxWidth: 420, alignment: .leading)
            Spacer(minLength: 0)
        }
        .frame(height: 280)
        .padding(.horizontal, GridLayout.sideInset)
    }

    private func status(_ page: Int, _ pages: Int) -> String {
        let opened = ReadingPositionStore.lastOpened(comic.url)
        let read = opened.map { "  ·  " + (Date().timeIntervalSince($0) < 60 ? "just now" : $0.formatted(.relative(presentation: .named))) } ?? ""
        return "Page \(page) of \(pages)" + read
    }

    private func open() { library.open(comic.url, from: library.readingOrder(around: comic)) }
}

private struct Welcome: View {
    @EnvironmentObject private var library: LibraryViewModel

    var body: some View {
        ContentUnavailableView {
            Label("Your Library Is Empty", systemImage: "books.vertical")
        } description: {
            Text("Add a folder of comics and it becomes a gallery. New files in it appear by themselves.")
        } actions: {
            Button("Add Comics or Folders…") { library.pickComicsOrFolders(toGallery: nil) }.buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, minHeight: 420)
    }
}

/// One row of covers. A click opens; everything else is in the menu, as in the grid.
private struct Shelf: View {
    @EnvironmentObject private var library: LibraryViewModel
    let title: String
    let comics: [ComicRecord]
    var showAll: (() -> Void)?

    static let cardWidth: CGFloat = 132

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if let showAll { Button("Show All", action: showAll).buttonStyle(.link) }
            }
            .padding(.horizontal, GridLayout.sideInset)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: GridLayout.gap) {
                    ForEach(comics, id: \.url) { comic in
                        ShelfCard(content: CardContent(comic, library: library), library: library) {
                            library.open(comic.url, from: library.readingOrder(around: comic))
                        }
                        .frame(width: Self.cardWidth, height: (Self.cardWidth / GridLayout.coverRatio).rounded() + ComicCardView.captionHeight)
                    }
                }
                .padding(.horizontal, GridLayout.sideInset)
                .padding(.vertical, 6)
            }
        }
    }
}

/// The grid's card, outside the grid.
private struct ShelfCard: NSViewRepresentable {
    let content: CardContent
    let library: LibraryViewModel
    let open: () -> Void

    func makeNSView(context: Context) -> Host { Host(library: library) }
    func updateNSView(_ host: Host, context: Context) {
        host.open = open
        host.card.show(content, store: library.covers)
    }

    final class Host: NSView {
        let card = ComicCardView(frame: .zero)
        let library: LibraryViewModel
        var open: () -> Void = {}

        init(library: LibraryViewModel) {
            self.library = library
            super.init(frame: .zero)
            addSubview(card)
            card.onPress = { [weak self] in self?.open() }
            card.onFavorite = { [weak self] in self?.toggleFavorite() }
        }
        required init?(coder: NSCoder) { fatalError() }

        override var isFlipped: Bool { true }
        override func layout() {
            super.layout()
            card.frame = bounds
            card.layoutSubtreeIfNeeded()
            card.loadCover()
        }
        override func viewWillMove(toWindow window: NSWindow?) { if window == nil { card.stopLoading() } }

        private var url: URL? { card.content?.url }
        private func toggleFavorite() { if let url { library.toggleFavorites([url]) } }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }
        override func mouseEntered(with event: NSEvent) { card.isHovered = library.openComic == nil }
        override func mouseExited(with event: NSEvent) { card.isHovered = false }
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) {
            let p = convert(event.locationInWindow, from: nil)
            guard bounds.contains(p), library.openComic == nil else { return }
            if card.heartRect.insetBy(dx: -4, dy: -4).contains(p) { toggleFavorite() } else { open() }
        }
        override func menu(for event: NSEvent) -> NSMenu? {
            url.map { ComicMenu.comics([$0], library: library, place: .library) }
        }
    }
}
