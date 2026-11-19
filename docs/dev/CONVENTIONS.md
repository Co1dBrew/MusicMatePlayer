# 开发约定（所有参与开发的人/代理开工前必读）

需求来源：仓库根目录的 PRD（`Apple Music 自定义播放器｜PRD v1.1.md`）。SDK 实际 API 见 `docs/dev/sdk-api-notes.md`，与记忆不一致时以 SDK 为准。

## 目录

```
MusicMate.xcodeproj/        手写工程（objectVersion 77，文件夹同步）。新增源文件不用改 pbxproj：放进 MusicMate/、MusicMateTests/、
                            MusicMateWidgets/、MusicMateShared/ 即自动编入所属 target。只有新增 target、新增同步文件夹、改某个文件夹
                            属于哪些 target、把个别文件排除在编译之外时才手改 pbxproj，照 1.4 加小组件扩展时的做法：
                            PBXFileSystemSynchronizedRootGroup 里加文件夹，target 的 fileSystemSynchronizedGroups 列出它（一个文件夹
                            可以列在多个 target 里，如 MusicMateShared/）；不该编入的文件用 PBXFileSystemSynchronizedBuildFileExceptionSet
                            排除（如扩展的 Info.plist）；新对象的 ID 接着现有的 4D4D… 序号往下编；改完跑 scripts/build.sh 确认
MusicMate/                  App target
  App/                      @main、AppEnvironment（依赖装配）、AppRouter、RootView、MainTabView、App 代理与通知中心代理（MusicMateAppDelegate）、musicmate:// 深链处理 DeepLinkHandler、截图钩子 AppDemoScreen（仅 DEBUG_PANEL）
  Services/
    Player/                 PlayerCoordinator、PlaybackEngine 协议与实现
    Music/                  MusicRepository 协议、MusicKitRepository、MockMusicRepository、授权/订阅、推荐与电台模型、曲库取歌的共用规则（CatalogSongFetch）
    Theme/                  ThemeStore、内置主题加载、主题包导入流程（ThemeImportCoordinator）
    Store/                  EntitlementStore（StoreKit 2）、ProFeature（Pro 门控项）
    Icons/                  AppIconManager
    Listening/              ListeningRecorder（收听日志采集，默认关闭；写入 Core 的 ListeningLogStore，存本机，开启 iCloud 同步时同步）
    Library/                资料库写入唯一入口 PlaylistWriteGateway（含 Mock）、App 创建的歌单记录、智能歌单同步与分支策略；本机歌单 LocalPlaylistStore
    NaturalLanguage/        自然语言选曲服务：输入校验、可用性、提示词、端上模型生成（含 Mock）
    Recognition/            听歌识曲 MusicRecognitionService（ShazamKit，含 Mock）
    Personalization/        搜索 / 识曲记录、“记录搜索与识曲记录”开关、偏好信号汇总 PreferenceSignalsCollector（存本机，开启 iCloud 同步时同步）
    Weather/                天气：WeatherStore（位置设置、缓存、请求计数、当前情境）、WeatherProviding 与 WeatherKit / Mock 实现、本地天气提醒排程 WeatherReminderScheduler（通知、后台刷新）
    Sync/                   iCloud 同步（FR-SYNC-01，默认关闭）：SyncCoordinator（开关、差分、合并、写回、去抖推送）、SyncTransport 与 CloudKit（CKSyncEngine）/ Mock 实现、各类数据的适配器（歌单、规则与同步记录、收听日志、搜索 / 识曲记录、设置字段表、猜你喜欢记忆）
    Logging/                AppLog
  DesignSystem/             Token → SwiftUI 桥接、通用组件（ArtworkView、主题背景等）
  Features/                 页面，一个目录一块功能：
    Home/                   首页：继续播放卡片、最近播放、为你推荐区块（“猜你喜欢 / 每日推荐”两张卡片来自 Recommendations/）
    Search/                 搜索（曲库 / 资料库）、最近搜索
    Library/                资料库四个种类与分页列表；多选（Selection/）、重复歌曲（Duplicates/）
    Detail/                 专辑 / 歌单 / 艺人详情与路由（MusicDetailRoute、MusicDetailButton）
    NowPlaying/             正在播放页（classic / vinyl 模板）、迷你播放条、队列、歌名 / 艺人名链接
    Adaptive/               宽布局常驻栏、半折叠、竖向栏等自适应布局
    Themes/                 主题中心（从 设置 > 外观 > 主题 进入，不是单独的标签）、主题预览、导入审核
    Settings/               设置页、SettingsRoute（别处请求推入的主题中心 / App 图标）、App 图标、诊断信息、隐私说明
    Store/                  Pro 购买页
    Onboarding/             首启引导与授权
    Common/                 跨页面组件：TrackRow、权限门、全局提示、货架组件等
    SmartRules/             智能歌单：规则列表、编辑器（即时预览）、详情、同步流程、规则求值用的资料库快照
    ListeningLog/           收听日志设置页（含“搜索与识曲记录”分组）、邀请卡、记录列表
    Recommendations/        “为你推荐”整页、“猜你喜欢 / 每日推荐”两张卡片（页顶与首页共用）、本地规则卡片（整页最下方）
    NaturalSelection/       自然语言选曲：搜索页入口、输入、生成、审核
    LocalPlaylists/         MusicMate 歌单（存本机，开启 iCloud 同步时同步）：资料库里的行、详情、“添加到…”、收藏组合
    Recognition/            听歌识曲按钮（iOS 27 的 iPhone 是标签栏右端的圆钮；竖条内按钮 / 侧边气泡）、入口位置规则与全局唯一的识别面板
    GuessYouLike/           猜你喜欢无限流提供者
    DailyMix/               每日推荐：按天缓存、曲库查询、状态与页面（含添加到歌单、多选）
    Personalization/        首次启动的“开启个性化推荐”邀请
    Weather/                天气通用视图：Apple 天气标识与法律说明链接（WeatherAttributionView）；天气提醒的同意流程与首页一次性邀请（WeatherReminderConsentModel，说明 sheet 由根视图显示）；Siri / 快捷指令的 App Intents（WeatherIntents，经 AppDependencyManager 取 AppEnvironment）
    Debug/                  调试面板与能力矩阵探测（整目录仅 DEBUG_PANEL）
  Resources/                Assets.xcassets（内置主题图片在 Assets.xcassets/Themes/，主题本身用 Swift 定义在 Services/Theme/BuiltInThemes.swift）
MusicMateTests/             App 单测（Swift Testing，宿主为 App）
MusicMateWidgets/           小组件扩展 target（1.4）：天气小组件、控制中心按钮；自己的 Info.plist、entitlements（App Group）与隐私清单
                            PrivacyInfo.xcprivacy。与 App 只经 App Group 共享数据：App 侧由 Services/Weather/WeatherWidgetPublisher
                            写入，组标识用 Core 的 AppGroup 从 Info.plist 读；模拟器构建不签名、没有 App Group 容器，读写容器
                            文件的路径用单测里的临时目录验证，其余真机验（M0 WX15）
MusicMateShared/            App 与小组件扩展共用的源文件（一个同步文件夹同时属于两个 target）：小组件视图、实时活动视图（锁屏与灵动岛）。
                            代码要在两边都能编译，不用 UIApplication.shared 这类扩展里不可用的 API
Packages/MusicMateCore/     纯逻辑包：只依赖 Foundation / ImageIO / CryptoKit / ZIPFoundation（App 与小组件扩展都链接它）
                            禁止 import SwiftUI、UIKit、MusicKit、StoreKit
  Sources/MusicMateCore/<领域>/…   Tests/MusicMateCoreTests/…
                            1.4 新增的目录：Weather/（天气模型与归类、情境与流派对照、天气提醒规则、当天天气归纳、收听习惯、
                            小组件的内容与快照）、DeepLink/（musicmate:// 链接格式，App 与扩展共用）；Persistence/ 里加了
                            AppGroup（App Group 标识与容器位置）
Config/                     Shared/Debug/Beta/Release.xcconfig、Info.plist（部分键）、Products.storekit
ThemeSpec/                  主题制作规范、Schema、示例主题源文件
tools/                      Python 工具（主题打包/校验、图标生成）
scripts/                    构建与测试脚本
docs/                       文档；docs/dev/ 为开发内部文档
```

## 构建与测试（输出已精简，失败时只打印错误行）

- `scripts/test-core.sh`：Core 包单测（macOS 主机，快）
- `scripts/build.sh [Debug|Beta|Release]`：为 iOS Simulator 编译（默认 Debug）
- `scripts/test-app.sh`：模拟器跑 App 单测
- 多个代理同时构建时设 `DERIVED_DATA=/tmp/mm-dd-<任务名>`，避免争用同一个 DerivedData

## 构建配置

- Debug：`DEBUG DEBUG_PANEL`；Beta（TestFlight 专用包）：`BETA DEBUG_PANEL`；Release（提审包）：无条件。
- 调试面板、模拟 Pro、Mock 数据切换、能力矩阵探测**只能**写在 `#if DEBUG_PANEL ... #endif` 内（编译期排除，不用运行时判断）。`Features/Debug/` 下每个文件整体包在 `#if DEBUG_PANEL` 里。

## Swift 规范

- Swift 6 语言模式。App target 默认 MainActor 隔离（`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`）；耗时工作用 `nonisolated` / `@concurrent` / actor 移出主线程。
- 状态对象用 `@Observable`，不用 `ObservableObject`（MusicKit 自带类型除外）。
- 依赖注入：`AppEnvironment` 持有全部 Service，经 SwiftUI Environment 下发；视图不直接碰 MusicKit / StoreKit 单例。
- 职责边界（PRD 12.1）：
  - 播放状态与命令只经 `PlayerCoordinator`；主题只控制渲染，不触发播放命令。
  - 外观只经 `ThemeStore`；视图不硬编码全局颜色/字体，一律取主题 Token（见 DesignSystem）。
  - Pro 状态只经 `EntitlementStore`；**播放链路（授权、搜索、播放、队列、资料库浏览）不得读取 Pro 状态，也不得出现付费墙**（4.5.2(i)）。
  - 资料库写入（1.1）只经 `PlaylistWriteGateway`。
  - `MusicRepository` 是协议；`MockMusicRepository` 供模拟器/布局测试。
- 曲目引用一律用 `TrackRef`（libraryId / catalogId / isrc，至少一个非空），比对顺序 ISRC → catalogId → libraryId。
- 可空字段（播放次数、上次播放时间等）显示"未知 / 暂无记录"，不得当 0。
- 冷启动恢复后保持暂停，任何地方都不得自动开播；每次播放由用户操作触发。
- App 启动时若在跑单测（环境变量 `XCTestConfigurationFilePath` 存在），跳过授权请求、网络等副作用。

## UI 规范

- 文案用中文，写成 `LocalizedStringKey` / `String(localized:)`。
- 可交互控件触控区域 ≥ 44×44 pt，必须有 `accessibilityLabel`；支持 Dynamic Type；尊重 Reduce Motion（关掉旋转、视差等动画）。
- 导航用标准容器（`TabView` + `.sidebarAdaptable`、`NavigationSplitView`、`NavigationStack`），不按机型/固定宽度判断布局；不把 regular size class 等同于 Duo 内屏。
- 标签导航栈里推入的新页面（`NavigationLink` / `navigationDestination` 的目的页，不是 label），必须在页面自己的根视图挂 `.extendsToDockedPlayer()`（挂在 NavigationStack 外层无效；sheet / fullScreenCover 里的页面不用挂）：Duo 内屏横持显示常驻“正在播放”栏时，导航栈会把竖向标签栏的 trailing 安全区（约 84 pt）传给栈里每个页面，不挂则内容停在常驻栏左侧约 84 pt 处。
- List 的一行里不要放多个 `NavigationLink`（专辑网格、横向货架等一行多张卡片）：List 把整行当成一个可点的单元格，点其中一张会把行里每个链接都推入，返回时一页页倒退（`.buttonStyle(.plain)` 也挡不住）。这种行里的卡片用 `MusicDetailButton`，在页面上（List 外层、不随结果切换的视图）挂一次 `.musicDetailDestination(_:)` 推入（`Features/Detail/MusicDetailRoute.swift`）；一行只有一个链接，或 ScrollView 里的货架，照常用 `NavigationLink`。
- 大页面（设置首页这类多分节的 List、长表单）的分节写成独立的 `View` 结构体，不要写成返回 `some View` 的计算属性：计算属性会把整节内容内联进同一个 `body` 类型，body 值越长越大；SwiftUI 更新时按嵌套层逐层在栈上放这个值，真机主线程栈只有 1 MB，超大 body 会在 `___chkstk_darwin` 栈溢出（1.4 设置首页 body 56 KB 时真机一点“设置”就崩）。上限见 `MusicMateTests/App/ViewBodySizeTests.swift`，新页面或页面变大后在那里加一行。
- 不使用真实专辑封面做示例、预览、Mock：Mock 封面用代码生成的渐变占位图。
- 产品名、文案不出现 "Apple Music" 作为本 App 名称（可以说"来自 Apple Music"描述数据来源）。

## 日志与隐私

- 日志统一走 `AppLog`；不记录歌曲名、艺人名、歌单名、资料库内容、听歌记录；只记事件类型、状态与错误码。
- 收听日志是用户开启后才写入的独立本地存储（`ListeningLogStore`），不经过 `AppLog`；`AppLog` 里与收听日志相关的只记事件类型与错误码。
- 不记坐标、城市名：天气与定位相关的日志只记事件类型、状态与错误码；位置只用来向 WeatherKit 取天气，城市名只显示在界面上。
- 不引入第三方统计 SDK；Apple Music 用户数据不上传。
- App 自己的隐私清单在 `MusicMate/Resources/PrivacyInfo.xcprivacy`：不追踪；只声明粗略位置（天气，不关联身份、只用于 App 功能）。新用到需声明理由的 API（UserDefaults、文件时间戳、开机时间、磁盘空间等）时同步声明理由码；`PrivacyManifestTests` 检查清单打进了 App 包、声明与当前一致。

## 测试

- 用 Swift Testing（`import Testing`、`@Test`、`#expect`、`#require`）。
- Core 包测试夹具尽量在测试代码里程序生成（临时目录），不提交大二进制文件。

## 代理协作

- 只读需要的文件片段；命令输出用脚本或 head/tail 截短。
- 做完用几句话回报：改了哪些文件、跑了什么验证、结果、遗留问题；不要贴大段代码或日志。
