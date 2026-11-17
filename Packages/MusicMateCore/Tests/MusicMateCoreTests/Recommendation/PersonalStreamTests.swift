import Foundation
import Testing
@testable import MusicMateCore

/// 夹具：曲目 n 为 libraryId `i.n` + catalogId `cn` + ISRC（同编号即同一首歌）；艺人默认 `Artist n`（互不冷却）。
private enum StreamFixture {
    static func isrc(_ n: Int) -> String { "USMM2" + String(format: "%07d", n) }

    static func track(_ n: Int, artist: String? = nil, genres: [String] = []) -> RuleTrack {
        RuleTrack(
            ref: TrackRef(libraryId: "i.\(n)", catalogId: "c\(n)", isrc: isrc(n))!, title: "Song \(n)",
            artistName: artist ?? "Artist \(n)", genreNames: genres
        )
    }

    static func candidate(_ n: Int, artist: String? = nil, genres: [String] = [], score: Double = 1) -> PersonalStreamCandidate {
        PersonalStreamCandidate(track: track(n, artist: artist, genres: genres), baseScore: score, reason: "测试 \(n)")
    }

    /// 只带部分 ID 的同一首歌（或另一首歌）。
    static func candidate(ref: TrackRef, artist: String, score: Double = 1) -> PersonalStreamCandidate {
        PersonalStreamCandidate(track: RuleTrack(ref: ref, title: "Copy", artistName: artist), baseScore: score, reason: "副本")
    }

    static func session(
        _ candidates: [PersonalStreamCandidate], configure: (inout PersonalStreamConfig) -> Void = { _ in }
    ) -> PersonalStreamSession {
        var config = PersonalStreamConfig()
        configure(&config)
        var session = PersonalStreamSession(profile: makeProfile(), config: config)
        session.addCandidates(candidates)
        return session
    }

    /// 一直选到池空，返回选出的候选。
    static func drain(_ session: inout PersonalStreamSession, seed: UInt64) -> [PersonalStreamCandidate] {
        var generator = SeededRandomNumberGenerator(seed: seed)
        var result: [PersonalStreamCandidate] = []
        while let next = session.next(using: &generator) { result.append(next) }
        return result
    }

    /// 直接构造画像：艺人、流派按展示名给亲和度。
    static func makeProfile(artists: [String: Double] = [:], genres: [String: Double] = [:]) -> PreferenceProfile {
        func keyed(_ values: [String: Double]) -> [String: Double] {
            Dictionary(uniqueKeysWithValues: values.map { (PreferenceProfile.nameKey($0.key), $0.value) })
        }
        func names(_ values: [String: Double]) -> [String: String] {
            Dictionary(uniqueKeysWithValues: values.keys.map { (PreferenceProfile.nameKey($0), $0) })
        }
        return PreferenceProfile(
            artistAffinity: keyed(artists), genreAffinity: keyed(genres), albumAffinity: [:], trackAffinity: [:],
            artistNames: names(artists), genreNames: names(genres), albumNames: [:],
            skippedTracks: [:], recentlyPlayed: [:], searchTerms: [], recognizedArtists: [],
            signalCounts: [.listening: 1], artistSources: [:], albumSources: [:], trackSources: [:],
            searchQueryByArtist: [:], searchQueryByTrack: [:], recognitionByArtist: [:], recognitionByTrack: [:]
        )
    }
}

struct PersonalStreamTests {
    @Test func drawsEveryCandidateOnceThenReturnsNil() {
        let candidates = (1...20).map { StreamFixture.candidate($0, artist: "Artist \($0 % 4)", score: Double($0) / 10) }
        var session = StreamFixture.session(candidates)
        let drawn = StreamFixture.drain(&session, seed: 42)

        #expect(drawn.count == 20)
        #expect(Set(drawn.map(\.track.ref)) == Set(candidates.map(\.track.ref)))
        #expect(session.history == drawn.map(\.track.ref))
        #expect(session.remainingCount == 0)

        var generator = SeededRandomNumberGenerator(seed: 1)
        let afterDrain = session.next(using: &generator)
        #expect(afterDrain == nil)
        var empty = PersonalStreamSession(profile: StreamFixture.makeProfile())
        let fromEmpty = empty.next(using: &generator)
        #expect(fromEmpty == nil)
        #expect(empty.history.isEmpty)
    }

    @Test func addCandidatesDedupesByTrackMatchIncludingISRC() {
        var session = PersonalStreamSession(profile: StreamFixture.makeProfile())
        // 同一 ISRC（小写写法、catalogId 不同的地区版本）：match 先比 ISRC，是同一首。
        let regionalCopy = StreamFixture.candidate(
            ref: TrackRef(catalogId: "c-other", isrc: StreamFixture.isrc(1).lowercased())!, artist: "Artist 1", score: 5
        )
        // catalogId 相同但 ISRC 不同：match 判为不同的歌，照常加入。
        let otherRecording = StreamFixture.candidate(
            ref: TrackRef(catalogId: "c1", isrc: StreamFixture.isrc(99))!, artist: "Artist 1"
        )
        let added = session.addCandidates([
            StreamFixture.candidate(1), regionalCopy, StreamFixture.candidate(2), StreamFixture.candidate(2), otherRecording,
        ])
        #expect(added == 3)
        #expect(session.remainingCount == 3)

        let drawn = StreamFixture.drain(&session, seed: 9)
        #expect(drawn.count == 3)
        #expect(!drawn.contains(regionalCopy))
        for (offset, a) in drawn.enumerated() {
            for b in drawn[(offset + 1)...] { #expect(a.track.ref.match(b.track.ref) != .same) }
        }
    }

    @Test func addCandidatesSkipsPlayedAndPooledTracks() {
        var session = StreamFixture.session([StreamFixture.candidate(1, score: 9), StreamFixture.candidate(2)]) {
            $0.temperature = 0
        }
        var generator = SeededRandomNumberGenerator(seed: 7)
        let first = session.next(using: &generator)
        #expect(first?.track.ref == StreamFixture.track(1).ref)

        // 已选出的（只带 catalogId 的版本）、仍在池中的（只带 libraryId 的版本）不再加入；新歌加入。
        let added = session.addCandidates([
            StreamFixture.candidate(ref: TrackRef(catalogId: "c1")!, artist: "Artist 1"),
            StreamFixture.candidate(ref: TrackRef(libraryId: "i.2")!, artist: "Artist 2"),
            StreamFixture.candidate(3),
        ])
        #expect(added == 1)
        #expect(session.remainingCount == 2)
        let rest = StreamFixture.drain(&session, seed: 7)
        #expect(Set(rest.map(\.track.ref)) == [StreamFixture.track(2).ref, StreamFixture.track(3).ref])
        #expect(session.history.count == 3)
    }

    @Test func artistCooldownKeepsLastThreeArtistsApart() {
        // A 的分数远高于其他人，但最近 3 首出现过的艺人不能再选：只要还有别的艺人，任意相邻 4 首艺人互不相同。
        // （1.4 起第一首在偏好前段里随机抽，不再总是最高分的 A。）
        var candidates = (1...4).map { StreamFixture.candidate($0, artist: "A", score: 10) }
        for (offset, artist) in ["B", "C", "D"].enumerated() {
            candidates += (1...4).map { StreamFixture.candidate(10 * (offset + 1) + $0, artist: artist) }
        }
        for seed: UInt64 in 0..<20 {
            var session = StreamFixture.session(candidates)
            let artists = StreamFixture.drain(&session, seed: seed).map(\.track.artistName)
            #expect(artists.count == 16)
            for index in artists.indices {
                #expect(!artists[max(0, index - 3)..<index].contains(artists[index]))
            }
        }
    }

    @Test func artistCooldownYieldsWhenOnlyCoolingArtistsRemain() {
        var single = StreamFixture.session((1...3).map { StreamFixture.candidate($0, artist: "A") })
        #expect(StreamFixture.drain(&single, seed: 3).count == 3)

        // A×3 + B×1：先选 A 则第二首必是 B；B 用完后只剩冷却中的 A，照选。
        var mixed = StreamFixture.session(
            (1...3).map { StreamFixture.candidate($0, artist: "A") } + [StreamFixture.candidate(4, artist: "B", score: 0.5)]
        )
        let artists = StreamFixture.drain(&mixed, seed: 3).map(\.track.artistName)
        #expect(artists.count == 4)
        #expect(artists.filter { $0 == "A" }.count == 3)
        #expect(artists.prefix(2).contains("B"))
    }

    @Test func quickSkipMakesArtistMuchLessLikely() {
        // 关掉冷却，只看会话系数：先选出 A 的一首，再放入 A、B 各 3 首同分的歌，统计下一首是 A 的次数。
        func picksOfA(quickSkipFirst: Bool) -> Int {
            var count = 0
            for seed: UInt64 in 0..<400 {
                var session = StreamFixture.session([StreamFixture.candidate(1, artist: "A", genres: ["Rock"])]) {
                    $0.artistCooldown = 0
                }
                var generator = SeededRandomNumberGenerator(seed: seed)
                guard let first = session.next(using: &generator) else { return -1 }
                if quickSkipFirst { session.recordEnd(first.track.ref, playedSeconds: 8, skipped: true) }
                session.addCandidates(
                    (2...4).map { StreamFixture.candidate($0, artist: "A", genres: ["Rock"]) }
                        + (5...7).map { StreamFixture.candidate($0, artist: "B", genres: ["Pop"]) }
                )
                if session.next(using: &generator)?.track.artistName == "A" { count += 1 }
            }
            return count
        }
        let baseline = picksOfA(quickSkipFirst: false)
        let afterSkip = picksOfA(quickSkipFirst: true)
        // 理论值：不跳过时同分、权重相同，50%（约 200 次）；跳过后 A 的分 1 × 0.5 × 0.8 = 0.4，归一后 A 为 0、B 为 1，
        // 权重比 e^(−1/0.5) ≈ 0.135，约 12%（约 48 次）。
        #expect(baseline > 150)
        #expect(afterSkip < 100)
        #expect(afterSkip * 2 < baseline)
    }

    @Test func sessionFactorsStackWithinBounds() {
        var session = StreamFixture.session([
            StreamFixture.candidate(1, artist: "A", genres: ["Rock", "Music"]),
            StreamFixture.candidate(2, artist: "B", genres: ["Pop"]),
        ])
        _ = StreamFixture.drain(&session, seed: 5)
        let a = StreamFixture.track(1).ref
        let b = StreamFixture.track(2).ref

        // 播完：小幅升权，叠加到上限 1.5。
        session.recordEnd(a, playedSeconds: 240, skipped: false)
        #expect(abs(session.artistFactor(for: "A") - 1.1) < 1e-9)
        #expect(abs(session.adjustedScore(of: StreamFixture.candidate(3, artist: "a", score: 2)) - 2.2) < 1e-9)
        for _ in 0..<10 { session.recordEnd(a, playedSeconds: 240, skipped: false) }
        #expect(session.artistFactor(for: "A") == 1.5)

        // 播了 30 秒以上才跳过：不算快速跳过。
        session.recordEnd(b, playedSeconds: 45, skipped: true)
        #expect(session.artistFactor(for: "B") == 1)
        #expect(session.genreFactor(for: "Pop") == 1)

        // 快速跳过：艺人 × 0.5、流派 × 0.8；负分降权后更低。
        session.recordEnd(b, playedSeconds: 5, skipped: true)
        #expect(session.artistFactor(for: "B") == 0.5)
        #expect(abs(session.genreFactor(for: "pop") - 0.8) < 1e-9)
        let sameStyle = StreamFixture.candidate(4, artist: "B", genres: ["Pop", "Jazz"], score: 2)
        #expect(abs(session.adjustedScore(of: sameStyle) - 0.8) < 1e-9)
        #expect(session.adjustedScore(of: StreamFixture.candidate(5, artist: "B", score: -0.2)) < -0.2)
        #expect(session.adjustedScore(of: StreamFixture.candidate(6, artist: "C", genres: ["Jazz"])) == 1)

        // 叠加到下限 0.1。
        for _ in 0..<20 { session.recordEnd(b, playedSeconds: 5, skipped: true) }
        #expect(session.artistFactor(for: "B") == 0.1)
        #expect(session.genreFactor(for: "Pop") == 0.1)

        // 笼统流派 "Music" 不降权；不是本会话选出的曲目忽略。
        session.recordEnd(a, playedSeconds: 1, skipped: true)
        #expect(session.genreFactor(for: "Music") == 1)
        #expect(abs(session.genreFactor(for: "Rock") - 0.8) < 1e-9)
        session.recordEnd(StreamFixture.track(99).ref, playedSeconds: 1, skipped: true)
        #expect(session.artistFactor(for: "Artist 99") == 1)
    }

    @Test func seededDrawsAreReproducible() {
        let candidates = (1...30).map { StreamFixture.candidate($0, score: 1 + Double($0 % 7) / 10) }
        func order(seed: UInt64) -> [TrackRef] {
            var session = StreamFixture.session(candidates)
            return StreamFixture.drain(&session, seed: seed).map(\.track.ref)
        }
        #expect(order(seed: 11) == order(seed: 11))
        #expect((UInt64(12)...16).contains { order(seed: $0) != order(seed: 11) })
    }

    @Test func topKBoundsChoicesAndZeroTemperatureIsGreedy() {
        let candidates = (1...10).map { StreamFixture.candidate($0, score: Double($0)) }
        // 温度很高（接近均匀）时也只在偏好前段里抽：前段 = max(topK = 3, ⌈20% × 10⌉ = 2) = 调整后分数最高的 3 首。
        var firstPicks: Set<TrackRef> = []
        for seed: UInt64 in 0..<200 {
            var session = StreamFixture.session(candidates) {
                $0.topK = 3
                $0.temperature = 1_000
            }
            var generator = SeededRandomNumberGenerator(seed: seed)
            if let pick = session.next(using: &generator) { firstPicks.insert(pick.track.ref) }
        }
        #expect(firstPicks == Set((8...10).map { StreamFixture.track($0).ref }))

        // 温度 0：按调整后分数从高到低，与种子无关。
        var greedy = StreamFixture.session(candidates) { $0.temperature = 0 }
        #expect(StreamFixture.drain(&greedy, seed: 99).map(\.baseScore) == (1...10).reversed().map { Double($0) })
    }

    @Test func needsMoreCandidatesBelowRefillThreshold() {
        var session = PersonalStreamSession(profile: StreamFixture.makeProfile())
        #expect(session.needsMoreCandidates)
        session.addCandidates((1...10).map { StreamFixture.candidate($0) })
        #expect(session.remainingCount == 10)
        #expect(!session.needsMoreCandidates)

        var generator = SeededRandomNumberGenerator(seed: 2)
        _ = session.next(using: &generator)
        #expect(session.remainingCount == 9)
        #expect(session.needsMoreCandidates)
    }

    @Test func catalogCandidatesScoreLikeDailyMix() {
        let profile = StreamFixture.makeProfile(artists: ["Fav": 2, "Meh": -1], genres: ["Rock": 1, "Pop": 2])
        let catalog = [
            DailyMixCandidate(
                track: StreamFixture.track(1, artist: "Fav", genres: ["Rock"]), source: .artistTopSongs(artistName: "Fav"), rank: 3
            ),
            DailyMixCandidate(track: StreamFixture.track(2, artist: "Meh", genres: ["Pop"]), source: .chart, rank: 0),
            DailyMixCandidate(track: StreamFixture.track(3, artist: "New"), source: .searchTerm(term: "lofi"), rank: 30),
            DailyMixCandidate(
                track: StreamFixture.track(4, artist: "Other", genres: ["Pop", "Rock"]),
                source: .similarArtist(artistName: "Other", seedArtistName: "Fav"), rank: 1
            ),
        ]
        let streamed = catalog.map { PersonalStreamCandidate.from($0, profile: profile) }

        // 1.0（偏好艺人热门）+ 0.4 × 2/2 + 0.2 × 1/2 − 3 × 0.02
        #expect(abs(streamed[0].baseScore - 1.44) < 1e-9)
        #expect(streamed.map(\.baseScore) == catalog.map { DailyMixComposer.catalogScore($0, profile: profile) })
        #expect(streamed.map(\.reason) == catalog.map(\.source.message))
        #expect(streamed.allSatisfy { $0.source == .catalog })

        // 只用曲库、不打散的每日推荐，顺序正是按这个分数降序（分数互不相同）。
        var config = DailyMixComposerConfig()
        config.libraryShare = 0
        config.shuffleStrength = 0
        config.artistSpreadLookahead = 0
        let mix = DailyMixComposer(config: config).compose(
            day: "2027-01-15", local: GuessYouLikeResult(items: [], unavailableReason: .insufficientSignals),
            catalog: catalog, profile: profile, previousDay: [], catalogAllowed: true, note: nil,
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let byScore = zip(catalog, streamed).sorted { $0.1.baseScore > $1.1.baseScore }.map { $0.0.track.ref }
        #expect(mix.items.map(\.track) == byScore)

        // 资料库候选：沿用"猜你喜欢"的分数与理由。
        let item = GuessYouLikeItem(
            track: StreamFixture.track(9), score: 0.73, reason: .favorite(artistName: "Artist 9", isFresh: true)
        )
        let fromItem = PersonalStreamCandidate.from(item)
        #expect(fromItem.track == item.track)
        #expect(fromItem.baseScore == 0.73)
        #expect(fromItem.reason == item.reason.message)
        #expect(fromItem.source == .library)
    }
}
