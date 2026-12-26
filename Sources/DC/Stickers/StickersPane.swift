import SwiftUI

/// The library's sticker collection.
struct StickersPane: View {
    @EnvironmentObject private var library: LibraryViewModel
    @ObservedObject private var store = StickerStore.shared
    @State private var selection: Set<UUID> = []

    var body: some View {
        Group {
            if store.stickers.isEmpty {
                ContentUnavailableView {
                    Label("No Stickers", systemImage: "scissors")
                } description: {
                    Text("Open a comic, press X, and click a character to cut it out. Stickers you keep are collected here.")
                }
                .toolbarBackground(.hidden, for: .windowToolbar)      // nothing scrolls under it
            } else {
                grid
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Stickers")
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 210), spacing: 20)], spacing: 24) {
                ForEach(store.stickers) { sticker in
                    StickerCell(sticker: sticker, url: store.url(sticker), isSelected: selection.contains(sticker.id))
                        .onTapGesture(count: 2) { open(sticker) }
                        .simultaneousGesture(TapGesture().onEnded { select(sticker) })
                        .onDrag { NSItemProvider(contentsOf: store.url(sticker)) ?? NSItemProvider() }
                        .contextMenu { menu(for: sticker) }
                }
            }
            .padding(24)
        }
        .contentShape(Rectangle())
        .onTapGesture { selection = [] }
        .focusable()
        .focusEffectDisabled()
        .onDeleteCommand { remove(selection) }
        .onCopyCommand { store.stickers.filter { selection.contains($0.id) }.compactMap { NSItemProvider(contentsOf: store.url($0)) } }
    }

    @ViewBuilder private func menu(for sticker: StickerStore.Sticker) -> some View {
        let targets = selection.contains(sticker.id) ? store.stickers.filter { selection.contains($0.id) } : [sticker]
        Button("Copy", systemImage: "doc.on.doc") {
            let board = NSPasteboard.general
            board.clearContents()
            board.writeObjects(targets.compactMap { NSImage(contentsOf: store.url($0)) })
        }
        ShareLink("Share…", items: targets.map(store.url))
        Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting(targets.map(store.url)) }
        Divider()
        Button("Open Comic at Page \(sticker.page + 1)", systemImage: "book") { open(sticker) }
        Divider()
        Button("Move to Trash", systemImage: "trash", role: .destructive) { remove(Set(targets.map(\.id))) }
    }

    private func select(_ s: StickerStore.Sticker) {
        if NSEvent.modifierFlags.contains(.command) { selection.formSymmetricDifference([s.id]) } else { selection = [s.id] }
    }

    private func remove(_ ids: Set<UUID>) {
        withAnimation { store.remove(ids) }
        selection.subtract(ids)
    }

    private func open(_ s: StickerStore.Sticker) {
        let url = URL(fileURLWithPath: s.comic)
        ReadingPositionStore.save(page: s.page, for: url)
        ReadingPositionStore.save(pageFraction: 0, for: url)
        Task { await library.load(url: url) }
    }
}

private struct StickerCell: View {
    let sticker: StickerStore.Sticker
    let url: URL
    let isSelected: Bool
    @State private var image: NSImage?

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.18)) : AnyShapeStyle(.quaternary.opacity(0.5)))
                if let image {
                    Image(nsImage: image).resizable().scaledToFit().padding(12)
                        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            VStack(spacing: 2) {
                Text(sticker.title).font(.callout).lineLimit(1)
                Text("Page \(sticker.page + 1)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .task(id: url) {
            let url = url
            image = await Task.detached { () -> NSImage? in
                guard let s = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let i = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                         kCGImageSourceThumbnailMaxPixelSize: 420] as CFDictionary) else { return nil }
                return NSImage(cgImage: i, size: .zero)
            }.value
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sticker from \(sticker.title), page \(sticker.page + 1)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
