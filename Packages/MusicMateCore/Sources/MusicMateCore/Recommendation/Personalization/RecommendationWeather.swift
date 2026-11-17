import Foundation

/// 推荐参考天气（PRD FR-WX-02）：“猜你喜欢”（不带情境）与每日推荐生成时读到的当前天气情境，经 ``WeatherMapping``
/// 给候选加一点倾向。
///
/// - 分数：按候选自己的流派名（与艺人、习惯）调整，幅度不超过原分数的 ``WeatherMappingConfig/maximumAdjustment``
///   （推荐用 ``WeatherMappingConfig/recommendation``，±20%），不让偏好让位于天气。
/// - 理由：受天气影响较大的（``WeatherMapping/isStronglyInfluenced(affinity:config:)``）写成“适合雨天 · 原理由”；
///   天气搜索词搜到的只写“适合雨天”（来源理由“你搜索过「雨天」”对不上）。
/// - 曲库：只多 1 个天气搜索词（``searchQuery(variant:excluding:)``，每个 ``searchLimit`` 首）。
/// - 习惯：某个情境下的收听记录不少于 ``WeatherMappingConfig/habitMinimumRecords`` 条时以用户习惯为主（``WeatherHabit``；
///   FR-WX-10 才有数据，现在调用方传 nil，只看手写对照表）。
///
/// 关掉“推荐参考天气”或没有天气时调用方不建这个值（传 nil），结果与 1.3 完全相同。同步纯函数，同样的输入得到同样的输出。
public struct RecommendationWeather: Sendable, Equatable {
    /// 天气搜索词在曲库搜几首（与每日推荐按用户搜索词搜歌相同）。
    public static let searchLimit = 8

    public var scene: WeatherScene
    /// 这个情境下用户自己的收听习惯；nil 时只看对照表。
    public var habit: WeatherHabit?
    public var config: WeatherMappingConfig

    public init(scene: WeatherScene, habit: WeatherHabit? = nil, config: WeatherMappingConfig = .recommendation) {
        self.scene = scene
        self.habit = habit
        self.config = config
    }

    /// 这首歌与情境的亲和度（-1...1，``WeatherMapping/affinity(scene:genreNames:artistName:habit:config:)``）。
    public func affinity(of track: RuleTrack) -> Double {
        WeatherMapping.affinity(
            scene: scene, genreNames: track.genreNames, artistName: track.artistName, habit: habit, config: config
        )
    }

    /// 调整后的分数：幅度不超过 |score| × ``WeatherMappingConfig/maximumAdjustment``；亲和度为 0 时不变。
    public func adjustedScore(_ score: Double, for track: RuleTrack) -> Double {
        WeatherMapping.adjustedScore(score, affinity: affinity(of: track), maximumAdjustment: config.maximumAdjustment)
    }

    /// 是不是天气搜索词搜到的：来源是这个情境的某个搜索词（按 ``PreferenceProfile/nameKey(_:)`` 比较）。
    public func isWeatherSearch(_ source: DailyMixSource) -> Bool {
        guard case let .searchTerm(term) = source else { return false }
        let key = PreferenceProfile.nameKey(term)
        return WeatherMapping.searchTerms(for: scene).contains { PreferenceProfile.nameKey($0) == key }
    }

    /// 受天气影响较大时的推荐理由，否则为 nil（理由不变）。
    ///
    /// 天气搜索词搜到的只写“适合雨天”；亲和度达到 ``WeatherMappingConfig/reasonMinimumAffinity`` 的写“适合雨天 · 原理由”
    /// （原理由为空时只写“适合雨天”）。
    public func reason(for track: RuleTrack, source: DailyMixSource?, baseReason: String) -> String? {
        let text = WeatherMapping.reasonText(for: scene)
        if let source, isWeatherSearch(source) { return text }
        guard WeatherMapping.reason(scene: scene, affinity: affinity(of: track), config: config) != nil else { return nil }
        return baseReason.isEmpty ? text : text + " · " + baseReason
    }

    /// 曲库补充额外加的 1 个天气搜索查询（``searchLimit`` 首）：`variant` 选这个情境的哪一个搜索词
    /// （``WeatherMapping/searchTerms(for:)`` 的第 variant % 个数 个）；`existing` 里已有同一个词（用户自己搜过）时为 nil。
    public func searchQuery(variant: UInt64, excluding existing: [DailyMixQuery] = []) -> DailyMixQuery? {
        let terms = WeatherMapping.searchTerms(for: scene)
        guard !terms.isEmpty else { return nil }
        let term = terms[Int(variant % UInt64(terms.count))]
        let key = PreferenceProfile.nameKey(term)
        let duplicate = existing.contains { query in
            if case let .searchTerm(other) = query.kind { PreferenceProfile.nameKey(other) == key } else { false }
        }
        return duplicate ? nil : DailyMixQuery(kind: .searchTerm(term: term), limit: Self.searchLimit)
    }

    /// 同 ``searchQuery(variant:excluding:)``，按日键（``DailyMixDay``）的种子选词：同一天总是同一个词，不同天轮换。
    public func searchQuery(forDay day: String, excluding existing: [DailyMixQuery] = []) -> DailyMixQuery? {
        searchQuery(variant: DailyMixDay.seed(forKey: day), excluding: existing)
    }
}
