import Foundation
import Testing
@testable import MusicMateCore

/// 夹具：曲目 n 为 libraryId `i.n` + catalogId `cn` + ISRC；艺人默认 `Artist n`（互不冷却）。
/// 情境为雨天：对照表 Jazz = 1（中）、Dance = −1（负）、Pop 不在表里（0，无）。
private enum SceneFixture {
    enum Kind { case strong, medium, neutral, negative }

    static func ref(_ n: Int) -> TrackRef {
        TrackRef(libraryId: "i.\(n)", catalogId: "c\(n)", isrc: "USMS2" + String(format: "%07d", n))!
    }

    static func track(
        _ n: Int, title: String? = nil, album: String? = nil, artist: String? = nil, genres: [String] = ["Pop"]
    ) -> RuleTrack {
        RuleTrack(
            ref: ref(n), title: title ?? "Song \(n)", artistName: artist ?? "Artist \(n)", albumTitle: album,
            genreNames: genres
        )
    }

    /// 强：资料库的歌名含 "Rainy"，曲库的是情境搜索词搜来的；中 = Jazz；无 = Pop；负 = Dance。
    /// 来源默认：强为曲库，其余为资料库。
    static func candidate(
        _ n: Int, _ kind: Kind, score: Double = 1, source: PersonalStreamCandidate.Source? = nil, artist: String? = nil
    ) -> PersonalStreamCandidate {
        switch kind {
        case .strong:
            let source = source ?? .catalog
            return PersonalStreamCandidate(
                track: track(n, title: source == .library ? "Rainy Song \(n)" : nil, artist: artist), baseScore: score,
                reason: "强", source: source, sceneSearchTerm: source == .catalog ? "雨天" : nil
            )
        case .medium:
            return PersonalStreamCandidate(
                track: track(n, artist: artist, genres: ["Jazz"]), baseScore: score, reason: "中", source: source ?? .library
            )
        case .neutral:
            return PersonalStreamCandidate(track: track(n, artist: artist), baseScore: score, reason: "无", source: source ?? .library)
        case .negative:
            return PersonalStreamCandidate(
                track: track(n, artist: artist, genres: ["Dance"]), baseScore: score, reason: "负", source: source ?? .library
            )
        }
    }

    static func rainy(
        playCounts: WeatherScenePlayCounts = WeatherScenePlayCounts(),
        configure: (inout WeatherSceneStreamConfig) -> Void = { _ in }
    ) -> PersonalStreamScene {
        var config = WeatherSceneStreamConfig()
        configure(&config)
        return PersonalStreamScene(
            weather: RecommendationWeather(scene: .rainy, config: .sceneStream), playCounts: playCounts, config: config
        )
    }

    static func session(_ candidates: [PersonalStreamCandidate], scene: PersonalStreamScene? = rainy()) -> PersonalStreamSession {
        var session = PersonalStreamSession(profile: makeProfile(), scene: scene)
        session.addCandidates(candidates)
        return session
    }

    /// 选出最多 `count` 首（默认选到池空）。
    static func picks(_ session: inout PersonalStreamSession, count: Int = .max, seed: UInt64) -> [PersonalStreamCandidate] {
        var generator = SeededRandomNumberGenerator(seed: seed)
        var result: [PersonalStreamCandidate] = []
        while result.count < count, let next = session.next(using: &generator) { result.append(next) }
        return result
    }

    static func levels(_ picks: [PersonalStreamCandidate], in session: PersonalStreamSession) -> [WeatherSceneRelevance] {
        picks.compactMap { session.relevance(of: $0) }
    }

    static func makeProfile() -> PreferenceProfile {
        PreferenceProfile(
            artistAffinity: [:], genreAffinity: [:], albumAffinity: [:], trackAffinity: [:],
            artistNames: [:], genreNames: [:], albumNames: [:],
            skippedTracks: [:], recentlyPlayed: [:], searchTerms: [], recognizedArtists: [],
            signalCounts: [.listening: 1], artistSources: [:], albumSources: [:], trackSources: [:],
            searchQueryByArtist: [:], searchQueryByTrack: [:], recognitionByArtist: [:], recognitionByTrack: [:]
        )
    }
}

@Suite("情境连续播放：情境优先（F4a）")
struct PersonalStreamSceneTests {
    private typealias F = SceneFixture

    @Test("分级：强（情境搜索词 / 情境下听过 ≥ 2 次 / 关键词）优先，其次按亲和度分中、负、无")
    func classifyLevels() {
        func level(_ track: RuleTrack, affinity: Double = 0, term: String? = nil, plays: Int = 0) -> WeatherSceneRelevance {
            WeatherSceneRelevance.classify(track, scene: .rainy, affinity: affinity, sceneSearchTerm: term, scenePlayCount: plays)
        }
        #expect(level(F.track(1), term: "雨天") == .strong)
        #expect(level(F.track(1), term: "  ") == .neutral)
        #expect(level(F.track(1), plays: 2) == .strong)
        #expect(level(F.track(1), plays: 1) == .neutral)
        #expect(level(F.track(1, title: "Purple RAIN")) == .strong)
        #expect(level(F.track(1, album: "听雨的夜")) == .strong)
        #expect(level(F.track(1, title: "Dancing in the Rain"), affinity: -1) == .strong)
        #expect(level(F.track(1), affinity: 0.5) == .medium)
        #expect(level(F.track(1), affinity: 0.49) == .neutral)
        #expect(level(F.track(1), affinity: -0.5) == .negative)
        #expect(level(F.track(1), affinity: -0.49) == .neutral)
        #expect(level(F.track(1), affinity: .nan) == .neutral)

        let scene = F.rainy()
        #expect(scene.relevance(of: F.candidate(1, .strong)) == .strong)
        #expect(scene.relevance(of: F.candidate(2, .strong, source: .library)) == .strong)
        #expect(scene.relevance(of: F.candidate(3, .medium)) == .medium)
        #expect(scene.relevance(of: F.candidate(4, .neutral)) == .neutral)
        #expect(scene.relevance(of: F.candidate(5, .negative)) == .negative)
    }

    @Test("关键词：不分大小写、中英都能配；英文要在词首，中文哪里都算；专辑名也算")
    func keywordMatching() {
        let config = WeatherSceneStreamConfig()
        let rain = config.keywords(for: .rainy)
        #expect(WeatherSceneRelevance.matchesKeyword("RAINY DAY", keywords: rain))
        #expect(WeatherSceneRelevance.matchesKeyword("Midnight rain", keywords: rain))
        #expect(WeatherSceneRelevance.matchesKeyword("下雨天", keywords: rain))
        #expect(!WeatherSceneRelevance.matchesKeyword("Last Train Home", keywords: rain))
        #expect(!WeatherSceneRelevance.matchesKeyword("晴天", keywords: rain))
        let night = config.keywords(for: .night)
        #expect(WeatherSceneRelevance.matchesKeyword("TONIGHT", keywords: night))
        #expect(WeatherSceneRelevance.matchesKeyword("月亮代表我的心", keywords: night))
        #expect(WeatherSceneRelevance.matchesKeyword("夜曲", keywords: night))
        #expect(!WeatherSceneRelevance.matchesKeyword("光辉岁月", keywords: night))
        let cold = config.keywords(for: .cold)
        #expect(WeatherSceneRelevance.matchesKeyword("Ice Ice Baby", keywords: cold))
        #expect(!WeatherSceneRelevance.matchesKeyword("The Voice", keywords: cold))
        #expect(!WeatherSceneRelevance.matchesKeyword("Anything", keywords: [""]))
        #expect(WeatherSceneRelevance.matchesKeyword(F.track(1, album: "winter Songs"), scene: .snowy))
        #expect(!WeatherSceneRelevance.matchesKeyword(F.track(1, album: "winter Songs"), scene: .sunny))
    }

    @Test("前 20 首里强 / 中至少占 75%，任意连续 4 首至少 3 首；前 3 首都是；负的不出现；每次不同")
    func quotaKeepsSceneFirst() {
        // 无关的喜好歌、负亲和的歌分数都高得多，也挤不掉配额。
        var candidates = (1...15).map { F.candidate($0, .strong) }
        candidates += (16...30).map { F.candidate($0, .medium, score: 2) }
        candidates += (31...70).map { F.candidate($0, .neutral, score: 10) }
        candidates += (71...80).map { F.candidate($0, .negative, score: 20) }
        var sequences: Set<[TrackRef]> = []
        for seed in 1...6 as ClosedRange<UInt64> {
            var session = F.session(candidates)
            let picks = F.picks(&session, count: 20, seed: seed)
            let related = F.levels(picks, in: session).map(\.isSceneRelated)
            #expect(picks.count == 20)
            #expect(related.filter { $0 }.count >= 15)
            #expect(related.prefix(3).allSatisfy { $0 })
            for start in 0...(related.count - 4) {
                #expect(related[start..<(start + 4)].filter { $0 }.count >= 3)
            }
            #expect(!F.levels(picks, in: session).contains(.negative))
            sequences.insert(picks.map(\.track.ref))
        }
        #expect(sequences.count > 1)
    }

    @Test("强优先于中：配额那几首先选强的，分数高得多的中排在后面")
    func strongBeforeMedium() {
        var candidates = (1...6).map { F.candidate($0, .strong, source: .library) }
        candidates += (7...20).map { F.candidate($0, .medium, score: 10) }
        candidates += (21...40).map { F.candidate($0, .neutral, score: 10) }
        for seed in 1...5 as ClosedRange<UInt64> {
            var session = F.session(candidates)
            #expect(F.levels(F.picks(&session, count: 3, seed: seed), in: session) == [.strong, .strong, .strong])
            // 每首都要强 / 中时：6 首强先出完，再出中。
            var strict = F.session(candidates, scene: F.rainy { $0.quotaMinimumRelated = 4 })
            let levels = F.levels(F.picks(&strict, count: 10, seed: seed), in: strict)
            #expect(levels == Array(repeating: .strong, count: 6) + Array(repeating: .medium, count: 4))
        }
    }

    @Test("同艺人冷却照旧：强的都在冷却中时配额用中，冷却过了再回到强")
    func cooldownFallsBackToMedium() {
        var candidates = (1...4).map { F.candidate($0, .strong, source: .library, artist: "Rain Band") }
        candidates += (5...14).map { F.candidate($0, .medium) }
        candidates += (15...24).map { F.candidate($0, .neutral) }
        var session = F.session(candidates)
        let picks = F.picks(&session, count: 16, seed: 11)
        let band = picks.indices.filter { picks[$0].track.artistName == "Rain Band" }
        #expect(band.first == 0)
        #expect(band.count >= 2)
        #expect(zip(band, band.dropFirst()).allSatisfy { $1 - $0 > 3 })
        #expect(session.relevance(of: picks[1]) == .medium)
        #expect(session.relevance(of: picks[2]) == .medium)
    }

    @Test("有替代时负亲和的歌不出现；非负的选完才轮到负")
    func negativeOnlyAsLastResort() {
        var candidates = (1...10).map { F.candidate($0, .negative, score: 100) }
        candidates += (11...20).map { F.candidate($0, .strong) }
        candidates += (21...30).map { F.candidate($0, .medium) }
        candidates += (31...50).map { F.candidate($0, .neutral, score: 5) }
        var session = F.session(candidates)
        let levels = F.levels(F.picks(&session, seed: 7), in: session)
        #expect(levels.count == 50)
        #expect(!levels.prefix(40).contains(.negative))
        #expect(levels.suffix(10).allSatisfy { $0 == .negative })
    }

    @Test("强 / 中不够时放宽到无，最后才放负，不卡死")
    func relaxesWhenScarce() {
        var candidates = [F.candidate(1, .strong), F.candidate(2, .strong)]
        candidates += (3...12).map { F.candidate($0, .neutral) }
        candidates += (13...15).map { F.candidate($0, .negative) }
        var session = F.session(candidates)
        let levels = F.levels(F.picks(&session, seed: 3), in: session)
        #expect(levels.count == 15)
        #expect(Array(levels.prefix(2)) == [.strong, .strong])
        #expect(levels.dropFirst(2).prefix(10).allSatisfy { $0 == .neutral })
        #expect(levels.suffix(3).allSatisfy { $0 == .negative })
        #expect(session.next() == nil)
    }

    @Test("情境会话第一首可以是曲库歌：资料库没有强相关时取曲库的；资料库有时先用资料库的；不传情境时照旧")
    func firstPickPrefersStrong() {
        let library = (1...12).map { F.candidate($0, .neutral, score: 10) }
        let catalogStrong = (13...15).map { F.candidate($0, .strong) }
        for seed in 1...5 as ClosedRange<UInt64> {
            var generator = SeededRandomNumberGenerator(seed: seed)
            var session = F.session(library + catalogStrong)
            #expect(session.remainingCount(of: .strong, source: .library) == 0)
            #expect(session.remainingCount(of: .strong, source: .catalog) == 3)
            #expect(session.remainingCount(of: .neutral) == 12)
            let first = session.next(using: &generator)
            #expect(first?.source == .catalog)
            #expect(first.flatMap { session.relevance(of: $0) } == .strong)

            var withLibraryStrong = F.session(library + catalogStrong + [F.candidate(16, .strong, source: .library)])
            #expect(withLibraryStrong.next(using: &generator)?.track.ref == F.ref(16))
        }
        var plain = F.session(library + catalogStrong, scene: nil)
        #expect(plain.relevance(of: catalogStrong[0]) == nil)
        #expect(plain.remainingCount(of: .strong) == 0)
        var generator = SeededRandomNumberGenerator(seed: 1)
        #expect(plain.next(using: &generator)?.source == .library)
        #expect(plain.next(using: &generator)?.source == .library)
    }

    @Test("情境播放次数：只算这个情境、没跳过的；同一首歌不同 ID 合计；≥ 2 次算强")
    func scenePlayCounts() {
        let rain = ListeningWeather(scene: .rainy, isDaylight: true, temperatureBand: .comfortable)
        let sun = ListeningWeather(scene: .sunny, isDaylight: true, temperatureBand: .comfortable)
        func event(_ ref: TrackRef, _ weather: ListeningWeather?, _ end: ListeningEndReason = .completed) -> ListeningEvent {
            ListeningEvent(track: ref, startAt: Date(timeIntervalSince1970: 1_700_000_000), observedSeconds: 200,
                           endReason: end, weather: weather)
        }
        let events = [
            event(TrackRef(catalogId: "c1")!, rain), event(TrackRef(libraryId: "i.1")!, rain),
            event(F.ref(2), rain), event(F.ref(2), rain, .skipped),
            event(F.ref(3), sun), event(F.ref(3), sun), event(F.ref(4), nil), event(F.ref(4), nil),
        ]
        let counts = WeatherScenePlayCounts(scene: .rainy, events: events)
        #expect(counts.count(for: F.ref(1)) == 2)
        #expect(counts.count(for: F.ref(2)) == 1)
        #expect(counts.count(for: F.ref(3)) == 0)
        #expect(counts.count(for: F.ref(4)) == 0)
        let scene = F.rainy(playCounts: counts)
        #expect(scene.relevance(of: F.candidate(1, .neutral)) == .strong)
        #expect(scene.relevance(of: F.candidate(2, .neutral)) == .neutral)
        #expect(WeatherScenePlayCounts([(F.ref(5), 1), (F.ref(5), 1), (F.ref(6), 0)]).count(for: F.ref(5)) == 2)
    }
}
