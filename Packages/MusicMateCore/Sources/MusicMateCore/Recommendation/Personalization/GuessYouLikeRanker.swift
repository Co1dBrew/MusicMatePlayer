import Foundation

// MARK: - 参数

/// ``GuessYouLikeRanker`` 的参数。默认值即产品默认。
///
/// 分数 = 艺人 × ``artistWeight`` + 流派（各流派取最大）× ``genreWeight`` + 专辑 × ``albumWeight``
/// + 曲目（加分部分）× ``trackWeight`` + 新鲜度加成 − 跳过扣分 × ``skipPenaltyWeight``。
public struct GuessYouLikeConfig: Sendable, Hashable {
    public var artistWeight = 1.0
    public var genreWeight = 0.6
    public var albumWeight = 0.4
    public var trackWeight = 0.5
    public var skipPenaltyWeight = 1.0
    /// 新鲜度加成：这首歌还没怎么听过、且艺人或流派亲和度 > 0 时加的分。
    public var freshnessBonus = 0.3
    /// 上次播放超过这么多天算"还没怎么听过"。
    public var freshnessStaleDays = 60
    /// 这么多天内（含边界）播放过的不推荐。
    public var recentlyPlayedExclusionDays = 2
    /// 分数不大于此值的不推荐：信号少时条数就少。
    public var minimumScore = 0.15
    /// 重排时每多选一首同艺人的歌，候选分数 × 此值（0...1）。
    public var sameArtistDecay = 0.7
    /// 重排时每多选一首同专辑的歌，候选分数 × 此值（0...1）。
    public var sameAlbumDecay = 0.85
    /// 每位艺人最多几首（小于 1 时按 1 处理）。
    public var maxTracksPerArtist = 3

    public init() {}
}

// MARK: - 结果

/// 一首推荐曲目的理由：取分数贡献最大的来源。`isFresh` 为新鲜度加成生效（还没怎么听过）。
public enum RecommendationReason: Sendable, Hashable {
    /// 收听日志："你常听 X"。
    case listening(artistName: String, isFresh: Bool)
    /// 收藏："你收藏过 X 的歌"。
    case favorite(artistName: String, isFresh: Bool)
    /// 本机歌单："你的歌单里有 X 的歌"。
    case playlist(artistName: String, isFresh: Bool)
    /// 搜索："你搜索过「词」"（带来加分的最近一次搜索词）。
    case search(query: String, isFresh: Bool)
    /// 识曲："你识别过 X 的《歌名》"（该艺人最近一次识曲的歌名）。
    case recognition(artistName: String, title: String, isFresh: Bool)
    /// 流派："你常听的流派：G"。
    case genre(name: String, isFresh: Bool)
    /// 资料库统计："你在资料库里常听 X"。
    case libraryStats(artistName: String, isFresh: Bool)

    /// 对应的信号来源；流派理由综合多种来源，为 `nil`。
    public var source: PreferenceSource? {
        switch self {
        case .listening: .listening
        case .favorite: .favorite
        case .playlist: .playlist
        case .search: .search
        case .recognition: .recognition
        case .libraryStats: .libraryStats
        case .genre: nil
        }
    }

    /// 新鲜度加成是否生效（这首歌还没怎么听过）。
    public var isFresh: Bool {
        switch self {
        case let .listening(_, isFresh), let .favorite(_, isFresh), let .playlist(_, isFresh),
             let .search(_, isFresh), let .recognition(_, _, isFresh), let .genre(_, isFresh),
             let .libraryStats(_, isFresh):
            isFresh
        }
    }

    /// 中文说明；新鲜度加成生效时末尾加"（还没怎么听过）"。名字与中文之间的空格见 ``ReasonText``。
    public var message: String {
        let base = switch self {
        case let .listening(name, _): ReasonText.join("你常听", name)
        case let .favorite(name, _): ReasonText.join("你收藏过", name, "的歌")
        case let .playlist(name, _): ReasonText.join("你的歌单里有", name, "的歌")
        case let .search(query, _): "你搜索过「\(query)」"
        case let .recognition(name, title, _): ReasonText.join("你识别过", name, "的《\(title)》")
        case let .genre(name, _): "你常听的流派：\(name)"
        case let .libraryStats(name, _): ReasonText.join("你在资料库里常听", name)
        }
        return isFresh ? base + "（还没怎么听过）" : base
    }
}

/// 一首推荐曲目。
public struct GuessYouLikeItem: Sendable, Hashable, Identifiable {
    /// 资料库曲目。
    public var track: RuleTrack
    /// 偏好分（多样性重排前）。
    public var score: Double
    public var reason: RecommendationReason

    public init(track: RuleTrack, score: Double, reason: RecommendationReason) {
        self.track = track
        self.score = score
        self.reason = reason
    }

    /// 结果内唯一（按 `preferredKey` 去重）。
    public var id: String { track.ref.preferredKey }
}

/// 没有任何推荐时的原因。
public enum GuessYouLikeUnavailableReason: Sendable, Hashable {
    /// 资料库里没有资料库曲目。
    case emptyLibrary
    /// 信号太少：没有曲目的分数超过 ``GuessYouLikeConfig/minimumScore``。
    case insufficientSignals

    /// 中文说明。
    public var message: String {
        switch self {
        case .emptyLibrary: "资料库里还没有歌曲，加一些歌后这里会推荐你可能喜欢的。"
        case .insufficientSignals: "多听几首、收藏或搜索一些歌后，这里会推荐更多。"
        }
    }
}

/// ``GuessYouLikeRanker/rank(profile:library:now:limit:)`` 的结果。
public struct GuessYouLikeResult: Sendable, Hashable {
    /// 推荐曲目（已重排），最多 `limit` 首；信号少时条数少，可能为空。
    public var items: [GuessYouLikeItem]
    /// `items` 为空时的原因；有推荐时为 `nil`。
    public var unavailableReason: GuessYouLikeUnavailableReason?

    public init(items: [GuessYouLikeItem], unavailableReason: GuessYouLikeUnavailableReason?) {
        self.items = items
        self.unavailableReason = unavailableReason
    }
}

// MARK: - 排序

/// "猜你喜欢"排序：按 ``PreferenceProfile`` 给资料库曲目打分，做多样性重排，每首附一个推荐理由。
///
/// - 只用资料库曲目（``RuleTrack/isLibraryItem``）做候选，同一 `preferredKey` 只取第一首；最近
///   ``GuessYouLikeConfig/recentlyPlayedExclusionDays`` 天内播放过的（画像的播放时间或资料库上次播放时间）不推荐。
/// - "还没怎么听过"：已知的最近播放时间超过 ``GuessYouLikeConfig/freshnessStaleDays`` 天；
///   不知道播放时间时看资料库播放次数为 0 或未知。
/// - 重排：贪心，每次取调整分最高的一首：分数 × sameArtistDecay^(已选同艺人首数) × sameAlbumDecay^(已选同专辑首数)，
///   每位艺人最多 ``GuessYouLikeConfig/maxTracksPerArtist`` 首；同分按 `preferredKey` 升序，结果确定。
/// - 同步纯函数，资料库线性扫描一遍（排序除外）。`library` 应与生成画像时的资料库一致。
public struct GuessYouLikeRanker: Sendable {
    public var config: GuessYouLikeConfig

    public init(config: GuessYouLikeConfig = GuessYouLikeConfig()) {
        self.config = config
    }

    /// - Parameter limit: 最多几首（小于 1 时按 1 处理）。
    public func rank(profile: PreferenceProfile, library: [RuleTrack], now: Date, limit: Int = 50) -> GuessYouLikeResult {
        var names = PreferenceNames()
        var seen = Set<String>()
        var candidates: [Candidate] = []
        var hasLibraryItem = false
        let exclusion = Double(config.recentlyPlayedExclusionDays) * 86_400
        let stale = Double(config.freshnessStaleDays) * 86_400

        for track in library where track.isLibraryItem {
            hasLibraryItem = true
            // 泛化流派在画像里没有亲和度，这里不必再排除。
            let keys = names.keys(for: track, ignoredGenres: [])
            guard seen.insert(keys.track).inserted else { continue }
            let lastPlayed = Self.later(profile.recentlyPlayed[keys.track], track.lastPlayedDate)
            if let lastPlayed, now.timeIntervalSince(lastPlayed) <= exclusion { continue }

            let artist = keys.artist.flatMap { profile.artistAffinity[$0] } ?? 0
            var genre = 0.0
            var genreKey: String?
            for key in keys.genres {
                if let value = profile.genreAffinity[key], value > genre {
                    genre = value
                    genreKey = key
                }
            }
            let album = keys.album.flatMap { profile.albumAffinity[$0] } ?? 0
            let positiveTrack = profile.trackSources[keys.track]?.total ?? 0
            let skip = profile.skippedTracks[keys.track] ?? 0
            let littlePlayed = lastPlayed.map { now.timeIntervalSince($0) > stale } ?? ((track.playCount ?? 0) == 0)
            let isFresh = littlePlayed && (artist > 0 || genre > 0)

            var score = config.artistWeight * artist + config.genreWeight * genre + config.albumWeight * album
            score += config.trackWeight * positiveTrack - config.skipPenaltyWeight * skip
            if isFresh { score += config.freshnessBonus }
            guard score > config.minimumScore else { continue }
            candidates.append(Candidate(
                track: track, keys: keys, score: score, isFresh: isFresh, genreKey: genreKey, genreScore: genre
            ))
        }
        guard hasLibraryItem else { return GuessYouLikeResult(items: [], unavailableReason: .emptyLibrary) }

        let items = diversify(candidates, limit: max(1, limit)).map { candidate in
            GuessYouLikeItem(track: candidate.track, score: candidate.score, reason: reason(for: candidate, profile: profile))
        }
        return GuessYouLikeResult(items: items, unavailableReason: items.isEmpty ? .insufficientSignals : nil)
    }
}

extension GuessYouLikeRanker {
    fileprivate struct Candidate {
        let track: RuleTrack
        let keys: PreferenceTrackKeys
        let score: Double
        let isFresh: Bool
        /// 亲和度最大的流派。
        let genreKey: String?
        let genreScore: Double
    }

    fileprivate static func later(_ a: Date?, _ b: Date?) -> Date? {
        switch (a, b) {
        case let (a?, b?): max(a, b)
        case let (a?, nil): a
        case let (nil, b?): b
        case (nil, nil): nil
        }
    }

    /// 贪心重排。调整分不超过原分，按原分降序扫描时，原分已低于当前最佳调整分就可以停。
    fileprivate func diversify(_ candidates: [Candidate], limit: Int) -> [Candidate] {
        let sorted = candidates.sorted { $0.score != $1.score ? $0.score > $1.score : $0.keys.track < $1.keys.track }
        let perArtist = max(1, config.maxTracksPerArtist)
        var done = [Bool](repeating: false, count: sorted.count)
        var artistCounts: [String: Int] = [:]
        var albumCounts: [String: Int] = [:]
        var picked: [Candidate] = []
        var start = 0
        while picked.count < limit {
            while start < sorted.count, done[start] { start += 1 }
            var best: Int?
            var bestValue = 0.0
            var index = start
            while index < sorted.count {
                let candidate = sorted[index]
                if best != nil, candidate.score < bestValue { break }
                if !done[index] {
                    let artistCount = candidate.keys.artist.map { artistCounts[$0] ?? 0 } ?? 0
                    if artistCount >= perArtist {
                        done[index] = true // 该艺人已满，之后也不会再选
                    } else {
                        let albumCount = candidate.keys.album.map { albumCounts[$0] ?? 0 } ?? 0
                        let value = candidate.score * pow(config.sameArtistDecay, Double(artistCount))
                            * pow(config.sameAlbumDecay, Double(albumCount))
                        let better = best.map { current in
                            value > bestValue || (value == bestValue && candidate.keys.track < sorted[current].keys.track)
                        } ?? true
                        if better {
                            best = index
                            bestValue = value
                        }
                    }
                }
                index += 1
            }
            guard let chosen = best else { break }
            done[chosen] = true
            let candidate = sorted[chosen]
            picked.append(candidate)
            if let artist = candidate.keys.artist { artistCounts[artist, default: 0] += 1 }
            if let album = candidate.keys.album { albumCounts[album, default: 0] += 1 }
        }
        return picked
    }

    /// 理由：按来源比较 艺人 × artistWeight + 专辑 × albumWeight + 曲目 × trackWeight 的贡献，
    /// 再与 流派 × genreWeight 比较，取最大（并列取 ``PreferenceSource`` 声明顺序靠前的，流派最后）。
    fileprivate func reason(for candidate: Candidate, profile: PreferenceProfile) -> RecommendationReason {
        let keys = candidate.keys
        let fresh = candidate.isFresh
        let artistName = keys.artist.flatMap { profile.artistNames[$0] } ?? PreferenceNames.display(candidate.track.artistName)
        let searchTerm = keys.artist.flatMap { profile.searchQueryByArtist[$0] } ?? profile.searchQueryByTrack[keys.track]
        let recognizedTitle = keys.artist.flatMap { profile.recognitionByArtist[$0] } ?? profile.recognitionByTrack[keys.track]
        let artistSources = keys.artist.flatMap { profile.artistSources[$0] } ?? SourceWeights()
        let albumSources = keys.album.flatMap { profile.albumSources[$0] } ?? SourceWeights()
        let trackSources = profile.trackSources[keys.track] ?? SourceWeights()

        var best: PreferenceSource?
        var bestValue = 0.0
        for source in PreferenceSource.allCases {
            if source == .search, searchTerm == nil { continue }
            if source == .recognition, recognizedTitle == nil { continue }
            let value = config.artistWeight * artistSources[source] + config.albumWeight * albumSources[source]
                + config.trackWeight * trackSources[source]
            if value > bestValue {
                best = source
                bestValue = value
            }
        }
        if let genreKey = candidate.genreKey, config.genreWeight * candidate.genreScore > bestValue {
            return .genre(name: profile.genreNames[genreKey] ?? genreKey, isFresh: fresh)
        }
        switch best {
        case .listening: return .listening(artistName: artistName, isFresh: fresh)
        case .favorite: return .favorite(artistName: artistName, isFresh: fresh)
        case .playlist: return .playlist(artistName: artistName, isFresh: fresh)
        case .search: return .search(query: searchTerm ?? artistName, isFresh: fresh)
        case .recognition:
            return .recognition(artistName: artistName, title: recognizedTitle ?? candidate.track.title, isFresh: fresh)
        case .libraryStats, nil: return .libraryStats(artistName: artistName, isFresh: fresh)
        }
    }
}
