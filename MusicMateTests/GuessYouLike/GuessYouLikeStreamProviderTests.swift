import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

// MARK: - 测试辅助

private enum StreamF {
    static let now = Date(timeIntervalSince1970: 1_794_715_200)
}

private func libSong(_ number: Int, artist: String, genre: String) -> TrackItem {
    TrackItem(
        id: "l\(number)", ref: TrackRef(libraryId: "i.l\(number)")!, title: "Library \(number)", artistName: artist,
        duration: 200, genreNames: [genre], source: .library
    )
}

private func catSong(_ number: Int, artist: String = "Catalog Artist", genre: String = "Pop") -> TrackItem {
    TrackItem(
        id: "c\(number)", ref: TrackRef(catalogId: "cc\(number)")!, title: "Catalog \(number)", artistName: artist,
        duration: 200, genreNames: [genre], source: .catalog
    )
}

/// 每位艺人 3 首（各自的流派）；id 为 l<艺人序号><曲序号>。
private func sampleLibrary(_ artists: [String] = ["Alpha", "Bravo", "Charlie", "Delta"]) -> [TrackItem] {
    let genres = ["Rock", "Jazz", "Folk", "Soul", "Blues", "Funk"]
    return artists.enumerated().flatMap { index, artist in
        (0 ..< 3).map { libSong(index * 10 + $0, artist: artist, genre: genres[index % genres.count]) }
    }
}

/// 资料库 + 收藏信号（每位艺人收藏第一首）+ 可控的曲库（按调用次数返回 `batches`，或用 Mock 仓库真的执行查询）。
@MainActor
private final class StreamFixture {
    var library: [TrackItem]
    var favorites: [TrackItem]
    var notSubscribed = false
    var unplayable: Set<String> = []
    /// 第 i 次曲库请求返回 batches[i]（超出时用最后一批；为空时什么也不返回）。
    var batches: [[TrackItem]] = []
    /// 设了就用 `DailyMixQueryRunner` 在它上面执行查询。
    var mock: MockMusicRepository?
    /// 为 true 时曲库请求挂起，直到 `releaseFetch()`。
    var holdsFetch = false
    private(set) var gate: CheckedContinuation<Void, Never>?
    private(set) var fetches: [[DailyMixQuery]] = []

    init(library: [TrackItem] = sampleLibrary()) {
        self.library = library
        var seen = Set<String>()
        favorites = library.filter { seen.insert($0.artistName).inserted }
    }

    var signals: PreferenceSignals {
        PreferenceSignals(
            library: library.map(\.ruleTrack),
            savedTracks: favorites.map { song in
                SavedTrackSignal(
                    track: song.ref, title: song.title, artistName: song.artistName,
                    addedAt: StreamF.now.addingTimeInterval(-3_600), isFavorite: true
                )
            }
        )
    }

    func playability(of track: TrackItem) -> Playability {
        track.isPlayable && !unplayable.contains(track.id) ? .playable : .unavailable
    }

    func releaseFetch() {
        gate?.resume()
        gate = nil
    }

    func makeProvider(seed: UInt64 = 7, config: PersonalStreamConfig = PersonalStreamConfig()) -> GuessYouLikeStreamProvider {
        let byKey = Dictionary(library.map { ($0.ref.preferredKey, $0) }, uniquingKeysWith: { first, _ in first })
        return GuessYouLikeStreamProvider(
            sources: GuessYouLikeStreamProvider.Sources(
                collect: { self.signals },
                isConfirmedNotSubscribed: { self.notSubscribed },
                libraryItem: { ref in ref.libraryId == nil ? nil : byKey[ref.preferredKey] },
                playability: { self.playability(of: $0) },
                runQueries: { await self.fetch($0) }
            ),
            config: config,
            seed: seed,
            now: { StreamF.now }
        )
    }

    /// 与提供者相同的准备（只在可播放的资料库条目里排）：资料库候选的个数与顺序。
    func rankedLibraryKeys() async -> [String] {
        let playable = library.filter { playability(of: $0) == .playable }.map(\.ruleTrack)
        let prepared = await DailyMixPreparation.prepare(
            signals: signals, candidates: playable, now: StreamF.now,
            libraryLimit: GuessYouLikeStreamProvider.libraryCandidateLimit
        )
        return prepared.local.items.map(\.track.ref.preferredKey)
    }

    private func fetch(_ queries: [DailyMixQuery]) async -> DailyMixFetchResult {
        let index = fetches.count
        fetches.append(queries)
        if let mock { return await DailyMixQueryRunner(repository: mock).run(queries) }
        if holdsFetch { await withCheckedContinuation { gate = $0 } }
        guard !batches.isEmpty else { return .empty }
        let batch = batches[min(index, batches.count - 1)]
        return DailyMixFetchResult(outcomes: [.success([DailyMixFetchedGroup(source: .chart, tracks: batch)])])
    }
}

/// 一直取到 nil（每取一首等进行中的补充完成，结果确定）；最多 `limit` 首。
@MainActor
private func drawAll(_ provider: GuessYouLikeStreamProvider, limit: Int = 200) async -> [String] {
    var ids: [String] = []
    for _ in 0 ..< limit {
        guard let track = await provider.nextTrack() else { break }
        ids.append(track.id)
        await provider.waitForRefill()
    }
    return ids
}

// MARK: - 测试

@MainActor
struct GuessYouLikeStreamProviderTests {
    @Test func firstTrackIsHighScoringLibraryItemWithoutWaitingForCatalog() async throws {
        let fixture = StreamFixture()
        fixture.holdsFetch = true
        fixture.batches = [[catSong(1)]]
        let provider = fixture.makeProvider()

        let first = try #require(await provider.nextTrack())
        let ranked = await fixture.rankedLibraryKeys()
        #expect(first.source == .library)
        #expect(ranked.prefix(PersonalStreamConfig().topK).contains(first.ref.preferredKey))

        // 第 0 轮曲库请求还挂着：第一首没有等它。
        while fixture.gate == nil { await Task.yield() }
        #expect(fixture.fetches.count == 1)
        #expect(provider.remainingCount == ranked.count - 1)
        fixture.releaseFetch()
        await provider.waitForRefill()
        #expect(provider.remainingCount == ranked.count)
    }

    @Test func consecutiveDrawsNeverRepeat() async {
        let fixture = StreamFixture()
        // 同一批里重复的 1 首只算一次；之后的批次为空，两轮后停止补充。
        fixture.batches = [[catSong(1), catSong(2), catSong(3), catSong(1)], []]
        let provider = fixture.makeProvider()

        let ids = await drawAll(provider)
        let ranked = await fixture.rankedLibraryKeys()
        #expect(ranked.count >= 8)
        #expect(ids.count == ranked.count + 3)
        #expect(Set(ids).count == ids.count)
        #expect(await provider.nextTrack() == nil)
    }

    @Test func quickSkipLowersChanceOfSameArtist() async {
        var config = PersonalStreamConfig()
        config.artistCooldown = 0
        let fixture = StreamFixture(library: sampleLibrary(["Alpha", "Bravo"]))
        fixture.notSubscribed = true
        var sameAfterFinish = 0
        var sameAfterQuickSkip = 0
        // 同一种子下第一首相同，只比较第一首的反馈对第二首的影响。
        for seed in UInt64(1) ... 150 {
            for quickSkip in [false, true] {
                let provider = fixture.makeProvider(seed: seed, config: config)
                guard let first = await provider.nextTrack() else { continue }
                if quickSkip {
                    provider.trackDidEnd(first, playedSeconds: 5, reason: .skipped)
                } else {
                    provider.trackDidEnd(first, playedSeconds: 200, reason: .finished)
                }
                guard let second = await provider.nextTrack(), second.artistName == first.artistName else { continue }
                if quickSkip { sameAfterQuickSkip += 1 } else { sameAfterFinish += 1 }
            }
        }
        #expect(sameAfterFinish > 0)
        #expect(sameAfterQuickSkip < sameAfterFinish)
    }

    @Test func stoppedEndIsNotRecordedAsFinished() async throws {
        let fixture = StreamFixture()
        fixture.notSubscribed = true
        let provider = fixture.makeProvider()
        let first = try #require(await provider.nextTrack())

        // 按“上一首”离开、改播别的（.stopped）：即使听了很久也不记入反馈，该艺人不升权。
        provider.trackDidEnd(first, playedSeconds: 200, reason: .stopped)
        #expect(provider.sessionArtistFactor(for: first.artistName) == 1)
        // 对照：同一首播完才升权。
        provider.trackDidEnd(first, playedSeconds: 200, reason: .finished)
        #expect(try #require(provider.sessionArtistFactor(for: first.artistName)) > 1)
    }

    @Test func demoScreenParsesGuessYouLikeHooks() {
        // 原“猜你喜欢”列表页已删除：guessYouLike 与 guessYouLikeStream 相同（开播并打开正在播放页）。
        #expect(AppDemoScreen.parse("guessYouLike") == .guessYouLike)
        #expect(AppDemoScreen.parse("guessYouLike:x") == nil)
        #expect(AppDemoScreen.parse("guessYouLikeStream") == .guessYouLikeStream())
        #expect(AppDemoScreen.parse("guessYouLikeStream:queue") == .guessYouLikeStream(showsQueue: true))
        #expect(AppDemoScreen.parse("guessYouLikeStream:other") == nil)
        #expect(AppDemoScreen.guessYouLikeStream(showsQueue: true).opensNowPlayingQueue)
        #expect(!AppDemoScreen.guessYouLikeStream().opensNowPlayingQueue)
        #expect(!AppDemoScreen.guessYouLike.opensNowPlayingQueue)
        #expect(AppDemoScreen.nowPlaying(layout: .classic, form: .wide, showsQueue: true).opensNowPlayingQueue)
        #expect(!AppDemoScreen.nowPlaying(layout: .classic, form: .wide).opensNowPlayingQueue)
    }

    @Test func unplayableTracksNeverAppear() async throws {
        let fixture = StreamFixture()
        fixture.unplayable = ["l0", "l11", "c2"]
        fixture.batches = [[catSong(1), catSong(2), catSong(3)], []]
        let provider = fixture.makeProvider()

        let first = try #require(await provider.nextTrack())
        // 进了候选池之后才变得不可播放的，交出前也会被去掉。
        let late = try #require(fixture.library.map(\.id).first { $0 != first.id && !fixture.unplayable.contains($0) })
        fixture.unplayable.insert(late)
        await provider.waitForRefill()
        let ids = [first.id] + (await drawAll(provider))

        #expect(ids.allSatisfy { !fixture.unplayable.contains($0) })
        #expect(ids.contains("c1") && ids.contains("c3"))
    }

    @Test func confirmedNotSubscribedSendsNoCatalogRequests() async {
        let fixture = StreamFixture()
        let mock = MockMusicRepository(latency: .zero)
        fixture.mock = mock
        fixture.notSubscribed = true
        let provider = fixture.makeProvider()

        let ids = await drawAll(provider)
        let ranked = await fixture.rankedLibraryKeys()
        #expect(ids.count == ranked.count)
        #expect(fixture.fetches.isEmpty)
        #expect(mock.requestCount == 0)
    }

    @Test func subscribedRunsRealQueriesAgainstMockRepository() async {
        let fixture = StreamFixture()
        let mock = MockMusicRepository(latency: .zero)
        fixture.mock = mock
        let provider = fixture.makeProvider()

        _ = await provider.nextTrack()
        await provider.waitForRefill()
        #expect(fixture.fetches.count == 1)
        #expect(mock.requestCount > 0)
    }

    @Test func emptyLibraryWaitsForFirstCatalogBatch() async throws {
        let fixture = StreamFixture(library: [])
        fixture.holdsFetch = true
        fixture.batches = [[catSong(1), catSong(2)]]
        let provider = fixture.makeProvider()

        let pending = Task { await provider.nextTrack() }
        while fixture.gate == nil { await Task.yield() }
        #expect(provider.remainingCount == 0)
        #expect(fixture.fetches.count == 1)
        fixture.holdsFetch = false
        fixture.releaseFetch()
        let first = try #require(await pending.value)
        #expect(first.source == .catalog)
        // 只剩 1 首（少于补充阈值）：接着又补了一轮。
        await provider.waitForRefill()
        #expect(fixture.fetches.count == 2)
    }

    @Test func refillsWhenPoolRunsLowAndGivesUpAfterTwoDuplicateRounds() async {
        let fixture = StreamFixture(library: sampleLibrary(["Alpha", "Bravo", "Charlie", "Delta", "Echo"]))
        // 每轮都返回同样 5 首：第 0 轮补到 5 首，之后全是重复。
        fixture.batches = [(1 ... 5).map { catSong($0) }]
        let provider = fixture.makeProvider()
        let threshold = PersonalStreamConfig().refillThreshold

        var ids: [String] = []
        var fetchesWhenLow: Int?
        var fetchesBeforeLow: [Int] = []
        for _ in 0 ..< 200 {
            guard let track = await provider.nextTrack() else { break }
            ids.append(track.id)
            await provider.waitForRefill()
            if provider.remainingCount >= threshold {
                fetchesBeforeLow.append(fixture.fetches.count)
            } else if fetchesWhenLow == nil {
                fetchesWhenLow = fixture.fetches.count
            }
        }
        let ranked = await fixture.rankedLibraryKeys()

        #expect(fetchesBeforeLow.allSatisfy { $0 == 1 })
        #expect(fetchesWhenLow == 2)
        #expect(fixture.fetches.count == 3)
        #expect(ids.count == ranked.count + 5)
        #expect(Set(ids).count == ids.count)
        #expect(await provider.nextTrack() == nil)
        // 逐轮扩大：后面的轮次不重发前面的查询，排行榜加大。
        if fixture.fetches.count == 3 {
            #expect(Set(fixture.fetches[0]).isDisjoint(with: fixture.fetches[1]))
            #expect(fixture.fetches[1].contains(DailyMixQuery(kind: .charts, limit: 50)))
            #expect(fixture.fetches[2].contains(DailyMixQuery(kind: .charts, limit: 75)))
        }
    }

    @Test func plannerStartsWithDailyMixPlanAndWidensEachRound() {
        let fixture = StreamFixture()
        let profile = PreferenceProfileBuilder().build(from: fixture.signals, now: StreamF.now)
        var planner = GuessYouLikeStreamPlanner()

        let round0 = planner.nextQueries(profile: profile, sessionArtists: [], isDemoted: { _ in false })
        #expect(round0 == DailyMixPlanner().plan(profile: profile))

        planner.noteDiscoveries([DailyMixCandidate(
            track: catSong(1, artist: "Found").ruleTrack,
            source: .similarArtist(artistName: "Found", seedArtistName: "Alpha"), rank: 0
        )])
        let round1 = planner.nextQueries(
            profile: profile, sessionArtists: ["Session", "Skipped"], isDemoted: { $0 == "Skipped" }
        )
        let similarLimit = GuessYouLikeStreamPlanner.similarSongsLimit
        let topLimit = GuessYouLikeStreamPlanner.artistTopSongsLimit
        // 本会话播完的艺人最先当种子；降过权的不用。
        #expect(round1.first == DailyMixQuery(kind: .similarArtists(seedArtistName: "Session", artistCount: 3), limit: similarLimit))
        #expect(round1.contains(DailyMixQuery(kind: .artistTopSongs(artistName: "Found"), limit: topLimit)))
        #expect(!round1.contains(DailyMixQuery(kind: .artistTopSongs(artistName: "Skipped"), limit: topLimit)))
        #expect(!round1.contains(DailyMixQuery(kind: .similarArtists(seedArtistName: "Skipped", artistCount: 3), limit: similarLimit)))
        #expect(round1.contains(DailyMixQuery(kind: .charts, limit: 50)))

        let round2 = planner.nextQueries(profile: profile, sessionArtists: ["Session"], isDemoted: { _ in false })
        #expect(round2.contains(DailyMixQuery(kind: .charts, limit: 75)))
        #expect(round2.contains(DailyMixQuery(kind: .similarArtists(seedArtistName: "Found", artistCount: 4), limit: similarLimit)))

        let all = round0 + round1 + round2
        #expect(Set(all.map(GuessYouLikeStreamPlanner.key(for:))).count == all.count)
    }

    #if DEBUG_PANEL
    @Test func playsThroughPlayerCoordinatorAndSkipsToNewTrack() async throws {
        let fixture = StreamFixture()
        let auth = MusicAuthService(log: AppLog(), initialStatus: .notDetermined)
        auth.simulate(.authorizedSubscribed)
        let engine = MockPlaybackEngine(autoAdvance: false)
        let player = PlayerCoordinator(
            engine: engine,
            repository: MockMusicRepository(latency: .zero),
            auth: auth,
            store: JSONFileStore(
                directory: URL.temporaryDirectory
                    .appending(path: "GuessYouLikeStreamTests/\(UUID().uuidString)", directoryHint: .isDirectory)
            ),
            log: AppLog(),
            scheduler: ManualPlayerScheduler()
        )
        func settle() async {
            for _ in 0 ..< 10 {
                guard let fetch = player.streamPrefetch else { return }
                await fetch.value
            }
        }
        let provider = fixture.makeProvider()

        await player.play(stream: provider)
        await settle()
        let first = try #require(player.nowPlaying)
        #expect(player.status == .playing)
        #expect(player.currentStream?.title == provider.title)
        #expect(engine.state.entries.count == 2)

        await player.skipToNext()
        await settle()
        let second = try #require(player.nowPlaying)
        #expect(second.id != first.id)
        #expect(fixture.library.contains { $0.id == second.id })
        #expect(player.currentStream != nil)
    }
    #endif
}
