import Foundation
import Testing
@testable import MusicMateCore

/// FR-WX-05：每日推荐的当天天气字段与页顶说明。
struct DailyMixWeatherTests {
    private static let rainyDay = DailyMixWeather(scene: .rainy, summary: "今天小雨转阴")
    private static let generatedAt = Date(timeIntervalSince1970: 1_800_000_000)

    private static func item(_ n: Int, weatherReason: String? = nil) -> DailyMixItem {
        DailyMixItem(
            track: TrackRef(catalogId: "c\(n)")!, title: "Song \(n)", artistName: "Artist \(n)", isInLibrary: false,
            source: .chart, weatherReason: weatherReason
        )
    }

    private static func mix(_ items: [DailyMixItem], weather: DailyMixWeather?) -> DailyMix {
        DailyMix(day: "2027-01-15", generatedAt: generatedAt, items: items, note: .coldStart, weather: weather)
    }

    private static func keys(_ data: Data) throws -> Set<String> {
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return Set(object?.keys.map { $0 } ?? [])
    }

    @Test func weatherRoundTrips() throws {
        let mix = Self.mix([Self.item(1, weatherReason: "适合雨天")], weather: Self.rainyDay)
        let data = try JSONEncoder().encode(mix)
        #expect(try JSONDecoder().decode(DailyMix.self, from: data) == mix)
        #expect(try Self.keys(data) == ["day", "generatedAt", "items", "note", "weather"])
    }

    /// 没有当天天气时不写这个键，编码与 1.3 相同。
    @Test func nilWeatherIsNotWritten() throws {
        let mix = Self.mix([Self.item(1)], weather: nil)
        let data = try JSONEncoder().encode(mix)
        #expect(try Self.keys(data) == ["day", "generatedAt", "items", "note"])
        #expect(try JSONDecoder().decode(DailyMix.self, from: data) == mix)
    }

    /// 1.3 写的缓存（没有 weather 键）读出为 nil。
    @Test func oldCacheDecodesWithoutWeather() throws {
        let json = #"{"day":"2027-01-15","generatedAt":0,"items":[],"note":"coldStart"}"#
        let mix = try JSONDecoder().decode(DailyMix.self, from: Data(json.utf8))
        #expect(mix.weather == nil)
        #expect(mix.weatherHeadline == nil)
        #expect(mix == DailyMix(
            day: "2027-01-15", generatedAt: Date(timeIntervalSinceReferenceDate: 0), items: [], note: .coldStart
        ))
    }

    /// 以后新版本写进缓存的情境（这一版不认识）只让天气为 nil，当天的推荐照常读出、不重新生成。
    @Test func unknownSceneOnlyDropsWeather() throws {
        let json = #"{"day":"2027-01-15","generatedAt":0,"items":[],"note":"coldStart","weather":{"scene":"hailstorm","summary":"今天冰雹"}}"#
        let mix = try JSONDecoder().decode(DailyMix.self, from: Data(json.utf8))
        #expect(mix.weather == nil)
        #expect(mix.day == "2027-01-15")
        #expect(mix.note == .coldStart)
    }

    @Test func headlineAddsTheSceneOnlyWhenSongsCarryWeatherReasons() {
        let withReason = Self.mix([Self.item(1), Self.item(2, weatherReason: "适合雨天")], weather: Self.rainyDay)
        #expect(withReason.weatherHeadline == "今天小雨转阴 · 多了些适合雨天的歌")
        let cold = Self.mix(
            [Self.item(1, weatherReason: "适合寒冷天气")], weather: DailyMixWeather(scene: .cold, summary: "今天晴")
        )
        #expect(cold.weatherHeadline == "今天晴 · 多了些适合寒冷天气的歌")
        let withoutReason = Self.mix([Self.item(1), Self.item(2)], weather: Self.rainyDay)
        #expect(withoutReason.weatherHeadline == "今天小雨转阴")
        #expect(Self.mix([Self.item(1, weatherReason: "适合雨天")], weather: nil).weatherHeadline == nil)
    }
}
