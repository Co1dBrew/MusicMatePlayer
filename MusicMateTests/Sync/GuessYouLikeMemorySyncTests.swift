import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 一台只装了记忆适配器的测试设备（临时目录里真实的 `GuessYouLikeMemoryStore`），与别的设备共用一个 `MockCloud`。
@MainActor
private final class MemorySyncDevice {
    let fileStore: JSONFileStore
    let log: AppLog
    let transport: MockSyncTransport
    let coordinator: SyncCoordinator

    init(cloud: MockCloud, clock: SyncTestClock, origin: String) {
        let fileStore = SyncTestDevice.temporaryStore()
        try? fileStore.save(SyncLocalState(origin: origin, isEnabled: false), forKey: .syncLocalState, excludedFromBackup: true)
        let log = AppLog(capacity: 50)
        let sleeper = SyncTestSleeper()
        transport = MockSyncTransport(cloud: cloud)
        coordinator = SyncCoordinator(
            store: fileStore,
            transport: transport,
            log: log,
            now: { clock.tick() },
            pushDelay: .seconds(2),
            sleep: { await sleeper.sleep($0) }
        )
        coordinator.register(GuessYouLikeMemorySyncAdapter(store: fileStore, log: log))
        self.fileStore = fileStore
        self.log = log
    }

    func memory(_ scope: GuessYouLikeMemoryStore.Scope = .guessYouLike) -> GuessYouLikeMemoryStore {
        GuessYouLikeMemoryStore(store: fileStore, log: log, scope: scope)
    }
}

/// FR-SYNC-01 “猜你喜欢”的跨会话记忆：每个作用域一条记录，整条以最后写入为准；清除写墓碑，之后的写入复活。
@MainActor
struct GuessYouLikeMemorySyncTests {
    private typealias Adapter = GuessYouLikeMemorySyncAdapter

    private func memory(_ ids: String...) -> PersonalStreamMemory {
        PersonalStreamMemory().recording(ids.compactMap { TrackRef(catalogId: $0) })
    }

    private func enabledPair() async -> (cloud: MockCloud, a: MemorySyncDevice, b: MemorySyncDevice) {
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = MemorySyncDevice(cloud: cloud, clock: clock, origin: "device-a")
        let b = MemorySyncDevice(cloud: cloud, clock: clock, origin: "device-b")
        _ = await a.coordinator.enable()
        _ = await b.coordinator.enable()
        return (cloud, a, b)
    }

    private func sync(_ from: MemorySyncDevice, to other: MemorySyncDevice) async {
        await from.coordinator.syncNow()
        await other.coordinator.syncNow()
    }

    private func cloudState(_ cloud: MockCloud, _ scope: GuessYouLikeMemoryStore.Scope = .guessYouLike) throws -> Adapter.State? {
        try cloud.state(Adapter.State.self, for: Adapter.recordID(scope))
    }

    @Test("记录名：每个作用域一条")
    func recordNames() {
        #expect(Adapter.recordID(.guessYouLike) == SyncRecordID(type: .memory, name: "memory-guessYouLike"))
        #expect(Adapter.recordID(.scene(.rainy)).name == "memory-scene-" + WeatherScene.rainy.rawValue)
        for scope in GuessYouLikeMemoryStore.Scope.all {
            #expect(Adapter.scope(of: Adapter.recordID(scope)) == scope)
        }
    }

    @Test("A 的记忆（猜你喜欢与情境各一份）传到 B；写回不回声")
    func memoryReachesOtherDevice() async throws {
        let (cloud, a, b) = await enabledPair()
        a.memory().save(memory("1", "2"))
        a.memory(.scene(.rainy)).save(memory("3"))
        await sync(a, to: b)

        #expect(b.memory().load() == memory("1", "2"))
        #expect(b.memory(.scene(.rainy)).load() == memory("3"))
        #expect(!b.memory(.scene(.snowy)).isStored)
        #expect(try cloudState(cloud)?.value == memory("1", "2"))
        #expect(b.transport.pendingRecordIDs.isEmpty)
        await b.coordinator.syncNow()
        #expect(b.transport.pendingRecordIDs.isEmpty)
        #expect(try cloudState(cloud)?.origin == "device-a")
    }

    @Test("A 清除 → B 的记忆删除；B 之后的新会话写入复活，并传回 A")
    func discardThenRevive() async throws {
        let (cloud, a, b) = await enabledPair()
        a.memory().save(memory("1"))
        a.memory(.scene(.rainy)).save(memory("2"))
        await sync(a, to: b)
        #expect(b.memory().isStored)

        GuessYouLikeMemoryStore.discard(in: a.fileStore, log: a.log)
        await sync(a, to: b)
        #expect(!b.memory().isStored)
        #expect(!b.memory(.scene(.rainy)).isStored)
        #expect(try cloudState(cloud)?.isDeleted == true)
        #expect(b.transport.pendingRecordIDs.isEmpty)

        b.memory().save(memory("9"))
        await sync(b, to: a)
        #expect(a.memory().load() == memory("9"))
        #expect(!a.memory(.scene(.rainy)).isStored)
        #expect(try cloudState(cloud)?.value == memory("9"))
        #expect(a.transport.pendingRecordIDs.isEmpty)
    }

    @Test("别的设备传来的收听日志清除：早于清除时间的记忆删掉并传出墓碑；更晚写入的写回本机、不写墓碑")
    func remoteClearOnlyRemovesOlderMemory() async throws {
        let (cloud, a, b) = await enabledPair()
        a.memory().save(memory("1"))
        await sync(a, to: b)
        let writtenAt = try #require(try cloudState(cloud)).modifiedAt

        GuessYouLikeMemoryStore.discard(in: b.fileStore, log: b.log, before: writtenAt.addingTimeInterval(-60))
        #expect(b.memory().load() == memory("1"))
        #expect(b.transport.pendingRecordIDs.isEmpty)

        GuessYouLikeMemoryStore.discard(in: b.fileStore, log: b.log, before: writtenAt.addingTimeInterval(60))
        #expect(!b.memory().isStored)
        await sync(b, to: a)
        #expect(!a.memory().isStored)
        #expect(try cloudState(cloud)?.isDeleted == true)
    }
}
