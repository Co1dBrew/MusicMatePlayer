import Foundation
import Testing
@testable import MusicMateCore

/// 夹具：资料库曲目 libraryId `i.N` + catalogId `cN`；曲库曲目 catalogId `cN` + ISRC（同编号即同一首歌）。
/// 默认每首歌一位艺人（`Artist N`），互不触发每艺人限额。
private enum MixFixture {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let day = "2027-01-15"

    static func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    static func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    static func isrc(_ n: Int) -> String { "USMM1" + String(format: "%07d", n) }

    static func libraryTrack(_ n: Int, artist: String? = nil) -> RuleTrack {
        RuleTrack(
            ref: TrackRef(libraryId: "i.\(n)", catalogId: "c\(n)")!, title: "Song \(n)",
            artistName: artist ?? "Artist \(n)", albumTitle: "Album \(n)", duration: 200
        )
    }

    static func catalogTrack(_ n: Int, artist: String? = nil, genres: [String] = []) -> RuleTrack {
        RuleTrack(
            ref: TrackRef(catalogId: "c\(n)", isrc: isrc(n))!, title: "Catalog \(n)",
            artistName: artist ?? "Artist \(n)", genreNames: genres, duration: 180
        )
    }

    /// "猜你喜欢"的结果：按给定顺序，理由为"你常听 艺人"。
    static func local(_ tracks: [RuleTrack]) -> GuessYouLikeResult {
        let items = tracks.enumerated().map { index, track in
            GuessYouLikeItem(
                track: track, score: Double(1_000 - index), reason: .listening(artistName: track.artistName, isFresh: false)
            )
        }
        return GuessYouLikeResult(items: items, unavailableReason: items.isEmpty ? .insufficientSignals : nil)
    }

    static func local(_ numbers: ClosedRange<Int>) -> GuessYouLikeResult { local(numbers.map { libraryTrack($0) }) }

    /// 一次查询的结果：rank 依次为 0, 1, 2…
    static func candidates(_ numbers: ClosedRange<Int>, source: DailyMixSource = .chart) -> [DailyMixCandidate] {
        numbers.enumerated().map { rank, n in DailyMixCandidate(track: catalogTrack(n), source: source, rank: rank) }
    }

    /// 直接构造画像：艺人、流派按展示名给亲和度。
    static func makeProfile(
        artists: [String: Double] = [:], genres: [String: Double] = [:],
        recentlyPlayed: [String: Date] = [:], skipped: [String: Double] = [:],
        searchTerms: [String] = [], recognizedArtists: [String] = [],
        signalCounts: [PreferenceSource: Int] = [.listening: 1]
    ) -> PreferenceProfile {
        func keyed(_ values: [String: Double]) -> [String: Double] {
            Dictionary(uniqueKeysWithValues: values.map { (PreferenceProfile.nameKey($0.key), $0.value) })
        }
        func names(_ values: [String: Double]) -> [String: String] {
            Dictionary(uniqueKeysWithValues: values.keys.map { (PreferenceProfile.nameKey($0), $0) })
        }
        return PreferenceProfile(
            artistAffinity: keyed(artists), genreAffinity: keyed(genres), albumAffinity: [:], trackAffinity: [:],
            artistNames: names(artists), genreNames: names(genres), albumNames: [:],
            skippedTracks: skipped, recentlyPlayed: recentlyPlayed, searchTerms: searchTerms,
            recognizedArtists: recognizedArtists, signalCounts: signalCounts,
            artistSources: [:], albumSources: [:], trackSources: [:],
            searchQueryByArtist: [:], searchQueryByTrack: [:], recognitionByArtist: [:], recognitionByTrack: [:]
        )
    }

    static func compose(
        day: String = MixFixture.day, local: GuessYouLikeResult, catalog: [DailyMixCandidate],
        profile: PreferenceProfile = MixFixture.makeProfile(), previousDay: [TrackRef] = [],
        catalogAllowed: Bool = true, note: DailyMixNote? = nil, targetCount: Int = 50
    ) -> DailyMix {
        DailyMixComposer().compose(
            day: day, local: local, catalog: catalog, profile: profile, previousDay: previousDay,
            catalogAllowed: catalogAllowed, note: note, now: now, targetCount: targetCount
        )
    }

    /// 连续相同值的最长长度。
    static func longestRun(_ flags: [Bool]) -> Int {
        var longest = 0
        var current = 0
        var previous: Bool?
        for flag in flags {
            current = flag == previous ? current + 1 : 1
            previous = flag
            longest = max(longest, current)
        }
        return longest
    }
}

struct DailyMixTests {
    private typealias F = MixFixture

    // MARK: 日键与种子

    @Test func dayKeyFollowsCalendarTimeZoneAcrossMidnight() {
        let utc = F.calendar("UTC")
        let shanghai = F.calendar("Asia/Shanghai")
        let losAngeles = F.calendar("America/Los_Angeles")
        // 2026-11-15 16:00 UTC = 上海 11-16 00:00 = 洛杉矶 11-15 08:00
        let midnight = utc.date(from: DateComponents(year: 2026, month: 11, day: 15, hour: 16))!
        #expect(DailyMixDay.key(for: midnight, calendar: shanghai) == "2026-11-16")
        #expect(DailyMixDay.key(for: midnight.addingTimeInterval(-1), calendar: shanghai) == "2026-11-15")
        #expect(DailyMixDay.key(for: midnight, calendar: utc) == "2026-11-15")
        #expect(DailyMixDay.key(for: midnight, calendar: losAngeles) == "2026-11-15")
        // 跨年与补零：2026-12-31 20:00 UTC = 上海 2027-01-01 04:00 = 洛杉矶 12-31 12:00
        let newYear = utc.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 20))!
        #expect(DailyMixDay.key(for: newYear, calendar: shanghai) == "2027-01-01")
        #expect(DailyMixDay.key(for: newYear, calendar: losAngeles) == "2026-12-31")
    }

    @Test func seedIsFixedFNV1a() {
        #expect(DailyMixDay.seed(forKey: "") == 0xcbf2_9ce4_8422_2325)
        #expect(DailyMixDay.seed(forKey: "a") == 0xaf63_dc4c_8601_ec8c, "FNV-1a 64 的标准测试向量")
        #expect(DailyMixDay.seed(forKey: "2026-11-15") == 0xd378_7633_6833_21e5)
        #expect(DailyMixDay.seed(forKey: "2026-11-16") == 0xd378_7333_6833_1ccc)
    }

    // MARK: 查询规划

    @Test func plannerColdStartHasChartsAndAppleRecommendations() {
        let planner = DailyMixPlanner()
        #expect(planner.plan(profile: F.makeProfile(signalCounts: [:])) == [
            DailyMixQuery(kind: .appleMusicRecommendations, limit: 20),
            DailyMixQuery(kind: .charts, limit: 30),
        ])
        // 只有资料库统计（不算明确信号）：照样查偏好艺人，排行榜仍按冷启动取
        let statsOnly = F.makeProfile(artists: ["Stats": 1], signalCounts: [.libraryStats: 2])
        #expect(planner.plan(profile: statsOnly) == [
            DailyMixQuery(kind: .artistTopSongs(artistName: "Stats"), limit: 10),
            DailyMixQuery(kind: .similarArtists(seedArtistName: "Stats", artistCount: 2), limit: 5),
            DailyMixQuery(kind: .appleMusicRecommendations, limit: 20),
            DailyMixQuery(kind: .charts, limit: 30),
        ])
    }

    @Test func plannerWithSignalsCapsArtistsAndSkipsRecognizedDuplicates() {
        let profile = F.makeProfile(
            artists: ["A": 7, "B": 6, "C": 5, "D": 4, "E": 3, "F": 2, "G": 1],
            searchTerms: ["jazz", "Lo-Fi", "JAZZ", "piano", "rain"],
            recognizedArtists: ["ｂ", "Zed", "e", "Yan", "Xu", "Wu"]
        )
        let queries = DailyMixPlanner().plan(profile: profile)
        let artistQueries = queries.filter {
            if case .artistTopSongs = $0.kind { return true }
            return false
        }
        #expect(artistQueries.count == 5)
        #expect(queries == [
            DailyMixQuery(kind: .artistTopSongs(artistName: "A"), limit: 10),
            DailyMixQuery(kind: .artistTopSongs(artistName: "B"), limit: 10),
            DailyMixQuery(kind: .artistTopSongs(artistName: "C"), limit: 10),
            DailyMixQuery(kind: .artistTopSongs(artistName: "D"), limit: 10),
            DailyMixQuery(kind: .artistTopSongs(artistName: "E"), limit: 10),
            DailyMixQuery(kind: .similarArtists(seedArtistName: "A", artistCount: 2), limit: 5),
            DailyMixQuery(kind: .similarArtists(seedArtistName: "B", artistCount: 2), limit: 5),
            DailyMixQuery(kind: .searchTerm(term: "jazz"), limit: 8),
            DailyMixQuery(kind: .searchTerm(term: "Lo-Fi"), limit: 8),
            DailyMixQuery(kind: .searchTerm(term: "piano"), limit: 8),
            // 全角"ｂ"、小写"e"与偏好艺人 B、E 重复，去掉后取前 3 个
            DailyMixQuery(kind: .recognizedArtist(artistName: "Zed"), limit: 8),
            DailyMixQuery(kind: .recognizedArtist(artistName: "Yan"), limit: 8),
            DailyMixQuery(kind: .recognizedArtist(artistName: "Xu"), limit: 8),
            DailyMixQuery(kind: .appleMusicRecommendations, limit: 20),
            DailyMixQuery(kind: .charts, limit: 10),
        ])
    }

    // MARK: 配额

    @Test func composerSplitsLibraryFortyCatalogSixtyAndInterleaves() {
        let mix = F.compose(local: F.local(1...60), catalog: F.candidates(1001...1100))
        #expect(mix.items.count == 50)
        #expect(mix.items.filter(\.isInLibrary).count == 20)
        #expect(mix.items.filter(\.source.isCatalog).count == 30)
        #expect(F.longestRun(mix.items.map(\.isInLibrary)) <= 2, "资料库与曲库交错")
        #expect(Set(mix.items.compactMap(\.track.libraryId)) == Set((1...20).map { "i.\($0)" }), "取猜你喜欢的前 20 首")
    }

    @Test func composerFillsFromTheOtherSideWhenOneIsShort() {
        let fewLibrary = F.compose(local: F.local(1...5), catalog: F.candidates(1001...1100))
        #expect(fewLibrary.items.count == 50)
        #expect(fewLibrary.items.filter(\.isInLibrary).count == 5)

        let fewCatalog = F.compose(local: F.local(1...100), catalog: F.candidates(1001...1010))
        #expect(fewCatalog.items.count == 50)
        #expect(fewCatalog.items.filter(\.isInLibrary).count == 40)

        let bothShort = F.compose(local: F.local(1...10), catalog: F.candidates(1001...1015))
        #expect(bothShort.items.count == 25)
    }

    // MARK: 去重、排除、限额

    @Test func duplicatesKeepLibraryVersionAndBestCatalogSource() {
        let local = F.local([F.libraryTrack(1, artist: "Same")])
        let catalog = [
            DailyMixCandidate(track: F.catalogTrack(1, artist: "Same"), source: .artistTopSongs(artistName: "Same"), rank: 0),
            DailyMixCandidate(track: F.catalogTrack(1002), source: .chart, rank: 0),
            DailyMixCandidate(track: F.catalogTrack(1002), source: .searchTerm(term: "lofi"), rank: 3),
        ]
        let mix = F.compose(local: local, catalog: catalog)
        #expect(mix.items.count == 2)
        let libraryItem = mix.items.first { $0.track.catalogId == "c1" }
        #expect(libraryItem?.isInLibrary == true)
        #expect(libraryItem?.track.libraryId == "i.1")
        #expect(libraryItem?.source == .library(reasonMessage: "你常听 Same"))
        #expect(mix.items.first { $0.track.catalogId == "c1002" }?.source == .searchTerm(term: "lofi"), "曲库重复保留分高的来源")
    }

    @Test func excludesRecentlyPlayedPreviousDayAndSkipped() {
        let library = (1...6).map { F.libraryTrack($0) }
        let profile = F.makeProfile(
            recentlyPlayed: [
                library[0].ref.preferredKey: F.daysAgo(3), // 7 天内
                library[1].ref.preferredKey: F.daysAgo(8), // 超过 7 天：保留
                library[4].ref.preferredKey: F.daysAgo(7), // 正好 7 天：含边界
                "catalog:c1001": F.daysAgo(1), // 画像记的是 catalogId，候选的 preferredKey 是 ISRC
            ],
            skipped: [library[2].ref.preferredKey: 0.7, "isrc:" + F.isrc(1002): 0.1]
        )
        let previousDay = [TrackRef(libraryId: "i.4")!, TrackRef(catalogId: "c1003")!]
        let mix = F.compose(local: F.local(library), catalog: F.candidates(1001...1004), profile: profile, previousDay: previousDay)
        #expect(Set(mix.items.compactMap(\.track.catalogId)) == ["c2", "c6", "c1004"])
    }

    @Test func capsThreeTracksPerArtistAcrossLibraryAndCatalog() {
        let local = F.local([F.libraryTrack(1, artist: "Ann"), F.libraryTrack(2, artist: "ann"), F.libraryTrack(3, artist: "Bob")])
        let annTop = (0..<5).map {
            DailyMixCandidate(track: F.catalogTrack(1001 + $0, artist: "ANN"), source: .artistTopSongs(artistName: "Ann"), rank: $0)
        }
        let bobCharts = (0..<5).map { DailyMixCandidate(track: F.catalogTrack(1011 + $0, artist: "Bob"), source: .chart, rank: $0) }
        let mix = F.compose(local: local, catalog: annTop + bobCharts)
        let perArtist = Dictionary(grouping: mix.items) { PreferenceProfile.nameKey($0.artistName) }.mapValues(\.count)
        #expect(perArtist == ["ann": 3, "bob": 3])
        // Ann 的两首资料库歌都在，曲库只补排名最高的一首
        #expect(mix.items.filter { !$0.isInLibrary && $0.artistName == "ANN" }.map(\.track.catalogId) == ["c1001"])
    }

    @Test func catalogScoresFollowSourcePriorityAndAffinity() {
        let sources: [DailyMixSource] = [
            .chart, .appleMusicRecommendation, .similarArtist(artistName: "S", seedArtistName: "A"),
            .searchTerm(term: "lofi"), .artistTopSongs(artistName: "A"), .recognizedArtist(artistName: "R"),
        ]
        let catalog = sources.enumerated().map { index, source in
            DailyMixCandidate(track: F.catalogTrack(1001 + index), source: source, rank: 0)
        }
        let top = F.compose(local: F.local([]), catalog: catalog, targetCount: 3)
        #expect(Set(top.items.map(\.source)) == [sources[3], sources[4], sources[5]])

        // 同为排行榜：偏好艺人、偏好流派的歌排名靠后也先选
        let profile = F.makeProfile(artists: ["Fav": 5], genres: ["Jazz": 2])
        let charts = [
            DailyMixCandidate(track: F.catalogTrack(1101, artist: "Other"), source: .chart, rank: 0),
            DailyMixCandidate(track: F.catalogTrack(1102, artist: "Fav"), source: .chart, rank: 5),
            DailyMixCandidate(track: F.catalogTrack(1103, artist: "Cat", genres: ["jazz"]), source: .chart, rank: 3),
        ]
        let picked = F.compose(local: F.local([]), catalog: charts, profile: profile, targetCount: 2)
        #expect(Set(picked.items.map(\.artistName)) == ["Fav", "Cat"])
    }

    // MARK: 顺序、开关与持久化

    @Test func sameDayIsStableAndAnotherDayReorders() {
        let local = F.local(1...40)
        let catalog = F.candidates(1001...1060)
        let today = F.compose(day: "2026-11-15", local: local, catalog: catalog)
        let again = F.compose(day: "2026-11-15", local: local, catalog: catalog)
        let tomorrow = F.compose(day: "2026-11-16", local: local, catalog: catalog)
        #expect(today == again)
        #expect(today.items.map(\.track) != tomorrow.items.map(\.track))
        #expect(Set(today.items.map(\.id)) == Set(tomorrow.items.map(\.id)), "只换顺序，不换歌")
    }

    @Test func libraryOnlyWhenCatalogNotAllowedPassesNoteThrough() {
        let mix = F.compose(
            local: F.local(1...30), catalog: F.candidates(1001...1100), catalogAllowed: false, note: .libraryOnlyNotSubscribed
        )
        #expect(mix.items.count == 30)
        #expect(mix.items.allSatisfy { $0.isInLibrary && !$0.source.isCatalog })
        #expect(mix.note == .libraryOnlyNotSubscribed)
        #expect(mix.day == F.day)
        #expect(mix.generatedAt == F.now)
    }

    @Test func dailyMixRoundTripsThroughJSONAndChecksDay() throws {
        let sources: [DailyMixSource] = [
            .library(reasonMessage: "你常听 A"), .artistTopSongs(artistName: "A"),
            .similarArtist(artistName: "A", seedArtistName: "B"), .searchTerm(term: "lofi"),
            .recognizedArtist(artistName: "A"), .appleMusicRecommendation, .chart,
        ]
        #expect(sources.map(\.message) == [
            "你常听 A", "A 的热门歌", "和 B 风格相近：A", "你搜索过「lofi」", "你识别过 A",
            "来自 Apple Music 为你推荐", "Apple Music 热门榜单",
        ])
        #expect(sources.map(\.isCatalog) == [false, true, true, true, true, true, true])
        let items = sources.enumerated().map { index, source in
            DailyMixItem(
                track: index == 0 ? TrackRef(libraryId: "i.1", catalogId: "c1")! : TrackRef(catalogId: "c\(index)", isrc: F.isrc(index))!,
                title: "Song \(index)", artistName: "A", albumTitle: index.isMultiple(of: 2) ? "Album" : nil,
                duration: index.isMultiple(of: 3) ? nil : 201.5, isInLibrary: index == 0, source: source
            )
        }
        let mix = DailyMix(day: "2026-11-15", generatedAt: F.now, items: items, note: .coldStart)
        let decoded = try JSONDecoder().decode(DailyMix.self, from: JSONEncoder().encode(mix))
        #expect(decoded == mix)
        #expect(mix.isCurrent(day: "2026-11-15"))
        #expect(!mix.isCurrent(day: "2026-11-16"))
        #expect(DailyMixNote.allCases.map(\.message) == [
            "订阅 Apple Music 后，每日推荐会加入曲库里的新歌",
            "暂时连不上 Apple Music，今天先从你的资料库推荐",
            "多听、收藏或搜索一些歌后，每日推荐会更懂你",
        ])
    }
}
