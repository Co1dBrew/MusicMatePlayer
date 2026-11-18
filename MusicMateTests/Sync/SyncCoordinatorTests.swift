import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// FR-SYNC-01 协调器：两台设备（两个协调器共用一个 `MockCloud`），测试里的设置 / 规则适配器。
@MainActor
struct SyncCoordinatorTests {
    private typealias Rule = SyncWholeValue<String>

    private func rule(_ ruleID: String) -> SyncRecordID {
        SyncTestRuleAdapter.recordID(ruleID)
    }

    private func expectSynced(_ device: SyncTestDevice, sourceLocation: SourceLocation = #_sourceLocation) {
        if case .synced = device.coordinator.status { return }
        Issue.record("status is \(device.coordinator.status)", sourceLocation: sourceLocation)
    }

    @Test("两台设备离线各自修改，联网后一致；新设备的默认设置不盖过别处改过的")
    func offlineEditsOnTwoDevicesConverge() async throws {
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = SyncTestDevice(cloud: cloud, clock: clock, settings: ["theme": "light", "volume": "7"], rules: ["r0": "rock", "r1": "jazz"])
        let b = SyncTestDevice(cloud: cloud, clock: clock, settings: ["theme": "light"])
        #expect(await a.coordinator.enable())
        a.settings.set("dark", for: "theme")
        await a.coordinator.pushNow()
        #expect(await b.coordinator.enable())
        #expect(b.settings.values == ["theme": "dark", "volume": "7"])
        #expect(b.rules.rules == ["r0": "rock", "r1": "jazz"])

        a.transport.isOffline = true
        b.transport.isOffline = true
        a.settings.set("loud", for: "eq")
        a.rules.set("blues", for: "r2")
        a.rules.remove("r1")
        b.settings.set("8", for: "volume")
        b.rules.set("metal", for: "r0")
        b.rules.set("pop", for: "r3")
        await a.coordinator.pushNow()
        #expect(a.coordinator.status == .unavailable(.network))
        #expect(try cloud.state(Rule.self, for: rule("r2")) == nil)

        a.transport.isOffline = false
        b.transport.isOffline = false
        await a.coordinator.syncNow()
        await b.coordinator.syncNow()
        await a.coordinator.syncNow()

        let settings = ["theme": "dark", "volume": "8", "eq": "loud"]
        let rules = ["r0": "metal", "r2": "blues", "r3": "pop"]
        #expect(a.settings.values == settings)
        #expect(b.settings.values == settings)
        #expect(a.rules.rules == rules)
        #expect(b.rules.rules == rules)
        #expect(try cloud.state(Rule.self, for: rule("r1"))?.isDeleted == true)
        expectSynced(a)
        expectSynced(b)
    }

    @Test("以云端为准的记录：后开启的设备原样采用云端的值，与设备标识的大小无关；一般的记录照旧合并", arguments: [false, true])
    func cloudFirstRecordIsAdoptedOnFirstEnable(reversedOrigins: Bool) async throws {
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = SyncTestDevice(
            cloud: cloud, clock: clock, settings: ["theme": "dark", "volume": "7"], rules: ["r0": "rock"],
            settingsPrefersCloud: true, origin: reversedOrigins ? "device-z" : "device-a"
        )
        let b = SyncTestDevice(
            cloud: cloud, clock: clock, settings: ["theme": "light", "volume": "3"], rules: ["r1": "jazz"],
            settingsPrefersCloud: true, origin: reversedOrigins ? "device-a" : "device-z"
        )
        #expect(await a.coordinator.enable())
        #expect(await b.coordinator.enable())
        await a.coordinator.syncNow()

        let settings = ["theme": "dark", "volume": "7"]
        #expect(a.settings.values == settings)
        #expect(b.settings.values == settings)
        #expect(try cloud.state(SyncSettingsState.self, for: SyncTestSettingsAdapter.recordID)?["volume"] == .string("7"))
        #expect(a.rules.rules == ["r0": "rock", "r1": "jazz"])
        #expect(b.rules.rules == ["r0": "rock", "r1": "jazz"])
        #expect(b.transport.pendingRecordIDs.isEmpty)
        expectSynced(a)
        expectSynced(b)
    }

    @Test("以云端为准的记录：离线开启时不建初始状态、不跟踪改动；之后拉取成功、云端没有时用本机当时的值")
    func cloudFirstRecordWaitsForFirstFetch() async throws {
        let cloud = MockCloud()
        let device = SyncTestDevice(cloud: cloud, clock: SyncTestClock(), settings: ["theme": "light"], rules: ["r0": "rock"], settingsPrefersCloud: true)
        device.transport.isOffline = true
        #expect(await device.coordinator.enable())
        #expect(device.coordinator.status == .unavailable(.network))
        #expect(try device.metadataState(SyncSettingsState.self, for: SyncTestSettingsAdapter.recordID) == nil)
        #expect(try device.metadataState(Rule.self, for: rule("r0"))?.value == "rock")
        device.settings.set("dark", for: "theme")
        #expect(try device.metadataState(SyncSettingsState.self, for: SyncTestSettingsAdapter.recordID) == nil)
        #expect(!device.transport.pendingRecordIDs.contains(SyncTestSettingsAdapter.recordID))

        device.transport.isOffline = false
        await device.coordinator.syncNow()
        #expect(try cloud.state(SyncSettingsState.self, for: SyncTestSettingsAdapter.recordID)?["theme"] == .string("dark"))
        #expect(try cloud.state(Rule.self, for: rule("r0"))?.value == "rock")
        #expect(device.transport.pendingRecordIDs.isEmpty)
        expectSynced(device)
    }

    @Test("本机改动进待发送，去抖后合成一次推送；值没变的写入不算改动")
    func localChangesAreQueuedAndDebounced() async throws {
        let cloud = MockCloud()
        let device = SyncTestDevice(cloud: cloud, clock: SyncTestClock(), rules: ["r0": "rock"])
        #expect(await device.coordinator.enable())
        let sends = device.transport.sendCount

        device.rules.set("jazz", for: "r1")
        device.rules.set("blues", for: "r2")
        device.rules.set("rock", for: "r0")
        #expect(device.transport.pendingRecordIDs == [rule("r1"), rule("r2")])
        let push = try #require(device.coordinator.scheduledSync)
        for _ in 0..<5 {
            await Task.yield()
        }
        #expect(device.transport.sendCount == sends)
        #expect(cloud.payload(for: rule("r1")) == nil)

        device.sleeper.release()
        await push.value
        #expect(device.transport.sendCount == sends + 1)
        #expect(device.transport.pendingRecordIDs.isEmpty)
        #expect(try cloud.state(Rule.self, for: rule("r1"))?.value == "jazz")
        #expect(try cloud.state(Rule.self, for: rule("r2"))?.value == "blues")
        #expect(device.coordinator.scheduledSync == nil)
        expectSynced(device)
    }

    @Test("写回远端记录会触发 store 通知，但不产生回声推送")
    func applyingRemoteRecordsDoesNotEcho() async throws {
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = SyncTestDevice(cloud: cloud, clock: clock, settings: ["theme": "dark"], rules: ["r0": "rock"])
        let b = SyncTestDevice(cloud: cloud, clock: clock)
        #expect(await a.coordinator.enable())
        #expect(await b.coordinator.enable())
        #expect(b.settings.values == ["theme": "dark"])
        #expect(b.rules.rules == ["r0": "rock"])

        a.rules.set("jazz", for: "r1")
        a.rules.remove("r0")
        a.settings.set("light", for: "theme")
        await a.coordinator.pushNow()
        await b.coordinator.syncNow()

        #expect(b.rules.rules == ["r1": "jazz"])
        #expect(b.settings.values == ["theme": "light"])
        #expect(b.rules.writeCount == 3)
        #expect(b.transport.sendCount == 0)
        #expect(b.transport.pendingRecordIDs.isEmpty)
        #expect(b.coordinator.scheduledSync == nil)
        expectSynced(b)
    }

    @Test("服务器上已有更新的版本：合并、写回后重推")
    func conflictIsMergedAndPushedAgain() async throws {
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = SyncTestDevice(cloud: cloud, clock: clock, settings: ["theme": "dark"])
        let b = SyncTestDevice(cloud: cloud, clock: clock)
        #expect(await a.coordinator.enable())
        #expect(await b.coordinator.enable())

        a.settings.set("light", for: "theme")
        await a.coordinator.pushNow()
        b.settings.set("8", for: "volume")
        await b.coordinator.pushNow()

        #expect(b.transport.conflictCount == 1)
        #expect(b.settings.values == ["theme": "light", "volume": "8"])
        let merged = try #require(try cloud.state(SyncSettingsState.self, for: SyncTestSettingsAdapter.recordID))
        #expect(merged["theme"] == .string("light"))
        #expect(merged["volume"] == .string("8"))
        #expect(b.transport.pendingRecordIDs.isEmpty)
        expectSynced(b)

        await a.coordinator.syncNow()
        #expect(a.settings.values == ["theme": "light", "volume": "8"])
    }

    @Test("关闭同步：本机数据保留、仍跟踪改动但不推送；再开启时删掉的不会从云端回来")
    func disablingKeepsDataAndTracksChanges() async throws {
        let cloud = MockCloud()
        let device = SyncTestDevice(cloud: cloud, clock: SyncTestClock(), rules: ["r0": "rock", "r1": "jazz"])
        #expect(await device.coordinator.enable())
        let sends = device.transport.sendCount

        device.coordinator.disable()
        #expect(!device.coordinator.isEnabled)
        #expect(device.coordinator.status == .off)
        #expect(!device.transport.isStarted)
        #expect(device.rules.rules == ["r0": "rock", "r1": "jazz"])

        device.rules.remove("r0")
        #expect(try device.metadataState(Rule.self, for: rule("r0"))?.isDeleted == true)
        #expect(device.transport.pendingRecordIDs.isEmpty)
        #expect(device.coordinator.scheduledSync == nil)
        #expect(device.transport.sendCount == sends)
        #expect(try cloud.state(Rule.self, for: rule("r0"))?.value == "rock")

        #expect(await device.coordinator.enable())
        #expect(device.rules.rules == ["r1": "jazz"])
        #expect(try cloud.state(Rule.self, for: rule("r0"))?.isDeleted == true)
        expectSynced(device)
    }

    @Test("删除 iCloud 中的数据：清空云端与元数据并关闭；另一台设备随之关闭，本机数据都保留")
    func deletingCloudData() async throws {
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = SyncTestDevice(cloud: cloud, clock: clock, settings: ["theme": "dark"], rules: ["r0": "rock"])
        let b = SyncTestDevice(cloud: cloud, clock: clock)
        #expect(await a.coordinator.enable())
        #expect(await b.coordinator.enable())
        #expect(cloud.records.count == 2)

        try await a.coordinator.deleteCloudData()
        #expect(cloud.records.isEmpty)
        #expect(a.coordinator.metadata.isEmpty)
        #expect(!a.coordinator.isEnabled)
        #expect(a.coordinator.status == .off)
        #expect(a.coordinator.lastSyncedAt == nil)
        #expect(a.rules.rules == ["r0": "rock"])
        #expect(a.settings.values == ["theme": "dark"])

        a.rules.set("jazz", for: "r1")
        #expect(a.coordinator.metadata.isEmpty)

        await b.coordinator.syncNow()
        #expect(!b.coordinator.isEnabled)
        #expect(b.coordinator.status == .off)
        #expect(b.coordinator.metadata.isEmpty)
        #expect(b.rules.rules == ["r0": "rock"])
        #expect(cloud.records.isEmpty)

        #expect(await a.coordinator.enable())
        #expect(cloud.records.count == 3)
        #expect(try cloud.state(Rule.self, for: rule("r1"))?.value == "jazz")
    }

    @Test("删除云端数据失败（离线）：什么也不改，抛出原因")
    func deletingCloudDataOffline() async throws {
        let cloud = MockCloud()
        let device = SyncTestDevice(cloud: cloud, clock: SyncTestClock(), rules: ["r0": "rock"])
        #expect(await device.coordinator.enable())
        device.transport.isOffline = true
        await #expect(throws: SyncTransportError.unavailable(.network)) {
            try await device.coordinator.deleteCloudData()
        }
        #expect(device.coordinator.isEnabled)
        #expect(!device.coordinator.metadata.isEmpty)
        #expect(cloud.records.count == 2)
    }

    @Test("未登录 iCloud、空间不足、离线、中途退出登录或受限：状态给出原因")
    func unavailableReasons() async throws {
        let cloud = MockCloud()
        let device = SyncTestDevice(cloud: cloud, clock: SyncTestClock(), rules: ["r0": "rock"])

        device.transport.accountStatus = .unavailable(.noAccount)
        #expect(await device.coordinator.enable() == false)
        #expect(!device.coordinator.isEnabled)
        #expect(device.coordinator.status == .unavailable(.noAccount))
        #expect(!device.transport.isStarted)
        #expect(device.coordinator.metadata.isEmpty)
        #expect(cloud.records.isEmpty)

        device.transport.accountStatus = .available
        cloud.isQuotaExceeded = true
        #expect(await device.coordinator.enable())
        #expect(device.coordinator.isEnabled)
        #expect(device.coordinator.status == .unavailable(.quotaExceeded))
        #expect(cloud.records.isEmpty)
        #expect(device.transport.pendingRecordIDs.count == 2)

        cloud.isQuotaExceeded = false
        await device.coordinator.syncNow()
        expectSynced(device)
        #expect(cloud.records.count == 2)

        device.transport.isOffline = true
        await device.coordinator.syncNow()
        #expect(device.coordinator.status == .unavailable(.network))
        device.transport.isOffline = false

        device.transport.accountStatus = .unavailable(.noAccount)
        #expect(device.coordinator.status == .unavailable(.noAccount))
        #expect(device.coordinator.isEnabled)
        device.transport.accountStatus = .unavailable(.restricted)
        #expect(device.coordinator.status == .unavailable(.restricted))
    }

    @Test("只查账户不开启：关着时给出原因或回到关闭，不开始传输；开着时什么也不做")
    func refreshAvailabilityOnlyChecks() async {
        let cloud = MockCloud()
        let device = SyncTestDevice(cloud: cloud, clock: SyncTestClock(), rules: ["r0": "rock"])
        device.transport.accountStatus = .unavailable(.noAccount)
        await device.coordinator.refreshAvailability()
        #expect(device.coordinator.status == .unavailable(.noAccount))
        #expect(!device.coordinator.isEnabled)
        #expect(!device.transport.isStarted)
        #expect(device.coordinator.metadata.isEmpty)
        #expect(device.transport.fetchCount == 0)

        device.transport.accountStatus = .unavailable(.restricted)
        await device.coordinator.refreshAvailability()
        #expect(device.coordinator.status == .unavailable(.restricted))

        device.transport.accountStatus = .available
        await device.coordinator.refreshAvailability()
        #expect(device.coordinator.status == .off)
        #expect(!device.transport.isStarted)
        #expect(cloud.records.isEmpty)

        #expect(await device.coordinator.enable())
        expectSynced(device)
        let fetches = device.transport.fetchCount
        await device.coordinator.refreshAvailability()
        expectSynced(device)
        #expect(device.coordinator.isEnabled)
        #expect(device.transport.fetchCount == fetches)
    }

    @Test("设备标识只在第一次生成，之后沿用；本机同步设置不随备份")
    func originIsGeneratedOnce() throws {
        let fileStore = SyncTestDevice.temporaryStore()
        let first = SyncCoordinator(store: fileStore, transport: MockSyncTransport(), log: AppLog(capacity: 10))
        let second = SyncCoordinator(store: fileStore, transport: MockSyncTransport(), log: AppLog(capacity: 10))
        let other = SyncCoordinator(store: SyncTestDevice.temporaryStore(), transport: MockSyncTransport(), log: AppLog(capacity: 10))
        #expect(!first.origin.isEmpty)
        #expect(second.origin == first.origin)
        #expect(other.origin != first.origin)
        #expect(!first.isEnabled)
        #expect(first.status == .off)

        let url = fileStore.directory.appending(path: "syncLocalState.json", directoryHint: .notDirectory)
        #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test("开关与元数据持久化：重建协调器后接着用，删除仍能同步出去")
    func continuesAfterRelaunch() async throws {
        let cloud = MockCloud()
        let device = SyncTestDevice(cloud: cloud, clock: SyncTestClock(), rules: ["r0": "rock", "r1": "jazz"])
        #expect(await device.coordinator.enable())
        let origin = device.coordinator.origin

        device.relaunch()
        #expect(device.coordinator.isEnabled)
        #expect(device.coordinator.origin == origin)
        #expect(device.coordinator.lastSyncedAt != nil)
        #expect(device.coordinator.metadata.allIDs == [SyncTestSettingsAdapter.recordID, rule("r0"), rule("r1")])

        await device.coordinator.resume()
        #expect(device.transport.isStarted)
        #expect(device.transport.sendCount == 0)
        expectSynced(device)

        device.rules.remove("r1")
        await device.coordinator.pushNow()
        let removed = try #require(try cloud.state(Rule.self, for: rule("r1")))
        #expect(removed.isDeleted)
        #expect(removed.origin == origin)
        #expect(device.transport.conflictCount == 0)
        #expect(device.rules.rules == ["r0": "rock"])
    }
}
