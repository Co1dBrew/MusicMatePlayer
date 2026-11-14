import Foundation
import Testing
@testable import MusicMateCore

struct RuleEvaluatorTests {
    private typealias F = RulesFixture
    private let now = RulesFixture.now

    /// E2E-08：规则含播放次数条件，播放次数未知的歌列入"未知"，不被当作 0 筛掉或选中。
    @Test func e2e08UnknownPlayCountIsListedNotTreatedAsZero() {
        let rule = SmartRule(
            title: "常听流行", predicates: [.genre(.equals, "Pop"), .playCount(.greaterThanOrEqual, 3)], createdAt: now
        )
        let tracks = [
            F.track(1, genres: ["Pop"], playCount: 10),
            F.track(2, genres: ["Pop"], playCount: nil),
            F.track(3, genres: ["Pop"], playCount: 0),
            F.track(4, genres: ["Jazz"], playCount: nil),
        ]
        let result = RuleEvaluator.evaluate(rule, tracks: tracks, now: now)
        #expect(result.matched.map(\.ref) == [tracks[0].ref])
        #expect(result.unknown.map(\.track.ref) == [tracks[1].ref])
        #expect(result.unknown.map(\.unknownPredicateIndices) == [[1]])
        #expect(result.notMatchedCount == 2)
        #expect(result.unknownCountsByPredicate == [0, 1])
        #expect(result.warnings == [.playCountMayBeMissing(predicateIndices: [1])])

        // 反向条件同样不把 nil 当 0：只有已知为 0 的歌命中。
        let rarelyPlayed = RuleEvaluator.evaluate(predicates: [.playCount(.lessThan, 1)], tracks: tracks, now: now)
        #expect(rarelyPlayed.matched.map(\.ref) == [tracks[2].ref])
        #expect(Set(rarelyPlayed.unknown.map(\.track.ref)) == [tracks[1].ref, tracks[3].ref])
    }

    /// PRD 核心场景："最近 90 天没听且播放次数 > 5"。
    @Test func notPlayedIn90DaysAndPlayedMoreThan5Times() {
        let predicates: [RulePredicate] = [.notPlayedWithinLastDays(90), .playCount(.greaterThan, 5)]
        let tracks = [
            F.track(1, lastPlayed: F.daysAgo(120), playCount: 12),  // 命中
            F.track(2, lastPlayed: F.daysAgo(10), playCount: 12),  // 最近听过
            F.track(3, lastPlayed: F.daysAgo(120), playCount: 5),  // 次数不 > 5
            F.track(4, lastPlayed: nil, playCount: 12),  // 未知 [0]
            F.track(5, lastPlayed: F.daysAgo(200), playCount: nil),  // 未知 [1]
            F.track(6, lastPlayed: nil, playCount: nil),  // 未知 [0, 1]
            F.track(7, lastPlayed: nil, playCount: 2),  // 不匹配优先于未知
            F.track(8, lastPlayed: F.daysAgo(90), playCount: 30),  // 恰好 90 天前：算"90 天内听过"
        ]
        let result = RuleEvaluator.evaluate(predicates: predicates, tracks: tracks, now: now)
        #expect(result.matched.map(\.ref) == [tracks[0].ref])
        #expect(result.unknown.map(\.track.ref) == [tracks[3].ref, tracks[4].ref, tracks[5].ref])
        #expect(result.unknown.map(\.unknownPredicateIndices) == [[0], [1], [0, 1]])
        #expect(result.notMatchedCount == 4)
        #expect(result.totalCount == 8)
        #expect(result.unknownCountsByPredicate == [2, 2])
        #expect(result.warnings == [
            .lastPlayedMayReflectThisDeviceOnly(predicateIndices: [0]),
            .playCountMayBeMissing(predicateIndices: [1]),
        ])
        let blockingWarnings = result.warnings.filter(\.isBlocking)
        #expect(blockingWarnings.isEmpty)
    }

    /// 两个条件各取匹配 / 不匹配 / 未知，9 种组合的 AND 结果与真值表一致。
    @Test func andTruthTableAcrossTracks() {
        let counts: [(Int?, RuleOutcome)] = [(10, .match), (1, .noMatch), (nil, .unknown)]
        let genres: [([String], RuleOutcome)] = [(["Pop"], .match), (["Jazz"], .noMatch), ([], .unknown)]
        let expected: [RuleOutcome] = [.match, .noMatch, .unknown, .noMatch, .noMatch, .noMatch, .unknown, .noMatch, .unknown]
        var tracks: [RuleTrack] = []
        var outcomes: [RuleOutcome] = []
        for (count, countOutcome) in counts {
            for (genreNames, genreOutcome) in genres {
                tracks.append(F.track(tracks.count + 1, genres: genreNames, playCount: count))
                outcomes.append(countOutcome.and(genreOutcome))
            }
        }
        #expect(outcomes == expected)

        let result = RuleEvaluator.evaluate(
            predicates: [.playCount(.greaterThan, 5), .genre(.equals, "Pop")], tracks: tracks, now: now
        )
        let matchedRefs = Set(result.matched.map(\.ref))
        let unknownRefs = Set(result.unknown.map(\.track.ref))
        let actual: [RuleOutcome] = tracks.map {
            matchedRefs.contains($0.ref) ? .match : unknownRefs.contains($0.ref) ? .unknown : .noMatch
        }
        #expect(actual == expected)
        #expect(result.unknown.map(\.unknownPredicateIndices) == [[1], [0], [0, 1]])
        #expect(result.notMatchedCount == 5)
    }

    @Test func sampleAndCounts() {
        let tracks = (1...10).map { F.track($0, genres: $0.isMultiple(of: 2) ? ["Pop"] : ["Jazz"]) }
        let result = RuleEvaluator.evaluate(predicates: [.genre(.equals, "pop")], tracks: tracks, now: now)
        #expect(result.matchedCount == 5)
        #expect(result.notMatchedCount == 5)
        #expect(result.unknownCount == 0)
        #expect(result.totalCount == 10)
        #expect(result.sample(limit: 3).map(\.ref) == [tracks[1].ref, tracks[3].ref, tracks[5].ref])
        #expect(result.sample(limit: 50).count == 5)
        #expect(result.sample(limit: 0).isEmpty)
        #expect(result.sample(limit: -1).isEmpty)
        #expect(result.matchedRefs == result.matched.map(\.ref))
        #expect(result.evaluatedAt == now)
    }

    @Test func emptyRuleMatchesEverythingButIsBlocking() {
        let tracks = [F.track(1), F.track(2, playCount: nil)]
        let result = RuleEvaluator.evaluate(predicates: [], tracks: tracks, now: now)
        #expect(result.matchedCount == 2)
        #expect(result.warnings == [.noPredicates])
        #expect(SmartRule(title: "空", predicates: [], createdAt: now).hasBlockingWarnings)
    }

    /// 规则只对资料库条目求值：没有 libraryId 的曲库条目被跳过。
    @Test func nonLibraryTracksAreSkipped() throws {
        let catalogOnly = RuleTrack(
            ref: try #require(TrackRef(catalogId: "123")), title: "x", artistName: "A", genreNames: ["Pop"], playCount: 3
        )
        let result = RuleEvaluator.evaluate(predicates: [.genre(.equals, "Pop")], tracks: [catalogOnly, F.track(1)], now: now)
        #expect(result.matched.map(\.ref) == [F.ref(1)])
        #expect(result.skippedNonLibraryCount == 1)
        #expect(result.totalCount == 1)
    }

    @Test func warningsForUnreliableInvalidAndUnsupportedPredicates() throws {
        let unsupported = try JSONDecoder().decode(RulePredicate.self, from: Data(#"{"kind":"mood","op":"is"}"#.utf8))
        let predicates: [RulePredicate] = [
            .playedWithinLastDays(30), .artist(.contains, " "), .playCount(.greaterThan, 2),
            .notPlayedWithinLastDays(400), unsupported,
        ]
        let warnings = RuleWarning.warnings(for: predicates)
        #expect(warnings == [
            .invalidPredicate(index: 1),
            .unsupportedPredicate(index: 4),
            .lastPlayedMayReflectThisDeviceOnly(predicateIndices: [0, 3]),
            .playCountMayBeMissing(predicateIndices: [2]),
        ])
        #expect(warnings.map(\.isBlocking) == [true, true, false, false])
        #expect(SmartRule(title: "t", predicates: predicates, createdAt: now).hasBlockingWarnings)
        #expect(!SmartRule(title: "t", predicates: [.playCount(.greaterThan, 2)], createdAt: now).hasBlockingWarnings)

        // 无效或无法识别的条件对所有歌曲都是未知。
        let result = RuleEvaluator.evaluate(predicates: [.genre(.equals, "Pop"), unsupported], tracks: [F.track(1)], now: now)
        #expect(result.unknown.map(\.unknownPredicateIndices) == [[1]])
    }

    /// 性能冒烟：2 万首、5 个条件，线性扫描应远低于阈值（阈值很宽松，只防退化成平方级）。
    @Test func performanceSmokeWith20kTracks() {
        let tracks = (0..<20_000).map { i in
            F.track(
                i,
                artist: i.isMultiple(of: 3) ? "Ｂａｎｄ \(i % 50)" : "Artist \(i % 200)",
                genres: i.isMultiple(of: 5) ? [] : ["Pop", "Hard Rock"],
                added: F.daysAgo(Double(i % 400)),
                lastPlayed: i.isMultiple(of: 7) ? nil : F.daysAgo(Double(i % 365)),
                playCount: i.isMultiple(of: 11) ? nil : i % 40
            )
        }
        let predicates: [RulePredicate] = [
            .genre(.contains, "rock"), .artist(.notEquals, "artist 7"), .addedWithinLastDays(365),
            .notPlayedWithinLastDays(30), .playCount(.greaterThan, 5),
        ]
        var result: RuleEvaluation?
        let elapsed = ContinuousClock().measure {
            result = RuleEvaluator.evaluate(predicates: predicates, tracks: tracks, now: now)
        }
        #expect(result?.totalCount == 20_000)
        #expect((result?.matchedCount ?? 0) > 0)
        #expect((result?.unknownCount ?? 0) > 0)
        #expect(elapsed < .seconds(10), "20k 首求值耗时 \(elapsed)")
    }
}
