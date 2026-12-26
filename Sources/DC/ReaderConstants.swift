import CoreGraphics
import Foundation

/// Limits that keep a damaged or hostile file from taking the Mac down with it.
enum ReaderConstants {
    /// How long `tar`, `unar` or `lsar` may run before it is stopped. Long
    /// enough for a comic of several gigabytes on a slow disk.
    static let subprocessTimeout: TimeInterval = 120

    /// The widest or tallest picture an Apple GPU takes.
    static let maxTextureDimension: CGFloat = 16384

    /// More files than any real comic has; an archive of millions of tiny ones
    /// would never finish unpacking.
    static let maxArchiveEntries = 10_000

    /// The most an archive may unpack to: 8 GiB. Checked against what the
    /// archive claims before unpacking, and again while reading each page.
    static let maxUncompressedBytes: Int64 = 8 * 1024 * 1024 * 1024
}
