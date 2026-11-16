# 主题系统开发指南

写给要修改主题系统的工程师：主题系统由哪些部分组成，“应用主题”和“导入主题”两条主流程怎么走，各种回退在哪里实现，数据存在哪里，怎么加内置主题和布局模板，以及怎么测试。

- 类型名、职责与边界的权威定义在 [`docs/dev/ARCHITECTURE.md`](../dev/ARCHITECTURE.md) 第 4、5 节；manifest 规则的权威定义在 [`docs/dev/theme-manifest-v1.md`](../dev/theme-manifest-v1.md)。本文和它们不一致时以它们为准，并请顺手改正本文。
- 面向主题作者的规范：[`ThemeSpec/README.md`](../../ThemeSpec/README.md)；作者上手教程：[`creator-quickstart.md`](creator-quickstart.md)。

## 1. 组成

### 1.1 Core（`Packages/MusicMateCore/Sources/MusicMateCore/Theme/`，纯 Swift，不依赖 UI）

| 类型 | 文件 | 职责 |
| --- | --- | --- |
| `ThemeManifest`、`ThemeTokens` 等 | `ThemeManifest.swift`、`ThemeTokens.swift`（含 `ThemeLayoutID`） | manifest 的数据模型 |
| `ThemeManifestParser` | `ThemeManifestParser.swift`（严格 JSON 在 `StrictJSON.swift`） | 解析与字段校验，产出 manifest 和错误、警告；规则与 `tools/themekit.py` 一一对应 |
| `ThemeValidator` | `ThemeValidator.swift` | 可读性检查：补齐可选颜色、按 ThemeSpec 第 5 节做对比度回退（`checkReadability`、`evaluate(mode:declared:)`） |
| `ThemeResolver` | `ThemeResolver.swift` | 外观解析：`effectiveMode`，以及 `resolve(_:policy:systemIsDark:)` / `resolve(_:mode:)` → `ResolvedThemeTokens`（带 `usedModeFallback`、`contrastFallbacks`） |
| `ThemePackageInspector` | `Package/ThemePackageInspector.swift`，另有 `ThemeImageInspector`、`ThemePackageDiagnosis`；ZIP 读取在 `Archive/ZipCentralDirectory.swift`、`Archive/Inflater.swift` | 导入第一步：安全解包与包级校验，全部检查通过后才写入暂存目录 |
| `ThemeLibrary` | `Library/ThemeLibrary.swift`、`Library/ThemeLibraryModels.swift` | 已导入主题的本地库：扫描、准备导入、提交（安装 / 替换 / 另存为副本）、丢弃、删除、重命名 |
| `ThemeDefinition` | `ThemeDefinition.swift` | manifest + 来源（内置 / 导入）+ 包目录，App 里各处传的都是它 |
| `DefaultTheme` | `DefaultTheme.swift` | 默认主题 `app.musicmate.default` 及其颜色，所有回退的目标 |

### 1.2 App（`MusicMate/`）

| 类型 | 位置 | 职责 |
| --- | --- | --- |
| `ThemeStore` | `Services/Theme/ThemeStore.swift` | 唯一的外观状态源：主题列表（内置 + 已导入）、当前主题、外观模式、图标设置；`apply(themeID:)`、`resolvedTokens`、`register(installed:)`、`enforceEntitlement(isPro:)`；持久化 `ActiveAppearance` |
| `BuiltInThemes` | `Services/Theme/BuiltInThemes.swift` | 5 套内置主题，用 Swift 代码定义 |
| `ThemeImportCoordinator` | `Services/Theme/ThemeImportCoordinator.swift` | 导入流程的状态机、已导入主题的重命名和删除、处理 `.onOpenURL` 打开的 `.mtheme`；每次改动后把主题库同步给 `ThemeStore.register(installed:)` |
| `Theme`、`ThemeMotion` | `DesignSystem/Theme.swift` | 视图拿到的主题值（`@Environment(\.theme)`）：颜色、字体、形状、动效、layoutId、图片、`usedModeFallback` |
| `.themeRoot(_:)`、`ThemeColorSchemePolicy` | `DesignSystem/ThemeRoot.swift` | 在根视图上解析 Token、决定配色方案，注入 `Theme` 并设 `.tint(accent)` |
| `.themedBackground(decoration:)` | `DesignSystem/ThemedBackground.swift` | 页面背景图层：background 颜色 → 背景图 → 纹理 → 装饰图 |
| `ThemeImageView`、`ThemeImageLoader`、`ThemeImageLayout` | `DesignSystem/ThemeImage.swift` | 主题图片：后台用 ImageIO 降采样并缓存；cover / fit / tile 三种填充 |
| 其他组件 | `DesignSystem/` 下的 `ThemeTypography.swift`、`ThemedComponents.swift`、`ArtworkView.swift`、`ThemeSwatchView.swift` | `.themedFont`、`.themedCard`、按钮样式、占位封面、色样 |
| `AppIconManager` | `Services/Icons/AppIconManager.swift` | 备用图标；接管 `ThemeStore.onThemeApplied`，实现“图标跟随主题” |
| `EntitlementStore`、`ProFeature` | `Services/Store/` | Pro 状态与门控。和主题相关的是 `importThemes`、`premiumThemes`、`alternateIcons` |
| 界面 | `Features/Themes/` | `ThemeCenterView`（主题中心，从 设置 > 外观 > 主题 推入：`SettingsRoute.themeCenter`）、`ThemeCardView` / `ThemeThumbnailView`（卡片与缩略图）、`ThemePreviewView`（预览）、`ThemeImportSheet`（导入面板，经 `.themeImportPresenter()` 挂在根视图）、`ThemeCardState`（卡片状态与文案）、`ThemeDemoScreen`（截图钩子） |

装配都在 `App/AppEnvironment.swift`：`themes`、`themeLibrary`（`ThemeLibrary?`，目录不可用时为 nil）、`themeImport`、`icons`、`entitlements` 各只有一份，切换主题不会重建它们。

改代码时不要破坏这些边界：

- `ThemeStore` 不读 Pro 状态。门控由调用方做：`ThemeStore.isLocked(_:isPro:)`（Pro 内置主题与全部导入主题需要 Pro）、`entitlements.isUnlocked(_:)`、`ProLockedButton`。
- `ThemeStore`、`ThemeImportCoordinator` 不持有、不调用 `PlayerCoordinator`；播放链路不引用 `EntitlementStore`。
- 页面不硬编码颜色和字体，一律从 `@Environment(\.theme)` 取。
- 权益“已确定 / 变化”的回调在 `AppEnvironment.init` 里只有一个，主题和图标的 Pro 回退都加在这个回调里。`ThemeStore.onThemeApplied` 只给 AppIconManager 用，不要另设，否则会顶掉图标联动。

## 2. “应用主题”流程

```mermaid
sequenceDiagram
    actor U as 用户
    participant V as ThemePreviewView
    participant S as ThemeStore
    participant I as AppIconManager
    participant R as ThemeRoot（根视图）
    U->>V: 点“应用”
    alt 卡片状态 isLocked（需要 Pro 且未解锁）
        V-->>U: 弹出购买页 ProView
    else 可用
        V->>S: apply(themeID:)
        S->>S: 更新当前主题，保存 ActiveAppearance
        S-->>I: onThemeApplied（只在 apply 成功时）
        I->>I: 图标跟随已打开、建议图标是预置图标且已解锁 → setIcon(id:)；否则设 followNotice
        S-->>R: @Observable 状态变化
        R->>R: resolvedTokens(systemIsDark:) → ThemeResolver → Theme
        R-->>U: 整个界面换肤（导航、滚动位置不变，不触发播放命令）
    end
```

1. 预览页（或导入完成后的“立即应用”）先判断门控，未解锁时弹购买页。
2. `ThemeStore.apply(themeID:)`：ID 未知时回退到默认主题、记日志并返回 false；成功时更新当前主题并保存 `ActiveAppearance`。
3. `onThemeApplied` 触发 AppIconManager 的“图标跟随主题”：用户打开了跟随、主题的 `suggestedAppIconId` 是预置图标且已解锁时才切换（操作排队执行，系统可能弹确认）。主题应用不等待、也不依赖图标结果；没换图标的原因放在 `icons.followNotice`，主题中心可以在应用后展示。
4. `.themeRoot(themes)` 观察到变化，重新计算 `resolvedTokens(systemIsDark:)`，把新的 `Theme` 注入环境，所有页面随之重绘。

预览其他主题不改全局：用 `themes.resolvedTokens(for:systemIsDark:)` 算出 Token，再用 `Theme(tokens:packageDirectory:)` 注入局部环境。

## 3. “导入主题”流程

```mermaid
sequenceDiagram
    actor U as 用户
    participant UI as 主题中心 / 导入面板
    participant C as ThemeImportCoordinator
    participant L as ThemeLibrary（后台）
    participant P as ThemePackageInspector
    participant S as ThemeStore
    U->>UI: “导入主题包”选文件，或从“文件”App、隔空投送打开 .mtheme
    UI->>C: beginImport(from:) / handleIncomingURL(_:)
    opt 未解锁 importThemes
        C-->>UI: phase = requiresPro（不读文件）→ 购买页
        UI->>C: 购买成功后 resumeAfterUnlock()
    end
    C->>C: phase = inspecting(fileName:)
    C->>L: prepareImport(from:sourceFileName:)（@concurrent）
    L->>P: inspect(packageAt:appVersion:stagingDirectory:)
    P->>P: 大小与条目 → 解压校验 → 包结构 → 图片 → manifest（ThemeManifestParser）→ 资源引用
    alt 检查失败
        P-->>C: ThemeImportError（没有写盘）
        C-->>UI: phase = failed（中文文案 + 错误码），当前主题与已安装主题不变
    else 检查通过
        P-->>L: 写入 staging/<UUID>/
        L-->>C: ImportPreparation（含同 ID 冲突）
        C-->>UI: phase = awaitingDecision(Review)
        U->>UI: 安装 / 替换 / 另存为副本（取消则丢弃暂存）
        UI->>C: confirm(resolution:)
        C->>L: commit(_:resolution:)（@concurrent，phase = committing）
        L->>L: staging → installed/<id>/（替换时旧目录先移到 backup/<id>/），写 library-meta.json
        C->>L: scan()
        C->>S: register(installed:)
        C-->>UI: phase = finished(Outcome)：“要立即使用这个主题吗？”
        U->>UI: 立即应用
        UI->>C: applyImported() → themes.apply(themeID:)
    end
```

要点：

- `phase` 依次为 `idle` → `inspecting` → `awaitingDecision(Review)` → `committing` → `finished(Outcome)` 或 `failed(Failure)`；未解锁时为 `requiresPro`。界面在 `phase != .idle` 时弹出导入面板，从其他 App 打开的情况也一样。
- 解包、校验、图片解码都在后台（`@concurrent`）进行，主线程只更新 `phase`。`ThemeLibrary` 内部用锁串行化，可在任意线程调用。
- 全部安全检查都在写盘之前完成，只有通过的包才会进入 `staging/<UUID>/`。系统为 `.onOpenURL` 拷进沙盒的副本，检查完（或取消）即删除。
- `Review.resolutions`：没有冲突时为 `[.install]`；已安装同 ID 的主题时（版本相同为 `sameVersion`，不同为 `differentVersion`）为 `[.replace, .saveAsCopy]`。另存为副本会改用新 ID（`<id>-copy`、`<id>-copy-2`……，同时改写暂存目录里 manifest.json 的 id），显示名加“（副本）”。
- `Review.warnings` 已去掉只有工具才报的警告；`contrastFallbacks` 列出对比度回退。
- 重命名只改 `library-meta.json` 里的显示名（去掉首尾空白后 1–40 个 Unicode 标量），不动包里的文件。

## 4. 外观模式解析规则

输入有三样：用户策略 `AppearanceMode`（跟随系统 / 浅色 / 深色，存在 `ActiveAppearance` 里）、主题声明的 `appearance`（auto / light / dark）、系统当前是否为深色。

1. **实际模式**（`ThemeResolver.effectiveMode`）：强制浅色或深色时按策略；跟随系统时，light、dark 主题按自己声明的模式，auto 主题随系统。完整对照表见 ThemeSpec 第 6 节。
2. **取色**：主题声明了这个模式时，浅色取 `tokens`；深色按 `darkTokens` → `tokens` → onAccent 自动计算 → 默认主题深色值的顺序取（只有 auto 主题会用 darkTokens）。然后交给 `ThemeValidator.evaluate` 补齐可选颜色、做对比度回退。主题没有声明这个模式时，走 ※ 回退（见第 5 节第一行）。
3. **配色方案**：`ThemeColorSchemePolicy` 是纯函数，结论与 `effectiveMode` 一致，顺序为强制浅色 / 深色 → 主题声明的单一模式 → 系统。系统值取 `.themeRoot` 上方环境里的 `colorScheme`，只在需要覆盖时才设 `preferredColorScheme`。
4. **动效**：系统打开“减弱动态效果”时，`ThemeMotion` 按 `none` 处理（`isEnabled == false`，`animation == nil`）。唱片旋转等装饰动画先看 `theme.motion.isEnabled`。
5. 对应测试：Core 的 `ThemeResolverTests`；App 的 `ThemeColorSchemePolicyTests`、`ThemeTests`。

## 5. 回退规则

| 情况 | 在哪里处理 | 行为 | 用户看到什么 |
| --- | --- | --- | --- |
| 主题没有声明当前模式（ThemeSpec 第 6 节的 ※，如 dark 主题被强制成浅色） | `ThemeResolver.resolve(_:mode:)` | 颜色整套换成默认主题该模式的值，不和主题自己的颜色混用；去掉背景图与纹理；**装饰图、唱片图保留**；字体、形状、动效与布局照常生效；`usedModeFallback = true`，`contrastFallbacks` 为空 | 预览页提示外观回退 |
| 可选颜色缺省 | `ThemeValidator.evaluate` | 用默认主题同模式的值；onAccent 取黑、白中与 accent 对比度更高的那个 | — |
| 对比度不达标 | `ThemeValidator`（导入时 `checkReadability`，渲染时 `evaluate`） | 按 textPrimary → textSecondary → accent → progress → danger → onAccent 的顺序逐个回退：默认主题的值 → 黑或白 → 仍不达标时出 `contrastUnresolved` | 导入面板和预览页列出回退 |
| 未知 layoutId | `ThemeManifestParser` | 按 classic 显示，出 `unknownLayoutId` 警告 | 导入面板的“注意事项” |
| 建议图标不是预置图标、未解锁或设备不支持 | `AppIconManager` | 不换图标，主题照常应用，设 `followNotice` | 主题中心的提示条 |
| 已安装主题损坏，或与当前 App 不兼容 | `ThemeLibrary.scan()` | 跳过（`skipped` 里带原因），`ThemeImportCoordinator` 记日志 `installed theme skipped`；如果它是当前主题，`register(installed:)` 切回默认主题并保存 | 主题从列表里消失，界面回到默认主题 |
| 启动时 `activeAppearance` 文件损坏，或记录的主题、图标未知 | `ThemeStore` 初始化 | 用默认值；损坏的文件由 `JSONFileStore` 隔离为 `activeAppearance.corrupt-<UTC 时间戳>.json`。选中的是导入主题时，在 `register` 之前先按默认主题渲染，并保留这个选择 | — |
| `apply` 传入未知 ID | `ThemeStore.apply(themeID:)` | 回退默认主题、记日志、返回 false | — |
| Pro 失效（退款、撤销等） | `AppEnvironment.init` 里唯一的权益回调 → `themes.enforceEntitlement(isPro:)`、`icons.enforceEntitlement(isPro:)` | 当前主题需要 Pro 时把它记进 `ActiveAppearance.revertedThemeId`、切回默认主题，并设 `notice = .proThemeRevoked(themeName:)`；当前是备用图标时换回默认图标。恢复 Pro 后（同一个回调传 `isPro: true`：恢复购买、重新购买，或 StoreKit 一时没返回交易后又核对到）会自动还原原来的主题：记下的主题还在、且当前仍是默认主题（用户之后没自己换过）时换回去并撤掉提示条，图标设为跟随主题时经 `onThemeApplied` 一并换回；主题已被删除时只清掉记录，用户自己换主题也会清掉记录。权益还没核对完（`isDetermined == false`）时不调用，避免误回退 | 主题中心的提示条（`dismissNotice()` 关闭） |
| 删除当前主题 | `ThemeImportCoordinator.delete(themeID:)` | 先 `themes.apply(默认主题)`，让“图标跟随主题”把图标换回默认，再删除目录并 `register(installed:)` | 回到默认主题 |
| 导入失败 | `ThemeImportCoordinator` | `phase = failed`，丢弃暂存；当前主题与已安装主题都不变 | 中文原因 + 错误码 |
| 替换中途失败或崩溃 | `ThemeLibrary` | 所有改动都是同一卷内的目录改名。下次初始化时清空 `staging/`，并处理 `backup/` 的残留：已安装目录还在就删除备份，不在就把备份改名回去 | 旧版本仍然可用 |
| 主题库目录不可用 | `AppEnvironment` | `themeLibrary == nil`，`themeImport.isAvailable == false` | 导入入口显示“主题库暂时不可用”，内置主题不受影响 |
| 图片任一边超过 4096 像素 | `ThemeImageLoader` | 不解码（导入时已经会因 `assetTooLarge` 拒绝，这里是兜底） | — |

## 6. 数据存放位置

```
Application Support/MusicMate/
├── Themes/                        ThemeLibrary.defaultRootDirectory()
│   ├── installed/<id>/            已导入的主题，目录名就是主题 ID
│   │   ├── manifest.json
│   │   ├── assets/…
│   │   └── library-meta.json      显示名（重命名后才有）、导入时间、来源文件名、导入时的 version
│   ├── staging/<UUID>/            导入暂存；删除主题时也先改名到 staging/.trash-<UUID> 再删；初始化时清空
│   └── backup/<id>/               替换时旧目录的临时备份；初始化时清理或还原
└── Store/                         JSONFileStore.defaultDirectory()
    └── activeAppearance.json      StoreKey.activeAppearance → ActiveAppearance（当前主题、外观模式、图标设置）
```

- 内置主题不在磁盘上：定义在 `BuiltInThemes.swift`，图片在 `MusicMate/Resources/Assets.xcassets/Themes/`，命名为 `theme-<主题>-<用途>`。
- `Themes/` 只通过 `ThemeLibrary` 读写，同一个根目录只应有一个实例，不要在别处直接改 `installed/`。
- 不是合法 v1 ID 的目录名一律当作不存在，不做转义。

## 7. 主题切换不碰播放

保证：

- 主题切换只换渲染：不触发任何播放命令，不重建 `AppEnvironment` 及其服务，不重建导航与滚动位置。
- `ThemeStore`、`ThemeImportCoordinator` 不持有、不调用 `PlayerCoordinator`。主题系统最多只读播放状态，从不碰引擎实例。
- 播放链路不引用 `EntitlementStore`，所以 Pro 失效引起的主题回退也不会影响播放。

对应测试：`MusicMateTests/Theme/ThemeSwitchPlaybackTests.swift` 的 `switchingThemesNeverTouchesPlayback`（E2E-02 的逻辑部分，在 `DEBUG_PANEL` 下用 `MockPlaybackEngine`）。播放中依次注册导入主题、预览、应用，再连续切换全部主题、外观策略、Pro 失效回退和强制默认主题，断言播放器对外可见的全部状态（队列、当前曲目、状态、进度、重复与随机、错误）以及引擎状态和进度完全不变，引擎没有收到任何命令（没有状态回调）。

改主题相关代码时注意：

- 不要在根视图或导航容器上加随主题变化的 `.id(...)`，那会重建视图树，丢掉导航与滚动位置。
- 以后的主题功能（例如按封面取色）需要播放信息时，只读 `PlayerCoordinator` 的状态，不调用它的命令，并把新路径加进上面的测试。

## 8. 新增一个内置主题

1. **定义**（`MusicMate/Services/Theme/BuiltInThemes.swift`）：
   - 加 ID 常量 `app.musicmate.<名称>`。这个前缀只留给内置主题，导入的包用它会报 `reservedId`。
   - 仿照现有主题写 `static let <名称> = ThemeDefinition(manifest: ThemeManifest(...))`：每个声明的模式都用 `colors(...)` 写全 10 个颜色，不靠默认主题补齐；图片用 `.bundleAsset(...)`，名字由 `assetName("<名称>", "<用途>")` 生成；设好是否 Pro（`isPremium`）、`layoutId`、`appearance` 和 `suggestedAppIconId`（只能用预置图标）。
   - 加进 `all`。主题中心按它的顺序显示，免费主题在前。
2. **图片**：在 `tools/gen_builtin_theme_assets.py` 里加新主题的绘制代码，运行 `python3 tools/gen_builtin_theme_assets.py`（需要 Pillow），输出到 `MusicMate/Resources/Assets.xcassets/Themes/theme-<名称>-<用途>.imageset/`。要求同 ThemeSpec 第 7 节：背景 2048×2048 正方形，纹理 512×512 无缝，唱片 1024×1024；只用抽象图形，不含照片、真实封面、文字和商标；背景图的明暗贴近该主题的 background。
3. **测试**（`MusicMateTests/Theme/BuiltInThemesTests.swift`）：
   - 对 `BuiltInThemes.all` 参数化的用例会自动覆盖新主题：`readabilityHasZeroFallbacks`（零回退：内置主题在每个声明的模式里都不允许任何对比度回退）、`tokensWithinSpecRanges`、`bundleAssetsExistInAssetCatalog`。
   - 需要手动更新期望的用例：`fiveThemesWithUniqueReservedIDsInFixedOrder`（数量与顺序）、`freeAndProFlags`、`layoutsAppearancesTypographyAndIcons`。新主题用 vinyl 布局时，照 `vinylDiscIsSquare` 补上唱片图的检查。
   - 运行：`scripts/test-app.sh -only-testing:MusicMateTests/BuiltInThemesTests`。
4. **文档**：更新 `docs/dev/ARCHITECTURE.md` 第 4 节的内置主题清单。
5. **看效果**：用 `-MMDemoScreen themePreview:app.musicmate.<名称>` 直接打开预览截图（见第 10 节）。

给新主题配一款新的 App 图标是另一项改动，涉及 `tools/gen_app_icons.py`、`AppIconOption.presets`、`ThemeManifest.presetAppIconIDs`、App target 的 `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`，以及 `tools/themekit.py` 和 ThemeSpec 第 9 节里的图标列表。

## 9. 新增一个布局模板

布局模板只作用于正在播放页，由主题的 `layoutId` 选择。1.0 有 `classic` 和 `vinyl` 两个：`MusicMate/Features/NowPlaying/ClassicNowPlayingTemplate.swift`、`VinylNowPlayingTemplate.swift`。

1. **Core**：在 `ThemeTokens.swift` 的 `ThemeLayoutID` 里加一个 case，原始值就是 manifest 里写的字符串。
2. **规则与工具同步**：`tools/themekit.py` 的 `LAYOUT_IDS`，`ThemeSpec/schema/manifest.schema.json` 里 layoutId 的说明，`docs/dev/theme-manifest-v1.md`，ThemeSpec 第 4.1、8 节，以及 `unknownLayoutId` 的警告文案。夹具 `warn-unknown-layout` 用的值必须仍然是未知布局。改完运行 `python3 tools/make_theme_fixtures.py --verify` 和 `scripts/test-core.sh`。
3. **App**：每个模板都要实现正在播放页的三种形态：compact（普通 iPhone）、wide（宽屏，常驻“正在播放 / 队列”栏）、halfFold（Duo 半折叠）。形态按可用宽度和折痕判断，不按机型（ARCHITECTURE 第 6 节）。**工作量按“模板数 × 3”估**：加一个模板就是 3 套界面；改一处公共交互，要在所有模板的 3 种形态里各改一遍。
4. **主题中心**：预览页（`ThemePreviewView` 里的 `ThemeNowPlayingPreview`）直接渲染 `NowPlayingView(mode: .sample(.sample), preferredForm: .compact)`，做完第 6 步就自动用上新模板；卡片缩略图（`ThemeCardView` 里的 `MiniNowPlayingSketch`）和布局标签文案（`ThemeCardState`）按 layoutId 分支，要补上新模板。
5. **兼容**：旧版 App 遇到新的 layoutId 会按 classic 显示并出警告，不会拒绝导入。离不开新模板的主题要写 `minAppVersion`。新模板如果需要新的图片槽位，就是 manifest 字段的兼容新增，同样走第 2 步的同步流程。
6. **模板文件**：放在 `MusicMate/Features/NowPlaying/`，文件与类型同名 `<Layout>NowPlayingTemplate`（如 `VinylNowPlayingTemplate.swift`），实现 `NowPlayingTemplate` 协议（`init(context: NowPlayingLayoutContext)`：form、size、source、actions、onClose、`isQueueShown` / `toggleQueue`、`halfFoldLayout`）。步骤：
   1. `switch context.form` 写出 compact / wide / halfFold；halfFold 按 `context.halfFoldLayout` 的封面区 / 控件区摆放（为 nil 时退回 compact）。分区尽量写成纯函数（如 `VinylLayoutPlan`），方便单测。
   2. 控件只用 `NowPlayingControls.swift`（顶栏——收起按钮在右上、曲目信息、进度、播放控制、音量 + AirPlay 一行、队列按钮 `NowPlayingQueueToggle`、队列面板 `NowPlayingQueuePanel`）与 `QueueView` 组合，不另写控件；各区域显示什么按 `context.regionPlan(layout:isAccessibilitySize:)`（`NowPlayingRegionPlan`）：队列打开时把封面区（wide 左栏、compact / halfFold 主区的封面位置）换成队列面板，halfFold 次区够高时改为控件下方内嵌队列、不放按钮；队列开关状态在 `NowPlayingView`，模板不要自己存；触控区与无障碍标签由它们保证，模板自己的图形（如唱片）对 VoiceOver 隐藏。
   3. 背景用 `.themedBackground(decoration:)`，装饰图方位由模板定，放在不压控件的一侧；动画先看 `theme.motion.isEnabled`（Reduce Motion 时为 false），示例内容（`context.source.isSample`）不做持续动画。
   4. 在 `NowPlayingView.template(_:)` 的 `switch` 里加分支（动态封面配色由 `NowPlayingView` 统一注入，模板不用管）。
   5. 测试仿照 `MusicMateTests/NowPlaying/VinylNowPlayingTests.swift`：三种形态下控件区不压折痕、图形与控件不重叠；再用 `-MMDemoScreen nowPlaying:<layoutId>:<compact|wide|halfFold>[:queue]` 截图目测（`queue`：队列已打开）。

## 10. 测试与工具

### 10.1 Core 包

```sh
scripts/test-core.sh                                    # 全部 Core 单测
scripts/test-core.sh --filter ThemeFixtureParityTests   # 只跑一组
```

- 成功时只打印一行汇总；失败时打印去重后的失败用例和完整日志的路径。
- 主题相关的测试组：`ThemeManifestParserTests`、`ThemeManifestJSONTests`、`ThemeColorAndVersionTests`、`ThemeReadabilityTests`、`ThemeResolverTests`、`ThemeFixtureParityTests`（同一文件里还有 `ThemeSpecExampleTests`、`ThemeSpecReadmeConsistencyTests`）、`Package/ThemePackageFixtureTests`、`Package/ThemePackageSyntheticTests`、`Library/ThemeLibraryTests`、`Archive/InflaterTests`。
- **与 Python 参考实现对齐**：`ThemeSpec/fixtures/expected.json` 是夹具与预期错误码、警告码的对照表，由 `tools/make_theme_fixtures.py` 生成。
  - `ThemeFixtureParityTests`：manifest 层面的夹具，Swift 的结论要和 expected.json 一致；`lowContrastFixtureMatchesReadmeExample` 核对 ThemeSpec 5.3 的回退示例表。
  - `ThemePackageFixtureTests`：每个夹具包都完整走一遍 `ThemePackageInspector`，`coversEveryFixtureInExpectedJSON` 保证没有漏掉的夹具；Noir、Vinyl 两个示例包也在这里导入。
  - `ThemeSpecReadmeConsistencyTests`：错误、警告文案与 ThemeSpec 第 14、15 节一致，默认主题颜色与附录 A 一致。

### 10.2 夹具与 Python 工具

```sh
python3 tools/make_theme_fixtures.py --verify   # 需要 Pillow
```

- 重新生成 `ThemeSpec/fixtures/` 下的全部夹具以及 `README.md`、`expected.json`，再对每个夹具运行 `validate_theme.py --json`，核对退出码和错误码、警告码集合；有不一致时退出码为 1。
- 输出可复现（固定随机种子和 ZIP 时间戳），规则没变时 git 里不会出现差异。
- 改校验规则时按这个顺序同步：`docs/dev/theme-manifest-v1.md`（权威）→ `ThemeSpec/README.md` → `tools/themekit.py` → Core（Parser / Validator / Inspector）→ `make_theme_fixtures.py` 的 FIXTURES 表 → 重新生成夹具 → 两边的测试。
- 默认主题颜色有三处要同步：`DefaultTheme.swift`、`themekit.py` 的 `DEFAULT_THEME_COLORS`、ThemeSpec 附录 A。
- 其他工具：`validate_theme.py` / `package_theme.py`（校验、打包，用法见 ThemeSpec 第 13 节，CI 写法见 13.6）；`gen_example_assets.py`（示例主题图片，改完用 `package_theme.py` 重新生成 `ThemeSpec/dist/`）；`gen_builtin_theme_assets.py`（内置主题图片）；`gen_app_icons.py`（App 图标与图标选择器缩略图）。

### 10.3 App

```sh
scripts/test-app.sh                                              # 全部 App 单测（模拟器，Debug 配置）
scripts/test-app.sh -only-testing:MusicMateTests/ThemeStoreTests # 只跑一组
```

- 环境变量：`SIM_ID`（模拟器 UDID）、`DERIVED_DATA`（多个代理并行构建时各设一个）。
- 主题相关的测试：`Theme/` 下的 `ThemeStoreTests`、`ThemeImportCoordinatorTests`、`ThemeSwitchPlaybackTests`、`BuiltInThemesTests`、`ThemeCardStateTests`；`DesignSystem/` 下的 `ThemeTests`、`ThemeColorSchemePolicyTests`、`ThemeImageLayoutTests`、`ThemeImageLoaderTests`、`ArtworkPlaceholderTests`；以及 `Icons/AppIconManagerTests`、`Store/EntitlementStoreTests`。

### 10.4 截图钩子 `-MMDemoScreen`

只在定义了 `DEBUG_PANEL` 的构建里有（Debug 和 Beta 配置，Release 没有），实现在 `Features/Themes/ThemeDemoScreen.swift`。主题中心不是单独的标签，这些值都切到设置标签、在设置导航栈里推入（`AppRouter.openSettings(_:)`）。用启动参数直接打开指定界面：

| 值 | 打开的界面 |
| --- | --- |
| `themeCenter` | 主题中心（设置 > 外观 > 主题） |
| `themePreview:<主题 ID>` | 主题中心 + 该主题的预览 |
| `iconPicker` | App 图标页（直达 设置 > 外观 > App 图标） |
| `importReview:<.mtheme 的绝对路径>` | 主题中心 + 导入面板（为了看到检查结果，会模拟 Pro） |

```sh
xcrun simctl launch <UDID> <bundle id> -MMDemoScreen themePreview:app.musicmate.noir
xcrun simctl launch <UDID> <bundle id> -MMDemoScreen "importReview:$PWD/ThemeSpec/fixtures/warn-low-contrast.mtheme"
```

路径必须以 `/` 开头；没有这个参数或值认不出时，按正常启动处理。
