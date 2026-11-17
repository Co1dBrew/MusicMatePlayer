import Foundation

// MARK: - 参数

/// ``DailyMixComposer`` 的参数。默认值即产品默认。
///
/// 曲库候选的分数 = 来源优先级（``priority(of:)``）+ 艺人亲和度 × ``artistAffinityWeight``
/// + 流派亲和度（各流派取最大）× ``genreAffinityWeight`` − min(rank × ``rankPenalty``, ``maxRankPenalty``)。
/// 亲和度先除以画像里该维度绝对值的最大值（落在 -1...1），被跳过而为负的艺人会扣分。
public struct DailyMixComposerConfig: Sendable, Hashable {
    /// 资料库歌曲的目标占比（0...1），其余给曲库；一边不够时由另一边补满。
    public var libraryShare = 0.4
    /// 这么多天内（含边界）播放过的不推荐。
    public var recentlyPlayedExclusionDays = 7
    /// 跳过扣分（``PreferenceProfile/skippedTracks``）大于此值的不推荐；默认被跳过过就不推荐。
    public var skippedExclusionThreshold = 0.0
    /// 每位艺人最多几首，资料库与曲库合计（小于 1 时按 1 处理）。
    public var maxTracksPerArtist = 3

    /// 来源优先级：识曲 ≈ 偏好艺人热门 > 搜索词 > 相似艺人 > Apple Music 推荐 > 排行榜。
    public var recognizedArtistPriority = 1.0
    public var artistTopSongsPriority = 1.0
    public var searchTermPriority = 0.8
    public var similarArtistPriority = 0.6
    public var appleMusicRecommendationPriority = 0.45
    public var chartPriority = 0.3

    /// 艺人亲和度（归一化后）的权重。
    public var artistAffinityWeight = 0.4
    /// 流派亲和度（归一化后）的权重。
    public var genreAffinityWeight = 0.2
    /// 在查询结果里每靠后一位扣的分。
    public var rankPenalty = 0.02
    /// rank 扣分的上限。
    public var maxRankPenalty = 0.3

    /// 轻度打散的幅度：排序键 = 位置 + 此值 × [0, 1) 的伪随机数，一首歌大约只和前后几首换位。不大于 0 时不打散。
    public var shuffleStrength = 3.0
    /// 相邻两首是同一艺人时，最多往后看几首，把最近的不同艺人的歌提上来（不大于 0 时不调整）。
    public var artistSpreadLookahead = 4

    public init() {}

    /// 来源优先级（曲库候选的基础分）；资料库来源不参与曲库打分，为 0。
    public func priority(of source: DailyMixSource) -> Double {
        switch source {
        case .library: 0
        case .artistTopSongs: artistTopSongsPriority
        case .similarArtist: similarArtistPriority
        case .searchTerm: searchTermPriority
        case .recognizedArtist: recognizedArtistPriority
        case .appleMusicRecommendation: appleMusicRecommendationPriority
        case .chart: chartPriority
        }
    }
}

// MARK: - 合并

/// 每日推荐的合并：资料库歌曲（"猜你喜欢"的结果）与曲库候选（``DailyMixPlanner`` 各查询的结果）去重、排除、
/// 按配额挑选，再用日键做确定性的轻度打散。
///
/// 1. 去重：按 ``TrackRef/match(_:)``。资料库歌曲按"猜你喜欢"的顺序先放入，曲库候选按分数降序
///    （同分按 rank、再按输入顺序）放入；与已放入的是同一首歌就丢弃，所以两边都有时保留资料库版，曲库重复时保留分高的。
/// 2. 排除：``DailyMixComposerConfig/recentlyPlayedExclusionDays`` 天内播放过的（画像的播放时间或曲目的上次播放时间）、
///    `previousDay` 里的（按 `match`）、被跳过的。画像按 `preferredKey` 记录，这里用每种 ID 各查一次
///    （含被去重掉的同一首歌的 ID），资料库版与曲库版 ID 种类不同也对得上。
/// 3. 配额：`catalogAllowed` 时资料库取 round(目标 × libraryShare) 首、曲库取其余，一边不够由另一边补满；
///    否则只用资料库（曲库候选全部忽略）。每位艺人（``PreferenceProfile/nameKey(_:)``）合计最多
///    maxTracksPerArtist 首，先挑资料库。
/// 4. 顺序：两边各自按挑选顺序轻度打散，再按比例均匀交错，最后把相邻的同艺人歌曲错开。
///    伪随机数的种子由日键算出（``DailyMixDay``，FNV-1a），同一天结果完全相同，不同天顺序不同。
/// 5. 推荐参考天气（可选，FR-WX-02，``RecommendationWeather``）：放入前资料库与曲库候选的分数按情境调整（不超过 ±20%），
///    受天气影响较大的条目带 ``DailyMixItem/weatherReason``；不传（nil）时与 1.3 完全相同。
///
/// 同步纯函数；只用数组与显式排序，不依赖字典 / 集合的遍历顺序，跨进程结果一致。
public struct DailyMixComposer: Sendable {
    public var config: DailyMixComposerConfig

    public init(config: DailyMixComposerConfig = DailyMixComposerConfig()) {
        self.config = config
    }

    /// - Parameters:
    ///   - day: 日键（``DailyMixDay/key(for:calendar:)``），决定打散顺序。
    ///   - local: "猜你喜欢"的结果（资料库歌曲，已排序）。
    ///   - catalog: 曲库候选；`catalogAllowed` 为 `false` 时全部忽略。
    ///   - previousDay: 前一天每日推荐里的曲目，今天不再推荐。
    ///   - note: 原样写入结果。
    ///   - now: 排除最近播放的基准时间，也是 ``DailyMix/generatedAt``。
    ///   - targetCount: 目标首数（小于 1 时按 1 处理）；候选不够时更少。
    ///   - weather: 推荐参考天气；nil（关掉“推荐参考天气”或没有天气）时与不传完全相同。
    ///     有当天天气（`outlook`）时应按 `outlook.scene` 构造。
    ///   - outlook: 当天天气（FR-WX-05，``DailyWeatherOutlook``）。只在 `weather` 也有、且两者情境相同时写入
    ///     ``DailyMix/weather``（页顶说明），保证“多了些适合雨天的歌”与条目的“适合雨天”说的是同一个情境；
    ///     否则不写（关掉“推荐参考天气”时与 1.3 相同）。不影响挑歌与顺序。
    public func compose(
        day: String, local: GuessYouLikeResult, catalog: [DailyMixCandidate], profile: PreferenceProfile,
        previousDay: [TrackRef], catalogAllowed: Bool, note: DailyMixNote?, now: Date, targetCount: Int = 30,
        weather: RecommendationWeather? = nil, outlook: DailyWeatherOutlook? = nil
    ) -> DailyMix {
        let target = max(1, targetCount)

        var pool = EntryPool()
        for item in Self.libraryOrder(local.items, weather: weather) {
            let source = DailyMixSource.library(reasonMessage: item.reason.message)
            pool.add(Entry(track: item.track, source: source, isLibrary: true, weather: weather))
        }
        if catalogAllowed {
            for entry in rankedCatalog(catalog, profile: profile, weather: weather) { pool.add(entry) }
        }

        let window = Double(max(0, config.recentlyPlayedExclusionDays)) * 86_400
        let kept = pool.entries.filter { !isExcluded($0, profile: profile, previousDay: previousDay, now: now, window: window) }
        let library = kept.filter(\.isLibrary)
        let catalogEntries = kept.filter { !$0.isLibrary }

        // 先按份额各挑；一边不够时另一边补满（不够的那边已经挑完，补的只会是另一边）。
        let share = min(1, max(0, config.libraryShare))
        let libraryQuota = catalogAllowed ? Int((Double(target) * share).rounded()) : target
        var picker = Picker(perArtist: max(1, config.maxTracksPerArtist))
        var libraryCursor = 0
        var catalogCursor = 0
        var libraryPicked = picker.take(from: library, cursor: &libraryCursor, count: libraryQuota)
        var catalogPicked = picker.take(from: catalogEntries, cursor: &catalogCursor, count: target - libraryQuota)
        let libraryFill = target - libraryPicked.count - catalogPicked.count
        libraryPicked += picker.take(from: library, cursor: &libraryCursor, count: libraryFill)
        let catalogFill = target - libraryPicked.count - catalogPicked.count
        catalogPicked += picker.take(from: catalogEntries, cursor: &catalogCursor, count: catalogFill)

        var random = SeededRandomNumberGenerator(seed: DailyMixDay.seed(forKey: day))
        let libraryOrder = jittered(libraryPicked, random: &random)
        let catalogOrder = jittered(catalogPicked, random: &random)
        let ordered = spreadArtists(Self.interleave(libraryOrder, catalogOrder))
        let mixWeather = outlook.flatMap { outlook in weather?.scene == outlook.scene ? outlook.mixWeather : nil }
        return DailyMix(day: day, generatedAt: now, items: ordered.map(\.item), note: note, weather: mixWeather)
    }
}

extension DailyMixComposer {
    fileprivate struct Entry {
        let track: RuleTrack
        let source: DailyMixSource
        let isLibrary: Bool
        /// 艺人键；艺人名为空时为 `nil`（不限首数）。
        let artistKey: String?
        /// 自身与被它去重掉的同一首歌的引用，排除时都要查。
        var refs: [TrackRef]
        /// 推荐参考天气给的理由；没有天气或影响不大时为 nil。
        let weatherReason: String?

        init(track: RuleTrack, source: DailyMixSource, isLibrary: Bool, weather: RecommendationWeather? = nil) {
            self.track = track
            self.source = source
            self.isLibrary = isLibrary
            let key = PreferenceProfile.nameKey(track.artistName)
            artistKey = key.isEmpty ? nil : key
            refs = [track.ref]
            weatherReason = weather?.reason(for: track, source: source, baseReason: source.message)
        }

        var item: DailyMixItem {
            DailyMixItem(
                track: track.ref, title: track.title, artistName: track.artistName, albumTitle: track.albumTitle,
                duration: track.duration, isInLibrary: isLibrary || track.ref.libraryId != nil, source: source,
                weatherReason: weatherReason
            )
        }
    }

    /// 按 `match` 去重的条目池：用每种 ID 的键找可能重复的条目，再用 `match` 确认（`.same` 必有一种 ID 相同）。
    fileprivate struct EntryPool {
        private(set) var entries: [Entry] = []
        private var indicesByKey: [String: [Int]] = [:]

        /// 与已放入的是同一首歌时只记下它的引用（并入下标最小的那条），否则放入。
        mutating func add(_ entry: Entry) {
            let ref = entry.track.ref
            let keys = DailyMixComposer.idKeys(ref)
            var duplicate: Int?
            for key in keys {
                for index in indicesByKey[key] ?? [] where entries[index].track.ref.match(ref) == .same {
                    duplicate = min(duplicate ?? index, index)
                }
            }
            if let duplicate {
                entries[duplicate].refs.append(ref)
                return
            }
            for key in keys { indicesByKey[key, default: []].append(entries.count) }
            entries.append(entry)
        }
    }

    /// 按艺人限额挑选。
    fileprivate struct Picker {
        let perArtist: Int
        private var artistCounts: [String: Int] = [:]

        init(perArtist: Int) {
            self.perArtist = perArtist
        }

        /// 从 `list[cursor...]` 依次挑最多 `count` 首；艺人已满的跳过（名额只减不增，之后也不会再选）。
        mutating func take(from list: [Entry], cursor: inout Int, count: Int) -> [Entry] {
            var picked: [Entry] = []
            while picked.count < count, cursor < list.count {
                let entry = list[cursor]
                cursor += 1
                if let artist = entry.artistKey {
                    let used = artistCounts[artist, default: 0]
                    guard used < perArtist else { continue }
                    artistCounts[artist] = used + 1
                }
                picked.append(entry)
            }
            return picked
        }
    }

    /// 一个引用的每种 ID 各自的键（格式同 ``TrackRef/preferredKey``）。`match` 为 `.same` 的两个引用至少有一个键相同。
    static func idKeys(_ ref: TrackRef) -> [String] {
        [TrackRef(isrc: ref.isrc), TrackRef(catalogId: ref.catalogId), TrackRef(libraryId: ref.libraryId)]
            .compactMap { $0?.preferredKey }
    }

    /// 曲库候选的分数（公式见 ``DailyMixComposerConfig``），即 ``compose(day:local:catalog:profile:previousDay:catalogAllowed:note:now:targetCount:)``
    /// 给曲库候选排序用的分数；``PersonalStreamCandidate/from(_:profile:config:)`` 也用它。
    public static func catalogScore(
        _ candidate: DailyMixCandidate, profile: PreferenceProfile, config: DailyMixComposerConfig = DailyMixComposerConfig()
    ) -> Double {
        catalogScore(candidate, profile: profile, config: config, scales: AffinityScales(profile))
    }

    /// 画像里艺人、流派亲和度绝对值的最大值（归一化的分母）；取最大值与遍历顺序无关，结果确定。
    struct AffinityScales {
        let artist: Double
        let genre: Double

        init(_ profile: PreferenceProfile) {
            artist = profile.artistAffinity.values.reduce(0) { max($0, abs($1)) }
            genre = profile.genreAffinity.values.reduce(0) { max($0, abs($1)) }
        }
    }

    /// 同 ``catalogScore(_:profile:config:)``，归一化分母由调用方预先算好（一批候选只算一次）。
    static func catalogScore(
        _ candidate: DailyMixCandidate, profile: PreferenceProfile, config: DailyMixComposerConfig, scales: AffinityScales
    ) -> Double {
        var score = config.priority(of: candidate.source)
        let artistKey = PreferenceProfile.nameKey(candidate.track.artistName)
        if scales.artist > 0, !artistKey.isEmpty, let affinity = profile.artistAffinity[artistKey] {
            score += config.artistAffinityWeight * affinity / scales.artist
        }
        if scales.genre > 0 {
            var genre: Double?
            for name in candidate.track.genreNames {
                if let value = profile.genreAffinity[PreferenceProfile.nameKey(name)] { genre = max(genre ?? value, value) }
            }
            if let genre { score += config.genreAffinityWeight * genre / scales.genre }
        }
        score -= min(config.maxRankPenalty, config.rankPenalty * Double(max(0, candidate.rank)))
        return score
    }

    /// 资料库歌曲放入的顺序：没有天气时即"猜你喜欢"的顺序。有天气时按调整后的分数重排（同分保持原顺序）；
    /// 调整的底是沿"猜你喜欢"顺序的分数累计最小值——那个顺序已含同艺人 / 同专辑衰减（与原分数不同序），用累计最小值
    /// 时亲和度为 0 的歌相对顺序不变，天气只让歌前后挪一点（不超过 ±20%）。
    fileprivate static func libraryOrder(_ items: [GuessYouLikeItem], weather: RecommendationWeather?) -> [GuessYouLikeItem] {
        guard let weather else { return items }
        var running = Double.infinity
        let keys = items.map { item in
            running = min(running, item.score)
            return weather.adjustedScore(running, for: item.track)
        }
        return items.indices.sorted { keys[$0] != keys[$1] ? keys[$0] > keys[$1] : $0 < $1 }.map { items[$0] }
    }

    /// 曲库候选打分后按分数降序（同分按 rank、再按输入顺序）；有天气时分数先按情境调整。
    fileprivate func rankedCatalog(
        _ candidates: [DailyMixCandidate], profile: PreferenceProfile, weather: RecommendationWeather?
    ) -> [Entry] {
        let scales = AffinityScales(profile)
        let scored = candidates.enumerated().map { index, candidate in
            let score = Self.catalogScore(candidate, profile: profile, config: config, scales: scales)
            return (
                entry: Entry(track: candidate.track, source: candidate.source, isLibrary: false, weather: weather),
                score: weather?.adjustedScore(score, for: candidate.track) ?? score,
                rank: max(0, candidate.rank), index: index
            )
        }
        return scored.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.rank != b.rank { return a.rank < b.rank }
            return a.index < b.index
        }.map { $0.entry }
    }

    fileprivate func isExcluded(
        _ entry: Entry, profile: PreferenceProfile, previousDay: [TrackRef], now: Date, window: TimeInterval
    ) -> Bool {
        if let played = entry.track.lastPlayedDate, now.timeIntervalSince(played) <= window { return true }
        for ref in entry.refs {
            for key in Self.idKeys(ref) {
                if let played = profile.recentlyPlayed[key], now.timeIntervalSince(played) <= window { return true }
                if let penalty = profile.skippedTracks[key], penalty > config.skippedExclusionThreshold { return true }
            }
            if previousDay.contains(where: { $0.match(ref) == .same }) { return true }
        }
        return false
    }

    /// 轻度打散：排序键 = 位置 + shuffleStrength × 伪随机数，同键按原位置。
    fileprivate func jittered(_ entries: [Entry], random: inout SeededRandomNumberGenerator) -> [Entry] {
        guard config.shuffleStrength > 0, entries.count > 1 else { return entries }
        let keys = entries.indices.map { Double($0) + config.shuffleStrength * random.nextUnit() }
        return entries.indices.sorted { keys[$0] != keys[$1] ? keys[$0] < keys[$1] : $0 < $1 }.map { entries[$0] }
    }

    /// 按比例均匀交错：一边第 i 首（共 n 首）的理想位置为 (i + 0.5) / n，按理想位置合并，相同时资料库在前。
    fileprivate static func interleave(_ library: [Entry], _ catalog: [Entry]) -> [Entry] {
        var result: [Entry] = []
        result.reserveCapacity(library.count + catalog.count)
        var i = 0
        var j = 0
        while i < library.count || j < catalog.count {
            let takeLibrary = j >= catalog.count
                || (i < library.count && (2 * i + 1) * catalog.count <= (2 * j + 1) * library.count)
            if takeLibrary {
                result.append(library[i])
                i += 1
            } else {
                result.append(catalog[j])
                j += 1
            }
        }
        return result
    }

    /// 相邻两首是同一艺人时，从后面 artistSpreadLookahead 首里取最近的不同艺人的一首提前；找不到就保持原样。
    fileprivate func spreadArtists(_ entries: [Entry]) -> [Entry] {
        let lookahead = config.artistSpreadLookahead
        guard lookahead > 0 else { return entries }
        var remaining = entries
        var result: [Entry] = []
        result.reserveCapacity(entries.count)
        while !remaining.isEmpty {
            var pick = 0
            if let previous = result.last?.artistKey, remaining[0].artistKey == previous {
                let end = min(remaining.count, lookahead + 1)
                pick = (1..<end).first { remaining[$0].artistKey != previous } ?? 0
            }
            result.append(remaining.remove(at: pick))
        }
        return result
    }
}
