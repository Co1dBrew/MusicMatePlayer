import Foundation

// MARK: - 参数

/// ``DailyMixPlanner`` 的参数（各类查询用几个、各取几首）。默认值即产品默认；首数不大于 0 的那类查询不生成。
public struct DailyMixPlannerConfig: Sendable, Hashable {
    /// 取热门歌的偏好艺人数（``PreferenceProfile/topArtists(limit:)`` 的前几位）。
    public var topArtistCount = 5
    /// 每位偏好艺人取几首热门歌。
    public var artistTopSongsLimit = 10
    /// 取相似艺人的种子数：偏好艺人的前几位。
    public var similarSeedArtistCount = 2
    /// 每位种子取几位相似艺人。
    public var similarArtistsPerSeed = 2
    /// 每位相似艺人取几首热门歌。
    public var similarArtistSongsLimit = 5
    /// 用最近的几个搜索词（``PreferenceProfile/searchTerms`` 的前几个）。
    public var searchTermCount = 3
    /// 每个搜索词取几首。
    public var searchTermLimit = 8
    /// 用最近识别到的几位艺人（先去掉已在偏好艺人里的）。
    public var recognizedArtistCount = 3
    /// 每位识曲艺人取几首热门歌。
    public var recognizedArtistLimit = 8
    /// 从 Apple Music 个性化推荐里展开几首。
    public var appleMusicRecommendationsLimit = 20
    /// 没有明确信号（冷启动）时从排行榜取几首。
    public var coldStartChartsLimit = 30
    /// 有明确信号时从排行榜取几首兜底。
    public var fallbackChartsLimit = 10

    public init() {}
}

// MARK: - 查询规划

/// 每日推荐的查询规划：按 ``PreferenceProfile`` 列出 App 要去曲库取的歌。
///
/// 顺序固定：偏好艺人热门歌 → 相似艺人 → 搜索词 → 识曲艺人 → Apple Music 推荐 → 排行榜，结果确定。
/// - 偏好艺人：``PreferenceProfile/topArtists(limit:)`` 的前 ``DailyMixPlannerConfig/topArtistCount`` 位；
///   其中前 ``DailyMixPlannerConfig/similarSeedArtistCount`` 位再取相似艺人。
/// - 搜索词、识曲艺人：去首尾空白，按 ``PreferenceProfile/nameKey(_:)`` 去重（识曲艺人还去掉已在偏好艺人里的），再取前几个。
/// - Apple Music 推荐总是有；排行榜在没有明确信号（``PreferenceProfile/hasExplicitSignals``）时多取，否则少取兜底。
public struct DailyMixPlanner: Sendable {
    public var config: DailyMixPlannerConfig

    public init(config: DailyMixPlannerConfig = DailyMixPlannerConfig()) {
        self.config = config
    }

    public func plan(profile: PreferenceProfile) -> [DailyMixQuery] {
        var queries: [DailyMixQuery] = []
        func add(_ kind: DailyMixQuery.Kind, limit: Int) {
            if limit > 0 { queries.append(DailyMixQuery(kind: kind, limit: limit)) }
        }

        let topArtists = profile.topArtists(limit: config.topArtistCount)
        for artist in topArtists {
            add(.artistTopSongs(artistName: artist.name), limit: config.artistTopSongsLimit)
        }
        if config.similarArtistsPerSeed > 0 {
            for artist in topArtists.prefix(max(0, config.similarSeedArtistCount)) {
                add(
                    .similarArtists(seedArtistName: artist.name, artistCount: config.similarArtistsPerSeed),
                    limit: config.similarArtistSongsLimit
                )
            }
        }
        for term in Self.distinctNames(profile.searchTerms, excluding: [], limit: config.searchTermCount) {
            add(.searchTerm(term: term), limit: config.searchTermLimit)
        }
        let topKeys = Set(topArtists.map(\.key))
        for name in Self.distinctNames(profile.recognizedArtists, excluding: topKeys, limit: config.recognizedArtistCount) {
            add(.recognizedArtist(artistName: name), limit: config.recognizedArtistLimit)
        }
        add(.appleMusicRecommendations, limit: config.appleMusicRecommendationsLimit)
        add(.charts, limit: profile.hasExplicitSignals ? config.fallbackChartsLimit : config.coldStartChartsLimit)
        return queries
    }

    /// 按原顺序去首尾空白、按 nameKey 去重并去掉 `excluding` 里的键，最多 `limit` 个。
    private static func distinctNames(_ names: [String], excluding: Set<String>, limit: Int) -> [String] {
        var seen = excluding
        var result: [String] = []
        for raw in names where result.count < limit {
            let name = PreferenceNames.display(raw)
            let key = PreferenceProfile.nameKey(name)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            result.append(name)
        }
        return result
    }
}
