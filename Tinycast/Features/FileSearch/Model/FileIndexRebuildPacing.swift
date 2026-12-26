import Foundation

/// Why the whole index is crawled again.
enum FileIndexRebuildReason: String, Sendable {
    case noIndex = "no usable index"
    case policyChanged = "scopes or ignore rules changed"
    case manual = "asked by hand"
    case droppedEvents = "macOS dropped file events"
    case manyChanges = "many changes since the last crawl"

    /// Nobody is waiting for these: the current index keeps answering and taking live changes.
    var isAutomatic: Bool { self == .droppedEvents || self == .manyChanges }
}

/// Keeps automatic rebuilds apart, so a busy disk cannot make one crawl start the next.
struct FileIndexRebuildPacing: Sendable {
    var minimumGap: TimeInterval = 60 * 60
    /// An expensive crawl earns a longer rest: this many times its own duration, up to the maximum.
    var restPerCrawl: Double = 100
    var maximumGap: TimeInterval = 4 * 60 * 60

    /// How long an automatic rebuild waits at `now`, after a crawl that ended at `lastEnd`.
    func delay(at now: Date, lastEnd: Date?, lastDuration: TimeInterval) -> TimeInterval {
        guard let lastEnd else { return 0 }
        let gap = min(max(minimumGap, lastDuration * restPerCrawl), max(maximumGap, minimumGap))
        // A clock set back must not postpone the rebuild by more than one gap.
        return min(max(gap - now.timeIntervalSince(lastEnd), 0), gap)
    }
}
