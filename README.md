# MusicMate（暂定名）

面向 Apple Music 订阅用户的 iOS 可定制播放器：用 MusicKit 搜索、播放、管理队列、浏览资料库，在此之上提供可导入的主题包、备用 App 图标，以及适配 iPhone Duo（外屏 / 展开 / 半折叠）和 iPad 的自适应布局。

- **名称**：MusicMate 是暂定名，正式产品名待定（PRD 15.3 节 D5，1.0 提审前定案），正式名不含 “Apple Music”。
- **商业模式**：免费下载；一次性买断的 MusicMate Pro 只解锁 App 自有功能（导入主题包、全部内置主题、备用图标；1.1 起含规则式智能歌单，1.2 起含把自然语言选曲的结果保存为智能歌单）。播放链路永久免费，无广告，无第三方统计。
- **产品需求**：[Apple Music 自定义播放器｜PRD v1.1](<Apple Music 自定义播放器｜PRD v1.1.md>)

## 1.0 范围

| 模块 | 1.0 交付 |
| --- | --- |
| 播放底座 | 授权与订阅检查；非订阅路径（已购 / 已同步内容可播，曲库内容打开官方订阅页）；搜索；播放与队列；迷你与完整播放器；冷启动恢复（恢复后保持暂停）；锁屏、控制中心、耳机等系统控制 |
| 主题 | 5 套内置主题（“默认”“夜色”免费，“黑胶”“纸本”“霓虹”需 Pro）；`.mtheme` 主题包离线导入、预览、一键切换、回退与删除；ThemeValidator 校验 |
| App 图标 | 默认 + Noir / Vinyl / Neon 三款备用图标（各含浅色 / 深色 / 着色），可随主题切换 |
| 自适应布局 | 正在播放页 compact / wide / halfFold 三种形态 × classic / vinyl 两个模板；可用宽度 ≥ 860 pt（iPhone Duo 内屏横持、iPad 横屏与 13 英寸竖屏）时显示常驻“正在播放 / 队列”栏；Duo 专属 API 走 iOS 27.1+ 分支；iPad 复用宽布局 |
| 资料库 | 歌曲、专辑、艺人、歌单的浏览、筛选、排序（只读，不出现任何写入入口） |
| 商业化 | StoreKit 2 非消耗型内购、恢复购买、Pro 门控 |
| 调试与诊断 | 隐藏调试面板（只编入 Debug / Beta 构建）；公开诊断页（所有构建） |

规则式智能歌单、资料库整理、收听日志随 1.1 交付，推荐、电台与自然语言选曲随 1.2 交付（见下两节）。

## 1.1 范围

| 模块 | 1.1 交付 |
| --- | --- |
| 智能歌单（Pro） | 资料库页左上角入口；规则由 AND 条件组成（流派、艺人、加入时间、最近播放 / 未播放、播放次数等），编辑时即时预览命中 / 未知 / 不匹配（未知单列，不当作 0）；规则在 App 内是动态视图，每次打开重新计算；可同步到 Apple Music 歌单，写入前展示影响范围并二次确认，同步记录防重复提交。发布默认“只增不减”（分支 B，可另存为新歌单），M0 真机确认 `edit` 为替换语义后可切到“同步后与规则一致”（分支 A） |
| 批量选择 | 资料库“歌曲”列表点“选择”多选 → 播放下一首 / 稍后播放 / 加入歌单…（只列本 App 创建、未绑定规则的歌单，或新建歌单） |
| 重复歌曲 | 资料库页左上角“查找重复歌曲”：“同一录音”（ISRC 相同）与“可能重复”（标题、艺人相同且时长相近）两组；不删除任何歌曲，提示到“音乐”App 删除 |
| 收听日志 | 默认关闭，在 设置 > 收听日志与隐私 > 收听日志 开启；只记录本 App 内的播放，只存本机，保留最近 365 天、最多 5 万条；同一页可“查看记录”（按天分组）；可随时关闭或清除全部记录 |
| 资料库写入边界 | 只写本 App 创建的歌单（创建歌单、添加曲目）；不删除资料库内容，不编辑非本 App 创建的歌单，不重排任意现有歌单（PRD FR-LIB-03） |

批量选择、重复歌曲、收听日志免费；播放链路仍不受 Pro 影响。

## 1.2 范围

| 模块 | 1.2 交付 |
| --- | --- |
| 为你推荐 | 首页“最近播放”下方新增“为你推荐”区块，点“查看全部”进入整页：Apple Music 个性化推荐货架（每个货架标“来自 Apple Music 推荐”）、相似艺人、电台；推荐为空时说明 Apple Music 暂时没有给出推荐、这不代表你没有偏好，失败可重试（PRD FR-REC-02） |
| 电台 | 推荐里的电台点按即播，需要 Apple Music 订阅（未订阅时打开官方订阅页）；电台播放期间队列不可编辑，随机 / 重复不可用；直播电台标“直播” |
| 根据本地规则的推荐 | “为你推荐”整页的“根据你的收听”分区，每张卡标“根据本地规则”并写明推荐原因：最近常听的艺人、收藏但最近没播放、完成率较高的流派、探索；只用本机的收听日志和资料库数据，在设备上计算；收听日志未开启或不足 20 条记录时只显示 Apple Music 推荐，不编造；首次进入“为你推荐”时邀请开启收听日志（与设置页同一邀请，只邀请一次）（PRD FR-REC-03） |
| 自然语言选曲 | 搜索页“用一句话描述想听的”（最多 200 字）：设备上的 Apple 端上模型（FoundationModels）把描述转成筛选条件与搜索词，用户审核后才执行“在资料库中挑选”“搜索 Apple Music”或“保存为智能歌单”（Pro）；设备或系统不支持端上模型时不显示入口；输入原文不写日志、不保存、不上传（PRD FR-REC-04，原定可顺延，已随 1.2 交付） |

推荐、电台、根据本地规则的推荐、自然语言选曲的挑选与搜索免费（电台需要 Apple Music 订阅，与 Pro 无关）；“保存为智能歌单”沿用 1.1 智能歌单的 Pro 权益；播放链路仍不受 Pro 影响。

## 1.3 范围

| 模块 | 1.3 交付 |
| --- | --- |
| MusicMate 歌单（本机歌单） | 只保存在 MusicMate 里的歌单，不写入 Apple Music 资料库，“音乐”App 和其他设备上看不到，所以可以随时增删、重命名、拖动排序。在 资料库 > 歌单 里和 Apple Music 的歌单排在同一个列表（本机歌单在前），名称后带“仅 MusicMate”角标；右上角“+”新建，左滑或长按可重命名、删除、设为快速收藏歌单 |
| 快速收藏与“添加到…” | 播放器里的星标一键把正在播放的歌加入 / 移出快速收藏歌单（在 设置 > 快速收藏 里选；没选时第一次收藏自动新建“我的收藏”）；“添加到…”选一个或多个 MusicMate 歌单，也可以当场新建。有竖向标签栏时（iPhone Duo 内屏横持等）两个按钮是屏幕一侧竖条里的一个独立组合，在听歌识曲按钮下方，全屏播放器里位置相同；其他设备上在播放器的歌名下方。电台推送的歌曲没有可保存的标识，不能收藏 |
| 导入到 Apple Music | MusicMate 歌单详情里的“导入到 Apple Music…”：把歌单里的歌写进 Apple Music 资料库，可以新建同名歌单（名称预填，可改），或加入 MusicMate 创建过的歌单；写入前确认，分批写入，失败可重试（沿用 1.1 的“加入歌单”流程与写入边界）。导入是一次性的复制：之后在 MusicMate 歌单里的增删不会同步过去，重复导入到同一个歌单会重复添加 |
| 听歌识曲 | 圆形悬浮按钮（不在标签栏里）：有竖向标签栏时在屏幕一侧的竖条里、标签栏上方，其他设备上在内容区右侧约三分之一高度处。点按后用麦克风听周围的音乐，ShazamKit 识别；结果可以播放、收藏、添加到 MusicMate 歌单，或在 Apple Music 中搜索。只在点按后使用麦克风，不保存录音，不保留识别历史 |
| 首页 | 右侧有常驻“正在播放”栏（宽布局）时，首页不再显示“上次播放 / 继续播放”卡片（常驻栏里已是同一首歌）；没有常驻栏时照常显示 |
| 资料库先显示歌单 | 资料库顶部的分类顺序改为 歌单 / 歌曲 / 专辑 / 艺人，打开资料库默认是歌单；每个歌单行尾有播放按钮，不用点进去就能从头播放整个歌单 |
| 资料库刷新 | 资料库列表支持下拉刷新；本 App 新建歌单或往歌单里加歌后，歌单列表自动重新载入 |

以上功能全部免费，不受 Pro 影响。真机验证项见 [M0 清单](docs/M0-device-verification.md) K 组。

## 环境要求

- **Xcode 27.2 / iOS 27.2 SDK**，Swift 6 语言模式。
- **部署目标 iOS 26.0**（PRD D2 暂定，M0 结束时定案）。iPhone Duo 相关 API（`ArrangementView`、`onHingeChange`、`reservedRegions`）标注 iOS 27.1，代码里一律放在 `if #available(iOS 27.1, *)` 分支内；iOS 26 走普通自适应后备路径。
- Core 包（`Packages/MusicMateCore`）的测试在 macOS 主机上运行，依赖 ZIPFoundation（SwiftPM 自动拉取）。
- 授权、订阅、播放、内购与 Duo 硬件行为只能在真机验证；模拟器上只用 Mock 数据。

## 目录结构

```text
MusicMate/                  App 源码
├─ App/                     入口、AppEnvironment（全局装配，进程内唯一）、AppRouter、RootView、MainTabView、截图钩子 AppDemoScreen
├─ DesignSystem/            主题 Token 在 SwiftUI 中的落地：配色方案、主题图片加载与排布、封面占位图、动态封面配色
├─ Features/                页面：Home、Search、Library、Detail、NowPlaying、Themes、Settings、Store、Onboarding、Adaptive、Common、Debug（整目录仅 DEBUG_PANEL）；1.1 / 1.2 新增的见下
│  ├─ Library/Selection/    1.1：资料库多选模式，批量“播放下一首 / 稍后播放”和“加入歌单”面板
│  ├─ Library/Duplicates/   1.1：重复歌曲列表（同一录音 / 可能重复）
│  ├─ SmartRules/           1.1：智能歌单的规则列表、规则编辑器（含即时预览）与详情，以及同步为 Apple Music 歌单的流程
│  ├─ ListeningLog/         1.1：收听日志的设置页、邀请卡和按天分组的记录列表
│  ├─ Recommendations/      1.2：“为你推荐”整页：Apple Music 推荐、相似艺人、电台，以及“根据本地规则”的推荐分区与来源标注
│  ├─ NaturalSelection/     1.2：自然语言选曲：输入描述，确认模型给出的选曲结果后才执行
│  ├─ LocalPlaylists/       1.3：MusicMate 歌单在资料库歌单列表里的行、详情页（含“导入到 Apple Music…”）、“添加到…”面板、播放器的收藏组合
│  └─ Recognition/          1.3：听歌识曲的悬浮按钮（按有无竖向标签栏决定位置）与识别面板
├─ Services/                Music（MusicKit 仓库与 Mock）、Player（PlayerCoordinator 与播放引擎）、Theme、Store（StoreKit 2）、Icons、Logging
│  ├─ Library/              1.1：资料库写入（建歌单、加歌，含 Mock）、App 创建的歌单记录、智能歌单同步服务与同步分支策略
│  ├─ Listening/            1.1：ListeningRecorder，把本 App 内的播放记进收听日志
│  ├─ NaturalLanguage/      1.2：自然语言选曲服务：输入校验、可用性判断、提示词、FoundationModels 端上模型生成（含 Mock）
│  └─ Recognition/          1.3：MusicRecognitionService（ShazamKit 识别，含 Mock）；本机歌单的存储 LocalPlaylistStore 在 Library/ 里
└─ Resources/               素材：App 图标与备用图标、图标预览、内置主题素材
MusicMateTests/             App 单测（Swift Testing，模拟器运行）
Packages/MusicMateCore/     与 UI 无关的核心包：Archive（ZIP）、Models、Persistence（JSONFileStore）、Theme（清单解析、校验、可读性、主题库）
└─ Sources/MusicMateCore/   上面这些模块，以及 1.1 / 1.2 新增的：
   ├─ Rules/                1.1：智能歌单规则：条件谓词与编解码、求值（命中 / 未知 / 不匹配）、歌单同步（PlaylistSync）
   ├─ Library/              1.1：DuplicateDetector，识别重复歌曲
   ├─ Listening/            1.1：收听事件、播放会话跟踪与收听日志存储
   ├─ Recommendation/       1.2：根据本地规则的推荐计算与推荐理由
   └─ NaturalLanguage/      1.2：端上模型输出的选曲草稿（SelectionDraft）及其校验
Config/                     xcconfig（Shared / Debug / Beta / Release）、Info.plist、Products.storekit
ThemeSpec/                  主题包规范：README、JSON Schema、示例、模板、测试夹具、打包产物
tools/                      Python 工具：主题校验与打包、图标 / 内置主题 / 示例素材生成、夹具生成
scripts/                    build.sh、test-core.sh、test-app.sh
docs/                       文档（见文档地图）
```

## 构建与测试

脚本输出已精简，失败时只打印错误行。

| 命令 | 作用 |
| --- | --- |
| `scripts/build.sh [Debug\|Beta\|Release]` | 为 iOS 模拟器编译指定配置，默认 Debug |
| `scripts/test-core.sh` | Core 包单测（macOS 主机，快） |
| `scripts/test-app.sh` | 在模拟器上跑 App 单测 |

- 同时跑多个构建（多人或多个代理并行）时，用环境变量 `DERIVED_DATA` 给每个任务单独的 DerivedData，避免争用：

  ```sh
  DERIVED_DATA=/tmp/mm-dd-<任务名> scripts/build.sh Beta
  ```

- 测试框架是 Swift Testing（`@Test`、`#expect`）。PRD 16 节各 E2E 用例与测试文件的对应见 [docs/E2E-matrix.md](docs/E2E-matrix.md)。
- 脚本只面向模拟器；真机运行、Archive 和上传用 Xcode。

## 首次在真机运行

1. **Bundle ID 与签名团队**：
   - Bundle ID 前缀（`Config/Shared.xcconfig` 的 `BUNDLE_ID_PREFIX`）：默认 `com.example`。在仓库根目录运行 `scripts/set-bundle-prefix.sh <你的反向域名>`（例如 `scripts/set-bundle-prefix.sh com.yourname`），脚本同时改 `BUNDLE_ID_PREFIX` 与 `Config/Products.storekit` 里的 Pro 商品 ID，并打印改动。App 的 Bundle ID 是 `<前缀>.musicmate`，测试 target 是 `<前缀>.musicmate.tests`。
   - `DEVELOPMENT_TEAM`：在 `Config/Shared.xcconfig` 里填你的团队 ID。
   - 这些是本机设置（包括脚本改动的两个文件），不要提交。
2. **开启 MusicKit 服务**：在 Apple Developer 后台 Certificates, Identifiers & Profiles > Identifiers 找到（或新建）`<前缀>.musicmate` 的 App ID，在 App Services 里勾选 MusicKit。不开启时，曲库搜索等需要开发者令牌的请求会失败。
3. **Pro 商品 ID**：固定为 `<Bundle ID>.pro`（`EntitlementStore` 由 Bundle ID 推导，默认即 `com.example.musicmate.pro`）。
   - 沙盒 / TestFlight 购买：在 App Store Connect 建同 ID 的非消耗型内购，并确认付费 App 协议已生效。
   - 本地 StoreKit 测试：`Config/Products.storekit` 里的 productID 必须与之一致（默认 `com.example.musicmate.pro`）。用第 1 步的脚本改前缀会一并改好；手动改 `BUNDLE_ID_PREFIX` 时要同步改这里，否则 Pro 页会显示商品不可用。
4. **StoreKit Configuration**：Xcode 菜单 Product > Scheme > Edit Scheme… > Run > Options，确认 StoreKit Configuration 是 `Products.storekit`（scheme 里存的是相对路径 `../../Config/Products.storekit`，偶尔需要重新选一次）。选它时购买走本地 StoreKit 测试；要测沙盒购买，改成 None。
5. **账户**：真机登录有 Apple Music 订阅的 Apple ID，首次启动在引导页点“继续”完成授权。没有订阅也能用，但曲库内容只能打开官方订阅页（非订阅路径）。
6. 其余真机验证项（系统控制、Duo、内购、资料库写入能力矩阵等）见 [docs/M0-device-verification.md](docs/M0-device-verification.md)。

## 模拟器与 Mock 数据

模拟器上没有 Apple Music 账户，所以 **Debug / Beta 构建在模拟器上默认使用 Mock 数据**（`MockMusicRepository`，并模拟“已授权、已订阅”），可在调试面板 > 开关 >“使用假数据（Mock）”切回真实数据。Release 构建不含任何 Mock 代码。

### 启动参数（仅 Debug / Beta 构建）

在 Xcode 的 Edit Scheme… > Run > Arguments > Arguments Passed On Launch 添加，或用命令行：

```sh
# com.example 换成你的 BUNDLE_ID_PREFIX
xcrun simctl launch booted com.example.musicmate -MMDemoScreen nowPlaying:vinyl:halfFold
```

`-MMDemoScreen <值>` 启动后直接打开指定界面（截图与 UI 调试用）：

| 值 | 打开 |
| --- | --- |
| `main` | 跳过首启引导，假数据，带一条暂停的示例队列（迷你播放条可见） |
| `home` | 同 `main`，停在首页 |
| `onboarding` | 强制显示首启引导页 |
| `search:<关键词>` | 假数据，切到搜索并立即搜索该词 |
| `library:<kind>` | 假数据，切到资料库的对应种类；kind 为 `songs`、`albums`、`artists`、`playlists` |
| `nowPlaying[:<模板>[:<形态>[:queue]]]` | 假数据示例队列（只准备、不播放），打开正在播放页；模板为 `classic` 或 `vinyl`（省略时为 `classic`），形态为 `compact`、`wide`、`halfFold`（省略时按窗口自动选择；`halfFold` 注入模拟折痕）；末段 `queue` 时一打开就是“队列已打开”（封面区换成队列，如 `nowPlaying:classic:wide:queue`） |
| `themeCenter` | 主题中心 |
| `themePreview:<主题 ID>` | 主题中心 + 指定主题的预览页 |
| `iconPicker` | 主题中心 → App 图标选择页 |
| `importReview:<.mtheme 绝对路径>` | 主题中心 + 该文件的导入审核面板（为了显示检查结果会模拟 Pro）；路径须以 `/` 开头 |
| `settings` | 跳过首启，切到设置标签 |
| `diagnostics` | 设置 > 诊断信息页 |
| `debugPanel` | 设置 > 调试面板 |
| `smartRules` | 假数据，资料库 > 智能歌单列表 |
| `smartRuleEditor` | 同 `smartRules`，再弹出示例规则（最近 90 天没听且播放次数超过 5 次，不保存）的编辑器 |
| `librarySelect` | 假数据，资料库“歌曲”列表进入选择模式并预选前 3 首 |
| `addToPlaylist` | 同 `librarySelect`，再弹出“加入歌单”面板 |
| `duplicates` | 假数据，资料库 > 重复歌曲页（含“同一录音”与“可能重复”样例） |
| `listeningLog` | 同 `settings`，再推入“收听日志”设置页 |
| `listeningLogList` | 清空收听日志后写入示例记录（开启记录），设置 > 收听日志 > 查看记录 |
| `recommendations` | 假数据，切到首页并推入“为你推荐”整页（3 个 Apple Music 货架、相似艺人、电台） |
| `recommendations:empty` | 同 `recommendations`，假数据的推荐与电台为空（空态说明）；推入前关掉收听日志并清空记录（`recommendations`、`recommendations:failed` 同样） |
| `recommendations:failed` | 同 `recommendations`，假数据的推荐与电台返回网络错误（失败态与“重试”） |
| `recommendations:local` | 同 `recommendations:empty`，推入前清空收听日志并写入示例记录（开启记录），“根据本地规则”的卡片出现在首屏附近 |
| `stationNowPlaying` | 跳过首启，假数据，播放假数据推荐里的直播电台（Mock 引擎，没有声音）并打开正在播放页（电台标签、队列页说明、禁用的随机 / 重复） |
| `naturalSelection` | 假数据 + 模拟模型，切到搜索并打开自然语言选曲面板，输入框预填“适合深夜写代码的歌” |
| `naturalSelection:review` | 同 `naturalSelection`，但预填“很久没听、以前常听的歌”并自动生成，停在审核页（模拟模型给出“最近 90 天未播放 + 播放次数 ≥ 5”两个条件和搜索词“怀旧金曲”，挑选、搜索、保存三个操作都有） |

其他启动参数：

- `-MMCreaseOverlay`：叠加显示折痕与保留区域（红 = division，黄 = occlusion，绿虚线 = 安全区）以及顶部一行窗口尺寸与安全区；调试面板 > 开关 >“折痕与安全区叠加层”是同一开关。
- `-MMInterfaceOrientation landscape|portrait`：启动后请求界面方向（截图用；iPad 上系统会忽略，iPhone 未验证）。

## 构建配置与调试面板

| 配置 | 编译条件 | 用途 | 调试面板 / Mock / 模拟 Pro |
| --- | --- | --- | --- |
| Debug | `DEBUG DEBUG_PANEL` | 日常开发、模拟器、真机调试 | 有 |
| Beta | `BETA DEBUG_PANEL` | 单独 Archive 并上传 TestFlight（优化级别同 Release） | 有 |
| Release | 无 | 提交 App Store 审核 | 无（编译期排除） |

- 调试面板、模拟 Pro、Mock 数据切换、能力矩阵探测、上面的启动参数钩子只能写在 `#if DEBUG_PANEL … #endif` 内，不用运行时判断。审核条款 2.5.19 不允许隐藏或休眠功能进入上架包，运行时隐藏的代码仍在包里。
- 调试面板入口：**设置 > 关于 > 版本号 3 秒内连点 7 次**（只在 Debug / Beta 构建有反应）。资料库写入能力矩阵探测：调试面板 > 工具 > API 能力矩阵（歌单写入）> 运行探测（步骤见 M0 清单 W 组）。
- 公开诊断页 **设置 > 帮助 > 诊断信息** 存在于所有构建：只读，用户可主动导出诊断日志；日志不含资料库内容和听歌记录。
- 每个版本上传两次：Beta 构建给 TestFlight，Release 构建提审。Archive 前在 Edit Scheme… > Archive 里切换 Build Configuration。验收方法见 E2E-18（[M0 清单](docs/M0-device-verification.md)的“发布流程”一节）。

## 文档地图

| 位置 | 内容 |
| --- | --- |
| [PRD v1.1](<Apple Music 自定义播放器｜PRD v1.1.md>) | 产品需求、里程碑、E2E 验收矩阵、已定决策与待决问题 |
| [docs/themes/](docs/themes/README.md) | 主题文档入口：用户指南、常见问题与排错、主题制作快速入门、开发者指南 |
| [ThemeSpec/](ThemeSpec/README.md) | 主题包规范：字段、可读性规则、图片要求、安全限制、错误码，以及 Schema、示例、模板、夹具和校验 / 打包工具的用法 |
| [docs/dev/ARCHITECTURE.md](docs/dev/ARCHITECTURE.md) | App 架构（权威定义）：装配、数据层、播放、外观、商业化、导航与布局、调试 |
| [docs/dev/CONVENTIONS.md](docs/dev/CONVENTIONS.md) | 开发约定：构建与测试、构建配置、Swift / UI 规范、日志与隐私、测试 |
| [docs/dev/sdk-api-notes.md](docs/dev/sdk-api-notes.md) | iOS 27.2 SDK 的 Duo 与 MusicKit API 笔记，含待真机验证的点 |
| [docs/dev/theme-manifest-v1.md](docs/dev/theme-manifest-v1.md) | 主题清单 v1 的开发侧说明 |
| [docs/M0-device-verification.md](docs/M0-device-verification.md) | M0 真机验证清单、M0 退出条件、D2 决定点 |
| [docs/E2E-matrix.md](docs/E2E-matrix.md) | PRD 16 节 18 条 E2E 用例与实现位置、自动化测试、待真机部分的对照 |
| 截图：[docs/screenshots/1.0/](docs/screenshots/1.0/README.md)、[docs/screenshots/1.1/](docs/screenshots/1.1/README.md)、[docs/screenshots/1.2/](docs/screenshots/1.2/README.md) | 各版本验收截图（模拟器 + `-MMDemoScreen`），每张注明设备、界面和观察 |
| [docs/compliance-checklist.md](docs/compliance-checklist.md) | 审核条款与 Apple Music Identity Guidelines 逐条核对、隐私营养标签建议 |
| [docs/app-review-notes.md](docs/app-review-notes.md) | 提审备注草稿（中英双语） |

## 后续路线

| 版本 | 内容 |
| --- | --- |
| 1.1（已完成） | 规则式智能歌单（Pro）、资料库整理（重复歌曲检测、批量加歌）、端侧收听日志，见 [1.1 范围](#11-范围)。同步发布默认分支 B（只增不减），M0 W4 真机确认 `edit` 为替换语义后可切到分支 A；E2E-08、09 的真机部分见 [E2E 对照表](docs/E2E-matrix.md)。 |
| 1.2（已完成） | 推荐：Apple Music 个性化推荐、相似艺人与电台、可解释的本地推荐卡片（只用本机数据，在设备上计算）；自然语言选曲（设备上的端上模型把描述转成可审核的筛选条件与搜索词；FR-REC-04 原定“可顺延”到 1.3，已随 1.2 交付），见 [1.2 范围](#12-范围)。真机部分见 [M0 清单](docs/M0-device-verification.md) C 组、N 组与 [E2E 对照表](docs/E2E-matrix.md)的“1.2 需求覆盖”。 |
| 1.3（已实现，待真机验证） | MusicMate 歌单（只存本机）、快速收藏与“添加到…”、导入到 Apple Music、听歌识曲（ShazamKit），见 [1.3 范围](#13-范围)。真机部分见 [M0 清单](docs/M0-device-verification.md) K 组与 [E2E 对照表](docs/E2E-matrix.md)的“1.3 需求覆盖”；提审前还要更新 App 隐私说明与麦克风用途文案的核对（[合规清单](docs/compliance-checklist.md)附录 A 第 7 条、附录 C）。 |
| 之后（不承诺时间） | 主题编辑器与主题社区。歌词不进入任何已排期版本。 |
