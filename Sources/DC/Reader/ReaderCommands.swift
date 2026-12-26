import Combine
import SwiftUI
import UniformTypeIdentifiers

/// The comic that's open, for the menus. There is only ever one.
@MainActor
final class OpenReader: ObservableObject {
    static let shared = OpenReader()

    private(set) var model: ReaderModel?
    private(set) var stickers: StickerSession?
    private(set) var screen: ReaderScreenState?
    private var changes: Set<AnyCancellable> = []

    func show(_ model: ReaderModel, _ stickers: StickerSession, _ screen: ReaderScreenState) {
        self.model = model; self.stickers = stickers; self.screen = screen
        // The menus show the layout, direction and panel mode, so they follow those.
        changes = [model.$mode.dropFirst().map { _ in }.eraseToAnyPublisher(), model.$isRTL.dropFirst().map { _ in }.eraseToAnyPublisher(),
                   model.$isGuided.dropFirst().map { _ in }.eraseToAnyPublisher()].reduce(into: []) { set, change in
            change.receive(on: DispatchQueue.main).sink { [weak self] in self?.update() }.store(in: &set)
        }
        update()
    }

    /// SwiftUI refreshes a menu when it opens. A shortcut pressed before that
    /// would still find the old, disabled items, so they're refreshed at once.
    private func update() {
        objectWillChange.send()
        DispatchQueue.main.async {
            for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] { menu.delegate?.menuNeedsUpdate?(menu) }
        }
    }

    func close(_ model: ReaderModel) {
        guard self.model === model else { return }       // another comic has already taken over
        self.model = nil; stickers = nil; screen = nil; changes = []
        update()
    }
}

/// The reader's menu items, live while a comic is open.
struct ReaderCommands: Commands {
    @ObservedObject private var reader = OpenReader.shared
    @ObservedObject var library: LibraryViewModel

    private var model: ReaderModel? { reader.model }
    private var stickers: StickerSession? { reader.stickers }
    private var screen: ReaderScreenState? { reader.screen }

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            Picker("Layout", selection: Binding(get: { model?.mode ?? .singlePage }, set: { model?.set(mode: $0) })) {
                ForEach(Array(ReadingMode.allCases.enumerated()), id: \.element) { i, mode in
                    Text(mode.title).tag(mode).keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                }
            }
            .pickerStyle(.inline)
            .disabled(model == nil)
            Divider()
            Toggle("Panel by Panel", isOn: Binding(get: { model?.isGuided ?? false }, set: { _ in model?.toggleGuided() }))
                .keyboardShortcut("g", modifiers: [.command, .shift]).disabled(model == nil)
            Toggle("Right to Left", isOn: Binding(get: { model?.isRTL ?? false }, set: { model?.set(rtl: $0) }))
                .keyboardShortcut("r", modifiers: [.command, .shift]).disabled(model == nil)
            Divider()
            Button("Zoom In") { model?.zoom(by: 1.25) }.keyboardShortcut("+").disabled(model == nil)
            Button("Zoom Out") { model?.zoom(by: 0.8); model?.camera.endZoomGesture() }.keyboardShortcut("-").disabled(model == nil)
            Button("Actual Size") { model?.zoomToActualSize() }.disabled(model == nil)
            Button("Reset Zoom") { model?.resetZoom() }.keyboardShortcut("0").disabled(model == nil)
            Divider()
        }
        CommandMenu("Go") {
            Group {
                Button("Next Page") { model?.next() }.keyboardShortcut("]")
                Button("Previous Page") { model?.previous() }.keyboardShortcut("[")
                Button("First Page") { model?.go(to: 0) }
                Button("Last Page") { model.map { $0.go(to: $0.pageCount - 1) } }
                Button("All Pages…") { screen?.panel = .overview }.keyboardShortcut("p", modifiers: [.command, .shift])
                Divider()
                Button("Bookmark Page") { model?.toggleBookmark() }.keyboardShortcut("d")
                Button("Cut Out Sticker") { stickers?.begin() }.keyboardShortcut("x", modifiers: [.command, .shift])
                Divider()
                Button("Next Comic") { model?.saveNow(); library.openAdjacentComic(offset: 1, currentMode: model?.mode.rawValue ?? "") }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                Button("Previous Comic") { model?.saveNow(); library.openAdjacentComic(offset: -1, currentMode: model?.mode.rawValue ?? "") }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
                Divider()
                Button("Back to Library") { model?.saveNow(); library.closeComic() }.keyboardShortcut(.leftArrow)
            }
            .disabled(model == nil)
        }
    }
}

/// Lists the reader's keys, from the Help menu.
struct ReaderShortcutsButton: View {
    @ObservedObject private var reader = OpenReader.shared
    var body: some View { Button("Reader Shortcuts") { reader.screen?.panel = .shortcuts }.disabled(reader.screen == nil) }
}

extension ReaderModel {
    private func image(of page: Int) async -> CGImage? {
        await PageDecoder.image(comic.pages[page].source, natural: comic.pages[page].naturalSize)
    }

    func copyPage(_ page: Int) {
        Task {
            guard let image = await image(of: page) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([NSImage(cgImage: image, size: .zero)])
        }
    }

    /// Saves the page exactly as it is in the comic; PDF pages become PNGs.
    func savePage(_ page: Int, over window: NSWindow?) {
        guard let window else { return }
        Task {
            var data = comic.pages[page].source.imageData()
            var type = data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap(CGImageSourceGetType).flatMap { UTType($0 as String) }
            if data == nil || type == nil, let image = await image(of: page) { data = StickerSession.png(image); type = .png }
            guard let data, let type else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [type]
            panel.nameFieldStringValue = StickerStore.safeName("\(title.short) – page \(page + 1)")
            if await panel.beginSheetModal(for: window) == .OK, let url = panel.url { try? data.write(to: url, options: .atomic) }
        }
    }
}
