import Foundation

// MARK: - 相关度

/// 一首歌与情境连续播放所选情境的相关度（F4a 情境优先，PRD FR-WX-04），由
/// ``classify(_:scene:affinity:sceneSearchTerm:scenePlayCount:config:)`` 分级（纯函数）：
///
/// - 强（满足任一）：用这个情境的搜索词从曲库搜来的；用户在这个情境下听过不少于
///   ``WeatherSceneStreamConfig/strongMinimumScenePlays`` 次；歌名或专辑名含这个情境的关键词（``matchesKeyword(_:keywords:)``）。
/// - 中：流派亲和度（``WeatherMapping/affinity(scene:genreNames:artistName:habit:config:)``）不低于
///   ``WeatherSceneStreamConfig/mediumMinimumAffinity``（0.5）。
/// - 负：亲和度不高于 ``WeatherSceneStreamConfig/negativeMaximumAffinity``（−0.5）。
/// - 其余为无（``neutral``）。
///
/// 按 rawValue 比较：负 < 无 < 中 < 强。
public enum WeatherSceneRelevance: Int, Sendable, Hashable, Comparable, CaseIterable {
    /// 负：流派与情境不搭。
    case negative
    /// 无：不强、不中、也不负。
    case neutral
    /// 中：流派适合这个情境。
    case medium
    /// 强：情境搜索词搜来的、在这个情境下常听的、歌名 / 专辑名含情境关键词的。
    case strong

    /// 强或中：计入情境会话"每连续 4 首里至少 3 首"的配额（``WeatherSceneStreamConfig/quotaMinimumRelated``）。
    public var isSceneRelated: Bool { self >= .medium }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// 分级（规则见类型说明）。`sceneSearchTerm` 为空串当没有；`affinity` 不是有限值时当 0。
    public static func classify(
        _ track: RuleTrack,
        scene: WeatherScene,
        affinity: Double,
        sceneSearchTerm: String? = nil,
        scenePlayCount: Int = 0,
        config: WeatherSceneStreamConfig = WeatherSceneStreamConfig()
    ) -> WeatherSceneRelevance {
        let searched = !(sceneSearchTerm?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if searched || scenePlayCount >= max(1, config.strongMinimumScenePlays)
            || matchesKeyword(track, scene: scene, config: config) {
            return .strong
        }
        let affinity = affinity.isFinite ? affinity : 0
        if affinity >= config.mediumMinimumAffinity { return .medium }
        if affinity <= config.negativeMaximumAffinity { return .negative }
        return .neutral
    }

    /// 歌名或专辑名是否含 `scene` 的关键词（``WeatherSceneStreamConfig/keywords(for:)``）。
    public static func matchesKeyword(
        _ track: RuleTrack, scene: WeatherScene, config: WeatherSceneStreamConfig = WeatherSceneStreamConfig()
    ) -> Bool {
        let keywords = config.keywords(for: scene)
        return matchesKeyword(track.title, keywords: keywords) || matchesKeyword(track.albumTitle ?? "", keywords: keywords)
    }

    /// `text` 是否含任一关键词：不分大小写与全角半角。以英文字母或数字开头的关键词要在词首（前一个字符不是英文字母或数字），
    /// 免得 "ice" 配上 "Nice"、"rain" 配上 "Train"（"Rainy"、"Midnight Rain" 照样算）；中文关键词出现在哪里都算。空关键词不算。
    public static func matchesKeyword(_ text: String, keywords: [String]) -> Bool {
        keywords.contains { contains(text, keyword: $0) }
    }

    private static func contains(_ text: String, keyword raw: String) -> Bool {
        let keyword = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = keyword.first else { return false }
        let needsWordStart = isASCIIAlphanumeric(first)
        var from = text.startIndex
        while from < text.endIndex,
              let found = text.range(of: keyword, options: [.caseInsensitive, .widthInsensitive], range: from..<text.endIndex) {
            if !needsWordStart || found.lowerBound == text.startIndex
                || !isASCIIAlphanumeric(text[text.index(before: found.lowerBound)]) {
                return true
            }
            from = text.index(after: found.lowerBound)
        }
        return false
    }

    private static func isASCIIAlphanumeric(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber)
    }
}

// MARK: - 参数

/// 情境连续播放"情境优先"（F4a）的参数：配额、强相关门槛、中 / 负的亲和度界线、各情境的关键词。默认值即产品默认。
/// 只用于情境连续播放（``PersonalStreamScene``）；"猜你喜欢"、每日推荐的"推荐参考天气"（FR-WX-02）不受影响。
public struct WeatherSceneStreamConfig: Sendable, Hashable {
    /// 配额窗口：每连续这么多首里至少 ``quotaMinimumRelated`` 首强 / 中（默认每 4 首至少 3 首）。不大于 0 时不设配额（第一首仍强优先）。
    public var quotaWindow = 4
    /// 配额窗口里至少这么多首强 / 中。不大于 0 时不设配额；大于 ``quotaWindow`` 时按 quotaWindow 算（每首都要强 / 中）。
    public var quotaMinimumRelated = 3
    /// 用户在这个情境下听过（没跳过）不少于这么多次算强相关；小于 1 时按 1 算。
    public var strongMinimumScenePlays = 2
    /// 流派亲和度不低于此值为中。
    public var mediumMinimumAffinity = 0.5
    /// 流派亲和度不高于此值为负。
    public var negativeMaximumAffinity = -0.5
    /// 各情境的歌名 / 专辑名关键词（中英都有，匹配规则见 ``WeatherSceneRelevance/matchesKeyword(_:keywords:)``）；没列的情境没有关键词。
    public var keywords: [WeatherScene: [String]] = WeatherSceneStreamConfig.defaultKeywords

    public init() {}

    /// `scene` 的关键词；没列时为空。
    public func keywords(for scene: WeatherScene) -> [String] {
        keywords[scene] ?? []
    }

    /// 默认关键词表。"月"只取月亮 / 月光 / 月色（免得"岁月"也算夜晚），英文另加 tonight（词首匹配配不上 "night"）。
    public static let defaultKeywords: [WeatherScene: [String]] = [
        .rainy: ["雨", "rain", "storm"],
        .snowy: ["雪", "冬", "snow", "winter"],
        .sunny: ["晴", "阳光", "sun", "summer"],
        .overcast: ["阴", "灰", "cloud", "grey", "gray"],
        .foggy: ["雾", "fog", "mist", "haze"],
        .windy: ["风", "wind"],
        .muggyNight: ["夏", "夜", "summer", "night"],
        .cold: ["冷", "冬", "cold", "winter", "ice"],
        .earlyMorning: ["清晨", "早晨", "早安", "morning", "sunrise", "dawn"],
        .sunset: ["日落", "落日", "黄昏", "夕阳", "sunset", "dusk"],
        .night: ["夜", "晚安", "月亮", "月光", "月色", "night", "tonight", "midnight", "moon"],
    ]
}

// MARK: - 情境播放次数

/// 每首歌在某个情境下的播放次数（强相关的依据之一）。同一首歌按 ``TrackRef/match(_:)`` 认，与会话去重相同。
public struct WeatherScenePlayCounts: Sendable {
    /// 引用 → ``counts`` 的下标。
    private var lookup = TrackRefLookup<Int>()
    private var counts: [Int] = []

    public init() {}

    /// 逐条累加（曲目, 次数）；同一首歌的多条相加。
    public init(_ entries: [(TrackRef, Int)]) {
        for (ref, count) in entries { add(ref, count: count) }
    }

    /// 从收听日志统计 `scene` 下每首歌的播放次数：只算带这个情境、没被跳过（`endReason != .skipped`）的记录，
    /// 与 ``WeatherHabitBuilder`` 统计流派 / 艺人的口径相同。`interval` 不为 nil 时只算 `startAt` 在其中（含两端）的。
    public init(scene: WeatherScene, events: [ListeningEvent], within interval: DateInterval? = nil) {
        for event in events where event.weather?.scene == scene && event.endReason != .skipped {
            if let interval, !interval.contains(event.startAt) { continue }
            add(event.track)
        }
    }

    /// 给这首歌加 `count` 次（不大于 0 时不变）。
    public mutating func add(_ ref: TrackRef, count: Int = 1) {
        guard count > 0 else { return }
        if let position = lookup.value(matching: ref) {
            counts[position] += count
        } else {
            lookup.insert(ref, value: counts.count)
            counts.append(count)
        }
    }

    /// 这首歌的播放次数（ID 种类不同、各自记下的同一首歌合计）；没有记录为 0。
    public func count(for ref: TrackRef) -> Int {
        lookup.values(matching: ref).reduce(0) { $0 + counts[$1] }
    }
}
