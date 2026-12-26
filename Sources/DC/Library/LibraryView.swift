import SwiftUI

/// The library window: galleries on the left, comics on the right.
struct LibraryView: View {
    @EnvironmentObject private var library: LibraryViewModel
    @Environment(\.undoManager) private var undoManager
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var isDropTarget = false

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            LibrarySidebar()
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 340)
        } detail: {
            LibraryDetail(searchStatus: library.searchStatus)
        }
        .frame(minWidth: 900, minHeight: 560)
        .sheet(item: $library.gallerySheet) { GallerySheetView(sheet: $0) }
        .alert("Delete “\(library.galleryToDelete?.name ?? "")”?", isPresented: Binding(
            get: { library.galleryToDelete != nil }, set: { if !$0 { library.galleryToDelete = nil } }
        ), presenting: library.galleryToDelete) { gallery in
            Button("Delete Gallery", role: .destructive) { library.deleteGallery(id: gallery.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The comics stay on your disk and in your other galleries.")
        }
        .modifier(CompressionSheets(library: library, service: library.compressionService))
        .overlay { DropHint(grid: library.grid, isOver: isDropTarget) }
        .onDrop(of: [.fileURL], isTargeted: $isDropTarget) { providers in
            providers.loadFiles { library.addComicsOrFolders($0, toGallery: nil) }
        }
        .onChange(of: undoManager, initial: true) { if let undoManager { library.undoManager = undoManager } }
        .onChange(of: library.openComic == nil) { _, isBack in
            guard isBack, let url = library.lastOpenedURL else { return }
            library.grid.reveal.send(url)
            library.grid.takeKeyboard.send()
        }
        .onAppear {
            library.start()
            #if OC_DRIVER
            LibraryProbe.install(library)
            #endif
        }
    }
}

extension Array where Element == NSItemProvider {
    /// Collects the dropped files and hands them over together.
    func loadFiles(_ done: @escaping @MainActor ([URL]) -> Void) -> Bool {
        let files = filter { $0.canLoadObject(ofClass: URL.self) }
        guard !files.isEmpty else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for p in files {
                let url: URL? = await withCheckedContinuation { c in _ = p.loadObject(ofClass: URL.self) { url, _ in c.resume(returning: url) } }
                if let url { urls.append(url) }
            }
            if !urls.isEmpty { done(urls) }
        }
        return true
    }
}

// MARK: - Things that float above the library

/// What just happened, what went wrong, and what takes longer than expected.
struct LibraryNotices: ViewModifier {
    @EnvironmentObject private var library: LibraryViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSlow = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) { ToastView() }
            .overlay(alignment: .top) {
                ZStack {
                    if let error = library.errorMessage {
                        ErrorBanner(message: error) { library.errorMessage = nil }
                            .padding(.top, 12)
                            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    }
                }
                .animation(.easeOut(duration: 0.18), value: library.errorMessage)
            }
            // Most comics open at once; a spinner that only flashes is worse than none.
            .overlay { if isSlow { OpeningIndicator().transition(.opacity) } }
            .task(id: library.isLoading) {
                isSlow = false
                guard library.isLoading else { return }
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled { isSlow = library.isLoading }
            }
    }
}

extension View {
    /// Liquid Glass where the system has it, a material before that.
    @ViewBuilder
    func floating<S: Shape>(in shape: S) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
                .overlay { shape.stroke(.quaternary, lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
        }
    }
}

/// "Removed 3 comics — Undo", for a few seconds.
private struct ToastView: View {
    @EnvironmentObject private var library: LibraryViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        ZStack {
            if let toast = library.toast {
                HStack(spacing: 14) {
                    Text(toast.text).lineLimit(2)
                    if toast.canUndo {
                        Button("Undo") { library.undo() }.buttonStyle(.plain).foregroundStyle(.tint).fontWeight(.medium)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .floating(in: Capsule())
                .onHover { isHovered = $0 }
                .padding(.bottom, 22)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                .task(id: "\(toast.id)\(isHovered)") {
                    AccessibilityNotification.Announcement(toast.text).post()
                    try? await Task.sleep(for: .seconds(6))
                    if !Task.isCancelled, !isHovered, library.toast?.id == toast.id { library.toast = nil }
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: library.toast)
    }
}

private struct DropHint: View {
    @ObservedObject var grid: GridState
    let isOver: Bool

    var body: some View {
        if isOver && grid.dragged.isEmpty || grid.isDropTarget {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.accentColor, lineWidth: 3)
                .overlay(alignment: .bottom) {
                    Label("Drop comics or folders to add them", systemImage: "tray.and.arrow.down")
                        .font(.headline)
                        .padding(.horizontal, 18).padding(.vertical, 11)
                        .floating(in: Capsule())
                        .padding(.bottom, 28)
                }
                .padding(4)
                .allowsHitTesting(false)
        }
    }
}

private struct OpeningIndicator: View {
    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Opening…")
        }
        .padding(.horizontal, 20).padding(.vertical, 13)
        .floating(in: Capsule())
    }
}

private struct ErrorBanner: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow).accessibilityHidden(true)
            Text(message).lineLimit(3).textSelection(.enabled)
            Button("Dismiss", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .floating(in: RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: 560)
        .onAppear { AccessibilityNotification.Announcement(message).post() }
    }
}
