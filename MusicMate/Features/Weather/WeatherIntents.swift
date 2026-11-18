import AppIntents
import Foundation
import MusicMateCore

// Siri、快捷指令与控制中心（PRD FR-WX-14）里 App 这一侧的意图。控制中心按钮在小组件扩展（`MusicMateWidgets/WeatherPlayControl.swift`），
// 打开 `musicmate://weather/play`，走同一条深链处理。
//
// - “播放适合现在天气的歌”“播放某个情境”：打开 App 再播（`supportedModes = .foreground`，同天气通知的“播放”、小组件点按）。
//   开播交给 `deepLinks`：冷启动时等 `start()` 恢复队列、读完授权再播，不会被恢复出来的队列盖掉。
// - “现在的天气适合听什么”：不打开 App，回答情境名，并把情境名作为值返回（快捷指令自动化可以接着用）。
//
// 意图经 `@Dependency` 取 `AppEnvironment`（`MusicMateApp.init` 里登记；系统为意图启动 App 时先跑那里，再执行意图）。
// 逻辑在 ``WeatherIntentRunner``，单测换成记录调用的假操作。
//
// 隔离：App target 默认 MainActor，而 App Intents 的协议要求 nonisolated 的静态成员与 init。意图结构体留在 MainActor（`perform()` 在主线程跑），
// 静态成员、init 与属性包装的属性单独标 nonisolated（属性包装的属性不能放进整体 nonisolated 的类型）；情境类型、短语提供者整体 nonisolated。
// 标题、短语、情境名都写成字面量：构建时提取进 App 的意图元数据（Metadata.appintents），不能引用别处的值。
//
// 短语只有中文（工程开发语言 zh-Hans，没有其他语言的 AppShortcuts 字符串）：Siri 语言是中文（普通话）时才能直接说；
// 快捷指令 App 里不论系统语言都能找到这三个操作。用户说的话由系统处理，不经过这里；日志只记意图名与结果码。

// MARK: - 情境参数

/// “天气情境”：App Intents 的参数类型，与 Core 的 `WeatherScene` 一一对应（单测核对个数、原始值与中文名）。
///
/// 中文名照抄 `WeatherScene.displayName`：要求是字面量，不能引用它。
nonisolated enum WeatherSceneOption: String, CaseIterable, AppEnum {
    case rainy
    case snowy
    case sunny
    case overcast
    case foggy
    case windy
    case muggyNight
    case cold
    case earlyMorning
    case sunset
    case night

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "天气情境" }

    static var caseDisplayRepresentations: [WeatherSceneOption: DisplayRepresentation] {
        [
            .rainy: "雨天",
            .snowy: "雪天",
            .sunny: "晴天",
            .overcast: "阴天",
            .foggy: "雾天",
            .windy: "大风天",
            .muggyNight: "闷热夜晚",
            .cold: "寒冷",
            .earlyMorning: "清晨",
            .sunset: "日落时分",
            .night: "夜晚",
        ]
    }

    init(_ scene: WeatherScene) {
        switch scene {
        case .rainy: self = .rainy
        case .snowy: self = .snowy
        case .sunny: self = .sunny
        case .overcast: self = .overcast
        case .foggy: self = .foggy
        case .windy: self = .windy
        case .muggyNight: self = .muggyNight
        case .cold: self = .cold
        case .earlyMorning: self = .earlyMorning
        case .sunset: self = .sunset
        case .night: self = .night
        }
    }

    var weatherScene: WeatherScene {
        switch self {
        case .rainy: .rainy
        case .snowy: .snowy
        case .sunny: .sunny
        case .overcast: .overcast
        case .foggy: .foggy
        case .windy: .windy
        case .muggyNight: .muggyNight
        case .cold: .cold
        case .earlyMorning: .earlyMorning
        case .sunset: .sunset
        case .night: .night
        }
    }
}

// MARK: - 意图

/// “播放适合现在天气的歌”（E2E-28）：打开 App，用此刻的情境开始连续播放；没有天气时不播，说明原因并回首页。
struct PlayWeatherMusicIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "播放适合现在天气的歌"
    nonisolated static let description: IntentDescription? = IntentDescription("按此刻的天气情境开始连续播放。还没有设置天气位置时打开首页。")
    /// 打开 App 再播（同天气通知的“播放”）。
    nonisolated static let supportedModes: IntentModes = .foreground

    @Dependency private var environment: AppEnvironment

    nonisolated init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = await environment.weatherIntentRunner(locating: true).playCurrentWeather()
        return .result(dialog: IntentDialog(reply.dialog))
    }
}

/// “播放某个情境”：打开 App，开始所选情境的连续播放（不需要天气）。
struct PlayWeatherSceneIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "播放某个情境"
    nonisolated static let description: IntentDescription? = IntentDescription("开始所选天气情境的连续播放，不需要当前天气。")
    /// 打开 App 再播（同天气通知的“播放”）。
    nonisolated static let supportedModes: IntentModes = .foreground

    /// 系统在 `perform()` 之前填好，App 只在 `perform()` 里读。
    @Parameter(title: "情境", requestValueDialog: "想听哪个情境的歌？")
    var scene: WeatherSceneOption

    @Dependency private var environment: AppEnvironment

    nonisolated init() {}

    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("播放\(\.$scene)的歌")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = environment.weatherIntentRunner(locating: true).play(scene.weatherScene)
        return .result(dialog: IntentDialog(reply.dialog))
    }
}

/// “现在的天气适合听什么”：不打开 App，回答此刻的情境，并返回情境名（没有天气时为空字符串）。
struct WeatherSuggestionIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "现在的天气适合听什么"
    nonisolated static let description: IntentDescription? = IntentDescription("回答此刻的天气情境，并把情境名交给后面的操作；没有天气时为空。")

    @Dependency private var environment: AppEnvironment

    nonisolated init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        // 不打开 App：后台不定位，“使用当前位置”用最近一次前台定位的坐标（同天气提醒的后台刷新）。
        let reply = await environment.weatherIntentRunner(locating: false).suggestion()
        return .result(value: reply.sceneName, dialog: IntentDialog(reply.dialog))
    }
}

/// Siri 短语与快捷指令 App 里的“App 快捷指令”。每条短语都要含 App 名；带参数的用情境名展开（“用 MusicMate 播放雨天的歌”）。
nonisolated struct MusicMateShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayWeatherMusicIntent(),
            phrases: [
                "用\(.applicationName)播放适合现在天气的歌",
                "\(.applicationName)播放适合天气的歌",
                "在\(.applicationName)听适合现在天气的音乐",
            ],
            shortTitle: "播放适合天气的歌",
            systemImageName: "cloud.sun.fill"
        )
        AppShortcut(
            intent: PlayWeatherSceneIntent(),
            phrases: [
                "用\(.applicationName)播放\(\.$scene)的歌",
                "在\(.applicationName)听\(\.$scene)的歌",
                "用\(.applicationName)播放天气情境",
            ],
            shortTitle: "播放情境",
            systemImageName: "music.note.list"
        )
        AppShortcut(
            intent: WeatherSuggestionIntent(),
            phrases: [
                "\(.applicationName)现在的天气适合听什么",
                "问问\(.applicationName)现在的天气适合听什么",
                "用\(.applicationName)看看现在适合听什么歌",
            ],
            shortTitle: "现在适合听什么",
            systemImageName: "questionmark.bubble"
        )
    }
}

// MARK: - 意图逻辑

/// 意图查此刻情境的结果（``WeatherIntentRunner/currentScene``）。
nonisolated enum WeatherIntentSceneLookup: Sendable, Equatable {
    case scene(WeatherScene)
    /// 没有设置天气位置（或“使用当前位置”取不到坐标）。
    case noLocation
    /// 设了位置但取不到天气（没网、请求失败、等刷新超时）。
    case unavailable
}

/// 意图执行的结果：结果码（只用于日志）、对用户说的话、情境（有时）。
struct WeatherIntentReply {
    enum Code: String {
        case playing, answered, noLocation, unavailable
    }

    var code: Code
    var dialog: LocalizedStringResource
    var scene: WeatherScene? = nil

    /// “现在的天气适合听什么”返回给快捷指令的值：情境名；没有天气时为空字符串（自动化里按“没有任何值”判断）。
    var sceneName: String { scene?.displayName ?? "" }
}

/// 天气意图共用的逻辑：意图只取 `AppEnvironment`、转交这里（``AppEnvironment/weatherIntentRunner(locating:)``）；单测换成记录调用的假操作。
struct WeatherIntentRunner {
    /// 此刻的情境：手上没有（且设了位置）时先等一次天气刷新，最多等 ``refreshTimeout``。
    var currentScene: @MainActor () async -> WeatherIntentSceneLookup
    /// 开始该情境的连续播放。
    var playScene: @MainActor (WeatherScene) -> Void
    /// 回到首页根（天气卡片会引导选城市）。
    var showHome: @MainActor () -> Void
    /// 记一行日志：只有意图名与结果码。
    var log: @MainActor (String) -> Void

    /// 等天气刷新的上限：Siri 等意图回话的时间有限，取不到就照实说。
    static let refreshTimeout: Duration = .seconds(6)

    /// “播放适合现在天气的歌”：有情境就开播；没有就不播，说明原因并回首页（App 已经打开）。
    func playCurrentWeather() async -> WeatherIntentReply {
        let reply: WeatherIntentReply
        switch await currentScene() {
        case let .scene(scene):
            playScene(scene)
            reply = Self.playing(scene)
        case .noLocation:
            showHome()
            reply = WeatherIntentReply(code: .noLocation, dialog: "还没有设置天气位置，请在首页的天气卡片里选择城市。")
        case .unavailable:
            showHome()
            reply = WeatherIntentReply(code: .unavailable, dialog: "暂时取不到天气，请稍后再试。")
        }
        log("intent playCurrentWeather: \(reply.code.rawValue)")
        return reply
    }

    /// “播放某个情境”：开始该情境的连续播放。
    func play(_ scene: WeatherScene) -> WeatherIntentReply {
        playScene(scene)
        let reply = Self.playing(scene)
        log("intent playScene: \(reply.code.rawValue)")
        return reply
    }

    /// “现在的天气适合听什么”：回答情境；没有天气时照实说。不开播、不动界面。
    func suggestion() async -> WeatherIntentReply {
        let reply: WeatherIntentReply
        switch await currentScene() {
        case let .scene(scene):
            reply = WeatherIntentReply(
                code: .answered,
                dialog: LocalizedStringResource("现在是\(scene.phraseName)，适合听\(Self.songsName(scene))的歌。"),
                scene: scene
            )
        case .noLocation:
            reply = WeatherIntentReply(code: .noLocation, dialog: "还没有设置天气位置。在 MusicMate 里选择城市后，就能告诉你现在适合听什么。")
        case .unavailable:
            reply = WeatherIntentReply(code: .unavailable, dialog: "暂时取不到天气，没法判断现在适合听什么。")
        }
        log("intent weatherSuggestion: \(reply.code.rawValue)")
        return reply
    }

    private static func playing(_ scene: WeatherScene) -> WeatherIntentReply {
        WeatherIntentReply(code: .playing, dialog: LocalizedStringResource("正在播放：\(scene.displayName)"), scene: scene)
    }

    /// “适合听___的歌”里的名字：“寒冷天气”用句中名，“闷热夜晚”用短名（避免“闷热的夜晚的歌”），其余两者相同。
    static func songsName(_ scene: WeatherScene) -> String {
        scene == .muggyNight ? scene.displayName : scene.phraseName
    }

    /// 等 `work` 做完，最多等 `timeout`：到时就不等了，但不取消 `work`（让刷新在后台做完）。
    static func wait(upTo timeout: Duration, for work: @escaping @MainActor () async -> Void) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let gate = WeatherIntentWaitGate(continuation)
            let timer = Task {
                try? await Task.sleep(for: timeout)
                gate.open()
            }
            Task {
                await work()
                timer.cancel()
                gate.open()
            }
        }
    }
}

/// ``WeatherIntentRunner/wait(upTo:for:)`` 用：续体只恢复一次（做完与超时先到的那个）。
private final class WeatherIntentWaitGate {
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func open() {
        continuation?.resume()
        continuation = nil
    }
}

extension AppEnvironment {
    /// 天气意图用的操作。开播交给深链处理（`deepLinks`，同小组件点按）：冷启动时等 `start()` 恢复队列、读完授权再播；
    /// 回首页用 `router.showHomeRoot()`。`locating == false`（不打开 App 的意图）时不定位。
    func weatherIntentRunner(locating: Bool) -> WeatherIntentRunner {
        WeatherIntentRunner(
            currentScene: { [weak weather = self.weather] in
                guard let weather else { return .unavailable }
                return await Self.weatherIntentScene(in: weather, locating: locating)
            },
            playScene: { [weak deepLinks = self.deepLinks] scene in
                _ = deepLinks?.handle(MusicMateDeepLink.playScene(scene))
            },
            showHome: { [weak router = self.router] in router?.showHomeRoot() },
            log: { [log = self.log] message in log.info(.weather, message) }
        )
    }

    /// 此刻的情境：手上有就用；没设位置直接答“没有位置”；否则等一次（不强制的）刷新，最多 ``WeatherIntentRunner/refreshTimeout``。
    static func weatherIntentScene(in weather: WeatherStore, locating: Bool) async -> WeatherIntentSceneLookup {
        if let scene = weather.currentScene { return .scene(scene) }
        if case .none = weather.settings.location { return .noLocation }
        await WeatherIntentRunner.wait(upTo: WeatherIntentRunner.refreshTimeout) {
            await weather.refresh(locating: locating)
        }
        if let scene = weather.currentScene { return .scene(scene) }
        if case .unavailable(.noLocation) = weather.state { return .noLocation }
        return .unavailable
    }
}
