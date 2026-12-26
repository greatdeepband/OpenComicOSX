import SwiftUI

/// Every key the reader answers to.
struct ReaderShortcuts: View {
    @Binding var isPresented: Bool

    private static let groups: [(String, [(String, String)])] = [
        ("Reading", [("←  →", "Turn the page"), ("Space", "Read on"), ("⇧ Space", "Go back"), ("↑  ↓", "Scroll, or turn the page"),
                     ("Home  End", "First and last page"), ("Q  E", "Previous and next comic"), ("Esc", "Back")]),
        ("View", [("1  2  3  4", "One page, two pages, scroll, scroll in two"), ("G", "Panel by panel"), ("+  −  0", "Zoom in, out, reset"),
                  ("Double-click", "Zoom to a panel"), ("R", "Reading direction"), ("F", "Full screen")]),
        ("Tools", [("Hold the mouse", "Magnifier; scroll to change its power"), ("X", "Cut out a sticker"), ("B", "Bookmark"), ("P", "All pages")]),
    ]

    var body: some View {
        ZStack {
            Color.black.opacity(0.5).onTapGesture { isPresented = false }.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 18) {
                ForEach(Self.groups, id: \.0) { group in
                    VStack(alignment: .leading, spacing: 7) {
                        Text(group.0).font(.headline)
                        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 18, verticalSpacing: 6) {
                            ForEach(group.1, id: \.0) { key, what in
                                GridRow {
                                    Text(key).fontWeight(.medium).frame(width: 118, alignment: .leading)
                                    Text(what).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .padding(24)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .fixedSize()
        }
        .onExitCommand { isPresented = false }
        .accessibilityAddTraits(.isModal)
    }
}
