import Foundation
import Testing
@testable import MusicMateCore

/// 夹具：资料库曲目 libraryId `i.N` + catalogId `cN`；曲库曲目 catalogId `cN` + ISRC。每首歌一位艺人（`Artist N`）。
private enum WeatherMixFixture {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let day = "2027-01-15"

    static func libraryTrack(_ n: Int, genres: [String]) -> RuleTrack {
        RuleTrack(
            ref: TrackRef(libraryId: "i.\(n)", catalogId: "c\(n)")!, title: "Song \(n)", artistName: "Artist \(n)",
            genreNames: genres, duration: 200
        )
    }

    static func catalogTrack(_ n: Int, genres: [String]) -> RuleTrack {
        RuleTrack(
            ref: TrackRef(catalogId: "c\(n)", isrc: "USMM1" + String(format: "%07d", n))!, title: "Catalog \(n)",
            artistName: "Artist \(n)", genreNames: genres, duration: 180
        )
    }

    static func listening(_ n: Int) -> RecommendationReason { .listening(artistName: "Artist \(n)", isFresh: false) }

    /// "猜你喜欢"的结果：按给定顺序（编号、流派、分数），理由为"你常听 艺人"。
    static func local(_ entries: [(Int, String, Double)]) -> GuessYouLikeResult {
        let items = entries.map { n, genre, score in
            GuessYouLikeItem(track: libraryTrack(n, genres: [genre]), score: score, reason: listening(n))
        }
        return GuessYouLikeResult(items: items, unavailableReason: nil)
    }

    /// 排行榜候选：rank 依次为 0, 1, 2…（空画像下分数 0.30、0.28、0.26…）。
    static func charts(_ genres: [String], from first: Int = 101) -> [DailyMixCandidate] {
        genres.enumerated().map { rank, genre in
            DailyMixCandidate(track: catalogTrack(first + rank, genres: [genre]), source: .chart, rank: rank)
        }
    }

    static var profile: PreferenceProfile {
        PreferenceProfile(
            artistAffinity: [:], genreAffinity: [:], albumAffinity: [:], trackAffinity: [:],
            artistNames: [:], genreNames: [:], albumNames: [:],
            skippedTracks: [:], recentlyPlayed: [:], searchTerms: [],
            recognizedArtists: [], signalCounts: [.listening: 1],
            artistSources: [:], albumSources: [:], trackSources: [:],
            searchQueryByArtist: [:], searchQueryByTrack: [:], recognitionByArtist: [:], recognitionByTrack: [:]
        )
    }

    /// 不打散、不错开同艺人（输出顺序即挑选顺序）。
    static func orderedTitles(
        local: GuessYouLikeResult, catalog: [DailyMixCandidate] = [], catalogAllowed: Bool = true, targetCount: Int,
        weather: RecommendationWeather?
    ) -> [String] {
        var config = DailyMixComposerConfig()
        config.shuffleStrength = 0
        config.artistSpreadLookahead = 0
        return DailyMixComposer(config: config).compose(
            day: day, local: local, catalog: catalog, profile: profile, previousDay: [], catalogAllowed: catalogAllowed,
            note: nil, now: now, targetCount: targetCount, weather: weather
        ).items.map(\.title)
    }
}

struct RecommendationWeatherTests {
    private typealias F = WeatherMixFixture
    private let rainy = RecommendationWeather(scene: .rainy)

    // MARK: 分数、理由与搜索词

    @Test func adjustmentNeverExceedsTwentyPercentInAnyScene() {
        let genreLists: [[String]] = [["Jazz"], ["Dance"], ["Pop"], ["Music"], [], ["Jazz", "Dance"], ["爵士", "R&B"], ["Classical"]]
        for scene in WeatherScene.allCases {
            let weather = RecommendationWeather(scene: scene)
            #expect(weather.config.maximumAdjustment == 0.2)
            for (index, genres) in genreLists.enumerated() {
                let track = F.catalogTrack(index, genres: genres)
                for score in [1.0, 0.3, -0.5, 250] {
                    #expect(abs(weather.adjustedScore(score, for: track) - score) <= 0.2 * abs(score) + 1e-12)
                }
            }
        }
    }

    @Test func rainyFavorsTableGenresAndWritesReasons() {
        let jazz = F.catalogTrack(1, genres: ["Jazz"])
        let soul = F.catalogTrack(2, genres: ["Soul"])
        let pop = F.catalogTrack(3, genres: ["Pop"])
        let dance = F.catalogTrack(4, genres: ["Dance"])
        #expect(abs(rainy.adjustedScore(1, for: jazz) - 1.2) < 1e-12)
        #expect(abs(rainy.adjustedScore(1, for: soul) - 1.1) < 1e-12)
        #expect(rainy.adjustedScore(1, for: pop) == 1)
        #expect(abs(rainy.adjustedScore(1, for: dance) - 0.8) < 1e-12)

        #expect(rainy.reason(for: jazz, source: .chart, baseReason: "Apple Music 热门榜单") == "适合雨天 · Apple Music 热门榜单")
        #expect(rainy.reason(for: soul, source: nil, baseReason: "") == "适合雨天")
        #expect(rainy.reason(for: pop, source: .chart, baseReason: "Apple Music 热门榜单") == nil)
        #expect(rainy.reason(for: dance, source: .chart, baseReason: "Apple Music 热门榜单") == nil)
        #expect(RecommendationWeather(scene: .snowy).reason(for: jazz, source: nil, baseReason: "x") == "适合雪天 · x")
        // 天气搜索词搜到的只写“适合雨天”（不论流派，不区分大小写）；用户自己的搜索词不算。
        #expect(rainy.reason(for: pop, source: .searchTerm(term: "Rainy Day"), baseReason: "你搜索过「Rainy Day」") == "适合雨天")
        #expect(rainy.reason(for: pop, source: .searchTerm(term: "周杰伦"), baseReason: "你搜索过「周杰伦」") == nil)
    }

    /// 习惯接口（FR-WX-10 才有数据）：记录不少于 30 条时以习惯为主，调整仍不超过 ±20%；不足 30 条只看对照表。
    @Test func habitWithEnoughRecordsLeadsWithinTheSameCap() {
        let pop = F.catalogTrack(1, genres: ["Pop"])
        let habit = WeatherHabit(scene: .rainy, genrePlayCounts: ["Pop": 40], artistPlayCounts: [:], totalRecords: 40)
        let weather = RecommendationWeather(scene: .rainy, habit: habit)
        #expect(abs(weather.affinity(of: pop) - 0.7) < 1e-12)
        #expect(abs(weather.adjustedScore(1, for: pop) - 1.14) < 1e-12)
        #expect(weather.reason(for: pop, source: nil, baseReason: "") == "适合雨天")
        let few = WeatherHabit(scene: .rainy, genrePlayCounts: ["Pop": 29], artistPlayCounts: [:], totalRecords: 29)
        #expect(RecommendationWeather(scene: .rainy, habit: few).adjustedScore(1, for: pop) == 1)
    }

    @Test func searchQueryIsOneSceneTermUnlessAlreadySearched() throws {
        let terms = WeatherMapping.searchTerms(for: .rainy)
        let picked = (0 ..< UInt64(terms.count)).compactMap { rainy.searchQuery(variant: $0) }
        let pickedTerms = picked.compactMap { query -> String? in
            if case let .searchTerm(term) = query.kind { term } else { nil }
        }
        #expect(pickedTerms == terms)
        #expect(picked.allSatisfy { $0.limit == RecommendationWeather.searchLimit })
        // 同一天总是同一个词。
        let today = try #require(rainy.searchQuery(forDay: F.day))
        #expect(rainy.searchQuery(forDay: F.day) == today)
        #expect(picked.contains(today))
        // 用户自己搜过同一个词（按 nameKey，不区分大小写）：不再加。
        let searched = [DailyMixQuery(kind: .searchTerm(term: "RAINY DAY"), limit: 8)]
        #expect(rainy.searchQuery(variant: 2, excluding: searched) == nil)
        #expect(rainy.searchQuery(variant: 0, excluding: searched) != nil)
    }

    // MARK: 每日推荐合并

    /// 不传天气与传 nil 的结果完全相同，缓存里也不多出字段（与 1.3 的缓存格式相同）。
    @Test func composerWithoutWeatherMatchesTheOneThreeResult() throws {
        let genres = ["Jazz", "Pop", "Dance", "Rock", "R&B/Soul"]
        let local = F.local((1 ... 40).map { ($0, genres[$0 % genres.count], Double(500 - $0)) })
        let catalog = F.charts((0 ..< 60).map { genres[$0 % genres.count] })
        let composer = DailyMixComposer()
        let plain = composer.compose(
            day: F.day, local: local, catalog: catalog, profile: F.profile, previousDay: [], catalogAllowed: true,
            note: nil, now: F.now
        )
        let off = composer.compose(
            day: F.day, local: local, catalog: catalog, profile: F.profile, previousDay: [], catalogAllowed: true,
            note: nil, now: F.now, weather: nil
        )
        #expect(plain.items.count == 30)
        #expect(off == plain)
        #expect(off.items.allSatisfy { $0.weatherReason == nil && $0.reasonMessage == $0.source.message })
        let data = try JSONEncoder().encode(off)
        #expect(!String(decoding: data, as: UTF8.self).contains("weatherReason"))
        #expect(try JSONDecoder().decode(DailyMix.self, from: data) == plain)
        // 同一组输入有天气时确实会变（上面相同不是因为天气本来就不影响它）。
        let rain = composer.compose(
            day: F.day, local: local, catalog: catalog, profile: F.profile, previousDay: [], catalogAllowed: true,
            note: nil, now: F.now, weather: rainy
        )
        #expect(rain != plain)
    }

    /// 资料库：130 Pop、115 Pop、100 Jazz、90 Dance、80 Pop。雨天爵士 ×1.2 = 120，越过 115、越不过 130；舞曲 ×0.8 = 72 落到 80 之后。
    @Test func weatherMovesLibrarySongsWithinTwentyPercent() {
        let local = F.local([(1, "Pop", 130), (2, "Pop", 115), (3, "Jazz", 100), (4, "Dance", 90), (5, "Pop", 80)])
        #expect(F.orderedTitles(local: local, catalogAllowed: false, targetCount: 5, weather: nil)
            == ["Song 1", "Song 2", "Song 3", "Song 4", "Song 5"])
        #expect(F.orderedTitles(local: local, catalogAllowed: false, targetCount: 5, weather: rainy)
            == ["Song 1", "Song 3", "Song 2", "Song 5", "Song 4"])
        // 只挑 2 首：雨天爵士挤进来。
        #expect(F.orderedTitles(local: local, catalogAllowed: false, targetCount: 2, weather: rainy) == ["Song 1", "Song 3"])
    }

    /// "猜你喜欢"的顺序含同艺人衰减、分数不单调；流派都不在雨天对照表里时顺序不变。
    @Test func weatherKeepsGuessYouLikeOrderForUnaffectedSongs() {
        let local = F.local([(1, "Pop", 130), (2, "Rock", 100), (3, "Pop", 120), (4, "Folk", 90)])
        #expect(F.orderedTitles(local: local, catalogAllowed: false, targetCount: 4, weather: rainy)
            == ["Song 1", "Song 2", "Song 3", "Song 4"])
    }

    /// 曲库：排行榜分数 0.30、0.28、0.26、0.24、0.22；rank 3 是爵士，×1.2 = 0.288，越过 0.28、越不过 0.30。
    @Test func weatherMovesCatalogCandidatesWithinTwentyPercent() {
        let catalog = F.charts(["Pop", "Pop", "Pop", "Jazz", "Pop"])
        #expect(F.orderedTitles(local: F.local([]), catalog: catalog, targetCount: 5, weather: nil)
            == ["Catalog 101", "Catalog 102", "Catalog 103", "Catalog 104", "Catalog 105"])
        #expect(F.orderedTitles(local: F.local([]), catalog: catalog, targetCount: 5, weather: rainy)
            == ["Catalog 101", "Catalog 104", "Catalog 102", "Catalog 103", "Catalog 105"])
    }

    @Test func dailyMixItemsCarryWeatherReasons() {
        let local = F.local([(1, "Jazz", 100), (2, "Pop", 90)])
        let catalog = [
            DailyMixCandidate(track: F.catalogTrack(101, genres: ["Pop"]), source: .searchTerm(term: "雨天"), rank: 0),
            DailyMixCandidate(track: F.catalogTrack(102, genres: ["Pop"]), source: .searchTerm(term: "周杰伦"), rank: 0),
            DailyMixCandidate(track: F.catalogTrack(103, genres: ["R&B/Soul"]), source: .chart, rank: 0),
        ]
        let mix = DailyMixComposer().compose(
            day: F.day, local: local, catalog: catalog, profile: F.profile, previousDay: [], catalogAllowed: true,
            note: nil, now: F.now, targetCount: 10, weather: rainy
        )
        let reasons = Dictionary(uniqueKeysWithValues: mix.items.map { ($0.title, $0.reasonMessage) })
        #expect(reasons.count == 5)
        #expect(reasons["Song 1"] == "适合雨天 · " + F.listening(1).message)
        #expect(reasons["Song 2"] == F.listening(2).message)
        #expect(reasons["Catalog 101"] == "适合雨天")
        #expect(reasons["Catalog 102"] == "你搜索过「周杰伦」")
        #expect(reasons["Catalog 103"] == "适合雨天 · Apple Music 热门榜单")
    }

    /// FR-WX-05：当天天气只在参考天气与当天天气是同一个情境时写进结果（页顶说明与条目的“适合雨天”一致），不影响挑歌。
    @Test func outlookIsWrittenOnlyWithMatchingWeather() {
        let local = F.local([(1, "Jazz", 100), (2, "Pop", 90)])
        let outlook = DailyWeatherOutlook(
            scene: .rainy, summary: "今天小雨转阴", firstHalf: .lightRain, secondHalf: .cloudy, hourCount: 12
        )
        func compose(_ weather: RecommendationWeather?, _ outlook: DailyWeatherOutlook?) -> DailyMix {
            DailyMixComposer().compose(
                day: F.day, local: local, catalog: [], profile: F.profile, previousDay: [], catalogAllowed: true,
                note: nil, now: F.now, targetCount: 10, weather: weather, outlook: outlook
            )
        }
        let mix = compose(rainy, outlook)
        #expect(mix.weather == DailyMixWeather(scene: .rainy, summary: "今天小雨转阴"))
        #expect(mix.weatherHeadline == "今天小雨转阴 · 多了些适合雨天的歌")
        #expect(mix.items == compose(rainy, nil).items)
        // 情境不同、关掉“推荐参考天气”、没有当天天气：都不写；关掉时与 1.3 完全相同。
        #expect(compose(RecommendationWeather(scene: .sunny), outlook).weather == nil)
        #expect(compose(nil, outlook) == compose(nil, nil))
        #expect(compose(nil, outlook).weather == nil)
        #expect(compose(rainy, nil).weather == nil)
    }
}
