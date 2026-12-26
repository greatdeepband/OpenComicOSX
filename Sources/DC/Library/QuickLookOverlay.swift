import SwiftUI

/// A comic's cover, large, with what is known about it. Space opens and closes
/// it; the arrow keys go on through the grid behind it.
struct QuickLookOverlay: View {
    @EnvironmentObject private var library: LibraryViewModel
    @ObservedObject var grid: GridState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let url = grid.preview {
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { grid.preview = nil }
                    .accessibilityHidden(true)
                panel(library.catalog[url])
                    .padding(36)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.96).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.16), value: grid.preview == nil)
    }

    private func panel(_ comic: ComicRecord) -> some View {
        HStack(alignment: .top, spacing: 28) {
            CoverImage(url: comic.url, height: 1400)
                .frame(maxWidth: 560, maxHeight: 820)
            ComicDetails(comic: comic)
                .frame(width: 230, alignment: .leading)
        }
        .padding(28)
        // Not glass: covers shining through would compete with the one on show.
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 22))
        .shadow(color: .black.opacity(0.3), radius: 24, y: 10)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

private struct ComicDetails: View {
    @EnvironmentObject private var library: LibraryViewModel
    let comic: ComicRecord
    @State private var fileSize: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 3) {
                Text(comic.title.series).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if !comic.title.detail.isEmpty { Text(comic.title.detail).foregroundStyle(.secondary) }
            }
            if comic.isMissing {
                Label("The file is not available", systemImage: "externaldrive.badge.questionmark").foregroundStyle(.secondary)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 7) {
                line("Reading", reading)
                if let read = ReadingPositionStore.lastOpened(comic.url) { line("Last read", read.formatted(.relative(presentation: .named))) }
                if let added = comic.dateAdded { line("Added", added.formatted(date: .abbreviated, time: .omitted)) }
                line("Format", [comic.format.uppercased(), fileSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }]
                    .compactMap { $0 }.joined(separator: ", "))
                line("Folder", comic.url.deletingLastPathComponent().lastPathComponent)
            }
            .font(.callout)
            HStack(spacing: 10) {
                Button(comic.status == .unread || comic.status == .finished ? "Read" : "Resume") {
                    library.grid.preview = nil
                    library.openFromGrid(comic.url)
                }
                .buttonStyle(.borderedProminent)
                .disabled(comic.isMissing)
                Button("Favorite", systemImage: library.isFavorite(url: comic.url) ? "heart.fill" : "heart") { library.toggleFavorites([comic.url]) }
                    .labelStyle(.iconOnly)
            }
            .controlSize(.large)
        }
        .task(id: comic.url) {
            let url = comic.url
            fileSize = await Task.detached { try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize }.value
        }
    }

    private var reading: String {
        let pages = ReadingPositionStore.pageCount(for: comic.url)
        switch comic.status {
        case .unread: return pages > 0 ? "Unread, \(pages) pages" : "Unread"
        case .finished: return pages > 0 ? "Finished, \(pages) pages" : "Finished"
        case .inProgress: return "Page \(ReadingPositionStore.page(for: comic.url) + 1) of \(pages)"
        }
    }

    private func line(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A cover in SwiftUI. Heights above the stored covers are read from the comic itself.
struct CoverImage: View {
    @EnvironmentObject private var library: LibraryViewModel
    let url: URL
    let height: Int
    @State private var shown: (url: URL, image: CGImage)?

    private var image: CGImage? { shown?.url == url ? shown?.image : library.covers.cachedAnySize(url) }

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Rectangle().fill(.quaternary).aspectRatio(GridLayout.coverRatio, contentMode: .fit)
                if library.covers.hasNoCover(url) { Image(systemName: "book.closed").font(.largeTitle).foregroundStyle(.tertiary) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
        .task(id: url) {
            let wanted = url
            if let image = await load(wanted) { shown = (wanted, image) }
            guard height > CoverLoader.height, !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(120))      // not while arrow keys race through
            guard !Task.isCancelled else { return }
            let large = await Task.detached(priority: .userInitiated) { CoverLoader.cover(of: wanted, height: height) }.value
            if let large, !Task.isCancelled { shown = (wanted, large) }
        }
    }

    private func load(_ url: URL) async -> CGImage? {
        let box = CoverStore.Box(CGSize(width: 2 * height, height: min(height, CoverLoader.height)), scale: 1)
        if let ready = library.covers.cached(url, box: box) { return ready }
        return await withCheckedContinuation { c in library.covers.request(url, box: box) { c.resume(returning: $0) } }
    }
}
