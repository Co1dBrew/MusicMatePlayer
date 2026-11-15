# 提审备注草稿（App Review Notes）

用途：粘贴到 App Store Connect > App 审核信息 > 备注。英文版提交给审核，中文版供内部核对，两版内容一致。提交前替换方括号里的占位内容，并与 [合规清单](compliance-checklist.md) 核对。

## English

**App name:** MusicMate (working title; the final name is still to be decided and will not include "Apple Music").

**1. What the app does**
MusicMate is a customizable music player for Apple Music subscribers. It uses MusicKit to search the Apple Music catalog, play music, manage the playback queue, and browse the user's library. On top of that it offers visual themes, alternate app icons, and an adaptive layout for iPhone (including foldable postures) and iPad. Starting with version 1.1 it also offers smart playlists, multi-select for adding songs to the queue or to a playlist, a duplicate-song finder, and an optional Listening Log. Starting with version 1.2 it also offers a For You page (为你推荐) with recommendations and stations, and, on supported devices, natural-language song selection.

**2. How we use MusicKit**
- We request Apple Music access only after the user taps "Continue" (继续) on the welcome screen, which explains why access is needed.
- Playback always starts from a user action and uses the system music player (ApplicationMusicPlayer). The app never downloads, exports, uploads, or shares audio.
- Library data is read and processed only on the device. It is never uploaded, sold, shared with third parties, or used for advertising. The app has no account system, no ads, and no third-party analytics SDKs.
- Listening Log (version 1.1 and later): off by default. Only after the user turns it on does the app record songs played in this app, and the records stay only on the device (excluded from backups). They are never uploaded, synced, or used for advertising; from version 1.2 they are used for explainable, on-device recommendations (see below). In Settings > Listening Log & Privacy > Listening Log (设置 > 收听日志与隐私 > 收听日志), users can view their records grouped by day ("View Records", 查看记录), and can turn the log off or clear all records at any time.
- Library writes (version 1.1 and later): the app only creates playlists and adds songs to playlists it created itself, through smart playlist sync and "Add to Playlist…" (加入歌单…). Every write asks the user to confirm first; smart playlist sync also shows how many songs will be added or removed. The app never deletes library content and never edits or reorders playlists it did not create. The duplicate-song finder (查找重复歌曲) only lists songs and never deletes them.
- Recommendations (version 1.2 and later): the For You page (为你推荐) shows Apple Music's personal recommendations, similar artists, and stations, requested through MusicKit. Each Apple Music shelf is labeled "From Apple Music Recommendations" (来自 Apple Music 推荐). When Apple Music returns no recommendations, the page says so and does not suggest that the user has no preferences. A separate section, "Based on Your Listening" (根据你的收听), shows explainable recommendations labeled "Based on Local Rules" (根据本地规则): they are computed on the device using only the on-device Listening Log and library data, each card states why it is recommended, and nothing is uploaded. If the Listening Log is off or has fewer than 20 records, only Apple Music's recommendations are shown.
- Stations (version 1.2 and later): playing a station requires an active Apple Music subscription; without one, the app opens Apple's official subscription offer. Apple Music arranges a station's songs, so while a station is playing the queue cannot be edited and shuffle and repeat are unavailable. Live stations are marked "Live" (直播).
- Natural-language selection (version 1.2 and later): the "Describe what you want to hear in one sentence" card (用一句话描述想听的) on the Search tab uses Apple's on-device foundation model (the Foundation Models framework) to turn a description of up to 200 characters into filter conditions and search terms. Nothing runs until the user has reviewed them and taps "Pick from Library" (在资料库中挑选), "Search Apple Music" (搜索 Apple Music), or "Save as Smart Playlist" (保存为智能歌单, requires Pro). The description is processed on the device; it is never uploaded, and the app does not save or log it. The entry point is shown according to device capability: where the on-device model is not available, it does not appear. This is not a hidden or dormant feature under the App Review Guidelines provision on hidden or dormant features ([clause number: confirm against the current text before submitting]). Whether the entry appears depends only on device capability; the app has no server or remote switch that could turn it on later, and the feature is described in these notes.
- MusicMate-only playlists (version 1.3 and later): playlists marked "MusicMate only" (仅 MusicMate) in Library > Playlists are stored only inside the app, on the device. They are not written to the user's Apple Music library. The star button in the player adds the current song to, or removes it from, one of these playlists. "Import to Apple Music…" (导入到 Apple Music…) inside such a playlist copies its songs to a new library playlist or to a playlist the app created earlier, after the user confirms; it uses the same library-write path and limits described above.
- Music recognition (version 1.3 and later): the round floating button (听歌识曲) uses ShazamKit to identify music playing nearby. The microphone is used only after the user taps the button and stops when one recognition ends. The app does not save or upload recordings and keeps no recognition history. If microphone access is denied, the panel explains why it is needed and links to Settings.

**3. In-app purchase: MusicMate Pro**
- A one-time, non-consumable purchase that unlocks only the app's own features: importing theme packages, three premium built-in themes (黑胶 Vinyl, 纸本 Paper, 霓虹 Neon), alternate app icons, and, from version 1.1, smart playlists (智能歌单): the app's own rule editor, which evaluates rules on the device and can sync the matching songs to a playlist the app creates. From version 1.2, saving a natural-language selection as a smart playlist (保存为智能歌单) is part of the same smart playlist feature.
- Everything related to Apple Music (authorization, search, playback, queue, library browsing) is free forever, with no paywall and no ads. Two built-in themes (默认 Default, 夜色 Night) are also free, as are the version 1.1 features other than smart playlists: multi-select (add to queue or to a playlist), the duplicate-song finder, and the Listening Log. The version 1.2 features are free as well: For You recommendations, stations (which need an Apple Music subscription, not Pro), the Based on Local Rules recommendations, and picking from the library or searching Apple Music with natural-language selection.
- "Restore Purchases" (恢复购买) is available in Settings and on the Pro screen.

**4. Theme packages (.mtheme)**
- A theme package is a declarative file: an archive containing a JSON manifest and images. It can only change visual tokens (such as colors) and images, and choose among the app's built-in layouts and icons.
- It contains no executable code, scripts, or URLs. Every package is validated on the device before import; packages containing scripts, executables, URLs, or symbolic links are rejected.
- Users import packages offline from the Files app, the share sheet, or AirDrop. The app does not download themes from the internet.

**5. Diagnostics screen**
- Settings > Help > Diagnostics (设置 > 帮助 > 诊断信息) is a public, read-only screen that shows the app version and build, device model and OS version, Apple Music authorization and subscription status, and the current theme ID.
- Users can export a diagnostics log through the system share sheet to attach it to a support request. The log contains only event types, states, and error codes, with no library content, song titles, or listening history. Export happens only when the user taps it.
- This App Store build contains no hidden or debug features. Our internal debug tools are compiled only into separate TestFlight builds and are excluded from this build at compile time.

**6. How to review**
- An Apple ID with an active Apple Music subscription must be signed in on the review device to play catalog music. The app has no login of its own.
- Suggested path: launch, tap "Continue" (继续), allow Apple Music access, open the Search tab (搜索), search for a song and tap it to play, tap the mini player to open the full player and queue, then open the Themes tab (主题) to preview and apply a theme.
- Version 1.1 features: at the top left of the Library tab (资料库) are Smart Playlists (智能歌单, requires Pro) and an icon button for Find Duplicate Songs (查找重复歌曲). In the Songs list (歌曲), tap "Select" (选择), pick some songs, then tap "Add to Playlist…" (加入歌单…). The Listening Log is in Settings > Listening Log & Privacy > Listening Log (设置 > 收听日志与隐私 > 收听日志); after turning it on and playing a few songs, tap "View Records" (查看记录) to see the records grouped by day.
- Version 1.2 features: on the Home tab (首页), the For You section (为你推荐) sits below Recently Played (最近播放). Tap "See All" (查看全部) to open the full page with Apple Music recommendations, similar artists, and stations; tap a station to play it (requires an Apple Music subscription). The "Based on Your Listening" section (根据你的收听) shows cards only after the Listening Log is on and has at least 20 records; until then it explains why only Apple Music recommendations are shown. Natural-language selection is the "Describe what you want to hear in one sentence" card (用一句话描述想听的) on the Search tab (搜索) while the search field is empty. It appears only on devices that support Apple Intelligence, with Apple Intelligence turned on and the on-device model ready. It does not appear in Simulator or on devices that do not support Apple Intelligence; the rest of the app, including the other version 1.2 features, works the same there. To try it, enter a description such as "songs for coding late at night" (适合深夜写代码的歌), review the conditions and search terms, then tap "Pick from Library" (在资料库中挑选) or "Search Apple Music" (搜索 Apple Music).
- Without a subscription the app still works: songs purchased from the iTunes Store or synced to the library can be played, and tapping a catalog song opens Apple's official subscription offer. If access is denied, the app explains why and offers a button to open Settings; themes and settings remain available.
- MusicMate Pro can be purchased with a sandbox account. A sample theme package for testing import: [link to be added].

## 中文

**产品名**：MusicMate（暂定；正式名称待定，不含 “Apple Music”）。

**1. App 简介**
MusicMate 是面向 Apple Music 订阅用户的可定制播放器。它用 MusicKit 搜索 Apple Music 曲库、播放音乐、管理播放队列、浏览用户的资料库。在此之上提供视觉主题、备用 App 图标，以及适配 iPhone（含折叠形态）和 iPad 的自适应布局。1.1 起另有智能歌单、多选后加入队列或歌单、查找重复歌曲，以及可选的收听日志。1.2 起另有“为你推荐”（推荐与电台），以及在支持的设备上用一句话选曲。

**2. MusicKit 的用途**
- 只在用户于欢迎页点“继续”后才请求 Apple Music 权限，欢迎页说明了需要权限的原因。
- 播放一律由用户操作发起，使用系统音乐播放器（ApplicationMusicPlayer）。App 不下载、导出、上传或分享任何音频。
- 资料库数据只在设备上读取和处理，不上传、不出售、不提供给第三方、不用于广告。App 没有账户体系、没有广告、没有第三方统计 SDK。
- 收听日志（1.1 起）：默认关闭，用户开启后才记录在本 App 内播放的歌曲；记录只保存在设备上（不参与备份），不上传、不同步、不用于广告；1.2 起用于在本机按规则生成的可解释推荐（见下）。用户可在 设置 > 收听日志与隐私 > 收听日志 点“查看记录”查看按天分组的记录，也可随时关闭或清除全部记录。
- 资料库写入（1.1 起）：只创建歌单、只向本 App 自己创建的歌单添加歌曲（智能歌单同步与“加入歌单…”）。每次写入前都请用户确认，智能歌单同步还会先展示将新增、移除多少首。不删除资料库内容，不编辑、不重排非本 App 创建的歌单。“查找重复歌曲”只列出，不删除任何歌曲。
- 推荐（1.2 起）：“为你推荐”页展示经 MusicKit 获取的 Apple Music 个性化推荐、相似艺人和电台，每个 Apple Music 货架都标“来自 Apple Music 推荐”；Apple Music 没有返回推荐时如实说明，不暗示用户没有偏好。另有“根据你的收听”分区，卡片标“根据本地规则”：只用设备上的收听日志和资料库数据在设备上计算，每张卡写明推荐原因，不上传任何内容；收听日志未开启或不足 20 条记录时只显示 Apple Music 推荐。
- 电台（1.2 起）：播放电台需要有效的 Apple Music 订阅，未订阅时打开 Apple 官方订阅页。电台的曲目由 Apple Music 安排，所以播放电台期间队列不可编辑，随机和重复不可用；直播电台标“直播”。
- 自然语言选曲（1.2 起）：搜索标签的“用一句话描述想听的”卡片使用设备上的 Apple 端上模型（FoundationModels 框架），把不超过 200 字的描述转成筛选条件和搜索词；用户审核后点“在资料库中挑选”“搜索 Apple Music”或“保存为智能歌单”（需 Pro）才会执行。描述只在设备上处理，不上传，App 也不保存、不记录这段文字。入口按设备能力显示：端上模型不可用的设备上不显示。这不属于隐藏或休眠功能（App Review Guidelines 中关于隐藏 / 休眠功能的条款，[条款号：提审前按当前原文核对]）：入口显示与否只取决于设备能力，App 没有服务器或远程开关，不能事后开启，功能也已在本备注中说明。
- MusicMate 歌单（1.3 起）：资料库 > 歌单 里带“仅 MusicMate”角标的歌单只保存在 App 内（本机），不写入用户的 Apple Music 资料库。播放器里的星标把当前歌曲加入或移出其中一个歌单。歌单里的“导入到 Apple Music…”在用户确认后，把里面的歌复制到一个新建的资料库歌单，或本 App 之前创建的歌单，写入路径与边界同上。
- 听歌识曲（1.3 起）：圆形悬浮按钮用 ShazamKit 识别周围正在播放的音乐。只有用户点按后才使用麦克风，一次识别结束即停止；App 不保存、不上传录音，也不保留识别历史。麦克风权限被拒绝时，面板说明用途并提供前往系统设置的入口。

**3. 内购：MusicMate Pro**
- 一次性、非消耗型购买，只解锁 App 自有功能：导入主题包、三套高级内置主题（黑胶、纸本、霓虹）、备用 App 图标，以及 1.1 起的智能歌单（App 自有的规则编辑器，在本机按规则计算，可把命中的歌曲同步到本 App 创建的歌单）。1.2 起把自然语言选曲的结果“保存为智能歌单”同属智能歌单功能。
- 与 Apple Music 相关的一切（授权、搜索、播放、队列、资料库浏览）永久免费，没有付费墙和广告。两套内置主题（默认、夜色）也免费；1.1 新增功能中除智能歌单外也都免费：多选（加入队列或歌单）、查找重复歌曲、收听日志。1.2 新增的“为你推荐”、电台（需要 Apple Music 订阅，与 Pro 无关）、根据本地规则的推荐，以及自然语言选曲的“在资料库中挑选”“搜索 Apple Music”也都免费。
- 设置页和 Pro 页面都提供“恢复购买”。

**4. 主题包（.mtheme）**
- 主题包是声明式文件：一个包含 JSON 清单和图片的压缩包，只能修改外观 Token（如颜色）和图片，并在 App 内置的布局与图标中选择。
- 不含可执行代码、脚本或 URL。每个包导入前都在设备上校验，含脚本、可执行文件、URL 或符号链接的包会被拒绝。
- 用户从“文件”App、分享菜单或 AirDrop 离线导入，App 不从网络下载主题。

**5. 诊断页**
- 设置 > 帮助 > 诊断信息 是公开、只读的页面，显示 App 版本与构建号、设备型号与系统版本、Apple Music 授权与订阅状态、当前主题 ID。
- 用户可以经系统分享面板导出诊断日志，附在反馈里。日志只含事件类型、状态与错误码，不含资料库内容、歌曲名或听歌记录；只有用户点按时才导出。
- 本 App Store 构建不含任何隐藏或调试功能。内部调试工具只编入单独的 TestFlight 构建，在编译期就从本构建中排除。

**6. 审核测试说明**
- 审核设备需登录有有效 Apple Music 订阅的 Apple ID 才能播放曲库音乐；App 本身没有登录。
- 建议路径：启动 → 点“继续” → 允许访问 Apple Music → 搜索标签搜一首歌并点按播放 → 点迷你播放条打开完整播放器与队列 → 主题标签预览并应用一个主题。
- 1.1 功能：资料库标签左上角是“智能歌单”（需 Pro）和“查找重复歌曲”图标按钮；在“歌曲”列表点“选择”，选几首后点“加入歌单…”。收听日志在 设置 > 收听日志与隐私 > 收听日志；开启后播放几首歌，点“查看记录”可看到按天分组的记录。
- 1.2 功能：首页标签“最近播放”下方是“为你推荐”区块，点“查看全部”进入整页（Apple Music 推荐、相似艺人、电台），点按电台即可播放（需要 Apple Music 订阅）。“根据你的收听”分区要在收听日志开启且记录满 20 条后才出卡片，在此之前说明为什么只显示 Apple Music 推荐。自然语言选曲是搜索标签在搜索框为空时显示的“用一句话描述想听的”卡片：只在支持 Apple 智能（Apple Intelligence）、已开启 Apple 智能且端上模型就绪的设备上出现；模拟器和不支持 Apple 智能的设备上看不到这个入口，App 其余功能（含 1.2 的其他功能）照常可用。试用时输入“适合深夜写代码的歌”这类描述，确认条件与搜索词后点“在资料库中挑选”或“搜索 Apple Music”。
- 没有订阅也能使用：从 iTunes Store 购买或同步到资料库的歌曲可以播放，点按曲库歌曲会打开 Apple 官方订阅页。拒绝权限时，App 说明原因并提供“去设置”按钮，主题与设置仍可使用。
- 可用沙盒账户购买 MusicMate Pro。用于测试导入的示例主题包：[链接待补]。
