import SwiftUI

/// The comics of the selected section, as a scrolling grid. The one grid in the
/// app: All Comics, Favorites, Recents, galleries and search results all use it.
struct ComicGrid: NSViewRepresentable {
    /// Room for a bar below the toolbar.
    var topBar: CGFloat = 0
    let library: LibraryViewModel

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> GridScrollView {
        let scroll = GridScrollView()
        let view = ComicGridView(library: library)
        scroll.documentView = view
        scroll.grid = view
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.contentView.postsBoundsChangedNotifications = true
        context.coordinator.observe(scroll)
        return scroll
    }

    func updateNSView(_ scroll: GridScrollView, context: Context) { scroll.topBar = topBar }

    final class Coordinator {
        private var tokens: [NSObjectProtocol] = []

        @MainActor func observe(_ scroll: GridScrollView) {
            let center = NotificationCenter.default
            tokens.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: nil) { [weak scroll] _ in
                MainActor.assumeIsolated { scroll?.grid?.tile() }
            })
            for (name, done) in [(NSScrollView.didLiveScrollNotification, false), (NSScrollView.didEndLiveScrollNotification, true)] {
                tokens.append(center.addObserver(forName: name, object: scroll, queue: nil) { [weak scroll] _ in
                    MainActor.assumeIsolated {
                        // Only while the scroll bar's knob is held; a swipe needs no label.
                        guard done || (NSEvent.pressedMouseButtons & 1 == 1 && scroll?.verticalScroller?.hitPart == .knob) else { return }
                        scroll?.grid?.scrollBarMoved(done: done)
                    }
                })
            }
        }
        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
    }
}

/// Keeps the content clear of the toolbar while it scrolls underneath it.
final class GridScrollView: NSScrollView {
    weak var grid: ComicGridView?
    var topBar: CGFloat = 0 { didSet { if topBar != oldValue { additionalSafeAreaInsets.top = topBar } } }

    /// Cards are made on the main thread as they come into view. Scrolling in step
    /// with that never shows a gap, and there is little enough to do per frame.
    override class var isCompatibleWithResponsiveScrolling: Bool { false }

    override func layout() {
        super.layout()
        grid?.widthDidChange()
        grid?.tile()
    }

    /// The first inset arrives after the content; without this the grid would start under the toolbar.
    override var contentInsets: NSEdgeInsets {
        didSet {
            guard contentInsets.top != oldValue.top, contentView.bounds.minY <= -oldValue.top + 1 else { return }
            contentView.setBoundsOrigin(CGPoint(x: 0, y: -contentInsets.top))
            reflectScrolledClipView(contentView)
        }
    }
}
