import Foundation
import Synchronization
import Testing

@testable import Tinycast

struct FileIndexRebuildPacingTests {
    private static let end = Date(timeIntervalSince1970: 1_000_000)
    private let pacing = FileIndexRebuildPacing()

    @Test(arguments: [
        // seconds since the last crawl, its duration, the wait that is left
        (0.0, 5.0, 3600.0), (600, 5, 3000), (3600, 5, 0), (5000, 5, 0), (0, 36, 3600), (0, 60, 6000),
        (0, 9000, 14_400)
    ])
    func anAutomaticRebuildWaitsOutTheRest(_ passed: Double, _ duration: Double, _ wait: Double) {
        let now = Self.end.addingTimeInterval(passed)
        #expect(pacing.delay(at: now, lastEnd: Self.end, lastDuration: duration) == wait)
    }

    @Test func theFirstRebuildNeverWaits() {
        #expect(pacing.delay(at: Self.end, lastEnd: nil, lastDuration: 0) == 0)
    }

    @Test func aClockSetBackPostponesByOneGapAtMost() {
        let now = Self.end.addingTimeInterval(-86_400)
        #expect(pacing.delay(at: now, lastEnd: Self.end, lastDuration: 5) == 3600)
    }

    @Test func onlyRebuildsNobodyWaitsForArePaced() {
        #expect(FileIndexRebuildReason.droppedEvents.isAutomatic)
        #expect(FileIndexRebuildReason.manyChanges.isAutomatic)
        #expect(!FileIndexRebuildReason.manual.isAutomatic)
        #expect(!FileIndexRebuildReason.policyChanged.isAutomatic)
        #expect(!FileIndexRebuildReason.noIndex.isAutomatic)
    }
}

/// The indexer with a crawl that only counts, so no helper runs and no gap is really waited out.
@MainActor
struct FileIndexerRebuildTests {
    private final class Crawls: Sendable {
        let priorities = Mutex<[QualityOfService]>([])
        var count: Int { priorities.withLock { $0.count } }
        var last: QualityOfService? { priorities.withLock { $0.last } }
    }

    @MainActor
    private struct Rig {
        let crawls = Crawls()
        let indexer: FileIndexer
        private let scratch: ScratchDirectory

        init(gap: TimeInterval, crawlTime: Duration = .zero) throws {
            scratch = try ScratchDirectory("index-pacing")
            let crawls = crawls
            indexer = FileIndexer(
                directory: scratch.url.appending(path: "cache"), hasFullDiskAccess: { true },
                pacing: FileIndexRebuildPacing(minimumGap: gap, restPerCrawl: 0),
                crawl: { _, _, priority, _ in
                    crawls.priorities.withLock { $0.append(priority) }
                    try? await Task.sleep(for: crawlTime)
                    return .failed
                })
            indexer.apply(
                FileSearchPolicy(
                    scopes: [scratch.url.path], ignorePatterns: [], includesHiddenFiles: false,
                    homeDirectory: scratch.url))
            indexer.setEnabled(true)
        }
    }

    @Test func aFloodOfRequestsBecomesOneRebuildAfterTheGap() async throws {
        let rig = try Rig(gap: 0.5)
        defer { rig.indexer.setEnabled(false) }
        await rig.indexer.buildTask?.value
        #expect(rig.crawls.count == 1)
        for _ in 0..<200 { rig.indexer.requestRebuild(.droppedEvents) }
        try await Task.sleep(for: .milliseconds(150))
        #expect(rig.crawls.count == 1, "the gap has not passed yet")
        try await waitUntil { rig.crawls.count == 2 }
        #expect(rig.crawls.last == .utility)
        try await Task.sleep(for: .milliseconds(150))
        #expect(rig.crawls.count == 2)
    }

    @Test func aRequestDuringACrawlIsKeptForAfterIt() async throws {
        let rig = try Rig(gap: 0.1, crawlTime: .milliseconds(100))
        defer { rig.indexer.setEnabled(false) }
        try await waitUntil { rig.crawls.count == 1 }
        rig.indexer.requestRebuild(.manyChanges)
        try await waitUntil { rig.crawls.count == 2 }
    }

    @Test func aRebuildByHandStartsAtOnceAndReplacesTheWaitingOne() async throws {
        let rig = try Rig(gap: 0.6)
        defer { rig.indexer.setEnabled(false) }
        await rig.indexer.buildTask?.value
        rig.indexer.requestRebuild(.droppedEvents)
        rig.indexer.rebuild()
        await rig.indexer.buildTask?.value
        #expect(rig.crawls.count == 2)
        #expect(rig.crawls.last == .userInitiated)
        try await Task.sleep(for: .milliseconds(900))
        #expect(rig.crawls.count == 2)
    }

    @Test func turningTheFeatureOffDropsTheWaitingRebuild() async throws {
        let rig = try Rig(gap: 0.2)
        await rig.indexer.buildTask?.value
        rig.indexer.requestRebuild(.droppedEvents)
        rig.indexer.setEnabled(false)
        try await Task.sleep(for: .milliseconds(500))
        #expect(rig.crawls.count == 1)
        #expect(rig.indexer.status == .off)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
        #expect(condition())
    }
}
