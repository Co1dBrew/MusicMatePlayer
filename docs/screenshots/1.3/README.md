# 1.3 验收截图（推荐升级验收，2026-11-16 第三轮反馈后重截）

生成方式：Debug 构建（`DERIVED_DATA=/tmp/mm-dd-fv scripts/build.sh Debug`），
`xcrun simctl install <UDID> /tmp/mm-dd-fv/Build/Products/Debug-iphonesimulator/MusicMate.app`，
先用 `xcrun simctl status_bar <UDID> override --time 9:41 --batteryState charged --batteryLevel 100` 统一状态栏（没设蜂窝信号，信号格显示为四个点），模拟器外观为浅色，
再 `xcrun simctl launch --terminate-running-process <UDID> <bundleId> -MMDemoScreen <值>`，
等 8 秒（`guessYouLike` 和 `guessYouLikeStream:queue` 要先开播，等 10 秒）后 `xcrun simctl io <UDID> screenshot`，再用 `sips -Z 1000` 缩小（460 × 1000，与 1.2 相同）。`-MMDemoScreen` 各值的含义见根目录 README 的“启动参数”一节。

按表格顺序一次截完（`iphone-13` 除外，它在另一台 iOS 26.5 模拟器上单独截）。`guessYouLike` 会写入示例收听日志、搜索、识曲与收藏，然后开始连续播放“猜你喜欢”并打开正在播放页，所以放在最前；之后各图里的“上次播放”卡片和迷你播放器都是它开播的 Northern Echoes / Mira Solano。`recommendations` 推入前会关掉收听日志并清空记录，所以排在 `home` 后面。三个 `dailyRecommendations` 钩子各自写入示例信号，并模拟曲库取歌和订阅状态，与前面的顺序无关。`guessYouLikeStream:queue` 重新写入信号、开播，然后直接打开队列。`settings` 和 `themeCenter` 不依赖示例数据。

| 文件 | 设备 | 界面（`-MMDemoScreen`） | 观察 |
| --- | --- | --- | --- |
| `iphone-01-guess-you-like.png` | iPhone 18 Pro（iOS 27.2） | `guessYouLike` | 写入示例信号后直接开始连续播放“猜你喜欢”，并打开正在播放页（不再推入列表页）。顶部是“正在播放”和右上角的收起箭头；封面下方是紫色的“正在播放：猜你喜欢”（星光图标），然后是 Northern Echoes / Mira Solano / 白日梦 Vol. 2、收藏和添加到歌单两个按钮、进度条（0:04 / -4:21）。随机播放和重复按钮是灰的，中间是暂停键。音量一行在模拟器上只显示两端的喇叭图标和隔空播放按钮，没有滑块。最下面是队列按钮 |
| `iphone-02-home.png` | iPhone 18 Pro | `home` | 首页顶部是“上次播放”卡片（Northern Echoes / Mira Solano，0:01 / 4:26，“继续播放”），就是上一步开播的歌。下面并排两张卡片：“猜你喜欢 · 根据你的喜好连续播放”（右上角是播放三角）和“每日推荐 · 每天更新 30 首”（右上角是“>”）。再往下是“最近播放”：落日回声 / Neon Harbor、夏夜之歌 / 山海回声、Wild Hearts，右侧露出第二列，第 3 行的副标题起在迷你播放器和标签栏后面。底部是悬浮标签栏“首页 / 搜索 / 资料库 / 设置”，右端是单独的识曲圆钮，没有侧边气泡；屏幕最下沿还露出下一个区块“为你推荐 / 查看全部”的标题 |
| `iphone-03-recommendations.png` | iPhone 18 Pro | `recommendations` | 从首页推入的“为你推荐”整页，左上角是返回按钮。顶部是和首页相同的两张卡片“猜你喜欢 / 每日推荐”。下面是 1.2 的“为你推荐 · 根据你最近的播放”（个人电台、第一人称、日落大道……）和“精选歌单”货架，都带“来自 Apple Music 推荐”标签；“精选歌单”的卡片在迷你播放器和标签栏后面。页面大标题和第一个货架都叫“为你推荐”，与 1.2 相同 |
| `iphone-04-daily-recommendations.png` | iPhone 18 Pro | `dailyRecommendations` | 每日推荐页。左上角是返回按钮，右上角新增“选择”。下面是“11月16日 · 每天更新”和“共 30 首”，“播放全部 / 随机播放”下面新增一整行的“添加到歌单”。每首歌带来源标签和理由：紫色“Apple Music”配“Mira Solano 的热门歌”“江小渔的热门歌”“你搜索过「蓝调猫咪」”；灰色“资料库”（房子图标）配“你常听 Mira Solano”“你常听晴天制造所（还没怎么听过）”。两种来源混在一起排。第 6 首起在迷你播放器和标签栏后面 |
| `iphone-05-daily-recommendations-offline.png` | iPhone 18 Pro | `dailyRecommendations:offline` | 按钮上方多了一条提示“暂时连不上 Apple Music，今天先从你的资料库推荐”（无网络图标），“选择”和“添加到歌单”都还在。可见的歌都是“资料库”来源（Distant Garden (Remix)、银河旅行、Golden Coast、Velvet Rain……），理由有“你常听 Mira Solano”“你收藏过 Velvet Static 的歌”等，仍是“共 30 首” |
| `iphone-06-daily-recommendations-not-subscribed.png` | iPhone 18 Pro | `dailyRecommendations:notSubscribed` | 提示条换成“订阅 Apple Music 后，每日推荐会加入曲库里的新歌”。可见的歌都是“资料库”来源，“共 30 首”，列表和离线时相同 |
| `iphone-07-personalization-invite.png` | iPhone 18 Pro | `personalizationInvite` | 首启邀请面板“开启个性化推荐”，几乎占满全屏，后面的首页只在顶部露出一条灰色。说明文字是“MusicMate 可以在这台设备上记录你的收听日志、搜索词和听歌识曲结果，用来生成‘猜你喜欢’和‘每日推荐’。”，下面三条要点：记录只保存在本机，不会上传或出售；推荐只在 App 里显示，不会发送通知；随时可以在 设置 > 收听日志与隐私 中关闭或清除。底部是“开启”和“暂不开启”，中间大片空白。没有截断 |
| `iphone-08-search-recents.png` | iPhone 18 Pro | `searchRecents` | 搜索页的空查询状态，标签栏“搜索”选中。分段控件“Apple Music 曲库 / 我的资料库”下面是“用一句话描述想听的”卡片，再下面是“最近搜索 / 清除”，5 条示例词依次是城市夜跑、林间信号、爵士钢琴、雨天咖啡馆、Lo-fi 学习，每条带时钟图标；最后一条在迷你播放器后面。卡片右边缘不再被识曲按钮压住 |
| `iphone-09-listening-log.png` | iPhone 18 Pro | `listeningLog` | 设置 > 收听日志与隐私 > 收听日志，左上角是返回按钮，标签栏“设置”选中。“记录收听日志”开关和说明，“已保存的记录”（共 40 条记录、查看记录、红色的“清除全部收听记录”），“关于收听日志”的第一条“记录哪些内容”；第二条“只保存在本机”在迷你播放器后面。开关开着、有 40 条记录，都是前面的钩子留下的示例数据，`listeningLog` 本身不写也不清。“搜索与识曲记录”分组在页面最后，首屏看不到 |
| `iphone-10-guess-you-like-queue.png` | iPhone 18 Pro | `guessYouLikeStream:queue` | 新增。连续播放“猜你喜欢”时打开队列：正在播放页上半部分换成队列，顶部是“个性化推荐 / 猜你喜欢”和一句说明“猜你喜欢会根据你的喜好实时挑选下一首”，下面“正在播放”只有当前这一首（Northern Echoes / Mira Solano，浅紫底、喇叭图标），没有“接下来”分组。下半部分仍是“正在播放：猜你喜欢”、歌名、进度和控制按钮，最下面的队列按钮呈选中状态 |
| `iphone-11-settings.png` | iPhone 18 Pro | `settings` | 新增。设置首页，标签栏“设置”选中。“Apple Music”分组：授权状态（已授权）、订阅状态（已订阅（已开启同步资料库））和说明；“外观”分组第一行是“主题”，行尾显示当前主题“默认”和“>”，下面是“App 图标”和“外观模式 · 跟随系统”；再往下是“Pro”分组（状态 未解锁、购买 Pro），后面的内容在迷你播放器和标签栏后面。“主题”标签已删，主题中心只从这里进入 |
| `iphone-12-theme-center.png` | iPhone 18 Pro | `themeCenter` | 新增。从 设置 > 外观 > 主题 推入的主题中心，左上角是返回按钮，标签栏“设置”选中。“当前主题”卡片（默认 · 经典 · v1.0.0，“>”），“内置主题”网格第一行是“默认”（紫框、“使用中”）和“夜色”；第二行“黑胶 / 纸本”只露出带“Pro”锁的上半部分，其余在迷你播放器和标签栏后面。与 `docs/themes/images/theme-center-light.png` 是同一张图 |
| `iphone-13-home-ios26.png` | iPhone 17 Pro（iOS 26.5） | `home` | 新增，用来对照识曲入口。首页内容与 `iphone-02` 相同（两张卡片在“最近播放”上方），但标签栏只有“首页 / 搜索 / 资料库 / 设置”四个标签，右端没有识曲圆钮；识曲是贴在右缘、只露出半个圆的侧边气泡，在“最近播放”第一行旁边，压在第二列的封面上。这台模拟器没跑过 `guessYouLike`，“上次播放”和迷你播放器是示例队列快照里的“银河来信 / 林间信号”（0:00 / 2:58） |

## 遗留问题

1. **识曲入口随系统和布局不同**：iOS 27 及以上的 iPhone（包括 Duo 外屏、Duo 内屏竖持、大屏 iPhone 横持），只要没有竖向标签栏，识曲就是底部标签栏那一行右端单独的圆钮（`Tab(role: .prominent)`），这时不显示侧边气泡，截图里识曲不再压住“随机播放”、入口卡片或自然语言卡片。有竖向标签栏时（Duo 内屏横持）识曲在竖条里；iOS 26 与 iPad 宽布局仍是贴边的侧边气泡。iOS 26 的气泡见 `iphone-13-home-ios26.png`，可以拖到左缘或上下移动，位置会记住；Duo 内屏竖持、大屏 iPhone 横持、iPad 和竖向标签栏布局不在这些截图中（命令行不能把 Duo 模拟器展开，内屏竖持没有截到）。
2. **有些状态命令行截不到**：`-MMDemoScreen` 只能打开页面，不能滚动或点按。没截到的有：每日推荐的“选择”模式和“添加到歌单”面板、正在播放页点歌名或艺人名之后的跳转、每日推荐首屏以下的歌、“最近播放”的第二列、主题中心第二行以下的主题卡片、收听日志页末尾的“搜索与识曲记录”分组、邀请面板点“开启 / 暂不开启”之后的状态、最近搜索的点按与“清除”确认框。这些要在 Simulator 里手动检查，或者按 M0 清单 G 组在真机上看。
3. **截图依赖前面钩子留下的数据**：“上次播放”卡片和迷你播放器显示的是最近一次开播的歌（这一轮是 `guessYouLike` 开播的 Northern Echoes；没开播过时是示例队列快照里的“银河来信 / 林间信号”，见 `iphone-13`）。`listeningLog` 显示的开关状态和记录条数取决于之前跑过哪些钩子。要单独重截，先跑一次 `guessYouLike` 或 `dailyRecommendations`，或者卸载重装（本机数据全部清掉，开关回到默认关闭）。
4. **迷你播放器**：除邀请面板和两张正在播放页外，每张图底部都有迷你播放器（暂停状态），会挡住列表最后一两行。
