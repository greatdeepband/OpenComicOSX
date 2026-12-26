import AppKit
import SwiftUI

/// Stickers the reader has kept: PNG files in a folder, and a list beside them.
@MainActor
final class StickerStore: ObservableObject {
    static let shared = StickerStore()

    struct Sticker: Codable, Identifiable, Equatable {
        let id: UUID
        let file: String
        let title: String        // the comic it came from
        let comic: String        // its path
        let page: Int
        let added: Date
        let width: Int
        let height: Int
    }

    @Published private(set) var stickers: [Sticker] = []
    let folder: URL
    private var index: URL { folder.appendingPathComponent("stickers.json") }

    init(folder: URL = AppPaths.directory("Stickers")) {
        self.folder = folder
        if let data = try? Data(contentsOf: index), let list = try? JSONDecoder().decode([Sticker].self, from: data) {
            stickers = list.filter { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.file).path) }
        }
    }

    func url(_ s: Sticker) -> URL { folder.appendingPathComponent(s.file) }

    @discardableResult
    func add(_ image: CGImage, comic: URL, title: String, page: Int) throws -> Sticker {
        guard let png = StickerSession.png(image) else { throw CocoaError(.fileWriteUnknown) }
        let id = UUID()
        let file = Self.safeName("\(title) – page \(page + 1)") + " \(id.uuidString.prefix(4)).png"
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try png.write(to: folder.appendingPathComponent(file), options: .atomic)
        let sticker = Sticker(id: id, file: file, title: title, comic: comic.path, page: page, added: Date(), width: image.width, height: image.height)
        stickers.insert(sticker, at: 0)
        try save()
        return sticker
    }

    /// Moves the file to the Trash, so a sticker can always be got back.
    func remove(_ ids: Set<UUID>) {
        for s in stickers where ids.contains(s.id) { try? FileManager.default.trashItem(at: url(s), resultingItemURL: nil) }
        stickers.removeAll { ids.contains($0.id) }
        try? save()
    }

    private func save() throws { try JSONEncoder().encode(stickers).write(to: index, options: .atomic) }

    nonisolated static func safeName(_ s: String) -> String {
        String(s.map { "/:\\\n\r\0".contains($0) ? "-" : $0 }.prefix(120)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }
}
