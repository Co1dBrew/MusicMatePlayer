import Foundation
import Testing
@testable import MusicMateCore

struct WeatherSceneTests {
    /// 当天日出 06:00、日落 18:00（相对时间，与时区无关）。
    private let sunrise = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var sunset: Date { sunrise.addingTimeInterval(12 * 3600) }
    private var noon: Date { sunrise.addingTimeInterval(6 * 3600) }
    private var midnight: Date { sunrise.addingTimeInterval(-6 * 3600) }

    private func minutes(_ value: Double, from date: Date) -> Date {
        date.addingTimeInterval(value * 60)
    }

    private func scenes(
        _ category: WeatherCategory, daylight: Bool, feelsLike: Double = 18, at now: Date, knownSun: Bool = true
    ) -> [WeatherScene] {
        let current = WeatherCurrent(
            date: now, condition: .unknown, category: category, isDaylight: daylight, temperature: feelsLike,
            apparentTemperature: feelsLike
        )
        let result = WeatherSceneMatcher.scenes(
            for: current, now: now, sunrise: knownSun ? sunrise : nil, sunset: knownSun ? sunset : nil
        )
        let primary = WeatherSceneMatcher.primaryScene(
            for: current, now: now, sunrise: knownSun ? sunrise : nil, sunset: knownSun ? sunset : nil
        )
        #expect(result.first == primary)
        return result
    }

    @Test func namesAndPriorityOrder() {
        #expect(WeatherScene.allCases.map(\.rawValue) == [
            "rainy", "snowy", "sunny", "overcast", "foggy", "windy", "muggyNight", "cold", "earlyMorning", "sunset",
            "night",
        ])
        #expect(WeatherScene.allCases.map(\.displayName) == [
            "雨天", "雪天", "晴天", "阴天", "雾天", "大风天", "闷热夜晚", "寒冷", "清晨", "日落时分", "夜晚",
        ])
        #expect(WeatherScene.allCases.map(\.phraseName) == [
            "雨天", "雪天", "晴天", "阴天", "雾天", "大风天", "闷热的夜晚", "寒冷天气", "清晨", "日落时分", "夜晚",
        ])
        #expect(WeatherMapping.reasonText(for: .cold) == "适合寒冷天气")
        #expect(WeatherScene.priorityOrder.count == WeatherScene.allCases.count)
        #expect(Set(WeatherScene.priorityOrder) == Set(WeatherScene.allCases))
    }

    // MARK: 情境表每一行

    @Test func rainRowCoversLightRainHeavyRainAndThunderstorms() {
        for category in [WeatherCategory.lightRain, .heavyRain, .thunderstorm] {
            #expect(scenes(category, daylight: true, at: noon) == [.rainy], "\(category)")
            #expect(scenes(category, daylight: false, at: midnight) == [.rainy, .night], "\(category)")
        }
    }

    @Test func snowRowCoversSnowAndSleet() {
        for category in [WeatherCategory.snow, .sleet] {
            #expect(scenes(category, daylight: true, feelsLike: 2, at: noon) == [.snowy], "\(category)")
        }
    }

    @Test func sunnyOnlyInDaylight() {
        #expect(scenes(.clear, daylight: true, at: noon) == [.sunny])
        #expect(scenes(.partlyCloudy, daylight: true, at: noon) == [.sunny])
        #expect(scenes(.clear, daylight: false, at: midnight) == [.night])
        #expect(scenes(.partlyCloudy, daylight: false, at: midnight) == [.night])
    }

    @Test func otherWeatherRows() {
        #expect(scenes(.cloudy, daylight: true, at: noon) == [.overcast])
        // 阴天不分昼夜，且排在夜晚前面。
        #expect(scenes(.cloudy, daylight: false, at: midnight) == [.overcast, .night])
        #expect(scenes(.fog, daylight: true, at: noon) == [.foggy])
        #expect(scenes(.windy, daylight: true, at: noon) == [.windy])
    }

    @Test func muggyNightNeedsNightAndFeelsLikeAtLeast26() {
        #expect(scenes(.clear, daylight: false, feelsLike: 26, at: midnight) == [.muggyNight, .night])
        #expect(scenes(.clear, daylight: false, feelsLike: 25.9, at: midnight) == [.night])
        #expect(scenes(.clear, daylight: true, feelsLike: 30, at: noon) == [.sunny])
    }

    @Test func coldWhenFeelsLikeAtMostZeroDayOrNight() {
        #expect(scenes(.clear, daylight: true, feelsLike: 0, at: noon) == [.cold, .sunny])
        #expect(scenes(.clear, daylight: true, feelsLike: 0.1, at: noon) == [.sunny])
        #expect(scenes(.clear, daylight: false, feelsLike: -5, at: midnight) == [.cold, .night])
    }

    @Test func earlyMorningIsFrom30MinutesBeforeTo90MinutesAfterSunrise() {
        #expect(scenes(.clear, daylight: false, at: minutes(-30, from: sunrise)) == [.earlyMorning])
        #expect(scenes(.clear, daylight: false, at: minutes(-31, from: sunrise)) == [.night])
        #expect(scenes(.clear, daylight: true, at: minutes(90, from: sunrise)) == [.earlyMorning, .sunny])
        #expect(scenes(.clear, daylight: true, at: minutes(91, from: sunrise)) == [.sunny])
    }

    @Test func sunsetIsFrom45MinutesBeforeTo30MinutesAfterSunset() {
        #expect(scenes(.clear, daylight: true, at: minutes(-45, from: sunset)) == [.sunset, .sunny])
        #expect(scenes(.clear, daylight: true, at: minutes(-46, from: sunset)) == [.sunny])
        // 日落后天已黑：在日落时分的时段内不算“夜晚”。
        #expect(scenes(.clear, daylight: false, at: minutes(30, from: sunset)) == [.sunset])
        #expect(scenes(.clear, daylight: false, at: minutes(31, from: sunset)) == [.night])
    }

    // MARK: 优先级

    @Test func priorityConflicts() {
        // 降水与雪 > 日落时分 / 清晨
        #expect(scenes(.lightRain, daylight: true, at: minutes(-10, from: sunset)) == [.rainy, .sunset])
        #expect(scenes(.snow, daylight: false, feelsLike: -4, at: minutes(-20, from: sunrise)) == [
            .snowy, .earlyMorning, .cold,
        ])
        // 日落时分 / 清晨 > 闷热夜晚 / 寒冷
        #expect(scenes(.clear, daylight: true, feelsLike: -5, at: minutes(10, from: sunrise)) == [
            .earlyMorning, .cold, .sunny,
        ])
        #expect(scenes(.clear, daylight: false, feelsLike: 28, at: minutes(15, from: sunset)) == [
            .sunset, .muggyNight,
        ])
        // 闷热夜晚 > 夜晚：夜间 27°C 晴
        #expect(scenes(.clear, daylight: false, feelsLike: 27, at: midnight).first == .muggyNight)
        // 寒冷 > 晴天：白天 -3°C 晴
        #expect(scenes(.clear, daylight: true, feelsLike: -3, at: noon) == [.cold, .sunny])
        // 其余天气 > 夜晚；夜间普通的晴天才是“夜晚”
        #expect(scenes(.fog, daylight: false, at: midnight) == [.foggy, .night])
        #expect(scenes(.clear, daylight: false, feelsLike: 15, at: midnight) == [.night])
        // 几档同时成立时的完整顺序
        #expect(scenes(.fog, daylight: false, feelsLike: -2, at: minutes(10, from: sunset)) == [
            .sunset, .cold, .foggy,
        ])
    }

    @Test func unknownSunTimesDisableEarlyMorningAndSunset() {
        #expect(scenes(.clear, daylight: false, at: minutes(10, from: sunset), knownSun: false) == [.night])
        #expect(scenes(.clear, daylight: true, at: minutes(10, from: sunrise), knownSun: false) == [.sunny])
        #expect(scenes(.lightRain, daylight: true, at: minutes(-10, from: sunset), knownSun: false) == [.rainy])

        // 只知道日出：清晨照常，日落时分不成立。
        let current = WeatherCurrent(
            date: sunset, condition: .clear, isDaylight: false, temperature: 15, apparentTemperature: 15
        )
        #expect(WeatherSceneMatcher.scenes(for: current, now: minutes(5, from: sunset), sunrise: sunrise, sunset: nil)
            == [.night])
        #expect(WeatherSceneMatcher.scenes(for: current, now: minutes(-5, from: sunrise), sunrise: sunrise, sunset: nil)
            == [.earlyMorning])
    }

    @Test func windowsAndThresholdsAreConfigurable() {
        var config = WeatherSceneConfig()
        config.sunsetBeforeSunset = 60 * 60
        config.coldMaximumApparentTemperature = 5
        let current = WeatherCurrent(
            date: sunset, condition: .clear, isDaylight: true, temperature: 4, apparentTemperature: 4
        )
        #expect(WeatherSceneMatcher.scenes(
            for: current, now: minutes(-50, from: sunset), sunrise: sunrise, sunset: sunset, config: config
        ) == [.sunset, .cold, .sunny])
    }
}
