import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 收听日志记录天气（PRD FR-WX-10）与 E2E-27：写入的记录带开始时刻的天气、没有天气时不带；
/// “查看记录”按天显示主要天气；记录里没有坐标、城市名；清除收听日志后记录连同天气一起清除。
@MainActor
struct ListeningWeatherRecordingTests {
    // MARK: 测试辅助

    @MainActor
    private final class ManualTime {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    @MainActor
    private final class Requests {
        var dates: [Date] = []
    }

    private static let rainy = ListeningWeather(
        scene: .rainy, isDaylight: true, temperatureBand: TemperatureBand(apparentTemperature: 20)
    )

    /// 临时目录里的偏好存储与真实 `ListeningLogStore`，收听日志已开启。`weatherAt` 为 nil 时用记录器的默认（不取天气）。
    private static func makeRecorder(
        time: ManualTime, weatherAt: (@MainActor (Date) -> ListeningWeather?)? = nil
    ) -> ListeningRecorder {
        let root = URL.temporaryDirectory
            .appending(path: "ListeningWeatherRecordingTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = JSONFileStore(directory: root.appending(path: "Store", directoryHint: .isDirectory))
        let logStore = ListeningLogStore(directory: root.appending(path: "ListeningLog", directoryHint: .isDirectory))
        let recorder: ListeningRecorder
        if let weatherAt {
            recorder = ListeningRecorder(logStore: logStore, store: store, log: AppLog(), now: { time.now }, weatherAt: weatherAt)
        } else {
            recorder = ListeningRecorder(logStore: logStore, store: store, log: AppLog(), now: { time.now })
        }
        recorder.setEnabled(true)
        return recorder
    }

    private static func song(_ number: Int) -> TrackItem {
        TrackItem(
            id: "t\(number)",
            ref: TrackRef(catalogId: "c\(number)")!,
            title: "Song \(number)",
            artistName: "Artist",
            duration: 300,
            source: .catalog
        )
    }

    /// 播一首：开始 → 听 60 秒 → 停止（写入一条），再过 60 秒。
    private static func play(_ number: Int, recorder: ListeningRecorder, time: ManualTime) {
        recorder.handle(.started(song(number), duration: 300))
        time.now += 60
        recorder.handle(.stopped)
        time.now += 60
    }

    private static func event(_ number: Int, at date: Date, weather: ListeningWeather?) -> ListeningEvent {
        ListeningEvent(
            track: TrackRef(catalogId: "c\(number)")!, startAt: date, observedSeconds: 200, endReason: .completed, weather: weather
        )
    }

    private static func build(_ events: [ListeningEvent], now: Date) -> ListeningLogListContent {
        ListeningLogListBuilder.build(
            displayed: ListeningLogListBuilder.newestFirst(events),
            totalCount: events.count,
            tracks: [:],
            namesComplete: true,
            now: now,
            calendar: WeatherTestDates.calendar
        )
    }

    // MARK: 写入

    @Test func writtenEventCarriesWeatherAtItsStart() async {
        let time = ManualTime(WeatherTestDates.date(2026, 11, 16, 9))
        let requests = Requests()
        let recorder = Self.makeRecorder(time: time) { date in
            requests.dates.append(date)
            return Self.rainy
        }
        Self.play(1, recorder: recorder, time: time)
        let events = await recorder.events(since: .distantPast)
        #expect(events.count == 1)
        #expect(events.first?.weather == Self.rainy)
        // 按记录的开始时间取，不是写入（结束）时。
        #expect(requests.dates == events.map(\.startAt))
        #expect(requests.dates == [WeatherTestDates.date(2026, 11, 16, 9)])
    }

    @Test func withoutWeatherEventHasNoWeather() async {
        let time = ManualTime(WeatherTestDates.date(2026, 11, 16, 9))
        let plain = Self.makeRecorder(time: time)
        Self.play(1, recorder: plain, time: time)
        #expect(await plain.events(since: .distantPast).map(\.weather) == [nil])

        let unknown = Self.makeRecorder(time: time) { _ in nil }
        Self.play(2, recorder: unknown, time: time)
        #expect(await unknown.events(since: .distantPast).map(\.weather) == [nil])
    }

    // MARK: 查看记录

    @Test func dayShowsItsMostFrequentWeather() {
        let sunny = ListeningWeather(scene: .sunny, isDaylight: true, temperatureBand: TemperatureBand(apparentTemperature: 20))
        let events = [
            Self.event(1, at: WeatherTestDates.date(2026, 11, 16, 9), weather: Self.rainy),
            Self.event(2, at: WeatherTestDates.date(2026, 11, 16, 10), weather: Self.rainy),
            Self.event(3, at: WeatherTestDates.date(2026, 11, 16, 15), weather: sunny),
            Self.event(4, at: WeatherTestDates.date(2026, 11, 16, 16), weather: nil),
        ]
        let content = Self.build(events, now: WeatherTestDates.date(2026, 11, 16, 20))
        #expect(content.sections.count == 1)
        #expect(content.sections.first?.weatherScene == .rainy)
    }

    @Test func dayWithoutWeatherHasNoIcon() {
        // 旧记录 / 当时没有天气：不显示图标，朗读只读日期。
        let content = Self.build(
            [Self.event(1, at: WeatherTestDates.date(2026, 11, 16, 9), weather: nil)],
            now: WeatherTestDates.date(2026, 11, 16, 20)
        )
        let section = content.sections.first
        #expect(section != nil)
        #expect(section?.weatherScene == nil)
        #expect(section?.headerAccessibilityLabel == section?.title)
    }

    @Test func headerReadsTheDayAndItsMainWeather() {
        let section = ListeningLogDaySection(id: .distantPast, title: "今天", rows: [], weatherScene: .rainy)
        #expect(section.headerAccessibilityLabel == "今天，主要天气：雨天")
    }

    @Test func privacyStatementMentionsWeatherFields() {
        let detail = PrivacyStatementItem.all.first { $0.id == "listeningLog" }?.detail ?? ""
        #expect(detail.contains("天气情境"))
        #expect(detail.contains("不记录位置坐标或城市名"))
    }

    // MARK: E2E-27

    /// 开启收听日志，在两种天气下各播放若干首 → 查看记录 → 清除收听日志。
    @Test func e2e27WeatherPerDayWithoutLocationAndClearedWithTheLog() async throws {
        // 天气：真实 WeatherStore + 假数据源（当前天气在 provider.day 观测；没有逐小时预报，前后 1 小时内可用）。
        let provider = FakeWeatherProvider()
        provider.day = WeatherTestDates.date(2026, 11, 16, 0)
        provider.isDaylight = false  // 11/16 夜里：晴、夜间、体感 20° → 夜晚
        let fetchTime = WeatherTestDates.date(2026, 11, 16, 0, 5)
        let weather = WeatherStore(
            provider: provider,
            store: JSONFileStore(directory: URL.temporaryDirectory.appending(
                path: "ListeningWeatherRecordingTests-weather-\(UUID().uuidString)", directoryHint: .isDirectory
            )),
            log: AppLog(),
            calendar: WeatherTestDates.calendar,
            now: { fetchTime }
        )
        weather.setLocation(.manual(WeatherLocation(displayName: "上海", latitude: 31.2304, longitude: 121.4737)))
        await weather.refresh()

        let time = ManualTime(WeatherTestDates.date(2026, 11, 16, 0, 10))
        let recorder = Self.makeRecorder(time: time) { weather.listeningWeather(at: $0) }
        for number in 1...3 { Self.play(number, recorder: recorder, time: time) }

        // 第二天换了天气：晴、白天 → 晴天。
        provider.day = WeatherTestDates.date(2026, 11, 17, 0)
        provider.isDaylight = true
        await weather.refresh(force: true)
        time.now = WeatherTestDates.date(2026, 11, 17, 0, 10)
        for number in 4...5 { Self.play(number, recorder: recorder, time: time) }

        let events = await recorder.events(since: .distantPast)
        try #require(events.count == 5)
        #expect(events.prefix(3).allSatisfy { $0.weather?.scene == .night && $0.weather?.isDaylight == false })
        #expect(events.suffix(2).allSatisfy { $0.weather?.scene == .sunny && $0.weather?.isDaylight == true })

        // 查看记录：两天，新的在前，各自的主要天气。
        let content = Self.build(events, now: WeatherTestDates.date(2026, 11, 17, 12))
        #expect(content.sections.map(\.weatherScene) == [.sunny, .night])
        #expect(content.sections.map(\.rows.count) == [2, 3])
        let newest = try #require(content.sections.first)
        #expect(newest.headerAccessibilityLabel == "\(newest.title)，主要天气：\(WeatherScene.sunny.displayName)")

        // 记录里只有情境、昼夜、温度带：没有坐标、城市名之类的键或值。
        let encoded = try JSONEncoder().encode(events)
        let parsed = try JSONSerialization.jsonObject(with: encoded)
        let objects = try #require(parsed as? [[String: Any]])
        for object in objects {
            #expect(Set(object.keys) == ["track", "startAt", "observedSeconds", "endReason", "weather"])
            let weatherObject = try #require(object["weather"] as? [String: Any])
            #expect(weatherObject.count == 3)
        }
        let json = try #require(String(data: encoded, encoding: .utf8)).lowercased()
        for forbidden in ["latitude", "longitude", "coordinate", "location", "city", "上海"] {
            #expect(!json.contains(forbidden))
        }

        // 清除收听日志：记录连同天气一起清除。
        try await recorder.clearAll()
        #expect(await recorder.events(since: .distantPast).isEmpty)
        #expect(await recorder.eventCount() == 0)
    }
}
