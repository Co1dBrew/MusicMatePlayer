import AppIntents
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// Siri、快捷指令的天气意图（PRD FR-WX-14）：“播放适合现在天气的歌”“播放某个情境”“现在的天气适合听什么”的逻辑（假操作记录调用），
/// 情境参数类型与 Core 的对应，等天气刷新的超时，以及构建时提取进 App 包的短语元数据。
@MainActor
struct WeatherIntentsTests {
    // MARK: 播放适合现在天气的歌

    /// E2E-28（Siri 那一半）：对 Siri 说“用 MusicMate 播放适合现在天气的歌” → 开始当前情境的连续播放。
    @Test("E2E-28：Siri 播放适合现在天气的歌 → 开始当前情境的连续播放")
    func playsCurrentScene() async {
        let recorder = WeatherIntentRecorder()
        recorder.lookup = .scene(.rainy)
        let reply = await recorder.runner.playCurrentWeather()
        #expect(recorder.played == [.rainy])
        #expect(recorder.homeCount == 0)
        #expect(reply.code == .playing)
        #expect(String(localized: reply.dialog) == "正在播放：雨天")
        #expect(recorder.logs == ["intent playCurrentWeather: playing"])
    }

    /// 没有设置天气位置：不开播，说明怎么设，回首页（天气卡片引导选城市）。
    @Test func playWithoutLocationExplainsAndGoesHome() async {
        let recorder = WeatherIntentRecorder()
        recorder.lookup = .noLocation
        let reply = await recorder.runner.playCurrentWeather()
        #expect(recorder.played.isEmpty)
        #expect(recorder.homeCount == 1)
        #expect(reply.code == .noLocation)
        #expect(String(localized: reply.dialog) == "还没有设置天气位置，请在首页的天气卡片里选择城市。")
        #expect(recorder.logs == ["intent playCurrentWeather: noLocation"])
    }

    /// 设了位置但取不到天气：同样不开播、回首页，照实说。
    @Test func playWithoutWeatherExplainsAndGoesHome() async {
        let recorder = WeatherIntentRecorder()
        recorder.lookup = .unavailable
        let reply = await recorder.runner.playCurrentWeather()
        #expect(recorder.played.isEmpty)
        #expect(recorder.homeCount == 1)
        #expect(reply.code == .unavailable)
        #expect(String(localized: reply.dialog) == "暂时取不到天气，请稍后再试。")
        #expect(recorder.logs == ["intent playCurrentWeather: unavailable"])
    }

    // MARK: 播放某个情境

    /// 指定情境：直接开播该情境，不查天气。
    @Test func playsGivenScene() {
        let recorder = WeatherIntentRecorder()
        recorder.lookup = .scene(.sunny)
        let reply = recorder.runner.play(.snowy)
        #expect(recorder.played == [.snowy])
        #expect(recorder.lookupCount == 0)
        #expect(recorder.homeCount == 0)
        #expect(String(localized: reply.dialog) == "正在播放：雪天")
        #expect(recorder.logs == ["intent playScene: playing"])
    }

    // MARK: 现在的天气适合听什么

    /// 回答情境名（对话与返回值），不开播、不动界面；日志只有意图名与结果码。
    @Test(arguments: WeatherScene.allCases)
    func suggestionAnswersScene(scene: WeatherScene) async {
        let recorder = WeatherIntentRecorder()
        recorder.lookup = .scene(scene)
        let reply = await recorder.runner.suggestion()
        #expect(reply.code == .answered)
        #expect(reply.sceneName == scene.displayName)
        let dialog = String(localized: reply.dialog)
        #expect(dialog.hasPrefix("现在是\(scene.phraseName)，适合听"))
        #expect(dialog.hasSuffix("的歌。"))
        #expect(!dialog.contains("的夜晚的歌"))
        #expect(recorder.played.isEmpty)
        #expect(recorder.homeCount == 0)
        #expect(recorder.logs == ["intent weatherSuggestion: answered"])
    }

    @Test func suggestionDialogs() async {
        let expected: [(WeatherScene, String)] = [
            (.rainy, "现在是雨天，适合听雨天的歌。"),
            (.cold, "现在是寒冷天气，适合听寒冷天气的歌。"),
            (.muggyNight, "现在是闷热的夜晚，适合听闷热夜晚的歌。"),
            (.sunset, "现在是日落时分，适合听日落时分的歌。"),
        ]
        for (scene, text) in expected {
            let recorder = WeatherIntentRecorder()
            recorder.lookup = .scene(scene)
            let reply = await recorder.runner.suggestion()
            #expect(String(localized: reply.dialog) == text)
        }
    }

    /// 没有天气：如实说，返回空字符串（快捷指令里按“没有任何值”判断）；不打开 App，所以也不回首页。
    @Test func suggestionWithoutWeather() async {
        let recorder = WeatherIntentRecorder()
        recorder.lookup = .noLocation
        let noLocation = await recorder.runner.suggestion()
        #expect(noLocation.code == .noLocation)
        #expect(noLocation.sceneName.isEmpty)
        #expect(String(localized: noLocation.dialog) == "还没有设置天气位置。在 MusicMate 里选择城市后，就能告诉你现在适合听什么。")

        recorder.lookup = .unavailable
        let unavailable = await recorder.runner.suggestion()
        #expect(unavailable.code == .unavailable)
        #expect(unavailable.sceneName.isEmpty)
        #expect(String(localized: unavailable.dialog) == "暂时取不到天气，没法判断现在适合听什么。")

        #expect(recorder.played.isEmpty)
        #expect(recorder.homeCount == 0)
        #expect(recorder.logs == ["intent weatherSuggestion: noLocation", "intent weatherSuggestion: unavailable"])
    }

    // MARK: 取情境、等刷新

    /// 真实的天气状态：没设位置时直接答“没有位置”，不去刷新（不发请求）。
    @Test func storeWithoutLocationAnswersNoLocation() async {
        let provider = FakeWeatherProvider()
        let store = WeatherStore(
            provider: provider,
            store: JSONFileStore(
                directory: URL.temporaryDirectory.appending(path: "WeatherIntentsTests-\(UUID().uuidString)", directoryHint: .isDirectory)
            ),
            log: AppLog()
        )
        let lookup = await AppEnvironment.weatherIntentScene(in: store, locating: false)
        #expect(lookup == .noLocation)
        #expect(provider.snapshotCalls == 0)
    }

    /// 刷新迟迟不完成：到时间就不等了（Siri 等回话的时间有限）。
    @Test func waitGivesUpAtTimeout() async {
        let clock = ContinuousClock()
        let start = clock.now
        await WeatherIntentRunner.wait(upTo: .milliseconds(50)) {
            try? await Task.sleep(for: .seconds(30))
        }
        #expect(clock.now - start < .seconds(5))
    }

    @Test func waitReturnsWhenWorkFinishes() async {
        let recorder = WeatherIntentRecorder()
        let clock = ContinuousClock()
        let start = clock.now
        await WeatherIntentRunner.wait(upTo: .seconds(30)) { recorder.homeCount += 1 }
        #expect(recorder.homeCount == 1)
        #expect(clock.now - start < .seconds(5))
    }

    // MARK: 意图声明

    /// “天气情境”与 Core 的 11 个情境一一对应，中文名同 `displayName`（意图里只能写字面量，这里防止两边不一致）。
    @Test func sceneOptionsMirrorCoreScenes() {
        #expect(WeatherSceneOption.allCases.count == WeatherScene.allCases.count)
        for scene in WeatherScene.allCases {
            let option = WeatherSceneOption(scene)
            #expect(option.weatherScene == scene)
            #expect(option.rawValue == scene.rawValue)
            let title = WeatherSceneOption.caseDisplayRepresentations[option].map { String(localized: $0.title) }
            #expect(title == scene.displayName)
        }
        #expect(String(localized: WeatherSceneOption.typeDisplayRepresentation.name) == "天气情境")
    }

    /// 两个播放意图打开 App 再播；“适合听什么”不打开 App。
    @Test func playIntentsOpenTheApp() {
        #expect(PlayWeatherMusicIntent.supportedModes == .foreground)
        #expect(PlayWeatherSceneIntent.supportedModes == .foreground)
        #expect(!WeatherSuggestionIntent.supportedModes.contains(.foreground))
    }

    /// 构建时提取进 App 包的意图元数据（Siri / 快捷指令靠它认出短语）：三个意图都有 2–3 条短语，每条恰好含一次 App 名，
    /// “播放某个情境”有带情境参数的短语；都有短标题与图标。
    @Test func shortcutPhrasesAreBundledAndNameTheApp() throws {
        let url = try #require(Bundle.main.url(forResource: "extract", withExtension: "actionsdata", subdirectory: "Metadata.appintents"))
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let shortcuts = try #require(root["autoShortcuts"] as? [[String: Any]])
        var phrases: [String: [String]] = [:]
        for shortcut in shortcuts {
            let id = try #require(shortcut["actionIdentifier"] as? String)
            let templates = try #require(shortcut["phraseTemplates"] as? [[String: Any]])
            phrases[id] = templates.compactMap { $0["key"] as? String }
            let shortTitle = (shortcut["shortTitle"] as? [String: Any])?["key"] as? String
            #expect(shortTitle?.isEmpty == false, "\(id)")
            #expect((shortcut["systemImageName"] as? String)?.isEmpty == false, "\(id)")
        }
        #expect(Set(phrases.keys) == ["PlayWeatherMusicIntent", "PlayWeatherSceneIntent", "WeatherSuggestionIntent"])
        for (id, list) in phrases {
            #expect((2...3).contains(list.count), "\(id)")
            for phrase in list {
                #expect(phrase.components(separatedBy: "${applicationName}").count == 2, "\(phrase)")
            }
        }
        #expect(phrases["PlayWeatherSceneIntent"]?.contains { $0.contains("${scene}") } == true)
    }
}

/// 记录意图逻辑调用的假操作。
@MainActor
final class WeatherIntentRecorder {
    var lookup: WeatherIntentSceneLookup = .noLocation
    var lookupCount = 0
    var played: [WeatherScene] = []
    var homeCount = 0
    var logs: [String] = []

    var runner: WeatherIntentRunner {
        WeatherIntentRunner(
            currentScene: { [self] in
                lookupCount += 1
                return lookup
            },
            playScene: { [self] scene in played.append(scene) },
            showHome: { [self] in homeCount += 1 },
            log: { [self] message in logs.append(message) }
        )
    }
}
