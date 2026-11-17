import Foundation
import Testing
@testable import MusicMateCore

struct WeatherCacheTests {
    @Test func locationKeyRoundsToAboutOneKilometre() {
        #expect(WeatherCachePolicy.locationKey(latitude: 31.2304, longitude: 121.4737) == "31.23,121.47")
        // 相距几百米落在同一个键；跨过取整边界换键。
        #expect(WeatherCachePolicy.locationKey(latitude: 31.2349, longitude: 121.4651) == "31.23,121.47")
        #expect(WeatherCachePolicy.locationKey(latitude: 31.2351, longitude: 121.4737) == "31.24,121.47")
        #expect(WeatherCachePolicy.locationKey(latitude: -33.8688, longitude: 151.2093) == "-33.87,151.21")
        #expect(WeatherCachePolicy.locationKey(latitude: 40.7128, longitude: -74.006) == "40.71,-74.01")
        #expect(WeatherCachePolicy.locationKey(latitude: 5, longitude: -0.05) == "5.00,-0.05")
        // 取整后为 0 的负数不写 "-0.00"。
        #expect(WeatherCachePolicy.locationKey(latitude: -0.004, longitude: 0.004) == "0.00,0.00")
        #expect(WeatherCachePolicy.locationKey(latitude: 90, longitude: -180) == "90.00,-180.00")
        // 无效坐标
        #expect(WeatherCachePolicy.locationKey(latitude: .nan, longitude: 0) == nil)
        #expect(WeatherCachePolicy.locationKey(latitude: 0, longitude: .infinity) == nil)
        #expect(WeatherCachePolicy.locationKey(latitude: 90.1, longitude: 0) == nil)
        #expect(WeatherCachePolicy.locationKey(latitude: -180, longitude: -180) == nil)
    }

    @Test func freshnessPerKind() {
        let policy = WeatherCachePolicy.standard
        let fetchedAt = Date(timeIntervalSinceReferenceDate: 800_000_000)
        func isFresh(_ kind: WeatherCachePolicy.Kind, afterMinutes minutes: Double) -> Bool {
            policy.isFresh(kind: kind, fetchedAt: fetchedAt, now: fetchedAt.addingTimeInterval(minutes * 60))
        }
        #expect(policy.maxAge(for: .current) == 30 * 60)
        #expect(policy.maxAge(for: .hourly) == 60 * 60)
        #expect(policy.maxAge(for: .daily) == 3 * 60 * 60)

        #expect(isFresh(.current, afterMinutes: 0))
        #expect(isFresh(.current, afterMinutes: 29.9))
        #expect(!isFresh(.current, afterMinutes: 30))
        #expect(isFresh(.hourly, afterMinutes: 59.9))
        #expect(!isFresh(.hourly, afterMinutes: 60))
        #expect(isFresh(.daily, afterMinutes: 179.9))
        #expect(!isFresh(.daily, afterMinutes: 180))
        // 系统时间往回调过：取得时间在“现在”之后，算过期。
        #expect(!isFresh(.daily, afterMinutes: -1))
    }

    @Test func artworkFallsBackFromNightToDay() {
        #expect(WeatherArtwork.candidateImageNames(category: .clear, isDaylight: true) == ["weather-clear-day"])
        #expect(WeatherArtwork.candidateImageNames(category: .clear, isDaylight: false) == [
            "weather-clear-night", "weather-clear-day",
        ])
        #expect(WeatherArtwork.candidateImageNames(category: .partlyCloudy, isDaylight: false) == [
            "weather-partly-cloudy-night", "weather-partly-cloudy-day",
        ])
        #expect(WeatherArtwork.candidateImageNames(category: .heavyRain, isDaylight: true) == ["weather-heavy-rain-day"])
        #expect(WeatherArtwork.candidateImageNames(category: nil, isDaylight: true) == ["weather-unavailable"])
        #expect(WeatherArtwork.candidateImageNames(category: nil, isDaylight: false) == ["weather-unavailable"])
        for category in WeatherCategory.allCases {
            #expect(WeatherArtwork.candidateImageNames(category: category, isDaylight: false).last
                == "weather-\(category.assetKey)-day")
        }
    }

    @Test func valueTypesRoundTripThroughJSON() throws {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let snapshot = WeatherSnapshot(
            locationKey: "31.23,121.47",
            fetchedAt: base,
            current: WeatherCurrent(
                date: base, condition: .drizzle, isDaylight: true, temperature: 21.5, apparentTemperature: 22.25
            ),
            hourly: [
                WeatherHourlyForecast(
                    date: base, condition: .heavyRain, isDaylight: true, temperature: 20, apparentTemperature: 19.5,
                    precipitationChance: 0.8, precipitationAmount: 6.5
                ),
                WeatherHourlyForecast(
                    date: base.addingTimeInterval(3600), condition: .cloudy, isDaylight: false, temperature: 18,
                    apparentTemperature: 18, precipitationChance: 0.1, precipitationAmount: nil
                ),
            ],
            daily: [
                WeatherDailyForecast(
                    date: base, condition: .rain, highTemperature: 24, lowTemperature: 16,
                    sunrise: base.addingTimeInterval(-3600), sunset: base.addingTimeInterval(36000),
                    precipitationChance: 0.6, snowfallAmount: nil
                ),
                WeatherDailyForecast(
                    date: base.addingTimeInterval(86400), condition: .snow, highTemperature: -1, lowTemperature: -8,
                    sunrise: nil, sunset: nil, precipitationChance: 0.9, snowfallAmount: 12
                ),
            ],
            minutes: [WeatherMinuteForecast(date: base, precipitationIntensity: 0.4, precipitationChance: 0.5)]
        )
        let decoded = try JSONDecoder().decode(WeatherSnapshot.self, from: JSONEncoder().encode(snapshot))
        #expect(decoded == snapshot)
        #expect(decoded.current.category == .lightRain)
        #expect(decoded.hourly.map(\.category) == [.heavyRain, .cloudy])
        #expect(decoded.daily[1].sunrise == nil && decoded.daily[1].snowfallAmount == 12)

        var withoutMinutes = snapshot
        withoutMinutes.minutes = nil
        let decodedWithoutMinutes = try JSONDecoder().decode(
            WeatherSnapshot.self, from: JSONEncoder().encode(withoutMinutes)
        )
        #expect(decodedWithoutMinutes == withoutMinutes)

        let habit = WeatherHabit(
            scene: .muggyNight, genrePlayCounts: ["R&B/Soul": 8], artistPlayCounts: ["Cora": 2], totalRecords: 31
        )
        #expect(try JSONDecoder().decode(WeatherHabit.self, from: JSONEncoder().encode(habit)) == habit)
    }
}
