import Foundation

/// A named, ordered collection of comics, usually filled from one or more folders.
struct Gallery: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    /// Source folders, in the order they were added. New files in them join the gallery by themselves.
    var sourceFolders: [URL]
    /// The comics, in the order the user sees with "Custom Order".
    var comics: [URL]
    /// Comics taken out by hand. A rescan of the source folders leaves them out.
    var deletedComics: Set<URL>
    /// The built-in gallery for files opened or dropped one by one.
    var isImported: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, name, sourceFolders, comics, deletedComics, isImported
    }

    init(id: UUID = UUID(), name: String, sourceFolders: [URL] = [], comics: [URL] = [], deletedComics: Set<URL> = [], isImported: Bool = false) {
        self.id = id
        self.name = name
        self.sourceFolders = sourceFolders
        self.comics = comics
        self.deletedComics = deletedComics
        self.isImported = isImported
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        sourceFolders = try c.decode([URL].self, forKey: .sourceFolders)
        comics = try c.decode([URL].self, forKey: .comics)
        deletedComics = try c.decode(Set<URL>.self, forKey: .deletedComics)
        // Libraries saved before this key existed must still open.
        isImported = try c.decodeIfPresent(Bool.self, forKey: .isImported) ?? false
    }

    /// Whether `url` lies inside one of the source folders, so a rescan would find it.
    func covers(_ url: URL) -> Bool {
        let path = url.path
        return sourceFolders.contains { folder in
            let root = folder.standardizedFileURL.path
            return path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
        }
    }

    /// Takes comics out and remembers it, so the next rescan does not bring them back.
    mutating func remove(_ urls: Set<URL>) {
        comics.removeAll { urls.contains($0) }
        deletedComics.formUnion(urls)
    }

    /// Undoes one change (`old` → `new`) without losing what happened to the
    /// gallery since, such as files a rescan has added.
    func undoing(from old: Gallery, to new: Gallery) -> Gallery {
        if self == new { return old }
        var g = self
        if name == new.name { g.name = old.name }
        if sourceFolders == new.sourceFolders { g.sourceFolders = old.sourceFolders }
        let added = Set(new.comics).subtracting(old.comics)
        g.comics.removeAll { added.contains($0) }
        var present = Set(g.comics)
        var previous: URL?
        for url in old.comics {
            if present.insert(url).inserted {
                let at = previous.flatMap { g.comics.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
                g.comics.insert(url, at: at)
            }
            previous = url
        }
        g.deletedComics.subtract(new.deletedComics.subtracting(old.deletedComics))
        g.deletedComics.formUnion(old.deletedComics.subtracting(new.deletedComics))
        return g
    }
}

/// An entry of the Recents list, newest first.
struct RecentComic: Identifiable, Codable, Equatable {
    let id: UUID
    let url: URL

    init(url: URL) {
        id = UUID()
        self.url = url
    }
}
