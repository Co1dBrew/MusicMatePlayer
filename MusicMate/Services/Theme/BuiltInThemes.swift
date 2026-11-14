import Foundation
import MusicMateCore

/// 5 套内置主题（PRD FR-TH-01/03、6.2）：Swift 代码定义，origin 均为 `.builtIn`。
///
/// - 图片在 `Assets.xcassets/Themes/`，由 `tools/gen_builtin_theme_assets.py` 生成（抽象图形，不含真实封面与商标），
///   资源名 `theme-<主题>-<用途>`（见 `assetName`）；改名要同步脚本。
/// - 颜色在每个声明的模式里都写全 10 个角色（不靠默认主题补齐），`ThemeValidator.checkReadability` 零回退（单测保证）。
/// - 免费：默认、夜色；Pro：黑胶、纸本、霓虹（`isPremium`）。
nonisolated enum BuiltInThemes {
    static let defaultID = DefaultTheme.id
    static let noirID = "app.musicmate.noir"
    static let vinylID = "app.musicmate.vinyl"
    static let paperID = "app.musicmate.paper"
    static let neonID = "app.musicmate.neon"

    /// 主题中心里的固定顺序：免费在前。
    static let all: [ThemeDefinition] = [defaultTheme, noir, vinyl, paper, neon]

    static func definition(id: String) -> ThemeDefinition? {
        all.first { $0.id == id }
    }

    /// asset catalog 里的图片名：`theme-<主题>-<用途>`。
    static func assetName(_ theme: String, _ purpose: String) -> String {
        "theme-\(theme)-\(purpose)"
    }

    // MARK: 默认

    /// Core 的默认主题（auto，免费，没有图片）；也是各种回退的目标。
    static let defaultTheme = ThemeDefinition(
        manifest: DefaultTheme.manifest,
        origin: .builtIn,
        localizedName: String(localized: "默认", comment: "内置主题名"),
        isPremium: false
    )

    // MARK: 夜色 Noir（免费，深色）

    static let noir = ThemeDefinition(
        manifest: ThemeManifest(
            id: noirID,
            name: "Noir",
            author: "MusicMate",
            description: String(localized: "深夜爵士俱乐部风格：墨黑底色、香槟金强调色与胶片颗粒质感。", comment: "内置主题说明"),
            appearance: .dark,
            darkColors: colors(
                background: 0x0E1016, surface: 0x1C202B, surfaceSecondary: 0x252A37,
                textPrimary: 0xFFFFFF, textSecondary: 0xA7AFC1,
                accent: 0xC9A86A, progress: 0xC9A86A, separator: 0x2E3442, danger: 0xFF6B6B, onAccent: 0x14110B
            ),
            typography: TypographyTokens(titleWeight: .semibold, bodyWeight: .regular, letterSpacing: 0.2),
            shape: ShapeTokens(
                cornerRadius: 18, artworkRadius: 14, shadowRadius: 18, shadowOpacity: 0.45,
                spacing: 16, artworkScale: 0.86, miniPlayerStyle: .floating
            ),
            motion: MotionTokens(preset: .subtle, intensity: 0.4, duration: 0.4),
            suggestedAppIconId: "noir",
            assets: ThemeAssets(
                background: ThemeImageRef(
                    source: .bundleAsset(assetName("noir", "background")),
                    focus: ThemeFocusPoint(x: 0.5, y: 0.4),
                    opacity: 0.9
                ),
                texture: ThemeImageRef(source: .bundleAsset(assetName("noir", "texture")), opacity: 0.12)
            )
        ),
        origin: .builtIn,
        localizedName: String(localized: "夜色", comment: "内置主题名"),
        isPremium: false
    )

    // MARK: 黑胶 Vinyl（Pro，浅深自动，vinyl 布局）

    static let vinyl = ThemeDefinition(
        manifest: ThemeManifest(
            id: vinylID,
            name: "Vinyl",
            author: "MusicMate",
            description: String(
                localized: "复古黑胶唱片风格：奶油纸色与陶土红，深色模式为暖棕夜色；正在播放页使用唱片布局。",
                comment: "内置主题说明"
            ),
            layoutId: .vinyl,
            appearance: .auto,
            lightColors: colors(
                background: 0xF4EBDD, surface: 0xFFF8EE, surfaceSecondary: 0xEADCC6,
                textPrimary: 0x2A1E16, textSecondary: 0x6B5646,
                accent: 0x9C3D22, progress: 0x9C3D22, separator: 0xDCCBB2, danger: 0xB3261E, onAccent: 0xFFFFFF
            ),
            darkColors: colors(
                background: 0x17110D, surface: 0x241B15, surfaceSecondary: 0x30251D,
                textPrimary: 0xF6ECDF, textSecondary: 0xBFA994,
                accent: 0xE59A5C, progress: 0xE59A5C, separator: 0x3B2F25, danger: 0xF2665C, onAccent: 0x1A120D
            ),
            typography: TypographyTokens(titleWeight: .bold, bodyWeight: .regular, letterSpacing: 0.3),
            shape: ShapeTokens(
                cornerRadius: 22, artworkRadius: 8, borderWidth: 1, shadowRadius: 14, shadowOpacity: 0.3,
                spacing: 18, artworkScale: 0.8, miniPlayerStyle: .docked
            ),
            motion: MotionTokens(preset: .subtle, intensity: 0.6, duration: 0.45),
            dynamicArtworkColors: true,
            suggestedAppIconId: "vinyl",
            assets: ThemeAssets(
                // 半透明叠加层（不透明度最高约 32%），浅色、深色两种 background 都能透出来。
                background: ThemeImageRef(
                    source: .bundleAsset(assetName("vinyl", "background")),
                    focus: ThemeFocusPoint(x: 0.5, y: 0.42)
                ),
                vinylDisc: ThemeImageRef(source: .bundleAsset(assetName("vinyl", "disc")))
            )
        ),
        origin: .builtIn,
        localizedName: String(localized: "黑胶", comment: "内置主题名"),
        isPremium: true
    )

    // MARK: 纸本 Paper（Pro，浅色，衬线体）

    static let paper = ThemeDefinition(
        manifest: ThemeManifest(
            id: paperID,
            name: "Paper",
            author: "MusicMate",
            description: String(localized: "安静的书页风格：米白纸张纹理、墨蓝强调色与衬线字体。", comment: "内置主题说明"),
            appearance: .light,
            lightColors: colors(
                background: 0xF5F1E8, surface: 0xFFFDF8, surfaceSecondary: 0xECE6D8,
                textPrimary: 0x1F1B16, textSecondary: 0x5E574C,
                accent: 0x2F5D8A, progress: 0x2F5D8A, separator: 0xD8D0BF, danger: 0xB3261E, onAccent: 0xFFFFFF
            ),
            typography: TypographyTokens(fontDesign: .serif, titleWeight: .semibold, bodyWeight: .regular, letterSpacing: 0.1),
            shape: ShapeTokens(
                cornerRadius: 10, artworkRadius: 4, borderWidth: 1, shadowRadius: 4, shadowOpacity: 0.12,
                spacing: 18, artworkScale: 0.82, miniPlayerStyle: .docked
            ),
            motion: MotionTokens(preset: .subtle, intensity: 0.3, duration: 0.3),
            suggestedAppIconId: ActiveAppearance.defaultIconId,
            assets: ThemeAssets(
                texture: ThemeImageRef(source: .bundleAsset(assetName("paper", "texture")), opacity: 0.16)
            )
        ),
        origin: .builtIn,
        localizedName: String(localized: "纸本", comment: "内置主题名"),
        isPremium: true
    )

    // MARK: 霓虹 Neon（Pro，深色，圆体，活泼动效）

    static let neon = ThemeDefinition(
        manifest: ThemeManifest(
            id: neonID,
            name: "Neon",
            author: "MusicMate",
            description: String(localized: "夜店霓虹风格：深紫黑底、品红与青色辉光、圆润字体和更活泼的动效。", comment: "内置主题说明"),
            appearance: .dark,
            darkColors: colors(
                background: 0x0A0614, surface: 0x160F29, surfaceSecondary: 0x21173A,
                textPrimary: 0xFFFFFF, textSecondary: 0xB7A8D9,
                accent: 0xFF3DDB, progress: 0x2BF0FF, separator: 0x2C2148, danger: 0xFF5C7A, onAccent: 0x0A0614
            ),
            typography: TypographyTokens(fontDesign: .rounded, titleWeight: .heavy, bodyWeight: .medium, letterSpacing: 0.4),
            shape: ShapeTokens(
                cornerRadius: 24, artworkRadius: 20, borderWidth: 1.5, shadowRadius: 24, shadowOpacity: 0.55,
                spacing: 16, artworkScale: 0.88, miniPlayerStyle: .floating
            ),
            motion: MotionTokens(preset: .lively, intensity: 0.8, duration: 0.3),
            suggestedAppIconId: "neon",
            assets: ThemeAssets(
                background: ThemeImageRef(
                    source: .bundleAsset(assetName("neon", "background")),
                    focus: ThemeFocusPoint(x: 0.5, y: 0.45)
                )
            )
        ),
        origin: .builtIn,
        localizedName: String(localized: "霓虹", comment: "内置主题名"),
        isPremium: true
    )

    // MARK: 内部

    /// 一个模式的全部 10 个颜色（与 `RGBAColor(hex:)` 相同的换算：分量 = 字节 / 255）。
    private static func colors(
        background: UInt32,
        surface: UInt32,
        surfaceSecondary: UInt32,
        textPrimary: UInt32,
        textSecondary: UInt32,
        accent: UInt32,
        progress: UInt32,
        separator: UInt32,
        danger: UInt32,
        onAccent: UInt32
    ) -> PartialThemeColors {
        PartialThemeColors(ThemeColors(
            background: rgb(background),
            surface: rgb(surface),
            surfaceSecondary: rgb(surfaceSecondary),
            textPrimary: rgb(textPrimary),
            textSecondary: rgb(textSecondary),
            accent: rgb(accent),
            progress: rgb(progress),
            separator: rgb(separator),
            danger: rgb(danger),
            onAccent: rgb(onAccent)
        ))
    }

    private static func rgb(_ value: UInt32) -> RGBAColor {
        RGBAColor(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }
}
