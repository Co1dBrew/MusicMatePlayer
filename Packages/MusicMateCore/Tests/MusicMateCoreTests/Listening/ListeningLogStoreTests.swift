import Foundation
import Testing
@testable import MusicMateCore

struct ListeningLogStoreTests {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private static func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        utc.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private static let now = date(2026, 11, 13)

    /// 每个用例独立的临时目录，不预先创建；调用方用 `defer` 删除。
    private func makeTemporaryDirectory() -> URL {
        URL.temporaryDirectory
            .appending(path: "MusicMateCoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func fileNames(in directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []).sorted()
    }

    private func makeStore(
        _ directory: URL,
        now: Date = ListeningLogStoreTests.now,
        retentionDays: Int = 365,
        maxEventCount: Int = 50_000
    ) -> ListeningLogStore {
        ListeningLogStore(directory: directory, retentionDays: retentionDays, maxEventCount: maxEventCount, now: { now })
    }

    private func event(_ startAt: Date, _ id: String = "i.1", reason: ListeningEndReason = .completed) -> ListeningEvent {
        ListeningEvent(track: TrackRef(libraryId: id)!, startAt: startAt, observedSeconds: 180.5, endReason: reason)
    }

    @Test func appendsByMonthAndQueriesInOrder() async throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore(directory)
        let october = event(Self.date(2026, 10, 31, hour: 23), "i.oct")
        let novemberLate = event(Self.date(2026, 11, 12), "i.nov2", reason: .skipped)
        let novemberEarly = event(Self.date(2026, 11, 1, hour: 0), "i.nov1", reason: .switched)
        try await store.append(novemberLate)
        try await store.append(october)
        try await store.append(novemberEarly)

        #expect(fileNames(in: directory) == ["2026-10.jsonl", "2026-11.jsonl"])
        #expect(await store.count == 3)
        #expect(await store.events(since: .distantPast) == [october, novemberEarly, novemberLate])
        #expect(await store.events(since: Self.date(2026, 11, 1, hour: 0)) == [novemberEarly, novemberLate])

        // 新实例读到同样的内容；每行一个事件
        let reopened = makeStore(directory)
        #expect(await reopened.count == 3)
        #expect(await reopened.events(since: .distantPast) == [october, novemberEarly, novemberLate])
        let november = try String(contentsOf: directory.appending(path: "2026-11.jsonl"), encoding: .utf8)
        #expect(november.split(separator: "\n").count == 2)
    }

    @Test func trimsOldestEventsBeyondMaxCount() async throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore(directory, maxEventCount: 5)
        let events = [
            event(Self.date(2026, 9, 1), "i.1"), event(Self.date(2026, 9, 2), "i.2"),
            event(Self.date(2026, 10, 1), "i.3"), event(Self.date(2026, 10, 2), "i.4"),
            event(Self.date(2026, 11, 1), "i.5"), event(Self.date(2026, 11, 2), "i.6"), event(Self.date(2026, 11, 3), "i.7"),
        ]
        for event in events {
            try await store.append(event)
        }
        #expect(await store.count == 5)
        #expect(await store.events(since: .distantPast) == Array(events.suffix(5)))
        #expect(fileNames(in: directory) == ["2026-10.jsonl", "2026-11.jsonl"])
        #expect(await makeStore(directory, maxEventCount: 5).count == 5)
    }

    @Test func dropsEventsOlderThanRetention() async throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = makeStore(directory, retentionDays: 30)
        let october = event(Self.date(2026, 10, 20), "i.oct")
        let november = event(Self.date(2026, 11, 10), "i.nov")
        try await writer.append(event(Self.date(2026, 9, 1), "i.expired")) // 早于期限：直接丢弃
        try await writer.append(october)
        try await writer.append(november)
        #expect(await writer.count == 2)
        #expect(fileNames(in: directory) == ["2026-10.jsonl", "2026-11.jsonl"])

        // 到 12 月 1 日：十月整月过期，文件删除
        let later = makeStore(directory, now: Self.date(2026, 12, 1), retentionDays: 30)
        #expect(await later.count == 1)
        #expect(await later.events(since: .distantPast) == [november])
        #expect(fileNames(in: directory) == ["2026-11.jsonl"])

        // 再晚些：十一月的事件也过期；查询先过滤，清理后文件删除
        let muchLater = makeStore(directory, now: Self.date(2026, 12, 20), retentionDays: 30)
        #expect(await muchLater.events(since: .distantPast).isEmpty)
        #expect(await muchLater.count == 0)
        #expect(fileNames(in: directory).isEmpty)
    }

    @Test func clearAllDeletesEverything() async throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore(directory)
        try await store.append(event(Self.date(2026, 11, 1)))
        try await store.append(event(Self.date(2026, 10, 1)))

        try await store.clearAll()
        #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
        #expect(await store.count == 0)
        #expect(await store.events(since: .distantPast).isEmpty)
        try await store.clearAll() // 再清一次不报错

        let again = event(Self.date(2026, 11, 2))
        try await store.append(again)
        #expect(await store.events(since: .distantPast) == [again])
        #expect(await store.count == 1)
    }

    @Test func skipsCorruptLinesAndFiles() async throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let valid = event(Self.date(2026, 11, 1), "i.valid")
        let validLine = String(decoding: try JSONEncoder().encode(valid), as: UTF8.self)
        let november = [
            validLine,
            "not json",
            #"{"track":{},"startAt":0,"observedSeconds":1,"endReason":"completed"}"#, // TrackRef 没有 ID
            #"{"track":{"libraryId":"i.x"},"startAt":0,"observedSeconds":1,"endReason":"paused"}"#, // 未知原因
            "",
            #"{"endReason":"comp"#, // 写到一半，文件末尾没有换行
        ].joined(separator: "\n")
        try Data(november.utf8).write(to: directory.appending(path: "2026-11.jsonl"))
        try Data([0xFF, 0xFE, 0x00, 0x0A, 0x7B]).write(to: directory.appending(path: "2026-10.jsonl"))
        try Data("ignored".utf8).write(to: directory.appending(path: "notes.txt"))

        let store = makeStore(directory)
        #expect(await store.count == 1)
        #expect(await store.events(since: .distantPast) == [valid])

        let appended = event(Self.date(2026, 11, 2), "i.appended")
        try await store.append(appended)
        #expect(await store.events(since: .distantPast) == [valid, appended])
        #expect(await makeStore(directory).count == 2)
        #expect(fileNames(in: directory).contains("notes.txt"))
    }
}

// MARK: - iCloud 同步写回（FR-SYNC-01）

extension ListeningLogStoreTests {
    @Test func appendSyncedSkipsKnownEventsAndKeepsLimits() async throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore(directory, retentionDays: 30, maxEventCount: 3)
        let local = event(Self.date(2026, 11, 10), "i.local")
        try await store.append(local)
        var remote = event(Self.date(2026, 11, 11), "i.remote")
        remote.weather = ListeningWeather(scene: .rainy, isDaylight: false, temperatureBand: .cold)
        let expired = event(Self.date(2026, 9, 1), "i.expired")

        // 本机已有的、同一批里重复的、超出保留期的都不写；天气字段原样写入。
        #expect(try await store.appendSynced([local, remote, remote, expired]) == 1)
        #expect(await store.events(since: .distantPast) == [local, remote])
        #expect(try await store.appendSynced([remote]) == 0)

        // 条数上限照旧：超出时删最旧的。
        let newer = [event(Self.date(2026, 11, 12), "i.a"), event(Self.date(2026, 11, 12, hour: 13), "i.b")]
        #expect(try await store.appendSynced(newer) == 2)
        #expect(await store.events(since: .distantPast) == [remote] + newer)
        #expect(await store.count == 3)
    }

    @Test func removeEventsBeforeDateKeepsLaterOnes() async throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore(directory)
        let october = event(Self.date(2026, 10, 20), "i.oct")
        let early = event(Self.date(2026, 11, 2), "i.early")
        let late = event(Self.date(2026, 11, 9), "i.late")
        for item in [october, early, late] {
            try await store.append(item)
        }

        try await store.removeEvents(before: Self.date(2026, 11, 5))
        #expect(await store.events(since: .distantPast) == [late])
        #expect(await store.count == 1)
        #expect(fileNames(in: directory) == ["2026-11.jsonl"])

        // 之后的写入照常。
        let next = event(Self.date(2026, 11, 3), "i.next")
        try await store.append(next)
        #expect(await store.events(since: .distantPast) == [next, late])
    }
}
