import SwiftUI

extension LibraryViewModel {
    /// Library ▸ Compress All Comics.
    func requestCompressAll() { requestCompression(of: allComicURLs) }

    func requestCompression(of urls: [URL]) {
        if compressionService.progress != nil {
            toast = Toast(text: "Comics are being compressed already")
            return
        }
        let zips = urls.filter { $0.pathExtension.lowercased() == "cbz" }
        guard !zips.isEmpty else {
            toast = Toast(text: "Only CBZ comics can be compressed")
            return
        }
        compressionRequest = CompressionRequest(urls: zips, others: urls.count - zips.count)
    }

    func startCompression(_ urls: [URL]) {
        compressionService.run(urls) { [weak self] url in
            self?.statusUpdates.send(url)
        } finished: { [weak self] summary in
            guard let self else { return }
            toast = Toast(text: summary.message)
            if let first = summary.failures.first {
                errorMessage = summary.failures.count == 1 ? first
                    : "\(summary.failures.count) comics could not be compressed. The first: \(first)"
            }
        }
    }
}

struct CompressionSheets: ViewModifier {
    @ObservedObject var library: LibraryViewModel
    @ObservedObject var service: CompressionService

    func body(content: Content) -> some View {
        content.sheet(item: $library.compressionRequest) { CompressionSheet(request: $0) }
    }
}

/// Says what compressing would save, before anything is touched.
private struct CompressionSheet: View {
    @EnvironmentObject private var library: LibraryViewModel
    @Environment(\.dismiss) private var dismiss
    let request: CompressionRequest
    @State private var estimate: CompressionService.Estimate?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline).lineLimit(2)
            result.frame(height: 58, alignment: .leading)
            VStack(alignment: .leading, spacing: 8) {
                Text(PageEncoder.canWriteAVIF
                     ? "Pages keep their full resolution and are saved in the AVIF format, which needs less space for the same picture. Other comic apps must support AVIF to open them."
                     : "Pages are saved again as JPEG with stronger compression.")
                Text("The originals go to the Trash. Space is freed when you empty it.")
                if let time { Text("It takes about \(time). You can keep reading meanwhile.") }
                if request.others > 0 { Text("\(request.others.formatted()) in other formats stay as they are.") }
            }
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Compress") {
                    library.startCompression(request.urls)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(estimate?.saves != true)
            }
            .padding(.top, 6)
        }
        .padding(20)
        .frame(width: 430)
        .task { estimate = await Task.detached(priority: .userInitiated) { [urls = request.urls] in await CompressionService.estimate(urls) }.value }
    }

    private var time: String? {
        guard let e = estimate, e.saves, e.seconds > 60 else { return nil }
        return Duration.seconds(e.seconds).formatted(.units(allowed: [.hours, .minutes], width: .wide, maximumUnitCount: 1))
    }

    private var title: String {
        request.urls.count == 1 ? "Compress “\(ComicTitle(url: request.urls[0]).short)”" : "Compress \(LibraryViewModel.count(request.urls.count))"
    }

    @ViewBuilder
    private var result: some View {
        if let e = estimate {
            if e.saves {
                let bytes = CompressionService.Summary.bytes
                VStack(alignment: .leading, spacing: 2) {
                    Text("Saves about \(bytes(e.before - e.after))").font(.title2.weight(.semibold))
                    Text("From \(bytes(e.before)) to about \(bytes(e.after))\(request.urls.count > 24 ? ", judging by a sample" : "")").foregroundStyle(.secondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Already compact").font(.title2.weight(.semibold))
                    Text("Compressing would save less than 10 %, which is not worth it.").foregroundStyle(.secondary)
                }
            }
        } else {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Trying it on a few pages…").foregroundStyle(.secondary)
            }
        }
    }
}

/// At the foot of the sidebar while comics are being compressed.
struct CompressionStatus: View {
    @ObservedObject var service: CompressionService

    var body: some View {
        if let p = service.progress {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Compressing \((min(p.done + 1, p.total)).formatted()) of \(p.total.formatted())").monospacedDigit()
                    Spacer()
                    Button("Stop", systemImage: "xmark.circle.fill") { service.stop() }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Stop compressing")
                }
                ProgressView(value: p.overall).controlSize(.small)
                Text([p.saved > 0 ? "\(CompressionService.Summary.bytes(p.saved)) saved" : nil, p.remaining.map { "about \($0) left" }]
                    .compactMap { $0 }.joined(separator: ", "))
                    .foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    .frame(minHeight: 14)
            }
            .font(.caption)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .accessibilityElement(children: .contain)
        }
    }
}
