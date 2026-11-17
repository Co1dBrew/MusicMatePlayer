import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 设置解码的兼容性与按月计数。
struct WeatherSettingsTests {
    @Test func missingFieldsDecodeToDefaults() throws {
        let settings = try JSONDecoder().decode(WeatherSettings.self, from: Data("{}".utf8))
        #expect(settings.location == WeatherLocationSetting.none)
        #expect(settings.recommendationUsesWeather)
    }

    @Test func unknownLocationFallsBackToNone() throws {
        let json = #"{"location":{"somewhereElse":{}},"recommendationUsesWeather":false,"rainReminder":true}"#
        let settings = try JSONDecoder().decode(WeatherSettings.self, from: Data(json.utf8))
        #expect(settings.location == WeatherLocationSetting.none)
        #expect(settings.recommendationUsesWeather == false)
    }

    @Test func manualLocationRoundTrips() throws {
        let settings = WeatherSettings(
            location: .manual(WeatherLocation(displayName: "上海", latitude: 31.23, longitude: 121.47)),
            recommendationUsesWeather: false
        )
        let decoded = try JSONDecoder().decode(WeatherSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
    }

    @Test func requestUsageCountsPerGregorianMonth() {
        let calendar = WeatherTestDates.calendar
        let november = WeatherTestDates.date(2026, 11, 30, 23, 59)
        let december = WeatherTestDates.date(2026, 12, 1, 0, 0)
        let usage = WeatherRequestUsage()
            .recording(at: november, calendar: calendar)
            .recording(at: november, calendar: calendar)
        #expect(usage.month == "2026-11")
        #expect(usage.requests(inMonthOf: november, calendar: calendar) == 2)
        #expect(usage.requests(inMonthOf: december, calendar: calendar) == 0)
        #expect(usage.recording(at: december, calendar: calendar) == WeatherRequestUsage(month: "2026-12", count: 1))
    }
}
