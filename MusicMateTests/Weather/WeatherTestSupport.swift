import Foundation
import MusicMateCore
@testable import MusicMate

/// 天气测试用的日期（公历、UTC）。
enum WeatherTestDates {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }
}

/// 可调的时钟。
@MainActor
final class WeatherTestClock {
    var now: Date

    init(_ now: Date) {
        self.now = now
    }
}

/// 记调用次数的假天气来源：按设定的状况、昼夜、体感温度生成快照（逐日只有 2026-11-16 一天），或抛出 `error`。
@MainActor
final class FakeWeatherProvider: WeatherProviding {
    var snapshotCalls = 0
    var minuteCalls = 0
    var attributionCalls = 0
    var requestedKeys: [String] = []
    var error: WeatherProviderError?
    var delay: Duration?
    var condition: WeatherConditionCode = .clear
    var isDaylight = true
    var apparentTemperature = 20.0
    var day = WeatherTestDates.date(2026, 11, 16, 0)
    var sunrise: Date? = WeatherTestDates.date(2026, 11, 16, 6, 30)
    var sunset: Date? = WeatherTestDates.date(2026, 11, 16, 17, 30)
    var minutes: [WeatherMinuteForecast]?

    func snapshot(for coordinate: WeatherCoordinate, locationKey: String) async throws(WeatherProviderError) -> WeatherSnapshot {
        snapshotCalls += 1
        requestedKeys.append(locationKey)
        if let delay { try? await Task.sleep(for: delay) }
        if let error { throw error }
        let current = WeatherCurrent(
            date: day,
            condition: condition,
            isDaylight: isDaylight,
            temperature: apparentTemperature,
            apparentTemperature: apparentTemperature
        )
        let today = WeatherDailyForecast(
            date: day,
            condition: condition,
            highTemperature: apparentTemperature + 5,
            lowTemperature: apparentTemperature - 5,
            sunrise: sunrise,
            sunset: sunset,
            precipitationChance: 0,
            snowfallAmount: nil
        )
        // fetchedAt 故意给很早的时间：store 应按自己的时钟改写。
        return WeatherSnapshot(locationKey: locationKey, fetchedAt: .distantPast, current: current, hourly: [], daily: [today])
    }

    func minuteForecast(for coordinate: WeatherCoordinate) async throws(WeatherProviderError) -> [WeatherMinuteForecast]? {
        minuteCalls += 1
        if let error { throw error }
        return minutes
    }

    func attribution() async throws(WeatherProviderError) -> WeatherAttributionInfo {
        attributionCalls += 1
        if let error { throw error }
        return .fallback
    }
}
