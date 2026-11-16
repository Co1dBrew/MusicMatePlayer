import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

// MARK: - 测试辅助

private enum F {
    /// 2026-11-15 04:00 UTC。
    static let day1 = Date(timeIntervalSince1970: 1_794_715_200)
    /// 第二天同一时间。
    static let day2 = day1.addingTimeInterval(86_400)

    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }
}

/// 假的信号来源 + 无延迟的 Mock 仓库 + 临时目录里的缓存。
@MainActor
private final class Harness {
    let mock: MockMusicRepository
    let directory: URL
    let store: JSONFileStore
    var signals: PreferenceSignals
    var notSubscribed = false
    var now = F.day1
    var calendar = F.utc
    private let library: [String: TrackItem]
    private(set) var collectCount = 0

    /// 默认：资料库 120 首（Mock 资料库的前 120 首），收藏了其中前 6 首（有明确信号）。
    init(signals: PreferenceSignals? = nil) {
        let mock = MockMusicRepository(latency: .zero)
        let songs = Array(mock.data.librarySongs.prefix(120))
        self.mock = mock
        directory = URL.temporaryDirectory.appending(path: "DailyMixTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        store = JSONFileStore(directory: directory)
        library = Dictionary(songs.map { ($0.ref.preferredKey, $0) }, uniquingKeysWith: { first, _ in first })
        self.signals = signals ?? PreferenceSignals(
            library: songs.map(\.ruleTrack),
            savedTracks: songs.prefix(6).map { song in
                SavedTrackSignal(
                    track: song.ref, title: song.title, artistName: song.artistName,
                    addedAt: F.day1.addingTimeInterval(-3_600), isFavorite: true
                )
            }
        )
    }

    var cache: DailyRecommendationsCache? {
        store.load(DailyRecommendationsCache.self, forKey: .dailyRecommendations)
    }

    func makeModel() -> DailyRecommendationsModel {
        DailyRecommendationsModel(
            sources: DailyRecommendationsModel.Sources(
                collect: {
                    self.collectCount += 1
                    return self.signals
                },
                repository: { self.mock },
                isConfirmedNotSubscribed: { self.notSubscribed },
                libraryItem: { self.library[$0.preferredKey] },
                libraryFailure: { nil }
            ),
            store: store,
            now: { self.now },
            currentCalendar: { self.calendar }
        )
    }
}

@MainActor
struct DailyRecommendationsModelTests {
    // MARK: 缓存与跨天

    @Test func sameDayUsesCacheWithoutRepositoryRequests() async throws {
        let harness = Harness()
        let model = harness.makeModel()
        await model.load()
        let first = model.entries
        #expect(!first.isEmpty)
        #expect(first.contains { !$0.item.isInLibrary })
        #expect(first.allSatisfy { $0.isResolved })
        #expect(harness.cache?.current?.day == "2026-11-15")
        // 缓存文件（`JSONFileStore` 里的 `dailyRecommendations.json`）不随 iCloud 或电脑备份。
        let cacheFile = harness.store.directory.appending(path: "dailyRecommendations.json", directoryHint: .notDirectory)
        #expect(try cacheFile.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let requests = harness.mock.requestCount
        #expect(requests > 0)

        // 同一实例再进入：不发任何仓库请求，也不重新收集信号。
        await model.load()
        #expect(harness.mock.requestCount == requests)
        #expect(harness.collectCount == 1)
        #expect(model.entries == first)

        // 冷启动（新实例）从缓存恢复：不重新生成（曲库“断网”也不影响），只用一次 resolveTracks 换回曲库歌曲。
        harness.mock.catalogMode = .failing(.network)
        let restored = harness.makeModel()
        await restored.load()
        #expect(harness.collectCount == 1)
        #expect(harness.mock.requestCount == requests + 1)
        #expect(restored.entries.map(\.id) == first.map(\.id))
        #expect(restored.entries.allSatisfy { $0.isResolved })
        #expect(restored.note == model.note)
    }

    @Test func newDayRegeneratesAndExcludesYesterday() async throws {
        let harness = Harness()
        let model = harness.makeModel()
        await model.load()
        let yesterday = try #require(harness.cache?.current)
        let requests = harness.mock.requestCount

        harness.now = F.day2
        #expect(model.currentDayKey == "2026-11-16")
        await model.load()
        #expect(harness.collectCount == 2)
        #expect(harness.mock.requestCount > requests)
        let cache = try #require(harness.cache)
        let today = try #require(cache.current)
        #expect(today.day == "2026-11-16")
        #expect(cache.previous == yesterday)
        #expect(!today.items.isEmpty)
        // previousDay 用的是昨天的条目：今天一首都不重复。
        let yesterdayIDs = Set(yesterday.items.map(\.id))
        #expect(today.items.allSatisfy { !yesterdayIDs.contains($0.id) })
        guard case let .loaded(_, day, _) = model.phase else {
            Issue.record("应为 loaded：\(model.phase)")
            return
        }
        #expect(day == "2026-11-16")
    }

    @Test func offlineFallsBackToLibraryAndRetriesOnNextLoad() async throws {
        let harness = Harness()
        harness.mock.catalogMode = .failing(.network)
        let model = harness.makeModel()
        await model.load()
        #expect(model.note == .libraryOnlyOffline)
        #expect(!model.entries.isEmpty)
        #expect(model.entries.allSatisfy { $0.item.isInLibrary })
        #expect(harness.cache?.current?.note == .libraryOnlyOffline)

        // 同一天恢复联网：下次 load 重新生成，加入曲库歌曲；离线那份被替换（不移为 previous）。
        harness.mock.catalogMode = .normal
        await model.load()
        #expect(harness.collectCount == 2)
        #expect(!model.entries.isEmpty)
        #expect(model.note == nil)
        #expect(model.entries.contains { !$0.item.isInLibrary })
        let cache = try #require(harness.cache)
        #expect(cache.current?.note == nil)
        #expect(cache.previous == nil)
    }

    @Test func notSubscribedUsesLibraryOnlyWithoutRequests() async {
        let harness = Harness()
        harness.notSubscribed = true
        let model = harness.makeModel()
        await model.load()
        #expect(model.note == .libraryOnlyNotSubscribed)
        #expect(!model.entries.isEmpty)
        #expect(model.entries.allSatisfy { $0.item.isInLibrary })
        #expect(harness.mock.requestCount == 0)
    }

    @Test func coldStartWithoutSignalsUsesCharts() async {
        let harness = Harness(signals: PreferenceSignals())
        let model = harness.makeModel()
        await model.load()
        #expect(model.note == .coldStart)
        #expect(model.entries.contains { $0.item.source == .chart })
        #expect(model.entries.allSatisfy { !$0.item.isInLibrary && $0.isResolved })
    }

    @Test func corruptCacheIsQuarantinedAndRegenerated() async throws {
        let harness = Harness()
        try FileManager.default.createDirectory(at: harness.directory, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: harness.directory.appending(path: "dailyRecommendations.json"))
        let model = harness.makeModel()
        await model.load()
        #expect(!model.entries.isEmpty)
        #expect(harness.cache?.current?.day == "2026-11-15")
        let files = try FileManager.default.contentsOfDirectory(atPath: harness.directory.path(percentEncoded: false))
        #expect(files.contains { $0.hasPrefix("dailyRecommendations.corrupt-") })
    }

    // MARK: 日键

    @Test func dayKeyIsGregorianInCurrentTimeZoneEvenWithBuddhistCalendar() {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = TimeZone(identifier: "Asia/Bangkok")!
        // 2026-11-15 20:00 UTC = 曼谷 2026-11-16 03:00。
        let date = Date(timeIntervalSince1970: 1_794_772_800)
        #expect(DailyMixDay.key(for: date, calendar: buddhist) == "2569-11-16")
        #expect(DailyRecommendationsModel.dayKey(for: date, currentCalendar: buddhist) == "2026-11-16")
        #expect(DailyRecommendationsModel.dayKey(for: date, currentCalendar: F.utc) == "2026-11-15")

        let harness = Harness()
        harness.calendar = buddhist
        harness.now = date
        #expect(harness.makeModel().currentDayKey == "2026-11-16")
    }

    // MARK: 查询执行

    @Test func queryKindsMapToSources() async throws {
        let mock = MockMusicRepository(latency: .zero)
        // 相似艺人：按执行器同样的步骤找一位“前两位相似艺人里有歌”的种子，算出预期的各组。
        var seedName: String?
        var expectedSimilar: [DailyMixFetchedGroup] = []
        for name in mock.data.catalogArtists.map(\.name) where seedName == nil {
            let found = try await mock.searchCatalog(term: name, offset: 0, limit: DailyMixQueryRunner.seedSearchLimit)
            guard let artist = CatalogSongFetch.bestArtist(in: found.artists, named: name, nameOf: { $0.name }) else { continue }
            let similar = try await mock.similarArtists(artist)
            var groups: [DailyMixFetchedGroup] = []
            for other in similar.prefix(2) {
                let tracks = try await mock.catalogTopSongs(forArtistNamed: other.name, limit: 3)
                groups.append(DailyMixFetchedGroup(
                    source: .similarArtist(artistName: other.name, seedArtistName: name), tracks: tracks
                ))
            }
            if groups.contains(where: { !$0.tracks.isEmpty }) {
                seedName = name
                expectedSimilar = groups
            }
        }
        let seed = try #require(seedName)
        let known = try #require(mock.data.discoverySongs.first)
        let expectedRecognized = try await mock.catalogTopSongs(forArtistNamed: known.artistName, limit: 4).map(\.ref)
        let shelves = try await mock.personalRecommendations()
        let firstItem = try #require(shelves.flatMap(\.items).first { item in
            if case .station = item { false } else { true }
        })
        let firstSongs = try await mock.songs(in: firstItem, limit: DailyMixQueryRunner.recommendationItemLimit)

        let result = await DailyMixQueryRunner(repository: mock).run([
            DailyMixQuery(kind: .similarArtists(seedArtistName: seed, artistCount: 2), limit: 3),
            DailyMixQuery(kind: .appleMusicRecommendations, limit: 12),
            DailyMixQuery(kind: .charts, limit: 5),
            DailyMixQuery(kind: .artistTopSongs(artistName: known.artistName), limit: 2),
            DailyMixQuery(kind: .recognizedArtist(artistName: known.artistName), limit: 4),
            DailyMixQuery(kind: .searchTerm(term: known.title), limit: 4),
        ])
        #expect(result.succeededCount == 6)
        #expect(result.networkFailureCount == 0)
        #expect(result.otherFailureCount == 0)

        func candidates(_ source: DailyMixSource) -> [DailyMixCandidate] {
            result.candidates.filter { $0.source == source }
        }
        // 相似艺人：种子 → 相似艺人 → 各自的热门歌，每位一组，rank 从 0 起。
        for group in expectedSimilar {
            #expect(candidates(group.source).map(\.track.ref) == group.tracks.map(\.ref))
            #expect(candidates(group.source).map(\.rank) == Array(group.tracks.indices))
        }
        // Apple Music 推荐：专辑 / 歌单依次展开（每项最多 5 首），取够 limit，rank 连续。
        let recommended = candidates(.appleMusicRecommendation)
        #expect(recommended.count == 12)
        #expect(recommended.map(\.rank) == Array(0 ..< 12))
        #expect(recommended.prefix(firstSongs.count).map(\.track.ref) == firstSongs.map(\.ref))
        // 排行榜、偏好艺人 / 识曲艺人（catalogTopSongs）、搜索词（catalogSongs）。
        #expect(candidates(.chart).map(\.track.ref) == mock.data.chartSongs.prefix(5).map(\.ref))
        #expect(candidates(.artistTopSongs(artistName: known.artistName)).count == 2)
        #expect(candidates(.recognizedArtist(artistName: known.artistName)).map(\.track.ref) == expectedRecognized)
        #expect(candidates(.searchTerm(term: known.title)).map(\.track.ref).contains(known.ref))
        // 每个候选都留着 TrackItem（显示、播放直接用）。
        #expect(result.candidates.allSatisfy { result.tracks[$0.track.ref.preferredKey] != nil })
    }

    @Test func slowQueryTimesOutAsNetworkFailure() async {
        let mock = MockMusicRepository(latency: .seconds(30))
        let runner = DailyMixQueryRunner(repository: mock, timeout: .milliseconds(50))
        let result = await runner.run([DailyMixQuery(kind: .charts, limit: 5)])
        #expect(result.networkFailureCount == 1)
        #expect(result.succeededCount == 0)
        #expect(result.candidates.isEmpty)

        #expect(DailyMixQueryRunner.isNetworkFailure(MusicDataError.network))
        #expect(DailyMixQueryRunner.isNetworkFailure(URLError(.notConnectedToInternet)))
        #expect(!DailyMixQueryRunner.isNetworkFailure(MusicDataError.notFound))
    }
}
