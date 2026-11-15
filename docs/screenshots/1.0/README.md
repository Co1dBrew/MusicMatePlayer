# 1.0 验收截图（V1b 冒烟，2026-11-13）

生成方式：Debug 构建（`DERIVED_DATA=/tmp/mm-dd-v1b scripts/build.sh Debug`），
`xcrun simctl launch --terminate-running-process <UDID> <bundleId> -MMDemoScreen <值>`，
等 3 秒后 `xcrun simctl io <UDID> screenshot [--display=<UUID>]`，再用 `sips -Z 1000` 缩小。

| 文件 | 设备 | 界面（`-MMDemoScreen`） | 观察 |
| --- | --- | --- | --- |
| `iphone-01-onboarding.png` | iPhone 18 Pro（iOS 27.2） | `onboarding` | 标题、三条用途说明、底部“继续”按钮完整，无截断 |
| `iphone-02-home.png` | iPhone 18 Pro | `home` | “上次播放”卡片、最近播放货架（第二列只露一部分，是横向滚动的设计）、迷你播放条、标签栏正常 |
| `iphone-03-search.png` | iPhone 18 Pro | `search:Lantern` | 曲库 / 资料库分段，列出 The Paper Lanterns 的歌；列表从迷你播放条的玻璃后面透出来，是系统效果 |
| `iphone-04-library-songs.png` | iPhone 18 Pro | `library:songs` | 种类分段、流派筛选、歌曲行右侧三行元数据都能读；长标题用省略号截断（“Crystal Signals (Acoust…”），符合预期 |
| `iphone-05-nowplaying-classic-compact.png` | iPhone 18 Pro | `nowPlaying:classic:compact` | 封面、标题、进度条、随机 / 上一首 / 播放 / 下一首 / 循环、音量、AirPlay、队列入口都能看到 |
| `iphone-06-nowplaying-vinyl-compact.png` | iPhone 18 Pro | `nowPlaying:vinyl:compact` | 黑胶唱片 + 中心封面，控件完整 |
| `iphone-07-nowplaying-vinyl-halffold.png` | iPhone 18 Pro | `nowPlaying:vinyl:halfFold` | 唱片在折痕上方，标题和控件在折痕下方；粉色横带是注入的模拟折痕，没有内容压在折痕上 |
| `iphone-08-themecenter.png` | iPhone 18 Pro | `themeCenter` | 当前主题“默认”；内置主题网格（默认·使用中、夜色、黑胶 Pro、纸本 Pro） |
| `iphone-09-settings.png` | iPhone 18 Pro | `settings` | Apple Music / 外观 / Pro 分组；长值“已订阅（已开启同步资料库）”没有截断 |
| `iphone-10-debugpanel.png` | iPhone 18 Pro | `debugPanel` | 构建配置 Debug、数据来源“假数据（Mock）”、模拟的授权和订阅、地区、当前主题 |
| `iphone-11-home-dark.png` | iPhone 18 Pro，系统深色 | `home` | （UI5 已删除“今日主题推荐”区块，本图为删除前所截，未重截）V1c 重截：“今日主题推荐”卡片改用当前主题的深色卡片底，推荐主题（纸本）的配色只在左侧色样里；卡片滚到迷你播放条和标签栏下面时，歌名、歌手和标签文字都能读（遗留问题 2 已处理） |
| `ipad-01-main.png` | iPad Pro 13-inch (M5)（iOS 27.2），竖屏 | `main` | 顶部浮动标签栏；右侧常驻“正在播放 / 播放队列”栏出现了。（2026-11-14 UI3 重截：常驻栏整栏是一个 List、一起上下滚动——顶部大封面（取满内容宽约 278 pt，上方在安全区之下留白、不贴顶），曲目信息与“展开”一行，进度，随机 / 上一首 / 播放 / 下一首 / 循环一行，两端小喇叭与 AirPlay 在同一水平线上（模拟器不显示系统音量滑块）；下面直接接队列，没有卡片边框、与面板背景一致：“播放队列 / 编辑”、“正在播放”（整行高亮）、“接下来”，当前曲目之下完整露出 7 首，往上推整栏滚动；首页里也能看到 1.2 的“为你推荐”区块） |
| `ipad-02-nowplaying-vinyl-wide.png` | iPad Pro 13-inch (M5)，竖屏 | `nowPlaying:vinyl:wide` | 左边唱片，右边标题、进度、控件和队列。等 3 秒时全屏页还在上滑动画里，这张是启动后约 4 秒重截的 |
| `duo-01-main-outer.png` | iPhone Duo（iOS 27.2），外屏 | `main` | V1c 重截：系统把标签栏摆成右侧的竖向悬浮条（状态栏也竖排在右上角）；“最近播放”货架现在裁在竖条左侧，第二列只露出安全区内的一截，不再从竖条下面穿过（遗留问题 3 已处理） |
| `duo-01-main-inner.png` | iPhone Duo，内屏横持（用户在 Simulator 窗口里手动展开；UI2 之前截的，标签栏还在左半边底部——UI2 把常驻栏移进标签内容、TabView 铺到右缘后，标签栏应进右侧竖条，待展开后重截 / 真机 M0 F13） | `main`（加 `-MMInterfaceOrientation landscape`，等 12 秒） | 窗口 951×669，安全区内宽约 867 ≥ 860，右侧出现常驻“正在播放 / 队列”栏，迷你播放条不显示；状态栏竖排在右侧安全区里。Q2 重截：常驻栏按 `DockedPanelSizing` 分配高度，横持走并排一档——小封面、曲目信息与“展开”一行，音量与 AirPlay 一行，内嵌队列约占栏高 40%，露出队列标题、当前曲目和“接下来”分区（遗留问题 4 已处理）。Q1a 重截：随机 · 上一首 · 播放 / 暂停 · 下一首 · 循环并成一行，内嵌队列用紧凑样式（标题行更矮，“正在播放 / 接下来”是小字标签行），队列卡片约 320 pt，完整露出 3 行（当前曲目 + “接下来”两首），第 4 行在卡片底边之下、可滚动；“接下来”的行可点按跳过去播放。UI3 之后常驻栏改为整栏一个 List（头部大封面 + 无框队列一起滚动，见 `ipad-01-main.png`），本图仍是旧布局，待展开后重截 / 真机 M0 F14 |
| `duo-02-nowplaying-auto-inner.png` | iPhone Duo，内屏横持 | `nowPlaying`（不指定形态，自动判定） | 可用宽度约 867 ≥ 700 → wide（classic；`nowPlaying:classic:wide` 截出来相同）。“排版贴边”修复后：顶栏避开左上屏幕圆角（`containerCornerInsets`），不再顶着屏幕上沿；队列标题、分区标题和各行左右各内缩 16 pt（主题 spacing），进度条与播放控件和队列行左右对齐，不再贴卡片边 |
| `duo-03-nowplaying-vinyl-wide-inner.png` | iPhone Duo，内屏横持 | `nowPlaying:vinyl:wide` | 同上：左栏唱片完整、不贴边；右栏控件与队列行同一内边距 |

## 遗留问题

1. **Duo 内屏只验证了横持**：命令行无法把模拟器切到展开状态，用户在 Simulator 窗口里手动展开后截了横持的 `duo-01`–`duo-03`。`-MMInterfaceOrientation portrait` 在内屏上不生效（和 iPad 一样，系统忽略强制方向），竖持（约 626 pt，现在按可用宽度走 compact）只有单测覆盖，要在 Simulator 里手动旋转后再截；`nowPlaying:vinyl:halfFold` 也还没在内屏上截。内屏横持时调试叠加层显示右上有 1 个 occlusion 区域，但常驻栏顶部没有因为它下移，推断截图时它没有激活，occlusion 避让（`ScreenEdgeAvoidance`）目前只有单测覆盖。注意模拟器每次启动后各屏的 UUID 都会变，截图前先用 `xcrun simctl io <UDID> enumerate` 查 `Display class: 0` 的两个端口（2007×2853 是内屏，1398×2034 是外屏）。
2. **深色模式下底部玻璃栏的可读性（V1c 已处理；UI5 已删除“今日主题推荐”区块）**：原因是“今日主题推荐”卡片整张按被推荐主题（纸本）的浅色配色绘制，滚到迷你播放条和标签栏下面时，玻璃里的白字几乎看不清。现在卡片用当前 App 主题的配色（`.themedCard()`），推荐主题的配色只在卡片里的色样（`ThemeSwatchView`）中展示；重截的 `iphone-11-home-dark.png` 确认可读。首页滚动内容底部留 24 pt（标签栏、迷你播放条本身已计入安全区），滚到底时最后一张卡不会被遮住（命令行无法滚动，这一点没有截图验证）。
3. **Duo 外屏的竖向标签栏（V1c 已处理，待真机复核）**：系统在外屏把 `.sidebarAdaptable` 的标签栏放在右侧竖排。安全区已经包含竖条（货架列宽按它算），但横向 ScrollView 会沿滚动方向铺进安全区，所以货架原来会从竖条下面穿过。现在 iOS 27.1+ 读 `toolbarVerticalEdge`，有竖向工具栏时把货架裁在安全区内（`HomeView` 的 `VerticalToolbarShelfClip`），重截的 `duo-01-main-outer.png` 确认生效。滑到底的效果、真机和展开态见 `docs/M0-device-verification.md` F11。
4. **Duo 内屏横持时常驻栏里看不到队列（Q2 已处理）**：原因是常驻栏（宽 300）里封面固定占高度的 30%，标题行单独一行，播放控件换成两行，音量和 AirPlay 又占两行，横持只有约 635 pt 高，内嵌队列被挤到底部、只露出卡片上沿。现在单列高度由纯函数 `DockedPanelSizing` 分配（曲目信息与控件区实测高度；先给队列留 38%、至少 240 pt，大封面不足 120 pt 时改为 56 pt 小图与曲目信息、“展开”并排；音量与 AirPlay 并成一行，规则见 `docs/dev/ARCHITECTURE.md` 常驻栏段）。重截的 `duo-01-main-inner.png` 里队列从约 18 pt 增加到约 265 pt。按行数算只完整露出当前曲目一行，“接下来”的第一行露出上沿（队列自带的标题行和分区标题较高），可以滚动；要再多露几行需要压缩播放控制（例如随机 / 循环与音量并成一行），这次没做。Q1a 已压缩：播放控制并成一行（只在常驻栏单列），内嵌队列标题行降到 32 pt、分区标题改成约 24 pt 的标签行（plain List 分区标题上方的系统留白每个约 25 pt），重截后队列约 320 pt、完整露出 3 行。真机复核见 `docs/M0-device-verification.md` F5。 UI3 又改为整栏一个 List 一起滚动、不再给队列预留高度（`DockedPanelSizing` 只算封面边长，见 ARCHITECTURE 常驻栏段），真机复核见 F14。
