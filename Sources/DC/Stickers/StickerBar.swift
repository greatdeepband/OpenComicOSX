import SwiftUI

/// Along the bottom while cutting stickers: what was cut, and what to do with it.
struct StickerBar: View {
    @ObservedObject var stickers: StickerSession

    var body: some View {
        VStack {
            if !stickers.barIsAtTop { Spacer() }
            HStack(spacing: 14) {
                if let result = stickers.result {
                    Image(decorative: result, scale: 1).resizable().interpolation(.high).scaledToFit().frame(width: 76, height: 76)
                        .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
                        .onDrag { stickers.temporaryFile().flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider() }
                        .help("Drag the sticker into another app")
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Button(stickers.isKept ? "In Your Stickers" : "Keep Sticker") { stickers.keep() }
                                .buttonStyle(.borderedProminent).disabled(stickers.isKept)
                            Button("Copy") { stickers.copy() }.keyboardShortcut("c", modifiers: .command)
                            Button("Save…") { stickers.save() }.keyboardShortcut("s", modifiers: .command)
                            ShareLink("Share", item: Shared(image: result), preview: SharePreview("Sticker", image: Image(decorative: result, scale: 1)))
                                .labelStyle(.titleOnly)
                            Toggle("White border", isOn: $stickers.hasOutline).toggleStyle(.checkbox).padding(.leading, 4)
                        }
                        Text(stickers.note ?? " ").font(.callout).foregroundStyle(.secondary)
                    }
                } else {
                    Image(systemName: "scissors").foregroundStyle(.secondary)
                    Text(stickers.note ?? "")
                }
                if stickers.isWorking { ProgressView().controlSize(.small) }
                Button("Done") { stickers.end() }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)))
            .shadow(color: .black.opacity(0.35), radius: 14, y: 4)
            .padding(.vertical, 22)
            if stickers.barIsAtTop { Spacer() }
        }
        .animation(.snappy(duration: 0.25), value: stickers.barIsAtTop)
    }

    /// Shared as a PNG, so the transparency survives.
    private struct Shared: Transferable {
        let image: CGImage
        static var transferRepresentation: some TransferRepresentation {
            DataRepresentation(exportedContentType: .png) { await StickerSession.png($0.image) ?? Data() }
        }
    }
}
