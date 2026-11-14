# SDK API 笔记（iOS 27.2 SDK / Xcode 27.2，从 swiftinterface 与头文件核对，2026-11-12）

写代码前先查这里；与记忆不一致时以本文件为准。本文签名来自 SDK 只读核对，标"推断"的是用法推断、未编译验证。

## 1. iPhone Duo / 自适应（SwiftUICore + SwiftUI）

新 API 标 `@available(anyAppleOS 27.1, *)`，App 代码里写 `if #available(iOS 27.1, *)`。部署目标 iOS 26，所以以下 Duo API 全部要放在 27.1 分支里，并保留普通自适应后备路径。

### 1.1 ArrangementView（半折叠主/次区布局）
```swift
struct ArrangementView<Primary: View, Secondary: View>: View {
  init(@ViewBuilder primary: () -> Primary, @ViewBuilder secondary: () -> Secondary) }
View.arrangementViewStyle(_ style: some ArrangementViewStyle) -> some View
// 样式：.split（SplitArrangementViewStyle）、.overlay、.automatic（文档称解析为 split）
// Split/Overlay 样式有 init() 和 .axes(_ axes: Axis.Set)，如 .split.axes(.horizontal)
```
子内容上的修饰符（不是加在 ArrangementView 上）：
- `splitArrangementLayoutRatio(_ ratio: CGFloat?)`
- `splitArrangementLayoutRatio(minHorizontal:idealHorizontal:maxHorizontal:minVertical:idealVertical:maxVertical:)`（均 `CGFloat? = nil`）
- `splitArrangementLayoutSize(minWidth:idealWidth:maxWidth:minHeight:idealHeight:maxHeight:)`
- `splitArrangementFixedLayoutSize(horizontal: Bool = true, vertical: Bool = true)`
- overlay 用 `overlayArrangementEdge(_: VerticalEdge?)` / `(_: HorizontalEdge?)`

环境值：`\.splitArrangementAxis: Axis?`（不在 split 内为 nil）、`\.overlayArrangementZIndex: Int`。
`ArrangementViewStyle` 协议是 `@MainActor`，`makeBody(configuration:)`，configuration 有 `primary`、`secondary`。
注释未说明 split 是否自动对齐折痕 → 自己用保留区域避让关键控件。

### 1.2 铰链（只能经 onHingeChange 取，没有环境值）
```swift
struct DeviceHinge: Hashable, Sendable { var status: DeviceHinge.Status; var angle: Angle }
struct DeviceHinge.Status: Hashable, Sendable { static var closed, partiallyOpen, fullyOpen }  // 是 struct 不是 enum，switch 需 default
struct DeviceHingeContext: Equatable, Sendable { var hinge: DeviceHinge? }   // nil = 无铰链或不可用
View.onHingeChange(isEnabled: Bool = true,
                   _ action: @escaping (_ oldContext: DeviceHingeContext, _ newContext: DeviceHingeContext) -> Void) -> some View
```
没有 posture / FoldState / 桌面姿态 API；"半折叠"用 `status == .partiallyOpen` 近似。PRD 要求铰链只用于交互细节反馈，不驱动布局。角度连续且有噪声（第三方资料）。

### 1.3 保留区域（折痕 / 遮挡）
```swift
struct ReservedRegion: Hashable, Identifiable, Sendable { id; kind: Kind; frame: CGRect; margins: EdgeInsets; isActive: Bool }
struct ReservedRegion.Kind { static var occlusion, division }   // division = 折痕（元素应在此分成两块）；occlusion = 被遮挡区域（如摄像头）
struct ReservedRegion.QueryOptions: OptionSet { static var includeInactive }
GeometryProxy.reservedRegions(kind: ReservedRegion.Kind, options: ReservedRegion.QueryOptions = [],
                              layoutDirectionBehavior: LayoutDirectionBehavior = .mirrors) -> [ReservedRegion]
```
frame 在该 GeometryProxy 的坐标空间且含 margins（推断）。第三方资料：division 只在折叠姿态激活、平展时宽度为 0，状态离散稳定，适合驱动布局避让。
不要用 ReservedRegion 的 CustomStringConvertible 等（27.2 才有）。

### 1.4 TabView / 迷你播放条（iOS 26 即可用，无需分支）
```swift
.tabViewStyle(.sidebarAdaptable)                                   // iOS 18
.tabViewBottomAccessory { MiniPlayerView() }                       // iOS 26.0
.tabViewBottomAccessory(isEnabled: Bool) { ... }                   // iOS 26.1
@Environment(\.tabViewBottomAccessoryPlacement) var placement      // TabViewBottomAccessoryPlacement?：.inline / .expanded / nil
.tabBarMinimizeBehavior(.onScrollDown)                             // iOS 26：.automatic/.onScrollDown/.onScrollUp/.never
```
iOS 27.0 起：`EnvironmentValues.isTabViewSidebarAvailable`、`defaultTabBarPlacement(_: AdaptableTabBarPlacement)`（.automatic/.tabBar/.sidebar）、`presentationPlacement(_:)`（至少 .automatic/.leading）。

### 1.5 UIKit 对应（27.1，一般用不到）
`UIHinge`（status/angle 弧度）、`UIHingeInteraction`、`UIView.reservedRegions(ofKind:)`、`UIArrangementViewController`、`UISplitArrangement`、`UIOverlayArrangement`。

### 1.6 第三方资料要点（非官方，仅供参考）
- Duo 内屏约 626×890 pt（regular × regular，宽高比约 1.4），外屏 compact 宽 × regular 高；建议快照尺寸 626×890、466×678。
- 避免 `UIScreen.main`；系统组件自动适配，自定义视图需自己处理折痕。

## 2. MusicKit（iOS 27.2 SDK）

**模块注意**：`ArtworkImage`、`musicSubscriptionOffer`、`MusicSubscriptionOffer`、`musicPicker` 在 `_MusicKit_SwiftUI`（cross-import overlay），同时 `import MusicKit` 和 `import SwiftUI` 即可见。
**并发注意**：MusicPlayer 系列（ApplicationMusicPlayer、Queue、State、Queue.Entry）、MusicCatalogSearchRequest/Response、MusicLibraryRequest、MusicLibrary **未声明 Sendable**；MusicItem 系列（Song/Album/…）、MusicItemID、MusicItemCollection、Artwork、MusicSubscription、MusicCatalogResourceRequest/Response、MusicLibrarySearchRequest 是 Sendable。播放器相关调用放在 MainActor 上。

### 2.1 授权与订阅
```swift
MusicAuthorization.currentStatus                       // .notDetermined / .denied / .restricted / .authorized
await MusicAuthorization.request() -> Status           // 不 throws
try await MusicSubscription.current                    // canPlayCatalogContent, canBecomeSubscriber, hasCloudLibraryEnabled
for await sub in MusicSubscription.subscriptionUpdates { }   // AsyncSequence，非 Sendable，在同一 task 里迭代
// SwiftUI（iOS 15+）
.musicSubscriptionOffer(isPresented: Binding<Bool>, options: MusicSubscriptionOffer.Options = .default,
                        onLoadCompletion: @escaping ((any Error)?) -> Void = { _ in })
MusicSubscriptionOffer.Options(action: .subscribe, messageIdentifier: .playMusic /* .join/.addMusic */, itemID: MusicItemID?, affiliateToken:, campaignToken:)
```
错误：`MusicSubscription.Error`（unknown/permissionDenied/privacyAcknowledgementRequired）、`MusicTokenRequestError`（…userTokenRevoked、userNotSignedIn、privacyAcknowledgementRequired…）。

### 2.2 播放：ApplicationMusicPlayer（继承 MusicPlayer）
```swift
let player = ApplicationMusicPlayer.shared
player.queue = ApplicationMusicPlayer.Queue(for: songs, startingAt: song)     // 也有 init(album:startingAt:)、init(playlist:startingAt:)、init(entries, startingAt:)
try await player.prepareToPlay(); try await player.play(); player.pause(); player.stop()
try await player.skipToNextEntry(); try await player.skipToPreviousEntry(); player.restartCurrentEntry()
player.playbackTime            // TimeInterval，可赋值 = seek
player.isPreparedToPlay
player.state.playbackStatus    // .stopped .playing .paused .interrupted .seekingForward .seekingBackward
player.state.repeatMode        // RepeatMode?：.none .one .all（Optional！）
player.state.shuffleMode       // ShuffleMode?：.off .songs（Optional！）
player.state.objectWillChange  // State 与 Queue 都是 Combine ObservableObject；iOS 26.4+ 另 conform Observation.Observable
player.queue.currentEntry      // Queue.Entry?（可 set）
try await player.queue.insert(items, position: .afterCurrentEntry)   // 或 .tail；单个 item / entries 重载都有
player.queue.entries           // ApplicationMusicPlayer.Queue.Entries：MutableCollection + RangeReplaceableCollection（可 remove/insert/move）
player.queue.affectsListeningHistory   // iOS 26.4+
player.transition = .crossfade        // iOS 18+
```
`Queue.Entry`：`id: String`（不是 MusicItemID）、`title`、`subtitle: String?`、`artwork: Artwork?`、`item: Entry.Item?`（`.song(Song)` / `.musicVideo(MusicVideo)`）、`isTransient`、`startTime/endTime`。可 `Queue.Entry(_ playableItem, startTime:endTime:)`。
可播放（PlayableMusicItem）：Song、Album、Playlist、Station、Track、Playlist.Entry、RecentlyPlayedMusicItem、Queue.Entry.Item。非订阅用户能否播放某项看 `playParameters != nil` + 订阅状态。

### 2.3 请求
- `MusicCatalogSearchRequest(term:types:)`：`limit`、`offset`、`includeTopResults`；响应 `songs/albums/artists/playlists/stations/topResults…` 均为 `MusicItemCollection`，分页用集合的 `hasNextBatch` / `nextBatch(limit:)`。
- `MusicCatalogResourceRequest<Song>(matching: \.id, equalTo:)` / `(matching: \.isrc, equalTo:)` / `(matching: \.id, memberOf: [...])`；Album 可按 `\.upc`。iOS 26.4+ `options = [.findEquivalents]`；iOS 27 `response.item(for: id)`。
- `MusicLibraryRequest<Song>()`：`limit`、`offset`（非 Optional）、`includeOnlyDownloadedContent`；
  - `filter(matching: \.title, contains:)`、`filter(matching: \.artistName, equalTo:)`、`filter(matching: \.id, memberOf:)`、`filter(matching: \.genres, contains: genre)`、`filter(text:)`
  - `sort(by: \.playCount, ascending:)`；Song 可排序：title、albumTitle、artistName、composerName、discNumber、duration、**lastPlayedDate、libraryAddedDate、playCount**、trackNumber
  - **playCount / lastPlayedDate / libraryAddedDate / duration 只能排序不能过滤；isrc、genreNames 不能过滤也不能排序** → 规则引擎需取回后在本地求值
  - Album 排序：artistName、releaseDate、title、trackCount、lastPlayedDate、libraryAddedDate；Artist：albumCount、libraryAddedDate、name；Playlist：lastPlayedDate、libraryAddedDate、name
- `MusicLibrarySectionedRequest<Section, Item>`（如按 Album/Artist/Genre 分组）。
- `MusicLibrarySearchRequest(term:types:)`：`limit`（无 offset）；types 可为 Song/Album/Artist/Playlist/MusicVideo。
- `MusicRecentlyPlayedRequest<Song>` / `MusicRecentlyPlayedContainerRequest`（album/playlist/station）：`limit`、`offset`。
- `MusicPersonalRecommendationsRequest()`：`limit`、`offset`；`response().recommendations: MusicItemCollection<MusicPersonalRecommendation>`，每项 `id`、`title?`、`reason?`、`nextRefreshDate?`、`albums` / `playlists` / `stations`、`items`——元素是 enum `MusicPersonalRecommendation.Item`（`.album(Album)` / `.playlist(Playlist)` / `.station(Station)`，非 frozen，switch 要 `@unknown default`），不是 PlayableMusicItem，按 case 取具体类型。响应里没有“为什么为空”的字段（新账户、未订阅、地区都可能为空）。
  - 相似艺人：`artist.with([.similarArtists])` → `similarArtists: MusicItemCollection<Artist>?`；电台：`Artist.station`、`Song.station`（`with([.station])`），Album / Playlist 没有 station。资料库艺人 / 歌曲要先换成曲库对象（App：艺人用 `with(_:preferredSource: .catalog)`，歌曲按曲库 ID / ISRC 找），行为待真机（M0 C2、C3）。
  - `Station`：PlayableMusicItem、Sendable；`id`、`name`、`isLive`、`artwork?`、`playParameters?`、`stationProviderName?`、`url?`。没有 StationsRequest，按 ID 用 `MusicCatalogResourceRequest<Station>(matching: \.id, equalTo:)`；播放 `ApplicationMusicPlayer.Queue(for: [station])`。电台队列条目是否为歌曲、切歌限制待真机（M0 C4）。
- `MusicCatalogChartsRequest(genre:kinds:types:)`：kinds `.mostPlayed/.cityTop/.dailyGlobalTop`。

### 2.4 模型字段
- `Song`：id、title、artistName、albumTitle?、duration?、genreNames、**isrc?**、releaseDate?、artwork?、playParameters?、url?、hasLyrics、trackNumber?、discNumber?；iOS 16+：**playCount?、lastPlayedDate?、libraryAddedDate?**；关系 `.albums/.artists/.genres/.station`。
- `Album`：title、artistName、trackCount、genreNames、releaseDate?、upc?、isCompilation?、lastPlayedDate?、libraryAddedDate?；关系 `.tracks/.artists/.relatedAlbums`。
- `Artist`：name、artwork?、genreNames?（Optional）、libraryAddedDate?；关系 `.albums/.topSongs/.similarArtists/.station`。不可播放。
- `Playlist`：name、curatorName?、shortDescription?、kind?、lastModifiedDate?、lastPlayedDate?、libraryAddedDate?、playParameters?；关系 `.tracks/.entries`。
- `Station`：name、isLive、artwork?、playParameters?。`Track`：`.song(Song)` / `.musicVideo(MusicVideo)`，字段镜像 Song。
- `Artwork.url(width:height:) -> URL?`（资料库条目的 URL 可能需 MusicKit 解析，界面优先用 `ArtworkImage(artwork, width:height:)`）；还有 `backgroundColor`、`primaryTextColor` 等 CGColor?（可用于动态配色）。
- `try await item.with([.tracks, .artists])`；iOS 16+ `with(_:preferredSource: .catalog / .library)`。
- `MusicItemCollection`：`hasNextBatch`、`nextBatch(limit:)`、`+=`。
- `MusicItemID(rawValue)`，`.rawValue: String`。

### 2.5 资料库写入（iOS 16+；1.1 用，经 PlaylistWriteGateway）
```swift
try await MusicLibrary.shared.add(item)                                   // Song/Album/Playlist/Track/MusicVideo
try await MusicLibrary.shared.createPlaylist(name:description:authorDisplayName:items:) -> Playlist
try await MusicLibrary.shared.add(item, to: playlist) -> Playlist         // 追加
try await MusicLibrary.shared.edit(playlist, name:description:authorDisplayName:items:) -> Playlist   // items 是替换还是追加未说明 → M0 真机验证（决定同步分支 A/B）
```
`MusicLibrary.Error`：unknown、permissionDenied、unableToAddItem、itemAlreadyAdded、playlistNotInLibrary、addToPlaylistFailed、createPlaylistFailed、editPlaylistFailed。
**没有**删除资料库条目、删除歌单、移除歌单曲目、重排歌单的 API。

### 2.6 iOS 27 新增
- `MusicCatalogResourceResponse.item(for: MusicItemID)`（27.0）
- `musicPicker(isPresented:title:selection:)`（27.0，_MusicKit_SwiftUI；selection 可为单个、数组或 MusicItemCollection，元素为 Song/MusicVideo/Track）

## 3. FoundationModels（端上模型；1.2 自然语言选曲 FR-REC-04）

所有用到的 API 都是 iOS 26.0 起（部署目标 26.0 可直接 `import FoundationModels`，不需要 entitlement）；27.0 新增的单独标注。App 实现见 `Services/NaturalLanguage/`。

### 3.1 可用性
```swift
let model = SystemLanguageModel.default
model.availability                 // @frozen：.available | .unavailable(UnavailableReason)
// UnavailableReason（非 frozen，switch 要 @unknown default）：deviceNotEligible / appleIntelligenceNotEnabled / modelNotReady
model.supportsLocale(Locale.current) -> Bool   // 同步；判断能否使用时优先用它，App 只在 available 时再查
```
- `SystemLanguageModel` 是 `Observable`（nonisolated 一致性）、`Sendable`：视图读 `availability` 会随系统状态刷新。
- App 映射成 `NaturalSelectionAvailability`（纯函数 `from(_:supportsLocale:)`）。

### 3.2 会话与结构化生成
```swift
let session = LanguageModelSession(model: .default, tools: [], instructions: String?)   // 另有 Instructions、构建器、transcript 版本
let response = try await session.respond(to: String, generating: T.self, includeSchemaInPrompt: true,
                                         options: GenerationOptions(samplingMode: .greedy, temperature: nil, maximumResponseTokens: 600))
response.content                    // T（@Generable）
session.prewarm(promptPrefix:)      // 预热（打开自然语言选曲输入界面时调用，见 FoundationModelsSelectionGenerator.prewarm()）
```
- `respond` 是 `nonisolated(nonsending)`：在调用方的隔离域上等待，MainActor 调用不会阻塞主线程（推理在系统进程里）。
- 同一会话一次只能有一个请求（否则 concurrentRequests）；App 每次请求新建会话。
- 27.0 另有 `respond(to:generating:options:contextOptions:metadata:)`（`ContextOptions(includeSchemaInPrompt:)`）；App 显式传 `includeSchemaInPrompt: true` 选 26.0 版本，避免重载歧义。
- `GenerationOptions(sampling:…)` 已弃用，用 `samplingMode:`；27.0 另有带 `toolCallingMode:` 的 init。
- 宏：`@Generable(description:)`（27.0 另有 `name:`、`representNilExplicitlyInGeneratedContent:`）、`@Guide(description:)`、`@Guide(description:, .anyOf([String]))`（参数可以是表达式，如 `ConditionDraft.Kind.allCases.map(\.rawValue)`）、数值 `.range(...)` / `.minimum` / `.maximum`、数组 `.maximumCount(n)` / `.count(...)`；可选属性可用（缺省即 nil）。宏在扩展里加 `init(_: GeneratedContent)`，不影响自写的 init。
- **App target 默认 MainActor 隔离：`@Generable` 类型要写 `nonisolated`**（`Generable` 继承 `SendableMetatype`，需要非隔离的一致性）。
- `GeneratedContent(json:)` 可从 JSON 构造（单测用）。

### 3.3 错误（两套都要接）
- iOS 26 运行时抛 `LanguageModelSession.GenerationError`（27.0 起弃用，非 frozen）：exceededContextWindowSize / assetsUnavailable / guardrailViolation / unsupportedGuide / unsupportedLanguageOrLocale / decodingFailure / rateLimited / concurrentRequests（都带 `Context(debugDescription:)`）、refusal(`Refusal(transcriptEntries:)`, Context)。
- 用 27 SDK 编译、在 iOS 27 上运行时改抛：`LanguageModelError`（27.0，`@nonexhaustive`）：contextSizeExceeded / rateLimited / guardrailViolation / refusal / unsupportedCapability / unsupportedTranscriptContent / unsupportedGenerationGuide / unsupportedLanguageOrLocale / timeout（各带同名结构体，都有公开 init）；`SystemLanguageModel.Error.assetsUnavailable`；`LanguageModelSession.Error`（concurrentRequests / transcriptMutationWhileResponding）；`GeneratedContent.ParsingError`。
- 部署目标 26.0 时使用弃用的 `GenerationError` 不出警告（Swift 只在部署目标 ≥ 弃用版本时报）；App 仍把两套映射集中在 `NaturalSelectionError.map(_:)`，新类型放在 `if #available(iOS 27, *)` 里，其余归“未知错误（带错误码）”。
- 两套错误的每个 case 都能在单测里构造（`NaturalSelectionErrorMappingTests`）。

### 3.4 不用的与限制
- 不用 `PrivateCloudComputeLanguageModel`（服务器端，违背“端上”）与 `Adapter`。
- 模拟器能否用取决于宿主 Mac 的 Apple 智能，不可靠 → DEBUG_PANEL 有模拟生成器，模拟器上默认打开。
- 模型随系统版本更新（27 SDK 里另有 `SystemLanguageModel.Variant`，App 未用）：同一描述在 26.x 与 27.x 上的输出可能不同，按 M0 N 组在真机复测；上下文窗口有限，指令 + 至多 40 个流派候选 + 200 字描述要保持精简。
