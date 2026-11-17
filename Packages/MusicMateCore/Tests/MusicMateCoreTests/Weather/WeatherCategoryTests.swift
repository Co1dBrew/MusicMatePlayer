import Foundation
import Testing
@testable import MusicMateCore

struct WeatherCategoryTests {
    /// WeatherKit（iOS 27.2 SDK）全部 34 个天气状况与 unknown 的归类，逐个列出。
    private static let expected: [WeatherConditionCode: WeatherCategory] = [
        .clear: .clear, .mostlyClear: .clear, .hot: .clear, .frigid: .clear,
        .partlyCloudy: .partlyCloudy,
        .mostlyCloudy: .cloudy, .cloudy: .cloudy, .unknown: .cloudy,
        .foggy: .fog, .haze: .fog, .smoky: .fog, .blowingDust: .fog,
        .drizzle: .lightRain, .rain: .lightRain, .sunShowers: .lightRain,
        .heavyRain: .heavyRain, .tropicalStorm: .heavyRain, .hurricane: .heavyRain,
        .isolatedThunderstorms: .thunderstorm, .scatteredThunderstorms: .thunderstorm,
        .thunderstorms: .thunderstorm, .strongStorms: .thunderstorm,
        .snow: .snow, .flurries: .snow, .sunFlurries: .snow, .heavySnow: .snow, .blizzard: .snow,
        .blowingSnow: .snow,
        .sleet: .sleet, .freezingRain: .sleet, .freezingDrizzle: .sleet, .hail: .sleet, .wintryMix: .sleet,
        .breezy: .windy, .windy: .windy,
    ]

    @Test func expectationsCoverEveryCondition() {
        #expect(WeatherConditionCode.allCases.count == 35)
        #expect(Set(Self.expected.keys) == Set(WeatherConditionCode.allCases))
        // 10 类情境都有状况归进来。
        #expect(Set(Self.expected.values) == Set(WeatherCategory.allCases))
    }

    @Test(arguments: WeatherConditionCode.allCases)
    func classifiesCondition(_ condition: WeatherConditionCode) {
        #expect(WeatherCategory(condition: condition) == Self.expected[condition])
    }

    @Test func categoryNamesFollowTheArtworkSpec() {
        #expect(WeatherCategory.allCases.map(\.assetKey) == [
            "clear", "partly-cloudy", "cloudy", "fog", "light-rain", "heavy-rain", "thunderstorm", "snow", "sleet",
            "windy",
        ])
        #expect(WeatherCategory.allCases.map(\.rawValue) == WeatherCategory.allCases.map(\.assetKey))
        #expect(WeatherCategory.allCases.map(\.displayName) == [
            "晴", "少云", "多云 / 阴", "雾霾", "小雨", "大雨", "雷暴", "雪", "雨夹雪", "大风",
        ])
    }

    @Test func conditionCodesUseCaseNamesAndDecodeUnknownValuesAsUnknown() throws {
        let encoded = try JSONEncoder().encode([WeatherConditionCode.blowingDust, .unknown])
        #expect(String(decoding: encoded, as: UTF8.self) == #"["blowingDust","unknown"]"#)
        let decoded = try JSONDecoder().decode([WeatherConditionCode].self, from: Data(#"["rain","acidRain"]"#.utf8))
        #expect(decoded == [.rain, .unknown])
    }

    @Test func temperatureBandBoundaries() {
        let cases: [(Double, TemperatureBand)] = [
            (-40, .frigid), (-0.1, .frigid),
            (0, .cold), (9.9, .cold),
            (10, .comfortable), (24.9, .comfortable),
            (25, .hot), (32, .hot),
            (32.1, .scorching), (45, .scorching),
        ]
        for (celsius, band) in cases {
            #expect(TemperatureBand(apparentTemperature: celsius) == band, "\(celsius)°C")
        }
        #expect(TemperatureBand(apparentTemperature: .nan) == .comfortable)
        #expect(TemperatureBand.allCases.map(\.displayName) == ["严寒", "冷", "舒适", "热", "酷热"])
    }

    @Test func currentWeatherCategoryDefaultsToConditionButCanBeOverridden() {
        let dusty = WeatherCurrent(
            date: .distantPast, condition: .blowingDust, isDaylight: true, temperature: 30, apparentTemperature: 33
        )
        #expect(dusty.category == .fog)
        #expect(dusty.temperatureBand == .scorching)

        let overridden = WeatherCurrent(
            date: .distantPast, condition: .clear, category: .thunderstorm, isDaylight: false, temperature: 5,
            apparentTemperature: -1
        )
        #expect(overridden.category == .thunderstorm)
        #expect(overridden.temperatureBand == .frigid)
    }
}
