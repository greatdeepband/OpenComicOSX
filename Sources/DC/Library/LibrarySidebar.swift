import SwiftUI

struct LibrarySidebar: View {
    @EnvironmentObject private var library: LibraryViewModel

    var body: some View {
        SidebarList(library: library, selection: library.selectedSection, galleries: library.galleries,
                    all: library.allComicURLs.count, favorites: library.favoriteURLs.count).equatable()
    }
}

/// Only updates for what it shows. The library changes for many other reasons.
private struct SidebarList: View, Equatable {
    let library: LibraryViewModel
    let selection: LibrarySection?
    let galleries: [Gallery]
    let all: Int, favorites: Int

    static func == (a: Self, b: Self) -> Bool {
        a.selection == b.selection && a.all == b.all && a.favorites == b.favorites && a.galleries.elementsEqual(b.galleries) {
            $0.id == $1.id && $0.name == $1.name && $0.comics.count == $1.comics.count && $0.sourceFolders == $1.sourceFolders
        }
    }

    var body: some View {
        List(selection: Binding(get: { selection }, set: { library.selectedSection = $0 })) {
            Section("Library") {
                row(.home, "Home", "house")
                row(.allComics, "All Comics", "books.vertical", all)
                row(.recents, "Recents", "clock")
                row(.favorites, "Favorites", "heart", favorites)
                        .takesDrops { .copy } action: { addFavorites(dropped($0)) }
                row(.stickers, "Stickers", "face.smiling")
                if let imported = galleries.first(where: \.isImported) {
                    row(.gallery(imported.id), imported.name, "tray.and.arrow.down", imported.comics.count)
                        .contextMenu { menu(for: imported) }
                        .takesDrops { operation(on: imported) } action: { drop($0, on: imported) }
                }
            }
            Section("Galleries") {
                ForEach(galleries.filter { !$0.isImported }) { gallery in
                    row(.gallery(gallery.id), gallery.name, "folder", gallery.comics.count)
                        .contextMenu { menu(for: gallery) }
                        .takesDrops { operation(on: gallery) } action: { drop($0, on: gallery) }
                }
                .onMove { library.moveGallery(from: $0, to: $1) }
            }
        }
        .listStyle(.sidebar)
        .bottomBar {
            VStack(spacing: 0) {
                CompressionStatus(service: library.compressionService)
                Button { library.gallerySheet = .create(with: []) } label: {
                    Label("New Gallery", systemImage: "plus.circle")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }
        }
    }

    private func row(_ section: LibrarySection, _ title: String, _ symbol: String, _ count: Int = 0) -> some View {
        Label(title, systemImage: symbol)
            .lineLimit(1)
            .badge(count)
            .tag(section)
            .help(title)
            .accessibilityLabel(count > 0 ? "\(title), \(LibraryViewModel.count(count))" : title)
    }

    @ViewBuilder
    private func menu(for gallery: Gallery) -> some View {
        // The gallery as it is now: this menu may be older than its contents.
        let comics = { library.gallery(gallery.id)?.comics ?? [] }
        if !gallery.isImported { Button("Rename…") { library.gallerySheet = .rename(gallery) } }
        Button("Add Folders…") { library.pickFolders(toGallery: gallery.id) }
        if !gallery.sourceFolders.isEmpty {
            Button("Look for New Files") { Task { await library.rescanGallery(id: gallery.id, announce: true) } }
            Button("Show Folders in Finder") { NSWorkspace.shared.activateFileViewerSelecting(gallery.sourceFolders) }
        }
        Button("Reset to Original Order") { library.resetGalleryOrder(id: gallery.id) }
        Divider()
        Button("Compress…") { library.requestCompression(of: comics()) }.disabled(gallery.comics.isEmpty)
        if !gallery.isImported {
            Divider()
            Button("Delete Gallery…", role: .destructive) { library.galleryToDelete = gallery }
        }
    }

    /// The whole drag when it started in the grid, otherwise the dropped files.
    private func dropped(_ urls: [URL]) -> [URL] { library.grid.dragged.isEmpty ? urls : library.grid.dragged }

    /// From another gallery comics move; from anywhere else they are added.
    private func drop(_ urls: [URL], on gallery: Gallery) {
        let urls = dropped(urls)
        guard !library.grid.dragged.isEmpty else { return library.addComicsOrFolders(urls, toGallery: gallery.id) }
        if let source = sourceGallery, source != gallery.id { library.move(urls, from: source, to: gallery.id) } else { library.add(urls, to: gallery.id) }
    }

    private func addFavorites(_ urls: [URL]) {
        library.importComics(urls)
        library.undoable("Add to Favorites", message: "Added \(LibraryViewModel.count(urls.count)) to Favorites") { library.setFavorite(urls, true) }
    }

    /// The gallery cards are being dragged out of; nil from All Comics, Favorites, Recents or a search.
    private var sourceGallery: UUID? { if case .gallery(let id) = library.removalPlace { return id } else { return nil } }

    private func operation(on gallery: Gallery) -> NSDragOperation {
        guard !library.grid.dragged.isEmpty else { return .copy }
        return sourceGallery == gallery.id ? [] : sourceGallery == nil ? .copy : .move
    }
}

/// A sidebar row that comics can be dropped on. List rows ignore SwiftUI's own
/// drop modifiers on the Mac, so this is an AppKit view behind the row.
private struct RowDropTarget: NSViewRepresentable {
    let operation: () -> NSDragOperation
    let action: ([URL]) -> Void

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) { view.operation = operation; view.action = action }

    final class Target: NSView {
        var operation: () -> NSDragOperation = { [] }
        var action: ([URL]) -> Void = { _ in }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.cornerRadius = 8
            layer?.borderWidth = 0
            registerForDraggedTypes([.fileURL])
        }
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func highlight(_ on: Bool) {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer?.borderColor = NSColor.controlAccentColor.cgColor
                layer?.backgroundColor = on ? NSColor.controlAccentColor.withAlphaComponent(0.25).cgColor : nil
            }
            layer?.borderWidth = on ? 2 : 0
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            let op = operation()
            highlight(!op.isEmpty)
            return op
        }
        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation() }
        override func draggingExited(_ sender: NSDraggingInfo?) { highlight(false) }
        override func draggingEnded(_ sender: NSDraggingInfo) { highlight(false) }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            guard !urls.isEmpty else { return false }
            action(urls)
            return true
        }
    }
}

private extension View {
    func takesDrops(_ operation: @escaping () -> NSDragOperation, action: @escaping ([URL]) -> Void) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background { RowDropTarget(operation: operation, action: action).padding(.horizontal, -8).padding(.vertical, -7) }
    }

    /// Rows scrolling under the bar fade out.
    @ViewBuilder
    func bottomBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(macOS 26, *) { safeAreaBar(edge: .bottom, spacing: 0, content: bar).scrollEdgeEffectStyle(.hard, for: .bottom) }
        else { safeAreaInset(edge: .bottom, spacing: 0) { bar().background(.bar) } }
    }
}

// MARK: - Naming a gallery

struct GallerySheetView: View {
    @EnvironmentObject private var library: LibraryViewModel
    @Environment(\.dismiss) private var dismiss
    let sheet: LibraryViewModel.GallerySheet
    @State private var name = ""
    @State private var folders: [URL] = []

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }
    private var renaming: Gallery? { if case .rename(let g) = sheet { return g } else { return nil } }
    private var comics: [URL] { if case .create(let urls) = sheet { return urls } else { return [] } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(renaming == nil ? "New Gallery" : "Rename Gallery").font(.headline)
                if !comics.isEmpty {
                    Text("With \(LibraryViewModel.count(comics.count))").foregroundStyle(.secondary)
                } else if renaming == nil {
                    Text("Comics in the folders you choose join the gallery, and so do files you add to them later.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            TextField("Name", text: $name).onSubmit(save)
            if renaming == nil, comics.isEmpty { folderList }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(renaming == nil ? "Create" : "Rename", action: save).keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { name = renaming?.name ?? "" }
    }

    private var folderList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(folders, id: \.self) { url in
                HStack {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 18, height: 18)
                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.path)
                    Spacer()
                    Button("Remove Folder", systemImage: "xmark.circle.fill") { folders.removeAll { $0 == url } }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            Button("Add Folders…", action: pick)
        }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.prompt = "Add"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        folders += panel.urls.filter { !folders.contains($0) }
        if trimmed.isEmpty, let first = panel.urls.first { name = first.lastPathComponent }
    }

    private func save() {
        guard !trimmed.isEmpty else { return }
        if let renaming { library.renameGallery(id: renaming.id, newName: trimmed) }
        else { library.createGallery(name: trimmed, folders: folders, comics: comics) }
        dismiss()
    }
}
