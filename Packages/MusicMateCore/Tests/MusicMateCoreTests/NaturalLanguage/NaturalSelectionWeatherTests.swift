import Testing
@testable import MusicMateCore

/// FR-WX-06：识别输入里的天气说法、交给模型的天气上下文。
struct NaturalSelectionWeatherTests {
    private func reference(_ text: String) -> NaturalSelectionWeatherReference? {
        NaturalSelectionWeather.reference(in: text)
    }

    @Test func currentWeatherPhrases() {
        let phrases = [
            "现在的天气适合听什么", "现在天气", "今天这种天气来点歌", "今天的天气", "今天天气不错", "今日天气",
            "这种天气听什么好", "这样的天气", "这个天气", "这天气", "此刻的天气", "此时的天气", "外面的天气",
            "窗外的天气", "当前天气", "目前的天气", "眼下的天气", "应景的天气",
            "根据天气推荐几首", "按照天气选歌", "按天气来", "结合天气", "适合天气的歌", "跟着天气走",
            "天气这么好，来点轻快的", "天气这样就听点安静的",
        ]
        for text in phrases {
            #expect(reference(text) == .current, "\(text)")
        }
    }

    @Test func literalScenePhrases() {
        let cases: [(String, WeatherScene)] = [
            ("下雨天听的歌", .rainy), ("雨天", .rainy), ("外面在下雨", .rainy), ("雨夜", .rainy), ("阴雨绵绵", .rainy),
            ("下小雨了", .rainy), ("暴雨", .rainy),
            ("下雪了", .snowy), ("雪天", .snowy), ("雨夹雪", .snowy),
            ("晴天", .sunny), ("大晴天出门", .sunny), ("阳光明媚", .sunny),
            ("阴天", .overcast), ("多云", .overcast),
            ("雾天", .foggy), ("大雾", .foggy), ("雾霾", .foggy),
            ("大风", .windy), ("刮风", .windy),
            ("闷热", .muggyNight),
            ("寒冷", .cold), ("冷天", .cold), ("降温了", .cold), ("今天好冷", .cold),
        ]
        for (text, scene) in cases {
            #expect(reference(text) == .scene(scene), "\(text)")
        }
    }

    /// 几种字面说法同时出现时按情境优先级取一个。
    @Test func severalScenesFollowPriority() {
        #expect(reference("多云转晴") == .scene(.sunny))
        #expect(reference("狂风暴雨") == .scene(.rainy))
        #expect(reference("下雪又降温") == .scene(.snowy))
    }

    @Test func notWeather() {
        let texts = [
            "", "   ", "雨", "晴", "冷", "雪", "雾", "风",
            "流行风格的歌", "宏大风格的配乐", "疯狂风格", "阳光开朗的歌", "阳光一点的歌",
            "来点冷门的歌", "今天冷门一点", "高冷天后", "冷静一下", "这天气氛很好",
            "清晨听的歌", "夜晚", "深夜", "日落时分", "黄昏散步",
            "像《晴天》那样的歌", "《下雨天》", "天气好的时候听的歌", "明天的天气", "秋天阴郁的歌",
        ]
        for text in texts {
            #expect(reference(text) == nil, "\(text)")
        }
    }

    @Test func currentWinsOverLiteral() {
        #expect(reference("今天这种天气，外面在下雨") == .current)
        #expect(reference("下雨天和现在的天气") == .current)
        // 字面说法本身不是“当前天气”。
        #expect(reference("今天这种下雨天") == .scene(.rainy))
    }

    @Test func whitespaceIsIgnored() {
        #expect(reference("现在 的 天气") == .current)
        #expect(reference("下 雨 天") == .scene(.rainy))
    }

    @Test func promptContextHasOnlySceneBandAndDaylight() {
        #expect(NaturalSelectionWeather.promptContext(scene: .rainy, temperatureBand: .cold, isDaylight: false)
            == "当前天气：雨天；体感：冷；现在是夜晚。")
        #expect(NaturalSelectionWeather.promptContext(scene: .cold, temperatureBand: .frigid, isDaylight: true)
            == "当前天气：寒冷；体感：严寒；现在是白天。")
        #expect(NaturalSelectionWeather.promptContext(scene: .sunset, temperatureBand: .comfortable, isDaylight: true)
            == "当前时段：日落时分；体感：舒适；现在是白天。")
    }
}
