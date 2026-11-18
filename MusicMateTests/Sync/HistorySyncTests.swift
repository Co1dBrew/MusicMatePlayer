import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// “记录搜索与识曲记录”开关（测试里随时可改）。
@MainActor
final class HistorySyncTestSwitch {
    var isOn = true
}

/// 一台测试设备：本机收听日志（自己的临时目录）、搜索 / 识曲记录、三个适配器、Mock 传输与协调器；与别的设备共用一个
/// `MockCloud` 和时钟（收听日志的保留期按固定的“今天”算）。
@MainActor
final class HistorySyncTestDevice {
    let recorder: ListeningRecorder
    let listening: ListeningSyncAdapter
    let searches: SearchHistoryStore
    let recognitions: RecognitionHistoryStore
    let fileStore: JSONFileStore
    let signals: HistorySyncTestSwitch
    let transport: MockSyncTransport
    let coordinator: SyncCoordinator

    init(cloud: MockCloud, clock: SyncTestClock, maxEventCount: Int = ListeningLogStore.defaultMaxEventCount) {
        let fileStore = SyncTestDevice.temporaryStore()
        let log = AppLog(capacity: 50)
        let signals = HistorySyncTestSwitch()
        let logStore = ListeningLogStore(
            directory: URL.temporaryDirectory.appending(path: "SyncTests/\(UUID().uuidString)/ListeningLog", directoryHint: .isDirectory),
            maxEventCount: maxEventCount,
            now: { Date(timeIntervalSince1970: 1_795_000_000) }
        )
        let recorder = ListeningRecorder(logStore: logStore, store: fileStore, log: log, now: { clock.tick() })
        let searches = SearchHistoryStore(store: fileStore, log: log, now: { clock.tick() }, isEnabled: { signals.isOn })
        let recognitions = RecognitionHistoryStore(store: fileStore, log: log, now: { clock.tick() }, isEnabled: { signals.isOn })
        let sleeper = SyncTestSleeper()
        let transport = MockSyncTransport(cloud: cloud)
        let coordinator = SyncCoordinator(
            store: fileStore,
            transport: transport,
            log: log,
            now: { clock.tick() },
            pushDelay: .seconds(2),
            sleep: { await sleeper.sleep($0) }
        )
        let listening = ListeningSyncAdapter(recorder: recorder, fileStore: fileStore)
        coordinator.register(listening)
        coordinator.register(HistorySyncAdapter(store: searches, recordID: .searchHistory))
        coordinator.register(HistorySyncAdapter(store: recognitions, recordID: .recognitionHistory))
        self.recorder = recorder
        self.listening = listening
        self.searches = searches
        self.recognitions = recognitions
        self.fileStore = fileStore
        self.signals = signals
        self.transport = transport
        self.coordinator = coordinator
    }

    /// 等适配器排队的工作与收听日志的写入都做完。
    func settle() async {
        await listening.waitForPendingWork()
    }

    /// 本机收听日志（开始时间升序）。
    func loggedEvents() async -> [ListeningEvent] {
        await settle()
        return await recorder.events(since: .distantPast)
    }
}

/// FR-SYNC-01 收听日志、搜索记录、识曲记录：只追加、按记录 ID 去重；离线各自修改后再联网不丢；清除在所有设备生效。
@MainActor
struct HistorySyncTests {
    private typealias Device = HistorySyncTestDevice
    private typealias Bucket = SyncAppendOnlySet<ListeningEvent>

    private let cloud = MockCloud()
    private let clock = SyncTestClock()

    /// 两台都已开启同步的设备。
    private func pair() async -> (Device, Device) {
        let a = Device(cloud: cloud, clock: clock)
        let b = Device(cloud: cloud, clock: clock)
        #expect(await a.coordinator.enable())
        #expect(await b.coordinator.enable())
        return (a, b)
    }

    /// 两台设备轮流拉取并推送几轮（每次先等写回与适配器排队的工作做完）。
    private func exchange(_ a: Device, _ b: Device) async {
        for _ in 0..<3 {
            await a.settle()
            await a.coordinator.syncNow()
            await b.settle()
            await b.coordinator.syncNow()
        }
        await a.settle()
        await b.settle()
    }

    private func event(_ id: String, daysAgo: Double, weather: ListeningWeather? = nil) -> ListeningEvent {
        ListeningEvent(
            track: TrackRef(libraryId: "i.\(id)")!,
            startAt: clock.current.addingTimeInterval(-daysAgo * 86_400),
            observedSeconds: 200,
            endReason: .completed,
            weather: weather
        )
    }

    private func recognized(_ title: String) -> RecognitionHistoryEntry {
        RecognitionHistoryEntry(title: title, artistName: "Artist", date: clock.tick())
    }

    // MARK: 收听日志

    @Test func offlineListeningOnBothDevicesMergesWithoutDuplicatesOrEcho() async throws {
        let (a, b) = await pair()
        let rainy = ListeningWeather(scene: .rainy, isDaylight: false, temperatureBand: .cold)
        let fromA = [event("a1", daysAgo: 40, weather: rainy), event("a2", daysAgo: 1)]
        let fromB = [event("b1", daysAgo: 2)]
        try await a.recorder.appendSampleEvents(fromA)
        try await b.recorder.appendSampleEvents(fromB)

        await exchange(a, b)
        let expected = (fromA + fromB).sorted { $0.startAt < $1.startAt }
        #expect(await a.loggedEvents() == expected)
        #expect(await b.loggedEvents() == expected)
        // 天气字段原样到了另一台。
        #expect(await b.loggedEvents().first { $0.track == fromA[0].track }?.weather == rainy)
        // 写回不回声；再同步也不重复。
        #expect(a.transport.pendingRecordIDs.isEmpty)
        #expect(b.transport.pendingRecordIDs.isEmpty)
        await exchange(a, b)
        #expect(await a.loggedEvents() == expected)
        #expect(await b.loggedEvents() == expected)
    }

    @Test func clearingTheLogReachesTheOtherDeviceAndOfflineOldEventsStayCleared() async throws {
        let (a, b) = await pair()
        let shared = event("shared", daysAgo: 3)
        try await a.recorder.appendSampleEvents([shared])
        await exchange(a, b)
        #expect(await b.loggedEvents() == [shared])

        // B 离线时记下一条旧月份的事件（A 没有那个月的记录）；A 清除收听日志后又记了一条。
        let offlineOld = event("offline", daysAgo: 50)
        try await b.recorder.appendSampleEvents([offlineOld])
        try await a.recorder.clearAll()
        let afterClear = event("after", daysAgo: 0)
        try await a.recorder.appendSampleEvents([afterClear])
        // B 上由收听日志派生的每日推荐缓存与“猜你喜欢”记忆：收到 A 的清除后也删掉（与本机清除一致）。
        try b.fileStore.save("cache", forKey: .dailyRecommendations)
        try b.fileStore.save("memory", forKey: .guessYouLikeMemory)

        // B 没先拉取就推送：旧月份的记录带着清除前的事件到了云端。
        await b.settle()
        await b.coordinator.pushNow()
        await exchange(a, b)

        #expect(await a.loggedEvents() == [afterClear])
        #expect(await b.loggedEvents() == [afterClear])
        #expect(!b.fileStore.exists(forKey: .dailyRecommendations))
        #expect(!b.fileStore.exists(forKey: .guessYouLikeMemory))
        let oldBucket = try cloud.state(Bucket.self, for: ListeningSyncAdapter.recordID(bucket: offlineOld.syncBucketKey))
        #expect(oldBucket?.contains(id: offlineOld.syncID) == false)
        #expect(try cloud.state(Bucket.self, for: ListeningSyncAdapter.clearedRecordID)?.clearedBefore != nil)
        #expect(a.transport.pendingRecordIDs.isEmpty)
        #expect(b.transport.pendingRecordIDs.isEmpty)
    }

    @Test func localTrimmingIsNotADeletion() async throws {
        let a = Device(cloud: cloud, clock: clock, maxEventCount: 2)
        let b = Device(cloud: cloud, clock: clock)
        #expect(await a.coordinator.enable())
        #expect(await b.coordinator.enable())
        let events = [event("e1", daysAgo: 5), event("e2", daysAgo: 4), event("e3", daysAgo: 3)]
        try await a.recorder.appendSampleEvents(events)
        #expect(await a.loggedEvents() == Array(events.suffix(2)))

        await exchange(a, b)
        #expect(await b.loggedEvents() == events)
        #expect(await a.loggedEvents() == Array(events.suffix(2)))
        let bucket = try cloud.state(Bucket.self, for: ListeningSyncAdapter.recordID(bucket: events[0].syncBucketKey))
        #expect(bucket?.count == 3)
        #expect(bucket?.clearedBefore == nil)
    }

    @Test func clearsMadeBeforeEnablingSyncStayLocal() async throws {
        let a = Device(cloud: cloud, clock: clock)
        let b = Device(cloud: cloud, clock: clock)
        #expect(await b.coordinator.enable())
        let fromB = event("b1", daysAgo: 10)
        try await b.recorder.appendSampleEvents([fromB])
        b.searches.record(query: "Old jazz")
        await b.settle()
        await b.coordinator.pushNow()

        // A 还没开启同步时清除过收听日志和搜索记录。
        try await a.recorder.appendSampleEvents([event("a-old", daysAgo: 20)])
        try await a.recorder.clearAll()
        a.searches.record(query: "Gone")
        try a.searches.clearAll()
        let fromA = event("a-new", daysAgo: 0)
        try await a.recorder.appendSampleEvents([fromA])
        a.searches.record(query: "Fresh")
        #expect(await a.coordinator.enable())

        await exchange(a, b)
        #expect(await a.loggedEvents() == [fromB, fromA])
        #expect(await b.loggedEvents() == [fromB, fromA])
        #expect(a.searches.recentQueries(limit: 10) == ["Fresh", "Old jazz"])
        #expect(b.searches.recentQueries(limit: 10) == ["Fresh", "Old jazz"])
        #expect(try cloud.state(Bucket.self, for: ListeningSyncAdapter.clearedRecordID) == nil)
        #expect(try cloud.state(SyncAppendOnlySet<SearchHistoryEntry>.self, for: .searchHistory)?.clearedBefore == nil)
    }

    // MARK: 搜索与识曲记录

    @Test func searchAndRecognitionHistoriesMergeAndClearEverywhere() async throws {
        let (a, b) = await pair()
        a.searches.record(query: "Jazz")
        a.recognitions.record(recognized("Song A"))
        b.searches.record(query: "  jazz ")
        b.searches.record(query: "Rock")
        b.recognitions.record(recognized("Song B"))

        await exchange(a, b)
        // 同一个词只留一条，取较新的写法。
        #expect(a.searches.recentQueries(limit: 10) == ["Rock", "jazz"])
        #expect(b.searches.recentQueries(limit: 10) == ["Rock", "jazz"])
        #expect(a.recognitions.entries.map(\.title) == ["Song B", "Song A"])
        #expect(b.recognitions.entries.map(\.title) == ["Song B", "Song A"])
        #expect(a.transport.pendingRecordIDs.isEmpty)
        #expect(b.transport.pendingRecordIDs.isEmpty)

        // B 清除两种记录 → A 也清掉；之后 A 新记的照常同步，关着开关的 B 也收得到。
        try b.searches.clearAll()
        try b.recognitions.clearAll()
        b.signals.isOn = false
        await exchange(a, b)
        #expect(a.searches.entries.isEmpty)
        #expect(a.recognitions.entries.isEmpty)

        a.searches.record(query: "Blues")
        a.recognitions.record(recognized("Song C"))
        await exchange(a, b)
        #expect(b.searches.recentQueries(limit: 10) == ["Blues"])
        #expect(b.recognitions.entries.map(\.title) == ["Song C"])
        #expect(a.transport.pendingRecordIDs.isEmpty)
        #expect(b.transport.pendingRecordIDs.isEmpty)
    }

    @Test func cloudHistoryKeepsTheDeviceCapDeterministically() {
        let base = Date(timeIntervalSince1970: 1_790_000_000)
        let entries = (0..<(SearchHistoryStore.maxEntryCount + 5)).map {
            SearchHistoryEntry(query: "q\($0)", date: base.addingTimeInterval(Double($0)))
        }
        let trimmed = HistorySyncAdapter<SearchHistoryStore>.trimmed(SyncAppendOnlySet(entries))
        #expect(trimmed.count == SearchHistoryStore.maxEntryCount)
        #expect(trimmed.clearedBefore == nil)
        #expect(trimmed.contains(id: "q204"))
        #expect(!trimmed.contains(id: "q4"))
        // 先修剪再合并与合并后再修剪结果相同。
        let half = HistorySyncAdapter<SearchHistoryStore>.trimmed(SyncAppendOnlySet(entries.prefix(150)))
        let rest = SyncAppendOnlySet(entries.dropFirst(150))
        #expect(HistorySyncAdapter<SearchHistoryStore>.trimmed(half.merged(with: rest)) == trimmed)
    }
}
