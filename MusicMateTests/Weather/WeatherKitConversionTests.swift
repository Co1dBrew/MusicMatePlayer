import Foundation
import MusicMateCore
import Testing
import WeatherKit
@testable import MusicMate

/// WeatherKit 类型 → Core 类型、错误归类。
struct WeatherKitConversionTests {
    @Test func conditionsMapToSameNamedCodes() {
        let samples: [(WeatherCondition, WeatherConditionCode)] = [
            (.thunderstorms, .thunderstorms), (.mostlyClear, .mostlyClear), (.wintryMix, .wintryMix),
            (.blowingDust, .blowingDust), (.hurricane, .hurricane), (.sunShowers, .sunShowers),
            (.freezingDrizzle, .freezingDrizzle), (.smoky, .smoky),
        ]
        for (condition, code) in samples {
            #expect(WeatherKitWeatherProvider.conditionCode(condition) == code)
        }
    }

    @Test func everyConditionHasItsOwnCode() {
        let codes = WeatherCondition.allCases.map(WeatherKitWeatherProvider.conditionCode)
        #expect(!codes.contains(.unknown))
        #expect(Set(codes).count == WeatherCondition.allCases.count)
    }

    @Test func errorsAreClassified() {
        #expect(WeatherKitWeatherProvider.classify(URLError(.notConnectedToInternet)) == .offline)
        #expect(WeatherKitWeatherProvider.classify(URLError(.networkConnectionLost)) == .offline)
        #expect(WeatherKitWeatherProvider.classify(WeatherError.permissionDenied) == .notAuthorized)
        let jwtError = NSError(domain: "WeatherDaemon.WDSJWTAuthenticatorServiceListener.Errors", code: 2)
        #expect(WeatherKitWeatherProvider.classify(jwtError) == .notAuthorized)
        #expect(WeatherKitWeatherProvider.classify(URLError(.badServerResponse)) == .requestFailed(code: "NSURLErrorDomain#-1011"))
    }

    @Test func measurementsAreConverted() {
        #expect(abs(WeatherKitWeatherProvider.celsius(Measurement(value: 68, unit: .fahrenheit)) - 20) < 1e-6)
        #expect(abs(WeatherKitWeatherProvider.millimeters(Measurement(value: 1.5, unit: .centimeters)) - 15) < 1e-9)
        let millimetersPerHour = UnitSpeed(symbol: "mm/h", converter: UnitConverterLinear(coefficient: 1.0 / 3_600_000))
        #expect(abs(WeatherKitWeatherProvider.millimetersPerHour(Measurement(value: 1.5, unit: millimetersPerHour)) - 1.5) < 1e-9)
        // Foundation 的 km/h 系数取了 6 位（0.277778），只按相对误差比较。
        #expect(abs(WeatherKitWeatherProvider.millimetersPerHour(Measurement(value: 1, unit: .kilometersPerHour)) / 1_000_000 - 1) < 1e-5)
    }
}

#if DEBUG_PANEL
/// 模拟天气：结构、覆盖、“N 分钟后开始下雨”。
@MainActor
struct MockWeatherProviderTests {
    private let now = WeatherTestDates.date(2026, 11, 16, 12)
    private let coordinate = WeatherCoordinate(latitude: 31.23, longitude: 121.47)

    private func makeMock() -> MockWeatherProvider {
        let now = now
        let mock = MockWeatherProvider(now: { now }, calendar: WeatherTestDates.calendar)
        mock.latency = .zero
        return mock
    }

    @Test func snapshotHasSunAndForecasts() async throws {
        let snapshot = try await makeMock().snapshot(for: coordinate, locationKey: "31.23,121.47")
        #expect(snapshot.hourly.count == 24)
        #expect(snapshot.daily.count == 7)
        #expect(snapshot.daily.allSatisfy { $0.sunrise != nil && $0.sunset != nil })
        #expect(snapshot.current.isDaylight)
        #expect(snapshot.current.category == .partlyCloudy)
    }

    @Test func overridesDriveCurrentWeather() async throws {
        let mock = makeMock()
        for category in WeatherCategory.allCases {
            mock.overrides.category = category
            #expect(try await mock.snapshot(for: coordinate, locationKey: "k").current.category == category)
        }
        mock.overrides = MockWeatherOverrides(category: .snow, daylight: .night, apparentTemperature: -5)
        let current = try await mock.snapshot(for: coordinate, locationKey: "k").current
        #expect(current.category == .snow)
        #expect(!current.isDaylight)
        #expect(current.temperatureBand == .frigid)
    }

    @Test func rainStartsAfterChosenMinutes() async throws {
        let mock = makeMock()
        mock.simulateRain(inMinutes: 20)
        let minutes = try #require(try await mock.minuteForecast(for: coordinate))
        #expect(minutes.prefix(20).allSatisfy { $0.precipitationIntensity == 0 })
        #expect(minutes[20].precipitationIntensity > 0)
        let snapshot = try await mock.snapshot(for: coordinate, locationKey: "k")
        #expect(snapshot.current.category == .partlyCloudy)
        #expect(snapshot.hourly[0].category == .lightRain)
    }
}
#endif
