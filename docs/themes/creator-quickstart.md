# 主题作者 10 分钟上手

本文带你从零做出一个能导入 MusicMate 的主题包（`.mtheme`）：复制模板 → 改 manifest → 准备图片 → 校验 → 打包 → 传到 iPhone → 导入预览 → 迭代。这里只讲最常用的部分，每个字段的完整规则见[主题制作规范 `ThemeSpec/README.md`](../../ThemeSpec/README.md)，两者有出入时以规范为准。

开始前请准备：

- 本仓库，以及 Python 3.9 及以上。建议装上 Pillow（`python3 -m pip install Pillow`），校验时会完整解码图片，更容易发现损坏的文件。
- 一部装了 MusicMate 1.0 及以上的 iPhone。导入主题是 Pro 功能。
- 以下命令都在仓库根目录执行。

> **主题包和预览图里不得放真实专辑封面**、歌手照片和任何商标（规范[第 11 节](../../ThemeSpec/README.md#11-版权与内容)）。封面位置一律用抽象色块或自绘图形占位。

## 第 1 步：复制模板（1 分钟）

```sh
# 推荐：从示例开始，改起来最快
cp -R ThemeSpec/examples/Noir MyTheme        # 深色、classic 布局
# cp -R ThemeSpec/examples/Vinyl MyTheme     # 浅深自动、vinyl 布局

# 或者：从写全所有可选字段的模板开始
mkdir -p MyTheme/assets && cp ThemeSpec/templates/manifest.template.json MyTheme/manifest.json
```

主题源目录里只能有两类文件：

```
MyTheme/
├── manifest.json      主题描述文件（必须）
└── assets/            只放图片：PNG / JPEG / WebP / HEIC
    ├── background.webp
    ├── texture.png
    ├── decoration.png
    ├── vinyl.png      只有 vinyl 布局用得到
    └── preview.webp
```

- README、`.txt`、`.psd`、字体文件、直接放在根目录的图片，都会导致拒绝导入（`disallowedFile`）。草稿和源文件请放到别的目录。
- 模板写全了所有可选字段，布局默认为 vinyl，五个图片槽位都引用了图片。用不到的槽位请从 manifest 里整个删掉，留下的槽位都要在 `assets/` 里放上对应的图片，否则会报 `assetMissing`。

## 第 2 步：改 manifest.json（3 分钟）

### 基本信息

| 字段 | 怎么写 | 例子 |
| --- | --- | --- |
| `id` | 反向域名，全小写，至少三段，≤ 100 字符；第一段只用 `a-z`、`0-9`，后面各段还可以用 `-`。不能以 `app.musicmate.` 开头，这个前缀留给内置主题（`reservedId`） | `com.yourname.theme.midnight` |
| `name` | 1–40 字符，显示在主题中心的卡片上 | `午夜蓝调` |
| `version` | 三段数字，每发一版就提高 | `1.0.0`（写成 `1.0` 会报 `manifestInvalid`） |
| `author`、`description` | 可选，分别 ≤ 60、≤ 200 字符；**不能含网址**，作者主页也不行（`embeddedURL`） | |
| `minAppVersion` | 可选，主题要求的最低 App 版本，没有特殊需要就写 `1.0.0` 或删掉 | `1.0.0` |

- 复制示例后**一定要改 id**。App 靠 id 判断是不是同一个主题，id 相同会被当成同一个主题的另一个版本。id 一旦发布就不要再改。
- 不要在 manifest 里写 `$schema`，它的值是网址，会导致拒绝导入。想在编辑器里获得补全，按规范 [13.5](../../ThemeSpec/README.md#135-json-schema) 在编辑器设置里关联 Schema。
- 必须是标准 JSON：不能有注释和尾逗号；不用的可选字段整个删掉，不要写 `null`。

### appearance：浅色、深色还是自动

| 取值 | 含义 | 颜色怎么写 |
| --- | --- | --- |
| `auto`（默认） | 随系统切换浅色、深色 | `tokens` 写浅色，`darkTokens` 写深色 |
| `light` | 只有浅色 | 只写 `tokens` |
| `dark` | 只有深色 | 只写 `tokens`（按深色来配） |

- 用户在 App 里选了“强制浅色 / 强制深色”，而你的主题没有这个模式时（例如 dark 主题被强制成浅色），App 会整套改用默认主题的颜色，并且不显示背景图和纹理。这是预期行为，不需要专门适配。装饰图和唱片图这时仍然显示，所以要让它们在默认主题的白底和黑底上都能看清。详见规范[第 6 节](../../ThemeSpec/README.md#6-外观模式解析)。
- auto 主题省略 darkTokens 时，深色模式沿用浅色的颜色。

### tokens：关键颜色与对比度

必填 5 个颜色：`background`（页面底色）、`surface`（卡片、列表、迷你播放条）、`textPrimary`（正文与标题）、`textSecondary`（副标题、时间）、`accent`（按钮、选中态）。可选 5 个：`surfaceSecondary`、`progress`（进度条）、`separator`、`danger`、`onAccent`（accent 色块上的文字和图标）。

- 格式是 `#RRGGBB` 或 `#RRGGBBAA`（透明度写在最后）。`#FFF` 简写、`rgb()`、颜色名称都不行。
- **建议 10 个颜色全写**，auto 主题的 darkTokens 也全写。省略的可选颜色会用默认主题的值，可能和你的配色不搭。
- 键名区分大小写：写成 `TextPrimary` 等于没写 `textPrimary`。

App 导入时会按 WCAG 2.x 检查对比度。**不达标不会拒绝导入，但 App 会把颜色换掉**，你的设计也就变了：

| 前景 | 对哪个背景 | 最低对比度 |
| --- | --- | --- |
| `textPrimary` | `background`、`surface` | 4.5:1 |
| `onAccent` | `accent` | 4.5:1 |
| `textSecondary` | `background`、`surface` | 3.0:1 |
| `accent`、`progress`、`danger` | `background` | 3.0:1 |

- 目标是校验报告里一条 `contrastFallback` 都没有。报告显示 4.50 的颜色对，实际可能是 4.497，仍然不达标，请留一点余量。
- accent 最难配：既要对 background ≥ 3:1，又要 onAccent 对它 ≥ 4.5:1。浅色背景上用深一些的 accent，深色背景上用亮一些的，并且明确写出 onAccent。在 darkTokens 里改了 accent，也要一起写 onAccent。
- 经验值：纯白底上的灰字要 `#767676` 或更深才到 4.5:1；纯黑底上要 `#757575` 或更亮。
- 背景图不参与对比度计算，因为校验器看不到图片内容。请让背景图的整体明暗接近 background。
- 完整规则与回退顺序见规范[第 5 节](../../ThemeSpec/README.md#5-颜色与可读性)。

字体、圆角、间距等 Token（`fontDesign`、`cornerRadius`、`spacing`、`artworkScale`、`miniPlayerStyle` 等）浅深两种模式共用，取值范围见规范 4.3，越界的值会被钳制到范围内并出警告。

### layoutId：正在播放页用哪个布局

- `classic`（默认）：经典布局。
- `vinyl`：唱片机风格，会显示 `assets.vinylDisc` 唱片图。
- layoutId 只影响“正在播放”页，其他页面只受 Token 影响。写了未知值会按 classic 显示，并出 `unknownLayoutId` 警告；非 vinyl 布局写了 vinylDisc 会出 `assetUnusedByLayout` 警告，请删掉。
- 两个布局模板在 App 1.0 里还在开发中，具体样子以最终实现为准。主题能改的只有颜色、字体、形状和图片，控件的位置和交互由 App 决定。

可选的 `suggestedAppIconId`（`default` / `noir` / `vinyl` / `neon`）只在用户打开了“图标跟随主题”时才生效。主题包里的图片不能变成 App 图标。

## 第 3 步：准备图片（4 分钟）

| 槽位 | 建议尺寸 | 建议格式 | 要点 |
| --- | --- | --- | --- |
| `background` | 2048×2048 正方形 | WebP（有损，质量 80 左右） | cover 方式铺满屏幕，用 `focus` 指定裁切中心（见下文） |
| `texture` | 256×256 到 512×512，四边无缝 | PNG（灰度加透明） | 按 @2x 平铺，512 像素的纹理每块占 256 pt；opacity 建议 0.1–0.2 |
| `decoration` | 长边不超过 2048 | 带透明通道的 PNG 或 WebP | 四周留足透明边距；位置由布局模板决定 |
| `vinylDisc` | 1024×1024 正方形 | 带透明通道的 PNG | 圆心在图片中心，圆外透明 |
| `preview` | 640×1386 | WebP 或 JPEG | 主题中心卡片的缩略图 |

通用要求：

- 格式：PNG、JPEG、WebP、HEIC，按文件头识别。GIF、SVG、AVIF、PSD 等格式改了扩展名也会被拒绝。
- 尺寸：每张图的宽、高都不能超过 4096 像素（`assetTooLarge`）。
- 体积：单张控制在几百 KB 以内，整包建议不超过 2 MB（上限 20 MB）。参考：示例 Noir 打包后约 156 KB，Vinyl 约 711 KB。
- 用 sRGB，只用静态图。图片里不要放文字、二维码和网址，界面文字由 App 绘制。
- 文件名只用小写字母、数字、`-` 和 `_`。manifest 里的路径写成 `assets/xxx.webp`，大小写要和实际文件完全一致。

### 背景图的 focus 怎么定

背景图按 cover 方式铺满屏幕：等比缩放到刚好盖住整个屏幕，多出的部分裁掉。`focus: [x, y]` 是裁切中心，坐标以图片宽、高为 1，`[0, 0]` 是左上角，`[1, 1]` 是右下角，默认 `[0.5, 0.5]`。

MusicMate 要适配的屏幕比例差别很大：普通 iPhone 竖屏约 1:2.17（横屏 2.17:1），iPhone Duo 内屏约 1:1.4（横向 1.4:1）。用正方形背景图时，各屏幕能看到的范围如下（`fx`、`fy` 是 focus 的两个值；靠近图片边缘时，范围会被夹在边上）：

| 屏幕 | 能看到的部分 |
| --- | --- |
| iPhone 竖屏 1:2.17 | 全部高度；宽度只有 46%，x 在 `fx ± 0.23` |
| iPhone 横屏 2.17:1 | 全部宽度；高度只有 46%，y 在 `fy ± 0.23` |
| Duo 内屏竖向 1:1.4 | 全部高度；宽度 71%，x 在 `fx ± 0.36` |
| Duo 内屏横向 1.4:1 | 全部宽度；高度 71%，y 在 `fy ± 0.36` |

所以：

1. **主体放进安全区**。以 focus 为中心、边长约为图片边长 0.46 的正方形在所有屏幕上都看得到，2048 的图上约 940×940 像素。人物、图形的视觉重心放在这里。
2. **focus 定在主体中心**。想让主体略微偏上、给下方的控件留出空间，可以像示例那样把 y 设成 0.4 左右：Noir 是 `[0.5, 0.4]`，Vinyl 是 `[0.5, 0.42]`。
3. **安全区外放可有可无的延伸内容**，例如渐变、纹理、远景。Duo 和横屏会多露出一些，iPhone 竖屏只能看到中间一条。
4. **不要只为 iPhone 竖屏画竖长图**。1290×2796 的竖图在 iPhone 横屏上只露出约 21% 的高度，安全区会变成一条细带。
5. **以校验报告为准**。`validate_theme.py` 报告的 [背景图裁切] 一节会按你的 focus 算出四种屏幕的可见范围和主体安全区，直接对照即可。原理见规范 [7.3](../../ThemeSpec/README.md#73-背景图的-focus-与主体安全区)。

背景上会叠加文字和控件，主体区域要避开高对比度的细碎细节；太抢眼时调低 `opacity`，让 background 颜色透出来。auto 主题的背景图在浅色、深色两种模式下都会显示，建议做成明暗中性的半透明叠加层，例如 Vinyl 的背景图不透明度最高只有约 40%。

### 其他图片

- **texture**：做成四边无缝衔接的小图。长边超过 1024 像素的纹理会先被缩小再平铺，做得更大没有好处。
- **decoration**：在内容区里一个最多占宽 50%、高 35% 的框内等比显示，贴向布局模板指定的方位，不能点击。正在播放页的布局模板还在开发中，App 1.0 目前没有页面显示装饰图（以最终实现为准）。
- **vinylDisc**：必须是正方形，宽高相差超过 2% 会出 `vinylDiscNotSquare` 警告。当前歌曲的封面会裁成圆形，盖在唱片中心约直径 40% 的区域，不要在那里放重要图案。唱片计划在播放时旋转，系统打开“减弱动态效果”时不转（1.0 开发中，以最终实现为准）。
- **preview**：画一张示意“正在播放”界面的图，封面位置用抽象色块，歌名、歌手名用横条占位。不要截取正在播放真实歌曲的界面，截图里会带上真实封面。目前主题中心的卡片缩略图是 4:3 的横向区域，preview 按 cover 方式居中裁切，640×1386 的竖图只露出中间约 35% 高的一条，最能代表主题的内容请放在画面中部（以最终实现为准）。不提供 preview 时，App 会用主题的颜色实时画一个迷你“正在播放”示意图。

## 第 4 步：校验（1 分钟）

```sh
python3 tools/validate_theme.py MyTheme
```

- 退出码：`0` 通过（可能有警告）；`1` 有错误，App 会拒绝导入；`2` 用法错误或文件读不了。
- 报告分为 [包结构]、[资源]、[可读性]、[外观模式解析]、[背景图裁切] 几节，最后是错误、警告、提示和结论。
- **错误必须清零**。警告不影响导入，但请逐条看一遍，尤其是 `contrastFallback`：它意味着这个颜色会被换掉。
- 想按其他 App 版本检查，加 `--app-version 1.2.0`；需要机器可读的结果，加 `--json`。
- 错误码怎么改见本文附录 C。

## 第 5 步：打包

```sh
python3 tools/package_theme.py MyTheme -o MyTheme.mtheme
```

- 打包前会先跑同一套校验，有错误就不生成文件。不写 `-o` 时，输出到 `ThemeSpec/dist/MyTheme.mtheme`。
- 会自动排除 `.DS_Store`、`__MACOSX/` 和 `._*` 文件，同样的输入得到同样的文件，最后打印包大小和 SHA-256。
- 在 Finder 里直接压缩文件夹也能导入（多出的系统文件会被忽略），但用这个工具打包更干净，而且一定先过校验。

## 第 6 步：传到 iPhone

任选一种：

- **隔空投送**：在 Mac 上把 `MyTheme.mtheme` 隔空投送到 iPhone，收到后选择用 MusicMate 打开。
- **“文件”App**：把 `.mtheme` 存进 iCloud 云盘等位置，在 iPhone 的“文件”App 里点按它，系统会用 MusicMate 打开。
- **在 App 里选文件**：MusicMate → 设置 > 外观 > 主题 →“已导入主题”下的“导入主题包”，在文件选择器里选中它。

## 第 7 步：在 MusicMate 里导入、预览

1. 打开主题包后会弹出“导入主题”面板，先显示“正在检查……”。导入全程离线。没有解锁 Pro 时会先显示购买页，解锁后自动继续。
2. 检查通过后，面板显示缩略图、名称、作者、版本，以及“注意事项”（警告、对比度回退），可以和校验工具的报告对照着看。检查没通过时，面板会给出中文原因和错误码，当前使用的主题不受影响。
3. 点“安装”。装好后面板会问“要立即使用这个主题吗？”，点“立即应用”就能看到效果。
4. 以后在主题页（设置 > 外观 > 主题）里点按主题卡片，可以打开预览：里面有模拟的播放界面、可读性提示（外观回退、对比度回退），以及应用、重命名、删除等操作。

检查效果时建议：

- 在主题页的“外观模式”里切换“跟随系统 / 浅色 / 深色”。auto 主题两种模式都要看；light、dark 主题被强制成另一种模式时会改用默认配色，这是预期行为。
- 在资料库、搜索、迷你播放条、正在播放页之间走一遍，竖屏、横屏都看一下；有 Duo 的话，展开和半折叠都试试。
- 重点看文字叠在背景图上是否清楚，校验器检查不到这一点。

## 第 8 步：迭代修改

改 manifest 或图片 → 校验 → 打包 → 再导入。

- 再次导入同一个 id 的主题时，导入面板会提示已经装过这个主题，并给出两个选项：
  - **替换**：用新包覆盖旧的，id 不变，仍是同一个主题；
  - **另存为副本**：改用新的 id（在原 id 后加 `-copy`），名称后加“（副本）”，适合把两个版本放在一起比较。
- 版本号相同也能替换，但建议每次都提高 `version`（例如 `1.0.0` → `1.0.1`），在面板里一眼就能分清新旧。
- 不要靠改 id 来“刷新”主题，那样会多出一个新主题。

## 附录 A：以两个示例为参照

| | Noir | Vinyl |
| --- | --- | --- |
| appearance | `dark`：只有深色，只写 `tokens` | `auto`：`tokens` 写浅色，`darkTokens` 写深色 |
| layoutId | `classic` | `vinyl`，带唱片图 `assets/vinyl.png` |
| 配色 | 墨黑底 `#0E1016`，香槟金强调色 `#C7A56C`，onAccent `#14110B` | 浅色：奶油纸色 `#F3EADB` + 陶土红 `#A8432A`；深色：暖棕夜色 `#15100C` + `#E2875F` |
| 字体与形状 | serif，圆角 18，阴影较重 | rounded，圆角 22，1 pt 边框，迷你播放条贴底 |
| 背景图 | focus `[0.5, 0.4]`，opacity 0.9 | focus `[0.5, 0.42]`，半透明叠加层，浅深两种 background 都能透出来 |
| 纹理 | 胶片颗粒，opacity 0.12 | 纸纹，opacity 0.18 |
| 动画 | `subtle` | `lively` |
| dynamicArtworkColors | `false` | `true`（目前的 App 还没有按封面取色，暂不影响显示） |
| 建议图标 | `noir` | `vinyl` |
| 包大小 | 约 156 KB | 约 711 KB |

- **做单一模式（只有深色或只有浅色）的主题**：参照 Noir，只写 `tokens`。
- **做浅深自动的主题**：参照 Vinyl。它的 darkTokens 写全了 10 个颜色；深色模式换成了更亮的 accent，同时写了对应的 onAccent。
- **做唱片布局**：参照 Vinyl 的 `layoutId` 和 `vinylDisc`。
- 两个示例的图片都由 `tools/gen_example_assets.py` 用程序生成（需要 Pillow），可以参考它怎么画渐变背景、无缝纹理、唱片和 preview。

## 附录 B：发布前自查清单

- [ ] `id` 是你自己的反向域名：不是 `com.example.*`，不以 `app.musicmate.` 开头；发布后不再改。
- [ ] `version` 已经提高；用到新版本 App 才有的字段、布局或图标时，写了 `minAppVersion`。
- [ ] `validate_theme.py` 报告 0 个错误；警告逐条看过；每个声明的模式都没有 `contrastFallback` 和 `contrastUnresolved`。
- [ ] auto 主题的 darkTokens 写全了颜色；改过 accent 的模式都写了 onAccent。
- [ ] **没有真实专辑封面**、单曲封面、歌手照片或演出照片，preview 里也没有。
- [ ] **没有商标和标识**：Apple、Apple Music、唱片公司、流媒体服务的名称与标志都不出现；主题名称和描述不用“Apple Music”字样。
- [ ] 图片都是自己做的，或者明确获得了允许修改和再分发的授权。
- [ ] manifest 里没有网址（包括作者主页和 `$schema`）；图片里没有文字、二维码和网址。
- [ ] 包里只有 `manifest.json` 和 `assets/` 下的图片，没有脚本、可执行文件、README、`.psd`、字体和隐藏文件；用 `package_theme.py` 打包。
- [ ] 每张图都不超过 4096×4096；单张几百 KB 以内，整包 2 MB 左右（上限 20 MB）。
- [ ] 没有多余的图片（`assetUnused`）；非 vinyl 布局没有 vinylDisc。
- [ ] 背景图的主体在 [背景图裁切] 报告的安全区内。
- [ ] 在 iPhone 上看过浅色、深色（按主题声明的模式）、竖屏和横屏的效果。

## 附录 C：常见校验错误怎么改

| 报告里的码 | 常见原因 | 改法 |
| --- | --- | --- |
| `manifestInvalid` | id 有大写字母或不足三段；version 写成 `"1.0"`；name 超过 40 字；JSON 里有注释或尾逗号；可选字段写了 `null`（例如 `"assets": null`）；资源槽位类型写错 | 按报告指出的字段修改；不用的字段整个删掉 |
| `reservedId` | id 以 `app.musicmate.` 开头 | 换成自己的反向域名，例如 `com.yourname.theme.xxx` |
| `missingRequiredToken` | 少了必填颜色，或者键名大小写不对 | 补全 `background`、`surface`、`textPrimary`、`textSecondary`、`accent` |
| `invalidToken` | 必填颜色写成 `#FFF` 简写、漏了 `#`、写了颜色名称 | 改成 `#RRGGBB` 或 `#RRGGBBAA` |
| `assetMissing` | 路径拼错或大小写不一致；图片没放进 `assets/`；模板里用不到的槽位没删 | 对照实际文件名修改路径，或者删掉槽位 |
| `unsafePath` | 资源路径不在 `assets/` 下，或者写成绝对路径、含 `..` | 写成 `assets/xxx.webp` 的形式 |
| `disallowedFile` | 包里有 README、`.txt`、`.psd`、字体或 `._` 开头的文件；图片放在了根目录；图片其实是 GIF、SVG 等不支持的格式 | 删掉多余文件，图片移到 `assets/` 下，换成支持的格式 |
| `assetTooLarge` | 图片宽或高超过 4096 像素 | 缩小尺寸，背景图用 2048 即可 |
| `assetInvalidImage` | 图片内容损坏 | 用图片工具重新导出 |
| `embeddedURL` | 描述、作者等字段里有网址，或者写了 `$schema` | 删掉网址和 `$schema` |
| `appVersionTooLow` | `minAppVersion` 高于用户的 App 版本 | 降低或删掉 `minAppVersion` |
| `archiveTooLarge`、`expandedTooLarge`、`zipBomb` | 图片太大，或者有大面积纯色的大 PNG | 改用 WebP、缩小尺寸、删掉没用到的图片，再用 `package_theme.py` 重新打包 |

常见警告：`contrastFallback`（按第 2 步调整颜色）、`unknownLayoutId`（改成 `classic` 或 `vinyl`）、`assetUnused`（删掉没被引用的图片）、`assetUnusedByLayout`（非 vinyl 布局删掉 vinylDisc）、`darkTokensIgnored`（改成 `auto` 或删掉 darkTokens）、`valueClamped`（把数值改到范围内）、`unknownField`（检查拼写）。

完整列表见规范的[第 14 节 错误码对照表](../../ThemeSpec/README.md#14-错误码对照表)和[第 15 节 警告码对照表](../../ThemeSpec/README.md#15-警告码对照表)。每个错误码在 `ThemeSpec/fixtures/` 里都有对应的示例包，可以拿来对照。
