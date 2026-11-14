#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 写前授权检查的开关（测试里随时改）。
@MainActor
final class AuthorizationFlag {
    var isAuthorized = true
}

/// 资料库写入测试的装配：临时目录的 JSONFileStore、假写入客户端、网关、同步服务。
/// 默认每批 2 首、不节流、退避 1 ms；规则"播放次数 ≥ 0"，`evaluate([1, 2])` 命中曲目 i.1、i.2。
@MainActor
final class LibraryWriteHarness {
    let store: JSONFileStore
    let auth: AuthorizationFlag
    let client: MockLibraryWriteClient
    let policy: SyncBranchPolicy
    let gateway: PlaylistWriteGateway
    let records: PlaylistSyncRecordStore
    let sync: SmartPlaylistSyncService
    let rule = SmartRule(
        title: "常听",
        predicates: [.playCount(.greaterThanOrEqual, 0)],
        createdAt: Date(timeIntervalSince1970: 1_700_000_000)
    )

    init(batchSize: Int = 2, minimumWriteInterval: Duration = .zero, maxAttempts: Int = 3) {
        let log = AppLog()
        let store = JSONFileStore(
            directory: URL.temporaryDirectory.appending(path: "LibraryWriteTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        )
        var configuration = PlaylistWriteGateway.Configuration()
        configuration.batchSize = batchSize
        configuration.minimumWriteInterval = minimumWriteInterval
        configuration.maxAttempts = maxAttempts
        configuration.initialBackoff = .milliseconds(1)
        let auth = AuthorizationFlag()
        let client = MockLibraryWriteClient()
        let policy = SyncBranchPolicy(store: store, log: log)
        let gateway = PlaylistWriteGateway(
            client: client,
            playlists: AppCreatedPlaylistStore(fileStore: store),
            branchPolicy: policy,
            log: log,
            configuration: configuration,
            isAuthorized: { auth.isAuthorized }
        )
        let records = PlaylistSyncRecordStore(fileStore: store)
        self.store = store
        self.auth = auth
        self.client = client
        self.policy = policy
        self.gateway = gateway
        self.records = records
        self.sync = SmartPlaylistSyncService(gateway: gateway, records: records, branchPolicy: policy, log: log)
    }

    static func track(_ number: Int) -> RuleTrack {
        RuleTrack(ref: TrackRef(libraryId: "i.\(number)")!, title: "歌曲 \(number)", artistName: "艺人", playCount: 1)
    }

    func refs(_ numbers: [Int]) -> [TrackRef] {
        numbers.map { Self.track($0).ref }
    }

    func evaluate(_ numbers: [Int]) -> RuleEvaluation {
        RuleEvaluator.evaluate(rule, tracks: numbers.map { Self.track($0) }, now: Date(timeIntervalSince1970: 1_800_000_000))
    }

    /// 让出主线程直到条件成立（最多 1000 次）。
    func waitUntil(_ condition: () -> Bool) async throws {
        var spins = 0
        while !condition(), spins < 1_000 {
            await Task.yield()
            spins += 1
        }
        try #require(condition())
    }

    static func capabilityReport(_ behavior: PlaylistEditItemsBehavior) -> PlaylistCapabilityReport {
        PlaylistCapabilityReport(
            date: Date(timeIntervalSince1970: 1_700_000_000),
            context: "test",
            playlistName: nil,
            results: [],
            editItemsBehavior: behavior,
            recommendation: behavior == .replaces ? .branchA : .branchB,
            failureReason: nil
        )
    }
}

@MainActor
@Suite("规则歌单同步")
struct SmartPlaylistSyncServiceTests {
    @Test("首次同步：新建歌单、登记为本 App 创建并保存记录")
    func firstSyncCreatesPlaylistAndRecord() async throws {
        let h = LibraryWriteHarness()
        let evaluation = h.evaluate([1, 2, 3, 4, 5])
        let preparation = h.sync.prepare(rule: h.rule, evaluation: evaluation)
        #expect(preparation.kind == .createPlaylist)
        #expect(preparation.mode == .append)
        #expect(preparation.requiresWrite)
        #expect(preparation.impact == SyncImpact(addedCount: 5, removedCount: 0, totalCount: 5))

        let result = await h.sync.execute(preparation)
        #expect(result.status == .succeeded)
        #expect(result.batches.count == 3)
        #expect(result.writtenCount == 5)
        let playlistID = try #require(result.playlistID)
        #expect(h.client.tracks(inPlaylist: playlistID) == h.refs([1, 2, 3, 4, 5]))
        #expect(h.client.name(ofPlaylist: playlistID) == "常听")

        let created = try #require(h.gateway.appCreatedPlaylists().first)
        #expect(created.id == playlistID)
        #expect(created.name == "常听")
        #expect(created.sourceRuleID == h.rule.id)

        let record = try #require(h.records.record(ruleID: h.rule.id, destinationPlaylistID: playlistID))
        #expect(record.syncMode == .append)
        #expect(record.snapshotHash == SnapshotHasher.hash(of: evaluation.matchedRefs))
        #expect(record.syncedTrackKeys == evaluation.matchedRefs)
        #expect(h.sync.destinationPlaylist(forRule: h.rule.id)?.id == playlistID)
    }

    @Test("E2E-09：同一快照再同步 → 已是最新，不写入；重复提交旧准备也不会再建歌单")
    func sameSnapshotIsUpToDate() async throws {
        let h = LibraryWriteHarness()
        let evaluation = h.evaluate([1, 2, 3, 4, 5])
        let first = h.sync.prepare(rule: h.rule, evaluation: evaluation)
        let created = await h.sync.execute(first)
        let playlistID = try #require(created.playlistID)
        let writes = h.client.calls.count

        let again = h.sync.prepare(rule: h.rule, evaluation: evaluation)
        #expect(again.kind == .upToDate(playlistID: playlistID))
        #expect(!again.requiresWrite)
        #expect(await h.sync.execute(again).status == .upToDate)
        #expect(await h.sync.execute(first).status == .upToDate)
        #expect(h.client.calls.count == writes)
        #expect(h.client.playlistCount == 1)
    }

    @Test("第 2 批失败：只提交第 1 批，失败明细可追踪；重试后补齐且无重复")
    func secondBatchFailureThenRetry() async throws {
        let h = LibraryWriteHarness()
        let evaluation = h.evaluate([1, 2, 3, 4, 5])
        h.client.failWrites(after: 1, with: .unknown("test"))

        let failed = await h.sync.execute(h.sync.prepare(rule: h.rule, evaluation: evaluation))
        #expect(failed.status == .failed)
        #expect(failed.failure == .write(.unknown("test")))
        #expect(failed.batches.map(\.status) == [.succeeded, .failed(.unknown("test")), .notAttempted])
        #expect(failed.failedBatchIndex == 1)
        #expect(failed.writtenCount == 2)
        #expect(failed.pendingCount == 3)
        #expect(failed.canRetry)
        let playlistID = try #require(failed.playlistID)
        let partial = try #require(h.records.record(ruleID: h.rule.id, destinationPlaylistID: playlistID))
        #expect(partial.syncedTrackKeys == h.refs([1, 2]))
        #expect(partial.snapshotHash != SnapshotHasher.hash(of: evaluation.matchedRefs))

        let retry = h.sync.prepare(rule: h.rule, evaluation: evaluation)
        #expect(retry.kind == .updatePlaylist(id: playlistID))
        #expect(retry.impact.addedCount == 3)
        #expect(await h.sync.execute(retry).status == .succeeded)
        #expect(h.client.tracks(inPlaylist: playlistID) == h.refs([1, 2, 3, 4, 5]))
        #expect(h.client.playlistCount == 1)
        #expect(h.sync.prepare(rule: h.rule, evaluation: evaluation).kind == .upToDate(playlistID: playlistID))
    }

    @Test("分支 A（能力报告为替换语义）：同步后与规则一致")
    func branchAReplacesContents() async throws {
        let h = LibraryWriteHarness()
        try h.store.save(LibraryWriteHarness.capabilityReport(.replaces), forKey: .playlistCapabilityReport)
        let first = await h.sync.execute(h.sync.prepare(rule: h.rule, evaluation: h.evaluate([1, 2, 3])))
        #expect(first.mode == .replace)
        let playlistID = try #require(first.playlistID)

        let update = h.sync.prepare(rule: h.rule, evaluation: h.evaluate([2, 3, 4]))
        #expect(update.kind == .updatePlaylist(id: playlistID))
        #expect(update.impact == SyncImpact(addedCount: 1, removedCount: 1, totalCount: 3))
        #expect(await h.sync.execute(update).status == .succeeded)
        #expect(h.client.tracks(inPlaylist: playlistID) == h.refs([2, 3, 4]))
        #expect(h.client.calls.contains { $0.kind == .replace })
        let record = try #require(h.sync.currentRecord(forRule: h.rule.id))
        #expect(record.syncMode == .replace)
        #expect(record.syncedTrackKeys == h.refs([2, 3, 4]))
    }

    @Test("分支 B：只追加新命中；另存为新歌单得到干净快照并成为同步目标")
    func branchBAppendsAndSavesAsNew() async throws {
        let h = LibraryWriteHarness()
        let first = await h.sync.execute(h.sync.prepare(rule: h.rule, evaluation: h.evaluate([1, 2, 3])))
        let original = try #require(first.playlistID)
        let current = h.evaluate([2, 3, 4])

        let update = h.sync.prepare(rule: h.rule, evaluation: current)
        #expect(update.impact == SyncImpact(addedCount: 1, removedCount: 0, totalCount: 4))
        #expect(await h.sync.execute(update).status == .succeeded)
        #expect(h.client.tracks(inPlaylist: original) == h.refs([1, 2, 3, 4]))
        #expect(!h.client.calls.contains { $0.kind == .replace })

        let saveAsNew = h.sync.saveAsNewPlaylist(rule: h.rule, evaluation: current)
        #expect(saveAsNew.kind == .createPlaylist)
        #expect(saveAsNew.isSaveAsNew)
        #expect(saveAsNew.playlistName.hasPrefix("常听"))
        let saved = await h.sync.execute(saveAsNew)
        #expect(saved.status == .succeeded)
        let fresh = try #require(saved.playlistID)
        #expect(fresh != original)
        #expect(h.client.tracks(inPlaylist: fresh) == h.refs([2, 3, 4]))
        #expect(h.client.tracks(inPlaylist: original) == h.refs([1, 2, 3, 4]))
        #expect(h.sync.currentRecord(forRule: h.rule.id)?.destinationPlaylistID == fresh)
        #expect(h.records.records(forRule: h.rule.id).count == 1)
        #expect(h.gateway.appCreatedPlaylists().count == 2)
        #expect(h.sync.prepare(rule: h.rule, evaluation: current).kind == .upToDate(playlistID: fresh))

        let replace = await h.gateway.replaceAll(h.refs([1]), in: fresh)
        #expect(replace.failure == .replaceUnavailable)
        #expect(h.client.tracks(inPlaylist: fresh) == h.refs([2, 3, 4]))
    }

    @Test("权限受限：不写入，规则与已有记录不变")
    func permissionDeniedKeepsRuleAndRecord() async throws {
        let h = LibraryWriteHarness()
        let ruleStore = SmartRuleStore(fileStore: h.store)
        try ruleStore.add(h.rule)
        let first = await h.sync.execute(h.sync.prepare(rule: h.rule, evaluation: h.evaluate([1, 2])))
        let playlistID = try #require(first.playlistID)
        let recordsBefore = h.records.all()
        let rulesBefore = ruleStore.all()
        let writes = h.client.calls.count

        h.auth.isAuthorized = false
        let denied = await h.sync.execute(h.sync.prepare(rule: h.rule, evaluation: h.evaluate([1, 2, 3])))
        #expect(denied.status == .failed)
        #expect(denied.failure == .write(.notAuthorized))
        #expect(!denied.canRetry)
        #expect(h.client.calls.count == writes)

        // 系统拒绝写入（客户端报权限错误）：不重试。
        h.auth.isAuthorized = true
        h.client.deniesPermission = true
        let rejected = await h.sync.execute(h.sync.prepare(rule: h.rule, evaluation: h.evaluate([1, 2, 3])))
        #expect(rejected.failure == .write(.notAuthorized))
        #expect(rejected.batches.first?.attempts == 1)

        #expect(h.records.all() == recordsBefore)
        #expect(ruleStore.all() == rulesBefore)
        #expect(h.client.tracks(inPlaylist: playlistID) == h.refs([1, 2]))
    }

    @Test("歌单被用户删除：明确错误、清掉记录，再同步重新创建")
    func deletedPlaylistCanBeRecreated() async throws {
        let h = LibraryWriteHarness()
        let first = await h.sync.execute(h.sync.prepare(rule: h.rule, evaluation: h.evaluate([1, 2])))
        let original = try #require(first.playlistID)
        h.client.deletePlaylist(id: original)
        let current = h.evaluate([1, 2, 3])

        let failed = await h.sync.execute(h.sync.prepare(rule: h.rule, evaluation: current))
        #expect(failed.status == .failed)
        #expect(failed.failure == .write(.playlistNotFound))
        #expect(failed.canRetry)
        #expect(h.records.records(forRule: h.rule.id).isEmpty)
        #expect(!h.gateway.isAppCreated(original))

        let recreate = h.sync.prepare(rule: h.rule, evaluation: current)
        #expect(recreate.kind == .createPlaylist)
        let result = await h.sync.execute(recreate)
        let fresh = try #require(result.playlistID)
        #expect(fresh != original)
        #expect(h.client.tracks(inPlaylist: fresh) == h.refs([1, 2, 3]))
    }

    @Test("同一规则执行中再次调用被拒绝")
    func duplicateExecuteWhileRunningIsRejected() async throws {
        let h = LibraryWriteHarness()
        let preparation = h.sync.prepare(rule: h.rule, evaluation: h.evaluate([1, 2, 3]))
        h.client.holdsWrites = true
        let running = Task { await h.sync.execute(preparation) }
        try await h.waitUntil { h.client.heldWriteCount > 0 }
        #expect(h.sync.isSyncing(ruleID: h.rule.id))

        let second = await h.sync.execute(preparation)
        #expect(second.status == .rejected)
        #expect(second.failure == .alreadyInProgress)

        h.client.releaseHeldWrites()
        #expect(await running.value.status == .succeeded)
        #expect(h.client.playlistCount == 1)
        #expect(!h.sync.isSyncing(ruleID: h.rule.id))
    }

    @Test("规则没有命中或需要修改时不写入；删除规则时清理同步记录")
    func nothingMatchedAndRuleRemoval() async throws {
        let h = LibraryWriteHarness()
        let empty = h.sync.prepare(rule: h.rule, evaluation: h.evaluate([]))
        #expect(empty.kind == .nothingMatched)
        #expect(await h.sync.execute(empty).failure == .nothingToSync)
        let noConditions = SmartRule(title: "全部", predicates: [])
        let blocked = h.sync.prepare(rule: noConditions, evaluation: RuleEvaluator.evaluate(noConditions, tracks: [], now: .now))
        #expect(blocked.kind == .ruleNeedsChanges)
        #expect(h.client.calls.isEmpty)

        let result = await h.sync.execute(h.sync.prepare(rule: h.rule, evaluation: h.evaluate([1])))
        let playlistID = try #require(result.playlistID)
        #expect(h.sync.removeSyncRecords(forRule: h.rule.id) == 1)
        #expect(h.records.records(forRule: h.rule.id).isEmpty)
        #expect(h.gateway.isAppCreated(playlistID))
    }
}
#endif
