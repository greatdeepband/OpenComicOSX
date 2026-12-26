import Foundation
import ZIPFoundation

// MARK: - Capped-extract helper

extension Archive {
    /// Thrown when a single entry's decompressed bytes exceed the caller-supplied
    /// cap. Distinct from all I/O errors so callers can handle it separately.
    enum CappedExtractError: Error { case entryTooLarge }

    /// Unpacks one file into memory, giving up once it passes `cap` bytes. An
    /// archive can claim a file is tiny and still unpack to gigabytes.
    func extractEntryData(_ entry: Entry, cap: Int64, skipCRC32: Bool = false) throws -> Data {
        var data = Data()
        var total: Int64 = 0
        _ = try self.extract(entry, skipCRC32: skipCRC32) { chunk in
            total += Int64(chunk.count)
            guard total <= cap else { throw CappedExtractError.entryTooLarge }
            data.append(chunk)
        }
        return data
    }
}
