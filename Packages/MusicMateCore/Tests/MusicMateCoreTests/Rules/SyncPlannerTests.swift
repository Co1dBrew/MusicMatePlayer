import Foundation
import Testing
@testable import MusicMateCore

struct SyncPlannerTests {
    private typealias F = RulesFixture
    private let ruleID = UUID()

    private func refs(_ range: ClosedRange<Int>) -> [TrackRef] {
        range.map { F.ref($0) }
    }

    private func commit(_ plan: SyncPlan, at date: Date = RulesFixture.now) -> PlaylistSyncRecord {
        plan.committedRecord(ruleID: ruleID, destinationPlaylistID: "p.1", syncedAt: date)
    }

    // MARK: - 快照哈希

    @Test func snapshotHashIgnoresOrderAndDuplicates() {
        let tracks = [F.ref(1), F.ref(2, isrc: "USAB12600002"), F.ref(3, catalog: "300")]
        let hash = SnapshotHasher.hash(of: tracks)
        #expect(hash == SnapshotHasher.hash(of: tracks.reversed()))
        #expect(hash == SnapshotHasher.hash(of: tracks + [tracks[0]]))
        #expect(hash != SnapshotHasher.hash(of: tracks.dropLast()))
        #expect(hash.count == 64)
        #expect(hash.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        #expect(SnapshotHasher.hash(of: [TrackRef]()) == SnapshotHasher.hash(of: [TrackRef]()))
        #expect(SnapshotHasher.hash(of: [TrackRef]()) != hash)
    }

    // MARK: - 规划

    @Test func firstSyncWritesEverything() {
        let matched = refs(1...3)
        let replace = SyncPlanner.plan(record: nil, matched: matched, mode: .replace)
        #expect(replace.operation == .replaceAll(tracks: matched))
        #expect(replace.impact == SyncImpact(addedCount: 3, removedCount: 0, totalCount: 3))
        #expect(replace.requiresWrite)

        let append = SyncPlanner.plan(record: nil, matched: matched, mode: .append)
        #expect(append.operation == .append(tracks: matched))
        #expect(append.impact == SyncImpact(addedCount: 3, removedCount: 0, totalCount: 3))
        #expect(commit(append).syncedTrackKeys == matched)
        #expect(commit(append).syncMode == .append)
        #expect(commit(append).snapshotHash == SnapshotHasher.hash(of: matched))
    }

    @Test func unchangedSnapshotIsNoChange() {
        let matched = refs(1...4)
        for mode in PlaylistSyncMode.allCases {
            let record = commit(SyncPlanner.plan(record: nil, matched: matched, mode: mode))
            let again = SyncPlanner.plan(record: record, matched: matched.reversed(), mode: mode)
            #expect(again.operation == .noChange, "\(mode)")
            #expect(!again.requiresWrite)
            #expect(again.impact == SyncImpact(addedCount: 0, removedCount: 0, totalCount: 4))
        }
    }

    @Test func appendOnlyAddsNeverRemoves() {
        let record = commit(SyncPlanner.plan(record: nil, matched: refs(1...3), mode: .append))
        let next = SyncPlanner.plan(record: record, matched: refs(2...5), mode: .append)
        #expect(next.operation == .append(tracks: [F.ref(4), F.ref(5)]))
        #expect(next.removed.isEmpty)
        #expect(next.impact == SyncImpact(addedCount: 2, removedCount: 0, totalCount: 5))
        let committed = commit(next)
        #expect(committed.syncedTrackKeys == refs(1...5))

        // 命中变少、没有新歌：只增不减，无需写入。
        let shrunk = SyncPlanner.plan(record: committed, matched: refs(2...3), mode: .append)
        #expect(shrunk.operation == .noChange)
        #expect(shrunk.impact.totalCount == 5)
    }

    @Test func replaceAddsAndRemoves() {
        let record = commit(SyncPlanner.plan(record: nil, matched: refs(1...3), mode: .replace))
        let next = SyncPlanner.plan(record: record, matched: refs(2...5), mode: .replace)
        #expect(next.operation == .replaceAll(tracks: refs(2...5)))
        #expect(next.added == [F.ref(4), F.ref(5)])
        #expect(next.removed == [F.ref(1)])
        #expect(next.impact == SyncImpact(addedCount: 2, removedCount: 1, totalCount: 4))
        #expect(commit(next).syncedTrackKeys == refs(2...5))

        // 命中为空：清空歌单也要经确认（removed 全部）。
        let emptied = SyncPlanner.plan(record: commit(next), matched: [TrackRef](), mode: .replace)
        #expect(emptied.operation == .replaceAll(tracks: []))
        #expect(emptied.impact == SyncImpact(addedCount: 0, removedCount: 4, totalCount: 0))
    }

    /// 从 append 切到 replace：即使快照相同，也要移除历次追加残留的不匹配歌曲。
    @Test func switchingModeIsNotSwallowedAsNoChange() {
        let first = commit(SyncPlanner.plan(record: nil, matched: refs(1...3), mode: .append))
        let second = commit(SyncPlanner.plan(record: first, matched: refs(2...4), mode: .append))
        #expect(second.syncedTrackKeys == refs(1...4))
        let toReplace = SyncPlanner.plan(record: second, matched: refs(2...4), mode: .replace)
        #expect(toReplace.operation == .replaceAll(tracks: refs(2...4)))
        #expect(toReplace.removed == [F.ref(1)])
        #expect(toReplace.added.isEmpty)
    }

    @Test func deduplicatesWithTrackRefMatch() throws {
        // 资料库里同一录音的两个条目（ISRC 相同）只写一次。
        let first = try #require(TrackRef(libraryId: "i.1", isrc: "USAB12600001"))
        let sameRecording = try #require(TrackRef(libraryId: "i.2", isrc: "USAB12600001"))
        let other = F.ref(3)
        let plan = SyncPlanner.plan(record: nil, matched: [first, sameRecording, other], mode: .replace)
        #expect(plan.operation == .replaceAll(tracks: [first, other]))

        // 已同步过的歌补全了 ISRC（ID 组合变了，preferredKey 也变了）：按 match 仍是同一首，不再追加。
        let synced = try #require(TrackRef(libraryId: "i.7", catalogId: "700"))
        let enriched = try #require(TrackRef(libraryId: "i.7", catalogId: "700", isrc: "USAB12600007"))
        let record = PlaylistSyncRecord(
            ruleID: ruleID, destinationPlaylistID: "p.1", syncMode: .append, snapshotHash: "stale",
            lastSyncAt: F.daysAgo(1), syncedTrackKeys: [synced]
        )
        let next = SyncPlanner.plan(record: record, matched: [enriched, other], mode: .append)
        #expect(next.operation == .append(tracks: [other]))
        #expect(next.resultingTrackKeys == [synced, other])
    }

    /// TrackRefIndex 与逐对 TrackRef.match 的结论一致（覆盖全部 ID 组合）。
    @Test func refIndexAgreesWithPairwiseMatch() {
        var all: [TrackRef] = []
        for isrc in [nil, "USAB12600001", "USAB12600002"] as [String?] {
            for catalog in [nil, "100", "200"] as [String?] {
                for library in [nil, "i.1", "i.2"] as [String?] {
                    if let ref = TrackRef(libraryId: library, catalogId: catalog, isrc: isrc) {
                        all.append(ref)
                    }
                }
            }
        }
        #expect(all.count == 26)
        var subsets = all.map { [$0] }
        for step in [2, 3, 5, 7] {
            subsets.append(stride(from: step / 2, to: all.count, by: step).map { all[$0] })
        }
        var mismatches = 0
        for subset in subsets {
            let index = TrackRefIndex(subset)
            for candidate in all {
                let expected = subset.contains { $0.match(candidate) == .same }
                if index.containsSame(as: candidate) != expected { mismatches += 1 }
            }
        }
        #expect(mismatches == 0)
    }

    // MARK: - E2E-09

    /// E2E-09：同一快照提交两次，第二次为 noChange；写入中途失败（记录未更新）后重试得到同样计划。
    @Test func e2e09DuplicateSubmitAndRetryAfterFailure() throws {
        let directory = F.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PlaylistSyncRecordStore(fileStore: JSONFileStore(directory: directory))
        func currentRecord() -> PlaylistSyncRecord? {
            store.record(ruleID: ruleID, destinationPlaylistID: "p.1")
        }

        // 首次同步成功并保存记录。
        let matched = refs(1...3)
        let first = SyncPlanner.plan(record: currentRecord(), matched: matched, mode: .append)
        #expect(first.requiresWrite)
        try store.save(commit(first, at: F.daysAgo(1)))

        // 同一快照再次提交：noChange，防重复提交。
        let duplicate = SyncPlanner.plan(record: currentRecord(), matched: matched.reversed(), mode: .append)
        #expect(duplicate.operation == .noChange)

        // 命中变化后写入中途失败：App 不保存记录。
        let changed = refs(1...5)
        let attempt = SyncPlanner.plan(record: currentRecord(), matched: changed, mode: .append)
        #expect(attempt.operation == .append(tracks: [F.ref(4), F.ref(5)]))
        #expect(currentRecord()?.syncedTrackKeys == matched)

        // 重试：得到完全相同的计划。
        let retry = SyncPlanner.plan(record: currentRecord(), matched: changed, mode: .append)
        #expect(retry == attempt)

        // 重试成功后保存记录；再提交同一快照为 noChange。
        try store.save(commit(retry, at: F.now))
        #expect(currentRecord()?.syncedTrackKeys == changed)
        #expect(currentRecord()?.lastSyncAt == F.now)
        #expect(SyncPlanner.plan(record: currentRecord(), matched: changed, mode: .append).operation == .noChange)
    }
}
