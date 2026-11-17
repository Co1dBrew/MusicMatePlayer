import Foundation
import Testing
@testable import MusicMateCore

/// 天气情境卡片（FR-WX-11，如“雨天常听”）。夹具：资料库曲目按编号生成；记录都在 now 之前一天。
struct LocalRecommenderWeatherTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let yesterday = now.addingTimeInterval(-86_400)

    private static func ref(_ n: Int) -> TrackRef { TrackRef(libraryId: "i.\(n)", catalogId: "c\(n)")! }

    private static func track(_ n: Int, artist: String, playCount: Int? = nil) -> RuleTrack {
        RuleTrack(ref: ref(n), title: String(format: "Song %05d", n), artistName: artist, playCount: playCount)
    }

    private static func plays(
        _ ref: TrackRef, _ count: Int, _ scene: WeatherScene?, _ reason: ListeningEndReason = .completed
    ) -> [ListeningEvent] {
        let weather = scene.map { ListeningWeather(scene: $0, isDaylight: true, temperatureBand: .comfortable) }
        let event = ListeningEvent(track: ref, startAt: yesterday, observedSeconds: 200, endReason: reason, weather: weather)
        return Array(repeating: event, count: count)
    }

    /// 默认参数，但日志门槛降到 1 条，便于小夹具。
    private static func config() -> LocalRecommendationConfig {
        var config = LocalRecommendationConfig()
        config.minimumEventCount = 1
        return config
    }

    private static func isScene(_ kind: LocalRecommendationKind) -> Bool {
        if case .weatherScene = kind { return true }
        return false
    }

    private static func sceneCards(_ result: LocalRecommendationResult) -> [LocalRecommendationCard] {
        result.cards.filter { isScene($0.kind) }
    }

    private static func recommend(
        _ events: [ListeningEvent], _ library: [RuleTrack], current: WeatherScene? = nil
    ) -> LocalRecommendationResult {
        LocalRecommender.recommend(events: events, library: library, now: now, currentScene: current, config: config())
    }

    @Test func needsTenRecordsInTheScene() throws {
        let library = [Self.track(1, artist: "A"), Self.track(2, artist: "B")]
        // 9 条雨天记录：跳过的、对应不到资料库的也算“听过”。
        let nine = Self.plays(Self.ref(1), 7, .rainy) + Self.plays(Self.ref(2), 1, .rainy, .skipped)
            + Self.plays(TrackRef(catalogId: "x.1")!, 1, .rainy)
        let below = Self.recommend(nine, library)
        #expect(Self.sceneCards(below).isEmpty)
        #expect(below.skipped.first { $0.kind == .weatherScene(.rainy) }?.reason == "你在雨天听过 9 次，不足 10 次。")

        let result = Self.recommend(nine + Self.plays(Self.ref(1), 1, .rainy), library)
        let card = try #require(result.cards.first { $0.kind == .weatherScene(.rainy) })
        #expect(Self.sceneCards(result).count == 1)
        #expect(card.title == "雨天常听")
        #expect(card.reason == "你在雨天听过 10 次")
        #expect(card.source == .localRules)
        #expect(card.source.label == "根据本地规则")
        // 歌 2 在雨天只被跳过：完成率 0，不进；B 也不用来补足。
        #expect(card.tracks == [Self.ref(1)])
        #expect(card.stats == .weatherScene(.init(scene: .rainy, playCount: 10, completedCount: 9, trackCount: 1, artistCount: 1)))
        #expect(card.id == .weatherScene(.rainy))
    }

    @Test func picksHighCompletionSongsThenFillsFromHighCompletionArtists() throws {
        let library = [
            Self.track(1, artist: "A"), Self.track(2, artist: "A"), Self.track(3, artist: "B"),
            Self.track(4, artist: "A", playCount: 5), Self.track(5, artist: "A"), Self.track(6, artist: "C"),
        ]
        let events = Self.plays(Self.ref(1), 6, .rainy)
            + Self.plays(Self.ref(2), 3, .rainy, .skipped) + Self.plays(Self.ref(2), 1, .rainy) // 25%：不进
            + Self.plays(Self.ref(3), 1, .rainy)
            + Self.plays(Self.ref(6), 2, .rainy, .switched)                                     // C 0%：不补
            + Self.plays(Self.ref(5), 3, nil)                                                   // 没有天气：不算雨天
        let card = try #require(Self.recommend(events, library).cards.first { $0.kind == .weatherScene(.rainy) })
        #expect(card.reason == "你在雨天听过 13 次")
        // 先按雨天收听次数：1（6 次）、3（1 次）；再用 A（10 次、70%）在雨天没听过的资料库歌补足：4（播放次数已知）、5。
        #expect(card.tracks == [Self.ref(1), Self.ref(3), Self.ref(4), Self.ref(5)])
        #expect(!card.tracks.contains(Self.ref(2)))
        #expect(!card.tracks.contains(Self.ref(6)))
    }

    @Test func currentSceneComesFirstAndAtMostTwoSceneCards() {
        let library = (1...3).map { Self.track($0, artist: "Artist \($0)") }
        let events = Self.plays(Self.ref(1), 12, .rainy) + Self.plays(Self.ref(2), 15, .snowy)
            + Self.plays(Self.ref(3), 11, .sunny)

        // 没有当前天气：按收听次数取前两个情境，排在规则卡片之后；第三个记入跳过。
        let plain = Self.recommend(events, library)
        #expect(Array(plain.cards.suffix(2)).map(\.kind) == [.weatherScene(.snowy), .weatherScene(.rainy)])
        #expect(Self.sceneCards(plain).count == 2)
        #expect(plain.cards.count > 2)
        #expect(plain.skipped.first { $0.kind == .weatherScene(.sunny) }?.reason.contains("最多 2 张") == true)

        // 当前是晴天：晴天卡片（次数最少）也入选，并排在所有卡片最前面；另一张按次数取雪天，排在最后。
        let sunny = Self.recommend(events, library, current: .sunny)
        #expect(sunny.cards.first?.kind == .weatherScene(.sunny))
        #expect(sunny.cards.first?.reason == "你在晴天听过 11 次")
        #expect(sunny.cards.last?.kind == .weatherScene(.snowy))
        #expect(Self.sceneCards(sunny).count == 2)
        #expect(sunny.skipped.contains { $0.kind == .weatherScene(.rainy) })
        // 规则卡片保持原顺序，夹在中间。
        let middle = sunny.cards.dropFirst().dropLast().map(\.kind)
        #expect(!middle.isEmpty)
        #expect(middle == plain.cards.dropLast(2).map(\.kind))

        // 当前情境没有记录：与没有当前天气相同。
        #expect(Self.recommend(events, library, current: .foggy).cards == plain.cards)
    }

    @Test func noSceneCardWithoutEnoughData() {
        let library = [Self.track(1, artist: "A")]
        // 10 条雨天记录都跳过，或都对应不到资料库：不出卡，不编造。
        for events in [Self.plays(Self.ref(1), 10, .rainy, .skipped), Self.plays(TrackRef(catalogId: "x.1")!, 10, .rainy)] {
            let result = Self.recommend(events, library)
            #expect(Self.sceneCards(result).isEmpty)
            #expect(result.skipped.first { $0.kind == .weatherScene(.rainy) }?.reason.hasPrefix("你在雨天听过 10 次，但") == true)
        }
        // 没有带天气的记录：没有情境卡片，也不记跳过。
        let plain = Self.recommend(Self.plays(Self.ref(1), 20, nil), library)
        #expect(Self.sceneCards(plain).isEmpty)
        #expect(!plain.skipped.contains { Self.isScene($0.kind) })
        // 默认门槛下日志不足 20 条：整页不出卡，情境卡也不例外。
        let few = LocalRecommender.recommend(events: Self.plays(Self.ref(1), 12, .rainy), library: library, now: Self.now)
        #expect(few.cards.isEmpty)
    }

    @Test func kindKeepsItsStringForm() throws {
        #expect(LocalRecommendationKind.recentArtist.rawValue == "recentArtist")
        #expect(LocalRecommendationKind.weatherScene(.rainy).rawValue == "weatherScene.rainy")
        #expect(LocalRecommendationKind(rawValue: "weatherScene.snowy") == .weatherScene(.snowy))
        #expect(LocalRecommendationKind(rawValue: "weatherScene.hail") == nil)
        let kinds: [LocalRecommendationKind] = [.exploration, .weatherScene(.night)]
        let data = try JSONEncoder().encode(kinds)
        #expect(String(decoding: data, as: UTF8.self) == #"["exploration","weatherScene.night"]"#)
        #expect(try JSONDecoder().decode([LocalRecommendationKind].self, from: data) == kinds)
    }
}
