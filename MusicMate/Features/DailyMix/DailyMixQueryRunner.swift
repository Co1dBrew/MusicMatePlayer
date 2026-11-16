import Foundation
import MusicMateCore

/// 一组曲库歌曲与它们的来源（组内顺序即 `DailyMixCandidate.rank`）。
nonisolated struct DailyMixFetchedGroup: Sendable {
    var source: DailyMixSource
    var tracks: [TrackItem]
}

/// 一条查询的结果：成功时为若干组（可能为空）；失败时只记是否属于网络类失败（网络、服务暂不可用、超时）。
nonisolated enum DailyMixQueryOutcome: Sendable {
    case success([DailyMixFetchedGroup])
    case failure(isNetwork: Bool)
}

/// 全部查询的汇总（按查询顺序，与完成先后无关，结果确定）。
nonisolated struct DailyMixFetchResult: Sendable {
    /// 曲库候选：按查询顺序、组内顺序排列，rank = 在该组里的位置。
    var candidates: [DailyMixCandidate]
    /// 候选对应的 `TrackItem`，键为 `TrackRef.preferredKey`（同 `DailyMixItem.id`）：生成后直接用来显示、播放。
    var tracks: [String: TrackItem]
    var succeededCount: Int
    var networkFailureCount: Int
    var otherFailureCount: Int

    static let empty = DailyMixFetchResult(outcomes: [])

    init(outcomes: [DailyMixQueryOutcome]) {
        var candidates: [DailyMixCandidate] = []
        var tracks: [String: TrackItem] = [:]
        var succeeded = 0
        var network = 0
        var other = 0
        for outcome in outcomes {
            switch outcome {
            case let .success(groups):
                succeeded += 1
                for group in groups {
                    for (rank, track) in group.tracks.enumerated() {
                        candidates.append(DailyMixCandidate(track: track.ruleTrack, source: group.source, rank: rank))
                        let key = track.ref.preferredKey
                        if tracks[key] == nil { tracks[key] = track }
                    }
                }
            case let .failure(isNetwork):
                if isNetwork { network += 1 } else { other += 1 }
            }
        }
        self.candidates = candidates
        self.tracks = tracks
        self.succeededCount = succeeded
        self.networkFailureCount = network
        self.otherFailureCount = other
    }
}

/// 在曲库执行每日推荐的查询（`DailyMixPlanner.plan(profile:)` 的结果）：最多 `maxConcurrent` 条同时进行，
/// 每条最多 `timeout`（超时按网络失败算，并取消该查询）。
///
/// - `.artistTopSongs` / `.recognizedArtist`：`catalogTopSongs(forArtistNamed:limit:)`；
/// - `.searchTerm`：`catalogSongs(matching:limit:)`；`.charts`：`catalogChartSongs(limit:)`；
/// - `.similarArtists`：`searchCatalog` 按名字取种子艺人（`CatalogSongFetch.bestArtist`，同名优先）→ `similarArtists`
///   → 前 artistCount 位各 `catalogTopSongs`（每位 limit 首，各成一组）；
/// - `.appleMusicRecommendations`：`personalRecommendations()` 里的专辑 / 歌单（跳过电台）依次 `songs(in:)`，
///   每项最多 `recommendationItemLimit` 首（多取几张专辑 / 歌单，免得被每位艺人的首数上限浪费），按 id 去重，取够 limit 为止。
///
/// 多步查询里个别子请求失败时保留已取到的（遇到网络类失败就不再继续）；一首也没取到才算失败。
@MainActor
final class DailyMixQueryRunner {
    nonisolated static let defaultMaxConcurrent = 4
    nonisolated static let defaultTimeout: Duration = .seconds(10)
    /// 相似艺人：按名字搜种子艺人时取几位候选。
    nonisolated static let seedSearchLimit = 5
    /// Apple Music 推荐：每张专辑 / 每个歌单最多取几首。
    nonisolated static let recommendationItemLimit = 5

    private let repository: any MusicRepository
    private let maxConcurrent: Int
    private let timeout: Duration

    init(
        repository: any MusicRepository,
        maxConcurrent: Int = DailyMixQueryRunner.defaultMaxConcurrent,
        timeout: Duration = DailyMixQueryRunner.defaultTimeout
    ) {
        self.repository = repository
        self.maxConcurrent = max(1, maxConcurrent)
        self.timeout = timeout
    }

    func run(_ queries: [DailyMixQuery]) async -> DailyMixFetchResult {
        guard !queries.isEmpty else { return .empty }
        var outcomes = [DailyMixQueryOutcome](repeating: .failure(isNetwork: false), count: queries.count)
        await withTaskGroup(of: (Int, DailyMixQueryOutcome).self) { group in
            for (index, query) in queries.enumerated() {
                if index >= maxConcurrent, let finished = await group.next() {
                    outcomes[finished.0] = finished.1
                }
                group.addTask {
                    let outcome = await self.runWithTimeout(query)
                    return (index, outcome)
                }
            }
            for await finished in group {
                outcomes[finished.0] = finished.1
            }
        }
        return DailyMixFetchResult(outcomes: outcomes)
    }

    /// 查询与计时赛跑：先完成的为准，另一个取消。
    private func runWithTimeout(_ query: DailyMixQuery) async -> DailyMixQueryOutcome {
        let timeout = timeout
        return await withTaskGroup(of: DailyMixQueryOutcome?.self) { group in
            group.addTask { await self.execute(query) }
            group.addTask {
                do {
                    try await Task.sleep(for: timeout)
                } catch {
                    return nil
                }
                return .failure(isNetwork: true)
            }
            defer { group.cancelAll() }
            while let result = await group.next() {
                if let result { return result }
            }
            return .failure(isNetwork: false)
        }
    }

    private func execute(_ query: DailyMixQuery) async -> DailyMixQueryOutcome {
        do {
            return .success(try await fetch(query))
        } catch {
            return .failure(isNetwork: Self.isNetworkFailure(error))
        }
    }

    private func fetch(_ query: DailyMixQuery) async throws -> [DailyMixFetchedGroup] {
        let limit = query.limit
        switch query.kind {
        case let .artistTopSongs(name):
            let tracks = try await repository.catalogTopSongs(forArtistNamed: name, limit: limit)
            return [DailyMixFetchedGroup(source: .artistTopSongs(artistName: name), tracks: tracks)]
        case let .recognizedArtist(name):
            let tracks = try await repository.catalogTopSongs(forArtistNamed: name, limit: limit)
            return [DailyMixFetchedGroup(source: .recognizedArtist(artistName: name), tracks: tracks)]
        case let .searchTerm(term):
            let tracks = try await repository.catalogSongs(matching: term, limit: limit)
            return [DailyMixFetchedGroup(source: .searchTerm(term: term), tracks: tracks)]
        case .charts:
            let tracks = try await repository.catalogChartSongs(limit: limit)
            return [DailyMixFetchedGroup(source: .chart, tracks: tracks)]
        case let .similarArtists(seed, artistCount):
            return try await similarArtistGroups(seed: seed, artistCount: artistCount, limit: limit)
        case .appleMusicRecommendations:
            let tracks = try await recommendedSongs(limit: limit)
            return [DailyMixFetchedGroup(source: .appleMusicRecommendation, tracks: tracks)]
        }
    }

    private func similarArtistGroups(seed: String, artistCount: Int, limit: Int) async throws -> [DailyMixFetchedGroup] {
        let found = try await repository.searchCatalog(term: seed, offset: 0, limit: Self.seedSearchLimit)
        guard let artist = CatalogSongFetch.bestArtist(in: found.artists, named: seed, nameOf: { $0.name }) else { return [] }
        let similar = try await repository.similarArtists(artist).prefix(max(0, artistCount))
        var groups: [DailyMixFetchedGroup] = []
        var firstError: (any Error)?
        for other in similar {
            try Task.checkCancellation()
            do {
                let tracks = try await repository.catalogTopSongs(forArtistNamed: other.name, limit: limit)
                groups.append(DailyMixFetchedGroup(
                    source: .similarArtist(artistName: other.name, seedArtistName: seed), tracks: tracks
                ))
            } catch {
                firstError = firstError ?? error
                if Self.isNetworkFailure(error) || Task.isCancelled { break }
            }
        }
        if groups.isEmpty, let firstError { throw firstError }
        return groups
    }

    private func recommendedSongs(limit: Int) async throws -> [TrackItem] {
        let shelves = try await repository.personalRecommendations()
        let items = shelves.flatMap(\.items).filter { item in
            if case .station = item { false } else { true }
        }
        var songs: [TrackItem] = []
        var seen = Set<String>()
        var firstError: (any Error)?
        for item in items {
            if songs.count >= limit { break }
            try Task.checkCancellation()
            do {
                let fetched = try await repository.songs(
                    in: item, limit: min(limit - songs.count, Self.recommendationItemLimit)
                )
                for track in fetched where songs.count < limit && seen.insert(track.id).inserted {
                    songs.append(track)
                }
            } catch {
                firstError = firstError ?? error
                if Self.isNetworkFailure(error) || Task.isCancelled { break }
            }
        }
        if songs.isEmpty, let firstError { throw firstError }
        return songs
    }

    /// 网络类失败（网络、Apple Music 服务暂不可用、URLError）：全部查询都这样失败时每日推荐按离线兜底，下次 `load()` 重试。
    nonisolated static func isNetworkFailure(_ error: any Error) -> Bool {
        switch error {
        case let error as MusicDataError: error == .network || error == .unavailable
        case is URLError: true
        default: false
        }
    }
}
