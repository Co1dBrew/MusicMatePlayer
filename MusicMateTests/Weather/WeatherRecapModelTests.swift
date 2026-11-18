#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

// MARK: - 测试辅助

/// 临时目录里的偏好存储 + 真实 `ListeningLogStore`（`available: false` 时为 nil）+ Mock 资料库 + 新的快照提供者；
/// “现在”与日历固定。
@MainActor
private struct RecapHarness {
    let recorder: ListeningRecorder
    let repository = MockMusicRepository(latency: .zero)
    let provider = LibrarySnapshotProvider()
    let calendar: Calendar
    let now: Date
    let model: WeatherRecapModel

    init(available: Bool = true, enabled: Bool = true, now: Date, calendar: Calendar) {
        let root = URL.temporaryDirectory
            .appending(path: "WeatherRecapModelTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = JSONFileStore(directory: root.appending(path: "Store", directoryHint: .isDirectory))
        let logStore = available
            ? ListeningLogStore(directory: root.appending(path: "ListeningLog", directoryHint: .isDirectory))
            : nil
        let recorder = ListeningRecorder(logStore: logStore, store: store, log: AppLog())
        if enabled { recorder.setEnabled(true) }
        self.recorder = recorder
        self.calendar = calendar
        self.now = now
        model = WeatherRecapModel(provider: provider, recorder: recorder, calendar: calendar, now: { now })
    }

    func library() async throws -> [TrackItem] {
        try await repository.librarySongs(LibraryQuery(limit: ListeningLogSampleGenerator.librarySampleSize)).items
    }

    /// 本月 `dayCount` 天的示例记录，经记录器写入（`changeToken` 随之变化）。
    func writeSample(dayCount: Int) async throws {
        let events = WeatherRecapSampleGenerator.events(
            library: try await library(), now: now, calendar: calendar, dayCount: dayCount
        )
        try await recorder.appendSampleEvents(events)
    }
}

private func gregorian(_ timeZone: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: timeZone)!
    return calendar
}

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, in calendar: Calendar) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

private extension WeatherRecapModel.Status {
    var content: WeatherRecapContent? {
        if case let .ready(content) = self { content } else { nil }
    }
}

// MARK: - 测试

@MainActor
struct WeatherRecapModelTests {
    private let utc = gregorian("UTC")

    @Test("收听日志没开：只显示说明，不读日志、不读资料库")
    func logDisabled() async throws {
        let harness = RecapHarness(enabled: false, now: date(2026, 11, 13, 9, in: utc), calendar: utc)
        await harness.model.loadIfNeeded(from: harness.repository)
        #expect(harness.model.status == .logDisabled)
        #expect(harness.model.outcome == nil)
        #expect(harness.model.hasStarted == false)
        #expect(harness.provider.snapshot == nil)
    }

    @Test("收听日志不可用：显示不可用")
    func logUnavailable() async {
        let harness = RecapHarness(available: false, now: date(2026, 11, 13, 9, in: utc), calendar: utc)
        await harness.model.loadIfNeeded(from: harness.repository)
        #expect(harness.model.status == .logUnavailable)
    }

    @Test("不足 5 天：给出天数与门槛（还差几天），不读资料库")
    func insufficient() async throws {
        let harness = RecapHarness(now: date(2026, 11, 13, 9, in: utc), calendar: utc)
        try await harness.writeSample(dayCount: WeatherRecapSampleGenerator.insufficientDayCount)
        await harness.model.loadIfNeeded(from: harness.repository)
        #expect(harness.model.status == .insufficient(daysWithWeather: 3, required: 5))
        #expect(harness.provider.snapshot == nil)
    }

    @Test("够了：各情境的天数与次数、最常听的歌对应回资料库条目，亮点来自 Core")
    func ready() async throws {
        let harness = RecapHarness(now: date(2026, 11, 13, 9, in: utc), calendar: utc)
        let library = try await harness.library()
        try await harness.writeSample(dayCount: WeatherRecapSampleGenerator.readyDayCount)
        await harness.model.loadIfNeeded(from: harness.repository)
        let content = try #require(harness.model.status.content)
        #expect(content.recap.month == WeatherRecapMonth(year: 2026, month: 11))
        #expect(content.recap.daysWithWeather == 8)
        #expect(Set(content.rows.map(\.id)) == [.sunny, .rainy, .overcast, .night, .windy])
        #expect(content.rows.allSatisfy { $0.topItem != nil && $0.stats.topArtist != nil })
        let rainy = try #require(content.rows.first { $0.id == .rainy })
        #expect(rainy.stats.days == 3)
        #expect(rainy.stats.listenCount == 12)
        // 雨天的“最爱”是资料库第一首（每个雨天播完两次）。
        #expect(rainy.topItem?.id == library.first?.id)
        #expect(rainy.stats.topTrack?.playCount == 6)
        #expect(content.recap.highlights.contains { if case .hottestDay = $0.kind { true } else { false } })
        #expect(content.recap.highlights.contains { if case .rainyDayArtist = $0.kind { true } else { false } })
        #expect(content.recap.highlights.allSatisfy { !$0.text.isEmpty })
    }

    @Test("月份按本地日历：上海 11 月 1 日 0:30 的记录算 11 月，不算 10 月")
    func monthBoundary() async throws {
        let shanghai = gregorian("Asia/Shanghai")
        // 10 月 30 日中午：10 月 25–29 日各一条带天气的记录，共 5 天，够了；11 月 1 日 0:30（UTC 还是 10 月 31 日）那条不算。
        let october = RecapHarness(now: date(2026, 10, 30, 12, in: shanghai), calendar: shanghai)
        let library = try await october.library()
        let ref = try #require(library.first).ref
        let weather = ListeningWeather(scene: .rainy, isDaylight: true, temperatureBand: .cold)
        var events = (25...29).map { day in
            ListeningEvent(
                track: ref, startAt: date(2026, 10, day, 12, in: shanghai),
                observedSeconds: 200, endReason: .completed, weather: weather
            )
        }
        events.append(ListeningEvent(
            track: ref, startAt: date(2026, 11, 1, 0, 30, in: shanghai),
            observedSeconds: 200, endReason: .completed, weather: weather
        ))
        try await october.recorder.appendSampleEvents(events)
        await october.model.loadIfNeeded(from: october.repository)
        #expect(october.model.month == WeatherRecapMonth(year: 2026, month: 10))
        let octoberContent = try #require(october.model.status.content)
        #expect(octoberContent.recap.daysWithWeather == 5)

        // 11 月 1 日 7 点（UTC 还是 10 月 31 日）：本月只有 0:30 那 1 天，还差 4 天。
        let november = RecapHarness(now: date(2026, 11, 1, 7, in: shanghai), calendar: shanghai)
        try await november.recorder.appendSampleEvents(events)
        await november.model.loadIfNeeded(from: november.repository)
        #expect(november.model.month == WeatherRecapMonth(year: 2026, month: 11))
        #expect(november.model.status == .insufficient(daysWithWeather: 1, required: 5))
    }

    @Test("日志变了就重新统计；关掉收听日志回到说明并丢掉结果")
    func reloadsWhenLogChanges() async throws {
        let harness = RecapHarness(now: date(2026, 11, 13, 9, in: utc), calendar: utc)
        try await harness.writeSample(dayCount: WeatherRecapSampleGenerator.insufficientDayCount)
        await harness.model.loadIfNeeded(from: harness.repository)
        #expect(harness.model.status == .insufficient(daysWithWeather: 3, required: 5))

        try await harness.writeSample(dayCount: WeatherRecapSampleGenerator.readyDayCount)
        await harness.model.loadIfNeeded(from: harness.repository)
        #expect(harness.model.status.content?.recap.daysWithWeather == 8)

        harness.recorder.setEnabled(false)
        #expect(harness.model.status == .logDisabled)
        await harness.model.loadIfNeeded(from: harness.repository)
        #expect(harness.model.outcome == nil)
    }

    @Test("示例记录：落在本月、天数与情境按计划，引用都来自资料库")
    func sampleGenerator() async throws {
        let harness = RecapHarness(now: date(2026, 11, 3, 9, in: utc), calendar: utc)
        let library = try await harness.library()
        let events = WeatherRecapSampleGenerator.events(library: library, now: harness.now, calendar: utc, dayCount: 8)
        let days = Set(events.map { utc.component(.day, from: $0.startAt) })
        // 11 月 3 日往前隔天只有 3、1 日，其余用本月的 2、4–8 日补。
        #expect(days == [1, 2, 3, 4, 5, 6, 7, 8])
        #expect(events.allSatisfy { utc.component(.month, from: $0.startAt) == 11 && $0.weather != nil })
        let refs = Set(library.map(\.ref))
        #expect(events.allSatisfy { refs.contains($0.track) })
    }

    @Test("月份标题")
    func monthTitle() {
        #expect(WeatherRecapText.monthTitle(WeatherRecapMonth(year: 2026, month: 11)) == "2026 年 11 月")
    }
}
#endif
