# 1.1 验收截图（V11a 最终验收，2026-11-13）

生成方式：Debug 构建（`DERIVED_DATA=/tmp/mm-dd-r4a scripts/build.sh Debug`），
`xcrun simctl install <UDID> /tmp/mm-dd-r4a/Build/Products/Debug-iphonesimulator/MusicMate.app`，
`xcrun simctl launch --terminate-running-process <UDID> <bundleId> -MMDemoScreen <值>`，
等 8 秒后 `xcrun simctl io <UDID> screenshot`，再用 `sips -Z 1000` 缩小。`-MMDemoScreen` 各值的含义见根目录 README 的“启动参数”一节。

| 文件 | 设备 | 界面（`-MMDemoScreen`） | 观察 |
| --- | --- | --- | --- |
| `iphone-01-smartrules.png` | iPhone 18 Pro（iOS 27.2） | `smartRules` | 资料库 > 智能歌单。假数据里没有已存的规则，截到的是空状态：魔杖图标、“还没有智能歌单”、示例说明、“新建规则”按钮，右上角有“+”；标签栏停在“资料库”。文字居中，没有截断 |
| `iphone-02-smartrule-editor.png` | iPhone 18 Pro | `smartRuleEditor` | “新建规则”面板：名称“久未听的常听歌”；条件 1“最近播放 · 最近 N 天未播放 · 90 天”，条件 2“播放次数 > 5 次”，每个条件都有步进器和删除按钮；下面是“添加条件”、“且”关系说明和“提示”分组（“未知”不当作“从未播放”）。表单可以滚动，“提示”分组在屏幕底部被裁掉，即时预览在首屏以下，没截到 |
| `iphone-03-library-select.png` | iPhone 18 Pro | `librarySelect` | 歌曲列表处于选择模式：前 3 首打勾，右上角“全选 / 完成”；底部浮动操作栏显示“已选 3 首”，以及播放下一首 / 稍后播放 / 加入歌单…；长标题截断成“Crystal Signals (A…”，符合预期。第 5 行滚到了操作栏后面（是否能完整滚出来，需要手动滚动确认） |
| `iphone-04-add-to-playlist.png` | iPhone 18 Pro | `addToPlaylist` | “加入歌单”面板：“将把所选的 3 首歌加入歌单。”；“新建歌单”分组有名称输入框，名称为空时“新建歌单并加入”置灰，下方提示“名称最多 40 个字。”；“加入已有歌单”是空状态“还没有由 MusicMate 创建的歌单。”，并说明智能歌单同步的歌单不在列表里。没有可选歌单，所以下半屏是空白 |
| `iphone-05-duplicates.png` | iPhone 18 Pro | `duplicates` | 重截。第一次等 8 秒截到的整屏发白，页面还停在“尚未读取资料库”：当时后台在跑 Beta / Release 构建，模拟器比较慢。等 14 秒后正常：摘要“找到 3 组可能重复的歌曲（共 6 首）”，“资料库读取于 16:57，共 300 首。”和刷新按钮；“同一录音（2 组）”带 ISRC 说明，两组各两首，行右侧的时长 / 播放次数 / 加入日期都能读；“可能重复（1 组）”在标签栏后面；右上角“选择” |
| `iphone-06-listening-log.png` | iPhone 18 Pro | `listeningLog` | 设置 > 收听日志：“记录收听日志”开关和“默认关闭……”说明；“关于收听日志”分组的四条说明（记录哪些内容 / 只保存在本机 / 用途 / 保留期限）都没有截断。截图里开关是开的、也没有邀请卡，两者都取决于模拟器上之前运行留下的本机偏好。（V11a 后改了分组顺序并重截）“已保存的记录”分组（共 N 条 / 查看记录 / 清除全部收听记录）排在说明分组前面，首屏可见 |
| `iphone-07-listening-log-list.png` | iPhone 18 Pro | `listeningLogList` | “收听记录”按天分组：“今天”4 条，“11月11日 周三”若干条（示例数据里没有 11 月 12 日的记录）。每行显示歌名、“歌手 · 听了 N 分 N 秒”，右侧是时间和结束方式标签（“播完”用强调色，“跳过”为灰色）；歌名都解析出来了。最后一行在标签栏后面 |

## 遗留问题

1. **“查看记录”入口在首屏以下（已处理）**：`ListeningLogSettingsView` 的分组顺序改为 开关 → 记录（`recordsSection`）→ 说明（`factsSection`），`iphone-06` 已重截。
2. **有些状态命令行截不到**：`-MMDemoScreen` 只能打开页面，不能滚动，所以规则编辑器的即时预览（命中 / 未知 / 不匹配）、选择模式下最后一行与操作栏的关系、重复歌曲的“可能重复”分组都没截到，要在 Simulator 里手动滚动检查。
3. **智能歌单列表只截到空状态**：`smartRules` 的假数据里没有已存的规则，所以有规则时的列表（含同步状态）没有截图。如果需要，可以让演示钩子预置一条示例规则。
