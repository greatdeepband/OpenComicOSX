import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ZIPFoundation

/// Makes a comic page smaller without making it look different.
///
/// Measured on twelve comics from 1956 to 2026: AVIF at 0.6, at full
/// resolution, brings pages to 20–60 % of their size. The JPEG method used
/// before cut the resolution to 2000 pixels, looked worse than this, and did
/// nothing at all for scans that were smaller to begin with.
enum PageEncoder {
    struct Page { let data: Data, fileExtension: String }

    static let canWriteAVIF = (CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []).contains("public.avif")
    private static let quality = 0.6
    /// Beyond this a scan has more pixels than any display shows.
    private static let longestEdge = 4096
    /// A page is only replaced when that saves at least this much.
    private static let worthwhile = 0.9

    /// The smaller page, or nil when the original should stay.
    static func shrink(_ data: Data) -> Page? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1,          // an animation would lose its frames
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        // Black and white line art stored as such is already as small as it gets.
        if let depth = props[kCGImagePropertyDepth] as? Int, depth == 1 { return nil }
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        guard w > 0, h > 0, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(w, h), longestEdge),
        ] as CFDictionary).flatMap(onWhite) else { return nil }

        let out = NSMutableData()
        let type = canWriteAVIF ? "public.avif" : UTType.jpeg.identifier
        guard let dest = CGImageDestinationCreateWithData(out, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: canWriteAVIF ? quality : 0.75] as CFDictionary)
        guard CGImageDestinationFinalize(dest), Double(out.length) < Double(data.count) * worthwhile else { return nil }
        return Page(data: out as Data, fileExtension: canWriteAVIF ? "avif" : "jpg")
    }

    /// Transparent pages are read on white paper.
    private static func onWhite(_ image: CGImage) -> CGImage? {
        switch image.alphaInfo { case .none, .noneSkipFirst, .noneSkipLast: return image; default: break }
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(all)
        ctx.draw(image, in: all)
        return ctx.makeImage()
    }
}

/// Rewrites a CBZ with smaller pages.
enum CBZCompressor {
    enum Failure: LocalizedError, Equatable {
        case notZip, unreadable, noTrash, noSpace

        var errorDescription: String? {
            switch self {
            case .notZip: return "It is not a ZIP archive, whatever its name says."
            case .unreadable: return "Some pages could not be read, so it was left alone."
            case .noTrash: return "The original could not be moved to the Trash, so it was left alone."
            case .noSpace: return "The disk is almost full. Empty the Trash and start again."
            }
        }
    }

    enum Outcome: Equatable {
        case compressed(before: Int, after: Int)
        /// Not worth rewriting.
        case alreadyCompact
    }

    /// A comic is only rewritten when it gets at least this much smaller.
    static let worthwhile = 0.9

    static func size(_ url: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0 }

    struct Sample {
        /// Bytes of the pages tried, and what they came to.
        var before = 0, after = 0
        var share: Double { before == 0 ? 1 : Double(after) / Double(before) }
        var isWorthwhile: Bool { share < CBZCompressor.worthwhile }
    }

    /// Tries a few pages, to judge what the whole comic would come to.
    static func sample(_ url: URL, pages: Int = 3) -> Sample? {
        guard ComicFormat.detect(url: url) == .cbz, let archive = Archive.reading(url) else { return nil }
        let images = archive.filter { $0.type == .file && ComicImage.isPage($0.path) }.sorted { ComicImage.comesBefore($0.path, $1.path) }
        guard !images.isEmpty else { return nil }
        // From the middle of the book: covers and credits are not typical.
        let picks = (1...pages).map { images[min(images.count - 1, images.count * $0 / (pages + 1))] }
        var result = Sample()
        for entry in picks {
            guard !Task.isCancelled, let data = try? archive.extractEntryData(entry, cap: ReaderConstants.maxUncompressedBytes) else { return nil }
            result.before += data.count
            result.after += autoreleasepool { PageEncoder.shrink(data)?.data.count ?? data.count }
        }
        return result
    }

    /// Replaces the comic by a smaller one. The original goes to the Trash; the
    /// new file keeps its name, dates and tags. Nothing changes unless every page was read.
    ///
    static func compress(_ url: URL, progress: (Int, Int) -> Void = { _, _ in }) throws -> Outcome {
        let before = size(url), part = partFile(url)
        let free = try? url.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        if let free, free < before + 200 << 20 { throw Failure.noSpace }
        try? FileManager.default.removeItem(at: part)
        defer { try? FileManager.default.removeItem(at: part) }

        try writeSmaller(url, to: part, progress: progress)
        let after = size(part)
        guard Double(after) < Double(before) * worthwhile else { return .alreadyCompact }

        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        copyfile(url.path, part.path, nil, copyfile_flags_t(COPYFILE_XATTR | COPYFILE_ACL))
        guard let original = try? discard(url) else { throw Failure.noTrash }
        do {
            try FileManager.default.moveItem(at: part, to: url)
        } catch {
            try? FileManager.default.moveItem(at: original, to: url)
            throw error
        }
        var kept: [FileAttributeKey: Any] = [:]
        for key in [FileAttributeKey.creationDate, .modificationDate, .posixPermissions] { kept[key] = attributes[key] }
        try? FileManager.default.setAttributes(kept, ofItemAtPath: url.path)
        return .compressed(before: before, after: after)
    }

    /// Puts the original away and returns where it went. Tests use a folder of their own.
    nonisolated(unsafe) static var discard: (URL) throws -> URL? = { url in
        var place: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &place)
        return place as URL?
    }

    /// The unfinished copy, hidden beside the comic.
    static func partFile(_ url: URL) -> URL { url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).part") }

    private static func writeSmaller(_ url: URL, to part: URL, progress: (Int, Int) -> Void) throws {
        guard ComicFormat.detect(url: url) == .cbz, let source = Archive.reading(url) else { throw Failure.notZip }
        let entries = source.filter { $0.type == .file }
        // Encrypted entries are skipped by the reader library; an empty list means there is nothing it could read.
        guard !entries.isEmpty else { throw Failure.unreadable }
        let target = try Archive(url: part, accessMode: .create)
        var names = Set(entries.map(\.path))

        for start in stride(from: 0, to: entries.count, by: batch) {
            try Task.checkCancellation()
            let some = Array(entries[start..<min(start + batch, entries.count)])
            let data = try some.map { entry -> Data in
                guard let d = intact(entry, of: source) else { throw Failure.unreadable }
                return d
            }
            let smaller = UnsafeMutableBufferPointer<PageEncoder.Page?>.allocate(capacity: some.count)
            smaller.initialize(repeating: nil)
            defer { smaller.deinitialize(); smaller.deallocate() }
            nonisolated(unsafe) let slots = smaller
            DispatchQueue.concurrentPerform(iterations: some.count) { i in
                autoreleasepool { if ComicImage.isPage(some[i].path) { slots[i] = PageEncoder.shrink(data[i]) } }
            }
            for (i, entry) in some.enumerated() {
                var path = entry.path, bytes = data[i]
                if let page = smaller[i] {
                    let renamed = (path as NSString).deletingPathExtension + "." + page.fileExtension
                    if renamed == path || names.insert(renamed).inserted { path = renamed; bytes = page.data }
                }
                // Pictures do not deflate; storing them plain also makes pages quicker to reach.
                try target.addEntry(with: path, type: .file, uncompressedSize: Int64(bytes.count), modificationDate: entry.fileAttributes[.modificationDate] as? Date ?? Date(),
                                    compressionMethod: ComicImage.isPage(path) ? .none : .deflate) { position, size in
                    bytes.subdata(in: bytes.startIndex + Int(position)..<bytes.startIndex + min(Int(position) + size, bytes.count))
                }
            }
            progress(min(start + batch, entries.count), entries.count)
        }
        // The new archive has to give everything back before the old one may go.
        guard let check = Archive.reading(part) else { throw Failure.unreadable }
        let written = check.filter { $0.type == .file }
        guard written.count == entries.count, written.allSatisfy({ intact($0, of: check) != nil }) else { throw Failure.unreadable }
    }

    /// An entry's bytes, or nil when they are no longer what was once packed.
    private static func intact(_ entry: Entry, of archive: Archive) -> Data? {
        var data = Data()
        let sum = try? archive.extract(entry) { chunk in
            guard Int64(data.count + chunk.count) <= ReaderConstants.maxUncompressedBytes else { throw Failure.unreadable }
            data.append(chunk)
        }
        return sum == entry.checksum ? data : nil
    }

    /// Pages worked on at once. Leaves some of the Mac to its user.
    private static let batch = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
}
