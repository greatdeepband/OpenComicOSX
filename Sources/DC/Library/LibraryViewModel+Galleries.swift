import AppKit
import UniformTypeIdentifiers

extension FolderScanner {
    /// File types the open panels accept.
    static let contentTypes: [UTType] = [.pdf] + ["cbz", "cbr", "cb7", "cbt"].compactMap { UTType(filenameExtension: $0) }
}

/// Where "Remove" takes a comic out of.
enum RemovalPlace: Equatable {
    case gallery(UUID), favorites, recents, library
}

// MARK: - Undoable changes

extension LibraryViewModel {
    /// Everything a library action can change, for undo.
    struct Snapshot {
        var galleries: [Gallery]
        var favorites: [URL]
        var recents: [RecentComic]
    }

    private var snapshot: Snapshot { Snapshot(galleries: galleries, favorites: favoriteURLs, recents: recentComics) }

    /// Runs a change, saves it, and offers to undo it in the Edit menu and, with a message, in a toast.
    func undoable(_ name: String, message: String? = nil, _ change: () -> Void) {
        let before = snapshot
        change()
        saveAll()
        registerUndo(name, from: before, to: snapshot)
        if let message { toast = Toast(text: message, canUndo: undoManager != nil) }
    }

    private func registerUndo(_ name: String, from old: Snapshot, to new: Snapshot) {
        undoManager?.registerUndo(withTarget: self) { library in
            library.revert(from: old, to: new)
            library.saveAll()
            library.toast = nil
            library.registerUndo(name, from: new, to: old)
        }
        undoManager?.setActionName(name)
    }

    /// Takes one change back and leaves later ones, such as files found meanwhile, alone.
    private func revert(from old: Snapshot, to new: Snapshot) {
        var list = galleries, back: UUID?
        let created = Set(new.galleries.map(\.id)).subtracting(old.galleries.map(\.id))
        list.removeAll { created.contains($0.id) }
        for (i, was) in old.galleries.enumerated() {
            if let at = list.firstIndex(where: { $0.id == was.id }) {
                if let now = new.galleries.first(where: { $0.id == was.id }) { list[at] = list[at].undoing(from: was, to: now) }
            } else {
                list.insert(was, at: min(i, list.count))
                back = was.id
            }
        }
        if Set(list.map(\.id)) == Set(old.galleries.map(\.id)), new.galleries.map(\.id) != old.galleries.map(\.id) {
            let position = Dictionary(uniqueKeysWithValues: old.galleries.enumerated().map { ($1.id, $0) })
            list.sort { position[$0.id]! < position[$1.id]! }
        }
        galleries = list
        if favoriteURLs == new.favorites { favoriteURLs = old.favorites }
        if recentComics == new.recents { recentComics = old.recents }
        if let back { selectedSection = .gallery(back) }
        if case .gallery(let id) = selectedSection, !galleries.contains(where: { $0.id == id }) { selectedSection = .home }
    }

    private func saveAll() {
        saveGalleries()
        saveFavorites()
        saveRecents()
    }

    func undo() { undoManager?.undo() }
}

// MARK: - Taking comics out and moving them

extension LibraryViewModel {
    /// What Remove means for the comics on screen.
    var removalPlace: RemovalPlace {
        if showsWholeLibrary { return .library }
        switch section {
        case .favorites: return .favorites
        case .recents: return .recents
        case .gallery(let id): return .gallery(id)
        default: return .library
        }
    }

    func removalLabel(_ place: RemovalPlace) -> String {
        switch place {
        case .gallery(let id): return "Remove from “\(gallery(id)?.name ?? "Gallery")”"
        case .favorites: return "Remove from Favorites"
        case .recents: return "Remove from Recents"
        case .library: return "Remove from Library"
        }
    }

    func remove(_ urls: Set<URL>, from place: RemovalPlace) {
        guard !urls.isEmpty else { return }
        let what = urls.count == 1 ? "“\(ComicTitle(url: urls.first!).short)”" : "\(urls.count) comics"
        switch place {
        case .gallery(let id):
            undoable("Remove from Gallery", message: "Removed \(what) from “\(gallery(id)?.name ?? "")”") {
                update(id) { $0.remove(urls) }
            }
        case .favorites:
            undoable("Remove from Favorites", message: "Removed \(what) from Favorites") { setFavorite(Array(urls), false) }
        case .recents:
            undoable("Remove from Recents", message: "Removed \(what) from Recents") { removeRecents(urls) }
        case .library:
            undoable("Remove from Library", message: "Removed \(what) from the library. The files were not touched.") {
                // Also remembered by galleries whose folders hold the file, or the next rescan would bring it back.
                for i in galleries.indices {
                    let mine = urls.filter { galleries[i].comics.contains($0) || galleries[i].covers($0) }
                    if !mine.isEmpty { galleries[i].remove(mine) }
                }
                setFavorite(Array(urls), false)
                removeRecents(urls)
            }
        }
        grid.selection.subtract(urls)
    }

    func removeComics(_ urls: Set<URL>, from id: UUID) { remove(urls, from: .gallery(id)) }

    /// Moves comics from one gallery into another.
    func move(_ urls: [URL], from source: UUID, to target: UUID) {
        guard source != target, let name = gallery(target)?.name, !urls.isEmpty else { return }
        undoable("Move to Gallery", message: "Moved \(Self.count(urls.count)) to “\(name)”") {
            update(source) { $0.remove(Set(urls)) }
            update(target) { Self.add(urls, to: &$0) }
        }
        grid.selection.subtract(urls)
    }

    /// Puts comics into a gallery and leaves them where they were.
    func add(_ urls: [URL], to target: UUID) {
        guard let g = gallery(target) else { return }
        let have = Set(g.comics), new = urls.map(\.standardizedFileURL).filter { !have.contains($0) }
        guard !new.isEmpty else {
            toast = Toast(text: "Already in “\(g.name)”")
            return
        }
        undoable("Add to Gallery", message: "Added \(Self.count(new.count)) to “\(g.name)”") {
            update(target) { Self.add(new, to: &$0) }
        }
        covers.fill(allComicURLs)
    }

    /// Adding by hand also lifts an earlier removal.
    private static func add(_ urls: [URL], to g: inout Gallery) {
        var have = Set(g.comics)
        let new = urls.map(\.standardizedFileURL).filter { have.insert($0).inserted }
        g.comics += new
        g.deletedComics.subtract(new)
    }

    nonisolated static func count(_ n: Int) -> String { n == 1 ? "1 comic" : "\(n.formatted()) comics" }

    func gallery(_ id: UUID) -> Gallery? { galleries.first { $0.id == id } }

    func update(_ id: UUID, _ change: (inout Gallery) -> Void) {
        guard let i = galleries.firstIndex(where: { $0.id == id }) else { return }
        change(&galleries[i])
    }
}

// MARK: - Galleries

extension LibraryViewModel {
    /// Makes a gallery and fills it from its folders in the background.
    @discardableResult
    func createGallery(name: String, folders: [URL] = [], comics: [URL] = [], select: Bool = true) -> UUID {
        let gallery = Gallery(name: name, sourceFolders: folders, comics: comics.map(\.standardizedFileURL))
        undoable("New Gallery") { galleries.append(gallery) }
        if select { selectedSection = .gallery(gallery.id) }
        if !folders.isEmpty { Task { await rescanGallery(id: gallery.id) } }
        return gallery.id
    }

    func renameGallery(id: UUID, newName: String) {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let g = gallery(id), !g.isImported, g.name != name else { return }
        undoable("Rename Gallery") { update(id) { $0.name = name } }
    }

    func addFolders(_ folders: [URL], to id: UUID) {
        guard let g = gallery(id) else { return }
        let have = Set(g.sourceFolders.map(Self.key))
        let new = folders.filter { !have.contains(Self.key($0)) }
        if !new.isEmpty { undoable("Add Folders") { update(id) { $0.sourceFolders += new } } }
        Task { await rescanGallery(id: id) }
    }

    func deleteGallery(id: UUID) {
        guard let g = gallery(id), !g.isImported else { return }
        undoable("Delete Gallery", message: "Deleted “\(g.name)”. The files were not touched.") { galleries.removeAll { $0.id == id } }
        if selectedSection == .gallery(id) { selectedSection = .home }
    }

    /// Reorders the galleries in the sidebar; offsets count without the Imported gallery.
    func moveGallery(from source: IndexSet, to destination: Int) {
        undoable("Reorder Galleries") {
            var mine = galleries.filter { !$0.isImported }
            mine.move(fromOffsets: source, toOffset: destination)
            galleries = galleries.filter(\.isImported) + mine
        }
    }

    /// Places comics before `target`, or at the end.
    func moveComics(_ urls: [URL], in id: UUID, before target: URL?) {
        guard let g = gallery(id) else { return }
        let moving = Set(urls)
        var rest = g.comics.filter { !moving.contains($0) }
        var anchor = target
        // Dropped in front of a card that moves too: use the next one that stays.
        if let t = target, moving.contains(t), let from = g.comics.firstIndex(of: t) {
            anchor = g.comics[from...].first { !moving.contains($0) }
        }
        rest.insert(contentsOf: g.comics.filter(moving.contains), at: anchor.flatMap(rest.firstIndex) ?? rest.count)
        guard rest != g.comics else { return }
        undoable("Reorder Comics") { update(id) { $0.comics = rest } }
    }

    /// Back to folder order and file names. Removed comics stay removed.
    func resetGalleryOrder(id: UUID) {
        guard let g = gallery(id) else { return }
        let sorted = FolderScanner.naturalOrder(g.comics, folders: g.sourceFolders)
        guard sorted != g.comics else { return }
        undoable("Reset Order", message: "“\(g.name)” is back in its original order") { update(id) { $0.comics = sorted } }
    }
}

// MARK: - Adding files

extension LibraryViewModel {
    static func isInLibrary(_ url: URL, galleries: [Gallery]) -> Bool {
        let url = url.standardizedFileURL
        return galleries.contains { $0.comics.contains { $0 == url || $0.standardizedFileURL == url } }
    }

    /// Puts comics that are in no gallery yet into "Imported".
    func importComics(_ urls: [URL]) {
        let known = Set(allComicURLs.map(\.standardizedFileURL))
        let fresh = urls.map(\.standardizedFileURL).filter { FolderScanner.isComic($0) && !known.contains($0) }
        guard !fresh.isEmpty else { return }
        if let i = galleries.firstIndex(where: \.isImported) {
            Self.add(fresh, to: &galleries[i])
        } else {
            galleries.append(Gallery(name: "Imported", comics: fresh, isImported: true))
        }
        saveGalleries()
        covers.fill(allComicURLs)
    }

    /// Takes in whatever was picked or dropped. Files go to the gallery, or to
    /// Imported; a folder joins the gallery, or becomes a gallery of its own.
    func addComicsOrFolders(_ urls: [URL], toGallery id: UUID?) {
        var files: [URL] = [], folders: [URL] = [], others: [URL] = []
        for url in urls {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { continue }
            if isFolder.boolValue { folders.append(url) } else if FolderScanner.isComic(url) { files.append(url) } else { others.append(url) }
        }
        if files.isEmpty, folders.isEmpty, let odd = others.first {
            errorMessage = "“\(odd.lastPathComponent)” is not a comic. Open Comic reads CBZ, CBR, CB7, CBT and PDF."
            return
        }
        if let id {
            if !files.isEmpty { add(files, to: id) }
            if !folders.isEmpty { addFolders(folders, to: id) }
            return
        }
        if !files.isEmpty {
            let before = allComicURLs.count
            importComics(files)
            let new = allComicURLs.count - before
            toast = Toast(text: new == 0 ? "Already in the library" : "Added \(Self.count(new)) to Imported")
        }
        for folder in folders {
            if let g = galleries.first(where: { $0.sourceFolders.map(Self.key).contains(Self.key(folder)) }) {
                selectedSection = .gallery(g.id)
            } else {
                createGallery(name: folder.lastPathComponent, folders: [folder])
            }
        }
    }

    func pickComicsOrFolders(toGallery id: UUID?) {
        let panel = NSOpenPanel()
        panel.title = "Add Comics"
        panel.message = id.flatMap(gallery).map { "Choose comics or folders to add to “\($0.name)”." }
            ?? "Choose comics, or folders to turn into galleries."
        panel.prompt = "Add"
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = FolderScanner.contentTypes
        if panel.runModal() == .OK { addComicsOrFolders(panel.urls, toGallery: id) }
    }

    func pickFolders(toGallery id: UUID) {
        let panel = NSOpenPanel()
        panel.title = "Add Folders"
        panel.prompt = "Add"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { addFolders(panel.urls, to: id) }
    }
}

// MARK: - Looking for new files

extension LibraryViewModel {
    /// Reads one gallery's folders again.
    func rescanGallery(id: UUID, announce: Bool = false) async {
        guard let g = gallery(id), !g.sourceFolders.isEmpty else { return }
        if g.comics.isEmpty { scanning.insert(id) }
        let report = await Task.detached(priority: .userInitiated) { FolderScanner.scan([g]) }.value
        scanning.remove(id)
        let added = apply(report)
        if added > 0 { covers.fill(allComicURLs) }
        if announce { toast = Toast(text: added == 0 ? "No new comics in “\(g.name)”" : "Found \(Self.count(added)) for “\(g.name)”") }
    }

    /// Reads all source folders quietly. Runs at launch, when the app comes to
    /// the front and when a drive appears, at most every 20 seconds.
    func rescan(force: Bool = false) async {
        guard !isScanning, force || Date().timeIntervalSince(lastScan) > 20 else { return }
        isScanning = true
        defer { isScanning = false; lastScan = Date() }
        let galleries = galleries, loose = recentComics.map(\.url), known = knownDates
        let (report, dates) = await Task.detached(priority: .utility) {
            let report = FolderScanner.scan(galleries, loose: loose)
            return (report, DateAddedStore.merge(report.dates, into: known))
        }.value
        apply(report)
        apply(dates: dates, missing: report.missing)
        if !report.updates.isEmpty { covers.fill(allComicURLs) }
    }

    /// Merges new files in. Returns how many there were.
    @discardableResult
    private func apply(_ report: FolderScanner.Report) -> Int {
        var added = 0, list = galleries
        for i in list.indices {
            guard let u = report.updates[list[i].id] else { continue }
            if list[i] == u.base {
                list[i].comics = u.comics
                added += u.new.count
            } else {
                // Changed during the scan: only append what is still new.
                let known = Set(list[i].comics).union(list[i].deletedComics)
                let new = u.new.filter { !known.contains($0) }
                list[i].comics += new
                added += new.count
            }
        }
        if added > 0 {
            galleries = list
            saveGalleries()
        }
        return added
    }
}

// MARK: - Saving

extension LibraryViewModel {
    func loadGalleries() {
        guard let data = defaults.data(forKey: Keys.galleries) else {
            defaults.set(true, forKey: Keys.normalized)
            return
        }
        do {
            galleries = try JSONDecoder().decode([Gallery].self, from: data)
        } catch {
            // Keep what could not be read, so the next save does not overwrite the only copy.
            defaults.set(data, forKey: Keys.galleries + ".unreadable")
            errorMessage = "The library list could not be read. A copy was kept."
            return
        }
        guard !defaults.bool(forKey: Keys.normalized) else { return }
        // Libraries from before 0.12 may hold one file under two spellings.
        for i in galleries.indices {
            var seen = Set<URL>()
            galleries[i].comics = galleries[i].comics.map(\.standardizedFileURL).filter { seen.insert($0).inserted }
            galleries[i].deletedComics = Set(galleries[i].deletedComics.map(\.standardizedFileURL))
        }
        defaults.set(true, forKey: Keys.normalized)
        saveGalleries()
    }

    func saveGalleries() {
        if let data = try? JSONEncoder().encode(galleries) { defaults.set(data, forKey: Keys.galleries) }
    }
}
