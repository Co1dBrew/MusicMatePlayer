import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// `WeatherStore.listeningWeather(at:)`（PRD FR-WX-10）：收听记录附加的天气取自覆盖该时刻的逐小时预报，
/// 否则取前后 1 小时内的当前天气，都没有（或没有快照）为 nil。
@MainActor
struct WeatherStoreListeningWeatherTests {
    private let fileStore = JSONFileStore(
        directory: URL.temporaryDirectory.appending(
            path: "WeatherStoreListeningWeatherTests-\(UUID().uuidString)", directoryHint: .isDirectory
        )
    )
    private let provider = FakeWeatherProvider()
    private let clock = WeatherTestClock(WeatherTestDates.date(2026, 11, 16, 12))

    private func makeStore() -> WeatherStore {
        let clock = clock
        return WeatherStore(
            provider: provider,
            store: fileStore,
            log: AppLog(),
            calendar: WeatherTestDates.calendar,
            now: { clock.now }
        )
    }

    // MARK: 夹具（11/16，日出 6:30、日落 17:30）

    /// 当前天气：12:00 观测，类别为小雨，白天，体感 20° → 情境“雨天”。
    private static let rainyCurrent = WeatherCurrent(
        date: WeatherTestDates.date(2026, 11, 16, 12),
        condition: .clear,
        category: .lightRain,
        isDaylight: true,
        temperature: 20,
        apparentTemperature: 20
    )

    /// 11/16 `hour` 点开始的一小时：晴。
    private static func hour(_ hour: Int, isDaylight: Bool = true, feelsLike: Double = 20) -> WeatherHourlyForecast {
        WeatherHourlyForecast(
            date: WeatherTestDates.date(2026, 11, 16, hour),
            condition: .clear,
            isDaylight: isDaylight,
            temperature: feelsLike,
            apparentTemperature: feelsLike,
            precipitationChance: 0,
            precipitationAmount: nil
        )
    }

    private static func snapshot(hourly: [WeatherHourlyForecast]) -> WeatherSnapshot {
        let today = WeatherDailyForecast(
            date: WeatherTestDates.date(2026, 11, 16, 0),
            condition: .clear,
            highTemperature: 25,
            lowTemperature: 15,
            sunrise: WeatherTestDates.date(2026, 11, 16, 6, 30),
            sunset: WeatherTestDates.date(2026, 11, 16, 17, 30),
            precipitationChance: 0,
            snowfallAmount: nil
        )
        return WeatherSnapshot(
            locationKey: "test", fetchedAt: rainyCurrent.date, current: rainyCurrent, hourly: hourly, daily: [today]
        )
    }

    private static func at(_ hour: Int, _ minute: Int = 0) -> Date {
        WeatherTestDates.date(2026, 11, 16, hour, minute)
    }

    // MARK: 逐小时预报

    @Test func coveringHourWinsOverCurrent() {
        // 12:20：当前天气（雨）也在 1 小时内，但以覆盖它的 12:00 这一小时（晴、白天）为准。
        let snapshot = Self.snapshot(hourly: [Self.hour(11), Self.hour(12), Self.hour(13)])
        let weather = WeatherStore.listeningWeather(at: Self.at(12, 20), in: snapshot)
        #expect(weather == ListeningWeather(
            scene: .sunny, isDaylight: true, temperatureBand: TemperatureBand(apparentTemperature: 20)
        ))
    }

    @Test func hourCoversItsStartButNotItsEnd() throws {
        try #require(TemperatureBand(apparentTemperature: 33) != TemperatureBand(apparentTemperature: 18))
        let snapshot = Self.snapshot(hourly: [Self.hour(14, feelsLike: 33), Self.hour(15, feelsLike: 18)])
        let hot = TemperatureBand(apparentTemperature: 33)
        #expect(WeatherStore.listeningWeather(at: Self.at(14), in: snapshot)?.temperatureBand == hot)
        #expect(WeatherStore.listeningWeather(at: Self.at(15).addingTimeInterval(-1), in: snapshot)?.temperatureBand == hot)
        #expect(WeatherStore.listeningWeather(at: Self.at(15), in: snapshot)?.temperatureBand
            == TemperatureBand(apparentTemperature: 18))
        // 16:00 起没有逐小时预报，当前天气（12:00）也超过 1 小时：未知。
        #expect(WeatherStore.listeningWeather(at: Self.at(16), in: snapshot) == nil)
    }

    @Test func sceneDaylightAndBandComeFromTheChosenHour() {
        // 22:00 这一小时：晴、夜间、体感 20° → 夜晚（当前天气是白天的雨，不参与）。
        let snapshot = Self.snapshot(hourly: [Self.hour(22, isDaylight: false, feelsLike: 20)])
        let weather = WeatherStore.listeningWeather(at: Self.at(22, 30), in: snapshot)
        #expect(weather == ListeningWeather(
            scene: .night, isDaylight: false, temperatureBand: TemperatureBand(apparentTemperature: 20)
        ))
    }

    // MARK: 当前天气

    @Test func withoutCoveringHourUsesCurrentWithinOneHour() {
        let rainy = ListeningWeather(scene: .rainy, isDaylight: true, temperatureBand: TemperatureBand(apparentTemperature: 20))
        let snapshot = Self.snapshot(hourly: [])
        #expect(WeatherStore.listeningWeather(at: Self.at(12, 50), in: snapshot) == rainy)
        #expect(WeatherStore.listeningWeather(at: Self.at(11), in: snapshot) == rainy)
        #expect(WeatherStore.listeningWeather(at: Self.at(13), in: snapshot) == rainy)
        #expect(WeatherStore.listeningWeather(at: Self.at(13).addingTimeInterval(1), in: snapshot) == nil)
        #expect(WeatherStore.listeningWeather(at: Self.at(11).addingTimeInterval(-1), in: snapshot) == nil)
    }

    @Test func hoursThatDoNotCoverFallBackToCurrentOrNothing() {
        let snapshot = Self.snapshot(hourly: [Self.hour(14), Self.hour(15)])
        #expect(WeatherStore.listeningWeather(at: Self.at(12, 30), in: snapshot)?.scene == .rainy)
        #expect(WeatherStore.listeningWeather(at: Self.at(9), in: snapshot) == nil)
    }

    // MARK: WeatherStore 实例

    @Test func noSnapshotMeansNoWeather() {
        let store = makeStore()
        #expect(store.snapshot == nil)
        #expect(store.listeningWeather(at: Self.at(12)) == nil)
    }

    @Test func storeUsesItsSnapshot() async throws {
        // 假数据源：当前天气在 00:00 观测，晴、夜间、体感 20°，没有逐小时预报。
        provider.isDaylight = false
        let store = makeStore()
        store.setLocation(.manual(WeatherLocation(displayName: "上海", latitude: 31.2304, longitude: 121.4737)))
        await store.refresh()
        try #require(store.snapshot != nil)
        let date = Self.at(0, 40)
        let weather = try #require(store.listeningWeather(at: date))
        #expect(weather.scene == store.scene(at: date))
        #expect(weather.isDaylight == false)
        #expect(weather.temperatureBand == TemperatureBand(apparentTemperature: 20))
        // 当前天气前后 1 小时之外：未知。
        #expect(store.listeningWeather(at: Self.at(12)) == nil)
    }
}
