# 主题包 manifest v1 设计决定（开发内部，权威定义；对外规范见 ThemeSpec/）

Swift 实现（Core 包 C2/C3）与 Python 工具（tools/）都必须按本文实现，两边规则一致。

## 根字段

| 字段 | 类型 | 必填 | 规则 |
| --- | --- | --- | --- |
| schemaVersion | int | 是 | App 支持 1；大于 1 拒绝导入（不兼容主版本） |
| id | string | 是 | 反向域名 `^[a-z0-9]+(\.[a-z0-9-]+){2,}$`，≤ 100 字符；`app.musicmate.` 前缀保留给内置主题，导入时拒绝 |
| name | string | 是 | 1–40 字符 |
| author | string | 否 | ≤ 60 字符 |
| description | string | 否 | ≤ 200 字符 |
| version | string | 是 | `^\d+\.\d+\.\d+$` |
| minAppVersion | string | 否 | 同上格式；大于 App 版本拒绝导入 |
| layoutId | string | 否 | `classic`（默认）/ `vinyl`；未知值不拒绝，回退 classic 并给警告 |
| appearance | string | 否 | `light` / `dark` / `auto`（默认 auto） |
| tokens | object | 是 | 见下 |
| darkTokens | object | 否 | 仅颜色键，appearance=auto 时作为深色模式的覆盖值 |
| assets | object | 否 | 见下 |
| motionPreset | string | 否 | `none` / `subtle`（默认）/ `lively` |
| motion | object | 否 | `intensity` 0–1（默认 0.5）、`duration` 0.1–1.0 秒（默认 0.35） |
| dynamicArtworkColors | bool | 否 | 默认 false |
| suggestedAppIconId | string | 否 | 预置图标 ID：`default` / `noir` / `vinyl` / `neon`；不在列表内不报错，只警告且不切换图标 |

未知根字段：忽略并记一条"兼容风险"警告，不拒绝。

## tokens（扁平键，与 PRD 6.1 示例兼容）

颜色（`#RRGGBB` 或 `#RRGGBBAA`）：
- 必填：`background`、`surface`、`textPrimary`、`textSecondary`、`accent`
- 可选：`surfaceSecondary`、`progress`、`separator`、`danger`、`onAccent`（缺省时从默认主题同模式取；`onAccent` 缺省时取黑/白中与 accent 对比度更高者）

字体（只能用系统字体，不接受字体文件）：
- `fontDesign`：`default` / `serif` / `rounded` / `monospaced`
- `fontScale`：0.85–1.25（默认 1.0，叠加在 Dynamic Type 之上）
- `titleWeight`、`bodyWeight`：`regular` / `medium` / `semibold` / `bold` / `heavy`
- `letterSpacing`：-0.5–2.0 pt（默认 0）

形状与布局：
- `cornerRadius` 0–32（默认 14）、`artworkRadius` 0–40（默认 12）、`borderWidth` 0–4（默认 0）
- `shadowRadius` 0–30（默认 10）、`shadowOpacity` 0–0.6（默认 0.25）、`spacing` 8–24（默认 16）
- `artworkScale` 0.6–1.0（正在播放页封面占可用宽度比例，默认 0.85）
- `miniPlayerStyle`：`floating` / `docked`（默认 floating）

数值越界：钳制到范围内并警告，不拒绝。类型错误（如颜色不是合法 hex）：必填颜色 → 拒绝；可选键 → 忽略并警告。

## assets

```json
"assets": {
  "background": { "path": "assets/background.webp", "focus": [0.5, 0.4], "opacity": 1.0 },
  "texture":    { "path": "assets/texture.png", "opacity": 0.15 },
  "decoration": { "path": "assets/decoration.png" },
  "vinylDisc":  { "path": "assets/vinyl.png" },
  "preview": "assets/preview.webp"
}
```
- 路径必须是包内相对路径，位于 `assets/` 下；引用的文件必须存在
- `focus` 为 [x, y]，各 0–1（默认 [0.5, 0.5]）；背景按 cover 铺满，以 focus 为裁切中心
- 图片格式 PNG / JPEG / WebP / HEIC，按文件头识别（不信扩展名）；单张 ≤ 4096×4096 像素
- `vinylDisc` 只在 vinyl 布局使用（播放组件图像，只替换图形，触控区和无障碍标签由 App 固定）

## 外观模式解析

有效模式 = 用户策略（跟随系统 / 强制浅 / 强制深）；策略为"跟随系统"且主题 appearance 为 light/dark 时，按主题声明的模式渲染。
主题缺少有效模式的颜色时（例如 dark-only 主题被强制浅色）：颜色 Token 全部取默认主题同模式的值，背景/纹理图片不显示，形状与字体 Token 仍生效，并给出提示。

## 可读性校验（ThemeValidator 第二步，不拒绝，只回退并提示）

对每个已声明的模式检查（WCAG 2.x 相对亮度对比度，带 alpha 的颜色先与其下层背景混合）：
- 正文 ≥ 4.5：textPrimary/background、textPrimary/surface、onAccent/accent
- 次级文字与控件 ≥ 3.0：textSecondary/background、textSecondary/surface、accent/background、progress/background、danger/background

不达标的前景 Token 回退为默认主题同模式的值；仍不达标则取黑/白中对比度更高者。每次回退记录（模式、Token、原值、新值、对比度）供 UI 提示与诊断。

## 安全校验（第一步，不通过即拒绝导入）

- 压缩包 ≤ 20 MB；展开后总大小 ≤ 60 MB（按实际解出字节计，不信头部声明）；文件数 ≤ 256；单个条目压缩比 > 100:1 且展开 > 1 MB 视为 zip bomb
- 拒绝：`../` 与任何 `..` 段、绝对路径、反斜杠路径、符号链接、加密条目；忽略 `__MACOSX/`、`.DS_Store`
- 根目录必须有 `manifest.json`（允许整包外面多套一层同名文件夹，例如 Noir/manifest.json）；manifest ≤ 256 KB，UTF-8 JSON
- 只允许 `manifest.json` 与 `assets/` 下的图片文件；出现可执行文件、脚本（.js/.swift/.py/.sh/二进制 Mach-O 等）或其他类型文件 → 拒绝
- manifest 中出现 `http://`、`https://` 等 URL 字符串 → 拒绝（禁止内嵌 URL 拉取）

## 错误码（Swift 与 Python 一致，便于文档对照）

`archiveTooLarge`、`expandedTooLarge`、`tooManyEntries`、`zipBomb`、`unsafePath`、`symlinkNotAllowed`、`encryptedEntry`、`disallowedFile`、`corruptArchive`、`manifestMissing`、`manifestInvalid`、`unsupportedSchemaVersion`、`appVersionTooLow`、`reservedId`、`missingRequiredToken`、`invalidToken`、`assetMissing`、`assetInvalidImage`、`assetTooLarge`、`embeddedURL`
