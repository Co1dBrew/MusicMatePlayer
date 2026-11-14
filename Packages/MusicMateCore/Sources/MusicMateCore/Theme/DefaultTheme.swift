/// App 内置默认主题：可选颜色缺省、对比度回退、强制使用主题没有声明的模式时，颜色都取自这里。
///
/// 颜色必须与 ThemeSpec/README.md 附录 A、`tools/themekit.py` 的 `DEFAULT_THEME_COLORS` 完全一致（改一处要同步另外两处；
/// 单测会逐项核对附录 A）。
public enum DefaultTheme {
    public static let id = ActiveAppearance.defaultThemeId
    public static let name = "默认"

    public static let lightColors = ThemeColors(
        background: rgb(0xFFFFFF),
        surface: rgb(0xF2F2F7),
        surfaceSecondary: rgb(0xE5E5EA),
        textPrimary: rgb(0x000000),
        textSecondary: rgb(0x6C6C70),
        accent: rgb(0x5856D6),
        progress: rgb(0x5856D6),
        separator: rgb(0xC6C6C8),
        danger: rgb(0xD70015),
        onAccent: rgb(0xFFFFFF)
    )

    public static let darkColors = ThemeColors(
        background: rgb(0x000000),
        surface: rgb(0x1C1C1E),
        surfaceSecondary: rgb(0x2C2C2E),
        textPrimary: rgb(0xFFFFFF),
        textSecondary: rgb(0xAEAEB2),
        accent: rgb(0x7D7AFF),
        progress: rgb(0x7D7AFF),
        separator: rgb(0x38383A),
        danger: rgb(0xFF453A),
        onAccent: rgb(0x000000)
    )

    public static func colors(for mode: ThemeColorMode) -> ThemeColors {
        switch mode {
        case .light: lightColors
        case .dark: darkColors
        }
    }

    /// 默认主题的 manifest：appearance auto，两种模式都声明全部颜色，其余 Token 取 v1 默认值，没有图片。
    public static let manifest = ThemeManifest(
        id: id,
        name: name,
        appearance: .auto,
        lightColors: PartialThemeColors(lightColors),
        darkColors: PartialThemeColors(darkColors),
        // 让"图标跟随主题"在默认主题上也有意义：换回默认主题时图标一并换回默认。
        suggestedAppIconId: ActiveAppearance.defaultIconId
    )

    public static let definition = ThemeDefinition(manifest: manifest, origin: .builtIn, isPremium: false)

    /// 与 `RGBAColor(hex:)` 相同的换算：分量 = 字节 / 255。
    private static func rgb(_ value: UInt32) -> RGBAColor {
        RGBAColor(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }
}
