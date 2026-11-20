import Foundation

// MARK: - 流派组

/// 天气映射用的流派组：同一流派常见的英文与中文 Apple Music 写法（含几个常见子流派）。
///
/// 按 ``PreferenceProfile/nameKey(_:)`` 完全相等比较（不区分大小写与全半角），不做包含匹配，所以子流派要在
/// 这里单独列出。各组之间的名字互不重复。"Music" / "音乐" 这类笼统流派不在任何组里。
public enum WeatherGenre: String, Codable, Sendable, Hashable, CaseIterable {
    case pop
    case rock
    case heavyRock
    case alternative
    case indie
    case hipHop
    case rnbSoul
    case electronic
    case dance
    case jazz
    case blues
    case classical
    case singerSongwriter
    case folk
    case country
    case soundtrack
    case ambient
    case lofi
    case easyListening
    case latin

    /// 这一组的流派名。
    public var names: [String] {
        switch self {
        case .pop: ["Pop", "流行", "流行音乐", "Mandopop", "华语流行", "国语流行", "Cantopop", "粤语流行", "K-Pop", "J-Pop"]
        case .rock: ["Rock", "摇滚", "摇滚乐", "Soft Rock", "软摇滚"]
        case .heavyRock: ["Hard Rock", "硬摇滚", "Metal", "金属", "Heavy Metal", "重金属", "Punk", "朋克"]
        case .alternative: ["Alternative", "另类音乐", "另类"]
        case .indie: ["Indie", "独立", "独立音乐", "Indie Pop", "独立流行", "Indie Rock", "独立摇滚"]
        case .hipHop: ["Hip-Hop/Rap", "嘻哈/说唱", "Hip-Hop", "嘻哈", "Rap", "说唱"]
        case .rnbSoul: ["R&B/Soul", "R&B/灵魂乐", "R&B", "Soul", "灵魂乐", "节奏布鲁斯"]
        case .electronic: ["Electronic", "电子音乐", "电子", "Electronica"]
        case .dance: ["Dance", "舞曲", "House", "Techno", "EDM"]
        case .jazz: ["Jazz", "爵士乐", "爵士", "Vocal Jazz", "Smooth Jazz", "Contemporary Jazz"]
        case .blues: ["Blues", "布鲁斯", "蓝调"]
        case .classical: ["Classical", "古典", "古典音乐", "Piano", "钢琴"]
        case .singerSongwriter: ["Singer/Songwriter", "创作歌手", "唱作人"]
        case .folk: ["Folk", "民谣", "Americana"]
        case .country: ["Country", "乡村音乐", "乡村"]
        case .soundtrack: ["Soundtrack", "原声带", "原声", "影视原声"]
        case .ambient: ["Ambient", "氛围", "氛围音乐", "New Age", "新世纪", "新世纪音乐"]
        case .lofi: ["Lo-Fi", "Lofi", "低保真", "Chill", "Chillout", "Downtempo"]
        case .easyListening: ["Easy Listening", "轻音乐", "Instrumental", "器乐", "纯音乐", "Lounge"]
        case .latin: ["Latin", "拉丁", "拉丁音乐", "Reggae", "雷鬼", "Reggaeton"]
        }
    }

    /// 流派名所属的组；不在任何组里（含笼统流派）为 nil。
    public init?(genreName: String) {
        guard let genre = Self.lookup[PreferenceProfile.nameKey(genreName)] else { return nil }
        self = genre
    }

    private static let lookup: [String: WeatherGenre] = Dictionary(
        allCases.flatMap { genre in genre.names.map { (PreferenceProfile.nameKey($0), genre) } },
        uniquingKeysWith: { first, _ in first }
    )
}

/// 对照表里的一项：某个情境下一个流派组的加减权，-1...1（1 最适合，-1 最不适合；表里没有的流派为 0）。
public struct WeatherGenreWeight: Sendable, Hashable {
    public let genre: WeatherGenre
    public let weight: Double

    public init(genre: WeatherGenre, weight: Double) {
        self.genre = genre
        self.weight = weight
    }
}

// MARK: - 用户的天气习惯（FR-WX-10 预留）

/// 用户自己在某个情境下的收听习惯：各流派、艺人的播放次数与这个情境下的收听记录总数。
///
/// 次数的键按 ``PreferenceProfile/nameKey(_:)`` 归并（初始化时合并同键的写法，丢掉空名与非正次数）。
/// 一首歌带几个流派时每个流派各记一次，所以流派次数之和可以大于 ``totalRecords``。
public struct WeatherHabit: Codable, Equatable, Sendable {
    public let scene: WeatherScene
    /// 流派键 → 播放次数。
    public let genrePlayCounts: [String: Int]
    /// 艺人键 → 播放次数。
    public let artistPlayCounts: [String: Int]
    /// 这个情境下的收听记录总数，与 ``WeatherMappingConfig/habitMinimumRecords`` 比较。
    public let totalRecords: Int

    public init(scene: WeatherScene, genrePlayCounts: [String: Int], artistPlayCounts: [String: Int], totalRecords: Int) {
        self.scene = scene
        self.genrePlayCounts = Self.merged(genrePlayCounts)
        self.artistPlayCounts = Self.merged(artistPlayCounts)
        self.totalRecords = totalRecords
    }

    private static func merged(_ counts: [String: Int]) -> [String: Int] {
        var result: [String: Int] = [:]
        for (name, count) in counts where count > 0 {
            let key = PreferenceProfile.nameKey(name)
            if !key.isEmpty { result[key, default: 0] += count }
        }
        return result
    }
}

// MARK: - 映射

/// ``WeatherMapping`` 的参数。默认值即推荐（猜你喜欢、每日推荐）用的产品默认。
public struct WeatherMappingConfig: Sendable, Hashable {
    /// 调整幅度上限：占原分数绝对值的比例（0.2 即 ±20%），按 0...1 处理。
    public var maximumAdjustment = 0.2
    /// 这个情境下的收听记录不少于这么多条时，以用户习惯为主。
    public var habitMinimumRecords = 30
    /// 以用户习惯为主时习惯所占比重（0...1），其余给对照表：默认 习惯 : 对照表 = 0.7 : 0.3。
    public var habitWeight = 0.7
    /// 亲和度不低于此值才算“受天气影响较大”、写推荐理由。亲和度 0.5 即天气加分达到上限的一半。
    public var reasonMinimumAffinity = 0.5
    /// 不参与习惯统计的笼统流派名（按 ``PreferenceProfile/nameKey(_:)`` 比较），如几乎每首歌都带的 "Music"。
    public var ignoredGenreNames: Set<String> = ["Music", "音乐"]

    public init() {}

    /// 推荐用：±20%。
    public static let recommendation = WeatherMappingConfig()

    /// 情境连续播放用：±40%。
    public static let sceneStream: WeatherMappingConfig = {
        var config = WeatherMappingConfig()
        config.maximumAdjustment = 0.4
        return config
    }()
}

/// 天气映射（FR-WX-02）：情境 → 流派加减权与曲库搜索词，以及据此调整推荐分数、给推荐理由。
///
/// 天气只加一点倾向：调整后的分数 = 原分数 + |原分数| × 上限 × 亲和度，亲和度在 -1...1，
/// 所以调整幅度不超过 |原分数| × 上限（负分时加分让它不那么负，减分让它更负）；原分数为 0 时不变。
public enum WeatherMapping {
    // MARK: 对照表

    /// 情境的流派加减权（手写对照表，冷启动用）。
    public static func genreWeights(for scene: WeatherScene) -> [WeatherGenreWeight] {
        table(scene).map { WeatherGenreWeight(genre: $0.0, weight: $0.1) }
    }

    /// 情境的曲库搜索词（中英都有，每个情境 7 个），用来向曲库补充候选：情境连续播放每轮曲库补充用 3 个（第 0、1 轮各 3 个、
    /// 第 2 轮 1 个），推荐参考天气（FR-WX-02）每次取其中 1 个。前 4 个是最初的一组，后 3 个为情境优先（F4b）补充。
    public static func searchTerms(for scene: WeatherScene) -> [String] {
        switch scene {
        case .rainy: ["雨天", "听雨", "rainy day", "lo-fi", "下雨天", "rain", "雨夜"]
        case .snowy: ["雪天", "下雪", "snowy day", "winter piano", "初雪", "雪花", "snow"]
        case .sunny: ["晴天", "阳光", "sunny day", "feel good", "好天气", "晴朗", "sunshine"]
        case .overcast: ["阴天", "慵懒", "cloudy day", "mellow", "多云", "cloudy", "grey sky"]
        case .foggy: ["雾天", "朦胧", "dreamy", "ambient", "起雾", "迷雾", "fog"]
        case .windy: ["大风天", "起风", "windy day", "road trip", "随风", "风中", "wind"]
        case .muggyNight: ["夏夜", "夏夜晚风", "summer night", "city pop", "晚风", "仲夏夜", "summertime"]
        case .cold: ["冬天", "温暖", "cozy", "warm acoustic", "寒冬", "取暖", "winter"]
        case .earlyMorning: ["清晨", "早安", "morning", "morning coffee", "早晨", "晨光", "sunrise"]
        case .sunset: ["日落", "黄昏", "sunset", "golden hour", "夕阳", "落日", "dusk"]
        case .night: ["深夜", "夜晚", "late night", "midnight", "晚安", "月光", "night"]
        }
    }

    /// 手写对照表。每个情境 1 = 很适合、0.5 = 适合、-0.5 = 不太适合、-1 = 不适合；没列出的流派为 0。
    private static func table(_ scene: WeatherScene) -> [(WeatherGenre, Double)] {
        switch scene {
        case .rainy:
            [(.jazz, 1), (.lofi, 1), (.singerSongwriter, 1), (.rnbSoul, 0.5), (.ambient, 0.5), (.classical, 0.5),
             (.blues, 0.5), (.dance, -1), (.heavyRock, -0.5), (.latin, -0.5)]
        case .snowy:
            [(.classical, 1), (.ambient, 1), (.singerSongwriter, 0.5), (.folk, 0.5), (.jazz, 0.5), (.soundtrack, 0.5),
             (.latin, -1), (.dance, -0.5), (.heavyRock, -0.5)]
        case .sunny:
            [(.pop, 1), (.latin, 1), (.indie, 0.5), (.rock, 0.5), (.dance, 0.5), (.country, 0.5), (.ambient, -0.5)]
        case .overcast:
            [(.alternative, 1), (.indie, 0.5), (.singerSongwriter, 0.5), (.rnbSoul, 0.5), (.lofi, 0.5), (.folk, 0.5),
             (.dance, -0.5), (.latin, -0.5)]
        case .foggy:
            [(.ambient, 1), (.electronic, 0.5), (.classical, 0.5), (.soundtrack, 0.5), (.lofi, 0.5), (.dance, -0.5),
             (.heavyRock, -0.5)]
        case .windy:
            [(.rock, 1), (.heavyRock, 0.5), (.alternative, 0.5), (.soundtrack, 0.5), (.electronic, 0.5),
             (.ambient, -0.5), (.easyListening, -0.5)]
        case .muggyNight:
            [(.rnbSoul, 1), (.latin, 1), (.electronic, 0.5), (.dance, 0.5), (.hipHop, 0.5), (.classical, -0.5),
             (.heavyRock, -0.5)]
        case .cold:
            [(.folk, 1), (.singerSongwriter, 1), (.jazz, 0.5), (.classical, 0.5), (.soundtrack, 0.5), (.latin, -1),
             (.dance, -0.5)]
        case .earlyMorning:
            [(.classical, 1), (.easyListening, 1), (.folk, 0.5), (.singerSongwriter, 0.5), (.ambient, 0.5),
             (.indie, 0.5), (.heavyRock, -1), (.dance, -0.5), (.hipHop, -0.5)]
        case .sunset:
            [(.rnbSoul, 1), (.indie, 1), (.jazz, 0.5), (.lofi, 0.5), (.alternative, 0.5), (.electronic, 0.5),
             (.heavyRock, -0.5)]
        case .night:
            [(.jazz, 1), (.lofi, 1), (.rnbSoul, 0.5), (.ambient, 0.5), (.electronic, 0.5), (.classical, 0.5),
             (.heavyRock, -0.5), (.dance, -0.5)]
        }
    }

    private static let weightsByScene: [WeatherScene: [WeatherGenre: Double]] = Dictionary(
        uniqueKeysWithValues: WeatherScene.allCases.map { scene in
            (scene, Dictionary(table(scene), uniquingKeysWith: { first, _ in first }))
        }
    )

    // MARK: 亲和度

    /// 对照表亲和度（-1...1）：这首歌的流派里在表中出现的各组（同组只算一次）权重取平均；一个都没有为 0。
    public static func tableAffinity(scene: WeatherScene, genreNames: [String]) -> Double {
        let weights = weightsByScene[scene] ?? [:]
        var matched: Set<WeatherGenre> = []
        var total = 0.0
        for name in genreNames {
            guard let genre = WeatherGenre(genreName: name), let weight = weights[genre],
                  matched.insert(genre).inserted
            else { continue }
            total += weight
        }
        return matched.isEmpty ? 0 : total / Double(matched.count)
    }

    /// 习惯亲和度（0...1）：这首歌的流派（取最高）或艺人的播放次数，除以这个情境下播放最多的流派 / 艺人的次数，
    /// 两者取大。笼统流派（``WeatherMappingConfig/ignoredGenreNames``）不参与。不看 `habit.scene` 与记录数。
    public static func habitAffinity(
        _ habit: WeatherHabit,
        genreNames: [String],
        artistName: String?,
        ignoredGenreNames: Set<String> = WeatherMappingConfig().ignoredGenreNames
    ) -> Double {
        let ignored = Set(ignoredGenreNames.map(PreferenceProfile.nameKey))
        let genreCounts = habit.genrePlayCounts.filter { !ignored.contains($0.key) }
        var genre = 0.0
        if let top = genreCounts.values.max(), top > 0 {
            for name in genreNames {
                if let count = genreCounts[PreferenceProfile.nameKey(name)] {
                    genre = max(genre, Double(count) / Double(top))
                }
            }
        }
        var artist = 0.0
        if let artistName, let top = habit.artistPlayCounts.values.max(), top > 0,
           let count = habit.artistPlayCounts[PreferenceProfile.nameKey(artistName)] {
            artist = Double(count) / Double(top)
        }
        return max(genre, artist)
    }

    /// 这首歌与情境的亲和度（-1...1）。
    ///
    /// `habit` 是这个情境的习惯、且记录不少于 ``WeatherMappingConfig/habitMinimumRecords`` 条时，
    /// 以习惯为主：习惯 × ``WeatherMappingConfig/habitWeight`` + 对照表 × (1 − habitWeight)；
    /// 否则（含 `habit` 为 nil、是别的情境的习惯）只看对照表。
    public static func affinity(
        scene: WeatherScene,
        genreNames: [String],
        artistName: String? = nil,
        habit: WeatherHabit? = nil,
        config: WeatherMappingConfig = WeatherMappingConfig()
    ) -> Double {
        let table = tableAffinity(scene: scene, genreNames: genreNames)
        guard let habit, habit.scene == scene, habit.totalRecords >= config.habitMinimumRecords else { return table }
        let weight = clamped(config.habitWeight, to: 0...1)
        let habitPart = habitAffinity(
            habit, genreNames: genreNames, artistName: artistName, ignoredGenreNames: config.ignoredGenreNames
        )
        return clamped(weight * habitPart + (1 - weight) * table, to: -1...1)
    }

    // MARK: 分数

    /// 调整后的分数：`score + |score| × maximumAdjustment × affinity`。
    ///
    /// `affinity` 按 -1...1、`maximumAdjustment` 按 0...1 处理（NaN 当 0）；`score` 不是有限值时原样返回。
    public static func adjustedScore(_ score: Double, affinity: Double, maximumAdjustment: Double) -> Double {
        guard score.isFinite else { return score }
        let cap = clamped(maximumAdjustment, to: 0...1)
        return score + abs(score) * cap * clamped(affinity, to: -1...1)
    }

    /// 按情境与这首歌的流派（及艺人、习惯）调整分数，幅度上限为 ``WeatherMappingConfig/maximumAdjustment``。
    public static func adjustedScore(
        _ score: Double,
        scene: WeatherScene,
        genreNames: [String],
        artistName: String? = nil,
        habit: WeatherHabit? = nil,
        config: WeatherMappingConfig = WeatherMappingConfig()
    ) -> Double {
        let value = affinity(scene: scene, genreNames: genreNames, artistName: artistName, habit: habit, config: config)
        return adjustedScore(score, affinity: value, maximumAdjustment: config.maximumAdjustment)
    }

    // MARK: 推荐理由

    /// 是否“受天气影响较大”：亲和度为正且不低于 ``WeatherMappingConfig/reasonMinimumAffinity``
    /// （默认 0.5，即天气加分达到上限的一半）。被天气减分、不受影响的歌都不算。
    public static func isStronglyInfluenced(
        affinity: Double,
        config: WeatherMappingConfig = WeatherMappingConfig()
    ) -> Bool {
        affinity > 0 && affinity >= config.reasonMinimumAffinity
    }

    /// 推荐理由文案，如“适合雨天”。
    public static func reasonText(for scene: WeatherScene) -> String {
        "适合\(scene.phraseName)"
    }

    /// 受天气影响较大时的推荐理由（``reasonText(for:)``），否则为 nil。
    public static func reason(
        scene: WeatherScene,
        affinity: Double,
        config: WeatherMappingConfig = WeatherMappingConfig()
    ) -> String? {
        isStronglyInfluenced(affinity: affinity, config: config) ? reasonText(for: scene) : nil
    }

    private static func clamped(_ value: Double, to range: ClosedRange<Double>) -> Double {
        value.isNaN ? 0 : min(max(value, range.lowerBound), range.upperBound)
    }
}
