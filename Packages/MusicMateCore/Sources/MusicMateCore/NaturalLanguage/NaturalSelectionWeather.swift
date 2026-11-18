import Foundation

// MARK: - 自然语言选曲理解天气（FR-WX-06）

/// 输入里的天气说法（``NaturalSelectionWeather/reference(in:)``）。
public enum NaturalSelectionWeatherReference: Sendable, Hashable {
    /// 指代现在 / 今天的实际天气（“现在的天气”“今天这种天气”）：要用当前天气；没有天气数据时 App 提示设置天气位置。
    case current
    /// 字面的天气说法（“下雨天”→ 雨天）：没有天气数据时按字面理解，照常可用。
    case scene(WeatherScene)
}

/// 自然语言选曲理解天气（FR-WX-06）：识别输入里的天气说法，生成交给端上模型的天气上下文。
/// 纯函数；输入原文只在调用里用一次，不记录、不保存。
///
/// 识别前先去掉空白和《》里的内容（歌名《晴天》《下雨天》不是天气），再把含天气字眼的非天气词（``decoys``：
/// 风格、冷门、冷静、高冷、气氛等）换成分隔符。然后：
/// - 指代当前天气（``NaturalSelectionWeatherReference/current``）：“天气”前紧挨着 ``currentPrefixes``（中间可隔一个“的”：
///   现在的天气、今天这种天气、此刻的天气、外面的天气、当前天气、应景的天气…），或紧挨着 ``currentConnectors``
///   （根据天气、适合天气…），或“天气”后紧跟 ``currentFollowers``（天气这么好）。
///   不收：单说“天气”（“天气好的时候听的歌”是泛指）、昨天 / 明天的天气、单说“应景”（节日也说应景）。
/// - 字面说法（``NaturalSelectionWeatherReference/scene(_:)``）：``scenePhrases`` 里的词；单字（雨、雪、晴、阴、雾、风、冷）
///   不算，阳光、清晨、黄昏、日落、夜晚、深夜这类心情、时段词不算（模型自己能理解）。几种同时出现时按
///   ``WeatherScene/priorityOrder`` 取一个（“多云转晴”→ 晴天，“狂风暴雨”→ 雨天）。
/// - 两种都有时取 ``NaturalSelectionWeatherReference/current``。
public enum NaturalSelectionWeather {
    /// 输入里的天气说法；没有时为 nil。规则见类型说明。
    public static func reference(in text: String) -> NaturalSelectionWeatherReference? {
        let normalized = normalize(text)
        guard !normalized.isEmpty else { return nil }
        if refersToCurrentWeather(normalized) { return .current }
        return literalScene(in: normalized).map { .scene($0) }
    }

    /// 交给端上模型的天气上下文，如“当前天气：雨天；体感：冷；现在是夜晚。”。
    /// 只含情境、温度带、昼夜，不含地点、坐标与具体数值；清晨、日落时分、夜晚这类时段情境写“当前时段”。
    public static func promptContext(scene: WeatherScene, temperatureBand: TemperatureBand, isDaylight: Bool) -> String {
        let label = timeOfDayScenes.contains(scene) ? "当前时段" : "当前天气"
        return "\(label)：\(scene.displayName)；体感：\(temperatureBand.displayName)；现在是\(isDaylight ? "白天" : "夜晚")。"
    }

    // MARK: 说法清单

    /// 紧挨在“天气”前（中间可隔一个“的”）表示“现在 / 今天这个天气”的词。
    static let currentPrefixes = [
        "现在", "今天", "今日", "此刻", "此时", "当前", "目前", "眼下", "当下",
        "外面", "外头", "窗外", "这", "这种", "这样", "这个", "应景",
    ]

    /// 紧挨在“天气”前、表示“按眼下的天气来选”的词。
    static let currentConnectors = [
        "根据", "按照", "按", "结合", "配合", "跟着", "随着", "跟", "看", "适合", "符合", "贴合",
    ]

    /// 紧跟在“天气”后、指着眼下天气说的词（“天气这么好”）。
    static let currentFollowers = ["这么", "这样", "如此"]

    /// 字面的天气说法。
    static let scenePhrases: [(scene: WeatherScene, phrases: [String])] = [
        (.rainy, ["下雨", "雨天", "雨夜", "阴雨", "小雨", "大雨", "暴雨", "雷雨", "阵雨", "细雨", "毛毛雨", "梅雨", "雨季"]),
        (.snowy, ["下雪", "雪天", "雪夜", "小雪", "大雪", "暴雪", "雨夹雪", "飘雪"]),
        (.sunny, ["晴天", "晴朗", "天晴", "放晴", "转晴", "晴空", "艳阳", "阳光明媚", "出太阳", "大太阳"]),
        (.overcast, ["阴天", "多云"]),
        (.foggy, ["雾天", "大雾", "浓雾", "起雾", "雾霾", "雾蒙蒙"]),
        (.windy, ["大风", "刮风", "狂风", "风很大", "风好大"]),
        (.muggyNight, ["闷热", "桑拿天"]),
        (.cold, ["寒冷", "冷天", "天冷", "天很冷", "天好冷", "降温", "严寒", "寒潮", "寒冬"]),
    ]

    /// 含天气字眼、但说的不是天气的词，识别前换成分隔符：
    /// “宏大风格”里的“大风”、“今天冷门”“今天冷静”里的“天冷”、“高冷天后”里的“冷天”、“这天气氛”里的“天气”。
    static let decoys = ["风格", "冷门", "冷静", "高冷", "冷清", "冷漠", "冷酷", "冷淡", "冷笑", "气氛"]

    private static let timeOfDayScenes: Set<WeatherScene> = [.earlyMorning, .sunset, .night]

    // MARK: 识别

    /// 去掉空白与《》里的内容，非天气词换成分隔符。
    static func normalize(_ text: String) -> String {
        var result = text.replacingOccurrences(of: "《[^《》]*》", with: "|", options: .regularExpression)
        result = result.filter { !$0.isWhitespace }
        for decoy in decoys {
            result = result.replacingOccurrences(of: decoy, with: "|")
        }
        return result
    }

    private static func refersToCurrentWeather(_ text: String) -> Bool {
        var searchRange = text.startIndex ..< text.endIndex
        while let found = text.range(of: "天气", range: searchRange) {
            let before = text[..<found.lowerBound]
            if currentConnectors.contains(where: { before.hasSuffix($0) }) { return true }
            let withoutDe = before.hasSuffix("的") ? before.dropLast() : before
            if currentPrefixes.contains(where: { withoutDe.hasSuffix($0) }) { return true }
            let after = text[found.upperBound...]
            if currentFollowers.contains(where: { after.hasPrefix($0) }) { return true }
            searchRange = found.upperBound ..< text.endIndex
        }
        return false
    }

    private static func literalScene(in text: String) -> WeatherScene? {
        let matched = Set(scenePhrases.filter { entry in entry.phrases.contains { text.contains($0) } }.map { $0.scene })
        return WeatherScene.priorityOrder.first(where: matched.contains)
    }
}
