import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 智能歌单的"收听时天气"条件（FR-WX-07）：编辑器增删、预览把未知单列、收听日志关闭时的提示。
@MainActor
struct SmartRuleListeningWeatherTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static func ref(_ index: Int) -> TrackRef {
        TrackRef(libraryId: "i.weather.\(index)")!
    }

    /// 资料库里 4 首歌（下标 0...3）。
    private func makeLibrary() -> LibrarySnapshot {
        let items = (0..<4).map { index in
            TrackItem(
                id: "weather-song-\(index)",
                ref: Self.ref(index),
                title: "歌曲 \(index)",
                artistName: "艺人",
                genreNames: ["Pop"],
                source: .library
            )
        }
        return LibrarySnapshot(items: items, loadedAt: Self.now, isTruncated: false)
    }

    /// 第 `index` 首歌的一条收听记录；`scene` 为 nil 表示没有天气（1.4 之前的记录）。
    private func event(_ index: Int, _ scene: WeatherScene?, daysAgo: Double = 1) -> ListeningEvent {
        ListeningEvent(
            track: Self.ref(index),
            startAt: Self.now.addingTimeInterval(-daysAgo * 86_400),
            observedSeconds: 200,
            endReason: .completed,
            weather: scene.map { ListeningWeather(scene: $0, isDaylight: true, temperatureBand: .comfortable) }
        )
    }

    private func makeModel(
        predicates: [RulePredicate] = [],
        listening: SmartRuleListeningSource = .unavailable
    ) -> SmartRuleEditorModel {
        SmartRuleEditorModel(
            template: predicates.isEmpty ? nil : SmartRule(title: "雨天常听", predicates: predicates),
            listening: listening,
            previewDelay: .zero,
            now: { Self.now }
        )
    }

    @Test func addEditAndRemoveListeningWeatherCondition() {
        #expect(SmartRuleCondition.Field.editable.contains(.listeningWeather))
        #expect(SmartRuleText.fieldName(.listeningWeather) == "收听时天气")
        let model = makeModel()
        model.addCondition(.listeningWeather)
        #expect(model.predicates == [.playedInScene(.rainy, atLeast: 3)])
        #expect(model.warnings.isEmpty)

        model.conditions[0].scene = .snowy
        model.conditions[0].scenePlays = 5
        #expect(model.predicates == [.playedInScene(.snowy, atLeast: 5)])
        #expect(SmartRuleText.describe(model.predicates[0]) == "在雪天播放过不少于 5 次")
        #expect(SmartRuleText.summary(of: model.predicates + [.playCount(.greaterThan, 5)]) == "在雪天播放过不少于 5 次 且 播放次数 > 5")

        model.conditions[0].scenePlays = 0
        #expect(model.hasBlockingWarnings)
        #expect(SmartRuleText.invalidHint(for: model.predicates[0]) == "次数至少为 1")

        // 已保存的条件读回编辑器后不变。
        let restored = SmartRuleCondition(.playedInScene(.cold, atLeast: 7), calendar: .current)
        #expect(restored.field == .listeningWeather)
        #expect(restored.predicate(calendar: .current) == .playedInScene(.cold, atLeast: 7))

        model.removeCondition(id: model.conditions[0].id)
        #expect(model.conditions.isEmpty)
    }

    @Test func previewListsTracksWithoutWeatherSeparately() async throws {
        let events = [
            event(0, .rainy), event(0, .rainy), event(0, .rainy),  // 3 次雨天 → 命中
            event(1, .rainy), event(1, nil), event(1, nil),        // 1 次雨天 + 2 条没天气 → 未知
            event(2, .sunny), event(2, .rainy),                    // 不够 → 不匹配
            event(2, .rainy, daysAgo: 400), event(2, .rainy, daysAgo: 400),  // 超出收听日志保留期，不读
        ]
        let model = makeModel(
            predicates: [.playedInScene(.rainy, atLeast: 3)],
            listening: SmartRuleListeningSource(isEnabled: { true }, events: { since in events.filter { $0.startAt >= since } })
        )
        await model.setLibrary(makeLibrary())
        let evaluation = try #require(model.evaluation)
        #expect(evaluation.matched.map(\.ref) == [Self.ref(0)])
        #expect(evaluation.unknown.map(\.track.ref) == [Self.ref(1)])
        #expect(evaluation.notMatchedCount == 2)
        #expect(SmartRuleText.counts(evaluation) == "命中 1 首 · 未知 1 首 · 不匹配 2 首")
        #expect(model.unknownEntries(limit: 10).map(\.reasons) == [["收听记录缺少天气"]])
        #expect(model.unknownBreakdown() == [
            SmartRuleUnknownBreakdown(predicateIndex: 0, condition: "在雨天播放过不少于 3 次", reason: "收听记录缺少天气", count: 1),
        ])
        #expect(model.listeningLogHint == nil)

        // 改次数后重算（同一份资料库快照沿用已建好的收听上下文）。
        model.conditions[0].scenePlays = 1
        await model.refreshPreview()
        #expect(model.evaluation?.matched.map(\.ref) == [Self.ref(0), Self.ref(1), Self.ref(2)])
        #expect(model.evaluation?.unknownCount == 0)
    }

    @Test func listeningLogOffShowsHintAndMatchesNothing() async throws {
        let events = [event(0, .rainy), event(0, .rainy)]
        let model = makeModel(
            predicates: [.playedInScene(.rainy, atLeast: 1)],
            listening: SmartRuleListeningSource(isEnabled: { false }, events: { _ in events })
        )
        await model.setLibrary(makeLibrary())
        let evaluation = try #require(model.evaluation)
        #expect(evaluation.matchedCount == 0)
        #expect(evaluation.unknownCount == 0)
        #expect(evaluation.notMatchedCount == 4)
        let hint = try #require(model.listeningLogHint)
        #expect(hint.contains("打开收听日志后才会有天气记录"))

        // 没有"收听时天气"条件时不提示。
        model.conditions[0] = SmartRuleCondition(.playCount(.greaterThan, 1), calendar: .current)
        #expect(model.listeningLogHint == nil)
        // 没接上收听日志（默认来源）同样按关闭处理。
        #expect(makeModel(predicates: [.playedInScene(.night, atLeast: 2)]).listeningLogHint != nil)
    }

    @Test func listeningSourceReadsLogOnlyWhenNeeded() async {
        let tracks = makeLibrary().ruleTracks
        let events = [event(0, .night), event(0, .night), event(3, nil)]
        let weather: [RulePredicate] = [.playedInScene(.night, atLeast: 2)]
        let source = SmartRuleListeningSource(isEnabled: { true }, events: { _ in events })
        let built = await source.context(for: weather, tracks: tracks, now: Self.now)
        #expect(built.playCount(of: Self.ref(0), in: .night) == 2)
        #expect(built.playCountWithoutWeather(of: Self.ref(3)) == 1)
        #expect(await source.context(for: [.genre(.equals, "Pop")], tracks: tracks, now: Self.now) == .empty)
        let off = SmartRuleListeningSource(isEnabled: { false }, events: { _ in events })
        #expect(await off.context(for: weather, tracks: tracks, now: Self.now) == .empty)
        #expect(await SmartRuleListeningSource.unavailable.context(for: weather, tracks: tracks, now: Self.now) == .empty)
    }
}
