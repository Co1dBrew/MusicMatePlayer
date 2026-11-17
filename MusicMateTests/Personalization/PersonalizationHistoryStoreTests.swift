import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

// MARK: - 测试辅助

/// 手动拨动的时钟（整秒起点：JSON 日期只到秒，重启后比对精确）。
@MainActor
private final class TestClock {
    var now = Date(timeIntervalSinceReferenceDate: Date.now.timeIntervalSinceReferenceDate.rounded())

    func advance(days: Double = 0, seconds: TimeInterval = 0) {
        now += days * 24 * 60 * 60 + seconds
    }
}

/// 可拨动的“记录搜索与识曲记录”开关。
@MainActor
private final class TestSwitch {
    var isOn = true
}

private func temporaryFileStore(_ suite: String) -> JSONFileStore {
    JSONFileStore(directory: URL.temporaryDirectory.appending(path: "\(suite)/\(UUID().uuidString)", directoryHint: .isDirectory))
}

/// `key` 的文件（`JSONFileStore` 里的 `<key>.json`）是否已标记为不随 iCloud 或电脑备份。
private func isExcludedFromBackup(_ key: StoreKey, in fileStore: JSONFileStore) throws -> Bool {
    let url = fileStore.directory.appending(path: key.rawValue + ".json", directoryHint: .notDirectory)
    return try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
}

/// 先写入每日推荐缓存、“猜你喜欢”记忆与一个无关的键，执行 `clear` 后检查：缓存被删除，
/// 记忆（只随收听日志清除）与无关的键还在。
@MainActor
private func expectClearDiscardsDailyMix(in fileStore: JSONFileStore, _ clear: () throws -> Void) throws {
    let unrelated = StoreKey(rawValue: "unrelatedTestKey")
    let memory = PersonalStreamMemory().recording([try #require(TrackRef(libraryId: "i.memory"))])
    try fileStore.save(DailyRecommendationsCache(), forKey: .dailyRecommendations, excludedFromBackup: true)
    try fileStore.save(memory, forKey: .guessYouLikeMemory, excludedFromBackup: true)
    try fileStore.save(["keep"], forKey: unrelated)
    try clear()
    #expect(!fileStore.exists(forKey: .dailyRecommendations))
    #expect(fileStore.load(PersonalStreamMemory.self, forKey: .guessYouLikeMemory) == memory)
    #expect(fileStore.load([String].self, forKey: unrelated) == ["keep"])
}

// MARK: - 搜索记录

@MainActor
struct SearchHistoryStoreTests {
    private let fileStore = temporaryFileStore("SearchHistoryStoreTests")
    private let clock: TestClock
    private let toggle: TestSwitch

    init() {
        clock = TestClock()
        toggle = TestSwitch()
    }

    private func makeStore() -> SearchHistoryStore {
        SearchHistoryStore(store: fileStore, log: AppLog(), now: { [clock] in clock.now }, isEnabled: { [toggle] in toggle.isOn })
    }

    @Test func sameQueryMovesToFrontWithNewTime() {
        let store = makeStore()
        store.record(query: "周杰伦")
        clock.advance(seconds: 60)
        store.record(query: "Taylor Swift")
        clock.advance(seconds: 60)
        // 去首尾空白、不区分大小写算同一个词；空白搜索词不记。
        store.record(query: "  taylor SWIFT \n")
        store.record(query: "   ")
        #expect(store.entries.map(\.query) == ["taylor SWIFT", "周杰伦"])
        #expect(store.entries.first?.date == clock.now)
        #expect(store.count == 2)
        #expect(store.recentQueries(limit: 1) == ["taylor SWIFT"])
        #expect(store.recentQueries(limit: 10) == ["taylor SWIFT", "周杰伦"])
        #expect(store.recentQueries(limit: 0).isEmpty)
    }

    @Test func selectionAttachesToLatestEntryOrCreatesOne() {
        let store = makeStore()
        let song = SearchHistoryEntry.Selection(kind: .song, title: "晴天", artistName: "周杰伦", track: TrackRef(catalogId: "c1"))
        store.record(query: "周杰伦")
        let searchedAt = clock.now
        clock.advance(seconds: 30)
        store.recordSelection(song, forQuery: " 周杰伦 ")
        #expect(store.count == 1)
        #expect(store.entries.first?.selection == song)
        #expect(store.entries.first?.date == searchedAt)

        // 再搜同一个词：移到最前，已挂的选择保留。
        store.record(query: "其他")
        clock.advance(seconds: 30)
        store.record(query: "周杰伦")
        #expect(store.entries.map(\.query) == ["周杰伦", "其他"])
        #expect(store.entries.first?.selection == song)

        // 还没有这个词的记录：新建一条。
        let artist = SearchHistoryEntry.Selection(kind: .artist, title: "陈奕迅")
        store.recordSelection(artist, forQuery: "Eason")
        #expect(store.entries.map(\.query) == ["Eason", "周杰伦", "其他"])
        #expect(store.entries.first?.selection == artist)
    }

    @Test func keepsAtMostMaximumNewest() {
        let store = makeStore()
        let total = SearchHistoryStore.maxEntryCount + 5
        for index in 0..<total {
            store.record(query: "q\(index)")
        }
        #expect(store.count == SearchHistoryStore.maxEntryCount)
        #expect(store.entries.first?.query == "q\(total - 1)")
        #expect(store.entries.last?.query == "q5")
        #expect(makeStore().count == SearchHistoryStore.maxEntryCount)
    }

    @Test func prunesRecordsOlderThanRetentionOnLoadAndSave() {
        let store = makeStore()
        store.record(query: "a")
        clock.advance(days: 100)
        store.record(query: "b")
        clock.advance(days: Double(SearchHistoryStore.retentionDays - 100) + 1)
        // 加载时修剪，并写回磁盘。
        let reloaded = makeStore()
        #expect(reloaded.entries.map(\.query) == ["b"])
        #expect(fileStore.load(HistoryFile<SearchHistoryEntry>.self, forKey: .searchHistory)?.entries.map(\.query) == ["b"])
        // 保存时修剪（旧实例内存里还有 a）。
        store.record(query: "c")
        #expect(store.entries.map(\.query) == ["c", "b"])
    }

    @Test func clearAllRemovesEverything() throws {
        let store = makeStore()
        store.record(query: "a")
        store.record(query: "b")
        let token = store.changeToken
        try store.clearAll()
        #expect(store.entries.isEmpty)
        #expect(store.changeToken == token + 1)
        #expect(!fileStore.exists(forKey: .searchHistory))
        #expect(makeStore().entries.isEmpty)
    }

    @Test func persistsAcrossRestart() {
        let store = makeStore()
        store.record(query: "a")
        clock.advance(seconds: 5)
        store.record(query: "b")
        store.recordSelection(SearchHistoryEntry.Selection(kind: .album, title: "范特西", artistName: "周杰伦"), forQuery: "b")
        #expect(store.changeToken == 3)
        let reloaded = makeStore()
        #expect(reloaded.entries == store.entries)
        #expect(reloaded.entries.first?.selection?.kind == .album)
    }

    @Test func disabledRecordsNothingAndKeepsExistingRecords() {
        toggle.isOn = false
        let store = makeStore()
        store.record(query: "a")
        store.recordSelection(SearchHistoryEntry.Selection(kind: .song, title: "x"), forQuery: "a")
        #expect(store.entries.isEmpty)
        #expect(store.changeToken == 0)
        #expect(!fileStore.exists(forKey: .searchHistory))

        toggle.isOn = true
        store.record(query: "a")
        #expect(store.count == 1)
        // 再关闭：不再记录，已有的保留。
        toggle.isOn = false
        store.record(query: "b")
        #expect(store.entries.map(\.query) == ["a"])
        #expect(makeStore().entries.map(\.query) == ["a"])
    }

    @Test func historyFileIsExcludedFromBackupAndClearingDiscardsDailyMix() throws {
        let store = makeStore()
        store.record(query: "a")
        #expect(try isExcludedFromBackup(.searchHistory, in: fileStore))
        // 每次写入都会换掉文件，重新标记。
        store.record(query: "b")
        #expect(try isExcludedFromBackup(.searchHistory, in: fileStore))
        try expectClearDiscardsDailyMix(in: fileStore) { try store.clearAll() }
        #expect(!fileStore.exists(forKey: .searchHistory))
    }
}

// MARK: - 识曲记录

@MainActor
struct RecognitionHistoryStoreTests {
    private let fileStore = temporaryFileStore("RecognitionHistoryStoreTests")
    private let clock: TestClock
    private let toggle: TestSwitch

    init() {
        clock = TestClock()
        toggle = TestSwitch()
    }

    private func makeStore() -> RecognitionHistoryStore {
        RecognitionHistoryStore(store: fileStore, log: AppLog(), now: { [clock] in clock.now }, isEnabled: { [toggle] in toggle.isOn })
    }

    private func entry(_ title: String, at date: Date) -> RecognitionHistoryEntry {
        RecognitionHistoryEntry(title: title, artistName: "艺人", genreNames: ["流行"], track: TrackRef(catalogId: title), date: date)
    }

    @Test func newestFirstAndRepeatsKept() {
        let store = makeStore()
        store.record(entry("晴天", at: clock.now))
        clock.advance(seconds: 60)
        store.record(entry("晴天", at: clock.now))
        // 按识别时间插到对应位置。
        store.record(entry("稻香", at: clock.now - 30))
        #expect(store.entries.map(\.title) == ["晴天", "稻香", "晴天"])
        #expect(store.count == 3)
        #expect(store.changeToken == 3)
    }

    @Test func keepsAtMostMaximumNewest() {
        let store = makeStore()
        let total = RecognitionHistoryStore.maxEntryCount + 5
        for index in 0..<total {
            clock.advance(seconds: 1)
            store.record(entry("t\(index)", at: clock.now))
        }
        #expect(store.count == RecognitionHistoryStore.maxEntryCount)
        #expect(store.entries.first?.title == "t\(total - 1)")
        #expect(store.entries.last?.title == "t5")
    }

    @Test func prunesRecordsOlderThanRetentionOnLoadAndSave() {
        let store = makeStore()
        store.record(entry("a", at: clock.now))
        clock.advance(days: 200)
        store.record(entry("b", at: clock.now))
        clock.advance(days: Double(RecognitionHistoryStore.retentionDays - 200) + 1)
        // 加载时修剪，并写回磁盘。
        let reloaded = makeStore()
        #expect(reloaded.entries.map(\.title) == ["b"])
        #expect(fileStore.load(HistoryFile<RecognitionHistoryEntry>.self, forKey: .recognitionHistory)?.entries.map(\.title) == ["b"])
        // 保存时修剪；本来就过期的不记。
        store.record(entry("c", at: clock.now))
        #expect(store.entries.map(\.title) == ["c", "b"])
        let token = store.changeToken
        store.record(entry("old", at: clock.now - Double(RecognitionHistoryStore.retentionDays + 1) * 24 * 60 * 60))
        #expect(store.entries.map(\.title) == ["c", "b"])
        #expect(store.changeToken == token)
    }

    @Test func persistsAcrossRestartAndClears() throws {
        let store = makeStore()
        store.record(entry("a", at: clock.now))
        clock.advance(seconds: 10)
        store.record(entry("b", at: clock.now))
        #expect(makeStore().entries == store.entries)

        try store.clearAll()
        #expect(store.entries.isEmpty)
        #expect(store.changeToken == 3)
        #expect(!fileStore.exists(forKey: .recognitionHistory))
        #expect(makeStore().entries.isEmpty)
    }

    @Test func disabledRecordsNothingAndKeepsExistingRecords() {
        toggle.isOn = false
        let store = makeStore()
        store.record(entry("a", at: clock.now))
        #expect(store.entries.isEmpty)
        #expect(store.changeToken == 0)
        #expect(!fileStore.exists(forKey: .recognitionHistory))

        toggle.isOn = true
        store.record(entry("a", at: clock.now))
        toggle.isOn = false
        store.record(entry("b", at: clock.now))
        #expect(store.entries.map(\.title) == ["a"])
        #expect(makeStore().entries.map(\.title) == ["a"])
    }

    @Test func historyFileIsExcludedFromBackupAndClearingDiscardsDailyMix() throws {
        let store = makeStore()
        store.record(entry("a", at: clock.now))
        #expect(try isExcludedFromBackup(.recognitionHistory, in: fileStore))
        clock.advance(seconds: 10)
        store.record(entry("b", at: clock.now))
        #expect(try isExcludedFromBackup(.recognitionHistory, in: fileStore))
        try expectClearDiscardsDailyMix(in: fileStore) { try store.clearAll() }
        #expect(!fileStore.exists(forKey: .recognitionHistory))
    }
}
