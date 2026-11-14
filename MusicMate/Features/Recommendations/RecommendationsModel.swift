import Foundation
import MusicMateCore
import Observation

// MARK: - 状态与数据

/// “为你推荐”每一块的加载状态。
nonisolated enum RecommendationPhase<Value: Equatable>: Equatable {
    /// 还没加载（或上次被取消、换了数据仓库）：页面出现时加载。
    case idle
    case loading
    case loaded(Value)
    /// 没有可显示的内容。Apple Music 推荐显示友好的空态（返回空不代表用户没有偏好）；
    /// 相似艺人与电台整块不显示（种子拿不到、返回空或 nil）。
    case empty
    /// 加载失败（中文原因），可重试。
    case failed(String)

    /// 已有可显示的结果（内容或空态）：下拉刷新时保留它，直到新结果回来。
    var hasResult: Bool {
        switch self {
        case .loaded, .empty: true
        case .idle, .loading, .failed: false
        }
    }
}

/// 相似艺人与电台的种子：最近播放的第一首歌，与它的艺人（在曲库里按名称找到的那位）。拿不到的为 nil。
nonisolated struct RecommendationSeeds: Equatable, Sendable {
    var artist: ArtistItem?
    var track: TrackItem?

    init(artist: ArtistItem? = nil, track: TrackItem? = nil) {
        self.artist = artist
        self.track = track
    }

    /// 曲库搜索艺人时每次取几条结果。
    static let artistSearchLimit = 10

    /// 从最近播放取种子：最近播放为空时两个都是 nil；艺人在曲库里找不到（或搜索失败）时只有歌曲。
    /// 歌曲只带艺人名，所以按名称搜索曲库艺人（见 `matchingArtist(named:in:)`）。
    @MainActor
    static func load(from repository: any MusicRepository) async throws -> RecommendationSeeds {
        guard let track = try await repository.recentlyPlayed(limit: 1).first else { return RecommendationSeeds() }
        var artist: ArtistItem?
        for term in searchTerms(forArtistNamed: track.artistName) where artist == nil {
            do {
                let results = try await repository.searchCatalog(term: term, offset: 0, limit: artistSearchLimit)
                artist = matchingArtist(named: track.artistName, in: results.artists)
            } catch let error where RecommendationsModel.isCancellation(error) {
                throw error
            } catch {
                break // 搜索失败：没有艺人种子，歌曲种子照常用。
            }
        }
        return RecommendationSeeds(artist: artist, track: track)
    }

    /// 搜索用的名字：先用完整名字；多位艺人合写（“A & B”“A, B”“A feat. B”）时再试第一位。
    static func searchTerms(forArtistNamed name: String) -> [String] {
        let full = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !full.isEmpty else { return [] }
        let primary = primaryArtistName(full)
        return primary.isEmpty || primary == full ? [full] : [full, primary]
    }

    /// 搜索结果里与该名字相同的艺人（忽略大小写、变音符号与全半角）；完整名字对不上时按第一位艺人找。
    static func matchingArtist(named name: String, in artists: [ArtistItem]) -> ArtistItem? {
        for term in searchTerms(forArtistNamed: name) {
            let key = comparisonKey(term)
            if let match = artists.first(where: { comparisonKey($0.name) == key }) { return match }
        }
        return nil
    }

    /// 多位艺人合写时的第一位；没有分隔符时原样返回。
    static func primaryArtistName(_ name: String) -> String {
        var primary = name
        for separator in [" & ", ", ", "，", "、", " / ", " feat. ", " ft. ", " featuring "] {
            if let range = primary.range(of: separator, options: .caseInsensitive) {
                primary = String(primary[..<range.lowerBound])
            }
        }
        return primary.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func comparisonKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

/// “和 X 相似的艺人”：种子艺人与 Apple Music 给出的相似艺人（按给出的顺序）。
nonisolated struct SimilarArtistsResult: Equatable, Sendable {
    let seed: ArtistItem
    let artists: [ArtistItem]

    /// 分区标题。
    var title: String { String(localized: "和 \(seed.name) 相似的艺人") }
}

/// 以最近播放为种子、Apple Music 返回的电台（艺人电台 / 歌曲电台）。
nonisolated struct SeededStation: Identifiable, Equatable, Sendable {
    nonisolated enum Seed: Equatable, Sendable {
        case artist(ArtistItem)
        case track(TrackItem)
    }

    let station: StationItem
    let seed: Seed

    var id: String { station.id }

    /// 卡片上的种子说明。
    var caption: String {
        switch seed {
        case .artist(let artist): String(localized: "以 \(artist.name) 为种子")
        case .track(let track): String(localized: "从最近播放的《\(track.title)》开启")
        }
    }
}

/// 整页用到的数据请求。视图经 `RecommendationsModel.setRepository(_:)` 从数据仓库生成；单测直接注入。
struct RecommendationsLoaders {
    var personalRecommendations: @MainActor () async throws -> [RecommendationShelf]
    var seeds: @MainActor () async throws -> RecommendationSeeds
    var similarArtists: @MainActor (ArtistItem) async throws -> [ArtistItem]
    var artistStation: @MainActor (ArtistItem) async throws -> StationItem?
    var trackStation: @MainActor (TrackItem) async throws -> StationItem?
}

extension RecommendationsLoaders {
    init(repository: any MusicRepository) {
        self.init(
            personalRecommendations: { try await repository.personalRecommendations() },
            seeds: { try await RecommendationSeeds.load(from: repository) },
            similarArtists: { try await repository.similarArtists($0) },
            artistStation: { try await repository.artistStation($0) },
            trackStation: { try await repository.trackStation($0) }
        )
    }
}

// MARK: - 模型

/// “为你推荐”整页的状态（可单测，PRD FR-REC-02）。三块各自加载、各自失败、互不等待：
/// - Apple Music 推荐（`applePhase`）：货架按 Apple Music 给出的顺序展示；返回空是 `.empty`——界面说明可能与地区、账号
///   或推荐还在生成有关，不解释成“没有偏好”。
/// - 相似艺人（`similarArtistsPhase`）与电台（`stationsPhase`）：种子取自最近播放（第一首歌与它的艺人），两块共用一次读取；
///   种子拿不到、返回空或 nil 时该块（或该张电台卡）不显示，不报错。
///
/// 只读数据仓库，不碰播放器（电台卡片的播放命令由视图在用户点按时发给 `PlayerCoordinator`）。
@MainActor
@Observable
final class RecommendationsModel {
    private(set) var applePhase: RecommendationPhase<[RecommendationShelf]> = .idle
    private(set) var similarArtistsPhase: RecommendationPhase<SimilarArtistsResult> = .idle
    private(set) var stationsPhase: RecommendationPhase<[SeededStation]> = .idle

    @ObservationIgnored private var loaders: RecommendationsLoaders?
    @ObservationIgnored private var repositoryID: ObjectIdentifier?
    /// 本轮的种子：重试相似艺人 / 电台时复用；下拉刷新、换数据仓库时重新读取。
    @ObservationIgnored private var seeds: RecommendationSeeds?
    /// 每块每次加载加一；结果回来时对不上（被更新的加载取代、换了仓库）就丢弃。
    @ObservationIgnored private var appleGeneration = 0
    @ObservationIgnored private var similarGeneration = 0
    @ObservationIgnored private var stationsGeneration = 0

    init(loaders: RecommendationsLoaders? = nil) {
        self.loaders = loaders
    }

    /// 视图出现、数据仓库更换（调试面板切换假数据 / 真实数据）时调用。换了仓库就丢掉旧结果，三块回到 idle 等待重新加载。
    func setRepository(_ repository: any MusicRepository) {
        let id = ObjectIdentifier(repository)
        guard id != repositoryID else { return }
        repositoryID = id
        loaders = RecommendationsLoaders(repository: repository)
        appleGeneration += 1
        similarGeneration += 1
        stationsGeneration += 1
        seeds = nil
        applePhase = .idle
        similarArtistsPhase = .idle
        stationsPhase = .idle
    }

    /// 首次显示（或上次被取消、换了仓库）时加载仍为 idle 的块；已有结果、正在加载、失败待重试的块不动。
    func loadIfNeeded() async {
        await load(
            apple: applePhase == .idle,
            similar: similarArtistsPhase == .idle,
            stations: stationsPhase == .idle,
            keepingResult: false
        )
    }

    /// 下拉刷新：三块都重新加载（种子也重新读取），已显示的内容保留到新结果回来。
    func refresh() async {
        seeds = nil
        await load(apple: true, similar: true, stations: true, keepingResult: true)
    }

    /// 首页“为你推荐”区块只用 Apple Music 推荐：只加载这一块（仍为 idle 时），不读种子、不请求相似艺人与电台。
    func loadAppleIfNeeded() async {
        await load(apple: applePhase == .idle, similar: false, stations: false, keepingResult: false)
    }

    /// 首页下拉刷新：只重新加载 Apple Music 推荐，已显示的内容保留到新结果回来。
    func refreshApple() async {
        await load(apple: true, similar: false, stations: false, keepingResult: true)
    }

    /// Apple Music 推荐失败后的“重试”（整页与首页区块共用）。
    func retryApple() async {
        await load(apple: true, similar: false, stations: false, keepingResult: false)
    }

    /// 相似艺人失败后的“重试”（沿用本轮种子）。
    func retrySimilarArtists() async {
        await load(apple: false, similar: true, stations: false, keepingResult: false)
    }

    /// 电台失败后的“重试”（沿用本轮种子）。
    func retryStations() async {
        await load(apple: false, similar: false, stations: true, keepingResult: false)
    }

    // MARK: 加载

    /// 选中的块同步进入加载状态，再同时开始、各自结束。
    private func load(apple: Bool, similar: Bool, stations: Bool, keepingResult: Bool) async {
        guard loaders != nil else { return }
        let appleToken: Int? = apple ? Self.begin(&applePhase, generation: &appleGeneration, keepingResult: keepingResult) : nil
        let similarToken: Int? = similar
            ? Self.begin(&similarArtistsPhase, generation: &similarGeneration, keepingResult: keepingResult) : nil
        let stationsToken: Int? = stations
            ? Self.begin(&stationsPhase, generation: &stationsGeneration, keepingResult: keepingResult) : nil
        await withDiscardingTaskGroup { group in
            if let appleToken {
                group.addTask { await self.loadApple(token: appleToken) }
            }
            if similarToken != nil || stationsToken != nil {
                group.addTask { await self.loadSeeded(similarToken: similarToken, stationsToken: stationsToken) }
            }
        }
    }

    /// 开始加载一块：作废进行中的同块加载；下拉刷新时保留已显示的结果。返回本次加载的序号。
    private static func begin<Value>(
        _ phase: inout RecommendationPhase<Value>,
        generation: inout Int,
        keepingResult: Bool
    ) -> Int {
        generation += 1
        if !(keepingResult && phase.hasResult) {
            phase = .loading
        }
        return generation
    }

    private func loadApple(token: Int) async {
        guard token == appleGeneration, let loaders else { return }
        do {
            let shelves = try await loaders.personalRecommendations()
            guard token == appleGeneration else { return }
            applePhase = shelves.isEmpty ? .empty : .loaded(shelves)
        } catch {
            guard token == appleGeneration else { return }
            applePhase = Self.phase(afterFailure: error, current: applePhase)
        }
    }

    /// 读取（或沿用）种子，再同时加载相似艺人与电台。
    private func loadSeeded(similarToken: Int?, stationsToken: Int?) async {
        guard let loaders else { return }
        let seeds: RecommendationSeeds
        if let cached = self.seeds {
            seeds = cached
        } else {
            do {
                seeds = try await loaders.seeds()
            } catch {
                if Self.isCancellation(error) {
                    // 视图消失取消了请求：回到 idle，下次出现再加载。
                    if similarToken == similarGeneration, similarArtistsPhase == .loading { similarArtistsPhase = .idle }
                    if stationsToken == stationsGeneration, stationsPhase == .loading { stationsPhase = .idle }
                    return
                }
                // 种子拿不到（读不到最近播放等）：两块都不显示，不报错。
                seeds = RecommendationSeeds()
            }
        }
        let similarToken = similarToken.flatMap { $0 == similarGeneration ? $0 : nil }
        let stationsToken = stationsToken.flatMap { $0 == stationsGeneration ? $0 : nil }
        guard similarToken != nil || stationsToken != nil else { return }
        self.seeds = seeds
        await withDiscardingTaskGroup { group in
            if let similarToken {
                group.addTask { await self.loadSimilarArtists(seed: seeds.artist, token: similarToken) }
            }
            if let stationsToken {
                group.addTask { await self.loadStations(seeds: seeds, token: stationsToken) }
            }
        }
    }

    private func loadSimilarArtists(seed: ArtistItem?, token: Int) async {
        guard token == similarGeneration, let loaders else { return }
        guard let seed else {
            similarArtistsPhase = .empty
            return
        }
        do {
            let artists = try await loaders.similarArtists(seed)
            guard token == similarGeneration else { return }
            similarArtistsPhase = artists.isEmpty ? .empty : .loaded(SimilarArtistsResult(seed: seed, artists: artists))
        } catch {
            guard token == similarGeneration else { return }
            // 种子艺人在曲库里找不到：同“没有种子”，不显示。
            similarArtistsPhase = Self.isNotFound(error) ? .empty : Self.phase(afterFailure: error, current: similarArtistsPhase)
        }
    }

    /// 艺人电台与歌曲电台依次请求：返回 nil（或找不到）的卡不显示；一张失败另一张照常显示；
    /// 一张都没有而且有请求失败时整块失败、可重试。
    private func loadStations(seeds: RecommendationSeeds, token: Int) async {
        guard token == stationsGeneration, let loaders else { return }
        var found: [SeededStation] = []
        var failure: (any Error)?
        if let artist = seeds.artist {
            do {
                if let station = try await loaders.artistStation(artist) {
                    found.append(SeededStation(station: station, seed: .artist(artist)))
                }
            } catch {
                if !Self.isNotFound(error) { failure = error }
            }
        }
        if let track = seeds.track {
            do {
                if let station = try await loaders.trackStation(track), !found.contains(where: { $0.id == station.id }) {
                    found.append(SeededStation(station: station, seed: .track(track)))
                }
            } catch {
                if !Self.isNotFound(error) { failure = failure ?? error }
            }
        }
        guard token == stationsGeneration else { return }
        if let failure, Self.isCancellation(failure) {
            if stationsPhase == .loading { stationsPhase = .idle }
        } else if !found.isEmpty {
            stationsPhase = .loaded(found)
        } else if let failure {
            stationsPhase = .failed(Self.failureMessage(for: failure))
        } else {
            stationsPhase = .empty
        }
    }

    // MARK: 错误

    /// 失败后的状态：视图消失取消了请求时，没有可显示的结果就回到 idle（下次出现再加载）、有就保留；
    /// 其余失败显示原因、可重试。
    private static func phase<Value>(afterFailure error: any Error, current: RecommendationPhase<Value>) -> RecommendationPhase<Value> {
        if isCancellation(error) {
            return current == .loading ? .idle : current
        }
        return .failed(failureMessage(for: error))
    }

    /// 失败原因（中文）：数据层错误自带说明，其余给通用提示。
    static func failureMessage(for error: any Error) -> String {
        if let description = (error as? any LocalizedError)?.errorDescription, !description.isEmpty {
            return description
        }
        return String(localized: "请稍后再试。")
    }

    static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? MusicDataError) == .cancelled
    }

    private static func isNotFound(_ error: any Error) -> Bool {
        (error as? MusicDataError) == .notFound
    }
}
