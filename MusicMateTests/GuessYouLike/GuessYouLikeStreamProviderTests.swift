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
    /// 设了就按查询逐条返回（每条一组；来源同真实执行：搜索词查询为 `.searchTerm`，其余记为排行榜），优先于 `batches`。
    var catalog: ((DailyMixQuery) -> [TrackItem])?
    /// 收听日志（信号里的 `listeningEvents`；App 里收听日志开启时才有）。
    var listeningEvents: [ListeningEvent] = []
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
            listeningEvents: listeningEvents,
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

    /// `memory` 为 nil 时不读写跨会话记忆（同一种子下每次会话相同）。
    func makeProvider(
        seed: UInt64 = 7, config: PersonalStreamConfig = PersonalStreamConfig(), memory: GuessYouLikeMemoryStore? = nil,
        scene: WeatherScene? = nil,
        sceneFirstTrackWait: Duration = GuessYouLikeStreamProvider.defaultSceneFirstTrackWait
    ) -> GuessYouLikeStreamProvider {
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
            scene: scene,
            memory: memory,
            seed: seed,
            sceneFirstTrackWait: sceneFirstTrackWait,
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
        if let catalog {
            return DailyMixFetchResult(outcomes: queries.map { query -> DailyMixQueryOutcome in
                let source: DailyMixSource = switch query.kind {
                case let .searchTerm(term): .searchTerm(term: term)
                default: .chart
                }
                return .success([DailyMixFetchedGroup(source: source, tracks: catalog(query))])
            })
        }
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

/// 一轮查询里的搜索词（流派搜歌与情境搜索词），按查询顺序。
private func searchedTerms(_ queries: [DailyMixQuery]) -> [String] {
    queries.compactMap { query in
        guard case let .searchTerm(term) = query.kind else { return nil }
        return term
    }
}

/// 临时目录：`Store/`（`JSONFileStore`，记忆存在这里）与同级的 `ListeningLog/`（清除收听日志会删掉整个日志目录）。
@MainActor
private struct MemoryHarness {
    let memory: GuessYouLikeMemoryStore
    let logDirectory: URL

    init() {
        let root = URL.temporaryDirectory
            .appending(path: "GuessYouLikeMemoryTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        memory = GuessYouLikeMemoryStore(
            store: JSONFileStore(directory: root.appending(path: "Store", directoryHint: .isDirectory)), log: AppLog()
        )
        logDirectory = root.appending(path: "ListeningLog", directoryHint: .isDirectory)
    }
}

/// 6 位艺人共 18 首：可推荐的候选不少于 `varietyMinimumCandidates`（10）首。
private let sixArtists = ["Alpha", "Bravo", "Charlie", "Delta", "Echo", "Foxtrot"]

@MainActor
extension StreamFixture {
    /// 同 `makeProvider`，另给推荐参考天气的来源（App 里为 `WeatherStore.recommendationScene`）。
    func makeProvider(
        seed: UInt64 = 7, scene: WeatherScene? = nil, weather: @escaping @MainActor () -> WeatherScene?
    ) -> GuessYouLikeStreamProvider {
        let byKey = Dictionary(library.map { ($0.ref.preferredKey, $0) }, uniquingKeysWith: { first, _ in first })
        return GuessYouLikeStreamProvider(
            sources: GuessYouLikeStreamProvider.Sources(
                collect: { self.signals },
                isConfirmedNotSubscribed: { self.notSubscribed },
                libraryItem: { ref in ref.libraryId == nil ? nil : byKey[ref.preferredKey] },
                playability: { self.playability(of: $0) },
                runQueries: { await self.fetch($0) },
                recommendationScene: weather
            ),
            scene: scene,
            seed: seed,
            now: { StreamF.now }
        )
    }
}

/// 情境搜索词各搜到 `perTerm` 首（流派 Pop，对雨天不加不减；歌名不含情境关键词；各首艺人不同），其余查询都返回 `others`。
private func sceneCatalog(
    _ scene: WeatherScene, perTerm: Int = 5, others: [TrackItem] = []
) -> (DailyMixQuery) -> [TrackItem] {
    let terms = WeatherMapping.searchTerms(for: scene)
    return { query in
        guard case let .searchTerm(term) = query.kind, let index = terms.firstIndex(of: term) else { return others }
        return (0 ..< perTerm).map { number in
            TrackItem(
                id: "s\(index)-\(number)", ref: TrackRef(catalogId: "cs\(index)-\(number)")!,
                title: "Song \(index)-\(number)", artistName: "Scene Artist \(index)-\(number)", duration: 200,
                genreNames: ["Pop"], source: .catalog
            )
        }
    }
}

/// `track` 在 `scene` 里的一条收听记录（`daysAgo` 天前；`skipped` 为 true 时是跳过的）。
private func sceneEvent(_ track: TrackItem, _ scene: WeatherScene, daysAgo: Double, skipped: Bool = false) -> ListeningEvent {
    ListeningEvent(
        track: track.ref, startAt: StreamF.now.addingTimeInterval(-daysAgo * 86_400),
        observedSeconds: skipped ? 10 : 200, endReason: skipped ? .skipped : .completed,
        weather: ListeningWeather(scene: scene, isDaylight: true, temperatureBand: .cold)
    )
}

// MARK: - 情境优先（F4b）

@MainActor
extension GuessYouLikeStreamProviderTests {
    /// 情境流把情境（同一份 `sceneWeather` + 这个情境下没跳过的播放次数）交给会话；“猜你喜欢”不交。
    @Test func sceneStreamHandsSceneAndScenePlaysToSessionButGuessYouLikeDoesNot() async throws {
        let fixture = StreamFixture()
        fixture.notSubscribed = true
        let target = fixture.library[4]
        // 雨天里播完 2 次、跳过 1 次，晴天播完 1 次：雨天只算 2 次，达到强相关的门槛。
        fixture.listeningEvents = [
            sceneEvent(target, .rainy, daysAgo: 60), sceneEvent(target, .rainy, daysAgo: 61),
            sceneEvent(target, .rainy, daysAgo: 62, skipped: true), sceneEvent(target, .sunny, daysAgo: 63),
        ]
        let rainy = fixture.makeProvider(scene: .rainy)
        _ = try #require(await rainy.nextTrack())
        let scene = try #require(rainy.sessionScene)
        #expect(scene.weather == rainy.sceneWeather)
        #expect(scene.playCounts.count(for: target.ref) == 2)
        #expect(scene.relevance(of: PersonalStreamCandidate(track: target.ruleTrack, baseScore: 1, reason: "")) == .strong)
        // 未订阅：第 0 轮不发请求，也就不等。
        #expect(!rainy.firstTrackWaitedForCatalog)

        let guess = fixture.makeProvider()
        _ = try #require(await guess.nextTrack())
        #expect(guess.sessionScene == nil)
    }

    /// 资料库没有强相关：第一首等第 0 轮曲库补充（含情境搜索词）进池，于是就是情境搜索词搜来的歌；这些候选带上那个词。
    @Test func sceneFirstTrackWaitsForSceneSearchesWhenLibraryHasNoStrongTrack() async throws {
        let fixture = StreamFixture()
        fixture.holdsFetch = true
        fixture.catalog = sceneCatalog(.rainy, others: [catSong(1)])
        let provider = fixture.makeProvider(scene: .rainy)

        let pending = Task { await provider.nextTrack() }
        while fixture.gate == nil { await Task.yield() }
        fixture.holdsFetch = false
        fixture.releaseFetch()
        let first = try #require(await pending.value)
        #expect(provider.firstTrackWaitedForCatalog)
        #expect(first.source == .catalog)

        let terms = WeatherMapping.searchTerms(for: .rainy)
        let candidate = try #require(provider.preparedCandidates[first.ref.preferredKey])
        #expect(candidate.sceneSearchTerm.map { terms.contains($0) } == true)
        #expect(provider.sessionScene?.relevance(of: candidate) == .strong)
        // 第 0 轮的 3 个情境搜索词各 5 首，都带上自己的词；排行榜等别的来源、资料库候选都不带。
        let searched = provider.preparedCandidates.values.compactMap(\.sceneSearchTerm)
        #expect(searched.count == 3 * 5)
        #expect(Set(searched) == Set(terms.prefix(3)))
        #expect(provider.preparedCandidates[catSong(1).ref.preferredKey]?.sceneSearchTerm == nil)
        #expect(provider.preparedCandidates.values.filter { $0.source == .library }.allSatisfy { $0.sceneSearchTerm == nil })
    }

    /// 资料库里已有强相关（把排在最后的资料库候选改成歌名带 Rain）：第一首不等曲库，就是它。
    @Test func sceneFirstTrackDoesNotWaitWhenLibraryHasStrongTrack() async throws {
        var library = sampleLibrary()
        let lastKey = try #require(await StreamFixture(library: library).rankedLibraryKeys().last)
        let index = try #require(library.firstIndex { $0.ref.preferredKey == lastKey })
        let original = library[index]
        let rainSong = TrackItem(
            id: original.id, ref: original.ref, title: "Midnight Rain", artistName: original.artistName, duration: 200,
            genreNames: original.genreNames, source: .library
        )
        library[index] = rainSong
        let fixture = StreamFixture(library: library)
        fixture.holdsFetch = true
        fixture.catalog = sceneCatalog(.rainy)
        try #require(await fixture.rankedLibraryKeys().contains(rainSong.ref.preferredKey))
        let provider = fixture.makeProvider(scene: .rainy)

        let first = try #require(await provider.nextTrack())
        #expect(!provider.firstTrackWaitedForCatalog)
        #expect(first.id == rainSong.id)
        fixture.holdsFetch = false
        fixture.releaseFetch()
        await provider.waitForRefill()
    }

    /// 曲库太慢：等满 `sceneFirstTrackWait` 就先出资料库的歌；这一轮照常跑完、进池。
    @Test func sceneFirstTrackFallsBackToLibraryWhenCatalogIsSlow() async throws {
        let fixture = StreamFixture()
        fixture.holdsFetch = true
        fixture.catalog = sceneCatalog(.rainy)
        let provider = fixture.makeProvider(scene: .rainy, sceneFirstTrackWait: .milliseconds(50))

        let first = try #require(await provider.nextTrack())
        #expect(provider.firstTrackWaitedForCatalog)
        #expect(first.source == .library)
        #expect(fixture.gate != nil)
        fixture.holdsFetch = false
        fixture.releaseFetch()
        await provider.waitForRefill()
        #expect(provider.preparedCandidates.values.contains { $0.sceneSearchTerm != nil })
    }

    /// 情境优先：前 16 首里任意连续 4 首至少 3 首强 / 中，第一首是强相关，流派不搭（负）的不出。
    @Test func sceneStreamKeepsThreeOfEveryFourTracksSceneRelated() async throws {
        // 资料库 6 位艺人（爵士 / 灵魂 / 布鲁斯对雨天为中，摇滚 / 民谣 / 放克为无）+ 1 位舞曲艺人（雨天为负）；
        // 曲库：情境搜索词各 5 首（强），其余查询给 20 首流行（无）。
        let dance = (0 ..< 3).map { libSong(90 + $0, artist: "Golf", genre: "Dance") }
        let fixture = StreamFixture(library: sampleLibrary(sixArtists) + dance)
        fixture.catalog = sceneCatalog(.rainy, others: (1 ... 20).map { catSong($0, artist: "Catalog \($0)") })
        let provider = fixture.makeProvider(scene: .rainy)

        var relevances: [WeatherSceneRelevance] = []
        for _ in 0 ..< 16 {
            let track = try #require(await provider.nextTrack())
            await provider.waitForRefill()
            let candidate = try #require(provider.preparedCandidates[track.ref.preferredKey])
            let relevance = try #require(provider.sessionScene?.relevance(of: candidate))
            relevances.append(relevance)
        }
        #expect(relevances.first == .strong)
        #expect(!relevances.contains(.negative))
        #expect(relevances.filter(\.isSceneRelated).count >= 12)
        for start in 0 ... relevances.count - 4 {
            #expect(relevances[start ..< start + 4].filter(\.isSceneRelated).count >= 3, "window \(start)")
        }
    }

    /// “猜你喜欢”参考雨天时，天气搜索词搜来的也不带 `sceneSearchTerm`（只有情境连续播放才分级）。
    @Test func guessYouLikeWeatherSearchDoesNotSetSceneSearchTerm() async {
        let fixture = StreamFixture()
        fixture.catalog = sceneCatalog(.rainy)
        let provider = fixture.makeProvider(weather: { .rainy })
        _ = await drawAll(provider, limit: 5)
        #expect(provider.sessionScene == nil)
        #expect(!provider.firstTrackWaitedForCatalog)
        #expect(provider.preparedCandidates.values.contains { $0.source == .catalog })
        #expect(provider.preparedCandidates.values.allSatisfy { $0.sceneSearchTerm == nil })
    }
}

// MARK: - 推荐参考天气（FR-WX-02）

@MainActor
extension GuessYouLikeStreamProviderTests {
    /// 雨天：资料库候选按流派调分，幅度不超过 ±20%（爵士 +20%、灵魂乐 +10%，摇滚、民谣不变）；爵士只越过原分数比它高不到
    /// 20% 的歌；受影响较大的理由换成“适合雨天 · 原理由”，其他理由不变。
    @Test func recommendationWeatherNudgesScoresWithinTwentyPercentAndRewritesReasons() async throws {
        let fixture = StreamFixture()
        let plain = fixture.makeProvider()
        let rainy = fixture.makeProvider(weather: { .rainy })
        _ = await plain.nextTrack()
        _ = await rainy.nextTrack()
        #expect(plain.weather == nil)
        #expect(rainy.weather == RecommendationWeather(scene: .rainy))
        let before = plain.preparedCandidates
        let after = rainy.preparedCandidates
        #expect(before.values.contains { $0.track.genreNames == ["Jazz"] })
        #expect(Set(after.keys) == Set(before.keys))
        for (key, original) in before {
            let adjusted = try #require(after[key])
            let ratio = adjusted.baseScore / original.baseScore
            switch original.track.genreNames {
            case ["Jazz"]:
                #expect(abs(ratio - 1.2) < 1e-9)
                #expect(adjusted.reason == "适合雨天 · " + original.reason)
            case ["Soul"]:
                #expect(abs(ratio - 1.1) < 1e-9)
                #expect(adjusted.reason == "适合雨天 · " + original.reason)
            default:
                #expect(ratio == 1)
                #expect(adjusted.reason == original.reason)
            }
        }
        for jazz in before.values where jazz.track.genreNames == ["Jazz"] {
            for other in before.values where other.track.genreNames != ["Jazz"] && other.track.genreNames != ["Soul"] {
                guard other.baseScore > jazz.baseScore else { continue }
                let jazzAfter = try #require(after[jazz.track.ref.preferredKey]).baseScore
                let otherAfter = try #require(after[other.track.ref.preferredKey]).baseScore
                #expect((jazzAfter > otherAfter) == (other.baseScore < jazz.baseScore * 1.2))
            }
        }
    }

    /// 曲库补充只多 1 个天气搜索词：只在第 0 轮（`RecommendationWeather.searchLimit` 首），其余查询与没有天气时相同，之后各轮不再加。
    @Test func recommendationWeatherAddsOneSearchTermToTheFirstRoundOnly() async throws {
        let plainFixture = StreamFixture()
        let rainyFixture = StreamFixture()
        _ = await drawAll(plainFixture.makeProvider())
        _ = await drawAll(rainyFixture.makeProvider(weather: { .rainy }))
        let rainTerms = Set(WeatherMapping.searchTerms(for: .rainy))
        let plainFirst = try #require(plainFixture.fetches.first)
        let rainyFirst = try #require(rainyFixture.fetches.first)
        let weatherQueries = rainyFirst.filter { query in
            if case let .searchTerm(term) = query.kind { rainTerms.contains(term) } else { false }
        }
        #expect(weatherQueries.count == 1)
        #expect(weatherQueries.first?.limit == RecommendationWeather.searchLimit)
        #expect(rainyFirst.filter { !weatherQueries.contains($0) } == plainFirst)
        #expect(rainyFixture.fetches.dropFirst().allSatisfy { round in
            searchedTerms(round).allSatisfy { !rainTerms.contains($0) }
        })
    }

    /// 关掉“推荐参考天气”或没有天气（来源返回 nil）：与不传这个来源（1.3）挑出的序列、候选与发出的查询完全相同。
    @Test func recommendationWeatherOffMatchesPlainGuessYouLike() async {
        let catalog = (1 ... 12).map { catSong($0, artist: "Cat \($0 % 4)", genre: $0.isMultiple(of: 2) ? "Jazz" : "Pop") }
        let plainFixture = StreamFixture(library: sampleLibrary(sixArtists))
        let offFixture = StreamFixture(library: sampleLibrary(sixArtists))
        plainFixture.batches = [catalog]
        offFixture.batches = [catalog]
        let plainProvider = plainFixture.makeProvider()
        let offProvider = offFixture.makeProvider(weather: { nil })
        let plain = await drawAll(plainProvider)
        let off = await drawAll(offProvider)
        #expect(!plain.isEmpty)
        #expect(off == plain)
        #expect(offFixture.fetches == plainFixture.fetches)
        #expect(offProvider.weather == nil)
        #expect(offProvider.preparedCandidates == plainProvider.preparedCandidates)
    }

    /// 情境连续播放是用户主动选的情境：不读“推荐参考天气”（开关只管被动推荐），有别的天气时与没有时完全相同，
    /// 仍用 ±40% 的情境偏置，不加天气搜索词、不改理由。
    @Test func sceneStreamIgnoresRecommendationWeather() async throws {
        let offFixture = StreamFixture()
        let onFixture = StreamFixture()
        let off = offFixture.makeProvider(scene: .rainy, weather: { nil })
        let on = onFixture.makeProvider(scene: .rainy, weather: { .sunny })
        let offIDs = await drawAll(off)
        let onIDs = await drawAll(on)
        #expect(!onIDs.isEmpty)
        #expect(onIDs == offIDs)
        #expect(onFixture.fetches == offFixture.fetches)
        #expect(on.weather == nil)
        let plain = StreamFixture().makeProvider()
        _ = await plain.nextTrack()
        let jazz = plain.preparedCandidates.values.filter { $0.track.genreNames == ["Jazz"] }
        #expect(!jazz.isEmpty)
        for original in jazz {
            let biased = try #require(on.preparedCandidates[original.track.ref.preferredKey])
            #expect(abs(biased.baseScore / original.baseScore - 1.4) < 1e-9)
            #expect(biased.reason == original.reason)
        }
    }
}

// MARK: - 测试

@MainActor
struct GuessYouLikeStreamProviderTests {
    @Test func firstTrackIsHighScoringLibraryItemWithoutWaitingForCatalog() async throws {
        let fixture = StreamFixture()
        fixture.holdsFetch = true
        fixture.batches = [[catSong(1)]]
        // 前段取小一点检查才有意义：第一首在偏好前段 max(topK, ⌈topFraction × 首数⌉) 名里（默认 30 首或 20%）。
        var config = PersonalStreamConfig()
        config.topK = 3
        let provider = fixture.makeProvider(config: config)

        let first = try #require(await provider.nextTrack())
        let ranked = await fixture.rankedLibraryKeys()
        let segment = max(config.topK, Int((config.topFraction * Double(ranked.count)).rounded(.up)))
        #expect(segment < ranked.count)
        #expect(first.source == .library)
        #expect(ranked.prefix(segment).contains(first.ref.preferredKey))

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

    // MARK: 跨会话记忆与第 0 轮曲库（PRD FR-REC-05）

    // MARK: 天气情境连续播放（FR-WX-04）

    @Test func sceneStreamUsesSceneTitleQueueNoteAndExhaustedMessage() {
        let fixture = StreamFixture()
        let guess = fixture.makeProvider()
        #expect(guess.title == "猜你喜欢")
        #expect(guess.exhaustedError == .streamExhausted)
        #expect(guess.queueNote == nil)
        #expect(guess.queueCaption == nil)

        let rainy = fixture.makeProvider(scene: .rainy)
        #expect(rainy.title == "雨天")
        #expect(rainy.exhaustedError == .sceneStreamExhausted)
        #expect(rainy.queueNote == "雨天会根据天气情境和你的喜好实时挑选下一首")
        #expect(rainy.queueCaption == "根据天气")
        #expect(PlayerErrorMessage(error: .sceneStreamExhausted).title == "暂时没有更多适合这个情境的歌")
        #expect(PlayerErrorMessage(error: .streamExhausted).title == "暂时没有更多可推荐的歌")
    }

    @Test func sceneBiasPicksSceneGenresMoreOften() async throws {
        // 雨天加权最多的流派 vs 减权的流派（对照表里没有减权时用不相关的流派）：各 4 位艺人、每位 3 首，偏好信号对称。
        let weights = WeatherMapping.genreWeights(for: .rainy)
        let liked = try #require(weights.max { $0.weight < $1.weight }?.genre.names.first)
        let disliked = weights.first { $0.weight < 0 }?.genre.names.first ?? "Comedy"
        let library: [TrackItem] = (0 ..< 24).map { number in
            let index = number / 3
            return libSong(100 + index * 10 + number % 3, artist: "Artist \(index)", genre: index < 4 ? liked : disliked)
        }
        let likedIDs = Set(library.prefix(12).map(\.id))
        // 同一组种子，每次会话前 6 首里情境流派的首数（只用资料库，结果确定）。
        func likedPicks(scene: WeatherScene?) async -> Int {
            var count = 0
            for seed in UInt64(1) ... 30 {
                let fixture = StreamFixture(library: library)
                fixture.notSubscribed = true
                let provider = fixture.makeProvider(seed: seed, scene: scene)
                for _ in 0 ..< 6 {
                    guard let track = await provider.nextTrack() else { break }
                    if likedIDs.contains(track.id) { count += 1 }
                }
            }
            return count
        }
        let plain = await likedPicks(scene: nil)
        let rainy = await likedPicks(scene: .rainy)
        #expect(rainy > plain)
    }

    @Test func sceneSearchTermsJoinEveryCatalogRoundWithoutRepeating() async throws {
        let terms = WeatherMapping.searchTerms(for: .rainy)
        let perRound = GuessYouLikeStreamPlanner.sceneTermsPerRound
        let fixture = StreamFixture()
        _ = await drawAll(fixture.makeProvider(scene: .rainy))
        // 每轮 3 个；每个情境的搜索词至少够两整轮。
        #expect(perRound == 3)
        #expect(WeatherScene.allCases.allSatisfy { WeatherMapping.searchTerms(for: $0).count >= 2 * perRound })
        let rounds = fixture.fetches.map { searchedTerms($0).filter { terms.contains($0) } }
        try #require(rounds.count >= 2)
        // 第 0 轮就带情境搜索词；下一轮换还没搜过的词；同一个词不重复发。
        #expect(rounds[0] == Array(terms.prefix(perRound)))
        #expect(rounds[1] == Array(terms.dropFirst(perRound).prefix(perRound)))
        let sent = rounds.flatMap { $0 }
        #expect(sent.count == Set(sent).count)

        // 没有情境：不发情境搜索词。
        let plain = StreamFixture()
        _ = await drawAll(plain.makeProvider())
        #expect(plain.fetches.flatMap { searchedTerms($0).filter { terms.contains($0) } }.isEmpty)
    }

    @Test func sceneStreamWithoutSubscriptionUsesLibraryOnly() async {
        let fixture = StreamFixture()
        fixture.notSubscribed = true
        let provider = fixture.makeProvider(scene: .rainy)
        let ids = await drawAll(provider)
        #expect(!ids.isEmpty)
        #expect(ids.allSatisfy { id in fixture.library.contains { $0.id == id } })
        #expect(fixture.fetches.isEmpty)
        // 资料库里没有强相关也不等曲库（不发请求）。
        #expect(!provider.firstTrackWaitedForCatalog)
    }

    @Test func sceneMemoryIsSeparateFromGuessYouLikeAndClearedWithListeningLog() async throws {
        let fixture = StreamFixture()
        fixture.notSubscribed = true
        let harness = MemoryHarness()
        let guessMemory = harness.memory
        let rainyMemory = GuessYouLikeMemoryStore(store: guessMemory.store, log: AppLog(), scope: .scene(.rainy))
        let snowyMemory = GuessYouLikeMemoryStore(store: guessMemory.store, log: AppLog(), scope: .scene(.snowy))
        #expect(GuessYouLikeMemoryStore.Scope(scene: nil) == .guessYouLike)
        #expect(GuessYouLikeMemoryStore.Scope(scene: .rainy) == .scene(.rainy))

        let rainy = fixture.makeProvider(memory: rainyMemory, scene: .rainy)
        let rainyFirst = try #require(await rainy.nextTrack())
        #expect(rainyMemory.load().recentFirstTracks == [rainyFirst.ref])
        #expect(!guessMemory.isStored)
        #expect(!snowyMemory.isStored)

        let guess = fixture.makeProvider(seed: 8, memory: guessMemory)
        let guessFirst = try #require(await guess.nextTrack())
        #expect(guessMemory.load().recentFirstTracks == [guessFirst.ref])
        #expect(rainyMemory.load().recentFirstTracks == [rainyFirst.ref])

        // 清除收听日志时，猜你喜欢与各情境的记忆都删掉。
        let recorder = ListeningRecorder(
            logStore: ListeningLogStore(directory: harness.logDirectory), store: guessMemory.store, log: AppLog()
        )
        try await recorder.clearAll()
        #expect(!guessMemory.isStored)
        #expect(!rainyMemory.isStored)
        #expect(rainyMemory.load().isEmpty)
    }

    @Test func eachSessionStartsWithADifferentFirstTrack() async throws {
        let fixture = StreamFixture(library: sampleLibrary(sixArtists))
        fixture.notSubscribed = true
        let ranked = await fixture.rankedLibraryKeys()
        try #require(ranked.count >= PersonalStreamConfig().varietyMinimumCandidates)
        let memory = MemoryHarness().memory

        // 对照：没有记忆时同一种子每次第一首都一样。
        let control = try #require(await fixture.makeProvider().nextTrack())
        #expect(try #require(await fixture.makeProvider().nextTrack()).id == control.id)

        // 有记忆、同一种子：连续 5 次会话的第一首各不相同（避开最近 5 次的第一首），记忆里最近的在前。
        var firsts: [TrackItem] = []
        for _ in 0 ..< 5 {
            let provider = fixture.makeProvider(memory: memory)
            firsts.append(try #require(await provider.nextTrack()))
            _ = await provider.nextTrack()
        }
        #expect(Set(firsts.map(\.id)).count == firsts.count)
        #expect(firsts.first?.id == control.id)
        #expect(memory.load().recentFirstTracks == firsts.reversed().map(\.ref))
        #expect(memory.load().recentSessions.count == PersonalStreamConfig().rememberedSessions)
    }

    @Test func memoryKeepsOnlyTracksActuallyDelivered() async throws {
        let fixture = StreamFixture()
        fixture.notSubscribed = true
        let memory = MemoryHarness().memory
        let provider = fixture.makeProvider(memory: memory)
        let ranked = await fixture.rankedLibraryKeys()
        try #require(ranked.count > 4)

        // 交出第一首就已保存（排除备份）。
        let first = try #require(await provider.nextTrack())
        #expect(memory.load().recentFirstTracks == [first.ref])
        #expect(memory.load().recentSessions == [[first.ref]])
        let file = memory.store.directory
            .appending(path: StoreKey.guessYouLikeMemory.rawValue + ".json", directoryHint: .notDirectory)
        #expect(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)

        // 进了候选池之后只剩 3 首可播放：其余的抽到后丢掉，不算交出，不进记忆。
        let keep = Set(
            fixture.library.filter { $0.id != first.id && ranked.contains($0.ref.preferredKey) }.prefix(3).map(\.id)
        )
        fixture.unplayable = Set(fixture.library.map(\.id)).subtracting(keep).subtracting([first.id])
        let rest = await drawAll(provider)
        #expect(Set(rest) == keep)
        #expect(provider.remainingCount == 0)

        let refs = Dictionary(uniqueKeysWithValues: fixture.library.map { ($0.id, $0.ref) })
        #expect(memory.load().recentSessions == [([first.id] + rest).compactMap { refs[$0] }])
        #expect(memory.load().recentFirstTracks == [first.ref])
    }

    @Test func clearingListeningLogDiscardsMemoryEvenDuringASession() async throws {
        let fixture = StreamFixture()
        fixture.notSubscribed = true
        let harness = MemoryHarness()
        let memory = harness.memory
        let recorder = ListeningRecorder(
            logStore: ListeningLogStore(directory: harness.logDirectory), store: memory.store, log: AppLog()
        )
        let earlier = fixture.makeProvider(memory: memory)
        _ = try #require(await earlier.nextTrack())
        let provider = fixture.makeProvider(seed: 8, memory: memory)
        _ = try #require(await provider.nextTrack())
        #expect(memory.load().recentSessions.count == 2)

        // 记忆不看收听日志开关（这里没开），清除收听日志时一起清除。
        #expect(!recorder.isEnabled)
        try await recorder.clearAll()
        #expect(!memory.isStored)
        #expect(memory.load().isEmpty)

        // 清除时正在进行的会话：下一首不把清除前的记忆与本次之前交出的写回去，从这一首重新记。
        let next = try #require(await provider.nextTrack())
        #expect(memory.load().recentFirstTracks == [next.ref])
        #expect(memory.load().recentSessions == [[next.ref]])
    }

    @Test func catalogRoundZeroStartsWithTheSessionAndJoinsFromThirdPick() async throws {
        let threshold = PersonalStreamConfig().refillThreshold
        let catalogStart = PersonalStreamConfig().catalogStartPick
        var firstCatalogPicks: [Int] = []
        for seed in UInt64(1) ... 10 {
            let fixture = StreamFixture(library: sampleLibrary(sixArtists))
            fixture.holdsFetch = true
            fixture.batches = [(1 ... 20).map { catSong($0, artist: "Catalog \($0)") }, []]
            let provider = fixture.makeProvider(seed: seed)

            // 会话一开始就发第 0 轮：资料库候选还很多（不是因为不够才补），第一首也没有等它。
            let first = try #require(await provider.nextTrack())
            while fixture.gate == nil { await Task.yield() }
            #expect(fixture.fetches.count == 1)
            #expect(provider.remainingCount >= threshold)
            #expect(first.source == .library)
            fixture.holdsFetch = false
            fixture.releaseFetch()
            await provider.waitForRefill()

            // 第 0 轮回来后曲库候选进入会话，从第 3 首起参与抽样。
            let ids = [first.id] + (await drawAll(provider, limit: 9))
            if let index = ids.firstIndex(where: { $0.hasPrefix("c") }) { firstCatalogPicks.append(index + 1) }
        }
        #expect(firstCatalogPicks.allSatisfy { $0 >= catalogStart })
        #expect(firstCatalogPicks.contains(catalogStart))
    }

    #if DEBUG_PANEL
    @Test func demoScreenParsesWeatherSceneHooks() {
        #expect(AppDemoScreen.parse("weatherScene:rainy") == .weatherScene(.rainy))
        #expect(AppDemoScreen.parse("weatherScene:muggyNight") == .weatherScene(.muggyNight))
        #expect(AppDemoScreen.parse("weatherScene:rainy:queue") == .weatherScene(.rainy, showsQueue: true))
        #expect(AppDemoScreen.parse("weatherScene:rainy:other") == nil)
        #expect(AppDemoScreen.parse("weatherScene:storm") == nil)
        #expect(AppDemoScreen.parse("weatherScene:") == nil)
        #expect(AppDemoScreen.weatherScene(.rainy, showsQueue: true).opensNowPlayingQueue)
        #expect(!AppDemoScreen.weatherScene(.rainy).opensNowPlayingQueue)
    }

    @Test func exhaustedSceneStreamShowsSceneMessage() async {
        let fixture = StreamFixture(library: [])
        fixture.notSubscribed = true
        let auth = MusicAuthService(log: AppLog(), initialStatus: .notDetermined)
        auth.simulate(.authorizedSubscribed)
        let player = PlayerCoordinator(
            engine: MockPlaybackEngine(autoAdvance: false),
            repository: MockMusicRepository(latency: .zero),
            auth: auth,
            store: JSONFileStore(
                directory: URL.temporaryDirectory
                    .appending(path: "GuessYouLikeStreamTests/\(UUID().uuidString)", directoryHint: .isDirectory)
            ),
            log: AppLog(),
            scheduler: ManualPlayerScheduler()
        )
        await player.play(stream: fixture.makeProvider(scene: .rainy))
        #expect(player.lastError == .sceneStreamExhausted)
        #expect(player.lastError?.errorDescription == "暂时没有更多适合这个情境的歌")
    }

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
        #expect(player.currentStream?.scene == nil)
        #expect(engine.state.entries.count == 2)

        await player.skipToNext()
        await settle()
        let second = try #require(player.nowPlaying)
        #expect(second.id != first.id)
        #expect(fixture.library.contains { $0.id == second.id })
        #expect(player.currentStream != nil)
    }

    /// 情境流的提供者把情境写进 `PlaybackStreamInfo.scene`（情境播放的实时活动据此判断，FR-WX-15）；“猜你喜欢”为 nil（上一个测试）。
    @Test func sceneStreamFillsStreamInfoScene() async {
        let fixture = StreamFixture()
        let auth = MusicAuthService(log: AppLog(), initialStatus: .notDetermined)
        auth.simulate(.authorizedSubscribed)
        let player = PlayerCoordinator(
            engine: MockPlaybackEngine(autoAdvance: false),
            repository: MockMusicRepository(latency: .zero),
            auth: auth,
            store: JSONFileStore(
                directory: URL.temporaryDirectory
                    .appending(path: "GuessYouLikeStreamTests/\(UUID().uuidString)", directoryHint: .isDirectory)
            ),
            log: AppLog(),
            scheduler: ManualPlayerScheduler()
        )
        await player.play(stream: fixture.makeProvider(scene: .rainy))
        #expect(player.nowPlaying != nil)
        #expect(player.currentStream?.scene == .rainy)
        #expect(player.currentStream?.title == WeatherScene.rainy.displayName)
    }
    #endif
}
