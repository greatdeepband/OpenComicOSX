import SwiftUI

struct ContentView: View {
    @EnvironmentObject var library: LibraryViewModel

    var body: some View {
        ZStack {
            // Stays alive under an open comic, so it keeps its scroll position.
            LibraryView()
                .allowsHitTesting(library.openComic == nil)
                .opacity(library.openComic == nil ? 1 : 0)
                .accessibilityHidden(library.openComic != nil)

            if let comic = library.openComic {
                ReaderView(comic: comic)
                    .id(comic.id)
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .background(TitleBar(isReading: library.openComic != nil))
    }
}

/// Content runs under the title bar. The library keeps a bar that scrolling
/// covers stay clear of; an open comic gets the whole window, with the window
/// buttons on top of it.
private struct TitleBar: NSViewRepresentable {
    let isReading: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let isReading = isReading
        DispatchQueue.main.async {          // not in a window yet the first time
            guard let window = view.window else { return }
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = isReading
            window.titleVisibility = isReading ? .hidden : .visible
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(button)?.isHidden = false }
        }
    }
}
