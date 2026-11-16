# 1.3 验收截图（推荐升级验收，2026-11-15）

生成方式：Debug 构建（`DERIVED_DATA=/tmp/mm-dd-ra2 scripts/build.sh Debug`），
`xcrun simctl install <UDID> /tmp/mm-dd-ra2/Build/Products/Debug-iphonesimulator/MusicMate.app`，
`xcrun simctl launch --terminate-running-process <UDID> <bundleId> -MMDemoScreen <值>`，
等 8 秒后 `xcrun simctl io <UDID> screenshot`，再用 `sips -Z 1000` 缩小（460 × 1000，与 1.2 相同）。`-MMDemoScreen` 各值的含义见根目录 README 的“启动参数”一节。
按表格顺序一次截完。`guessYouLike` 会打开两个记录开关，并写入示例收听日志、搜索、识曲与收藏，所以放在最前；`home` 的“猜你喜欢”区块用的就是这些信号，所以紧接着截。`recommendations` 推入前会关掉收听日志并清空记录，所以排在 `home` 后面。三个 `dailyRecommendations` 钩子各自写入示例信号，并模拟曲库取歌和订阅状态，与前面的顺序无关。

| 文件 | 设备 | 界面（`-MMDemoScreen`） | 观察 |
| --- | --- | --- | --- |
| `iphone-01-guess-you-like.png` | iPhone 18 Pro（iOS 27.2） | `guessYouLike` | 从首页推入的“猜你喜欢”详情页，左上角有返回按钮。概括行“根据你的收听 38 次、收藏 3 首、搜索 3 次、识曲 2 次”，下面列出常听艺人（Mira Solano、晴天制造所、江小渔）和流派（原声带、独立、古典），“独立”换了行。“播放全部 / 随机播放”下面的每首歌都带一行理由，例如“你常听 Mira Solano”、“你常听晴天制造所（还没怎么听过）”、“你在资料库里常听江小渔”、“你收藏过 Velvet Static 的歌”。第 6 首起在迷你播放器和标签栏后面。悬浮的听歌识曲按钮压住了“随机播放”按钮的右端，文字没被挡住（见遗留问题 1） |
| `iphone-02-home.png` | iPhone 18 Pro | `home` | 首页顶部是“上次播放”卡片（银河来信 / 林间信号，0:00 / 2:58，“继续播放”），内容来自示例队列。下面是“猜你喜欢 / 查看全部”区块，第一列两行（Distant Garden (Remix) · 你常听 Mira Solano；银河旅行 · 你常听晴天制造所（…，理由太长，用省略号截断），右侧露出第二列（横向分页）。再往下是“最近播放”，第 2 行起在迷你播放器和标签栏后面。识曲按钮压在卡片进度条的右端 |
| `iphone-03-recommendations.png` | iPhone 18 Pro | `recommendations` | “为你推荐”整页。顶部两张并排的入口卡片：“猜你喜欢”（根据你的收听、收藏、歌单、搜索与识曲）和“每日推荐”（每天更新 30 首），各带图标和“>”。下面是 1.2 的“为你推荐 · 根据你最近的播放”和“精选歌单”货架，都带“来自 Apple Music 推荐”标签；“精选歌单”的卡片在迷你播放器和标签栏后面。页面大标题和第一个货架都叫“为你推荐”，与 1.2 相同 |
| `iphone-04-daily-recommendations.png` | iPhone 18 Pro | `dailyRecommendations` | 每日推荐页。左上角是返回按钮，下面是“11月15日 · 每天更新”和“共 30 首”，再下面是“播放全部 / 随机播放”。每首歌带来源标签和理由：灰色“资料库”（房子图标）配“你常听 Mira Solano”之类的理由；紫色“Apple Music”配“Mira Solano 的热门歌”“苏晚晴的热门歌”。两种来源混在一起排。第 6 首起在迷你播放器和标签栏后面。这一屏上识曲按钮落在第一首歌的右侧空白处，没有挡住按钮 |
| `iphone-05-daily-recommendations-offline.png` | iPhone 18 Pro | `dailyRecommendations:offline` | 按钮上方多了一条提示“暂时连不上 Apple Music，今天先从你的资料库推荐”（无网络图标）。可见的歌都是“资料库”来源，仍是“共 30 首”。因为多了提示条，按钮下移，识曲按钮压住了“随机播放”的右端 |
| `iphone-06-daily-recommendations-not-subscribed.png` | iPhone 18 Pro | `dailyRecommendations:notSubscribed` | 提示条换成“订阅 Apple Music 后，每日推荐会加入曲库里的新歌”。可见的歌都是“资料库”来源，“共 30 首”，列表和离线时相同。识曲按钮同样压住“随机播放”的右端 |
| `iphone-07-personalization-invite.png` | iPhone 18 Pro | `personalizationInvite` | 首启邀请面板“开启个性化推荐”，几乎占满全屏，后面的首页只在顶部露出一条暗色。说明文字是“MusicMate 可以在这台设备上记录你的收听日志、搜索词和听歌识曲结果，用来生成‘猜你喜欢’和‘每日推荐’。”，下面三条要点：记录只保存在本机，不会上传或出售；推荐只在 App 里显示，不会发送通知；随时可以在 设置 > 收听日志与隐私 中关闭或清除。底部是“开启”和“暂不开启”，中间大片空白。没有截断 |
| `iphone-08-search-recents.png` | iPhone 18 Pro | `searchRecents` | 搜索页的空查询状态。分段控件“Apple Music 曲库 / 我的资料库”下面是“用一句话描述想听的”卡片，再下面是“最近搜索 / 清除”，5 条示例词依次是城市夜跑、林间信号、爵士钢琴、雨天咖啡馆、Lo-fi 学习，每条带时钟图标；最后一条在迷你播放器后面。识曲按钮压在自然语言卡片的右边缘，文字没被挡住 |
| `iphone-09-listening-log.png` | iPhone 18 Pro | `listeningLog` | 设置 > 收听日志与隐私 > 收听日志。“记录收听日志”开关和说明，“已保存的记录”（共 40 条记录、查看记录、红色的“清除全部收听记录”），“关于收听日志”的第一条“记录哪些内容”；第二条“只保存在本机”在迷你播放器后面。开关开着、有 40 条记录，都是前面的钩子留下的示例数据，`listeningLog` 本身不写也不清。1.3 新增的“搜索与识曲记录”分组（开关、说明、两种记录的条数与清除）在页面最后，首屏看不到，没截到 |

## 遗留问题

1. **识曲侧边气泡**：iPhone 竖屏等没有竖向标签栏的布局里，识曲按钮是贴在屏幕边缘、只露出半个圆（22pt 宽、44pt 高）的侧边气泡，默认在右缘、靠近迷你播放条上方；可以拖到左缘或上下移动，位置会记住。截图里它不压“随机播放”、入口卡片和“查看全部”等控件。Duo 内屏横持等竖向标签栏模式下，识曲按钮仍在右侧竖条里（不在这些截图中）。
2. **有些状态命令行截不到**：`-MMDemoScreen` 只能打开页面，不能滚动或点按。没截到的有：“猜你喜欢”和每日推荐首屏以下的歌、首页“猜你喜欢”区块的第二列、收听日志页末尾的“搜索与识曲记录”分组、邀请面板点“开启 / 暂不开启”之后的状态、最近搜索的点按与“清除”确认框。这些要在 Simulator 里手动检查，或者按 M0 清单 G 组在真机上看。
3. **截图依赖前面钩子留下的数据**：`home` 的“猜你喜欢”区块要先跑 `guessYouLike` 才有内容；`listeningLog` 显示的开关状态和记录条数取决于之前跑过哪些钩子。要单独重截，先跑一次 `guessYouLike` 或 `dailyRecommendations`，或者卸载重装（本机数据全部清掉，开关回到默认关闭）。
4. **迷你播放器**：除邀请面板外，每张图底部都有“银河来信 / 林间信号”迷你播放器，来自模拟器上的示例队列快照，与 1.2 相同。
