#if DEBUG_PANEL
import Foundation
import MusicMateCore

/// 截图钩子（模拟器截图与文档用）：启动参数 `-MMDemoScreen <值>`。
/// - `main`：跳过首启直接进主界面（不写入偏好）；使用假数据，队列为空时放入一组示例歌曲（只准备、不播放），迷你播放条可见
/// - `onboarding`：强制显示首启引导页
/// - `search:<关键词>`：跳过首启、使用假数据，切到搜索标签并预填关键词立即搜索（`SearchView` 读取）
/// - `searchRecents`：跳过首启、使用假数据，打开“记录搜索与识曲记录”，清空搜索记录后写入 5 个示例搜索词（`sampleSearchQueries`），
///   停在搜索标签的空查询状态（显示“最近搜索”）
/// - `library:<songs|albums|artists|playlists>`：跳过首启、使用假数据，切到资料库标签并显示对应种类（`LibraryView` 读取）
/// - `nowPlaying:<classic|vinyl>:<compact|wide|halfFold>[:queue]`：跳过首启、使用假数据，装入示例队列（只准备、不播放）并打开正在播放页；
///   模板与形态由 `NowPlayingView` 读取（halfFold 注入模拟折痕并画出折痕区域），省略的部分为 classic / 自动形态；
///   末尾 `queue` 表示一打开就是“队列已打开”（封面区换成队列，命令行不能点按，截图用）
/// - `stationNowPlaying`：跳过首启、使用假数据，播放假数据推荐里的直播电台（Mock 引擎，没有声音）并打开正在播放页
///   （电台标签、队列页标题与说明、禁用的随机 / 重复）
/// - `home`：同 `main`（假数据 + 暂停的示例队列，只准备、不播放），停在首页：继续播放卡片、最近播放、为你推荐
/// - `settings`：跳过首启，切到设置标签
/// - `diagnostics`：同 `settings`，再推入“诊断信息”页（`SettingsView` 读取）
/// - `debugPanel`：同 `settings`，再推入调试面板（`SettingsView` 读取）
/// - `listeningLog`：同 `settings`，再推入“收听日志”设置页（`SettingsView` 读取；邀请卡是否显示取决于本机偏好）
/// - `listeningLogList`：假数据，清空收听日志后写入示例记录（`ListeningLogSampleGenerator`，开启记录），切到设置标签，
///   推入“收听日志”设置页（`SettingsView` 读取）再推入记录列表（`ListeningLogSettingsView` 读取）
/// - `listeningLogList:weather`：同 `listeningLogList`，示例记录按天带上天气（`ListeningLogSampleGenerator.addingWeather(to:calendar:)`：
///   雨天、晴天（夜里的记为夜晚）、阴天轮流），记录列表每天的标题旁显示当天主要天气的图标（FR-WX-10）
/// - `smartRules`：假数据，切到资料库标签并推入智能歌单列表（`LibraryView` 读取）
/// - `smartRuleEditor`：同 `smartRules`，再弹出示例规则（“最近 90 天没听且播放次数超过 5 次”，不保存）的编辑器
/// - `librarySelect`：假数据，切到资料库标签的歌曲列表，进入选择模式并预选前 3 首（`LibraryView` 读取）
/// - `addToPlaylist`：同 `librarySelect`，再弹出“加入歌单”面板
/// - `duplicates`：假数据，切到资料库标签并推入重复歌曲页（`LibraryView` 读取；假数据里有“同一录音”与“可能重复”样例）
/// - `recommendations[:empty|failed|local|weather]`：假数据，切到首页标签并推入“为你推荐”整页（`HomeView` 读取）；
///   `empty` / `failed` 把假数据的推荐与电台设为空 / 网络错误（`MockMusicRepository.recommendationsMode`）；
///   `local` 同 `empty`，并在推入前清空、写入示例收听日志（页面底部“根据你的收听”显示本地规则卡片）；
///   `weather` 同 `local`，但示例记录带天气（同 `listeningLogList:weather`），再打开“推荐参考天气”、换成模拟天气（白天小雨、上海），
///   “根据你的收听”最前面是“雨天常听”（FR-WX-11）
/// - `guessYouLike` / `guessYouLikeStream[:queue]`（两者相同；原“猜你喜欢”列表页已删除）：假数据，打开收听日志与“记录搜索与识曲记录”，
///   清空后写入示例收听日志、示例搜索词与识曲记录，并收藏 3 首 Mock 歌（`AppEnvironment.prepareGuessYouLikeDemo()`），
///   再开播“猜你喜欢”无限流（`AppEnvironment.startGuessYouLikeStream()`，Mock 引擎不出声）后打开正在播放页（`RootView` 做）；
///   末尾 `queue` 表示一打开就是“队列已打开”（同 `nowPlaying:…:queue`，用来确认流模式下没有“接下来”）
/// - `weatherScene:<情境>[:queue]`（情境为 `WeatherScene` 的 rawValue，如 `rainy`）：假数据 + 模拟天气，写入与 `guessYouLike` 相同的示例信号
///   （`AppEnvironment.prepareWeatherSceneDemo()`），再开播该情境的连续播放（`AppEnvironment.startWeatherSceneStream(_:)`，Mock 引擎不出声）
///   后打开正在播放页（`RootView` 做；标题上方“正在播放：雨天”等）；末尾 `queue` 同 `guessYouLikeStream:queue`
/// - `weatherHome:<类别>[:night]`（类别为 `WeatherCategory` 的 rawValue，如 `light-rain`、`partly-cloudy`）：跳过首启、假数据（暂停的示例队列，
///   首页有“继续播放”卡片）+ 模拟天气，类别与昼夜按参数（`night` 为夜间，缺少夜间插图时用白天版），位置设为测试城市（上海），
///   停在首页看天气卡片（`AppEnvironment.prepareWeatherDemo(_:)`）；`weatherHome:noLocation` 清掉位置（“看看今天的天气适合听什么”）；
///   末尾再加 `:invite`（如 `weatherHome:light-rain:invite`、`weatherHome:clear:night:invite`）强制显示卡片下方的“下雨前提醒我？”邀请
///   （`WeatherReminderConsentModel.forceHomeInviteForDemo()`，不看“出现过”的记录）；不加时按正常规则（没开提醒、从没出现过才出现一次）
/// - `weatherEffect:<类别>[:night]`（类别同 `weatherHome`）：同 `weatherHome:<类别>[:night]`，再打开并保存“天气背景效果”开关
///   （FR-WX-09，`ThemeStore.weatherBackgroundEffectsEnabled`），停在首页看主题背景上的天气效果
/// - `liveActivityPreview[:<情境>]`（情境为 `WeatherScene` 的 rawValue，省略为 `rainy`）：模拟天气（同 `weatherHome`，白天小雨），再盖上
///   实时活动预览页（`WeatherSceneLiveActivityPreviewScreen`：情境播放的实时活动的锁屏横幅与灵动岛，界面与小组件扩展同一份）
/// - `widgetPreview[:<类别>[:night]]`（类别同 `weatherHome`，省略为 `light-rain`）/ `widgetPreview:noLocation`：模拟天气（同 `weatherHome`，不准备队列），
///   App 照常发布给小组件后盖上小组件预览页（`WeatherWidgetPreviewScreen`：四种尺寸按真实大小排开，读 App Group 里刚写的文件）
/// - `weatherMusic`：同 `weatherHome:light-rain`，再推入“天气与音乐”页（`HomeView` 读取）
/// - `weatherRecap[:insufficient]`：假数据 + 模拟天气（同 `weatherMusic`，不准备队列），清空收听日志后写入天气回顾的示例记录
///   （`WeatherRecapSampleGenerator`：本月 8 天、5 种情境；`insufficient` 只写 3 天，显示“还差 2 天”），HomeView 推入“天气与音乐”，
///   该页再推入“天气回顾”（`WeatherMusicView` 读取）
/// - `weatherSettings`：模拟天气（白天小雨、上海），切到设置标签并推入“天气与通知”（`router.openSettings(.weather)`）
/// - `weatherReminderConsent`：同 `weatherSettings`，推入后再弹出打开降水提醒前的说明 sheet（`WeatherReminderConsentModel.presentExplanationForDemo(_:)`）
/// - `icloudSync[:on|:unavailable]`：切到设置标签并推入“iCloud 同步”（`router.openSettings(.iCloudSync)`）。只在模拟器调试包有效
///   （改的是假同步传输，`AppEnvironment.prepareICloudSyncDemo(_:)`）：默认关闭同步、账户可用；`on` 打开并同步完（状态行
///   “上次同步：今天 …”）；`unavailable` 关闭并模拟未登录 iCloud（页面出现时查账户，开关禁用、显示原因）
/// - `dailyRecommendations[:offline|notSubscribed]`：假数据，写入与 `guessYouLike` 相同的示例信号，删掉每日推荐缓存后推入
///   每日推荐页（`AppEnvironment.prepareDailyRecommendationsDemo(_:)`，`HomeView` 做完再推入，页面当场生成今天的推荐）；
///   `offline` 让曲库取歌都按网络错误失败（`MockMusicRepository.catalogMode`）→ 只推资料库 + 离线说明；
///   `notSubscribed` 模拟已授权、确认未订阅（`MusicAuthService.simulate(.authorizedNotSubscribed)`）→ 不发曲库请求，只推资料库 + 说明；
///   `dailyRecommendations:weather:<类别>[:<14 点起的类别>]`（类别同 `weatherHome`，如 `weather:light-rain:cloudy` 为上午小雨、下午阴）
///   另换成模拟天气（白天，逐小时从今天 0 点起）、位置设为测试城市（上海）、打开“推荐参考天气”并刷新，页面按当天预报生成
///   （FR-WX-05：页顶“今天小雨转阴 · 多了些适合雨天的歌”+ Apple 天气标识）
/// - `naturalSelection[:review]`：假数据 + 模拟模型，切到搜索标签并打开自然语言选曲面板（`SearchView` 读取，预填见
///   `naturalSelectionText(review:)`）：输入页预填“适合深夜写代码的歌”；`review` 预填“很久没听、以前常听的歌”并自动生成、
///   停在审核页（模拟模型给“最近 90 天未播放 + 播放次数 ≥ 5”与搜索词，“在资料库中挑选”“搜索”“保存为智能歌单”三个操作都有）
/// - `naturalSelection:weather`：同 `naturalSelection:review`，但先换成模拟天气（白天小雨，体感 13° 即气温 14°，上海），预填“适合现在的天气听的歌”
///   并自动生成，审核页顶部“已参考当前天气：小雨 14°”+ 天气数据标识（FR-WX-06；模拟模型按天气上下文里的情境给搜索词）
/// - `personalizationInvite`：跳过首启、使用假数据，停在首页并弹出“开启个性化推荐”邀请（`PersonalizationInvitePolicy`
///   按启动参数强制弹出，不看也不改偏好里的 `hasShownPersonalizationInvite`；点了按钮才照常写入）
/// - 其余值交给 `ThemeDemoScreen`（设置 → 主题中心、预览、图标页、导入面板；主题不是标签，都在设置标签里推入）
///
///     xcrun simctl launch <UDID> <bundle id> -MMDemoScreen main
enum AppDemoScreen: Equatable {
    case main
    case home
    case onboarding
    case search(String)
    case searchRecents
    case library(LibraryContentKind)
    case nowPlaying(layout: ThemeLayoutID, form: NowPlayingDemoForm?, showsQueue: Bool = false)
    case stationNowPlaying
    case settings
    case diagnostics
    case debugPanel
    case listeningLog
    case listeningLogList
    /// `listeningLogList:weather`：同 `listeningLogList`，示例记录带天气。
    case listeningLogListWeather
    case smartRules
    case smartRuleEditor
    case librarySelect
    case addToPlaylist
    case duplicates
    case recommendations(RecommendationsDemoMode)
    /// 同 `guessYouLikeStream`（不打开队列）：原“猜你喜欢”列表页已删除。
    case guessYouLike
    /// “每日推荐”页（模拟正常 / 离线 / 确认未订阅）；`weather` 不为 nil 时另用模拟天气（`dailyRecommendations:weather:…`）。
    case dailyRecommendations(DailyRecommendationsDemoMode, weather: DailyWeatherDemo? = nil)
    /// 正在播放页 + “猜你喜欢”无限流（各来源都有示例信号）；`showsQueue` 为 true 时一打开就显示队列。
    case guessYouLikeStream(showsQueue: Bool = false)
    /// 正在播放页 + 天气情境连续播放（示例信号同 `guessYouLikeStream`，模拟天气）；`showsQueue` 为 true 时一打开就显示队列。
    case weatherScene(WeatherScene, showsQueue: Bool = false)
    /// `weatherHome:<类别>[:night]`；nil 为 `weatherHome:noLocation`。
    case weatherHome(WeatherDemoCondition?)
    /// `weatherEffect:<类别>[:night]`：首页 + 打开天气背景效果。
    case weatherEffect(WeatherDemoCondition)
    /// `weatherMusic`：“天气与音乐”页。
    case weatherMusic
    /// `weatherRecap[:insufficient]`：“天气与音乐” > “天气回顾”（示例记录够 / 不够 5 天）。
    case weatherRecap(insufficient: Bool)
    /// `widgetPreview[:<类别>[:night]]`；nil 为 `widgetPreview:noLocation`。
    case widgetPreview(WeatherDemoCondition?)
    /// `liveActivityPreview[:<情境>]`（省略情境为雨天）。
    case liveActivityPreview(WeatherScene)
    /// `weatherSettings`：设置 > 天气与通知。
    case weatherSettings
    /// `weatherReminderConsent`：天气与通知 + 打开提醒前的说明。
    case weatherReminderConsent
    /// `icloudSync[:on|:unavailable]`：设置 > iCloud 同步（关闭 / 已同步 / 未登录 iCloud）。
    case iCloudSync(ICloudSyncDemoState)
    /// 自然语言选曲面板；`review` 为 true 时自动生成并停在审核页；`weather` 为 true 时先换成模拟天气、预填说当前天气的描述（也自动生成）。
    case naturalSelection(review: Bool, weather: Bool = false)
    /// “开启个性化推荐”邀请（值同 `PersonalizationInvitePolicy.LaunchOverride.demoScreenValue`）。
    case personalizationInvite
    case theme(ThemeDemoScreen)

    /// `icloudSync` 截图钩子的同步状态：关闭（账户可用）/ 打开并已同步 / 关闭且未登录 iCloud。
    enum ICloudSyncDemoState: Equatable {
        case off
        case on
        case unavailable
    }

    static let searchPrefix = "search:"
    static let libraryPrefix = "library:"
    static let nowPlayingKey = "nowPlaying"
    /// `nowPlaying:<模板>:<形态>:queue` 的末段：队列已打开。
    static let nowPlayingQueueSuffix = "queue"
    static let recommendationsKey = "recommendations"
    static let dailyRecommendationsKey = "dailyRecommendations"
    /// `weatherScene:<情境>[:queue]` 的前缀。
    static let weatherScenePrefix = "weatherScene:"
    /// `weatherHome:<类别>[:night]` / `weatherHome:noLocation` 的前缀。
    static let weatherHomePrefix = "weatherHome:"
    /// `weatherEffect:<类别>[:night]` 的前缀。
    static let weatherEffectPrefix = "weatherEffect:"
    /// `widgetPreview`（白天小雨）/ `widgetPreview:<类别>[:night]` / `widgetPreview:noLocation`。
    static let widgetPreviewKey = "widgetPreview"
    /// `liveActivityPreview`（雨天）/ `liveActivityPreview:<情境>`。
    static let liveActivityPreviewKey = "liveActivityPreview"
    static let naturalSelectionKey = "naturalSelection"
    /// `naturalSelection` 输入页预填的描述。
    static let naturalSelectionInputText = "适合深夜写代码的歌"
    /// `naturalSelection:review` 预填并自动生成的描述：模拟模型给“最近 90 天未播放 + 播放次数 ≥ 5”两个条件与搜索词，
    /// 审核页“在资料库中挑选”“搜索”“保存为智能歌单”三个操作都有。
    static let naturalSelectionReviewText = "很久没听、以前常听的歌"
    /// `naturalSelection:weather` 预填并自动生成的描述：说的是当前天气，生成时读模拟天气（审核页顶部“已参考当前天气：小雨 14°”）。
    static let naturalSelectionWeatherText = "适合现在的天气听的歌"

    /// 截图钩子打开自然语言选曲面板时预填的描述（`SearchView` 用）。
    /// `searchRecents` 写入的示例搜索词（显示顺序，新的在前）。
    static let sampleSearchQueries = ["城市夜跑", "林间信号", "爵士钢琴", "雨天咖啡馆", "Lo-fi 学习"]

    static func naturalSelectionText(review: Bool, weather: Bool = false) -> String {
        weather ? naturalSelectionWeatherText : (review ? naturalSelectionReviewText : naturalSelectionInputText)
    }

    /// 从启动参数读取；没有或认不出时为 nil（正常启动）。
    static func fromLaunchArguments(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> AppDemoScreen? {
        guard let index = arguments.firstIndex(of: ThemeDemoScreen.argument), arguments.indices.contains(index + 1) else { return nil }
        return parse(arguments[index + 1])
    }

    /// 打开正在播放页时一开始就显示队列：`nowPlaying:…:queue` 、`guessYouLikeStream:queue` 与 `weatherScene:<情境>:queue`（`NowPlayingView` 读取）。
    /// 原布局是封面区换成队列；Duo 外屏整页滚动的布局（F7，`NowPlayingRegionPlan.opensAtQueue`）是一打开就滚到队列那一段。
    var opensNowPlayingQueue: Bool {
        switch self {
        case let .nowPlaying(_, _, showsQueue), let .guessYouLikeStream(showsQueue), let .weatherScene(_, showsQueue):
            showsQueue
        default: false
        }
    }

    static func parse(_ value: String) -> AppDemoScreen? {
        if value.hasPrefix(searchPrefix) {
            return .search(String(value.dropFirst(searchPrefix.count)).trimmingCharacters(in: .whitespaces))
        }
        if value.hasPrefix(libraryPrefix) {
            let raw = value.dropFirst(libraryPrefix.count).trimmingCharacters(in: .whitespaces)
            return LibraryContentKind(rawValue: raw).map { AppDemoScreen.library($0) }
        }
        if value.hasPrefix(weatherScenePrefix) {
            return parseWeatherScene(String(value.dropFirst(weatherScenePrefix.count)))
        }
        if value.hasPrefix(weatherHomePrefix) {
            return parseWeatherHome(String(value.dropFirst(weatherHomePrefix.count)))
        }
        if value.hasPrefix(weatherEffectPrefix) {
            return parseWeatherEffect(String(value.dropFirst(weatherEffectPrefix.count)))
        }
        if value == widgetPreviewKey { return .widgetPreview(.demoDefault) }
        if value == liveActivityPreviewKey { return .liveActivityPreview(.rainy) }
        if value.hasPrefix(liveActivityPreviewKey + ":") {
            let raw = String(value.dropFirst(liveActivityPreviewKey.count + 1))
            return WeatherScene(rawValue: raw).map { AppDemoScreen.liveActivityPreview($0) }
        }
        if value.hasPrefix(widgetPreviewKey + ":") {
            return parseWidgetPreview(String(value.dropFirst(widgetPreviewKey.count + 1)))
        }
        if value == nowPlayingKey || value.hasPrefix(nowPlayingKey + ":") {
            return parseNowPlaying(value)
        }
        if value == recommendationsKey || value.hasPrefix(recommendationsKey + ":") {
            return parseRecommendations(value)
        }
        if value == dailyRecommendationsKey || value.hasPrefix(dailyRecommendationsKey + ":") {
            // `dailyRecommendations[:offline|notSubscribed]` / `dailyRecommendations:weather:<类别>[:<类别>]`；写了但认不出的部分 → nil。
            guard value != dailyRecommendationsKey else { return .dailyRecommendations(.normal) }
            let raw = value.dropFirst(dailyRecommendationsKey.count + 1).trimmingCharacters(in: .whitespaces)
            if raw.hasPrefix(dailyWeatherPrefix) {
                let categories = raw.dropFirst(dailyWeatherPrefix.count)
                    .split(separator: ":", omittingEmptySubsequences: false)
                    .map { WeatherCategory(rawValue: String($0)) }
                guard (1...2).contains(categories.count), !categories.contains(nil), let first = categories[0] else { return nil }
                let demo = DailyWeatherDemo(category: first, afternoonCategory: categories.count == 2 ? categories[1] : nil)
                return .dailyRecommendations(.normal, weather: demo)
            }
            return DailyRecommendationsDemoMode(rawValue: raw).map { AppDemoScreen.dailyRecommendations($0) }
        }
        if value == naturalSelectionKey || value.hasPrefix(naturalSelectionKey + ":") {
            // `naturalSelection` / `naturalSelection:review` / `naturalSelection:weather`；写了但认不出的部分 → nil。
            switch value.dropFirst(naturalSelectionKey.count).trimmingCharacters(in: .whitespaces) {
            case "": return .naturalSelection(review: false)
            case ":review": return .naturalSelection(review: true)
            case ":weather": return .naturalSelection(review: true, weather: true)
            default: return nil
            }
        }
        switch value {
        case "main": return .main
        case "searchRecents": return .searchRecents
        case "home": return .home
        case "stationNowPlaying": return .stationNowPlaying
        case "onboarding": return .onboarding
        case "settings": return .settings
        case "diagnostics": return .diagnostics
        case "debugPanel": return .debugPanel
        case "listeningLog": return .listeningLog
        case "listeningLogList": return .listeningLogList
        case "listeningLogList:weather": return .listeningLogListWeather
        case "smartRules": return .smartRules
        case "smartRuleEditor": return .smartRuleEditor
        case "librarySelect": return .librarySelect
        case "addToPlaylist": return .addToPlaylist
        case "duplicates": return .duplicates
        case "weatherMusic": return .weatherMusic
        case "weatherRecap": return .weatherRecap(insufficient: false)
        case "weatherRecap:insufficient": return .weatherRecap(insufficient: true)
        case "weatherSettings": return .weatherSettings
        case "weatherReminderConsent": return .weatherReminderConsent
        case "icloudSync": return .iCloudSync(.off)
        case "icloudSync:on": return .iCloudSync(.on)
        case "icloudSync:unavailable": return .iCloudSync(.unavailable)
        case "guessYouLike": return .guessYouLike
        case "guessYouLikeStream": return .guessYouLikeStream()
        case "guessYouLikeStream:" + nowPlayingQueueSuffix: return .guessYouLikeStream(showsQueue: true)
        case PersonalizationInvitePolicy.LaunchOverride.demoScreenValue: return .personalizationInvite
        default: return ThemeDemoScreen.parse(value).map { AppDemoScreen.theme($0) }
        }
    }

    /// 天气截图钩子的模拟天气：类别与昼夜（`weatherHome:<类别>[:night]`；`weatherMusic` / `weatherSettings` 用 ``demoDefault``）。
    struct WeatherDemoCondition: Equatable {
        var category: WeatherCategory
        var isNight: Bool
        /// `:invite`：强制显示首页天气卡片下方的提醒邀请。
        var forcesReminderInvite = false

        /// 白天小雨。
        static let demoDefault = WeatherDemoCondition(category: .lightRain, isNight: false)
    }

    /// `dailyRecommendations:weather:` 之后的部分的前缀。
    static let dailyWeatherPrefix = "weather:"

    /// 每日推荐页的模拟天气（`dailyRecommendations:weather:<类别>[:<14 点起的类别>]`，白天）。
    struct DailyWeatherDemo: Equatable {
        /// 全天（有 `afternoonCategory` 时为 14 点前）的类别。
        var category: WeatherCategory
        /// 14 点起的类别（如上午小雨、下午阴 → “今天小雨转阴”）；nil 为全天同 `category`。
        var afternoonCategory: WeatherCategory?
    }

    /// `weatherHome:<类别>[:night][:invite]` / `weatherHome:noLocation`（前缀之后的部分）；类别认不出、或多出认不出的段 → nil。
    private static func parseWeatherHome(_ value: String) -> AppDemoScreen? {
        if value == "noLocation" { return .weatherHome(nil) }
        let parts = value.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, let category = WeatherCategory(rawValue: first) else { return nil }
        var flags = Array(parts.dropFirst())
        let forcesInvite = flags.last == "invite"
        if forcesInvite { flags.removeLast() }
        switch flags {
        case []: return .weatherHome(WeatherDemoCondition(category: category, isNight: false, forcesReminderInvite: forcesInvite))
        case ["night"]: return .weatherHome(WeatherDemoCondition(category: category, isNight: true, forcesReminderInvite: forcesInvite))
        default: return nil
        }
    }

    /// `weatherEffect:<类别>[:night]`（前缀之后的部分）；类别认不出、或多出认不出的段 → nil。
    private static func parseWeatherEffect(_ value: String) -> AppDemoScreen? {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, let category = WeatherCategory(rawValue: first) else { return nil }
        switch Array(parts.dropFirst()) {
        case []: return .weatherEffect(WeatherDemoCondition(category: category, isNight: false))
        case ["night"]: return .weatherEffect(WeatherDemoCondition(category: category, isNight: true))
        default: return nil
        }
    }

    /// `widgetPreview:<类别>[:night]` / `widgetPreview:noLocation`（`widgetPreview:` 之后的部分）；类别认不出、或多出认不出的段 → nil。
    private static func parseWidgetPreview(_ value: String) -> AppDemoScreen? {
        if value == "noLocation" { return .widgetPreview(nil) }
        guard case let .weatherEffect(condition)? = parseWeatherEffect(value) else { return nil }
        return .widgetPreview(condition)
    }

    /// `weatherScene:<情境>[:queue]`（前缀之后的部分）；情境认不出、或末段不是 `queue` → nil。
    private static func parseWeatherScene(_ value: String) -> AppDemoScreen? {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, let scene = WeatherScene(rawValue: first) else { return nil }
        switch parts.count {
        case 1: return .weatherScene(scene)
        case 2 where parts[1] == nowPlayingQueueSuffix: return .weatherScene(scene, showsQueue: true)
        default: return nil
        }
    }

    /// `nowPlaying[:<模板>[:<形态>[:queue]]]`；写了但认不出的部分 → nil。
    private static func parseNowPlaying(_ value: String) -> AppDemoScreen? {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.first == nowPlayingKey, parts.count <= 4 else { return nil }
        var layout = ThemeLayoutID.classic
        if parts.count > 1 {
            guard let parsed = ThemeLayoutID(rawValue: parts[1]) else { return nil }
            layout = parsed
        }
        var form: NowPlayingDemoForm?
        if parts.count > 2 {
            guard let parsed = NowPlayingDemoForm(rawValue: parts[2]) else { return nil }
            form = parsed
        }
        var showsQueue = false
        if parts.count > 3 {
            guard parts[3] == nowPlayingQueueSuffix else { return nil }
            showsQueue = true
        }
        return .nowPlaying(layout: layout, form: form, showsQueue: showsQueue)
    }

    /// `recommendations[:<normal|empty|failed|local>]`；写了但认不出的部分 → nil。
    private static func parseRecommendations(_ value: String) -> AppDemoScreen? {
        guard value != recommendationsKey else { return .recommendations(.normal) }
        let raw = value.dropFirst(recommendationsKey.count + 1).trimmingCharacters(in: .whitespaces)
        return RecommendationsDemoMode(rawValue: raw).map { AppDemoScreen.recommendations($0) }
    }
}

/// `-MMDemoScreen recommendations:<模式>` 的模式部分：假数据推荐与电台的模拟结果。
enum RecommendationsDemoMode: String, Equatable {
    case normal
    case empty
    case failed
    /// 本地推荐：Apple Music 推荐为空 + 推入前写入示例收听日志；“为你推荐”页底部“根据你的收听”显示本地规则卡片。
    case local
    /// 天气情境卡片：同 `local`，示例收听日志带天气，并换成模拟天气（白天小雨）、打开“推荐参考天气”；“根据你的收听”最前面是“雨天常听”。
    case weather

    var mockMode: MockMusicRepository.RecommendationsMode {
        switch self {
        case .normal: .normal
        case .empty, .local, .weather: .empty
        case .failed: .failing(.network)
        }
    }

    /// 推入整页前先清空并写入示例收听日志（`AppEnvironment.prepareLocalRecommendationsDemo(withWeather:)`，会开启记录）。
    var writesSampleListeningLog: Bool { self == .local || self == .weather }
}

/// `-MMDemoScreen dailyRecommendations:<模式>` 的模式部分：曲库取歌与订阅状态的模拟。
enum DailyRecommendationsDemoMode: String, Equatable {
    case normal
    /// 曲库取歌都按网络错误失败：资料库兜底 + 离线说明（`DailyMixNote.libraryOnlyOffline`）。
    case offline
    /// 已授权、确认未订阅：不发曲库请求，资料库兜底 + 未订阅说明（`DailyMixNote.libraryOnlyNotSubscribed`）。
    case notSubscribed

    var catalogMode: MockMusicRepository.CatalogMode {
        self == .offline ? .failing(.network) : .normal
    }

    var simulatesNotSubscribed: Bool { self == .notSubscribed }
}

/// `-MMDemoScreen nowPlaying:<模板>:<形态>[:queue]` 的形态部分。
enum NowPlayingDemoForm: String, Equatable {
    case compact
    case wide
    case halfFold
}

extension AppEnvironment {
    /// `-MMDemoScreen main`：切到假数据；队列为空时放入一组示例歌曲（`addToQueue` 只建立队列、不开播），
    /// 让迷你播放条显示暂停中的曲目。
    func loadDemoQueue() async {
        useMockData = true
        // 先让 `start()` 恢复上次的队列（有的话就用它）。
        try? await Task.sleep(for: .milliseconds(300))
        guard player.queue.isEmpty, let mock = repository as? MockMusicRepository else { return }
        let tracks = Array(mock.data.librarySongs.filter { $0.isPlayable }.prefix(12))
        await player.addToQueue(tracks)
    }

    /// `-MMDemoScreen stationNowPlaying`：切到假数据，播放假数据推荐里的直播电台（没有就用第一个电台）。
    /// 假数据模拟已授权、已订阅，Mock 引擎只推进进度、不出声；换成电台会删除已保存的队列快照（同真实播放电台）。
    func playDemoStation() async {
        useMockData = true
        // 先让 `start()` 的冷启动恢复跑完，免得它之后覆盖电台队列。
        try? await Task.sleep(for: .milliseconds(300))
        guard let mock = repository as? MockMusicRepository else { return }
        let stations = mock.data.recommendationShelves.flatMap(\.items).compactMap { item -> StationItem? in
            if case let .station(station) = item { return station }
            return nil
        }
        guard let station = stations.first(where: \.isLive) ?? stations.first else { return }
        await player.play(station: station)
    }

    /// `-MMDemoScreen recommendations[:empty|failed|local|weather]`：切到假数据，并设好推荐与电台的模拟结果。
    func prepareRecommendationsDemo(_ mode: RecommendationsDemoMode) {
        useMockData = true
        (repository as? MockMusicRepository)?.recommendationsMode = mode.mockMode
    }

    /// `recommendations:local`：清空收听日志后写入示例记录（`ListeningLogSampleGenerator` 默认种子，会开启记录）；
    /// Mock 资料库能算出“最近常听的艺人”“完成率较高的流派”“探索”3 张卡。在 `prepareRecommendationsDemo(_:)` 之后调用。
    /// `withWeather`（`recommendations:weather`）：示例记录按天带上天气（雨天约占一半的天数，够“雨天常听”的门槛），
    /// 再打开“推荐参考天气”、换成模拟天气（白天小雨、测试城市）并刷新：当前情境是雨天，“雨天常听”排在最前面。
    func prepareLocalRecommendationsDemo(withWeather: Bool = false) async {
        try? await listening.clearAll()
        _ = try? await writeSampleListeningLog(seed: ListeningLogSampleGenerator.defaultSeed, withWeather: withWeather)
        guard withWeather else { return }
        weather.setRecommendationUsesWeather(true)
        await prepareWeatherDemo(.demoDefault)
    }

    /// `-MMDemoScreen guessYouLike` / `guessYouLikeStream[:queue]`（开播前）：切到假数据，打开收听日志与“记录搜索与识曲记录”；清空后写入示例收听日志（默认种子，会开启记录）、
    /// 示例搜索词（两位资料库艺人名 + 一个示例词）与 2 条识曲记录，再收藏 3 首 Mock 歌（已在收藏里的不动），
    /// 让猜你喜欢的摘要与理由覆盖收听、收藏、搜索、识曲各个来源。
    func prepareGuessYouLikeDemo() async {
        useMockData = true
        personalization.setRecommendationSignalsEnabled(true)
        try? await listening.clearAll()
        _ = try? await writeSampleListeningLog(seed: ListeningLogSampleGenerator.defaultSeed)
        guard let mock = repository as? MockMusicRepository else { return }
        let songs = mock.data.librarySongs.filter(\.isPlayable)
        // 每位艺人取第一首，按出现顺序；隔开取，免得都是同一批艺人。
        var seen = Set<String>()
        let byArtist = songs.filter { seen.insert($0.artistName).inserted }
        func pick(_ indices: [Int]) -> [TrackItem] { indices.filter(byArtist.indices.contains).map { byArtist[$0] } }

        try? searchHistory.clearAll()
        let searched = pick([15, 18]).map(\.artistName)
        for query in [AppDemoScreen.sampleSearchQueries[2]] + searched {
            searchHistory.record(query: query)
        }
        try? recognitionHistory.clearAll()
        for song in pick([10, 12]) {
            recognitionHistory.record(RecognitionHistoryEntry(
                title: song.title, artistName: song.artistName, genreNames: song.genreNames, track: song.ref, date: .now
            ))
        }
        for song in pick([2, 5, 8]) where !localPlaylists.isFavorite(song) {
            _ = try? localPlaylists.toggleFavorite(song)
        }
    }

    /// `-MMDemoScreen weatherScene:<情境>[:queue]`（开播前）：写入与 `guessYouLike` 相同的示例信号（含切到假数据），再换成模拟天气
    /// （情境连续播放按传入的情境挑歌、不看当前天气；换成模拟天气是为了截图时其他天气界面不联网）。
    func prepareWeatherSceneDemo() async {
        await prepareGuessYouLikeDemo()
        useMockWeather = true
    }

    /// `-MMDemoScreen weatherHome:<类别>[:night]` / `weatherHome:noLocation` / `weatherMusic` / `weatherSettings`：换成模拟天气，
    /// 按 `condition` 覆盖类别与昼夜、位置设为测试城市（上海）；nil（noLocation）清掉位置。最后强制刷新一次，界面拿到的就是这份天气
    /// （位置会写进本机的天气设置，同调试面板的“设置测试位置”）。
    /// `apparentTemperature` 不为 nil 时另设体感温度（气温为体感 + 1°；`naturalSelection:weather` 用 13，即 14°）。
    func prepareWeatherDemo(_ condition: AppDemoScreen.WeatherDemoCondition?, apparentTemperature: Double? = nil) async {
        useMockWeather = true
        if let condition, let mock = weather.provider as? MockWeatherProvider {
            mock.overrides.category = condition.category
            mock.overrides.daylight = condition.isNight ? .night : .day
            if let apparentTemperature { mock.overrides.apparentTemperature = apparentTemperature }
        }
        weather.setLocation(condition == nil ? .none : .manual(Self.demoWeatherCity))
        await weather.refresh(force: true)
    }

    /// 天气截图钩子的测试城市（同调试面板“设置测试位置”的上海）。
    static let demoWeatherCity = WeatherLocation(displayName: "上海", latitude: 31.2304, longitude: 121.4737)

    /// `-MMDemoScreen dailyRecommendations[:offline|notSubscribed]`：写入与 `guessYouLike` 相同的示例信号（理由覆盖收听、收藏、
    /// 搜索、识曲），按模式设好曲库取歌的模拟结果与订阅状态（在切到假数据之后设，免得被它的“已授权、已订阅”覆盖），
    /// 再删掉每日推荐缓存，让页面当场生成今天的推荐。
    /// `weatherDemo`（`dailyRecommendations:weather:…`）：换成模拟天气（白天，类别按参数，第二个类别为 14 点起的；逐小时从今天 0 点起，
    /// 任何时刻截图当天 8–20 点都完整），位置设为测试城市（上海）、打开“推荐参考天气”并强制刷新一次，页面生成时就有当天预报。
    func prepareDailyRecommendationsDemo(
        _ mode: DailyRecommendationsDemoMode, weather weatherDemo: AppDemoScreen.DailyWeatherDemo? = nil
    ) async {
        await prepareGuessYouLikeDemo()
        (repository as? MockMusicRepository)?.catalogMode = mode.catalogMode
        if mode.simulatesNotSubscribed { auth.simulate(.authorizedNotSubscribed) }
        if let weatherDemo {
            useMockWeather = true
            if let mock = weather.provider as? MockWeatherProvider {
                mock.overrides.category = weatherDemo.category
                mock.overrides.afternoonCategory = weatherDemo.afternoonCategory
                mock.overrides.daylight = .day
                mock.overrides.hourlyFromStartOfDay = true
            }
            weather.setRecommendationUsesWeather(true)
            weather.setLocation(.manual(Self.demoWeatherCity))
            await weather.refresh(force: true)
        }
        try? store.remove(forKey: .dailyRecommendations)
    }

    /// `-MMDemoScreen icloudSync[:on|:unavailable]`：先关闭同步，再按状态设好假同步传输的账户（`off` 可用；`on` 可用并打开同步，
    /// 同步完后状态行显示刚才的时间；`unavailable` 未登录 iCloud，页面出现时查账户后开关禁用）。真机构建没有假传输，什么也不改。
    func prepareICloudSyncDemo(_ state: AppDemoScreen.ICloudSyncDemoState) async {
        guard let mock = mockSyncTransport else { return }
        sync.disable()
        mock.isOffline = false
        switch state {
        case .off:
            mock.accountStatus = .available
        case .on:
            mock.accountStatus = .available
            await sync.enable()
        case .unavailable:
            mock.accountStatus = .unavailable(.noAccount)
        }
    }
}
#endif
