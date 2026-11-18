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
| MusicMate 歌单（本机歌单） | 只保存在 MusicMate 里的歌单，不写入 Apple Music 资料库，“音乐”App 和其他设备上看不到，所以可以随时增删、重命名、拖动排序。在 资料库 > 歌单 里和 Apple Music 的歌单排在同一个列表（本机歌单在前），名称后带“仅 MusicMate”角标；右上角“+”新建；长按可设为快速收藏歌单、重命名、删除（左滑只有重命名、删除） |
| 快速收藏与“添加到…” | 播放器里的星标一键把正在播放的歌加入 / 移出快速收藏歌单（在 设置 > 快速收藏 里选；没选时第一次收藏自动新建“我的收藏”）；“添加到…”选一个或多个 MusicMate 歌单，也可以当场新建。有竖向标签栏时（iPhone Duo 内屏横持等）两个按钮是屏幕一侧竖条里的一个独立组合，在听歌识曲按钮下方，全屏播放器里位置相同；其他设备上在播放器的歌名下方。电台推送的歌曲没有可保存的标识，不能收藏 |
| 导入到 Apple Music | MusicMate 歌单详情里的“导入到 Apple Music…”：把歌单里的歌写进 Apple Music 资料库，可以新建同名歌单（名称预填，可改），或加入 MusicMate 创建过的歌单；写入前确认，分批写入，失败可重试（沿用 1.1 的“加入歌单”流程与写入边界）。导入是一次性的复制：之后在 MusicMate 歌单里的增删不会同步过去，重复导入到同一个歌单会重复添加 |
| 听歌识曲 | 识曲按钮的位置：iOS 27 及以上的 iPhone（包括 Duo 外屏、Duo 内屏竖持、大屏 iPhone 横持，只要没有竖向标签栏）是底部标签栏那一行右端单独的圆形按钮，点了只开始识别、不切换标签，这时不显示侧边气泡；有竖向标签栏时（iPhone Duo 内屏横持等）是屏幕一侧竖条里、标签栏上方的圆按钮；iOS 26 与 iPad 宽布局（顶部标签栏或侧边栏）是半藏在屏幕边缘的侧边气泡（只露出半个圆，默认在右缘靠近迷你播放条上方，可拖到左缘或上下移动，位置会记住，键盘弹出时隐藏）。点按后用麦克风听周围的音乐，ShazamKit 识别；结果可以播放、收藏、添加到 MusicMate 歌单，或在 Apple Music 中搜索。只在点按后使用麦克风，不保存录音；开启“记录搜索与识曲记录”（见下）时把识别到的歌（歌名、艺人、流派与曲库 ID）记进本机的识曲记录，供猜你喜欢与每日推荐使用，没开启时不保留识别结果。识别面板全局只有一个：标签栏里的圆钮、竖条里的按钮和侧边气泡打开的是同一个面板，识别中折叠 / 展开或旋转屏幕时不会被收掉 |
| 首页 | 区块顺序为 继续播放 → “猜你喜欢 / 每日推荐”两张卡片 → 最近播放 → 为你推荐。两张卡片与“为你推荐”页顶部的是同一组：“猜你喜欢”（副标题“根据你的喜好连续播放”）点了直接开始播放，“每日推荐”进入每日推荐页。右侧有常驻“正在播放”栏（宽布局）时，首页不再显示“上次播放 / 继续播放”卡片（常驻栏里已是同一首歌）；没有常驻栏时照常显示。1.2 在“为你推荐”区块下方的“根据你在本 App 的收听生成的推荐”入口已去掉，这些卡片在“为你推荐”页最下方的“根据你的收听” |
| 资料库先显示歌单 | 资料库顶部的分类顺序改为 歌单 / 歌曲 / 专辑 / 艺人，打开资料库默认是歌单；每个歌单行尾有播放按钮，不用点进去就能从头播放整个歌单 |
| 资料库刷新 | 资料库列表支持下拉刷新；本 App 新建歌单或往歌单里加歌后，歌单列表自动重新载入 |
| 猜你喜欢 | 首页与“为你推荐”页的“猜你喜欢”卡片，点了直接连续播放你可能喜欢的歌：不显示歌单，没有首数上限，本次不重复。每次点开都不一样：第一首避开最近 5 次的第一首，前 10 首尽量不与上一次重复，仍只在偏好靠前的歌里挑；这份记忆只存本机，清除收听日志时一起清除。下一首在播放中现场挑（播放器里待播的只有预取的一首）：先从资料库按偏好挑，订阅 Apple Music 时曲库歌在后台逐轮补充（偏好、听完与识曲艺人的热门歌，相似艺人外扩，按偏好流派搜歌，排行榜；确认未订阅时只用资料库），只挑能直接播放的歌；同一艺人最近 3 首内不重复；30 秒内跳过的艺人本次少推，听完的稍多推；挑不到时提示“暂时没有更多可推荐的歌”。正在播放页显示“正在播放：猜你喜欢”；队列页不显示“接下来”，只说明“猜你喜欢会根据你的喜好实时挑选下一首”；插队、删除、移动、随机、循环和点行跳转都不可用（插队时提示“猜你喜欢播放中不能插队”），“上一首”回到本次播过的歌。下次冷启动只恢复当时那一首（暂停），不恢复连续播放。偏好只用这台设备上的资料库、收听日志、收藏与 MusicMate 歌单、搜索与识曲记录在设备上计算，不上传。原来的首页 8 首区块和最多 50 首的列表页已删除 |
| 每日推荐 | 从首页与“为你推荐”页的“每日推荐”卡片进入。每天（按本机日期）生成一次（30 首，只含能直接播放的歌，生成时过滤；候选不够时少于 30 首）并缓存，当天再进入不重新生成：约四成从资料库里按猜你喜欢的排序挑，其余用偏好艺人的热门歌、相似艺人、最近的搜索词、识别过的艺人、Apple Music 推荐与排行榜向 Apple Music 曲库取歌（经 MusicKit 查询，与自己搜索相同）；合并去重，不推荐 7 天内播放过的、前一天推荐过的和跳过过的歌，每位艺人最多 3 首，顺序按日期固定打散。未订阅时只从资料库挑并说明；离线时也只用资料库并提示，当天联网后再进入或回到 App 时重新生成；停在页面上跨过零点会换成新一天的推荐。资料库里的歌只按资料库 ID 对应同一首（修复了 iTunes Match 上传的歌冷启动后被换成另一首曲库歌、显示“不可播放”且理由对不上）；冷启动后能显示的不足 20 首时当天重新生成。“添加到歌单”把全部可播放的歌加入一个 MusicMate 歌单（含“我的收藏”，可当场新建，已在歌单里的跳过）；“选择”多选后可“添加到歌单…”，也可播放下一首 / 稍后播放 |
| 正在播放：歌名 / 艺人名可点 | 全屏播放页与常驻“正在播放”栏里，点歌名进入这首歌所在的专辑页，点艺人名进入艺人页（优先曲库艺人：热门歌、专辑等；资料库艺人换成曲库里同名的艺人）；多位艺人时先选一位。全屏播放页里点了先收起播放页，再在当前标签推入；当前标签是“设置”时切到“资料库”再推入。找不到时提示“找不到这首歌所在的专辑”或“找不到这位艺人”。电台、猜你喜欢里的歌同样可点 |
| 搜索与识曲记录 | 设置 > 收听日志 末尾的新分组“搜索与识曲记录”：开关“记录搜索与识曲记录”（默认关闭）、两种记录的条数、“清除搜索记录”“清除识曲记录”。开启后只在这台设备上记录搜索词、从搜索结果播放或打开的内容和听歌识曲的结果，用于猜你喜欢与每日推荐，不上传；关闭只停止记录，已有记录保留到手动清除。搜索记录最多 200 条、保留 180 天（同一个词只留一条），识曲记录最多 200 条、保留 365 天 |
| 首次启动邀请 | 完成首启引导、进入主界面时问一次“开启个性化推荐”：“开启”同时打开收听日志和“记录搜索与识曲记录”，“暂不开启”不改任何设置；只问一次。已安装旧版本的用户更新后，第一次启动进入主界面时问一次 |
| 最近搜索 | 搜索框为空时搜索页显示“最近搜索”（来自搜索记录，新的在前；开启“记录搜索与识曲记录”后才会记下新的词），点一个词直接搜索，“清除”删掉全部搜索记录 |
| 通知 | 猜你喜欢与每日推荐只在 App 里显示，不发推送或本地通知（1.3 时 App 也不申请通知权限）。1.4 起：只有你在 设置 > 天气与通知 里打开的天气提醒，默认全关，打开前先说明并请求权限；不做服务器推送，见 [1.4 范围](#14-范围) |
| 标签栏 | 所有设备都只有 4 个页面标签：首页 / 搜索 / 资料库 / 设置（iOS 27 及以上的 iPhone 在右端另有识曲圆钮，见上）。主题中心不再是单独的标签，改在 设置 > 外观 > 主题（“外观”分组第一行，行尾显示当前主题名）；App 图标在 设置 > 外观 > App 图标，也可从主题中心进入。这样改是因为 iPhone 上 5 个页面标签再加识曲圆钮时，系统会出现“更多” |
| 主题 | 恢复 Pro 后还原主题：Pro 失效（如退款）时，正在用的需要 Pro 的主题切回“默认”并提示，同时记下原来的主题；之后恢复 Pro（恢复购买、重新购买，或 StoreKit 一时没返回交易、稍后才核对到），若原来的主题还在、且当前仍是“默认”主题（期间没有自己换过主题），就自动换回它并撤掉提示，App 图标设为跟随主题时一并换回；否则只清掉这条记录，不改当前主题 |

以上功能全部免费（猜你喜欢与每日推荐里的 Apple Music 曲库歌曲照常需要订阅才能播放）。除“主题”一行外都与 Pro 无关；“主题”一行处理的是 Pro 失效、恢复时主题的切回与还原，只影响买过 Pro 的用户，本身不收费。真机验证项见 [M0 清单](docs/M0-device-verification.md) K 组（MusicMate 歌单与听歌识曲）、G 组（个性化推荐）与 V 组（详情导航、正在播放页的歌名 / 艺人链接与 设置 > 外观 > 主题 入口）。

## 1.4 范围

1.4 分三批交付（PRD 9A.3），下表是已实现的第一批与第二批。第一批：猜你喜欢每次不同（FR-REC-05），天气联动 FR-WX-01、02、03、04、08、09（表中前 7 行）；第二批：天气联动 FR-WX-05、06、10、11、13、14，以及 FR-WX-02 的“按收听习惯调整”（表中后 6 行）。

| 模块 | 1.4 交付 |
| --- | --- |
| 猜你喜欢：每次点开都不一样 | 规则已写进上方 1.3 表的“猜你喜欢”一行；具体门槛：相邻两次的前 10 首相同的不超过 2 首，订阅时曲库歌从第 3 首起混入。这份跨会话记忆只存本机、不进设备备份，清除收听日志时一起清除；天气情境播放（见下）每个情境各有一份 |
| 天气数据与位置 | 天气来自 Apple 天气（WeatherKit）。位置在 设置 > 天气与通知 > 位置：默认“手选城市”（用 Apple 地图搜索城市）；也可选“使用当前位置”：只申请“使用 App 期间”的定位、只用粗略位置，每次取天气时定位一次，被拒或权限被收回时退回上一次手选的城市。天气缓存 30 分钟；取不到天气（断网、请求失败）时天气内容静默隐藏，推荐照常。凡显示天气的地方都有 Apple 天气标识与法律链接。位置只发给 Apple 天气服务用来取天气，不自建服务器，日志不记坐标与城市名；本月 WeatherKit 请求次数在调试面板里看 |
| 推荐参考天气 | “猜你喜欢”与“每日推荐”参考当前天气：按天气情境给相关流派加减权（±20%），向曲库搜歌时各加 1 个天气搜索词，相关的歌在理由里写“适合雨天”这类说明。设置 > 天气与通知 >“推荐参考天气”默认打开，关掉后与 1.3 相同；天气情境播放不受这个开关影响 |
| 首页天气卡片与天气插图 | 首页“继续播放”下方、“猜你喜欢 / 每日推荐”上方：天气插图作背景，叠城市、天气、当前温度与今天最高 / 最低，“播放 · 雨天”这类按钮（开始当前最匹配的情境，见下一行），以及 Apple 天气标识。点卡片空白处进入“天气与音乐”页：未来 12 小时天气、全部 11 个情境入口、天气设置入口。还没有位置时卡片显示“看看今天的天气适合听什么”与“选择城市”“使用当前位置”；取不到天气时卡片隐藏。插图在 `MusicMate/Resources/Assets.xcassets/Weather/`，目前是 13 张占位图（`tools/gen_weather_placeholders.swift` 生成）；按 PRD 9A.2 的命名放进同名 imageset 替换即生效，不用改代码，缺夜间版时用白天版 |
| 天气情境连续播放 | 11 个情境（如“雨天”），从首页卡片的“播放 · 雨天”开始，或在“天气与音乐”页不管当前天气手选。播放方式同“猜你喜欢”（下一首现场挑、只挑能直接播放的歌、同一艺人最近 3 首内不重复、30 秒内跳过的艺人本次少推、每次点开不一样），另按情境给流派加权、用情境搜索词向曲库补歌；每个情境单独一份跨会话记忆（只存本机）。正在播放页显示“正在播放：雨天”；挑不到时提示“暂时没有更多适合这个情境的歌” |
| 本地天气提醒 | 设置 > 天气与通知 里四类提醒，各自开关、默认全关：降水、天气变化、日落、早晨问候（默认 7:30）。每天最多 1 / 2 / 3 条（默认 2），免打扰 22:00–8:00（早晨问候不受免打扰限制，但计入每天上限），同一类 6 小时内不重复。打开时先说明会发什么、每天最多几条，确认后才申请通知权限；拒绝时开关回到关闭并提示去系统设置开启；首页天气卡片下方的“下雨前提醒我？”邀请只出现一次。全部在设备上排程：后台刷新加每次回到前台时重排，后台不定位；后台刷新的频率由系统决定，提醒可能早到、晚到或误报。通知上的“播放”按钮先打开 App 再开始对应情境的连续播放，点通知本身回到首页天气卡片。只用 App 自己的说法，不转发气象预警，通知用普通中断级别；不做服务器推送 |
| 天气背景效果 | 设置 > 外观 >“天气背景效果”，默认关。打开后只在主题背景层上叠一层：雨、雪、雾、阴天灰调、晴天暖光、夜间压暗，不盖住封面、文字与控件，对比度按 ThemeValidator 的规则把关；开启“减弱动态效果”时只留静态色调，低电量模式下暂停粒子 |
| 每日推荐参考当天预报 | 每天第一次生成每日推荐时，按当天 8 点到 20 点的逐小时预报定“今天的天气”：取出现最多的天气情境，降水累计满 2 小时就算雨天或雪天；页顶加一行说明，如“今天小雨转阴 · 多了些适合雨天的歌”，并附 Apple 天气标识。傍晚才第一次打开也会把上午的天气算进去；当天能用的预报不足 3 小时时退回当前天气、不显示这行说明；第一次生成时最多等天气 3 秒，等不到照常生成。仍是每天一次，当天生成后不因天气变化重算；关掉“推荐参考天气”时不参考天气 |
| 自然语言选曲理解天气 | 描述里有天气说法时，把当前的天气情境、温度带、白天或夜晚作为上下文交给端上模型：指代当下天气的（“现在的天气”“今天这种天气”）与字面的（“下雨天”）都算；审核页显示“已参考当前天气：小雨 14°”与 Apple 天气标识。没有天气数据时，“下雨天”这类说法照常按字面理解；“现在的天气”这类说法不生成，提示还没有设置天气位置并给出设置入口。不受“推荐参考天气”开关影响；输入原文仍然不写日志、不保存、不上传 |
| 收听日志记录天气 | 收听日志开启、并且有覆盖播放那一刻的天气时（那一小时的逐小时预报；没有就用前后 1 小时内取得的当前天气），每条记录多存三项：天气情境（如“雨天”）、白天或夜晚、温度带；不记坐标，也不记城市名。1.4 之前的记录和当时没有天气的记录算“未知”。“查看记录”按天分组的标题旁显示当天出现最多的情境图标；清除收听日志时天气字段一起清除 |
| “雨天常听”与天气习惯 | “为你推荐 > 根据你的收听”新增按情境的卡片，如“雨天常听”：某个情境下播放满 10 次才出现，挑这个情境下完成率不低于 50% 的歌，不够时用完成率高的艺人在资料库里的歌补；理由写“你在雨天听过 12 次”，标“根据本地规则”；最多 2 张，与当前天气一致的排在最前（关掉“推荐参考天气”时照常显示，只是不排到前面）；数据不足时不显示。某个情境的记录满 30 条后，“猜你喜欢”、每日推荐与这个情境的连续播放改以你自己在这种天气下的收听习惯为主（习惯占 0.7、内置对照表占 0.3） |
| 天气小组件 | 主屏幕小、中两种尺寸，锁屏圆形、矩形两种：显示天气插图（主屏幕）与情境名、情境图标；按风险 R14，只有中尺寸显示温度等天气数值，并带 Apple 天气标识与法律链接，小尺寸与锁屏只显示情境。点按打开 App 并开始该情境的连续播放；还没有天气时回到首页天气卡片。App 拿到新天气时（含后台刷新）把天气（不含坐标与城市名）、缩小的插图与标识写进 App 与小组件共用的 App Group，内容变了才刷新小组件；小组件按逐小时预报排时间线 |
| Siri、快捷指令与控制中心 | 三个快捷指令动作：“播放适合现在天气的歌”“播放某个情境”（情境作参数）会打开 App 再开始对应情境的连续播放（同天气通知上的“播放”）；“现在的天气适合听什么”不打开 App，直接回答情境名；都可以放进快捷指令自动化。对 Siri 说时要带上应用名，如“用 MusicMate 播放适合现在天气的歌”“用 MusicMate 播放雨天的歌”；短语是中文的，Siri 语言为中文时才能说。控制中心可添加“播放适合天气的歌”按钮，一键打开 App 播放当前情境 |

天气功能全部免费（情境播放里的 Apple Music 曲库歌照常需要订阅才能播放）；第三批与 iCloud 同步完成后补充。真机验证项见 [M0 清单](docs/M0-device-verification.md) WX 组（天气联动；第二批是 WX15–WX19，小组件与 App Group 只能用签名的真机构建验证）与 G13（猜你喜欢每次不同），自动化测试见 [E2E 对照表](docs/E2E-matrix.md)的“1.4 需求覆盖”。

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
├─ Features/                页面：Home、Search、Library、Detail、NowPlaying、Themes、Settings、Store、Onboarding、Adaptive、Common、Debug（整目录仅 DEBUG_PANEL）；1.1–1.4 新增的见下
│  ├─ Library/Selection/    1.1：资料库多选模式，批量“播放下一首 / 稍后播放”和“加入歌单”面板
│  ├─ Library/Duplicates/   1.1：重复歌曲列表（同一录音 / 可能重复）
│  ├─ SmartRules/           1.1：智能歌单的规则列表、规则编辑器（含即时预览）与详情，以及同步为 Apple Music 歌单的流程
│  ├─ ListeningLog/         1.1：收听日志的设置页、邀请卡和按天分组的记录列表；1.4 起按天的标题旁显示当天主要的天气情境图标
│  ├─ Recommendations/      1.2：“为你推荐”整页：Apple Music 推荐、相似艺人、电台与来源标注，以及“根据本地规则”的推荐卡片（在整页最下方）；1.3 加“猜你喜欢 / 每日推荐”两张卡片 PersonalPicksEntryCards（页顶与首页共用）；1.4 在“根据你的收听”里加按天气情境的“雨天常听”卡片
│  ├─ NaturalSelection/     1.2：自然语言选曲：输入描述，确认模型给出的选曲结果后才执行；1.4 起理解描述里的天气说法，审核页注明参考了当前天气
│  ├─ LocalPlaylists/       1.3：MusicMate 歌单在资料库歌单列表里的行、详情页（含“导入到 Apple Music…”）、“添加到…”面板、播放器的收藏组合
│  ├─ Recognition/          1.3：听歌识曲按钮（iOS 27 的 iPhone 是标签栏右端的圆钮，竖向标签栏时在竖条里，其余为侧边气泡）、入口位置规则 MusicRecognitionEntryPolicy 与全局唯一的识别面板
│  ├─ GuessYouLike/         1.3：猜你喜欢无限流的挑歌提供者 GuessYouLikeStreamProvider（入口 AppEnvironment.startGuessYouLikeStream()）
│  ├─ DailyMix/             1.3：每日推荐：按天缓存、曲库查询（并发、超时）、状态与页面（含添加到歌单、多选）；1.4 起参考当天预报，页顶有天气说明
│  ├─ Personalization/      1.3：首次启动的“开启个性化推荐”邀请（何时弹出、两个选择）
│  └─ Weather/              1.4：首页天气卡片的内容规则、“天气与音乐”页、城市选择、Apple 天气标识、天气提醒的同意流程；Siri 与快捷指令的 App Intents（WeatherIntents）
├─ Services/                Music（MusicKit 仓库与 Mock；1.3 加推荐用的曲库取歌、歌曲所在的专辑与艺人）、Player（PlayerCoordinator 与播放引擎；1.3 加个性化流 PlaybackStreamProvider）、Theme、Store（StoreKit 2）、Icons、Logging
│  ├─ Library/              1.1：资料库写入（建歌单、加歌，含 Mock）、App 创建的歌单记录、智能歌单同步服务与同步分支策略
│  ├─ Listening/            1.1：ListeningRecorder，把本 App 内的播放记进收听日志；1.4 起每条带当时的天气情境、昼夜与温度带
│  ├─ NaturalLanguage/      1.2：自然语言选曲服务：输入校验、可用性判断、提示词、FoundationModels 端上模型生成（含 Mock）；1.4 起描述里有天气说法时带上当前天气
│  ├─ Recognition/          1.3：MusicRecognitionService（ShazamKit 识别，含 Mock）；本机歌单的存储 LocalPlaylistStore 在 Library/ 里
│  ├─ Personalization/      1.3：搜索记录、识曲记录（只存本机）、“记录搜索与识曲记录”开关、汇总偏好信号的 PreferenceSignalsCollector
│  └─ Weather/              1.4：WeatherStore（位置、缓存、当前情境、收听日志用的天气）、WeatherKit 与模拟数据来源、本地天气提醒排程、把天气发布给小组件的 WeatherWidgetPublisher
└─ Resources/               素材：App 图标与备用图标、图标预览、内置主题素材
MusicMateTests/             App 单测（Swift Testing，模拟器运行）
MusicMateWidgets/           1.4：小组件扩展：主屏幕与锁屏的天气小组件、控制中心按钮（自己的 Info.plist、entitlements 与隐私清单）
MusicMateShared/            1.4：App 与小组件扩展共用的源文件（小组件视图），同一个文件夹同时编进两个 target
Packages/MusicMateCore/     与 UI 无关的核心包：Archive（ZIP）、Models、Persistence（JSONFileStore；1.4 加 App 与小组件共用的 App Group 标识 AppGroup）、Theme（清单解析、校验、可读性、主题库）
└─ Sources/MusicMateCore/   上面这些模块，以及 1.1–1.4 新增的：
   ├─ Rules/                1.1：智能歌单规则：条件谓词与编解码、求值（命中 / 未知 / 不匹配）、歌单同步（PlaylistSync）
   ├─ Library/              1.1：DuplicateDetector，识别重复歌曲
   ├─ Listening/            1.1：收听事件、播放会话跟踪与收听日志存储；1.4 加记录里的天气（ListeningWeather）
   ├─ Recommendation/       1.2：根据本地规则的推荐计算与推荐理由；1.4 加按天气情境的卡片
   │  └─ Personalization/   1.3：偏好画像、猜你喜欢排序与无限流会话（PersonalStreamSession）、每日推荐的日键、查询规划与合并
   ├─ NaturalLanguage/      1.2：端上模型输出的选曲草稿（SelectionDraft）及其校验；1.4 加天气说法的识别与上下文（NaturalSelectionWeather）
   ├─ Weather/              1.4：天气模型与归类、11 个情境与流派 / 搜索词对照、缓存规则、插图命名、天气提醒规则；第二批加当天天气归纳、收听习惯、小组件的内容与快照
   └─ DeepLink/             1.4：musicmate:// 链接格式（小组件点按、控制中心按钮）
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
| `themeCenter` | 切到设置标签，推入主题中心（设置 > 外观 > 主题） |
| `themePreview:<主题 ID>` | 同 `themeCenter`，再打开指定主题的预览页 |
| `iconPicker` | 切到设置标签，直接推入 App 图标选择页（设置 > 外观 > App 图标） |
| `importReview:<.mtheme 绝对路径>` | 同 `themeCenter`，再打开该文件的导入审核面板（为了显示检查结果会模拟 Pro）；路径须以 `/` 开头 |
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
| `recommendations:local` | 同 `recommendations:empty`，推入前清空收听日志并写入示例记录（开启记录）；整页最下方“根据你的收听”显示“根据本地规则”的卡片 |
| `stationNowPlaying` | 跳过首启，假数据，播放假数据推荐里的直播电台（Mock 引擎，没有声音）并打开正在播放页（电台标签、队列页说明、禁用的随机 / 重复） |
| `naturalSelection` | 假数据 + 模拟模型，切到搜索并打开自然语言选曲面板，输入框预填“适合深夜写代码的歌” |
| `naturalSelection:review` | 同 `naturalSelection`，但预填“很久没听、以前常听的歌”并自动生成，停在审核页（模拟模型给出“最近 90 天未播放 + 播放次数 ≥ 5”两个条件和搜索词“怀旧金曲”，挑选、搜索、保存三个操作都有） |
| `guessYouLike` | 跳过首启、假数据，打开收听日志与“记录搜索与识曲记录”，清空后写入示例收听日志、示例搜索词与识曲记录，收藏 3 首假数据里的歌，再开播“猜你喜欢”（Mock 引擎，没有声音）并打开正在播放页（标题上方“正在播放：猜你喜欢”）；原猜你喜欢列表页已删除 |
| `guessYouLikeStream` | 同 `guessYouLike` |
| `guessYouLikeStream:queue` | 同 `guessYouLikeStream`，一打开就是“队列已打开”：没有“接下来”，只有“猜你喜欢会根据你的喜好实时挑选下一首” |
| `weatherScene:<情境>` | 跳过首启、假数据 + 模拟天气，写入与 `guessYouLike` 相同的示例信号，再开播该天气情境的连续播放（Mock 引擎，没有声音）并打开正在播放页（如 `weatherScene:rainy` 标题上方“正在播放：雨天”）；情境为 `WeatherScene` 的 rawValue：`rainy`、`snowy`、`sunny`、`overcast`、`foggy`、`windy`、`muggyNight`、`cold`、`earlyMorning`、`sunset`、`night` |
| `weatherScene:<情境>:queue` | 同 `weatherScene:<情境>`，一打开就是“队列已打开”：没有“接下来”，只有“雨天会根据天气情境和你的喜好实时挑选下一首”等 |
| `weatherHome:<类别>` | 跳过首启、假数据（暂停的示例队列，首页有“继续播放”卡片）+ 模拟天气，类别为 `WeatherCategory` 的 rawValue（`clear`、`partly-cloudy`、`cloudy`、`fog`、`light-rain`、`heavy-rain`、`thunderstorm`、`snow`、`sleet`、`windy`），白天；位置设为测试城市（上海，会写进本机的天气设置），停在首页看天气卡片 |
| `weatherHome:<类别>:night` | 同 `weatherHome:<类别>`，夜间（缺少夜间插图的类别用白天版） |
| `weatherHome:<类别>[:night]:invite` | 同 `weatherHome:<类别>[:night]`，并强制显示卡片下方的“下雨前提醒我？”邀请（不看“出现过”的记录，出现即记下）；不加 `:invite` 时按正常规则：没开任何天气提醒、从没出现过邀请时才出现一次 |
| `weatherHome:noLocation` | 同 `weatherHome:<类别>`，但清掉天气位置：卡片显示“看看今天的天气适合听什么”与“选择城市”“使用当前位置” |
| `weatherEffect:<类别>` | 同 `weatherHome:<类别>`（类别相同），再打开“天气背景效果”开关（会写进本机的外观设置），停在首页看主题背景上的天气效果：`light-rain` / `heavy-rain` / `thunderstorm` 斜雨丝（大雨更密）、`snow` / `sleet` 雪花、`fog` 雾带、`cloudy` 灰调、`clear` / `partly-cloudy` 右上角暖光；系统开了“减弱动态效果”或低电量模式时只有静态色调 |
| `weatherEffect:<类别>:night` | 同 `weatherEffect:<类别>`，夜间：色调换成整体轻微压暗（雨、雪、雾的粒子照常） |
| `weatherMusic` | 同 `weatherHome:light-rain`，再在首页推入“天气与音乐”页（未来 12 小时、全部情境、天气设置） |
| `weatherSettings` | 模拟天气（白天小雨、上海），切到设置标签并推入“天气与通知”（位置、推荐参考天气、天气提醒分组、天气数据标识） |
| `weatherReminderConsent` | 同 `weatherSettings`，再弹出打开降水提醒前的说明（会发哪几类、每天最多几条、免打扰、可能不准、随时可关；“继续”申请通知权限 /“暂不开启”） |
| `searchRecents` | 跳过首启、假数据，打开“记录搜索与识曲记录”，清空搜索记录后写入 5 个示例搜索词，停在搜索标签的空查询状态（显示“最近搜索”） |
| `personalizationInvite` | 跳过首启、假数据，停在首页并弹出“开启个性化推荐”邀请（不看也不改“是否询问过”的记录，点了按钮才照常写入）；其他 `-MMDemoScreen` 值一律不弹邀请 |
| `dailyRecommendations` | 假数据，写入与 `guessYouLike` 相同的示例信号、删掉每日推荐缓存，再在首页推入“每日推荐”页（当场生成今天的推荐） |
| `dailyRecommendations:offline` | 同 `dailyRecommendations`，模拟曲库请求失败（离线）：只有资料库歌曲并提示离线 |
| `dailyRecommendations:notSubscribed` | 同 `dailyRecommendations`，模拟已授权、确认未订阅：不发曲库请求，只从资料库挑并说明 |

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
| [docs/E2E-matrix.md](docs/E2E-matrix.md) | PRD 16 节 E2E 用例（1.0–1.1 的 18 条与 1.4 的 E2E-19 至 E2E-30）与实现位置、自动化测试、待真机部分的对照，以及 1.1–1.4 的需求覆盖 |
| 截图：[docs/screenshots/1.0/](docs/screenshots/1.0/README.md)、[docs/screenshots/1.1/](docs/screenshots/1.1/README.md)、[docs/screenshots/1.2/](docs/screenshots/1.2/README.md)、[docs/screenshots/1.3/](docs/screenshots/1.3/README.md) | 各版本验收截图（模拟器 + `-MMDemoScreen`），每张注明设备、界面和观察；1.4 第一批截图见 [docs/screenshots/1.4/](docs/screenshots/1.4/README.md) |
| [docs/compliance-checklist.md](docs/compliance-checklist.md) | 审核条款与 Apple Music Identity Guidelines 逐条核对、隐私营养标签建议 |
| [docs/app-review-notes.md](docs/app-review-notes.md) | 提审备注草稿（中英双语） |

## 后续路线

| 版本 | 内容 |
| --- | --- |
| 1.1（已完成） | 规则式智能歌单（Pro）、资料库整理（重复歌曲检测、批量加歌）、端侧收听日志，见 [1.1 范围](#11-范围)。同步发布默认分支 B（只增不减），M0 W4 真机确认 `edit` 为替换语义后可切到分支 A；E2E-08、09 的真机部分见 [E2E 对照表](docs/E2E-matrix.md)。 |
| 1.2（已完成） | 推荐：Apple Music 个性化推荐、相似艺人与电台、可解释的本地推荐卡片（只用本机数据，在设备上计算）；自然语言选曲（设备上的端上模型把描述转成可审核的筛选条件与搜索词；FR-REC-04 原定“可顺延”到 1.3，已随 1.2 交付），见 [1.2 范围](#12-范围)。真机部分见 [M0 清单](docs/M0-device-verification.md) C 组、N 组与 [E2E 对照表](docs/E2E-matrix.md)的“1.2 需求覆盖”。 |
| 1.3（已实现，待真机验证） | MusicMate 歌单（只存本机）、快速收藏与“添加到…”、导入到 Apple Music、听歌识曲（ShazamKit）；猜你喜欢（点了直接连续播放）与每日推荐（用本机信号在设备上计算；搜索与识曲记录默认关闭，首次启动询问一次；不发通知）、正在播放页的歌名 / 艺人名可点、标签栏只留 4 个页面标签（主题移到 设置 > 外观 > 主题），见 [1.3 范围](#13-范围)。真机部分见 [M0 清单](docs/M0-device-verification.md) K 组、G 组、V 组与 [E2E 对照表](docs/E2E-matrix.md)的“1.3 需求覆盖”；提审前还要更新 App 隐私说明与麦克风用途文案的核对（[合规清单](docs/compliance-checklist.md)附录 A 第 7 条、附录 C）。 |
| 1.4（第一批已实现，待真机验证） | 天气联动第一批：天气数据与位置（WeatherKit，默认手选城市）、推荐参考天气、首页天气卡片与可替换的天气插图、“天气与音乐”页与情境连续播放、本地天气提醒（默认全关，打开前先说明并申请通知权限）、天气背景效果；猜你喜欢每次点开都不一样，见 [1.4 范围](#14-范围)。还没做：第二批（每日推荐参考当天预报、自然语言选曲理解天气、收听日志记录天气、“雨天常听”本地推荐、小组件、Siri / 快捷指令 / 控制中心）、第三批（智能歌单的“收听时天气”条件、天气回顾、情境播放的实时活动）与 iCloud 同步（FR-SYNC-01，可顺延到 1.5）。天气功能全部免费。真机部分见 [M0 清单](docs/M0-device-verification.md) WX 组、G13 与 [E2E 对照表](docs/E2E-matrix.md)的“1.4 需求覆盖”；提审前还要核对隐私说明与隐私营养标签里的粗略位置、天气提醒的同意流程（审核条款 4.5.4）与 WeatherKit 标识（[合规清单](docs/compliance-checklist.md)）。 |
| 之后（不承诺时间） | 主题编辑器与主题社区。歌词不进入任何已排期版本。 |
