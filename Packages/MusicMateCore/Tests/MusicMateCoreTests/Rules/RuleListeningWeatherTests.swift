import Foundation
import Testing
@testable import MusicMateCore

/// FR-WX-07：智能歌单的"收听时天气"条件：三值求值、与其他条件 AND 组合、编码与旧版本兼容、显示文字。
struct RuleListeningWeatherTests {
    private typealias F = RulesFixture
    private let now = RulesFixture.now

    /// `ref` 的一条收听记录；`scene` 为 nil 表示没有天气（1.4 之前的记录或当时没有天气）。
    private func event(_ ref: TrackRef, _ scene: WeatherScene?, endReason: ListeningEndReason = .completed) -> ListeningEvent {
        ListeningEvent(
            track: ref,
            startAt: F.daysAgo(1),
            observedSeconds: 180,
            endReason: endReason,
            weather: scene.map { ListeningWeather(scene: $0, isDaylight: true, temperatureBand: .comfortable) }
        )
    }

    private func events(_ ref: TrackRef, _ scene: WeatherScene?, count: Int) -> [ListeningEvent] {
        Array(repeating: event(ref, scene), count: count)
    }

    @Test func sceneCountsMatchAndRecordsWithoutWeatherMakeUnknown() {
        let tracks = (1...6).map { F.track($0) }
        let log = events(F.ref(1), .rainy, count: 3)                                        // 够 3 次 → 匹配
            + events(F.ref(2), .rainy, count: 1) + events(F.ref(2), nil, count: 2)          // 1 + 2 条没天气 → 未知
            + events(F.ref(3), .rainy, count: 1) + events(F.ref(3), nil, count: 1)
            + events(F.ref(3), .sunny, count: 4)                                            // 1 + 1 < 3，晴天不算 → 不匹配
            + events(F.ref(5), nil, count: 3)                                               // 全是旧记录 → 未知
            + events(F.ref(6), .rainy, count: 2) + [event(F.ref(6), .rainy, endReason: .skipped)]  // 跳过的也算 → 匹配
            + events(F.ref(99), .rainy, count: 5)                                           // 对不上资料库 → 不计
        let context = RuleEvaluationContext(events: log, library: tracks)
        #expect(context.playCount(of: F.ref(1), in: .rainy) == 3)
        #expect(context.playCount(of: F.ref(3), in: .sunny) == 4)
        #expect(context.playCountWithoutWeather(of: F.ref(2)) == 2)
        #expect(context.playCount(of: F.ref(4), in: .rainy) == 0)
        #expect(context.playCount(of: F.ref(99), in: .rainy) == 0)

        let result = RuleEvaluator.evaluate(
            predicates: [.playedInScene(.rainy, atLeast: 3)], tracks: tracks, now: now, context: context
        )
        #expect(result.matched.map(\.ref) == [F.ref(1), F.ref(6)])
        #expect(result.unknown.map(\.track.ref) == [F.ref(2), F.ref(5)])
        #expect(result.unknown.map(\.unknownPredicateIndices) == [[0], [0]])
        #expect(result.notMatchedCount == 2)
        #expect(result.unknownCountsByPredicate == [2])
        #expect(result.warnings.isEmpty)

        // 单首求值：恰好够数算匹配；差额补不上 → 不匹配；其他情境照样计数。
        #expect(RulePredicate.playedInScene(.rainy, atLeast: 1).evaluate(tracks[1], now: now, context: context) == .match)
        #expect(RulePredicate.playedInScene(.rainy, atLeast: 3).evaluate(tracks[1], now: now, context: context) == .unknown)
        #expect(RulePredicate.playedInScene(.rainy, atLeast: 4).evaluate(tracks[1], now: now, context: context) == .noMatch)
        #expect(RulePredicate.playedInScene(.sunny, atLeast: 4).evaluate(tracks[2], now: now, context: context) == .match)
    }

    /// 从曲库播放的记录（只带 catalogId）也记到资料库里的同一首歌。
    @Test func eventsMatchLibraryTracksByCatalogID() throws {
        var track = F.track(7)
        track.ref = F.ref(7, catalog: "c.7")
        let catalogOnly = try #require(TrackRef(libraryId: nil, catalogId: "c.7", isrc: nil))
        let context = RuleEvaluationContext(events: events(catalogOnly, .sunset, count: 2), library: [track])
        #expect(context.playCount(of: track.ref, in: .sunset) == 2)
        #expect(RulePredicate.playedInScene(.sunset, atLeast: 2).evaluate(track, now: now, context: context) == .match)
    }

    @Test func emptyContextMatchesNothing() {
        let tracks = (1...3).map { F.track($0) }
        let predicates: [RulePredicate] = [.playedInScene(.snowy, atLeast: 1)]
        let withoutContext = RuleEvaluator.evaluate(predicates: predicates, tracks: tracks, now: now)
        #expect(withoutContext.matched.isEmpty)
        #expect(withoutContext.unknown.isEmpty)
        #expect(withoutContext.notMatchedCount == 3)
        #expect(RulePredicate.playedInScene(.snowy, atLeast: 1).evaluate(tracks[0], now: now) == .noMatch)

        #expect(RuleEvaluationContext.empty.isEmpty)
        #expect(RuleEvaluationContext(events: [ListeningEvent](), library: tracks) == .empty)
        // 只有对不上资料库的记录时同样为空。
        let unmatched = RuleEvaluationContext(events: events(F.ref(42), .snowy, count: 2), library: tracks)
        #expect(unmatched.isEmpty)
        #expect(RuleEvaluator.evaluate(predicates: predicates, tracks: tracks, now: now, context: unmatched).notMatchedCount == 3)

        // 不带上下文的旧接口对其他条件照旧。
        let rule = SmartRule(title: "流行", predicates: [.genre(.equals, "Pop")], createdAt: now)
        #expect(RuleEvaluator.evaluate(rule, tracks: tracks, now: now).matchedCount == 3)
    }

    /// 与其他条件 AND：任一不匹配 → 不匹配（优先于未知）；否则任一未知 → 未知，并记下是哪些条件。
    @Test func unknownWeatherPropagatesThroughAnd() {
        let tracks = [
            F.track(1, genres: ["Pop"], playCount: 5),    // 都满足 → 匹配
            F.track(2, genres: ["Pop"], playCount: nil),  // 天气差额靠旧记录 + 播放次数未知 → 未知 [1, 2]
            F.track(3, genres: ["Jazz"], playCount: nil), // 流派不匹配 → 不匹配
            F.track(4, genres: ["Pop"], playCount: 5),    // 没有收听记录 → 不匹配
            F.track(5, genres: ["Pop"], playCount: nil),  // 天气满足、播放次数未知 → 未知 [2]
        ]
        let log = events(F.ref(1), .night, count: 2)
            + events(F.ref(2), .night, count: 1) + events(F.ref(2), nil, count: 1)
            + events(F.ref(3), .night, count: 1) + events(F.ref(3), nil, count: 1)
            + events(F.ref(5), .night, count: 2)
        let predicates: [RulePredicate] = [
            .genre(.equals, "Pop"), .playedInScene(.night, atLeast: 2), .playCount(.greaterThanOrEqual, 1),
        ]
        let result = RuleEvaluator.evaluate(
            predicates: predicates, tracks: tracks, now: now, context: RuleEvaluationContext(events: log, library: tracks)
        )
        #expect(result.matched.map(\.ref) == [F.ref(1)])
        #expect(result.unknown.map(\.track.ref) == [F.ref(2), F.ref(5)])
        #expect(result.unknown.map(\.unknownPredicateIndices) == [[1, 2], [2]])
        #expect(result.notMatchedCount == 2)
        #expect(result.unknownCountsByPredicate == [0, 1, 2])
        #expect(result.warnings == [.playCountMayBeMissing(predicateIndices: [2])])
    }

    @Test func minimumBelowOneIsInvalidAndBlocks() {
        let tracks = [F.track(1)]
        let context = RuleEvaluationContext(events: events(F.ref(1), .rainy, count: 3), library: tracks)
        let invalid = RulePredicate.playedInScene(.rainy, atLeast: 0)
        #expect(!invalid.isValid)
        #expect(RulePredicate.playedInScene(.rainy, atLeast: 1).isValid)
        #expect(invalid.field == .listeningWeather)
        let result = RuleEvaluator.evaluate(predicates: [invalid], tracks: tracks, now: now, context: context)
        #expect(result.unknownCount == 1)
        #expect(result.warnings == [.invalidPredicate(index: 0)])
        #expect(result.warnings.allSatisfy { $0.isBlocking })
    }

    @Test func codableRoundTripOfEveryScene() throws {
        let predicates = WeatherScene.allCases.enumerated().map { RulePredicate.playedInScene($1, atLeast: $0 + 1) }
        let data = try JSONEncoder().encode(predicates)
        #expect(try JSONDecoder().decode([RulePredicate].self, from: data) == predicates)

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(RulePredicate.playedInScene(.muggyNight, atLeast: 5)), as: UTF8.self)
        #expect(json == #"{"kind":"listeningWeather","op":"playedAtLeast","scene":"muggyNight","value":5}"#)

        // 整份规则往返（与其他条件混排）。
        let rule = SmartRule(
            title: "雨天常听", predicates: [.genre(.equals, "Pop"), .playedInScene(.rainy, atLeast: 3)], createdAt: now
        )
        let decoded = try JSONDecoder().decode(SmartRule.self, from: JSONEncoder().encode(rule))
        #expect(decoded.predicates == rule.predicates)
    }

    /// 旧版本读到新条件：不认识的 kind 解码为 unsupported、原样写回，不连累同一份规则里的其他条件。
    /// 用一个本版本也不认识的 kind 模拟 1.4 之前的版本读到 listeningWeather；不认识的情境、字段不全同理。
    @Test func unknownKindsAndScenesDecodeAsUnsupported() throws {
        let json = #"""
        [
            {"kind":"listenedWithFriends","op":"atLeast","friend":"A","value":2},
            {"kind":"listeningWeather","op":"playedAtLeast","scene":"sandstorm","value":2},
            {"kind":"listeningWeather","op":"playedAtLeast","scene":"rainy"},
            {"kind":"listeningWeather","op":"playedAtMost","scene":"rainy","value":2},
            {"kind":"listeningWeather","op":"playedAtLeast","scene":"rainy","value":2}
        ]
        """#
        let decoded = try JSONDecoder().decode([RulePredicate].self, from: Data(json.utf8))
        #expect(decoded.count == 5)
        #expect(decoded.prefix(4).allSatisfy { $0.field == .unsupported && !$0.isValid })
        let kinds = decoded.prefix(4).map { predicate -> String? in
            guard case .unsupported(let unsupported) = predicate else { return nil }
            return unsupported.kind
        }
        #expect(kinds == ["listenedWithFriends", "listeningWeather", "listeningWeather", "listeningWeather"])
        #expect(decoded[4] == .playedInScene(.rainy, atLeast: 2))

        // 原样写回。
        let original = try JSONDecoder().decode([RuleJSONValue].self, from: Data(json.utf8))
        let rewritten = try JSONDecoder().decode([RuleJSONValue].self, from: JSONEncoder().encode(decoded))
        #expect(rewritten == original)

        // 不认识的条件对所有歌都是未知，并阻断保存与同步。
        let result = RuleEvaluator.evaluate(predicates: Array(decoded.prefix(1)), tracks: [F.track(1)], now: now)
        #expect(result.unknownCount == 1)
        #expect(result.warnings == [.unsupportedPredicate(index: 0)])
    }

    @Test func displayTextUsesScenePhrase() {
        #expect(RulePredicate.playedInSceneText(.rainy, atLeast: 5) == "在雨天播放过不少于 5 次")
        #expect(RulePredicate.playedInSceneText(.cold, atLeast: 3) == "在寒冷天气播放过不少于 3 次")
        #expect(RulePredicate.playedInSceneText(.muggyNight, atLeast: 1) == "在闷热的夜晚播放过不少于 1 次")
        #expect(SelectionDraftValidator.describe(.playedInScene(.rainy, atLeast: 5)) == "在雨天播放过不少于 5 次")
    }
}
