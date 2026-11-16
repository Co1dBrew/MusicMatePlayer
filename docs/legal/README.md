# 隐私政策页与技术支持页（上架用）

`site/` 下是 App Store 上架要用的三个静态页面：中英双语（同页上下两部分，页首可跳转），纯 HTML 加内联 CSS，手机上可读，跟随系统深色模式。页面不加载任何外部字体、脚本或统计代码；每页还有一条 `Content-Security-Policy` 元标签，挡住所有外部资源，以后即使有人加了统计代码也不会运行。

| 文件 | 内容 | 填到哪里 |
| --- | --- | --- |
| `site/privacy.html` | 隐私政策 | App Store Connect 的“隐私政策网址”；`PRIVACY_POLICY_URL`（App 内入口） |
| `site/support.html` | 技术支持：App 简介、常见问题、联系方式 | App Store Connect 的“技术支持网址”；`SUPPORT_URL` |
| `site/index.html` | 首页，链接到上面两页 | 可选：App Store Connect 的“营销网址” |

## 为什么上架需要

- App Store Connect 里的“隐私政策网址”（App 隐私页面）和“技术支持网址”（每个版本的商店信息）都是必填项，不填无法提交审核。
- 审核指南 5.1.1(i)：隐私政策要同时出现在 App Store Connect 的元数据里，以及 App 内容易找到的位置。App 内入口读取 `PRIVACY_POLICY_URL`，见下文“托管之后要填的地方”。
- 审核员会实际打开这两个网址，所以它们必须公开、无需登录、使用 HTTPS 并长期有效，内容还要与 App 的实际行为一致。

## 内容依据与需要你确认的承诺

隐私政策与下面几处逐条对应。改其中任何一处，都要同步其余几处，并更新生效日期：

- App 内“设置 > 关于 > 隐私说明”：`MusicMate/Features/Settings/PrivacyStatementView.swift`
- 隐私清单：`MusicMate/Resources/PrivacyInfo.xcprivacy`（不追踪、不收集数据）
- 诊断信息的白名单字段：`MusicMate/Features/Settings/DiagnosticsReport.swift`（政策第 6 节逐项列出了导出内容）
- 支持页的问答与 App 内“使用帮助”保持一致：`MusicMate/Features/Settings/HelpView.swift`

以下几段 App 内说明里没有，是以开发者身份做出的承诺或声明，发布前请确认愿意这样写：

- 隐私政策第 8 节“你主动发给我们的信息”：用户发来的邮件、诊断日志和主题包只用于回复和排查问题，用户要求时可以删除。
- 隐私政策第 11 节“关于本网站”：托管服务商可能记录访问日志（如 IP 地址）。
- 三个页面页脚的商标声明，以及“与 Apple Inc. 没有关联”。

1.3 新增，发布前也请确认（App 内隐私说明里有相近的意思，但网页写得更具体，属于对外承诺）：

- 猜你喜欢与每日推荐的曲库查询（隐私政策“简要说明”、第 2 节、第 7 节“‘猜你喜欢’与‘每日推荐’”，支持页“猜你喜欢”一问，App 内隐私说明“推荐与通知”）：写的是“把你偏好的艺人名、相似艺人、最近的搜索词和识曲识别出的艺人作为查询，经 MusicKit 发给 Apple，与你自己搜索一样，不经过我们的服务器；查询中只有艺人名和搜索词，收听日志、搜索记录和识曲记录本身不离开设备”；猜你喜欢连续播放时（订阅 Apple Music 才查曲库）另外用这次播放过的歌的艺人名和偏好的流派名作查询，本次跳过 / 听完只在本机调整挑歌，不上传。实现若改变查询内容（例如发出歌名、整条记录或收听时间），或请求不再只发给 Apple，这几处与“未收集数据”的结论都要重新核对。
- “本 App 不发送任何通知，也不申请通知权限”（简要说明、第 7 节、支持页）：以后加通知功能，要先改这几处。
- 搜索记录、识曲记录和每日推荐缓存“不会进入 iCloud 或电脑备份”，以及“清除收听日志、搜索记录或识曲记录时一并删除由它们生成的每日推荐”（第 7 节、支持页“查看与清除记录”一问）：它们和偏好一样存在 JSONFileStore 目录，但每次写入后都把这三个文件标记为排除备份（`JSONFileStore.save(_:forKey:excludedFromBackup:)`，其他键不受影响），与收听日志一致；三个清除动作成功后都会删除 `dailyRecommendations`。改了存储位置或清除逻辑，这几句要重新核对。
- 上限与缓存的说法（搜索记录最多 200 条 / 180 天、识曲记录最多 200 条 / 365 天，每日推荐只缓存最近两天的结果，支持页写的“约 30 首”和“约四成来自资料库”）：以实际构建为准，常量改了要同步。

页面里的英文菜单名（如 Settings > Help > Diagnostics、Export Diagnostic Log、Restore Purchases、Subscription Required，以及 1.3 的 You Might Like、Daily Picks、Continue Playing、Record Search & Recognition History、Clear Search History、Clear Recognition History、Recent Searches、Turn On Personalized Recommendations、Turn On、Not Now，以及 1.3 第三轮的 Settings > Appearance > Themes）是从中文界面翻译过来的；App 加英文界面后，要改成与实际界面一致。

## 需要替换的占位符

| 占位符 | 填什么 | 说明 |
| --- | --- | --- |
| `{{APP_NAME}}` | 正式 App 名 | 暂定 MusicMate，等 PRD D5 定案；与 App Store 上的名称一致，不得含“Apple Music” |
| `{{DEVELOPER_NAME}}` | 开发者名称 | 与 App Store 商店页显示的开发者（卖家）名称一致：个人账号填开发者账号上的本人姓名，组织账号填公司名称 |
| `{{CONTACT_EMAIL}}` | 支持与隐私问题的联系邮箱 | 会公开在网页上（也在 `mailto:` 链接里）。建议用单独的邮箱或别名，不要用私人主邮箱 |
| `{{EFFECTIVE_DATE}}` | 隐私政策生效日期 | 中英文共用这一个占位符，建议写成 `2026-12-01` 这样的 ISO 格式 |

在仓库根目录执行下面的命令（macOS 自带的 sed）：先把尖括号部分换成实际值，值里有 `&` 或 `|` 时前面加 `\`。也可以用编辑器在 `site` 文件夹里全局查找替换。

```sh
cd site
sed -i '' \
  -e 's|{{APP_NAME}}|<App 名>|g' \
  -e 's|{{DEVELOPER_NAME}}|<开发者名称>|g' \
  -e 's|{{CONTACT_EMAIL}}|<联系邮箱>|g' \
  -e 's|{{EFFECTIVE_DATE}}|<YYYY-MM-DD>|g' \
  *.html
grep -n '{{' *.html   # 没有输出才算替换完
```

替换完后，在浏览器里直接打开 `site/index.html` 检查一遍（浅色和深色模式各看一次），然后按下文托管。

## 免费托管

### 首选：GitHub Pages

1. 在 GitHub 新建一个**公开**仓库（例如 `musicmate-site`），只放替换好占位符的三个 HTML 文件，直接放在仓库根目录（不要带 `site/` 这一层）。App 源码仓库保持私有。
   - 在网页上操作就行：在新仓库页面点 “uploading an existing file”（或 Add file → Upload files），把三个文件拖进去，再点 Commit changes。
2. 进入仓库的 Settings → Pages → Build and deployment：Source 选 “Deploy from a branch”，Branch 选 `main`，文件夹选 `/ (root)`，然后点 Save。
3. 等一两分钟，Pages 设置页顶部会显示站点网址。三个页面的网址分别是：
   - 首页：`https://<用户名>.github.io/<仓库名>/`
   - 隐私政策：`https://<用户名>.github.io/<仓库名>/privacy.html`
   - 技术支持：`https://<用户名>.github.io/<仓库名>/support.html`

   `github.io` 网址默认强制使用 HTTPS。用手机和浏览器的无痕窗口各打开一次，确认不登录也能访问。
4. 为什么要单独建公开仓库：GitHub 免费账号只能给公开仓库开启 Pages；私有仓库开 Pages 需要付费账号（GitHub Pro、Team 或 Enterprise）。把这三个页面单独放进一个公开仓库，既免费，又不会公开 App 源码。
5. 注意事项：
   - 公开仓库的提交记录会显示提交者的邮箱。上传前在 GitHub 的 Settings → Emails 里勾选 “Keep my email addresses private”，这样网页上传产生的提交会使用 GitHub 提供的 noreply 地址。如果用命令行推送，要先把本地的 `git config user.email` 设成这个 noreply 地址。
   - 网址填进 App 和 App Store Connect 之后，不要再改仓库名或 GitHub 用户名，否则旧网址会失效（App 内的链接要发新版本才能改）。以后修改页面只需更新仓库里的文件，网址不变。
   - 想要更短的网址，可以把仓库命名为 `<用户名>.github.io`，网址就变成 `https://<用户名>.github.io/privacy.html`（每个账号只能有一个这样的仓库）。

### 备选

下面两种同样免费，不需要 Git 仓库，直接拖拽上传即可。控制台的按钮文字可能随改版变化，以当时的界面为准。

- **Cloudflare Pages**：注册并登录 Cloudflare → Workers & Pages → 创建（Create）→ Pages → 上传资产（Upload assets，即 Direct Upload）→ 填写项目名 → 把替换好的 `site` 文件夹拖进去 → 部署。网址是 `https://<项目名>.pages.dev/privacy.html`。不要开启 Cloudflare 的 Web Analytics：它会往页面里注入统计脚本，与隐私政策第 11 节不符（页面的 CSP 也会拦下这段脚本）。
- **Netlify Drop**：先注册并登录 Netlify，再打开 <https://app.netlify.com/drop>，把 `site` 文件夹拖进去，得到 `https://<站点名>.netlify.app/`。不登录就拖拽部署的站点只是临时的，不能用来填 App Store Connect。之后可以在站点设置（Site configuration）里改成好记的站点名。

## 托管之后要填的地方

1. **`Config/Shared.xcconfig`**：`PRIVACY_POLICY_URL` 和 `SUPPORT_URL` 两个配置项（默认留空），经 `Config/Info.plist` 的 `MMPrivacyPolicyURL` / `MMSupportURL` 在运行时读取（`AppLinks`，只认 http / https）。xcconfig 会把 `//` 当作注释的开头，所以网址里的 `//` 要写成 `/$()/`（`$()` 展开为空，最后得到的仍是 `https://`）：

   ```
   PRIVACY_POLICY_URL = https:/$()/<用户名>.github.io/<仓库名>/privacy.html
   SUPPORT_URL = https:/$()/<用户名>.github.io/<仓库名>/support.html
   ```

   接入后，在 App 里点开隐私政策和技术支持的链接，确认能打开，网址也正确。网址为空时，App 内“设置 > 关于 > 隐私说明”页尾写着“正式隐私政策的网址待提供”；填上 `PRIVACY_POLICY_URL` 后自动变成“查看完整隐私政策”链接，填上 `SUPPORT_URL` 后“设置 > 帮助”多出“支持网站”一行，不用改代码。
2. **App Store Connect**：
   - App 隐私（App Privacy）→ 隐私政策网址（Privacy Policy URL）：填 privacy.html 的网址。
   - 版本页的商店信息 → 技术支持网址（Support URL）：填 support.html 的网址。营销网址（Marketing URL）是可选项，可以填首页。
   - 商店页有多个语言时，每个语言都填同一个网址即可（页面本身是中英双语）。

## “App 隐私”问卷按“未收集数据”填写的依据

Apple 所说的“收集”，是指数据被传出设备，并且开发者或其第三方合作伙伴能在超出实时处理该请求所需的时间内访问这些数据。按这个定义，本 App 不收集任何数据：

| 数据 | 本 App 的处理 | 为什么不算收集 |
| --- | --- | --- |
| 资料库、播放信息 | MusicKit 在本机读取，只在本机处理 | 不离开设备；搜索、播放请求由系统直接发给 Apple Music，开发者接触不到 |
| 偏好、播放队列、Pro 解锁状态、已导入主题 | 只存在本机的 App 容器里 | 不离开设备 |
| 购买 | StoreKit 2，由 App Store 处理 | 付款信息只在 Apple 那里；App 只在本机核对 Pro 是否已解锁 |
| 诊断日志 | 用户主动点“导出”后才生成，交给系统分享面板 | App 自己不传输任何数据；发不发、怎么发、发给谁都由用户决定 |
| 收听日志（1.1 起） | 默认关闭，用户开启后只记录在本 App 内的播放（歌曲 ID 与 ISRC、开始时间、收听时长、结束方式）；只存在本机，不参与 iCloud / 电脑备份，保留最近 365 天、最多 5 万条，用户可随时清除（清除时一并删除每日推荐缓存） | 不离开设备：不上传、不同步，诊断日志也不含 |
| 推荐（1.2 起） | Apple Music 个性化推荐、相似艺人与电台经 MusicKit 向 Apple Music 请求；“根据本地规则”的推荐只读本机的收听日志与资料库，在设备上计算 | 请求由系统直接发给 Apple Music，开发者接触不到；本地推荐的数据与结果不离开设备 |
| 自然语言选曲的描述（1.2 起） | 由设备上的 Apple 端上模型（FoundationModels）处理；App 不保存、不写日志 | 不离开设备 |
| MusicMate 歌单、快速收藏（1.3 起） | 只存在本机的 App 容器里；“导入到 Apple Music…”由用户确认后经 MusicKit 写入用户自己的资料库 | 不离开设备；写入资料库的请求由系统直接发给 Apple Music |
| 听歌识曲的声音（1.3 起） | 用户点按后才用麦克风；ShazamKit 在设备上把声音转成识别特征，由系统交给 Apple 的 Shazam 服务匹配；App 不保存、不上传录音；识别出的歌只在用户开启“记录搜索与识曲记录”后记在本机（见下面“识曲记录”一行） | 开发者接触不到音频和识别请求（提审前按 Apple 当时的说明再核对一次） |
| 搜索记录（1.3 起） | 默认关闭；用户打开“记录搜索与识曲记录”（或在首次启动的“开启个性化推荐”里点“开启”）后，记录搜索词和从搜索结果打开 / 播放的内容（类型、名称、艺人、ID）；只存在本机的 `searchHistory.json`，最多 200 条、180 天，不进 AppLog 与诊断日志。清除：设置 > 收听日志与隐私 > 收听日志 的“清除搜索记录”，或搜索页“最近搜索”旁的“清除”，清除时一并删除每日推荐缓存；关闭开关只停止记录。与收听日志一样不参与 iCloud / 电脑备份（每次写入后标记排除） | 不离开设备：App 不上传、不同步，也不进设备备份 |
| 识曲记录（1.3 起） | 同一开关；记录识别出的歌（歌名、艺人、流派、曲库 ID），不含音频；只存在本机的 `recognitionHistory.json`，最多 200 条、365 天，不进 AppLog 与诊断日志。清除：同一页面的“清除识曲记录”，同样一并删除每日推荐缓存。不参与备份，同上 | 同上 |
| 猜你喜欢、每日推荐（1.3 起） | 在设备上计算，信号：收听日志（开启时）、收藏与 MusicMate 歌单、资料库播放次数与最近加入、搜索与识曲记录（开启时）；只在 App 内显示，不发通知、不申请通知权限 | 计算过程与结果不离开设备 |
| 猜你喜欢、每日推荐的曲库查询（1.3 起） | 每日推荐为从 Apple Music 曲库选歌（约六成），经 MusicKit 用偏好的艺人名、相似艺人、最近的搜索词、识曲识别出的艺人查询热门歌曲，并展开 Apple Music 个性化推荐里的专辑 / 歌单；没有记录时用排行榜；未订阅或离线时只用资料库并提示。猜你喜欢连续播放时，订阅了才在播放中分批查曲库：第一轮与每日推荐相同，之后另加这次播放过的歌的艺人名、偏好的流派名（作搜索词）与相似艺人外扩；确认未订阅时只用资料库 | 与用户自己搜索一样，请求由系统直接发给 Apple，开发者接触不到；查询只含艺人名、流派名与搜索词，不含收听日志、搜索记录、识曲记录本身 |
| 每日推荐缓存（1.3 起） | JSONFileStore 的 `dailyRecommendations` 键，只留最近两天生成的结果（歌曲 ID、歌名、艺人等），生成新一天时替换更早的那份；没有单独的清除入口：清除收听日志、搜索记录或识曲记录时一并删除（下次进入每日推荐重新生成），删除 App 时也一并删除。与搜索记录一样不参与备份 | 不离开设备 |
| 广告、统计、追踪 | 没有任何第三方 SDK，也没有自有服务器 | 没有数据流出 |

填写方法：App Store Connect → App 隐私 → 数据收集，问题“你或你的第三方合作伙伴是否从此 App 收集数据？”（Do you or your third-party partners collect data from this app?）选 **“否，我们不从此 App 收集数据”**，保存后发布。商店页会显示“未收集数据”（Data Not Collected）；App 不追踪，所以也不需要 ATT 弹窗。这与 `PrivacyInfo.xcprivacy` 一致（`NSPrivacyTracking` 为 false，`NSPrivacyCollectedDataTypes` 为空）。

出现以下任何一种变化，都要重新填写问卷，并同步修改隐私政策、App 内隐私说明和隐私清单：接入统计、崩溃收集或广告 SDK；App 自动上传诊断日志或 MetricKit 数据；有了自己的服务器或账户体系；收听日志会上传或同步到设备之外；搜索记录、识曲记录或每日推荐缓存会上传或同步到设备之外；猜你喜欢或每日推荐的查询发往 Apple 以外，或带上记录本身（整条收听、搜索或识曲记录）。完整前提见[合规核对清单](../compliance-checklist.md)的附录 A。

## 以后修改

- 改了政策内容，就更新页首的生效日期，再把文件同步到托管的仓库，或者重新上传。
- 政策第 7 节已按 1.1 收听日志的定案（PRD FR-REC-01）核对并改写：去掉了“（如该功能可用）”，写明记录内容、默认关闭、只存本机且不参与备份、保留最近 365 天 / 最多 5 万条、用途，以及关闭与清除方式；第 9 节“你的控制”补了关闭并清除收听日志一条。提审前再对照实际构建核一遍入口路径和开关、按钮名称。
- 政策这次有改动：发布 1.1 时替换 `{{EFFECTIVE_DATE}}` 要填新的生效日期，不要沿用 1.0 的日期。
- 1.2 政策有改动，发布时更新生效日期（不要沿用 1.1 的日期）：第 1 节的用途补了整理资料库、“为你推荐”和自然语言选曲；第 2 节补了自然语言选曲的描述只由设备上的 Apple 端上模型处理、不上传、App 不保存不记录，并写明 Apple Music 推荐（含相似艺人与电台）由 MusicKit 直接向 Apple Music 请求；第 7 节“在本机按规则生成推荐”已对照 1.2 实现核对，没有改。App 内隐私说明（`PrivacyStatementView.swift`）当时还没有自然语言选曲一条，现已补上。
- **1.3 政策有改动，发布 1.3 时替换 `{{EFFECTIVE_DATE}}` 要填新的生效日期（不要沿用 1.2 的日期）**：简要说明加了一条（记录默认关闭、个性化推荐在设备上计算、不发通知、每日推荐的曲库查询）；第 1 节的用途补了“猜你喜欢”“每日推荐”；第 2 节改了听歌识曲一条（删去“不保留识别历史”，改为识别出的歌只在开启“记录搜索与识曲记录”后记在本机），补了“猜你喜欢”与“每日推荐”一条，并把每日推荐的曲库查询列进经 MusicKit 发给 Apple 的请求；第 7 节改名为“收听日志与个性化推荐”，开头写了首次启动的“开启个性化推荐”邀请，收听日志一小节补了用于“猜你喜欢”“每日推荐”，并把“未开启时‘为你推荐’只显示 Apple Music 官方推荐”改成“不显示‘根据本地规则’的推荐”（1.3 起该页还有猜你喜欢 / 每日推荐的入口），新增“搜索与识曲记录”“‘猜你喜欢’与‘每日推荐’”两小节（含曲库查询、猜你喜欢连续播放时的分批查询（另用本次播放过的艺人名与偏好流派名）、缓存、不发通知；搜索与识曲记录、每日推荐缓存与收听日志一样不进入 iCloud 或电脑备份，清除记录时一并删除由它们生成的每日推荐）；第 9 节补了麦克风权限、“暂不开启”、关闭并清除搜索与识曲记录。支持页新增三问（听歌识曲与麦克风、猜你喜欢与每日推荐、查看与清除记录）。App 内隐私说明已有对应条目（收听日志、搜索与识曲记录、推荐与通知、听歌识曲与麦克风），`PrivacyInfo.xcprivacy` 不需要改（没有新的需声明理由 API，仍不追踪、不收集）。提审前对照实际构建核一遍开关与按钮名称、上限数字和“只缓存最近两天”的说法；支持页新增的三问已同步到 App 内“使用帮助”（`HelpView.swift`，改写为 App 内口吻），改其中一处时另一处一起改。
