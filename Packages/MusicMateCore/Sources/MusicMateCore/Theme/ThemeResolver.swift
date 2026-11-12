/// 某一时刻实际渲染用的主题 Token：模式已确定，颜色已补齐并做过对比度回退。
public struct ResolvedThemeTokens: Sendable, Hashable {
    public var themeId: String
    /// 实际渲染模式。
    public var mode: ThemeColorMode
    /// 完整颜色。`usedModeFallback` 为 true 时整套是默认主题该模式的颜色。
    public var colors: ThemeColors
    public var typography: TypographyTokens
    public var shape: ShapeTokens
    public var motion: MotionTokens
    public var layoutId: ThemeLayoutID
    /// 要显示的图片。`usedModeFallback` 为 true 时已去掉 background 与 texture。
    public var assets: ThemeAssets
    public var dynamicArtworkColors: Bool
    /// 主题没有声明这个模式（README 第 6 节标 ※ 的情况）：颜色改用默认主题，App 应给出提示。
    public var usedModeFallback: Bool
    /// 这个模式里发生的对比度回退（usedModeFallback 时为空）。
    public var contrastFallbacks: [ContrastFallback]

    public init(
        themeId: String,
        mode: ThemeColorMode,
        colors: ThemeColors,
        typography: TypographyTokens = .default,
        shape: ShapeTokens = .default,
        motion: MotionTokens = .default,
        layoutId: ThemeLayoutID = .classic,
        assets: ThemeAssets = .empty,
        dynamicArtworkColors: Bool = false,
        usedModeFallback: Bool = false,
        contrastFallbacks: [ContrastFallback] = []
    ) {
        self.themeId = themeId
        self.mode = mode
        self.colors = colors
        self.typography = typography
        self.shape = shape
        self.motion = motion
        self.layoutId = layoutId
        self.assets = assets
        self.dynamicArtworkColors = dynamicArtworkColors
        self.usedModeFallback = usedModeFallback
        self.contrastFallbacks = contrastFallbacks
    }
}

/// 外观解析：用户策略 + 主题声明 + 系统外观 → 实际渲染的 Token（ThemeSpec/README.md 第 6 节）。
public enum ThemeResolver {
    /// 实际渲染模式：强制浅色/深色时按策略；跟随系统时，light / dark 主题按自己声明的模式，auto 主题随系统。
    public static func effectiveMode(
        appearance: ThemeAppearance,
        policy: AppearanceMode,
        systemIsDark: Bool
    ) -> ThemeColorMode {
        switch policy {
        case .light:
            .light
        case .dark:
            .dark
        case .system:
            switch appearance {
            case .light: .light
            case .dark: .dark
            case .auto: systemIsDark ? .dark : .light
            }
        }
    }

    public static func resolve(_ manifest: ThemeManifest, policy: AppearanceMode, systemIsDark: Bool) -> ResolvedThemeTokens {
        let mode = effectiveMode(appearance: manifest.appearance, policy: policy, systemIsDark: systemIsDark)
        return resolve(manifest, mode: mode)
    }

    /// 按指定模式解析（例如主题列表里分别预览浅色、深色）。
    public static func resolve(_ manifest: ThemeManifest, mode: ThemeColorMode) -> ResolvedThemeTokens {
        var resolved = ResolvedThemeTokens(
            themeId: manifest.id,
            mode: mode,
            colors: DefaultTheme.colors(for: mode),
            typography: manifest.typography,
            shape: manifest.shape,
            motion: manifest.motion,
            layoutId: manifest.layoutId,
            assets: manifest.assets,
            dynamicArtworkColors: manifest.dynamicArtworkColors
        )
        if let declared = manifest.declaredColors(for: mode) {
            // 补齐可选颜色并做对比度回退；对 checkReadability 回退后的 manifest 再算一次结果不变。
            let evaluation = ThemeValidator.evaluate(mode: mode, declared: declared)
            resolved.colors = evaluation.colors
            resolved.contrastFallbacks = evaluation.fallbacks
        } else {
            // README 第 6 节 ※：颜色整套用默认主题该模式的值（不与主题自己的颜色混用），背景图与纹理不显示，
            // 形状、字体、动效 Token 与布局仍然生效。
            resolved.usedModeFallback = true
            resolved.assets.background = nil
            resolved.assets.texture = nil
            // 装饰图与唱片图：README 第 6 节写明“※ 情况下是否显示，以 App 实现为准。请让它们在默认主题的浅色和
            // 深色背景上都能看清”（附录“以 App 实现为准”清单第一条也是它）。既然规范要求作者保证它们在默认主题两种
            // 背景上都可读，这里保留显示：vinyl 布局仍然生效，去掉唱片图会留下空位。要改成隐藏，只需在这里置 nil。
            // preview 只用于主题列表，不受影响。
        }
        return resolved
    }
}
