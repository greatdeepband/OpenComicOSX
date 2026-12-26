import AppKit

/// The context menu of comics, the same wherever they are shown.
@MainActor
enum ComicMenu {
    static func comics(_ urls: [URL], library: LibraryViewModel, place: RemovalPlace? = nil) -> NSMenu {
        let menu = NSMenu()
        guard let first = urls.first else { return menu }
        let place = place ?? library.removalPlace
        let records = urls.map { library.catalog[$0] }
        let statuses = records.map(\.status)

        menu.item("Open", "book") { library.openFromGrid(first) }
        menu.item("Quick Look", "eye") {
            library.grid.reveal.send(first)
            library.grid.preview = first
        }
        menu.addItem(.separator())
        if statuses.contains(where: { $0 != .finished }) { menu.item("Mark as Finished", "checkmark.circle") { library.mark(urls, as: .finished) } }
        if statuses.contains(where: { $0 != .unread }) { menu.item("Mark as Unread", "circle") { library.mark(urls, as: .unread) } }
        if urls.allSatisfy({ library.isFavorite(url: $0) }) {
            menu.item("Remove from Favorites", "heart.slash") { library.toggleFavorites(urls) }
        } else {
            menu.item("Add to Favorites", "heart") { library.toggleFavorites(urls) }
        }
        menu.addItem(.separator())
        if case .gallery(let source) = place {
            menu.submenu("Move to Gallery", "folder", galleries(library, except: source) { library.move(urls, from: source, to: $0) })
        }
        let add = galleries(library, except: { if case .gallery(let id) = place { return id } else { return nil } }()) { library.add(urls, to: $0) }
        add.addItem(.separator())
        add.item("New Gallery…", nil) { library.gallerySheet = .create(with: urls) }
        menu.submenu("Add to Gallery", "folder.badge.plus", add)
        menu.addItem(.separator())
        menu.item("Show in Finder", "folder") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        menu.item("Copy", "doc.on.doc") { copy(urls) }
        if records.contains(where: { $0.format == "cbz" && !$0.isMissing }) {
            menu.item("Compress…", "arrow.down.right.and.arrow.up.left") { library.requestCompression(of: urls) }
        }
        menu.addItem(.separator())
        menu.item(library.removalLabel(place), "minus.circle") { library.remove(Set(urls), from: place) }
        return menu
    }

    /// For a click between the cards.
    static func background(_ library: LibraryViewModel) -> NSMenu {
        let menu = NSMenu(), gallery = library.isSearching ? nil : library.section.galleryID.flatMap(library.gallery)
        menu.item("Add Comics or Folders…", "plus") { library.pickComicsOrFolders(toGallery: gallery?.id) }
        if let gallery {
            if !gallery.sourceFolders.isEmpty {
                menu.item("Look for New Files", "arrow.clockwise") { Task { await library.rescanGallery(id: gallery.id, announce: true) } }
            }
            menu.item("Reset to Original Order", "arrow.uturn.backward") { library.resetGalleryOrder(id: gallery.id) }
        }
        return menu
    }

    static func galleries(_ library: LibraryViewModel, except: UUID?, _ action: @escaping (UUID) -> Void) -> NSMenu {
        let menu = NSMenu()
        for g in library.galleries where g.id != except { menu.item(g.name, nil) { action(g.id) } }
        return menu
    }

    /// Puts the files on the clipboard: pasting in Finder copies them, pasting in text gives their names.
    static func copy(_ urls: [URL]) {
        let board = NSPasteboard.general
        board.clearContents()
        board.writeObjects(urls.map { url in
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            item.setString(url.lastPathComponent, forType: .string)
            return item
        })
    }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, _ symbol: String?, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }
    required init(coder: NSCoder) { fatalError() }
    @objc func fire() { run() }
}

extension NSMenu {
    func item(_ title: String, _ symbol: String?, _ run: @escaping () -> Void) { addItem(ActionItem(title, symbol, run)) }
    func submenu(_ title: String, _ symbol: String?, _ menu: NSMenu) {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        i.submenu = menu
        i.isEnabled = !menu.items.isEmpty
        addItem(i)
    }
}
