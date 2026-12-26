import SwiftUI

/// Every page at a glance, for finding a place or a bookmark.
struct PageOverview: View {
    @ObservedObject var model: ReaderModel
    @Binding var isPresented: Bool
    @State private var onlyBookmarks = false
    @State private var number = ""
    @State private var arrived = 0          // redraws as previews come in
    @FocusState private var isTyping: Bool

    private var pages: [Int] { onlyBookmarks ? model.bookmarks : Array(0..<model.pageCount) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Text(model.title.short).font(.headline).lineLimit(1)
                Spacer()
                Picker("Show", selection: $onlyBookmarks) {
                    Text("All Pages").tag(false)
                    Text("Bookmarks").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                TextField("Go to page", text: $number)
                    .textFieldStyle(.roundedBorder).frame(width: 92).focused($isTyping)
                    .onSubmit { if let n = Int(number.trimmingCharacters(in: .whitespaces)), (1...model.pageCount).contains(n) { go(n - 1) } }
                Button("Done") { isPresented = false }.keyboardShortcut(.cancelAction)
            }
            .padding(.leading, 90).padding(.trailing, 20).frame(height: 56)
            Divider()
            if pages.isEmpty {
                ContentUnavailableView("No Bookmarks", systemImage: "bookmark", description: Text("Press B on a page to bookmark it."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { scroller in
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 128, maximum: 170), spacing: 18, alignment: .bottom)], spacing: 20) {
                            ForEach(pages, id: \.self) { page in
                                cell(page).id(page)
                            }
                        }
                        .padding(24)
                    }
                    .onAppear { scroller.scrollTo(model.page, anchor: .center) }
                }
            }
        }
        .background(.regularMaterial)
        .onExitCommand { isPresented = false }
        .onAppear { model.textures?.onPreview = { _ in arrived += 1 } }
        .onDisappear { model.textures?.onPreview = nil }
        .accessibilityAddTraits(.isModal)
    }

    private func go(_ page: Int) {
        isPresented = false
        model.go(to: page, animated: false)
    }

    private func cell(_ page: Int) -> some View {
        let isHere = model.shownPages.contains(page), size = model.comic.pages[page].naturalSize
        return Button { go(page) } label: {
            VStack(spacing: 7) {
                Group {
                    if let image = model.textures?.previews[page] {
                        Image(decorative: image, scale: 1).resizable().interpolation(.high)
                    } else {
                        Rectangle().fill(.quaternary)
                    }
                }
                .aspectRatio(size.width / max(size.height, 1), contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay(alignment: .topTrailing) {
                    if model.bookmarks.contains(page) {
                        Image(systemName: "bookmark.fill").foregroundStyle(Color.accentColor).shadow(color: .black.opacity(0.5), radius: 2).padding(6)
                    }
                }
                .padding(4)
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(isHere ? Color.accentColor : .clear, lineWidth: 3))
                Text("\(page + 1)").font(.caption.monospacedDigit()).foregroundStyle(isHere ? Color.accentColor : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(model.bookmarks.contains(page) ? "Remove Bookmark" : "Bookmark", systemImage: "bookmark") { model.toggleBookmark(page) }
        }
        .accessibilityLabel("Page \(page + 1)")
        .accessibilityAddTraits(isHere ? .isSelected : [])
    }
}
