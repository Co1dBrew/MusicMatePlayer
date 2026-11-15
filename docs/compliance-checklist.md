# 合规核对清单（1.0 提审前）

PRD 第 14 节要求 1.0 提审前完成 4.5.2、5.1、2.5.2、2.5.19 的核对（风险 R6、R9、R12）。本表逐条列出要求、本 App 的做法、怎么核验。依据：PRD 1.4、6.3、第 9 节末“合规原则”、12.4 节；条款原文以提审当时的 App Review Guidelines 与 Apple Music Identity Guidelines 为准。

状态填 待核 / 通过 / 不通过，并写核对人与日期。

| 编号 | 要求 | 本 App 做法 | 如何核验 | 状态 |
| --- | --- | --- | --- | --- |
| C1 | **4.5.2(i)** 不得对 Apple Music 的访问收费或间接变现（内购、广告、索取用户信息等） | 授权、搜索、播放、队列、资料库浏览永久免费，播放链路任何环节没有付费墙。Pro 只门控自有功能：导入主题包（及应用已导入主题）、“黑胶”“纸本”“霓虹”三套内置主题、Noir / Vinyl / Neon 备用图标（1.1 起含规则式智能歌单，1.2 起含把自然语言选曲结果保存为智能歌单）。1.2 的推荐、电台、根据本地规则的推荐、自然语言选曲的挑选与搜索都免费（电台需要 Apple Music 订阅，由官方订阅页处理，与 Pro 无关）。播放链路不引用 EntitlementStore，AppRouter 也不读 Pro。无广告；没有账户体系，不索取用户信息 | ① 在 `MusicMate/Services/Player`、`Services/Music`、`Features/NowPlaying`、`Features/Search`、`Features/Library`、`Features/Detail`、`Features/Recommendations`、`Features/Home`、`Features/Common/TrackRow.swift` 中 grep `EntitlementStore`、`isPro`、`isUnlocked`、`ProLockedButton`、`proPaywall`，应无结果（有则逐条确认不在播放链路上）；`Features/NaturalSelection` 里的引用只应与“保存为智能歌单”有关（`isUnlocked(.smartRules)`）；② E2E-16：未购买状态完整走一遍播放（M0 S7） | 待核 |
| C2 | **4.5.2(i)** 播放须由用户发起，并提供播放、暂停、跳过等标准控件 | 冷启动只恢复队列并保持暂停，不自动开播；首页“继续播放”只在用户点按时播放；1.2 的电台、本地推荐卡片与自然语言挑选结果同样只在用户点按时播放；主题预览用示例数据，不发播放命令。迷你条与正在播放页提供播放 / 暂停 / 上一首 / 下一首，锁屏与控制中心由 `ApplicationMusicPlayer` 提供 | E2E-11；HomeModelTests；真机 M0 P1、P6、P7 | 待核 |
| C3 | **4.5.2(i)** 不得下载、上传或分享来自 MusicKit 的音乐文件 | 只经 `ApplicationMusicPlayer` 播放（1.2 的电台也是）；没有音频导出、缓存成文件或分享音频的功能；1.0 资料库只读，1.1 起只经 MusicKit 创建歌单、向本 App 创建的歌单添加曲目，不涉及音频文件 | 代码审查：grep `AVAssetExportSession`、`AVAssetWriter` 应无结果；逐个检查 `ShareLink` / 分享面板的用途，只能分享诊断日志等非音频内容 | 待核 |
| C4 | **4.5.2(ii)** 封面和元数据只能用于播放与歌单相关界面（含展示功能的商店截图），不得用于营销 | 封面只出现在正在播放页、迷你条、队列、搜索结果、资料库与详情页，以及 1.2 起“为你推荐”的推荐卡片（首页区块与整页，点按进入详情或播放）；动态封面配色只用于正在播放页。内置主题预览、主题中心卡片、示例主题包、营销素材一律用自制占位图（DesignSystem 的封面占位图；内置主题与示例素材由 `tools/gen_builtin_theme_assets.py`、`tools/gen_example_assets.py` 生成）。商店截图用占位封面（PRD 14 节） | 逐页目视：`-MMDemoScreen themeCenter`、`themePreview:<ID>`、`recommendations`（原首页主题推荐卡已于 UI5 删除）；ArtworkPlaceholderTests；商店截图与宣传图人工审阅 | 待核 |
| C5 | **4.5.2(ii)** MusicKit 不替代音乐授权（如在特定时刻播放特定歌曲、生成可分享的音视频） | 没有定时播放、闹钟、音视频生成或导出功能 | 功能清单审阅 | 待核 |
| C6 | **4.5.2(iii)** 访问 Apple Music 用户数据须在权限说明里写明；数据除支持或改进 App 体验外不得给第三方；不得用于识别用户 / 设备或定向广告 | 权限说明写明用于搜索、播放、浏览资料库和获取个性化推荐，并说明资料库内容和收听记录只在本机处理、不上传不出售。1.2 文案（已写入 pbxproj，App target 的 Debug / Beta / Release 三个构建配置）：“MusicMate 需要访问 Apple Music，用于搜索和播放曲目、浏览你的资料库，以及获取个性化推荐。资料库内容和收听记录只在本机处理，不会上传或出售。”（见附录 B；1.1 的文案没有“以及获取个性化推荐”）。资料库数据只在端上处理；没有广告与追踪。1.1 的收听日志（FR-REC-01）为端侧记录，默认关闭，由用户在设置中明示开启，用于“为你推荐”中“根据本地规则”的可解释推荐，不用于广告（PRD 第 9 节合规原则）。1.2：本地推荐只用本机收听日志与资料库数据在设备上计算；Apple Music 推荐、相似艺人与电台经 MusicKit 直接向 Apple 请求，不经第三方；自然语言选曲的描述由设备上的 Apple 端上模型处理，不上传 | 核对实际生效的文案与附录 B 一致（pbxproj 里 App target 的三个构建配置已换成 1.2 文案，真机上看授权弹窗确认）；抓包确认除 Apple 服务外没有其他域名 | 待核 |
| C7 | **5.1.1** 数据收集与存储：隐私政策、最少收集、用户可控 | 没有账户体系和自有服务器；本地只有 JSONFileStore（偏好、队列快照、Pro 缓存、已导入主题），1.1 起的智能歌单规则、同步记录与本 App 创建的歌单登记（只存本机），以及 1.1 起的收听日志目录（`ListeningLogStore`：Application Support 下按月分文件的 JSON Lines，标记为不参与 iCloud / 电脑备份；默认关闭，用户开启后才写入，保留最近 365 天、最多 5 万条，可在设置中清除）；1.2 没有新增本地存储：推荐与电台只在内存里，自然语言选曲的输入原文不保存、不写日志，选“保存为智能歌单”时只保存生成的规则（标题默认取模型摘要），与其他智能歌单相同；诊断日志由用户主动导出。**已有**：① App 内入口：设置 > 关于 > 隐私说明（本机说明页；`Config/Shared.xcconfig` 的 `PRIVACY_POLICY_URL` 填写后页尾显示隐私政策链接）；② App 自己的隐私清单 `MusicMate/Resources/PrivacyInfo.xcprivacy`（不追踪、不收集，Required Reason API 声明 C617.1、35F9.1）。**待补**：托管隐私政策页并把网址填进 `PRIVACY_POLICY_URL` 与 App Store Connect（草稿、占位符替换和免费托管方法见 [legal/README.md](legal/README.md)） | 设置页能打开隐私政策；Xcode Organizer 里对 Archive 执行 Generate Privacy Report 检查 | 待核 |
| C8 | **5.1.2** 数据使用与共享 | 不引入第三方统计、广告 SDK（PRD 1.5 节；D4 建议 1.0 不引入应用内匿名事件统计）；App target 没有远程 Swift 包，Core 包唯一外部依赖是 ZIPFoundation；1.2 的自然语言选曲用系统框架 FoundationModels（设备上推理），没有新增依赖；Apple Music 用户数据不进入任何统计 | 检查 `Packages/MusicMateCore/Package.swift` 与 project.pbxproj 的依赖；D4 定案记录 | 待核 |
| C9 | **5.1** 诊断日志 | 诊断页（设置 > 帮助 > 诊断信息）公开、只读，显示版本与构建号、设备与系统版本、授权与订阅状态、当前主题 ID；日志统一走 AppLog，只记事件类型、状态与错误码，不含歌曲名、艺人名、歌单名、资料库内容与听歌记录，也不含自然语言选曲的输入与生成内容（1.2，只记事件、数量、耗时与错误码）；导出由用户主动触发，经系统分享面板；收听日志（1.1 起）是用户开启的独立本地存储，与诊断导出相互独立，诊断日志不含收听日志 | 导出一份日志人工检查（M0 B5）；抽查 AppLog 调用点（含 `Services/NaturalLanguage/`）；AppLogTests | 待核 |
| C10 | **2.5.2** 不得下载、安装或执行会引入或改变功能的代码 | `.mtheme` 主题包是声明式资源（JSON 清单 + 图片），只能改外观 Token、图片，并在预置的布局模板与图标 ID 中选择；ThemeValidator 拒绝脚本、可执行文件、URL、符号链接与越界路径；只做离线导入，不从网络下载主题；App 不含解释器或动态加载 | ThemeSpec/README.md 的安全限制与错误码；Core 测试 ThemePackageSyntheticTests、ThemePackageFixtureTests（`scripts/test-core.sh`）；用 `tools/validate_theme.py` 校验含脚本 / 符号链接的包应被拒绝 | 待核 |
| C11 | **2.5.19** 不得包含隐藏、休眠或未说明的功能 | 调试面板、模拟 Pro、Mock 数据切换、能力矩阵探测、`-MMDemoScreen` / `-MMCreaseOverlay` 启动参数都在 `#if DEBUG_PANEL` 内；Release 配置的 `SWIFT_ACTIVE_COMPILATION_CONDITIONS` 为空，编译期排除；TestFlight 用单独的 Beta 构建；Release 只有公开诊断页，提审备注说明其用途。1.2 自然语言选曲的入口按设备能力显示：端上模型不可用（`availability.isAvailable == false`，如设备不支持、未开启 Apple 智能、模型尚未就绪）时 `NaturalSelectionEntry.isVisible` 为 false，入口完全不显示；没有服务器或远程开关，不属于隐藏或休眠功能，提审备注写明支持条件与体验路径；模拟模型 `MockSelectionGenerator` 只在 DEBUG_PANEL 构建 | E2E-18；对 Release 包做 strings 检查（M0 B2）；BuildFlavorTests；[提审备注](app-review-notes.md)；自然语言选曲入口在各可用性状态下的显示（M0 N1） | 待核 |
| C12 | **Apple Music Identity Guidelines** 命名、图标与标识 | 产品名 MusicMate（暂定，D5）不含 “Apple Music”；四款 App 图标为自制设计，不使用、不模仿 Apple Music 的图标、标志与配色；界面里提到 Apple Music 时用正确写法（两个词、首字母大写，不缩写），1.2 推荐货架的来源标签“来自 Apple Music 推荐”、电台的“需订阅 Apple Music”同样只做说明性提及；订阅入口用系统官方订阅页 `musicSubscriptionOffer`，不自制徽标；商店名称、副标题、关键词不含 “Apple Music”，描述里只做说明性提及（如“需要 Apple Music 订阅”） | 图标人工比对；检查本地化字符串里 “Apple Music” 的写法；审阅商店元数据；D5 定案 | 待核 |

条款编号说明：PRD 18.1 节记录 2.5.19 于 2026-11-12 核对过。较早版本的审核指南里，“隐藏、休眠或未说明的功能”这一要求在 2.3.1，提审时按当时原文再确认一次编号。

其他提审前顺带确认：设置页与 Pro 页都有“恢复购买”（3.1.1）；提审备注写明测试所需的 Apple Music 订阅账户（见 [app-review-notes.md](app-review-notes.md)）。

## 附录 A：隐私营养标签建议

建议在 App Store Connect 中选择 **“未收集数据”（Data Not Collected）**，追踪（Tracking）选“否”，不需要 ATT 授权弹窗。前提是以下几条成立，任何一条变化都要重新评估：

1. 没有自有服务器和第三方 SDK；Apple Music 资料库数据只在端上处理，不离开设备。
2. 诊断日志只在用户主动导出时交给系统分享面板，由用户决定发给谁，App 不自动上传。若改成 App 直接发送到开发者的服务器，需要申报“诊断”类数据。
3. 若用 MetricKit，负载只在本机记录、不上传，就不算收集；将来上传到自有服务器时，申报“诊断 > 崩溃数据 / 性能数据”（不关联身份、不用于追踪）。
4. 内购由 Apple 处理，App 只在本机核对权益，不把购买记录发往自有服务器。
5. 1.1 起的收听日志默认关闭，用户开启后只存在端上（不参与 iCloud / 电脑备份），不上传、不同步，仍属未收集，`PrivacyInfo.xcprivacy` 不需要改；有任何上传或同步都要重新申报。
6. 1.2 的推荐与自然语言选曲不改变结论：Apple Music 个性化推荐、相似艺人与电台由 MusicKit 直接向 Apple Music 请求（与搜索、播放相同，开发者接触不到）；“根据本地规则”的推荐只读本机收听日志与资料库，在设备上计算，结果不离开设备；自然语言选曲的描述由设备上的 Apple 端上模型（FoundationModels）处理，不上传，App 不保存、不写日志。仍属未收集，`PrivacyInfo.xcprivacy` 不需要改；改用服务器端模型、上传描述或推荐数据，都要重新申报。
7. 1.3 的 MusicMate 歌单、快速收藏只存在本机（`localPlaylists.json`），不上传、不同步，仍属未收集；“导入到 Apple Music…”经 MusicKit 写入用户自己的资料库，与 1.1 的“加入歌单”相同。听歌识曲用麦克风：声音由 ShazamKit 在设备上转成识别特征，再由系统交给 Apple 的 Shazam 服务匹配，App 不保存、不上传录音，也不保留识别历史，开发者接触不到音频与识别请求。**待核**：提审前按 Apple 当时的说明确认 ShazamKit 的使用不需要在隐私营养标签里申报“音频数据”（依据：数据不到开发者手里）；`PrivacyInfo.xcprivacy` 目前没有改。

## 附录 B：NSAppleMusicUsageDescription 现文案

> MusicMate 需要访问 Apple Music，用于搜索和播放曲目、浏览你的资料库，以及获取个性化推荐。资料库内容和收听记录只在本机处理，不会上传或出售。

- 这是 1.2 的文案：在 1.1 文案后补了用途“以及获取个性化推荐”（对应“为你推荐”，含其中“根据本地规则”的推荐；智能歌单、重复歌曲等整理功能和自然语言选曲归在“浏览你的资料库”里，没有单列）。1.1 起比 1.0 多了“和收听记录”，说明收听日志同样只在本机处理（对应 PRD 第 9 节合规原则）。
- 位置：`MusicMate.xcodeproj/project.pbxproj` 的 App target 级 `INFOPLIST_KEY_NSAppleMusicUsageDescription`（不在 `Config/Info.plist` 里），三个构建配置各有一份。
- 待核：
  - 如提供英文界面，需要英文本地化。参考译文：“MusicMate uses Apple Music to search and play songs, browse your library, and get personalized recommendations. Your library and listening history stay on this device and are never uploaded or sold.”
  - 1.2 发布前确认三个构建配置都已换成上面的文案。
  - D5 定案后，同步替换文案里的产品名。

## 附录 C：NSMicrophoneUsageDescription（1.3 起）

- 用途：只有“听歌识曲”用麦克风，用户点按悬浮按钮后才开始，一次识别结束（匹配、没有匹配、失败、关闭面板）即停止。
- 位置：`MusicMate.xcodeproj/project.pbxproj` 的 App target 级 `INFOPLIST_KEY_NSMicrophoneUsageDescription`，三个构建配置各有一份。
- 能力：开发者后台的 App ID 需要开启 ShazamKit 服务（已开启）。
- 待核：
  - 提审前确认三个构建配置的文案一致，并写明“只用于识别周围正在播放的音乐，不保存录音”这层意思。
  - 如提供英文界面，需要英文本地化。
  - 真机确认识别时是否打断本 App 正在播放的音乐（M0 K5）；会打断的话，在识别面板或帮助里说明。
  - 用户拒绝麦克风权限时，识别面板给出“打开系统设置”的入口（已实现，M0 K6 验证）。
