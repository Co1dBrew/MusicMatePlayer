# 主题导入验收夹具

> 本目录由 `tools/make_theme_fixtures.py` 生成，**不要手改**；要改请改脚本后重新生成。
> 夹具里的图片全部由程序生成（抽象色块、同心圆、噪点），不含任何真实专辑封面或商标。

用于手工验收和自动化测试主题导入（PRD FR-TH-04，E2E-02、03、05、15）。每个夹具只制造**一个**问题，
App 给出的错误或提示应与下表的错误码 / 警告码一一对应；错误码的中文说明见 `ThemeSpec/README.md` 的“错误码对照表”。

- 文件名前缀：`valid-` 有效；`warn-` 可以导入但有警告；`err-` 必须拒绝导入。
- 除特别说明外，夹具都基于同一个最小有效主题：深色、classic、Noir 配色、只有一张 180×390 的程序生成预览图，
  `id` 为 `com.example.fixture.<名字>`，名称为“夹具：……”，导入后容易认出来。
- `expected.json` 是下表的机器可读版本（文件名、预期结果、错误码、警告码、E2E 用例），供 Swift 端 ThemeValidator 的测试直接读取。

## 生成与校验

```bash
python3 tools/make_theme_fixtures.py                  # 重新生成本目录（输出可复现，逐字节相同）
python3 tools/make_theme_fixtures.py --verify         # 生成后逐个运行 validate_theme.py，核对结果
python3 tools/make_theme_fixtures.py --with-oversize  # 另外生成约 22 MB 的超大包（不要提交，已在 .gitignore）
python3 tools/validate_theme.py ThemeSpec/fixtures/err-zip-bomb.mtheme          # 查看单个夹具的报告
python3 tools/validate_theme.py --json ThemeSpec/fixtures/err-zip-bomb.mtheme   # 机器可读结果
```

`--verify` 的判定标准：退出码（有错误为 1，否则为 0），以及错误码集合、警告码集合都与下表**完全一致**。

## 夹具一览

| 文件 | 内容 / 构造 | 预期结果 | 错误码（⚠ 为警告码） | 对应用例 |
| --- | --- | --- | --- | --- |
| `valid-noir.mtheme` | 示例主题 Noir 的打包结果，与 `ThemeSpec/dist/Noir.mtheme` 逐字节相同 | 可导入 | — | E2E-02 |
| `valid-wrapped-folder.mtheme` | 内容套在外层文件夹 `Wrapped/` 里，带目录条目、`.DS_Store` 和 `__MACOSX/` 资源分叉（Finder“压缩”的常见产物） | 可导入 | — | E2E-02 |
| `warn-low-contrast.mtheme` | auto 主题；浅色、深色两套颜色里正文、次级文字、强调色与背景的对比度都不达标 | 可导入，有警告 | ⚠ `contrastFallback` | E2E-15 |
| `warn-unknown-icon-id.mtheme` | `suggestedAppIconId` 为不存在的 `sunset` | 可导入，有警告 | ⚠ `unknownAppIconId` | E2E-05 |
| `warn-unknown-layout.mtheme` | `layoutId` 为 1.0 不认识的 `minimal` | 可导入，有警告 | ⚠ `unknownLayoutId` | —（FR-TH-01：布局回退 classic） |
| `err-corrupt-truncated.mtheme` | valid-noir.mtheme 截掉后 40%（中央目录丢失） | 拒绝导入 | `corruptArchive` | E2E-03（损坏包） |
| `err-schema-v2.mtheme` | `schemaVersion` 为 2 | 拒绝导入 | `unsupportedSchemaVersion` | E2E-03（不兼容包） |
| `err-min-app-version.mtheme` | `minAppVersion` 为 `99.0.0` | 拒绝导入 | `appVersionTooLow` | E2E-03（不兼容包） |
| `err-path-traversal.mtheme` | 含条目 `../evil.png` | 拒绝导入 | `unsafePath` | E2E-03（扩展：安全） |
| `err-symlink.mtheme` | `assets/link.png` 是指向 `/etc/passwd` 的符号链接（manifest 没有引用它） | 拒绝导入 | `symlinkNotAllowed` | E2E-03（扩展：安全） |
| `err-zip-bomb.mtheme` | `assets/bomb.png` 展开 32 MB，压缩后约 32 KB（压缩比约 1000:1） | 拒绝导入 | `zipBomb` | E2E-03（扩展：安全） |
| `err-expanded-too-large.mtheme` | 72 个各 900,000 字节的条目：单个 < 1 MB，不算 zip bomb；累计展开约 61.8 MB | 拒绝导入 | `expandedTooLarge` | E2E-03（扩展：安全） |
| `err-too-many-entries.mtheme` | 300 个条目（manifest、预览图和 298 张 8×8 小图） | 拒绝导入 | `tooManyEntries` | E2E-03（扩展：安全） |
| `err-encrypted-entry.mtheme` | 多出的 `assets/extra.png` 用 ZipCrypto 加密（密码 `fixture`，manifest 没有引用它） | 拒绝导入 | `encryptedEntry` | E2E-03（扩展：安全） |
| `err-script-file.mtheme` | 带 `assets/effect.js` 和根目录的 `install.sh` | 拒绝导入 | `disallowedFile` | E2E-03（扩展：安全） |
| `err-embedded-url.mtheme` | `description` 里写了 `https://example.com/themes` | 拒绝导入 | `embeddedURL` | E2E-03（扩展：安全） |
| `err-reserved-id.mtheme` | `id` 为保留前缀的 `app.musicmate.theme.fake` | 拒绝导入 | `reservedId` | E2E-03（扩展：安全） |
| `err-manifest-missing.mtheme` | 只有 `assets/preview.png`，没有 manifest.json | 拒绝导入 | `manifestMissing` | E2E-03（扩展：内容） |
| `err-manifest-invalid.mtheme` | manifest.json 最后一个字段后面多一个逗号（JSON 语法错误） | 拒绝导入 | `manifestInvalid` | E2E-03（扩展：内容） |
| `err-missing-required-token.mtheme` | `tokens` 缺少必填的 `textSecondary` | 拒绝导入 | `missingRequiredToken` | E2E-03（扩展：内容） |
| `err-invalid-token.mtheme` | `tokens.accent` 为 `gold`（不是 #RRGGBB / #RRGGBBAA） | 拒绝导入 | `invalidToken` | E2E-03（扩展：内容） |
| `err-missing-asset.mtheme` | `assets.background` 引用的 `assets/background.webp` 不在包里 | 拒绝导入 | `assetMissing` | E2E-03（扩展：内容） |
| `err-invalid-image.mtheme` | `assets/preview.png` 只保留前一半字节（文件头完好，像素数据截断） | 拒绝导入 | `assetInvalidImage` | E2E-03（扩展：内容） |
| `err-oversize-image.mtheme` | 背景图 `assets/background.png` 为 5000×5000（1 位同心圆图，文件本身只有约 130 KB） | 拒绝导入 | `assetTooLarge` | E2E-03（扩展：内容） |
| `err-archive-too-large.mtheme` | 约 22 MB：一张 2700×2700 的随机噪点 PNG，存储不压缩。**默认不生成**，加 `--with-oversize`；不要提交 | 拒绝导入 | `archiveTooLarge` | E2E-03（超大包） |

## App 侧的预期表现

- `valid-*`：能导入、预览、应用；播放不中断，各页面外观一致（E2E-02）。`valid-wrapped-folder` 里的 `.DS_Store`、
  `__MACOSX/` 被忽略，不报错；外层文件夹被识别为主题根目录。
- `warn-low-contrast`：可以导入；不达标的颜色 Token 回退为默认主题同模式的值（仍不达标时改用黑 / 白中对比度更高者），
  并提示用户哪些颜色被替换，文字保持可读（E2E-15）。
- `warn-unknown-icon-id`：主题照常应用；App 图标保持原样，并提示“主题建议的图标不存在”（E2E-05）。
- `warn-unknown-layout`：主题照常应用；“正在播放”页回退为 classic 布局并提示。
- `err-*`：拒绝导入，给出与错误码对应的清晰中文说明；当前主题、播放状态、已导入的主题列表都不变（E2E-03）。
  安全类错误（路径穿越、符号链接、zip bomb、展开过大、加密、脚本）必须在**解压到磁盘之前**判定，不能先解压再检查。
- `err-archive-too-large`：应在读取内容之前、仅凭文件大小就拒绝。

## 构造细节（给写 Swift 校验器的人）

- `err-zip-bomb`：单个条目实际展开超过 `max(1 MB, 100 × 压缩后大小)` 即判 zip bomb；要边解压边数字节，不能相信头部声明的大小。
- `err-expanded-too-large`：每个条目都不算 zip bomb（展开 < 1 MB），但累计实际展开超过 60 MB。
- `err-too-many-entries`：条目数按 ZIP 中央目录计（目录条目、`__MACOSX/`、`.DS_Store` 都算），上限 256。
- `err-encrypted-entry`：是真正的 ZipCrypto 加密条目（通用位标志 bit 0 = 1），本地文件头和中央目录里都有标志。
  该条目没有被 manifest 引用，所以唯一的错误是 `encryptedEntry`；被引用时 `validate_theme.py` 还会多报一个 `assetMissing`。
- `err-symlink`：符号链接按中央目录的外部属性（Unix 模式 `S_IFLNK`）识别，与运行平台无关；同样没有被 manifest 引用。
- `err-path-traversal`：任何 `..` 段、绝对路径、盘符、反斜杠、空段都算 `unsafePath`。
- `err-invalid-image`：PNG 文件头和尺寸完好，像素数据被截断，只有完整解码才能发现。
- `err-oversize-image`：只读文件头就能判定（5000×5000 > 4096×4096），不需要解码像素。
- `err-script-file`：脚本 / 可执行文件按扩展名和文件头（`#!`、Mach-O、ELF 等）识别，不论放在哪里都拒绝。
