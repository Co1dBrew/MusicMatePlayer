import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 一台测试设备：本机规则与同步记录 store（自己的临时目录）、两个适配器、Mock 传输与协调器；与别的设备共用一个 `MockCloud`
/// 和时钟。规则在别的设备上删除时直接按规则清掉同步记录（App 里经 `SmartPlaylistSyncService.removeSyncRecords(forRule:)`）。
@MainActor
final class RuleSyncTestDevice {
    let fileStore: JSONFileStore
    let rules: SmartRuleStore
    let records: PlaylistSyncRecordStore
    let sleeper: SyncTestSleeper
    let transport: MockSyncTransport
    let coordinator: SyncCoordinator

    init(cloud: MockCloud, clock: SyncTestClock) {
        let fileStore = SyncTestDevice.temporaryStore()
        let rules = SmartRuleStore(fileStore: fileStore)
        let records = PlaylistSyncRecordStore(fileStore: fileStore)
        let sleeper = SyncTestSleeper()
        let transport = MockSyncTransport(cloud: cloud)
        let coordinator = SyncCoordinator(
            store: fileStore,
            transport: transport,
            log: AppLog(capacity: 50),
            now: { clock.tick() },
            pushDelay: .seconds(2),
            sleep: { await sleeper.sleep($0) }
        )
        coordinator.register(SmartRuleSyncAdapter(store: rules, removeSyncRecords: { ruleID in
            _ = try? records.removeAll(forRule: ruleID)
        }))
        coordinator.register(PlaylistSyncRecordSyncAdapter(store: records))
        self.fileStore = fileStore
        self.rules = rules
        self.records = records
        self.sleeper = sleeper
        self.transport = transport
        self.coordinator = coordinator
    }

    /// 元数据里一条记录的状态。
    func state<State: Decodable>(_ type: State.Type, for id: SyncRecordID) throws -> State? {
        try coordinator.metadata.payload(for: id).map { try SyncCoding.makeDecoder().decode(State.self, from: $0) }
    }
}

/// FR-SYNC-01 智能歌单规则与“同步到 Apple Music 的记录”：两台设备共用一个 `MockCloud`；修改时间来自共用的测试时钟，先做的早。
@MainActor
struct SmartRuleSyncTests {
    private typealias Device = RuleSyncTestDevice
    private typealias RuleState = SyncWholeValue<SmartRule>
    private typealias RecordState = SyncWholeValue<PlaylistSyncRecord>

    private let cloud = MockCloud()
    private let clock = SyncTestClock()

    private static func rule(_ title: String) -> SmartRule {
        SmartRule(title: title, predicates: [.playCount(.greaterThanOrEqual, 3)], createdAt: Date(timeIntervalSince1970: 1_790_000_000))
    }

    /// 同步记录（时间早于测试时钟）。
    private static func record(_ ruleID: UUID, _ playlistID: String, at seconds: TimeInterval) -> PlaylistSyncRecord {
        PlaylistSyncRecord(
            ruleID: ruleID,
            destinationPlaylistID: playlistID,
            syncMode: .append,
            snapshotHash: "hash-\(Int(seconds))",
            lastSyncAt: Date(timeIntervalSince1970: seconds),
            syncedTrackKeys: [TrackRef(libraryId: "i.1")!]
        )
    }

    /// 两台都已开启同步的设备。
    private func pair() async -> (Device, Device) {
        let a = Device(cloud: cloud, clock: clock)
        let b = Device(cloud: cloud, clock: clock)
        #expect(await a.coordinator.enable())
        #expect(await b.coordinator.enable())
        return (a, b)
    }

    @Test func ruleCreatedOnOneDeviceAppearsOnTheOther() async throws {
        let (a, b) = await pair()
        var rule = Self.rule("常听")
        rule.lastEvaluatedAt = Date(timeIntervalSince1970: 1_790_000_100)
        try a.rules.add(rule)
        await a.coordinator.pushNow()
        await b.coordinator.syncNow()

        let received = try #require(b.rules.rule(id: rule.id))
        #expect(received.title == "常听")
        #expect(received.predicates == rule.predicates)
        #expect(received.createdAt == rule.createdAt)
        // 求值时间不同步：B 上还没求值过。
        #expect(received.lastEvaluatedAt == nil)
        #expect(try cloud.state(RuleState.self, for: SmartRuleSyncAdapter.recordID(rule.id))?.value?.lastEvaluatedAt == nil)
    }

    @Test func offlineEditsOfTheSameRuleKeepTheLaterOne() async throws {
        let (a, b) = await pair()
        let rule = Self.rule("原来")
        try a.rules.add(rule)
        await a.coordinator.pushNow()
        await b.coordinator.syncNow()

        // 两台各自修改（都还没推送），B 后改。
        var onA = rule
        onA.title = "A 改的"
        try a.rules.update(onA)
        var onB = try #require(b.rules.rule(id: rule.id))
        onB.title = "B 改的"
        onB.predicates = [.playCount(.greaterThanOrEqual, 10)]
        try b.rules.update(onB)

        await a.coordinator.pushNow()
        await b.coordinator.syncNow()
        await a.coordinator.syncNow()

        #expect(a.rules.rule(id: rule.id)?.title == "B 改的")
        #expect(a.rules.rule(id: rule.id)?.predicates == onB.predicates)
        #expect(b.rules.rule(id: rule.id)?.title == "B 改的")
    }

    @Test func deletingOnOneDeviceRemovesTheRuleAndItsRecordsElsewhere() async throws {
        let (a, b) = await pair()
        let rule = Self.rule("要删的")
        try a.rules.add(rule)
        try a.records.save(Self.record(rule.id, "p.A1", at: 1_794_000_000))
        await a.coordinator.pushNow()
        await b.coordinator.syncNow()
        #expect(b.rules.rule(id: rule.id) != nil)
        #expect(b.records.records(forRule: rule.id).count == 1)

        // 照 App 删除规则的做法：删规则，再清它的同步记录。B 没动过这条规则。
        try a.rules.delete(id: rule.id)
        try a.records.removeAll(forRule: rule.id)
        await a.coordinator.pushNow()
        await b.coordinator.syncNow()

        #expect(b.rules.rule(id: rule.id) == nil)
        #expect(b.records.records(forRule: rule.id).isEmpty)
        #expect(try cloud.state(RuleState.self, for: SmartRuleSyncAdapter.recordID(rule.id))?.isDeleted == true)
    }

    @Test func evaluationTimeIsNotAnEdit() async throws {
        let (a, b) = await pair()
        let rule = Self.rule("常听")
        try a.rules.add(rule)
        await a.coordinator.pushNow()
        await b.coordinator.syncNow()
        let id = SmartRuleSyncAdapter.recordID(rule.id)
        let saves = cloud.saveCount
        let before = try a.state(RuleState.self, for: id)

        // 两台各自打开规则求值：只改了求值时间。
        var evaluated = rule
        evaluated.lastEvaluatedAt = Date(timeIntervalSince1970: 1_795_100_000)
        try a.rules.update(evaluated)
        var evaluatedOnB = try #require(b.rules.rule(id: rule.id))
        evaluatedOnB.lastEvaluatedAt = Date(timeIntervalSince1970: 1_795_200_000)
        try b.rules.update(evaluatedOnB)

        #expect(try a.state(RuleState.self, for: id) == before)
        #expect(a.transport.pendingRecordIDs.isEmpty)
        #expect(b.transport.pendingRecordIDs.isEmpty)
        await a.coordinator.pushNow()
        await b.coordinator.pushNow()
        #expect(cloud.saveCount == saves)

        // 真正的修改照常同步，写回时保留 B 自己的求值时间。
        var renamed = evaluated
        renamed.title = "常听（改）"
        try a.rules.update(renamed)
        await a.coordinator.pushNow()
        await b.coordinator.syncNow()
        let onB = try #require(b.rules.rule(id: rule.id))
        #expect(onB.title == "常听（改）")
        #expect(onB.lastEvaluatedAt == Date(timeIntervalSince1970: 1_795_200_000))
    }

    @Test func syncRecordReachesTheOtherDeviceWithoutEcho() async throws {
        let (a, b) = await pair()
        let rule = Self.rule("常听")
        try a.rules.add(rule)
        let record = Self.record(rule.id, "p.A1 歌单/1", at: 1_794_000_000)
        try a.records.save(record)
        await a.coordinator.pushNow()
        let saves = cloud.saveCount
        await b.coordinator.syncNow()

        #expect(b.records.record(ruleID: rule.id, destinationPlaylistID: record.destinationPlaylistID) == record)
        // 写回不回声：B 没有要推送的，云端没有新写入，B 的状态与云端一致。
        #expect(b.transport.pendingRecordIDs.isEmpty)
        await b.coordinator.pushNow()
        #expect(cloud.saveCount == saves)
        let recordID = PlaylistSyncRecordSyncAdapter.recordID(for: record)
        #expect(try b.state(RecordState.self, for: recordID) == cloud.state(RecordState.self, for: recordID))
        let ruleRecordID = SmartRuleSyncAdapter.recordID(rule.id)
        #expect(try b.state(RuleState.self, for: ruleRecordID) == cloud.state(RuleState.self, for: ruleRecordID))
    }

    @Test func laterSyncToTheSameTargetWins() async throws {
        let (a, b) = await pair()
        let rule = Self.rule("常听")
        try a.rules.add(rule)
        try a.records.save(Self.record(rule.id, "p.1", at: 1_794_000_000))
        await a.coordinator.pushNow()
        await b.coordinator.syncNow()

        // B 先在本机记下一次较晚的同步，A 后记下一次较早的：按 lastSyncAt，B 的胜出。
        try b.records.save(Self.record(rule.id, "p.1", at: 1_794_000_600))
        try a.records.save(Self.record(rule.id, "p.1", at: 1_794_000_300))
        await a.coordinator.pushNow()
        await b.coordinator.syncNow()
        await a.coordinator.syncNow()

        let expected = Date(timeIntervalSince1970: 1_794_000_600)
        #expect(a.records.record(ruleID: rule.id, destinationPlaylistID: "p.1")?.lastSyncAt == expected)
        #expect(b.records.record(ruleID: rule.id, destinationPlaylistID: "p.1")?.lastSyncAt == expected)
    }

    @Test func recordNamesAreCloudKitSafe() {
        let ruleID = UUID()
        let playlistIDs = ["p.ABC123", "p.A1 歌单/1", String(repeating: "长", count: 300)]
        let names = playlistIDs.map { PlaylistSyncRecordSyncAdapter.recordID(ruleID: ruleID, destinationPlaylistID: $0).name }
        for name in names {
            #expect(name.allSatisfy { $0.isASCII })
            #expect(name.utf8.count <= 255)
            #expect(PlaylistSyncRecordSyncAdapter.ruleID(of: SyncRecordID(type: .playlistSync, name: name)) == ruleID)
        }
        #expect(Set(names).count == names.count)
        #expect(names[0] == "playlistSync-\(ruleID.uuidString)-p.ABC123")
    }

    /// B 上没登记 A 的歌单（现有逻辑只写本机登记为本 App 创建的歌单），B 同步规则时新建自己的歌单；A 的记录两边都保留，
    /// 不会经同步删掉 A 的目标、让 A 下次再新建一个。
    @Test func otherDevicesTargetIsKeptWhenThisDeviceCreatesItsOwn() async throws {
        let (a, b) = await pair()
        let rule = Self.rule("常听")
        try a.rules.add(rule)
        let recordA = Self.record(rule.id, "p.fromA", at: 1_794_000_000)
        try a.records.save(recordA)
        await a.coordinator.pushNow()
        await b.coordinator.syncNow()

        let log = AppLog()
        let policy = SyncBranchPolicy(store: b.fileStore, log: log)
        let gateway = PlaylistWriteGateway(
            client: MockLibraryWriteClient(),
            playlists: AppCreatedPlaylistStore(fileStore: b.fileStore),
            branchPolicy: policy,
            log: log,
            isAuthorized: { true }
        )
        let service = SmartPlaylistSyncService(gateway: gateway, records: b.records, branchPolicy: policy, log: log)
        #expect(service.currentRecord(forRule: rule.id) == nil)

        let matched = [TrackRef(libraryId: "i.7")!]
        let preparation = SyncPreparation(
            id: UUID(),
            ruleID: rule.id,
            kind: .createPlaylist,
            mode: .append,
            isSaveAsNew: false,
            playlistName: rule.title,
            matched: matched,
            plan: SyncPlanner.plan(record: nil, matched: matched, mode: .append),
            unknownCount: 0,
            preparedAt: .now
        )
        let result = await service.execute(preparation)
        #expect(result.status == .succeeded)
        let created = try #require(result.playlistID)
        #expect(b.records.record(ruleID: rule.id, destinationPlaylistID: "p.fromA") == recordA)

        await b.coordinator.pushNow()
        await a.coordinator.syncNow()
        #expect(a.records.record(ruleID: rule.id, destinationPlaylistID: "p.fromA") == recordA)
        #expect(a.records.record(ruleID: rule.id, destinationPlaylistID: created) != nil)
    }
}
