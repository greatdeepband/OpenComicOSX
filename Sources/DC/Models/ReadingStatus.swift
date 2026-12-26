import Foundation

enum ReadingStatus: Equatable {
    case unread
    case inProgress(Double)
    case finished

    /// Status from the saved position, or the one set by hand.
    static func current(for url: URL) -> ReadingStatus {
        effectiveStatus(override: ReadingPositionStore.readStatusOverride(for: url),
                        page: ReadingPositionStore.page(for: url),
                        total: ReadingPositionStore.pageCount(for: url))
    }

    /// "45%", for a comic in progress.
    var percent: String? {
        guard case .inProgress(let f) = self else { return nil }
        return "\(max(1, Int((f * 100).rounded())))%"
    }

    /// For VoiceOver.
    var spoken: String {
        switch self {
        case .unread: return "unread"
        case .inProgress: return "\(percent ?? "") read"
        case .finished: return "finished"
        }
    }
}

enum ManualStatus: String {
    case unread
    case finished
}

/// What was set by hand counts; otherwise the position decides. On the last
/// two pages a comic is finished: two pages side by side are saved under the
/// left one, and the very last is often an advertisement.
func effectiveStatus(override: ManualStatus?, page: Int, total: Int) -> ReadingStatus {
    if override == .finished { return .finished }
    if override == .unread { return .unread }
    guard total > 1, page > 0 else { return .unread }
    let f = Double(page) / Double(total - 1)
    return f >= 0.98 || (total > 3 && page >= total - 2) ? .finished : .inProgress(f)
}
