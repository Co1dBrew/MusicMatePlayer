# 1.2 验收截图（V12a 最终验收，2026-11-13）

生成方式：Debug 构建（`DERIVED_DATA=/tmp/mm-dd-r4a scripts/build.sh Debug`），
`xcrun simctl install <UDID> /tmp/mm-dd-r4a/Build/Products/Debug-iphonesimulator/MusicMate.app`，
`xcrun simctl launch --terminate-running-process <UDID> <bundleId> -MMDemoScreen <值>`，
等 12 秒后 `xcrun simctl io <UDID> screenshot`，再用 `sips -Z 1000` 缩小。`-MMDemoScreen` 各值的含义见根目录 README 的“启动参数”一节。
`recommendations:local` 会清空收听日志、写入示例记录并开启记录；`stationNowPlaying` 会真的播放假数据电台（Mock 引擎，没有声音），并清掉模拟器上的队列快照，所以放在最后截。

| 文件 | 设备 | 界面（`-MMDemoScreen`） | 观察 |
| --- | --- | --- | --- |
| `iphone-01-recommendations.png` | iPhone 18 Pro（iOS 27.2） | `recommendations` | 从首页推入的“为你推荐”整页，左上角有返回按钮。“为你推荐 · 根据你最近的播放”和“精选歌单”两个货架都带紫色的“来自 Apple Music 推荐”标签；卡片横向滚动，右侧第三张只露出一半，属预期。“个人电台”卡片右下角有播放按钮，歌单卡片下写“示例编辑部”。第三块“电台 · 随时开播，不用挑歌”只露出标题，标签和卡片在标签栏后面，再往下的内容没截到。页面大标题和假数据里第一个货架都叫“为你推荐”，看上去重复。没有截断或重叠 |
| `iphone-02-recommendations-empty.png` | iPhone 18 Pro | `recommendations:empty` | 重截。第一次截图时模拟器上留着之前运行写入的示例收听日志，记录也开着；这个钩子不清日志，所以下面照样出现“根据本地规则”的卡片，截图和 `iphone-03` 完全相同（md5 一致）。卸载重装 App（本机数据全部清掉，收听日志回到默认关闭）后重截，现在的内容是：“来自 Apple Music 推荐”标签下只有一张空态卡片“暂时没有推荐”，说明文字三行居中（可能与地区、账号状态有关，也可能推荐还在生成中），电台和相似艺人都没有单独出现；“根据你的收听”分区先写明“只用这台设备上的收听日志和资料库数据计算，不会上传。”，下面是“开启收听日志？”邀请卡（记录哪些内容、只保存在本机、可以随时关闭或清除）和“开启 / 暂不”两个按钮。没有截断 |
| `iphone-03-recommendations-local.png` | iPhone 18 Pro | `recommendations:local` | Apple Music 部分的空态卡片同上。“根据你的收听”下的第一张卡片带灰色的“根据本地规则”标签（手机图标），和紫色的“来自 Apple Music 推荐”区分得开。卡片标题“最近常听的艺人：Mira Solano”，推荐原因是“过去 30 天你在本 App 里播放资料库中 Mira Solano 的歌 18 次（8 首不同的歌），在资料库艺人里最多。”，统计行“近 30 天播放 18 次 · 资料库里共 15 首”，右上角有“>”可进详情。下面列出 4 首歌，第 4 首和“查看全部 15 首”在标签栏后面。没有截断 |
| `iphone-04-home.png` | iPhone 18 Pro | `home` | 首页顶部是“已暂停”卡片（银河来信 / 林间信号，0:00 / 2:58，“继续播放”），内容来自模拟器上的队列快照。“最近播放”有 4 行，右侧露出下一列（横向分页）。“为你推荐 / 查看全部”分区标题和“来自 Apple Music 推荐”标签被迷你播放器挡住大半，卡片在标签栏后面；迷你播放器显示“银河来信”，带播放和下一首按钮。被挡住的都是可以滚动出来的内容，没有截断 |
| `iphone-05-natural-selection.png` | iPhone 18 Pro | `naturalSelection` | “用一句话选曲”面板，左上角是“关闭”。输入框预填“适合深夜写代码的歌”，计数“9/200”。“试试这样说”是一排横向示例，第二个“很久没听的老歌”在右边被裁掉一半，可以横向滚动。下面是“生成”按钮和说明“描述只在这台设备上处理，不会上传。模型只给出筛选条件和搜索词，挑选、搜索和播放都由你确认后再进行。”，下半屏空白 |
| `iphone-06-natural-selection-review.png` | iPhone 18 Pro | `naturalSelection:review` | 审核页。顶部提示“以下内容由设备上的模型生成，请确认后再使用。”，下面是原话“很久没听、以前常听的歌”和模拟模型给的概括“（模拟）以前常听、最近很久没听的歌”。“资料库筛选条件”有两条（最近 90 天未播放、播放次数 ≥ 5），注明“条件需同时满足。”；“搜索词”是一个“怀旧金曲”。“确认后再执行”有三项：在资料库中挑选、搜索 Apple Music：怀旧金曲、保存为智能歌单（带锁，需要 Pro）。最后一项贴着屏幕底，再往下有没有内容没截到。根目录 README 原先写这个值的审核页“只有搜索词”，和钩子实际预填的描述对不上，已改正 |
| `iphone-07-station-now-playing.png` | iPhone 18 Pro | `stationNowPlaying` | 正在播放页。封面下是“正在播放电台：Mock 直播”和“直播”标签，标题“Mock 直播 第 1 首”，副标题“Mock 电台”；进度条换成了“直播”字样。随机、重复置灰，上一首 / 暂停 / 下一首可用。音量一行只有两端的喇叭图标，中间的滑杆没有画出来：系统音量控件在模拟器上不显示，要在真机上看。底部是 AirPlay 和队列按钮。队列页里的电台说明要点开队列才看得到，没截到 |
| `ipad-01-home-docked.png` | iPad Pro 13-inch (M5)（iOS 27.2），竖屏 | `main` | 2026-11-14 补截：首页“最近播放”下方的“为你推荐”区块完整可见（标题、“查看全部”、“来自 Apple Music 推荐”标签、5 张推荐卡），补上 `iphone-04` 里被迷你播放器挡住的部分；右侧为常驻栏 |

## 遗留问题

1. **`recommendations:empty` 的结果曾取决于模拟器上的收听日志（已处理）**：V12a 之后，`recommendations`、`recommendations:empty`、`recommendations:failed` 推入前会关掉收听日志并清空记录（`RootView.applyDemoScreen`），只有 `recommendations:local` 写入示例记录，重截不再受模拟器上残留数据影响。本目录的 `iphone-02` 是卸载重装后截的，内容与修复后一致。
2. **有些状态命令行截不到**：`-MMDemoScreen` 只能打开页面，不能滚动或点按，所以推荐页首屏以下的部分（电台卡片、相似艺人）、本地推荐的“查看全部”和详情页、审核页最下方、电台播放时队列页里的说明都没截到，要在 Simulator 里手动检查。
3. **没截失败态**：`recommendations:failed`（失败态和“重试”）不在本次清单里。
4. **音量滑杆**：模拟器上不显示，正在播放页的音量一行要在真机上确认。
