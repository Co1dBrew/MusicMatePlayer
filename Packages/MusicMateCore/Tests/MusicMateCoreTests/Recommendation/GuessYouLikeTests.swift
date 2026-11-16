import Foundation
import Testing
@testable import MusicMateCore

/// 夹具：固定的 now；资料库曲目按编号生成（libraryId `i.N` + catalogId `cNNN`，`preferredKey` 随编号递增）。
private enum GuessFixture {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    static func ref(_ n: Int) -> TrackRef { TrackRef(libraryId: "i.\(n)", catalogId: String(format: "c%03d", n))! }

    static func track(
        _ n: Int, artist: String, album: String? = nil, genres: [String] = [],
        lastPlayed: Date? = nil, playCount: Int? = nil, duration: TimeInterval? = 200
    ) -> RuleTrack {
        RuleTrack(
            ref: ref(n), title: "Song \(n)", artistName: artist, albumTitle: album, genreNames: genres,
            lastPlayedDate: lastPlayed, playCount: playCount, duration: duration
        )
    }

    static func saved(_ n: Int, artist: String, favorite: Bool = true, at date: Date? = now) -> SavedTrackSignal {
        SavedTrackSignal(track: ref(n), title: "Song \(n)", artistName: artist, addedAt: date, isFavorite: favorite)
    }

    static func event(_ n: Int, _ reason: ListeningEndReason, seconds: TimeInterval = 200, at date: Date = now) -> ListeningEvent {
        ListeningEvent(track: ref(n), startAt: date, observedSeconds: seconds, endReason: reason)
    }

    /// 搜索艺人名并从结果里打开了这位艺人。
    static func searchedArtist(_ name: String, at date: Date = now) -> SearchHistoryEntry {
        SearchHistoryEntry(query: name, date: date, selection: .init(kind: .artist, title: name))
    }

    static func profile(_ signals: PreferenceSignals, config: PreferenceProfileConfig = PreferenceProfileConfig()) -> PreferenceProfile {
        PreferenceProfileBuilder(config: config).build(from: signals, now: now)
    }

    static func rank(_ signals: PreferenceSignals, limit: Int = 50) -> GuessYouLikeResult {
        GuessYouLikeRanker().rank(profile: profile(signals), library: signals.library, now: now, limit: limit)
    }

    static func artist(_ profile: PreferenceProfile, _ name: String) -> Double {
        profile.artistAffinity[PreferenceProfile.nameKey(name)] ?? 0
    }

    static func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }
}

struct GuessYouLikeTests {
    private typealias F = GuessFixture
    private let now = GuessFixture.now

    // MARK: 偏好画像

    @Test func decayHalvesWeightEveryHalfLife() {
        let library = [F.track(1, artist: "A"), F.track(2, artist: "B"), F.track(3, artist: "C"), F.track(4, artist: "D")]
        let saved = [
            F.saved(1, artist: "A", at: now), F.saved(2, artist: "B", at: F.daysAgo(30)),
            F.saved(3, artist: "C", at: F.daysAgo(60)), F.saved(4, artist: "D", at: nil),
        ]
        let signals = PreferenceSignals(library: library, savedTracks: saved)
        let profile = F.profile(signals)
        #expect(F.close(F.artist(profile, "A"), 3))
        #expect(F.close(F.artist(profile, "B"), 1.5))
        #expect(F.close(F.artist(profile, "C"), 0.75))
        #expect(F.close(F.artist(profile, "D"), 3), "没有日期的不衰减")

        var slower = PreferenceProfileConfig()
        slower.halfLifeDays = 60
        #expect(F.close(F.artist(F.profile(signals, config: slower), "C"), 1.5))
    }

    @Test func eachSignalRaisesItsArtist() {
        let library = [
            F.track(1, artist: "Listen"), F.track(2, artist: "Fav"), F.track(3, artist: "List"),
            F.track(4, artist: "Seek"), F.track(5, artist: "Query Band"), F.track(6, artist: "Recog"),
            F.track(7, artist: "Stats", playCount: 10), F.track(8, artist: "Quiet"),
        ]
        let signals = PreferenceSignals(
            library: library,
            listeningEvents: [F.event(1, .completed, at: F.daysAgo(1))],
            savedTracks: [F.saved(2, artist: "Fav"), F.saved(3, artist: "List", favorite: false)],
            searches: [F.searchedArtist("Seek", at: F.daysAgo(1)), SearchHistoryEntry(query: "query", date: F.daysAgo(2))],
            recognitions: [RecognitionHistoryEntry(title: "Hit", artistName: "Recog", date: F.daysAgo(1))]
        )
        let profile = F.profile(signals)
        let primary = Dictionary(uniqueKeysWithValues: profile.topArtists(limit: 20).map { ($0.name, $0.primarySource) })
        let expected: [String: PreferenceSource] = [
            "Listen": .listening, "Fav": .favorite, "List": .playlist, "Seek": .search,
            "Query Band": .search, "Recog": .recognition, "Stats": .libraryStats,
        ]
        #expect(primary == expected)
        #expect(F.artist(profile, "Quiet") == 0)
        let counts: [PreferenceSource: Int] = [
            .listening: 1, .favorite: 1, .playlist: 1, .search: 2, .recognition: 1, .libraryStats: 1,
        ]
        #expect(profile.signalCounts == counts)
        #expect(profile.hasExplicitSignals)
        #expect(profile.searchTerms == ["Seek", "query"])
        #expect(profile.recognizedArtists == ["Recog"])

        let libraryOnly = F.profile(PreferenceSignals(library: library))
        #expect(!libraryOnly.hasExplicitSignals)
        #expect(libraryOnly.topArtists(limit: 5).map(\.name) == ["Stats"])
    }

    @Test func partialListensCountAndQuickSkipsAreNegative() {
        let library = [
            F.track(1, artist: "Long"), F.track(2, artist: "Half", duration: 100), F.track(3, artist: "Short"),
            F.track(4, artist: "Skip"), F.track(5, artist: "Late Skip"),
        ]
        let events = [
            F.event(1, .switched, seconds: 60), F.event(2, .interrupted, seconds: 50), F.event(3, .switched, seconds: 20),
            F.event(4, .skipped, seconds: 10), F.event(5, .skipped, seconds: 40),
        ]
        let profile = F.profile(PreferenceSignals(library: library, listeningEvents: events))
        #expect(F.close(F.artist(profile, "Long"), 0.5))
        #expect(F.close(F.artist(profile, "Half"), 0.5), "听满时长一半也算")
        #expect(F.artist(profile, "Short") == 0)
        #expect(F.close(F.artist(profile, "Skip"), -0.2))
        #expect(F.artist(profile, "Late Skip") == 0, "跳过但听了 30 秒以上不加不扣")
        let skippedKey = F.ref(4).preferredKey
        #expect(F.close(profile.trackAffinity[skippedKey] ?? 0, -0.7))
        #expect(F.close(profile.skippedTracks[skippedKey] ?? 0, 0.7))
        #expect(profile.skippedTracks[F.ref(5).preferredKey] == nil)
        #expect(profile.signalCounts[.listening] == 3)
        #expect(profile.recentlyPlayed.count == 5, "每条收听记录都记播放时间")
    }

    // MARK: 排序

    @Test func skipPenaltyPushesTrackDown() throws {
        let library = [F.track(1, artist: "A"), F.track(2, artist: "A")]
        let base = PreferenceSignals(library: library, searches: [F.searchedArtist("A")])
        #expect(F.rank(base).items.map(\.track.ref) == [F.ref(1), F.ref(2)])

        var skipped = base
        skipped.listeningEvents = [F.event(1, .skipped, seconds: 10, at: F.daysAgo(5))]
        let items = F.rank(skipped).items
        try #require(items.count == 2)
        #expect(items.map(\.track.ref) == [F.ref(2), F.ref(1)])
        #expect(items[1].score < items[0].score)
    }

    @Test func tracksPlayedWithinTwoDaysAreExcluded() {
        let library = [
            F.track(1, artist: "A"), F.track(2, artist: "A", lastPlayed: F.daysAgo(1), playCount: 3),
            F.track(3, artist: "A"), F.track(4, artist: "A"),
        ]
        let signals = PreferenceSignals(
            library: library,
            listeningEvents: [F.event(1, .completed, at: F.daysAgo(1)), F.event(3, .completed, at: F.daysAgo(3))],
            searches: [F.searchedArtist("A")]
        )
        #expect(Set(F.rank(signals).items.map(\.track.ref)) == [F.ref(3), F.ref(4)])
    }

    @Test func rerankCapsArtistsAndSpreadsAlbums() {
        let stars = (1...5).map { F.track($0, artist: "Star", album: "S") }
        let band = [
            F.track(6, artist: "Band", album: "X"), F.track(7, artist: "Band", album: "X"), F.track(8, artist: "Band", album: "Y"),
        ]
        let signals = PreferenceSignals(
            library: stars + band,
            savedTracks: (1...5).map { F.saved($0, artist: "Star") },
            searches: [F.searchedArtist("Band")]
        )
        let items = F.rank(signals).items
        #expect(items.filter { $0.track.artistName == "Star" }.count == 3)
        // 三首同分：选了 X 的一首后，Y 的那首（只受艺人降权）排在 X 的另一首（艺人 + 专辑降权）前面。
        #expect(items.filter { $0.track.artistName == "Band" }.map(\.track.ref) == [F.ref(6), F.ref(8), F.ref(7)])
        #expect(F.rank(signals, limit: 2).items.count == 2)
    }

    @Test func unavailableReasons() {
        let empty = F.rank(PreferenceSignals())
        #expect(empty.items.isEmpty)
        #expect(empty.unavailableReason == .emptyLibrary)
        #expect(empty.unavailableReason?.message.contains("资料库里还没有歌曲") == true)

        let catalogOnly = [RuleTrack(ref: TrackRef(catalogId: "c1")!, title: "Song", artistName: "A")]
        let catalog = F.rank(PreferenceSignals(library: catalogOnly, searches: [F.searchedArtist("A")]))
        #expect(catalog.unavailableReason == .emptyLibrary)

        let none = F.rank(PreferenceSignals(library: [F.track(1, artist: "A"), F.track(2, artist: "B")]))
        #expect(none.items.isEmpty)
        #expect(none.unavailableReason == .insufficientSignals)
        #expect(none.unavailableReason?.message.contains("多听几首") == true)

        // 只有一条很久以前的收藏：分数不过阈值，同样没有推荐。
        let stale = [F.track(1, artist: "A", lastPlayed: F.daysAgo(3)), F.track(2, artist: "A", lastPlayed: F.daysAgo(4))]
        let weak = PreferenceSignals(library: stale, savedTracks: [F.saved(1, artist: "A", at: F.daysAgo(300))])
        #expect(F.profile(weak).hasExplicitSignals)
        let weakResult = F.rank(weak)
        #expect(weakResult.items.isEmpty)
        #expect(weakResult.unavailableReason == .insufficientSignals)
    }

    @Test func favoriteReason() throws {
        let library = [
            F.track(1, artist: "A", album: "AA"), F.track(2, artist: "A", album: "AA"),
            F.track(3, artist: "A", album: "AA", lastPlayed: F.daysAgo(10), playCount: 2),
        ]
        let items = F.rank(PreferenceSignals(library: library, savedTracks: [F.saved(1, artist: "A")])).items
        try #require(items.count == 3)
        #expect(items[0].track.ref == F.ref(1))
        #expect(items[0].reason == .favorite(artistName: "A", isFresh: true))
        #expect(items[0].reason.message == "你收藏过 A 的歌（还没怎么听过）")
        let played = try #require(items.first { $0.track.ref == F.ref(3) })
        #expect(played.reason.message == "你收藏过 A 的歌", "10 天前播过，不算还没怎么听过")
    }

    @Test func searchReasonUsesLatestQuery() throws {
        let library = [F.track(1, artist: "Beta Band"), F.track(2, artist: "Gamma")]
        let searches = [
            SearchHistoryEntry(query: "beta", date: F.daysAgo(3)), SearchHistoryEntry(query: " Beta ", date: F.daysAgo(1)),
        ]
        let signals = PreferenceSignals(library: library, searches: searches)
        #expect(F.profile(signals).searchTerms == ["Beta"])
        let items = F.rank(signals).items
        try #require(items.count == 1)
        #expect(items[0].reason == .search(query: "Beta", isFresh: true))
        #expect(items[0].reason.message == "你搜索过「Beta」（还没怎么听过）")
    }

    @Test func recognitionAndGenreReasons() {
        let library = [
            F.track(1, artist: "Cora"), F.track(2, artist: "Other", genres: ["Jazz"]),
            F.track(3, artist: "Plain", genres: ["Music"]),
        ]
        let recognitions = [
            RecognitionHistoryEntry(title: "Old Song", artistName: "Cora", date: F.daysAgo(10)),
            RecognitionHistoryEntry(title: "New Song", artistName: "Cora", date: F.daysAgo(1)),
            RecognitionHistoryEntry(title: "Blue", artistName: "Outsider", genreNames: ["Jazz", "Music"], date: F.daysAgo(1)),
        ]
        let signals = PreferenceSignals(library: library, recognitions: recognitions)
        #expect(F.profile(signals).recognizedArtists == ["Cora", "Outsider"])
        let reasons = Dictionary(uniqueKeysWithValues: F.rank(signals).items.map { ($0.track.ref, $0.reason) })
        let expected: [TrackRef: RecommendationReason] = [
            F.ref(1): .recognition(artistName: "Cora", title: "New Song", isFresh: true),
            F.ref(2): .genre(name: "Jazz", isFresh: true),
        ]
        #expect(reasons == expected, "泛化流派 Music 不参与")
        #expect(reasons[F.ref(1)]?.message == "你识别过 Cora 的《New Song》（还没怎么听过）")
        #expect(reasons[F.ref(2)]?.message == "你常听的流派：Jazz（还没怎么听过）")
    }

    @Test func listeningAndLibraryStatsReasons() {
        let library = [
            F.track(1, artist: "Loop"), F.track(2, artist: "Loop"),
            F.track(3, artist: "Shelf", lastPlayed: F.daysAgo(90), playCount: 30), F.track(4, artist: "Shelf", playCount: 0),
        ]
        let events = (0..<3).map { _ in F.event(1, .completed, at: F.daysAgo(5)) }
        let items = F.rank(PreferenceSignals(library: library, listeningEvents: events)).items
        let messages = Dictionary(uniqueKeysWithValues: items.map { ($0.track.ref, $0.reason.message) })
        let expected: [TrackRef: String] = [
            F.ref(1): "你常听 Loop",
            F.ref(2): "你常听 Loop（还没怎么听过）",
            F.ref(3): "你在资料库里常听 Shelf（还没怎么听过）",
            F.ref(4): "你在资料库里常听 Shelf（还没怎么听过）",
        ]
        #expect(messages == expected)
    }

    @Test func sameInputGivesSameOrder() {
        let library = (1...12).map { F.track($0, artist: "P\(($0 - 1) / 2 + 1)") }
        let signals = PreferenceSignals(library: library, searches: (1...6).map { F.searchedArtist("P\($0)") })
        let first = F.rank(signals)
        #expect(first.items.count == 12)
        #expect(F.rank(signals) == first)
        var reversed = signals
        reversed.library.reverse()
        #expect(F.rank(reversed).items.map(\.track.ref) == first.items.map(\.track.ref), "同分按 preferredKey，与资料库顺序无关")
    }

    @Test func largeLibraryStaysFastAndBounded() {
        var library: [RuleTrack] = []
        library.reserveCapacity(10_000)
        for n in 0..<10_000 {
            let lastPlayed: Date? = n % 3 == 0 ? F.daysAgo(Double(n % 120)) : nil
            let playCount: Int? = n % 4 == 0 ? nil : n % 50
            library.append(RuleTrack(
                ref: TrackRef(libraryId: "i.\(n)", catalogId: "c\(n)")!, title: "Song \(n)",
                artistName: "Artist \(n % 500)", albumTitle: "Album \(n % 1_000)",
                genreNames: ["Genre \(n % 20)", "Music"], libraryAddedDate: F.daysAgo(Double(n % 400)),
                lastPlayedDate: lastPlayed, playCount: playCount, duration: 200
            ))
        }
        var events: [ListeningEvent] = []
        for n in 0..<2_000 {
            let reason = ListeningEndReason.allCases[n % 4]
            events.append(ListeningEvent(track: library[n * 5].ref, startAt: F.daysAgo(Double(n % 90)), observedSeconds: 20, endReason: reason))
        }
        let saved = (0..<300).map { n in
            SavedTrackSignal(track: library[n * 7].ref, title: "", artistName: library[n * 7].artistName, isFavorite: n % 2 == 0)
        }
        let searches = (0..<100).map { n in SearchHistoryEntry(query: "Artist \(n % 60)", date: F.daysAgo(Double(n))) }
        let recognitions = (0..<100).map { n in
            RecognitionHistoryEntry(title: "R\(n)", artistName: "Artist \(n % 80)", genreNames: ["Genre 3"], date: F.daysAgo(Double(n)))
        }
        let signals = PreferenceSignals(
            library: library, listeningEvents: events, savedTracks: saved, searches: searches, recognitions: recognitions
        )

        var result: GuessYouLikeResult?
        let elapsed = ContinuousClock().measure {
            let profile = PreferenceProfileBuilder().build(from: signals, now: now)
            result = GuessYouLikeRanker().rank(profile: profile, library: library, now: now)
        }
        #expect(elapsed < .seconds(5))
        let items = result?.items ?? []
        #expect(items.count == 50)
        #expect(Dictionary(grouping: items, by: \.track.artistName).values.allSatisfy { $0.count <= 3 })
    }
}
