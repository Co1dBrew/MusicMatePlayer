# App 架构（开发内部，权威定义）

对应 PRD 12.1：视图层只经四个模块访问播放、数据和外观（PlayerCoordinator、MusicRepository、ThemeStore、EntitlementStore），共用一个本地存储（Core 的 JSONFileStore）。本文规定类型名、职责与边界；具体签名由实现者按 SDK 定，但改动公共形状要同步更新本文。

## 1. 装配：AppEnvironment（`MusicMate/App/AppEnvironment.swift`）

`@Observable @MainActor final class AppEnvironment`，App 启动时创建**一次**，整个进程只有一份（主题切换、布局变化、Duo 开合都不得重建它或其中的服务）。持有：

| 属性 | 类型 | 说明 |
| --- | --- | --- |
| store | `JSONFileStore` | Core 包，唯一本地存储 |
| log | `AppLog` | 日志（Services/Logging） |
| auth | `MusicAuthService` | 授权与订阅状态 |
| repository | `any MusicRepository` | 实时实现 `MusicKitRepository`；`#if DEBUG_PANEL` 下可切 `MockMusicRepository` |
| itemResolver | `any MusicKitItemResolving` | TrackItem → MusicKit `Song`（播放器用），始终是 `MusicKitRepository` |
| player | `PlayerCoordinator` | 唯一播放状态源 |
| themes | `ThemeStore` | 外观 |
| entitlements | `EntitlementStore` | Pro 状态 |
| icons | `AppIconManager` | 备用图标 |

- 工厂：`static func live()`、`static func preview()`（全 Mock，仅 `#if DEBUG_PANEL`）。单测里直接 new 各服务并注入 Mock。
- 下发：`.environment(env)` 加各服务 `.environment(env.player)` 等；视图用 `@Environment(PlayerCoordinator.self)`。
- 单测运行时（`XCTestConfigurationFilePath` 存在）不做授权请求、不恢复播放、不连 StoreKit。
- 生命周期：`start()`（根视图 `.task` 调用，只执行一次）读取授权与订阅状态，**不弹授权框**（授权由引导页等界面调用 `auth.request()`）；`sceneDidBecomeActive()`（回到前台）再读一次。单测下两者都不做事。
- Mock 默认值：`#if DEBUG_PANEL && targetEnvironment(simulator)` 时默认用 Mock（模拟器没有 Apple Music 账户），调试面板可切换；Release 不含任何 Mock 代码。
- 切换开关：`useMockData`（仅 `#if DEBUG_PANEL`，由 repository 的类型推导，可观察）。打开时换成 Mock 并让 `auth.simulate(.authorizedSubscribed)`，关闭时换回实时仓库并恢复真实授权状态。

## 2. 音乐数据层（`Services/Music/`）

### 领域模型（`MusicModels.swift`，除 `ArtworkSource.musicKit` 外不依赖 MusicKit 类型，Mock 与 UI 都用它）
- `TrackItem`（Identifiable, Hashable, Sendable）：`id: String`（UI 稳定 ID）、`ref: TrackRef`、`title`、`artistName`、`albumTitle?`、`duration?`、`artwork: ArtworkSource?`、`genreNames`、`playCount?`、`lastPlayedDate?`、`libraryAddedDate?`、`releaseDate?`、`isPlayable: Bool`（有 playParameters）、`source: ItemSource`（.catalog / .library）。
- `AlbumItem`：`id`、`title`、`artistName`、`artwork?`、`source`、`trackCount`、`genreNames`、`releaseDate?`、`libraryAddedDate?`、`lastPlayedDate?`、`isPlayable`。
- `ArtistItem`：`id`、`name`、`artwork?`、`source`、`genreNames`、`libraryAddedDate?`。
- `PlaylistItem`：`id`、`name`、`curatorName?`、`shortDescription?`、`artwork?`、`source`、`lastPlayedDate?`、`libraryAddedDate?`、`lastModifiedDate?`、`isPlayable`。
- `ArtworkSource`：`.musicKit(Artwork)`（界面用 ArtworkImage 渲染）/ `.url(URL)` / `.placeholder(seed: String)`（代码生成渐变，Mock 与预览用；**不用真实封面**）。
- `Page<Item>`（`items`、`nextOffset?`；`hasMore`、`.empty`）。`SearchResults`（songs / albums / artists / playlists；`songsNextOffset?` 是曲库搜索歌曲下一页的 offset，资料库搜索恒为 nil；`.empty`、`isEmpty`）。`ArtistDetail`（`topSongs`、`albums`）。
- `LibraryContentKind`：songs / albums / artists / playlists；`supportsGenreFilter`（歌单为 false）。
- `LibrarySort`：title / dateAdded / lastPlayed / playCount。支持矩阵（`LibrarySort.supported(for:)`、`isSupported(for:)`）：歌曲四种；专辑、歌单 title / dateAdded / lastPlayed；艺人 title / dateAdded。不支持的排序按 title 处理（`LibraryQuery.effectiveSort(for:)`）。约定 playCount、lastPlayed 为 nil 的条目不论升降序都排在最后（Mock 保证；MusicKit 实现交给 `MusicLibraryRequest` 排序，待真机确认）。
- `LibraryQuery`（取代原 `LibraryFilter`）：`sort`、`ascending`、`filterText?`、`genre?`、`offset`、`limit`（默认 100）。文本、流派去掉首尾空白后为空视为不筛选；`page(at:)` 生成下一页的查询。
- `MusicDataError`（LocalizedError）：notAuthorized / network / notFound / unavailable / cancelled / unknown(String)。`.cancelled` 表示调用方已取消，界面不提示；`logCode` 只含错误码，供日志使用。
- 可空字段保持 nil，不得填 0。

### 协议 `MusicRepository`（@MainActor，AnyObject）
`searchCatalog(term:offset:limit:)`、`searchLibrary(term:limit:)`、`librarySongs` / `libraryAlbums` / `libraryArtists` / `libraryPlaylists(_: LibraryQuery) -> Page<…>`、`albumTracks(_:)`、`playlistTracks(_:)`、`artistDetail(_:)`、`recentlyPlayed(limit:)`、`resolveTracks(_: [TrackRef]) -> [TrackItem?]`。约定：
- 全部 `async throws`，只抛 `MusicDataError`；调用方取消后抛 `.cancelled`，不返回部分结果。耗时转换在后台（@concurrent / nonisolated），不阻塞主线程。
- 上限：曲库搜索每页 25 首（`offset > 0` 时只返回歌曲）；资料库搜索每类最多 100 条，不分页；最近播放最多 30 首，新的在前。搜索词去掉首尾空白后为空时直接返回空结果，不发请求。
- 详情：不存在时抛 `.notFound`。艺人热门歌曲：曲库艺人用 Apple Music 的 topSongs；资料库艺人没有 topSongs，改取该艺人在资料库中播放次数最多的歌曲（MusicKit 实现 20 首，Mock 10 首）。
- `resolveTracks`：结果与输入一一对应、顺序相同，解析不到为 nil；每个引用依次尝试 libraryId → catalogId → isrc（冷启动恢复队列用）。
- 搜索输入防抖（300 ms）由搜索界面负责，不在数据层。

### `MusicKitItemResolving`（@MainActor，AnyObject）
`songs(for: [TrackItem]) async throws -> [Song]`：把 `TrackItem` 解析成可播放的 MusicKit `Song`（播放器用）。由 `AppEnvironment.itemResolver` 提供，始终是 `MusicKitRepository`（假数据没有可播放的 Song）。

### 实现
- `MusicKitRepository`：MusicKit 请求 → 领域模型；内部缓存 `TrackItem.id → Song`（上限 3000，供 `songs(for:)` 取 MusicKit 对象），缓存未命中时按 TrackRef 用 MusicLibraryRequest / MusicCatalogResourceRequest 解析。错误统一经 `MusicKitRepository.mapError(_:)` 归类，日志只记错误码。
- `MockMusicRepository`（`#if DEBUG_PANEL`）：由种子（SplitMix64）确定生成的假数据：资料库 300 首、40 张专辑、25 位艺人、8 个歌单，另有曲库 400 首；部分 playCount / lastPlayedDate / isrc 为 nil。可配置延迟（默认 250 ms）、一次性错误注入（`failNextRequest(with:)`），支持取消；封面 `.placeholder`。

### `MusicAuthService`（@MainActor @Observable）
- `authorization: Authorization`（notDetermined / denied / restricted / authorized）；`subscription: Subscription`（unknown / active(hasCloudLibraryEnabled:) / notSubscribed(canBecomeSubscriber:) / unavailable；未授权时为 unknown）。派生属性：`isAuthorized`、`canPlayCatalogContent`、`canBecomeSubscriber`。
- `request()`：未决定时弹系统授权框并返回结果；已授权时接着读取订阅状态。`refresh()`：重新读取授权与订阅状态（启动、回到前台时调用，识别"在设置中撤回"），同时发起的多次调用合并为一次。已授权期间监听 `MusicSubscription.subscriptionUpdates`。
- `#if DEBUG_PANEL`：`simulate(_: SimulatedState?)`（authorizedSubscribed / authorizedNotSubscribed / denied / notDetermined；传 nil 恢复真实状态）、`simulatedState`。模拟期间 `refresh()` 不做事，`request()` 不弹框（"未决定"时视为用户允许）。

## 3. 播放（`Services/Player/`）

### `PlaybackEngine` 协议（@MainActor，AnyObject；`PlaybackEngine.swift`）
最小播放能力的抽象，PlayerCoordinator 之外不直接使用。
- 状态：`state: EngineState`——`status: EngineStatus`（stopped / playing / paused / interrupted / seeking）、`entries: [EngineQueueEntry]`（当前播放顺序，随机时为打乱后的顺序）、`currentEntryID?`、`repeatMode: RepeatMode`（Core 的 off / one / all）、`shuffle: Bool`；派生 `currentIndex`、`currentEntry`；`.empty`。进度 `playbackTime`（秒）变化太频繁，不在快照里，由调用方按需读取。
- `EngineQueueEntry`：`id`（队列内唯一，同一首歌出现两次 id 也不同；删除、移动都用它）、`trackID?`（对应 `TrackItem.id`，认不出来源时为 nil）、`title`、`subtitle?`、`artwork?`、`duration?`。
- 通知：`onStateChange: ((EngineState) -> Void)?` 回调（不用 AsyncStream）。总在主线程调用；自己发起的命令和外部变化（锁屏、控制中心、耳机线控、来电中断、耳机拔出、播完自动下一首）都会触发；状态没变不回调，一条命令最多回调一次。
- 命令：`setQueue(_: [TrackItem], startAt:position:) async throws`（替换队列，**只准备不播放**，正在播放时先暂停；跳过不可播放、解析不到的条目；起始下标越界时夹到有效范围）、`play() async throws`（**唯一会开播的方法**）、`pause()`、`skipToNext()` / `skipToPrevious() async throws`（队首、队尾行为跟随重复模式）、`restartCurrentEntry()`、`seek(to:)`、`setRepeatMode(_:)`、`setShuffle(_:)`（当前条目不动、其余打乱，关闭时恢复原顺序）、`insert(_:at: EngineInsertPosition) async throws`（.next / .last；队列为空时直接建立新队列，仍不播放）、`removeEntry(id:) throws`、`moveEntry(id:toIndex:) throws`、`refreshState()`（重新读取底层状态，例如回到前台时）。
- 错误：播放类方法只抛 `PlayerError`（items 为空或没有当前条目 → queueEmpty；起始条目、或要插入的条目全都不可播放 → notPlayable）；队列编辑只抛 `QueueEditError`（entryNotFound / cannotRemoveCurrentEntry，不能删当前条目）。调用方任务被取消、或 `setQueue` / `insert` 被更新的 `setQueue` 取代时抛 `CancellationError`，调用方静默忽略。
- 工厂：`AppEnvironment.makePlaybackEngine()`——DEBUG_PANEL 下 `useMockData` 打开时返回 Mock，否则返回 `MusicKitPlaybackEngine(resolver: itemResolver, log:)`。PlayerCoordinator 创建时调用一次，不要重复创建。
- `MusicKitPlaybackEngine`：包 `ApplicationMusicPlayer.shared`（第一次用到时才取）；订阅 `state.objectWillChange` 与 `queue.objectWillChange`（在下一次主线程循环读取新值），把锁屏/控制中心/耳机线控/来电中断/耳机拔出引起的变化同步出来；AVAudioSession 的中断、线路变化通知只用来刷新状态和记日志。TrackItem 经 `itemResolver.songs(for:)` 解析（批量结果对不上时逐首解析），并记住队列条目 id → `TrackItem.id`。不注册 `MPRemoteCommandCenter`（ApplicationMusicPlayer 自带 Now Playing 与远程命令），不调用任何会改系统音量的 API。错误经 `mapError(_:)` 归类（MPErrorDomain 按 `MPError.Code`，其余走 `MusicKitRepository.mapError` 再 `PlayerError.from`），日志只记错误码。纯映射函数（状态、重复、随机、插入位置、条目、错误、音频会话事件、解析对齐）都是 static，单测直接测。调用 MusicKit 非 Sendable 播放器的异步方法集中在几个 `nonisolated(unsafe)` 辅助函数里；源文件里一律写全称 `MusicKit.MusicPlayer`（AVFAudio 带入了 AudioToolbox 的同名类型）。
- `MockPlaybackEngine`（`#if DEBUG_PANEL`）：遵守上面全部约定。`init(tickInterval:autoAdvance:shuffleSeed:)`；播放中按 tickInterval 推进进度（曲目时长缺省按 180 s），播完按重复模式换曲或停在最后一首；随机顺序由种子（SplitMix64）确定。故障注入：`simulateInterruption(began:shouldResume:)`（结束时默认保持暂停）、`simulateRouteDisconnect()`（暂停）、`simulateRemoteCommand(_:)`（play / pause / togglePlayPause / next / previous）、`failNextPlay(with:)`、`failNextSetQueue(with:)`（一次性）。测试控制：`isAutoAdvanceEnabled`、`advance(by:)`、`resolveDelay`（模拟解析耗时，用来测取代与取消）。

### `PlayerCoordinator`（@Observable，唯一播放状态源）
- 状态：`queue: [QueueItem]`（entryId + TrackItem）、`currentIndex`、`nowPlaying: TrackItem?`、`status`（idle / loading / playing / paused / interrupted / failed(PlayerError)）、`position`、`duration`、`repeatMode`、`shuffle`、`lastError`。
- 命令：`play(_ tracks:startAt:)`、`playNext(_:)`、`addToQueue(_:)`、`togglePlayPause()`、`skipToNext()`、`skipToPrevious()`、`seek(to:)`、`toggleShuffle()`、`cycleRepeat()`、`removeFromQueue(_:)`、`moveQueue(from:to:)`。每次开播都来自用户操作。
- 冷启动：启动时读 `QueueSnapshot` → 立即显示曲目（快照里的显示信息）→ 后台解析 TrackRef 并 `setQueue` 到原进度 → **保持暂停**；用户点播放才继续。
- 持久化：队列或当前曲目变化时、播放中每 10 s、进入后台时写 `QueueSnapshot`。
- 错误 `PlayerError`（`PlayerError.swift`，LocalizedError）：notAuthorized、subscriptionRequired、notPlayable、network、queueEmpty、unknown(String) —— 每种都有可操作的界面反馈：`recoveryAction`（retry / openSettings / showSubscriptionOffer / none）对应重试、去设置、订阅页。`PlayerError.from(_: MusicDataError)` 转换数据层错误（cancelled → nil，不提示）；`logCode` 只含错误码。
- 主题系统、调试面板只读它的状态或调用它的公开命令，不碰引擎实例。

## 4. 外观（`Services/Theme/` + `DesignSystem/`）

- Core 包提供：`ThemeManifest`/解析、`ThemeDefinition`、`ThemeResolver`、`ThemeValidator`、`ThemeArchiveExtractor`、`ThemeLibrary`（见 `theme-manifest-v1.md`）。
- `ThemeStore`（@Observable）：内置主题（Swift 代码定义 + Assets.xcassets 图片）、已导入主题、当前主题、外观策略（跟随系统 / 浅 / 深）、`apply`、`preview`（不改全局）、`importTheme(from:)`（返回需要用户决定的冲突）、删除（删当前主题先切回默认）、重命名、恢复默认；持久化 `ActiveAppearance`。资源失效或崩溃恢复时回退内置默认主题。
- 根视图用一个修饰符注入：计算有效 ColorScheme（策略 → 主题声明模式 → 系统），设置 `preferredColorScheme`，并把 `ResolvedTheme` 放进 `@Environment(\.theme)`。
- `DesignSystem/`：`ResolvedTheme` → SwiftUI `Color` / `Font`（系统字体 + design/weight/字距/缩放，保持 Dynamic Type）/ 形状参数；`ThemedBackground`（背景图按 focus 铺满 + 纹理 + Reduce Motion）；`ArtworkView`（ArtworkSource 渲染，含占位渐变）。页面不得硬编码全局颜色。
- 主题切换只换渲染，不触发播放命令，不重建导航与滚动位置。

## 5. 商业化与图标

- `EntitlementStore`（@Observable，`Services/Store/`）：StoreKit 2；`isPro`、商品信息、`purchase()`、`restore()`（AppStore.sync）、监听 `Transaction.updates`、启动时核对 `Transaction.currentEntitlements`（含退款/撤销）、缓存 `ProEntitlement`。`#if DEBUG_PANEL` 下可模拟 Pro / 非 Pro。
- `ProFeature`：importThemes、premiumThemes、alternateIcons、smartRules（1.1）。门控只出现在这些自有功能入口；**播放链路不引用 EntitlementStore**。
- `AppIconManager`（`Services/Icons/`）：预置图标 `default`、`noir`、`vinyl`、`neon`；`setIcon(_:)` 调 `UIApplication.setAlternateIconName`，失败保留原图标并返回可重试错误；"图标跟随主题"仅当主题 `suggestedAppIconId` 在列表内才尝试。

## 6. 导航与布局（`Features/`）

- 根：未完成首启 → Onboarding（说明权限用途 → 请求授权 → 拒绝/受限的说明与"去设置/重试"）；之后主界面。无权限也能进主题中心与设置。
- 主界面：`TabView` + `.tabViewStyle(.sidebarAdaptable)`，标签：首页、搜索、资料库、主题、设置；`.tabViewBottomAccessory` 放迷你播放条。
- 按**可用宽度**（不是机型）决定是否显示常驻"正在播放 / 队列"栏；正在播放的形态：compact / wide / halfFold。halfFold 判定：iOS 27.1+ 存在激活的 `ReservedRegion(kind: .division)`（`ArrangementView(.split)` 布局）；调试面板可模拟折痕。铰链 `onHingeChange` 只用于细节反馈。
- 布局模板：`classic`、`vinyl`（主题 `layoutId` 选择，只作用于正在播放页），每个模板实现 compact / wide / halfFold 三种形态。

## 7. 调试与诊断

- `Features/Debug/`（整目录 `#if DEBUG_PANEL`）：设置页版本号连点 7 次进入；状态查看、Mock/Pro 模拟/折痕叠加/强制默认主题开关、API 能力矩阵探测、重置与清理、日志查看导出。
- `Features/Settings/DiagnosticsView`（所有构建）：只读 + 导出（版本、设备、系统、授权与订阅、当前主题 ID、日志）；日志不含资料库内容和听歌记录。
