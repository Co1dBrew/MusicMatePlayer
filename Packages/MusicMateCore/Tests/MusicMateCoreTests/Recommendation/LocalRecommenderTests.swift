import Foundation
import Testing
@testable import MusicMateCore

/// 夹具：固定的 now；资料库曲目按编号生成（libraryId `i.N` + catalogId `cN`，标题 `Song 0000N`）。
private enum RecommendationFixture {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    static func ref(_ n: Int) -> TrackRef { TrackRef(libraryId: "i.\(n)", catalogId: "c\(n)")! }

    static func track(
        _ n: Int, artist: String = "Artist", genres: [String] = [], added: Date? = nil,
        lastPlayed: Date? = nil, playCount: Int? = nil
    ) -> RuleTrack {
        RuleTrack(
            ref: ref(n), title: String(format: "Song %05d", n), artistName: artist, genreNames: genres,
            libraryAddedDate: added, lastPlayedDate: lastPlayed, playCount: playCount
        )
    }

    static func events(_ n: Int, _ count: Int, at date: Date, _ reason: ListeningEndReason = .completed) -> [ListeningEvent] {
        Array(repeating: ListeningEvent(track: ref(n), startAt: date, observedSeconds: 200, endReason: reason), count: count)
    }

    /// 对应不到资料库的记录：只用来凑日志条数，不影响任何卡片。
    static func filler(_ count: Int, at date: Date = daysAgo(1)) -> [ListeningEvent] {
        (0..<count).map {
            ListeningEvent(track: TrackRef(catalogId: "x\($0)")!, startAt: date, observedSeconds: 200, endReason: .completed)
        }
    }

    /// 默认参数，但日志门槛降到 1 条，便于小夹具。
    static func config(_ edit: (inout LocalRecommendationConfig) -> Void = { _ in }) -> LocalRecommendationConfig {
        var config = LocalRecommendationConfig()
        config.minimumEventCount = 1
        edit(&config)
        return config
    }

    static func card(_ result: LocalRecommendationResult, _ kind: LocalRecommendationKind) -> LocalRecommendationCard? {
        result.cards.first { $0.kind == kind }
    }

    static func skip(_ result: LocalRecommendationResult, _ kind: LocalRecommendationKind) -> String? {
        result.skipped.first { $0.kind == kind }?.reason
    }
}

struct LocalRecommenderTests {
    private typealias F = RecommendationFixture
    private let now = RecommendationFixture.now

    // MARK: 不编造

    @Test func unavailableWhenLogDisabledLibraryEmptyOrTooFewEvents() {
        let library = [F.track(1, lastPlayed: F.daysAgo(200), playCount: 50)]

        var disabled = LocalRecommendationConfig()
        disabled.isListeningLogEnabled = false
        let off = LocalRecommender.recommend(events: F.filler(100), library: library, now: now, config: disabled)
        #expect(off.cards.isEmpty && off.skipped.isEmpty)
        #expect(off.unavailableReason == .listeningLogDisabled)
        #expect(off.unavailableReason?.message.contains("收听日志未开启") == true)
        #expect(off.summary.eventCount == 0)

        let noLibrary = LocalRecommender.recommend(events: F.filler(100), library: [], now: now)
        #expect(noLibrary.cards.isEmpty)
        #expect(noLibrary.unavailableReason == .emptyLibrary)

        // 默认门槛 20 条；晚于 now 的记录不计入。
        let few = LocalRecommender.recommend(
            events: F.filler(19) + F.filler(5, at: now.addingTimeInterval(60)), library: library, now: now
        )
        #expect(few.cards.isEmpty)
        #expect(few.unavailableReason == .insufficientEvents(count: 19, required: 20))
        #expect(few.unavailableReason?.message == "收听日志不足 20 条（目前 19 条），暂不生成本地推荐。")

        // 日志为空：门槛设成 0 也按 1 处理，不生成。
        let empty = LocalRecommender.recommend(events: [], library: library, now: now, config: F.config { $0.minimumEventCount = 0 })
        #expect(empty.cards.isEmpty)
        #expect(empty.unavailableReason == .insufficientEvents(count: 0, required: 1))

        // 够 20 条才生成；没有可对应的播放记录时，按艺人 / 流派的卡片不成卡并说明原因。
        let enough = LocalRecommender.recommend(events: F.filler(20), library: library, now: now)
        #expect(enough.unavailableReason == nil)
        #expect(enough.cards.map(\.kind) == [.dormantFavorites, .exploration])
        #expect(enough.skipped.map(\.kind) == [.recentArtist, .highCompletionGenres])
        #expect(enough.summary == LocalRecommendationSummary(eventCount: 20, matchedEventCount: 0, libraryTrackCount: 1))
        #expect(enough.cards.allSatisfy { $0.source == .localRules })
        #expect(RecommendationSource.localRules.label == "根据本地规则")
    }

    // MARK: 最近常听的艺人

    @Test func recentArtistCountsNonSkippedPlaysWithinWindow() throws {
        let library = [
            F.track(1, artist: "Alpha", playCount: 3),
            F.track(2, artist: " alpha ", playCount: 9),  // 去空白、忽略大小写后与 Alpha 归并
            F.track(3, artist: "Alpha"),
            F.track(4, artist: "Beta"),
            F.track(5, artist: "Gamma"),
        ]
        let events = F.events(1, 3, at: F.daysAgo(1)) + F.events(2, 2, at: F.daysAgo(2), .interrupted)  // Alpha 5 次
            + F.events(1, 4, at: F.daysAgo(1), .skipped)  // 跳过不算
            + F.events(4, 4, at: F.daysAgo(3)) + F.events(4, 10, at: F.daysAgo(31))  // Beta 窗口内只有 4 次
            + F.events(5, 6, at: F.daysAgo(5), .skipped)  // Gamma 全是跳过
        let result = LocalRecommender.recommend(events: events, library: library, now: now, config: F.config())
        let card = try #require(F.card(result, .recentArtist))
        #expect(card.title == "最近常听的艺人：Alpha")
        #expect(card.source == .localRules)
        // 窗口内播放次数降序：3 次、2 次、0 次。
        #expect(card.tracks == [F.ref(1), F.ref(2), F.ref(3)])
        guard case .recentArtist(let stats) = card.stats else { Issue.record("统计类型不对"); return }
        #expect(stats == .init(artistName: "Alpha", windowDays: 30, playCount: 5, distinctTrackCount: 2, libraryTrackCount: 3))
        #expect(card.reason == "过去 30 天你在本 App 里播放资料库中 Alpha 的歌 5 次（2 首不同的歌），在资料库艺人里最多。")

        let capped = LocalRecommender.recommend(
            events: events, library: library, now: now, config: F.config { $0.maxTracksPerCard = 2 }
        )
        #expect(F.card(capped, .recentArtist)?.tracks == [F.ref(1), F.ref(2)])
    }

    @Test func recentArtistWindowIncludesExactly30DaysAgo() throws {
        let library = [F.track(1, artist: "Edge"), F.track(2, artist: "Outside")]
        let events = F.events(1, 3, at: F.daysAgo(30)) + F.events(2, 4, at: F.daysAgo(30).addingTimeInterval(-1))
        let result = LocalRecommender.recommend(events: events, library: library, now: now, config: F.config())
        let card = try #require(F.card(result, .recentArtist))
        #expect(card.title == "最近常听的艺人：Edge")
        #expect(card.reason.contains("Edge 的歌 3 次"))

        // 达不到最少播放次数：不成卡，原因里写明门槛与实际最多次数。
        let strict = LocalRecommender.recommend(
            events: events, library: library, now: now, config: F.config { $0.recentArtistMinimumPlays = 4 }
        )
        #expect(F.card(strict, .recentArtist) == nil)
        #expect(F.skip(strict, .recentArtist) == "过去 30 天没有哪位资料库艺人的播放次数达到 4 次（最多 3 次）。")
    }

    /// 记录与资料库按 TrackRef.match 对应：ISRC → catalogId → libraryId，第一个双方都有的种类说了算。
    @Test func eventsMatchLibraryByTrackRefPriority() throws {
        let library = [
            RuleTrack(ref: try #require(TrackRef(libraryId: "i.1", catalogId: "c1", isrc: "USABC2600001")),
                      title: "One", artistName: "Match"),
            RuleTrack(ref: try #require(TrackRef(libraryId: "i.2", catalogId: "c2")), title: "Two", artistName: "Match"),
        ]
        let refs = [
            TrackRef(isrc: "usabc-26-00001"),  // 规范化后 ISRC 相同 → One
            TrackRef(catalogId: "c1", isrc: "USABC2600009"),  // ISRC 不同 → 不是同一首（catalogId 相同也不算）
            TrackRef(libraryId: "i.2"),  // → Two
            TrackRef(catalogId: "c2", isrc: "USABC2600005"),  // 资料库无 ISRC，比 catalogId → Two
        ]
        let events = try refs.map {
            ListeningEvent(track: try #require($0), startAt: F.daysAgo(1), observedSeconds: 200, endReason: .completed)
        }
        let result = LocalRecommender.recommend(
            events: events, library: library, now: now, config: F.config { $0.recentArtistMinimumPlays = 1 }
        )
        #expect(result.summary.eventCount == 4)
        #expect(result.summary.matchedEventCount == 3)
        #expect(result.summary.unmatchedEventCount == 1)
        let card = try #require(F.card(result, .recentArtist))
        #expect(card.reason.contains("Match 的歌 3 次（2 首不同的歌）"))
        #expect(card.tracks == [library[1].ref, library[0].ref])
    }

    // MARK: 收藏但最近没播放

    @Test func dormantFavoritesRequireKnownFieldsAndCountUnknown() throws {
        let library = [
            F.track(1, lastPlayed: F.daysAgo(120), playCount: 10),
            F.track(2, lastPlayed: F.daysAgo(100), playCount: 20),
            F.track(3, lastPlayed: nil, playCount: 50),  // 未知：缺上次播放时间
            F.track(4, lastPlayed: F.daysAgo(200), playCount: nil),  // 未知：缺播放次数
            F.track(5),  // 未知：两者都缺
            F.track(6, lastPlayed: F.daysAgo(10), playCount: nil),  // 最近播过：确定不入选，不算未知
            F.track(7, lastPlayed: F.daysAgo(120), playCount: 4),  // 次数不足
            F.track(8, lastPlayed: F.daysAgo(90), playCount: 10),  // 恰好 90 天前：不算"超过 90 天"
            F.track(9, lastPlayed: F.daysAgo(90).addingTimeInterval(-1), playCount: 10),
            F.track(10, lastPlayed: F.daysAgo(150), playCount: 30),  // 资料库记录旧，但本 App 5 天前刚放过
        ]
        let events = F.events(10, 1, at: F.daysAgo(5), .skipped) + F.filler(5)
        let result = LocalRecommender.recommend(events: events, library: library, now: now, config: F.config())
        let card = try #require(F.card(result, .dormantFavorites))
        #expect(card.title == "收藏但最近 90 天没播放")
        // 播放次数降序；同为 10 次时更久没播放的（120 天）在前。
        #expect(card.tracks == [F.ref(2), F.ref(1), F.ref(9)])
        guard case .dormantFavorites(let stats) = card.stats else { Issue.record("统计类型不对"); return }
        #expect(stats == .init(
            days: 90, minimumPlayCount: 5, matchedCount: 3,
            unknownCount: 3, missingLastPlayedCount: 2, missingPlayCountCount: 2
        ))
        #expect(card.reason == "资料库里有 3 首歌你播放过至少 5 次，但已超过 90 天没有播放。另有 3 首缺少播放次数或上次播放时间，无法判断，未纳入。")

        // 只有字段未知的歌：不当作"没播放"，不成卡，原因里给出未知数。
        let onlyUnknown = LocalRecommender.recommend(
            events: F.filler(5), library: Array(library[2...4]), now: now, config: F.config()
        )
        #expect(F.card(onlyUnknown, .dormantFavorites) == nil)
        #expect(F.skip(onlyUnknown, .dormantFavorites)?.contains("另有 3 首缺少播放次数或上次播放时间") == true)
    }

    // MARK: 完成率较高的流派

    @Test func highCompletionGenresRankByRateWithThresholds() throws {
        let library = [
            F.track(1, genres: ["Blues", "Music"]),
            F.track(2, genres: ["Jazz", "Music"], playCount: 3),
            F.track(3, genres: ["Jazz"], playCount: 8),
            F.track(4, genres: ["Rock"]),
            F.track(5, genres: ["Classical"]),
            F.track(6, genres: ["Pop"]),
            F.track(7, genres: ["Rock", "jazz"]),  // 两个流派都有：卡片里只出现一次
        ]
        let recent = F.daysAgo(10)
        let events = F.events(1, 5, at: recent)  // Blues 5/5 = 100%（恰好达到 5 次门槛）
            + F.events(2, 9, at: recent) + F.events(2, 1, at: recent, .skipped)  // Jazz 9/10 = 90%
            + F.events(4, 4, at: recent) + F.events(4, 2, at: recent, .switched)  // Rock 4/6 ≈ 67%
            + F.events(5, 4, at: recent) + F.events(5, 10, at: F.daysAgo(91))  // Classical 窗口内只有 4 次
            + F.events(6, 3, at: recent) + F.events(6, 7, at: recent, .skipped)  // Pop 3/10 = 30%，低于 50%
        let result = LocalRecommender.recommend(
            events: events, library: library, now: now, config: F.config { $0.genreTopCount = 3 }
        )
        let card = try #require(F.card(result, .highCompletionGenres))
        // 泛化流派 "Music"（14/15）被忽略。
        #expect(card.title == "完成率较高的流派：Blues、Jazz、Rock")
        guard case .highCompletionGenres(let stats) = card.stats else { Issue.record("统计类型不对"); return }
        #expect(stats.genres == [
            .init(name: "Blues", sessionCount: 5, completedCount: 5),
            .init(name: "Jazz", sessionCount: 10, completedCount: 9),
            .init(name: "Rock", sessionCount: 6, completedCount: 4),
        ])
        #expect(card.reason == "过去 90 天你在本 App 里播放资料库歌曲时，Blues 听了 5 次、听完 5 次（100%）；"
            + "Jazz 听了 10 次、听完 9 次（90%）；Rock 听了 6 次、听完 4 次（67%）。这些流派的歌你通常会听完。")
        // 按流派名次轮流取：Blues → Jazz（播放次数 8 的在前）→ Rock → Jazz → Rock（第 7 首只取一次）。
        #expect(card.tracks == [F.ref(1), F.ref(3), F.ref(4), F.ref(2), F.ref(7)])

        // 默认只取前 2 名。
        let top2 = LocalRecommender.recommend(events: events, library: library, now: now, config: F.config())
        #expect(F.card(top2, .highCompletionGenres)?.title == "完成率较高的流派：Blues、Jazz")

        // 提高门槛后没有流派达标：不成卡，原因写明门槛。
        let strict = LocalRecommender.recommend(events: events, library: library, now: now, config: F.config {
            $0.genreMinimumSessions = 6
            $0.genreMinimumCompletionRate = 0.95
        })
        #expect(F.card(strict, .highCompletionGenres) == nil)
        #expect(F.skip(strict, .highCompletionGenres) == "过去 90 天没有流派同时达到至少 6 次收听、完成率不低于 95% 的门槛。")
    }

    // MARK: 探索

    @Test func explorationPrefersRecentlyAddedRarelyPlayedArtists() throws {
        let library = [
            F.track(1, artist: "Often", added: F.daysAgo(1)),
            F.track(2, artist: "Once", added: F.daysAgo(2)),
            F.track(3, artist: "Once", added: F.daysAgo(1)),
            F.track(4, artist: "Never", added: F.daysAgo(10)),
            F.track(5, artist: "Never", added: F.daysAgo(11)),
            F.track(6, artist: "Never", added: F.daysAgo(12)),
            F.track(7, artist: "Never", added: F.daysAgo(13)),  // 超出每位艺人 3 首的上限
            F.track(8, artist: "Undated"),  // 加入时间未知：排最后
        ]
        // 探索看整份日志：Often 100 天前的 3 条也算"常听"；Once 只有 1 条跳过记录。
        let events = F.events(1, 3, at: F.daysAgo(100)) + F.events(2, 1, at: F.daysAgo(3), .skipped)
        let result = LocalRecommender.recommend(
            events: events, library: library, now: now, config: F.config { $0.explorationMaximumEvents = 1 }
        )
        let card = try #require(F.card(result, .exploration))
        #expect(card.tracks == [F.ref(3), F.ref(2), F.ref(4), F.ref(5), F.ref(6), F.ref(8)])
        guard case .exploration(let stats) = card.stats else { Issue.record("统计类型不对"); return }
        #expect(stats.artistCount == 3)
        #expect(stats.candidateTrackCount == 7)
        #expect(stats.artists == [
            .init(name: "Once", eventCount: 1, libraryTrackCount: 2),
            .init(name: "Never", eventCount: 0, libraryTrackCount: 4),
            .init(name: "Undated", eventCount: 0, libraryTrackCount: 1),
        ])
        #expect(card.reason == "你收藏了 Once、Never、Undated 共 3 位艺人的 7 首歌，"
            + "但这些艺人的收藏歌曲在本 App 的收听日志里每位最多只有 1 条记录。按加入资料库的时间从新到旧推荐。")

        // 门槛为 0：Once 也出局，只剩完全没记录的艺人。
        let none = LocalRecommender.recommend(
            events: events, library: library, now: now, config: F.config { $0.explorationMaximumEvents = 0 }
        )
        let strictCard = try #require(F.card(none, .exploration))
        #expect(strictCard.reason.hasPrefix("你收藏了 Never、Undated 共 2 位艺人的 5 首歌，但这些歌在本 App 的收听日志里还没有记录"))
    }

    // MARK: 确定性与性能

    @Test func resultIsDeterministic() {
        let regular: [RuleTrack] = (0..<60).map { n in
            F.track(n, artist: "A\(n % 6)", genres: ["G\(n % 4)"], added: F.daysAgo(Double(n % 5)),
                    lastPlayed: n % 3 == 0 ? nil : F.daysAgo(Double(80 + n)), playCount: n % 4 == 0 ? nil : n % 9)
        }
        let rare: [RuleTrack] = (60..<63).map { F.track($0, artist: "Rare\($0)", added: F.daysAgo(Double($0 - 60))) }
        let library = regular + rare
        let events = (0..<300).map { i in
            ListeningEvent(track: F.ref((i * 13) % 40), startAt: F.daysAgo(Double(i % 45)), observedSeconds: 100,
                           endReason: i % 3 == 0 ? .skipped : .completed)
        }
        let first = LocalRecommender.recommend(events: events, library: library, now: now)
        #expect(first.cards.map(\.kind) == LocalRecommendationKind.ruleKinds)
        #expect(first.cards.allSatisfy { $0.source == .localRules && !$0.reason.isEmpty && !$0.tracks.isEmpty })
        #expect(first == LocalRecommender.recommend(events: events, library: library, now: now))
        // 记录与资料库的先后顺序不影响结果。
        #expect(first == LocalRecommender.recommend(
            events: Array(events.reversed()), library: Array(library.reversed()), now: now
        ))
    }

    @Test func performanceSmokeWith20kTracksAnd10kEvents() {
        let genres = ["Pop", "Rock", "Jazz", "Classical", "Electronic", "Hip-Hop", "R&B", "Folk"]
        let library = (0..<20_000).map { n in
            F.track(n, artist: "Artist \(n % 2_000)", genres: [genres[n % genres.count], "Music"],
                    added: F.daysAgo(Double(n % 400)), lastPlayed: n % 7 == 0 ? nil : F.daysAgo(Double(n % 365)),
                    playCount: n % 11 == 0 ? nil : n % 40)
        }
        let reasons = ListeningEndReason.allCases
        let events = (0..<10_000).map { i in
            let n = (i * 7_919) % 20_000
            let ref = i.isMultiple(of: 2) ? TrackRef(catalogId: "c\(n)")! : TrackRef(libraryId: "i.\(n)")!
            return ListeningEvent(track: ref, startAt: F.daysAgo(Double(i % 120)), observedSeconds: 180,
                                  endReason: reasons[i % reasons.count])
        }
        var result: LocalRecommendationResult?
        let elapsed = ContinuousClock().measure {
            result = LocalRecommender.recommend(events: events, library: library, now: now)
        }
        #expect(result?.summary.matchedEventCount == 10_000)
        #expect(result?.cards.isEmpty == false)
        #expect(elapsed < .seconds(10), "耗时 \(elapsed)")
    }
}
