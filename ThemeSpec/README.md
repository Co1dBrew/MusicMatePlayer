# MusicMate 主题制作规范（manifest v1）

适用于 MusicMate 1.0 及以上版本、`schemaVersion` 为 `1` 的主题包（`.mtheme`）。本文写给主题作者，说明文件怎么组织、每个字段怎么写、App 导入时检查什么，以及怎么用工具校验和打包。

- 规则的权威定义在 `docs/dev/theme-manifest-v1.md`。App 内的 ThemeValidator 和 `tools/validate_theme.py` 按同一套规则实现，两边结论一致：工具判为“通过”的包，同版本的 App 也会接受。
- 图层叠放、纹理平铺、卡片缩略图等显示效果按 App 1.0 的实际实现写明，后续版本可能微调。包会不会被拒绝、会不会出警告，以本文和校验工具为准。
- 第一次做主题，可以先看上手教程 [`docs/themes/creator-quickstart.md`](../docs/themes/creator-quickstart.md)；App 端的实现说明见 [`docs/themes/developer-guide.md`](../docs/themes/developer-guide.md)。

> **主题包及其预览图不得内置真实专辑封面。** 封面位置一律用抽象色块或自绘图形占位，也不得包含商标和歌手照片，详见第 11 节。

## 目录

1. 快速开始
2. 本目录内容
3. 包结构
4. manifest.json 字段
5. 颜色与可读性
6. 外观模式解析
7. 图片要求
8. layoutId：正在播放页布局
9. suggestedAppIconId：建议图标
10. 安全限制
11. 版权与内容
12. 版本与兼容策略
13. 工具用法
14. 错误码对照表
15. 警告码对照表
- 附录 A：默认主题颜色
- 附录 B：单位与计数
- 附录 C：实现约定（v1 文档未写明之处）

## 1. 快速开始

以下命令都在仓库根目录执行，需要 Python 3.9 及以上。

```sh
# 1. 从示例或模板开始
cp -R ThemeSpec/examples/Noir MyTheme
#    或者：mkdir -p MyTheme/assets && cp ThemeSpec/templates/manifest.template.json MyTheme/manifest.json

# 2. 修改 MyTheme/manifest.json（至少改 id 和 name），把自己的图片放进 MyTheme/assets/

# 3. 校验：0 个错误才能导入。警告不影响导入，但建议逐条看一遍
python3 tools/validate_theme.py MyTheme

# 4. 打包：先跑同一套校验，通过后才生成 .mtheme
python3 tools/package_theme.py MyTheme -o MyTheme.mtheme
```

把生成的 `.mtheme` 通过隔空投送、“文件” App 或分享菜单发到 iPhone，选择用 MusicMate 打开即可导入。导入全程离线，属于 Pro 功能。

- 模板写全了所有可选字段，布局默认为 vinyl。用不到的字段直接删掉。留下的每个资源槽位都要在 `assets/` 里放上对应的图片，否则会报 `assetMissing`。
- 复制示例后一定要改 `id`：同一个 id 会被 App 当成同一个主题（见第 12 节）。

## 2. 本目录内容

| 路径 | 内容 |
| --- | --- |
| `ThemeSpec/README.md` | 本文 |
| `ThemeSpec/schema/manifest.schema.json` | manifest 的 JSON Schema（draft 2020-12），用于编辑器补全和提示（见 13.5） |
| `ThemeSpec/templates/manifest.template.json` | 写全所有可选字段的模板，可以直接通过校验 |
| `ThemeSpec/examples/Noir/` | 示例主题：深色、classic 布局、建议图标 noir |
| `ThemeSpec/examples/Vinyl/` | 示例主题：浅深自动、vinyl 布局、带唱片组件图、建议图标 vinyl |
| `ThemeSpec/dist/` | 两个示例打包后的 `.mtheme`，由 `package_theme.py` 生成 |
| `ThemeSpec/fixtures/` | 导入验收用的夹具包，对照表见其中的 `README.md` |
| `tools/validate_theme.py` | 校验工具 |
| `tools/package_theme.py` | 打包工具 |
| `tools/gen_example_assets.py` | 用程序生成两个示例主题的全部图片 |
| `tools/make_theme_fixtures.py` | 生成验收夹具 |
| `tools/themekit.py` | 以上工具共用的规则实现 |

## 3. 包结构

`.mtheme` 就是一个 ZIP 文件，只是换了后缀：

```
Noir.mtheme
├── manifest.json        必须：主题描述文件
└── assets/              可选：只能放图片
    ├── background.webp
    ├── texture.png
    ├── decoration.png
    └── preview.webp
```

- **根目录**：`manifest.json` 必须在包的根目录。也可以在整包外面套一层文件夹，例如在 Finder 里直接压缩 `Noir` 文件夹得到 `Noir/manifest.json`，前提是包里所有内容都在这一个文件夹里。文件夹叫什么名字都可以。找不到 manifest.json 时报 `manifestMissing`。
- **只能有两类文件**：根目录的 `manifest.json`，以及 `assets/` 下的图片（PNG / JPEG / WebP / HEIC），`assets/` 下可以再建子文件夹。其他任何文件都会导致拒绝导入（`disallowedFile`），例如 README、`.txt`、`.psd`、`.gitkeep`、`.git/`、字体文件，或者直接放在根目录的图片。
- **系统文件**：macOS 压缩时会加入 `__MACOSX/` 和 `.DS_Store`，它们会被忽略，但仍然计入条目数和展开大小。以 `._` 开头的资源分叉文件如果不在 `__MACOSX/` 里，会被当作非图片文件而拒绝。用 `package_theme.py` 打包不会带上这些文件。
- **大小写**：路径区分大小写。manifest 里写 `assets/BG.webp`、实际文件叫 `assets/bg.webp` 时报 `assetMissing`。包里不能同时出现只差大小写的两个文件，例如 `a.png` 和 `A.png`（`unsafePath`），因为解压到不区分大小写的文件系统时它们会互相覆盖。
- **文件名**：建议只用小写字母、数字、`-` 和 `_`。文件名里有中文等非 ASCII 字符时会出 `nonAsciiPath` 警告：不同系统对 Unicode 的规范化方式不一样，可能导致找不到文件。
- **ZIP 本身**：压缩方法只能是 stored（不压缩）或 deflate，不能加密，不能含符号链接。

## 4. manifest.json 字段

最小可用的 manifest 如下（只有必填字段）：

```json
{
  "schemaVersion": 1,
  "id": "com.example.theme.minimal",
  "name": "极简",
  "version": "1.0.0",
  "tokens": {
    "background": "#FFFFFF",
    "surface": "#F2F2F7",
    "textPrimary": "#1C1C1E",
    "textSecondary": "#6C6C70",
    "accent": "#0A6C74"
  }
}
```

带全部可选字段的写法见 `ThemeSpec/templates/manifest.template.json`，完整示例见 `ThemeSpec/examples/`。

### 4.1 根字段

| 字段 | 类型 | 必填 | 取值与默认值 | 不合规时 |
| --- | --- | --- | --- | --- |
| `schemaVersion` | 整数 | 是 | 固定写 `1` | 缺失、不是整数（`1.0`、`"1"` 都不行）或小于 1：`manifestInvalid`。大于 1：`unsupportedSchemaVersion`，其余检查不再进行 |
| `id` | 字符串 | 是 | 反向域名，全小写，至少三段，≤ 100 字符，须完整匹配 `^[a-z0-9]+(\.[a-z0-9-]+){2,}$`，例如 `com.example.theme.noir` | 以 `app.musicmate.` 开头（不区分大小写）：`reservedId`。其他格式问题：`manifestInvalid` |
| `name` | 字符串 | 是 | 1–40 字符，不能全是空白；显示在主题中心卡片上 | `manifestInvalid` |
| `author` | 字符串 | 否 | ≤ 60 字符 | `invalidOptionalValue`，该字段被忽略 |
| `description` | 字符串 | 否 | ≤ 200 字符 | 同上 |
| `version` | 字符串 | 是 | 主题自己的版本，三段数字，如 `1.2.0` | `manifestInvalid` |
| `minAppVersion` | 字符串 | 否 | 主题要求的最低 App 版本，格式同 `version`；省略表示不限制 | 格式不对：`manifestInvalid`。高于 App 版本：`appVersionTooLow` |
| `layoutId` | 字符串 | 否 | `classic`（默认）/ `vinyl`，见第 8 节 | 未知值：`unknownLayoutId`，按 classic 显示 |
| `appearance` | 字符串 | 否 | `light` / `dark` / `auto`（默认），见第 6 节 | `invalidOptionalValue`，按 auto 处理 |
| `tokens` | 对象 | 是 | 颜色、字体、形状 Token，见 4.2、4.3 | 缺失或不是对象：`manifestInvalid` |
| `darkTokens` | 对象 | 否 | 深色模式颜色，只放颜色键，见 4.4 | 见 4.4 |
| `assets` | 对象 | 否 | 图片资源，见 4.5 | 不是对象（包括 `null`）：`manifestInvalid` |
| `motionPreset` | 字符串 | 否 | `none` / `subtle`（默认）/ `lively` | `invalidOptionalValue`，按 subtle 处理 |
| `motion` | 对象 | 否 | `intensity` 0–1（默认 0.5）；`duration` 0.1–1.0 秒（默认 0.35） | 越界：`valueClamped`，钳制到范围内。类型不对：`invalidOptionalValue`，用默认值。未知键：`unknownField` |
| `dynamicArtworkColors` | 布尔 | 否 | 默认 `false`。开启后正在播放页按当前歌曲封面的主色派生 accent、progress，并给背景加一点封面色调；派生结果仍满足第 5 节的对比度要求（不达标先调明度，仍不达标就保持主题原值），textPrimary、textSecondary、danger、onAccent 等语义色不变 | 不是 true / false：`invalidOptionalValue`，按 false 处理 |
| `suggestedAppIconId` | 字符串 | 否 | `default` / `noir` / `vinyl` / `neon`，见第 9 节 | 其他值：`unknownAppIconId` 警告，不切换图标 |

未知的根字段会被 App 忽略，并出一条 `unknownField` 警告（兼容风险），不会因此拒绝导入。

动画相关字段的含义如下：

- `motionPreset` 选预定义的动画方案：`none` 不加装饰动画，`subtle` 为轻微动画，`lively` 为明显动画。
- `motion.intensity` 调节幅度，`motion.duration` 调节基础时长。
- App 1.0 的做法：界面状态变化时的过渡动画，`none` 不做，`subtle` 用平滑曲线，`lively` 用带回弹的弹簧曲线，时长都取 `motion.duration`；`lively` 的回弹量随 `motion.intensity` 在 0.15–0.40 之间变化。唱片旋转、图片淡入、按下缩放等装饰动画只在 motionPreset 不是 `none` 时出现；系统开启“减弱动态效果”时按 `none` 处理。
- 用户在系统里打开“减弱动态效果”后，App 会关掉旋转、视差等动画，主题无法改变这一点。

### 4.2 颜色 Token（写在 `tokens` 里）

颜色格式为 `#RRGGBB` 或 `#RRGGBBAA`，字母大小写都可以。其中 `AA` 是不透明度，放在最后：`00` 为全透明，`FF` 为不透明。不支持 `#RGB` 简写、`rgb()` 和颜色名称。

| Token | 必填 | 用途 | 缺省时 |
| --- | --- | --- | --- |
| `background` | 是 | 页面底色 | — |
| `surface` | 是 | 主表面：卡片、列表单元、迷你播放条等 | — |
| `surfaceSecondary` | 否 | 次表面：分组背景、按下态等 | 默认主题同模式的值 |
| `textPrimary` | 是 | 正文与标题 | — |
| `textSecondary` | 是 | 次级文字：副标题、时间等 | — |
| `accent` | 是 | 强调色：按钮、选中态、图标 | — |
| `progress` | 否 | 进度条已播放部分 | 默认主题同模式的值 |
| `separator` | 否 | 分割线 | 默认主题同模式的值 |
| `danger` | 否 | 删除等危险操作 | 默认主题同模式的值 |
| `onAccent` | 否 | 放在 accent 色块上的文字和图标 | 黑、白中与 accent 对比度更高的那个 |

- 必填颜色缺失时报 `missingRequiredToken`，格式不对时报 `invalidToken`，两者都会拒绝导入。
- 可选颜色格式不对时报 `invalidOptionalValue`，该颜色被忽略，按“缺省时”一列处理。
- 默认主题的颜色见附录 A。可选颜色缺省时取的是**当前模式**的默认值。所以 auto 主题如果省略可选颜色，深色模式下会用上默认主题的深色值，可能和你的配色不搭，建议写全。
- 颜色可以带透明度，对比度计算时会逐层合成（见 5.2）。background 和 surface 一般建议用不透明色。

### 4.3 字体、形状与布局 Token（写在 `tokens` 里，浅深两种模式共用）

| Token | 类型 | 取值范围 | 默认 | 说明 |
| --- | --- | --- | --- | --- |
| `fontDesign` | 字符串 | `default` / `serif` / `rounded` / `monospaced` | `default` | 系统字体的设计变体；不接受字体文件 |
| `fontScale` | 数字 | 0.85–1.25 | 1.0 | 字号缩放，叠加在系统“动态字体”（Dynamic Type）之上 |
| `titleWeight` | 字符串 | `regular` / `medium` / `semibold` / `bold` / `heavy` | App 默认样式 | 标题字重 |
| `bodyWeight` | 字符串 | 同上 | App 默认样式 | 正文字重 |
| `letterSpacing` | 数字 | -0.5–2.0 pt | 0 | 字间距 |
| `cornerRadius` | 数字 | 0–32 pt | 14 | 卡片、按钮等控件的圆角 |
| `artworkRadius` | 数字 | 0–40 pt | 12 | 封面圆角 |
| `borderWidth` | 数字 | 0–4 pt | 0 | 边框宽度 |
| `shadowRadius` | 数字 | 0–30 pt | 10 | 阴影模糊半径 |
| `shadowOpacity` | 数字 | 0–0.6 | 0.25 | 阴影不透明度 |
| `spacing` | 数字 | 8–24 pt | 16 | 基础间距 |
| `artworkScale` | 数字 | 0.6–1.0 | 0.85 | 正在播放页的封面占可用宽度的比例 |
| `miniPlayerStyle` | 字符串 | `floating` / `docked` | `floating` | 迷你播放条样式：悬浮 / 贴底 |

- 数字可以是整数或小数。越界时钳制到范围内，并出 `valueClamped` 警告。类型不对时（例如写成字符串 `"18"`、`true`）出 `invalidOptionalValue` 警告，并改用默认值。
- 枚举值写错时出 `invalidOptionalValue` 警告，并改用默认值。
- `tokens` 里不认识的键会出 `unknownField` 警告。键名区分大小写：写成 `TextPrimary` 不但是未知字段，还等于缺少必填的 `textPrimary`。
- 每个 Token 具体作用在哪些控件上，由 App 模板决定。

### 4.4 darkTokens（深色模式的颜色）

- 只在 `appearance` 为 `auto`（包括省略 appearance）时生效，用来给深色模式指定颜色。`light` 或 `dark` 主题写了 darkTokens 也不会生效，并出 `darkTokensIgnored` 警告。
- 只接受颜色键，即 4.2 里的 10 个。在这里写字体或形状 Token 会被忽略，并出 `invalidOptionalValue` 警告。这些 Token 只写在 `tokens` 里，两种模式共用。
- 深色模式下，每个颜色按以下顺序取值：`darkTokens` → `tokens` → onAccent 自动计算（仅在前两处都没写 onAccent 时）→ 默认主题的深色值。所以 darkTokens 只需要写和浅色不同的颜色。不过 background、surface 和文字色通常都要写，否则深色模式会沿用浅色的值。
- 如果在 darkTokens 里改了 `accent`，记得同时写 `onAccent`。否则深色模式会沿用 tokens 里为浅色 accent 配的 onAccent，可能对比度不够而被回退。
- auto 主题省略 darkTokens 时，深色模式沿用 tokens 的颜色，报告里会有一条提示。想让主题在任何模式下都保持同一套配色时，可以这样写，但请把可选颜色也写全（见 4.2）。

### 4.5 assets（图片资源）

```json
"assets": {
  "background": { "path": "assets/background.webp", "focus": [0.5, 0.4], "opacity": 1.0 },
  "texture":    { "path": "assets/texture.png", "opacity": 0.15 },
  "decoration": { "path": "assets/decoration.png" },
  "vinylDisc":  { "path": "assets/vinyl.png" },
  "preview": "assets/preview.webp"
}
```

| 槽位 | 写法 | 字段 | 用途 |
| --- | --- | --- | --- |
| `background` | 对象 | `path`（必填）；`focus` 为 `[x, y]`，每项 0–1，默认 `[0.5, 0.5]`；`opacity` 0–1，默认 1.0 | 页面背景图，按 cover 方式铺满，以 focus 为裁切中心，见 7.3 |
| `texture` | 对象 | `path`（必填）；`opacity` 0–1，默认 1.0 | 平铺纹理，叠在背景图上面，见 7.4 |
| `decoration` | 对象 | `path`（必填） | 装饰插画，见 7.4 |
| `vinylDisc` | 对象 | `path`（必填） | 唱片组件图，只在 vinyl 布局显示，见 7.4 |
| `preview` | 字符串 | 值就是路径 | 主题中心卡片的缩略图，见 7.5 |

- 每个槽位都可以省略。没有 assets 的主题只用颜色、字体和形状 Token，但建议至少提供 preview。
- path 必须是包内相对路径并以 `assets/` 开头，例如 `assets/background.webp`。不能以 `/` 开头，不能含 `..` 段、`.` 段、`\`、`//` 或控制字符，否则报 `unsafePath`。
- 引用的文件必须存在于包内，否则报 `assetMissing`（区分大小写）。同一张图可以被多个槽位引用。
- 槽位写成错误的类型（例如 background 写成字符串、preview 写成对象），或者缺少 path，都会报 `manifestInvalid`。
- focus、opacity 类型不对时出 `invalidOptionalValue` 警告，并改用默认值；越界时出 `valueClamped` 警告，并钳制到范围内。
- 未知的槽位，或槽位里未知的键，出 `unknownField` 警告。
- `assets/` 里有、但 manifest 没有引用的图片，出 `assetUnused` 警告（只有工具检查）。它们只会白白增大包体，请删掉。
- 非 vinyl 布局写了 vinylDisc 时，出 `assetUnusedByLayout` 警告。

### 4.6 JSON 通用规则

- 必须是 UTF-8 编码的标准 JSON，顶层是对象，文件不超过 256 KB。
- 以下写法都会报 `manifestInvalid`：注释、尾逗号、`NaN` / `Infinity`、同一对象里的重复键。
- 带 UTF-8 BOM 可以接受（报告里会提示），但建议去掉。
- 不想用的可选字段请整个删掉，不要写 `null`。`null` 按类型错误处理：多数字段只出警告，但 `assets`、`minAppVersion` 等字段写 `null` 会直接报错。
- 字符数按 Unicode 码位计：一个汉字算 1 个，一个 emoji 可能算 2 个或更多。
- manifest 里的任何字符串（包括键名）都不能含网址，否则报 `embeddedURL`，见第 10 节。
- **不要在 manifest 里写 `$schema`**。它的值是网址，会导致拒绝导入。想在编辑器里获得补全和提示，请在编辑器设置里关联 Schema（见 13.5）。
- 字段顺序没有要求。键名区分大小写。

## 5. 颜色与可读性

App 导入主题时会检查文字与背景的对比度，算法是 WCAG 2.x 相对亮度对比度。不达标时不会拒绝导入：App 会把不达标的颜色换掉，并给出提示。`validate_theme.py` 报告的 [可读性] 一节列出每个模式下每对颜色的对比度，以及哪些颜色会被回退。

### 5.1 检查的颜色对

| 前景 | 下层 | 最低对比度 | 类别 |
| --- | --- | --- | --- |
| `textPrimary` | `background`、`surface` | 4.5:1 | 正文 |
| `onAccent` | `accent` | 4.5:1 | 正文（按钮上的文字） |
| `textSecondary` | `background`、`surface` | 3.0:1 | 次级文字 |
| `accent` | `background` | 3.0:1 | 控件 |
| `progress` | `background` | 3.0:1 | 控件 |
| `danger` | `background` | 3.0:1 | 控件 |

- `surfaceSecondary` 和 `separator` 不检查。
- 只检查主题声明了的模式：light 只查浅色，dark 只查深色，auto 两种都查。
- 必填颜色有错时（这种情况已经会被拒绝导入），不做可读性检查。
- 比较时用的是未四舍五入的比值。报告里显示 4.50 的颜色对，实际可能是 4.497，仍然不达标。请留一点余量。

经验值（灰色文字）：

| 背景 | ≥ 4.5:1 | ≥ 3.0:1 |
| --- | --- | --- |
| 纯白 | `#767676` 或更深 | `#949494` 或更深 |
| 纯黑 | `#757575` 或更亮 | `#5A5A5A` 或更亮 |

### 5.2 带透明度的颜色怎么算

先逐层合成，再计算对比度。合成在 sRGB 编码值上按 alpha 混合，中间不取整：

1. background 叠在模式底色上：浅色模式底色是纯白 `#FFFFFF`，深色模式是纯黑 `#000000`；
2. surface 叠在第 1 步的结果上；
3. 每个前景色叠在它自己的下层上。onAccent 的下层是“accent 叠在 background 上”的结果。

背景图和纹理不参与计算，因为校验器看不到图片内容。如果背景图很亮而 background 很暗（或者反过来），文字在图上可能看不清。请让背景图的整体明暗接近 background，或者调低 opacity。

### 5.3 回退规则

对每个声明了的模式，按 textPrimary → textSecondary → accent → progress → danger → onAccent 的顺序逐个检查。后面的检查用前面回退后的值，例如 onAccent 比的是回退后的 accent。每个前景 Token：

1. 和它所有的下层都达标：保留原值；
2. 否则换成默认主题同模式的值（附录 A），前提是这个值对该 Token 的所有颜色对都达标；
3. 否则在黑、白中选“最差的一对对比度”更高的那个，两者相同时选白；
4. 黑白都不达标（通常是 background 和 surface 一个很亮、一个很暗）：使用第 3 步选出的颜色，并出 `contrastUnresolved` 警告。这时请调整这两个背景色。

每次回退出一条 `contrastFallback` 警告，写明模式、Token、原值、新值，以及回退后的最低对比度。

示例：夹具 `ThemeSpec/fixtures/warn-low-contrast.mtheme` 的回退结果如下（全部回退为默认主题的值）。

| 模式 | Token | 原值 | 原对比度（对 background / surface） | 回退为 | 回退后最低对比度 |
| --- | --- | --- | --- | --- | --- |
| 浅色（background `#F4F4F4`，surface `#FFFFFF`） | textPrimary | `#C8C8C8` | 1.52 / 1.67 | `#000000` | 19.09 |
| 浅色 | textSecondary | `#D0D0D0` | 1.40 / 1.54 | `#6C6C70` | 4.75 |
| 浅色 | accent | `#FFD84D` | 1.26 | `#5856D6` | 5.14 |
| 深色（background `#141414`，surface `#1E1E1E`） | textPrimary | `#3A3A3A` | 1.62 / 1.47 | `#FFFFFF` | 16.67 |
| 深色 | textSecondary | `#333333` | 1.46 / 1.32 | `#AEAEB2` | 7.54 |
| 深色 | accent | `#2B2B6B` | 1.46 | `#7D7AFF` | 5.35 |

配色建议：

- accent 要同时满足两件事：对 background ≥ 3.0:1，且 onAccent 对 accent ≥ 4.5:1。纯黄、亮橙这类中等亮度的强调色很难两边都满足。浅色背景上用深一些的 accent，深色背景上用亮一些的 accent，并明确写出 onAccent。
- auto 主题两种模式分别检查，浅色合格不代表深色合格。

## 6. 外观模式解析

用户在 App 设置里选择“跟随系统 / 强制浅色 / 强制深色”。实际使用的模式如下：

| 用户策略 ＼ 主题 appearance | `auto` | `light` | `dark` |
| --- | --- | --- | --- |
| 跟随系统 | 随系统切换浅色或深色 | 浅色 | 深色 |
| 强制浅色 | 浅色 | 浅色 | 浅色 ※ |
| 强制深色 | 深色 | 深色 ※ | 深色 |

- 跟随系统时，light 或 dark 主题始终按自己声明的模式显示，不随系统切换。
- 标 ※ 的情况是主题没有声明这个模式，例如 Noir 这种 dark 主题被强制成浅色。这时：
  - 颜色 Token 全部改用默认主题该模式的值（附录 A），不和主题自己的颜色混用；
  - 背景图和纹理不显示，因为它们是按主题自己的配色设计的；
  - 形状、字体 Token 和布局（layoutId）仍然生效；
  - App 会给出提示。
- 装饰图和唱片图在 ※ 情况下照常显示，只去掉背景图和纹理，所以 vinyl 布局不会因此留下空位。请让它们在默认主题的浅色和深色背景上都能看清。
- auto 主题的背景图在两种模式下都会显示，v1 不支持给深色模式单独指定背景图。建议把背景图做成明暗中性的半透明叠加层，让 background 颜色透出来。例如 Vinyl 的背景图不透明度最高只有约 40%。
- `validate_theme.py` 报告的 [外观模式解析] 一节会把这张表按你的主题算出来。

## 7. 图片要求

### 7.1 通用

- **格式**：PNG、JPEG、WebP、HEIC。
  - 按文件头识别，扩展名写错不影响识别。
  - GIF、SVG、AVIF、PSD、TIFF、BMP 等其他格式即使改了扩展名也会被拒绝（`disallowedFile`）；SVG 可能含脚本，一律不接受。
- **尺寸**：每张图的宽、高都不能超过 4096 像素（`assetTooLarge`）。
  - 图片按原尺寸解码进内存：4096×4096 的图约占 64 MB 内存，2048×2048 的约占 16 MB。
  - 建议背景图用 2048×2048。
- **完整性**：文件头能识别、但内容损坏或解不开时，报 `assetInvalidImage`。
  - 工具在装了 Pillow 时会对 PNG / JPEG / WebP 做完整解码。
  - HEIC 只检查文件头，请确认文件能在“照片”或“预览”里正常打开。
- **只用静态图**：校验器不检查动画帧。动画 PNG 或 WebP 在 App 里会不会播放不作保证。
- **色彩空间**：建议使用 sRGB。
- **体积**：
  - 包的上限是 20 MB，但为了导入和切换流畅，建议单张控制在几百 KB 以内，整包控制在 2 MB 以内。
  - 参考：示例 Noir 打包后约 156 KB，Vinyl 约 711 KB。
- **内容**：图片里不要放文字，界面文字由 App 绘制，会随动态字体和语言变化。也不要放二维码或网址。

### 7.2 各槽位建议

| 槽位 | 建议尺寸 | 建议格式 | 说明 |
| --- | --- | --- | --- |
| background | 2048×2048 正方形 | WebP（有损，质量 80 左右） | 正方形在各种屏幕比例下浪费最少，见 7.3 |
| texture | 256×256 到 512×512，四边无缝 | PNG（灰度加透明） | App 平铺显示 |
| decoration | 按设计需要，长边不超过 2048 | 带透明通道的 PNG 或 WebP | 四周留足透明边距 |
| vinylDisc | 1024×1024 正方形 | 带透明通道的 PNG | 圆心在图片中心，圆外透明 |
| preview | 640×1386（约 1:2.17，与 iPhone 竖屏一致） | WebP 或 JPEG | 见 7.5 |

### 7.3 背景图的 focus 与主体安全区

背景图按 cover 方式铺满屏幕：等比缩放到刚好盖住整个屏幕，多出的部分裁掉。focus 是裁切中心，坐标以图片宽、高为 1：`[0, 0]` 是左上角，`[1, 1]` 是右下角。

MusicMate 要适配的屏幕宽高比相差很大。工具检查以下四种比例：

- 普通 iPhone 竖屏约 1:2.17，横屏约 2.17:1；
- iPhone Duo 内屏竖向约 1:1.4，横向约 1.4:1。

记图片宽高比 `ri = 宽 / 高`，屏幕宽高比 `rv = 宽 / 高`，焦点为 `(fx, fy)`：

- `ri > rv`（图片比屏幕“更宽”）：
  - 高度全部可见；
  - 可见宽度占比 `w = rv / ri`；
  - 可见 x 范围是 `[x0, x0 + w]`，其中 `x0 = clamp(fx − w/2, 0, 1 − w)`。
- 否则：
  - 宽度全部可见；
  - 可见高度占比 `h = ri / rv`；
  - y 方向的可见范围按同样的方法计算。

四种屏幕可见范围的交集就是“主体安全区”，放在里面的内容在所有屏幕上都看得到。`validate_theme.py` 报告的 [背景图裁切] 一节会算好这些数。下面是 Vinyl 示例的报告片段：

```
[背景图裁切] assets/background.webp 2048×2048，focus (0.50, 0.42)，按 cover 铺满，以 focus 为裁切中心
    目标屏幕（宽:高）   可见 x 范围  可见 y 范围
    iPhone 竖屏 1:2.17  0.27 – 0.73  0.00 – 1.00
    iPhone 横屏 2.17:1  0.00 – 1.00  0.19 – 0.65
    Duo 内屏竖向 1:1.4  0.14 – 0.86  0.00 – 1.00
    Duo 内屏横向 1.4:1  0.00 – 1.00  0.06 – 0.78
    主体安全区（以上屏幕都能完整看到）：x 0.27 – 0.73，y 0.19 – 0.65（约占图片面积 21%）。主体请放在这个范围内。
```

- **正方形图片**的安全区是边长约 0.46 的正方形，约占图片面积的 21%：
  - x 范围为 `[fx − 0.23, fx + 0.23]`，y 范围为 `[fy − 0.23, fy + 0.23]`；
  - 焦点越过 0.23 或 0.77 时，安全区会被夹在图片边缘；
  - 示例 Noir 的焦点为 `[0.5, 0.4]`，安全区为 x 0.27–0.73、y 0.17–0.63；Vinyl 的焦点为 `[0.5, 0.42]`，安全区为 x 0.27–0.73、y 0.19–0.65。
- **不要只为 iPhone 竖屏设计竖长图**。以 1290×2796 的竖图为例，各屏幕上能看到的高度如下：

  | 屏幕 | 可见高度 |
  | --- | --- |
  | iPhone 横屏 | 约 21% |
  | Duo 内屏横向 | 约 33% |
  | Duo 内屏竖向 | 约 65% |

  这时安全区是一条横向细带，主体很难放进去。因此推荐用正方形背景图。
- 主体（人物、图形的视觉重心）放在安全区内。安全区外的部分只在一部分屏幕上露出来，适合放可有可无的延伸纹理。
- 背景上会叠加文字和控件，主体区域避免高对比度的细碎细节。必要时可以调低 opacity，让 background 颜色透出来。

### 7.4 纹理、装饰图与唱片图

- **叠放顺序**（从下到上）：
  1. background 颜色；
  2. 背景图（cover 铺满，以 focus 为中心，乘以 opacity）；
  3. 纹理（平铺，乘以 opacity）；
  4. 装饰图；
  5. 界面内容（文字、封面、控件）。

  第 1–3 层铺满整个屏幕，包括状态栏和底部横条后面的区域；装饰图只放在内容区（安全区）里。这几层都不能点击，也不参与无障碍朗读。
- **texture**：由 App 平铺显示，不拉伸。
  - 平铺尺寸按 @2x 计算：图片的 2 个像素对应 1 pt，例如 512×512 的纹理在屏幕上每块 256×256 pt。长边超过 1024 像素的纹理会先等比缩小到 1024 像素再平铺，所以纹理不必做得很大。
  - 请做成四边无缝衔接的小图，常见做法是灰度加透明。例如 Noir 用的是胶片颗粒，Vinyl 用的是纸纹。
  - opacity 建议 0.1–0.2。
- **decoration**：装饰插画，位置由布局模板固定。
  - 显示在内容区里的一个框中：框宽不超过内容区的 50%，高不超过 35%，离内容区边缘留出一个 `spacing` 的距离。图片在框里等比缩放、完整显示（不裁切），并贴向模板指定的方位，例如右下角。
  - 显示在正在播放页（主题预览里的示例播放页也显示），方位由布局模板决定。App 1.0 的 classic 与 vinyl 方位相同：竖屏（compact）右上，宽屏（wide）左下，半折叠（halfFold）上下分屏时右上、左右分屏时左下；vinyl 中都落在唱片后方一侧。
  - 不能点击，不会盖住控件的触控区域。
  - 请四周留足透明边距，不要把重要内容画到图片边缘。
- **vinylDisc**：只在 vinyl 布局显示，作为正在播放页唱片的图形。
  - 播放时由 App 匀速旋转（8 秒一圈），暂停时停在当前角度，继续播放时从该角度接着转；系统开启“减弱动态效果”或 motionPreset 为 `none` 时不转。主题预览里的唱片是静止的。
  - 请做成正方形：宽高相差超过较长边的 2% 时，出 `vinylDiscNotSquare` 警告。圆心放在图片中心，圆外透明。
  - 当前歌曲的封面会裁成圆形，盖在唱片中心直径 40% 的区域（正中还有一个约 2.5% 直径的中心孔），随唱片一起转，不要在那里放重要图案。
  - vinyl 布局的主题没有提供 vinylDisc 时，App 用代码画一张黑色唱片（同心纹路、外缘高光）代替。
- 这些图片只替换图形：触控区域（不小于 44×44 pt）和无障碍标签由 App 固定，主题无法修改。

### 7.5 预览图（preview）

- 用作主题中心卡片的缩略图，建议 640×1386。
- 内容是示意“正在播放”界面的样子：
  - 封面位置必须用抽象色块或图形占位；
  - 歌曲名、歌手名用横条占位，不要写出真实的歌名、歌手名、专辑名。
- 不要直接截取正在播放真实歌曲的 App 界面当预览图，截图里会带上真实封面。
- 主题中心卡片的缩略图区域是 4:3 的横向区域。有 preview 时按 cover 方式居中裁切显示，背后衬 background 颜色。
- 不提供 preview 时，App 用主题在当前外观模式下的 Token 实时画一个迷你“正在播放”示意作为缩略图：底层是主题背景（background 颜色、背景图和纹理）；上面是按主题 ID 生成的抽象渐变占位封面（vinyl 布局画成唱片样式，不用 vinylDisc 图）、textPrimary 与 textSecondary 两条标题横条、progress 进度条和 accent 播放按钮。
- 两个示例的 preview 都由 `tools/gen_example_assets.py` 画出，可作参考。

## 8. layoutId：正在播放页布局

- layoutId 只决定“正在播放”页用哪个布局模板。其他页面（资料库、搜索、迷你播放条等）只受 Token 影响。
- 1.0 提供两个模板：
  - `classic`：经典布局，为默认值；
  - `vinyl`：唱片机风格布局，会显示 vinylDisc 唱片图。
- 每个模板都由 App 实现普通 iPhone、宽屏和 Duo 半折叠三种形态，主题不能调整控件的位置和交互。
- 未知的 layoutId 不会导致拒绝导入，只出 `unknownLayoutId` 警告，并按 classic 显示。例如以后版本才有的模板，在 1.0 上就是这种情况。如果主题离不开某个新模板，请同时提高 `minAppVersion`。

## 9. suggestedAppIconId：建议图标

- 只能引用 App 预置的图标：`default`、`noir`、`vinyl`、`neon`。
- 主题包里的任何图片都不能成为主屏幕图标，因为 iOS 只允许使用 App 内预先打包的图标。也不能靠往包里放图标文件来替换图标。
- 只有用户在设置里打开了“图标跟随主题”（默认关闭），App 才会在应用主题后尝试切换到建议图标：
  - 系统可能会弹出确认提示；
  - 图标切换失败不影响主题的应用；
  - 备用图标属于 Pro 功能。
- 写了不在列表里的值时，不会拒绝导入，只出 `unknownAppIconId` 警告。App 不会切换图标，并会提示用户。

## 10. 安全限制

App 在解压之前就完成下面这些检查，任何一项不通过都会拒绝导入。

| 限制 | 上限 | 错误码 |
| --- | --- | --- |
| 压缩包大小 | 20 MB（20,971,520 字节） | `archiveTooLarge` |
| 展开后总大小 | 60 MB，按实际解出的字节计算，不信 ZIP 头里声明的大小 | `expandedTooLarge` |
| 条目数 | 256 个（目录条目、`__MACOSX/`、`.DS_Store` 也计入） | `tooManyEntries` |
| 单个条目压缩比 | 压缩比 > 100:1 且展开 > 1 MB 视为 zip bomb；数据区互相重叠的条目同样处理 | `zipBomb` |
| manifest.json 大小 | 256 KB | `manifestInvalid` |
| 单张图片尺寸 | 4096 × 4096 像素 | `assetTooLarge` |

不允许出现的内容：

- **不安全的路径**（`unsafePath`），包括：
  - 任何 `..` 段（路径穿越）；
  - 绝对路径，即以 `/` 开头或带 `C:` 这类盘符；
  - 反斜杠 `\`、控制字符（含 NUL）；
  - 空路径段（`a//b`）、`.` 段；
  - 只差大小写的重名。
- **符号链接**：`symlinkNotAllowed`。
- **加密条目**：`encryptedEntry`，打包时不要设密码。
- **脚本、可执行文件和任何代码**（`disallowedFile`），按以下两种方式识别：
  - 扩展名：`.js`、`.py`、`.sh`、`.swift`、`.html`、`.svg`、`.exe`、`.dylib`、`.wasm` 等；
  - 文件头：Mach-O、ELF、Windows 可执行文件、以 `#!` 开头的脚本、WebAssembly、DEX。
- **其他非图片文件**，以及位置不对的文件（不是根目录的 manifest.json，也不在 `assets/` 下）：`disallowedFile`。字体文件也属于这一类。
- **manifest 里的网址**（`embeddedURL`）：
  - 包括任何“协议://”形式，例如 `http://`、`https://`、`ftp://`、`file://` 和自定义协议；
  - 包括 `data:` URI（例如 `data:image/png;base64,…`）、`javascript:`、`vbscript:`；
  - 检查范围是所有字符串值和键名，不区分大小写；
  - 作者主页、社交账号链接也不能写；
  - 不带协议的域名（如 `example.com`）和普通的带冒号文字不算网址，但 App 不会把它们变成链接，也不建议写。
- **损坏的压缩包**（`corruptArchive`），常见原因：
  - 文件被截断、CRC 校验失败；
  - 本地文件头与中央目录不一致；
  - 条目数据越界，解出的大小与头部声明不符；
  - 用了不支持的压缩方法：只支持 stored 和 deflate，deflate64、bzip2、LZMA、zstd 等都不行。

检查顺序：

- 压缩包超过 20 MB 时，只看文件大小就直接拒绝，不读内容。
- 出现结构性问题时立即停止检查，报告里通常只有这一个错误。结构性问题包括：包损坏、条目过多、zip bomb、展开过大。
- 路径、符号链接、加密等问题会逐条列出，并继续检查其余部分，方便一次改完。

## 11. 版权与内容

- 主题包里的任何图片，包括 preview，都**不得包含真实专辑封面**、单曲封面、歌手照片或演出照片。
- 不得包含任何商标和标识，例如 Apple、Apple Music 的名称与标志，以及唱片公司、流媒体服务的标志。主题的名称和描述也不要使用“Apple Music”字样，以免被误认为官方产品。
- 只使用你自己创作的图片，或者明确获得授权（允许修改和再分发）的图片和纹理。
- 正在播放页显示的真实封面，由 App 在运行时从用户的资料库读取，不需要、也不允许放进主题包。
- 两个示例主题的全部图片都由 `tools/gen_example_assets.py` 用程序生成，不含文字、商标和真实封面。

## 12. 版本与兼容策略

- **schemaVersion**：manifest 格式的主版本号。
  - 只有不兼容的格式变化才会升到 2。
  - App 1.x 只认 1，遇到更高的值会拒绝导入（`unsupportedSchemaVersion`），并提示用户升级 App。
  - 兼容的新增字段不会提高 schemaVersion。旧版 App 会把不认识的字段当作未知字段忽略，并出 `unknownField` 警告。
- **minAppVersion**：主题要求的最低 App 版本，格式为 `X.Y.Z`。
  - 按段比较数字，例如 1.10.0 高于 1.9.0。
  - App 版本更低时拒绝导入（`appVersionTooLow`）。
  - 用了新版本才有的字段、布局或图标时，请写上这个字段。省略表示任何支持 schemaVersion 1 的 App 都可以导入。
- **layoutId**：未知的布局按 classic 显示，不会拒绝导入，所以旧版 App 也能导入为新版本制作的主题。
- **version 与 id**：
  - 再次导入同一个 id 的主题时（无论版本是否相同），App 会询问“替换”还是“另存为副本”；导入面板会注明是同一版本还是不同版本。
  - id 一旦发布就不要再改，App 靠 id 判断是不是同一个主题。
- **导入失败**：App 会说明具体错误，不影响当前正在使用的主题。
- **模拟其他 App 版本**：用 `--app-version` 可以按其他 App 版本校验，例如 `python3 tools/validate_theme.py MyTheme --app-version 1.2.0`。

## 13. 工具用法

环境要求：

- Python 3.9 及以上。
- `validate_theme.py` 和 `package_theme.py` 只用标准库。装了 Pillow 时，会对 PNG / JPEG / WebP 做一次完整解码，更容易发现损坏的图片；没装时报告里会有提示。
- `gen_example_assets.py` 和 `make_theme_fixtures.py` 需要 Pillow（`python3 -m pip install Pillow`）。生成 WebP 还要求 Pillow 带 WebP 支持。

工具会按自己所在的位置找到仓库根目录，所以可以在任意目录运行。

### 13.1 validate_theme.py：校验

```
python3 tools/validate_theme.py [--json] [--app-version X.Y.Z] <路径>
```

- `<路径>` 可以是以下三种之一：
  - **主题源目录**：按打包后的样子检查，忽略 `.DS_Store`、`__MACOSX`、`._*`，并在内存里打一次包来估算包的大小；
  - **.mtheme 文件**：做完整的导入检查；
  - **.json 文件**：只检查 manifest 本身，不检查包结构、资源是否存在和图片尺寸。
- 文字报告的各节：
  - [包结构]：文件数、展开大小、包大小；
  - [资源]：每张图的格式、尺寸、大小和用途；
  - [可读性]：每个模式下每对颜色的对比度，以及会被回退的颜色；
  - [外观模式解析]：3 种用户策略 × 2 种系统模式的结果；
  - [背景图裁切]：四种屏幕的可见范围和主体安全区；
  - 最后是错误、警告、提示和结论。
- 退出码：
  - `0`：通过，可能有警告；
  - `1`：有错误，App 会拒绝导入；
  - `2`：用法错误，或者文件读不了。
- `--json` 把机器可读的结果输出到标准输出（UTF-8 JSON），主要字段如下：
  - `ok`（是否 0 个错误）、`errorCount`、`warningCount`；
  - `errorCodes` / `warningCodes`：去重并排序后的错误码、警告码列表；
  - `errors` / `warnings`：`[{ "code", "message", "path"（可选） }]`；
  - `notes`：提示；
  - `package`、`manifest`、`assets`、`readability`、`appearanceResolution`、`backgroundCrop`：各节的详细数据；
  - `tool`、`toolVersion`、`manifestSchemaVersion`、`appVersion`、`source`、`sourceType`：工具与输入的信息。

### 13.2 package_theme.py：打包

```
python3 tools/package_theme.py <主题源目录> [-o 输出.mtheme] [--app-version X.Y.Z]
```

1. 先按 `validate_theme.py` 的同一套规则校验源目录，有错误就不打包，并打印完整报告。
2. 默认输出到 `ThemeSpec/dist/<源目录名>.mtheme`。
3. 打包结果可复现：同样的输入在同一环境里（同一个 zlib 版本）得到逐字节相同的文件。具体规则如下：
   - deflate 压缩，级别 9；
   - `manifest.json` 排在第一个，其余文件按路径排序；
   - 时间戳固定为 1980-01-01 00:00:00，权限固定为 0644；
   - 不写目录条目；
   - 排除 `.DS_Store`、`__MACOSX/`、`._*`。
4. 生成后再校验一次 `.mtheme` 本身，通过后才写入输出文件，写入是原子的。
5. 最后打印包大小、展开大小和 SHA-256。

退出码：

- `0`：成功，可能有警告；
- `1`：校验未通过；
- `2`：用法错误，或者读写失败。

### 13.3 gen_example_assets.py：生成示例图片

```
python3 tools/gen_example_assets.py
```

重新生成 `ThemeSpec/examples/Noir/assets/` 和 `ThemeSpec/examples/Vinyl/assets/` 下的全部图片：

- 内容包括抽象渐变背景、纹理、装饰图形、唱片图，以及“正在播放”示意预览图（封面位置是抽象色块）；
- 同一环境下每次生成的结果相同，不含文字、商标和真实封面。

退出码：

- Pillow 不支持 WebP 时为 `2`；
- 任一文件超过 400 KB 的体积预算时为 `1`。

### 13.4 make_theme_fixtures.py：生成验收夹具

```
python3 tools/make_theme_fixtures.py [--out 目录] [--with-oversize] [--verify]
```

- 生成导入验收用的夹具，默认放到 `ThemeSpec/fixtures/`：
  - `valid-*` 应导入成功；
  - `warn-*` 应导入成功，并带指定的警告；
  - `err-*` 应被拒绝，并给出指定的错误码。
- 同时生成两个文件：`README.md`（夹具、预期结果、对应 E2E 用例的对照表）和 `expected.json`。
- 选项：
  - `--verify`：生成后逐个校验并和预期比对，有不一致时退出码为 `1`；
  - `--with-oversize`：额外生成约 22 MB 的 `err-archive-too-large.mtheme`。这个文件已写进 `.gitignore`，不要提交。

### 13.5 JSON Schema

`ThemeSpec/schema/manifest.schema.json`（draft 2020-12）用于编辑器补全和即时提示。以 VS Code 为例，在工作区的 `.vscode/settings.json` 里加入下面的配置（fileMatch 可按自己的目录结构调整）：

```json
{
  "json.schemas": [
    {
      "fileMatch": ["**/manifest.json", "**/manifest.template.json"],
      "url": "./ThemeSpec/schema/manifest.schema.json"
    }
  ]
}
```

Schema 的局限，以 `validate_theme.py` 的结论为准：

- **Schema 报错不等于 App 会拒绝导入**：数值越界、未知 layoutId、未知图标 ID 在 Schema 里会标红，但 App 只会钳制数值或出警告。
- **未知字段在 Schema 里允许**，不会标红，但 App 会忽略它们并出警告。
- **Schema 检查不了这些内容**：文件是否存在、图片的格式和尺寸、对比度、包结构和安全限制。

### 13.6 在持续集成中使用

`validate_theme.py` 用退出码表示结果，可以直接用在 CI 里：

```sh
set -e
python3 tools/validate_theme.py ThemeSpec/examples/Noir
python3 tools/validate_theme.py ThemeSpec/examples/Vinyl
python3 tools/validate_theme.py ThemeSpec/dist/Noir.mtheme
python3 tools/validate_theme.py ThemeSpec/dist/Vinyl.mtheme
python3 tools/make_theme_fixtures.py --verify
```

## 14. 错误码对照表

出现任何错误，App 都会拒绝导入，并说明具体原因。“含义”一列与工具输出的错误说明一致。每个错误码的示例包见 `ThemeSpec/fixtures/`。

| 错误码 | 阶段 | 含义 | 常见原因与改法 |
| --- | --- | --- | --- |
| `archiveTooLarge` | 安全 | 压缩包超过 20 MB | 图片改用 WebP、缩小尺寸，删掉没用到的图片 |
| `expandedTooLarge` | 安全 | 展开后总大小超过 60 MB（按实际解出的字节计） | 同上；未压缩的大 PNG 最容易超限 |
| `tooManyEntries` | 安全 | 压缩包条目超过 256 个（含目录条目和会被忽略的条目） | 删掉多余的文件；用 `package_theme.py` 打包，它不写目录条目，也会排除系统文件 |
| `zipBomb` | 安全 | 疑似 zip bomb：单个条目压缩比 > 100:1 且展开 > 1 MB，或条目数据区互相重叠 | 正常图片不会触发。大面积纯色的大 PNG 压缩比可能很高，请缩小尺寸或改用 WebP，再用 `package_theme.py` 重新打包 |
| `unsafePath` | 安全 / manifest | 不安全的路径：.. 段、绝对路径、反斜杠、控制字符、空段或 . 段、大小写不敏感重名 | 用 `package_theme.py` 打包；manifest 里的资源路径写成 `assets/xxx.webp` 的形式，不在 `assets/` 下的路径也报这个错 |
| `symlinkNotAllowed` | 安全 | 包含符号链接 | 把链接换成真实文件 |
| `encryptedEntry` | 安全 | 包含加密条目 | 打包时不要设密码 |
| `disallowedFile` | 包结构 | 包含不允许的文件：脚本、可执行文件、非图片文件，或不在 manifest.json / assets/ 位置 | 删掉多余的文件；图片移到 `assets/` 下；删掉 `._` 开头的文件 |
| `corruptArchive` | 安全 | 压缩包损坏或无法解析（截断、CRC 错误、大小与头部不符、不支持的压缩方法） | 重新打包、重新传输；只用 stored 或 deflate 压缩 |
| `manifestMissing` | 包结构 | 根目录（或唯一的外层文件夹）里没有 manifest.json | manifest.json 放在根目录；外层最多套一个文件夹 |
| `manifestInvalid` | manifest | manifest.json 不是合法的 UTF-8 JSON 对象，或必填字段缺失、类型或格式错误 | 按报告指出的字段修改。常见原因：id 里有大写字母、version 写成 `"1.0"`、name 超过 40 字、文件超过 256 KB、有注释或尾逗号、`assets` 写成 `null` |
| `unsupportedSchemaVersion` | manifest | schemaVersion 高于 App 支持的版本 | 写 `1`；如果确实需要新格式，请提示用户升级 App |
| `appVersionTooLow` | manifest | App 版本低于主题要求的 minAppVersion | 降低 minAppVersion，或者提示用户升级 App |
| `reservedId` | manifest | 使用了保留给内置主题的 ID 前缀 app.musicmate. | 换成你自己的反向域名，例如 `com.yourname.theme.xxx` |
| `missingRequiredToken` | manifest | 缺少必填颜色 Token | 补全 background、surface、textPrimary、textSecondary、accent，注意键名大小写 |
| `invalidToken` | manifest | 必填颜色 Token 不是合法的 #RRGGBB / #RRGGBBAA | 改成以 `#` 开头的 6 位或 8 位十六进制颜色 |
| `assetMissing` | 资源 | manifest 引用的资源文件在包内不存在 | 检查路径拼写和大小写，确认文件放进了 `assets/` |
| `assetInvalidImage` | 资源 | 图片文件头可识别，但内容损坏或无法解析 | 用图片工具重新导出 |
| `assetTooLarge` | 资源 | 图片尺寸超过 4096 × 4096 像素 | 缩小到 4096 以内，背景图建议 2048 |
| `embeddedURL` | manifest | manifest 中包含 URL | 删掉网址，包括作者主页；不要写 `$schema` |

## 15. 警告码对照表

警告不影响导入，但说明某些写法没有按预期生效。“谁会报”一列中，标“仅工具”的警告只有校验工具会报，App 导入时不提示。

| 警告码 | 含义 | 谁会报 | 怎么处理 |
| --- | --- | --- | --- |
| `unknownField` | 未知字段，App 会忽略（兼容风险） | App 与工具 | 检查拼写（键名区分大小写）；为新版本写的字段在旧版 App 上不会生效 |
| `valueClamped` | 数值越界，App 会钳制到允许范围 | App 与工具 | 把数值改到范围内 |
| `invalidOptionalValue` | 可选字段类型或取值无效，App 会忽略并使用默认值 | App 与工具 | 按第 4 节修正类型或取值 |
| `unknownLayoutId` | 未知 layoutId，App 回退为 classic | App 与工具 | 改为 `classic` 或 `vinyl` |
| `unknownAppIconId` | suggestedAppIconId 不是预置图标，App 不会切换图标 | App 与工具 | 改为 `default`、`noir`、`vinyl`、`neon` 之一，或者删掉这个字段 |
| `darkTokensIgnored` | appearance 不是 auto，darkTokens 不生效 | App 与工具 | 改成 `auto`，或者删掉 darkTokens |
| `contrastFallback` | 对比度不足，该颜色 Token 会被回退 | App 与工具 | 按第 5 节调整颜色 |
| `contrastUnresolved` | 回退为黑/白后仍未达到对比度要求 | App 与工具 | 拉近 background 与 surface 的明暗 |
| `assetUnused` | （仅工具检查）assets/ 中有未被 manifest 引用的图片，白白增大包体 | 仅工具 | 删掉没用到的图片 |
| `assetUnusedByLayout` | （仅工具检查）资源在当前布局下不会显示 | 仅工具 | 非 vinyl 布局请删掉 vinylDisc |
| `vinylDiscNotSquare` | （仅工具检查）唱片图不是正方形 | 仅工具 | 把唱片图裁成正方形 |
| `nonAsciiPath` | （仅工具检查）文件名含非 ASCII 字符，不同系统的 Unicode 规范化可能导致找不到资源 | 仅工具 | 文件名改用小写字母、数字、`-` 和 `_` |

## 附录 A：默认主题颜色

可选颜色缺省时、颜色回退时，以及强制使用主题没有声明的模式时，都会用到 App 内置默认主题的颜色。

| Token | 浅色 | 深色 |
| --- | --- | --- |
| background | `#FFFFFF` | `#000000` |
| surface | `#F2F2F7` | `#1C1C1E` |
| surfaceSecondary | `#E5E5EA` | `#2C2C2E` |
| textPrimary | `#000000` | `#FFFFFF` |
| textSecondary | `#6C6C70` | `#AEAEB2` |
| accent | `#5856D6` | `#7D7AFF` |
| progress | `#5856D6` | `#7D7AFF` |
| separator | `#C6C6C8` | `#38383A` |
| danger | `#D70015` | `#FF453A` |
| onAccent | `#FFFFFF` | `#000000` |

这张表必须和 App 内置默认主题、`tools/themekit.py` 中的 `DEFAULT_THEME_COLORS` 保持一致，修改任何一处都要同步另外两处。

## 附录 B：单位与计数

- 1 KB = 1024 字节，1 MB = 1024 KB = 1,048,576 字节。由此：
  - 20 MB = 20,971,520 字节；
  - 60 MB = 62,914,560 字节；
  - 256 KB = 262,144 字节。
- 字符数按 Unicode 码位计。适用于：id ≤ 100、name ≤ 40、author ≤ 60、description ≤ 200。
- 圆角、间距、字间距、阴影半径、边框宽度的单位都是 pt；`motion.duration` 的单位是秒。
- opacity、shadowOpacity、intensity、focus 都是 0–1 的比例。
- 颜色 `#RRGGBBAA` 中的透明度 `AA` 写在最后。

## 附录 C：实现约定（v1 文档未写明之处）

`docs/dev/theme-manifest-v1.md` 没有写明以下细节。工具已按这里的约定实现，App 端的 ThemeValidator 也要保持一致。

**解析与字段**

1. **长度**按 Unicode 标量计数。Swift 端用 `unicodeScalars.count`，不能用 `String.count`。
2. **schemaVersion**：
   - 必须是 JSON 整数，`1.0`、`"1"`、`true` 都不行；
   - 最先检查；大于 1 时直接报 `unsupportedSchemaVersion`，不再做后续的 manifest 检查。
3. **正则匹配**：id 和版本号的正则都要完整匹配，只认 ASCII 字母和数字。版本号按段比较数字大小。
4. **保留前缀** `app.musicmate.` 不区分大小写，并且先于 id 格式检查。
5. **网址检查**：
   - 范围覆盖 manifest 里所有字符串值和键名；
   - 规则是下面的正则，不区分大小写，在字符串中搜索任意位置：

   ```
   [a-z][a-z0-9+.\-]*://|(?<![a-z0-9])(?:data:(?:[a-z]+/[a-z0-9.+\-]+)?[;,]|javascript:|vbscript:)
   ```
6. **JSON 解析**：
   - UTF-8 BOM 可以容忍，会给出提示；
   - 重复键、`NaN`、`Infinity`、无效的 UTF-8、孤立代理项都报 `manifestInvalid`。

**包结构与安全**

7. **外层文件夹**可以是任意名字（v1 写的是“同名”）。判定条件是：包里只有一个顶层文件夹，而且它里面有 manifest.json。根目录有 manifest.json 时，优先把根目录当作主题根目录。
8. **被忽略的条目**（`__MACOSX/` 和 `.DS_Store`）同样要解压和计数，计入条目数与展开大小。
9. **zip bomb 与损坏包**：
   - 条目数据区互相重叠时报 `zipBomb`；
   - 本地文件头与中央目录不一致时报 `corruptArchive`，比较的是按字节的文件名和压缩方法。
10. **20 MB 上限**只看文件大小，超过就直接拒绝。展开大小要边解压边累计，超过 60 MB 或触发 zip bomb 条件时立即停止。全部安全检查都在写入磁盘之前完成。
11. **`._*` 文件**：在 `__MACOSX/` 之外出现时，按非图片文件报 `disallowedFile`。工具在检查源目录时忽略它们，打包时排除它们。
12. **资源路径**：
    - manifest 里不在 `assets/` 下的资源路径报 `unsafePath`；
    - 引用区分大小写；
    - 包内只差大小写的重名报 `unsafePath`。

**颜色与图片**

13. **默认值**：background 和 texture 的 opacity 默认都是 1.0。
14. **darkTokens 继承 tokens**，深色模式的取色顺序见 4.4。darkTokens 里出现非颜色键时报 `invalidOptionalValue`。
15. **对比度计算**：
    - sRGB 线性化的阈值是 0.04045；
    - alpha 混合在 sRGB 编码值上进行，中间不取整；
    - 和最低要求比较时用未取整的比值；
    - `#RRGGBBAA` 中的 alpha 在最后；
    - 黑、白对比度相同时选白；
    - 回退顺序固定，见 5.3；
    - 必填颜色有错时不做可读性检查。
16. **背景裁切**检查的屏幕比例是 1:2.17、2.17:1、1:1.4、1.4:1，安全区取四者可见范围的交集。
17. **图片检查**：
    - HEIC 只检查文件头的 `ftyp` 品牌，不接受 AVIF；
    - PNG、JPEG、WebP 在装了 Pillow 时会完整解码；
    - 动画帧不检查。

以下显示效果 v1 文档没有写明，App 1.0 的实际做法如下：

- 主题没有声明的模式被强制使用时：装饰图和唱片图照常显示，只去掉背景图和纹理（见第 6 节）；
- 各图层的叠放顺序：background 颜色 → 背景图 → 纹理 → 装饰图 → 界面内容，前三层铺到安全区以外，装饰图留在内容区（见 7.4）；
- 纹理平铺的尺寸：按 @2x 平铺，图片 2 像素对应 1 pt；长边超过 1024 像素时先等比缩小（见 7.4）；
- 装饰图的位置：由布局模板给出方位，在内容区内宽不超过 50%、高不超过 35% 的框里等比显示；只在正在播放页（含主题预览里的示例播放页）显示，classic 与 vinyl 都是 compact 右上、wide 左下、halfFold 上下分屏时右上 / 左右分屏时左下（vinyl 中落在唱片后方一侧）；
- 唱片图的旋转方式和中心标签区大小：播放时 8 秒一圈匀速旋转，暂停时停在当前角度、继续播放时接着转；减弱动态效果、motionPreset 为 none 或主题预览（示例内容）时不转；封面盖住中心直径 40% 的区域，随唱片一起转；
- 没有 preview 时缩略图怎么生成：用主题 Token 实时画迷你“正在播放”示意（见 7.5）；
- dynamicArtworkColors 的取色方式：App 1.0 取 Apple Music 提供的封面背景色（示例封面取渐变主色），只作用于正在播放页（含主题预览里的示例播放页）；封面接近灰色或取不到颜色时不调整。
