import Foundation
import Testing
@testable import MusicMateCore

private typealias S = ThemeTestSupport

struct ThemeResolverTests {
    struct ModeCase: Sendable, CustomTestStringConvertible {
        let policy: AppearanceMode
        let appearance: ThemeAppearance
        let systemIsDark: Bool
        let expected: ThemeColorMode
        var testDescription: String { "\(policy) × \(appearance) × 系统\(systemIsDark ? "深色" : "浅色")" }
    }

    /// README 第 6 节的表：策略 → 主题声明模式 → 系统。
    static let modeCases: [ModeCase] = {
        var cases: [ModeCase] = []
        for systemIsDark in [false, true] {
            let system: ThemeColorMode = systemIsDark ? .dark : .light
            cases += [
                ModeCase(policy: .system, appearance: .auto, systemIsDark: systemIsDark, expected: system),
                ModeCase(policy: .system, appearance: .light, systemIsDark: systemIsDark, expected: .light),
                ModeCase(policy: .system, appearance: .dark, systemIsDark: systemIsDark, expected: .dark),
                ModeCase(policy: .light, appearance: .auto, systemIsDark: systemIsDark, expected: .light),
                ModeCase(policy: .light, appearance: .light, systemIsDark: systemIsDark, expected: .light),
                ModeCase(policy: .light, appearance: .dark, systemIsDark: systemIsDark, expected: .light),
                ModeCase(policy: .dark, appearance: .auto, systemIsDark: systemIsDark, expected: .dark),
                ModeCase(policy: .dark, appearance: .light, systemIsDark: systemIsDark, expected: .dark),
                ModeCase(policy: .dark, appearance: .dark, systemIsDark: systemIsDark, expected: .dark),
            ]
        }
        return cases
    }()

    @Test(arguments: modeCases)
    func effectiveMode(_ testCase: ModeCase) {
        let mode = ThemeResolver.effectiveMode(
            appearance: testCase.appearance,
            policy: testCase.policy,
            systemIsDark: testCase.systemIsDark
        )
        #expect(mode == testCase.expected)
    }

    static let noir = ThemeManifest(
        id: "com.example.theme.noir",
        name: "Noir",
        layoutId: .vinyl,
        appearance: .dark,
        darkColors: PartialThemeColors(
            background: RGBAColor(red: 0.05, green: 0.06, blue: 0.08),
            surface: RGBAColor(red: 0.11, green: 0.12, blue: 0.17),
            textPrimary: .white,
            textSecondary: RGBAColor(red: 0.65, green: 0.69, blue: 0.76),
            accent: RGBAColor(red: 0.78, green: 0.65, blue: 0.42)
        ),
        typography: TypographyTokens(fontDesign: .serif, fontScale: 1.1),
        shape: ShapeTokens(cornerRadius: 18),
        motion: MotionTokens(preset: .lively),
        dynamicArtworkColors: true,
        assets: ThemeAssets(
            background: ThemeImageRef(source: .packageFile("assets/bg.webp"), opacity: 0.4),
            texture: ThemeImageRef(source: .packageFile("assets/texture.png")),
            decoration: ThemeImageRef(source: .packageFile("assets/deco.png")),
            vinylDisc: ThemeImageRef(source: .packageFile("assets/disc.png")),
            preview: .packageFile("assets/preview.webp")
        )
    )

    @Test func declaredModeUsesThemeColors() throws {
        let resolved = ThemeResolver.resolve(Self.noir, policy: .system, systemIsDark: false)
        #expect(resolved.mode == .dark)
        #expect(!resolved.usedModeFallback)
        #expect(resolved.themeId == "com.example.theme.noir")
        let declared = try #require(Self.noir.darkColors)
        #expect(resolved.colors.background == declared.background)
        #expect(resolved.colors.accent == declared.accent)
        // 可选颜色补齐：默认主题同模式的值；onAccent 取黑/白中对比度更高者
        #expect(resolved.colors.surfaceSecondary == DefaultTheme.darkColors.surfaceSecondary)
        #expect(resolved.colors.separator == DefaultTheme.darkColors.separator)
        #expect(resolved.colors.progress == DefaultTheme.darkColors.progress)
        #expect(resolved.colors.danger == DefaultTheme.darkColors.danger)
        #expect(resolved.colors.onAccent == .black)
        #expect(resolved.contrastFallbacks.isEmpty)
        #expect(resolved.assets == Self.noir.assets)
        #expect(resolved.layoutId == .vinyl)
        #expect(resolved.typography == Self.noir.typography)
        #expect(resolved.shape == Self.noir.shape)
        #expect(resolved.motion == Self.noir.motion)
        #expect(resolved.dynamicArtworkColors)
    }

    /// 主题没有声明的模式（README 第 6 节 ※）：颜色整套用默认主题，背景图与纹理不显示，其余 Token 照常。
    @Test func undeclaredModeFallsBackToDefaultTheme() {
        let resolved = ThemeResolver.resolve(Self.noir, policy: .light, systemIsDark: true)
        #expect(resolved.mode == .light)
        #expect(resolved.usedModeFallback)
        #expect(resolved.colors == DefaultTheme.lightColors)
        #expect(resolved.contrastFallbacks.isEmpty)
        #expect(resolved.assets.background == nil)
        #expect(resolved.assets.texture == nil)
        // 装饰图、唱片图按 README（“请让它们在默认主题的浅色和深色背景上都能看清”）保留；预览图不受影响
        #expect(resolved.assets.decoration == Self.noir.assets.decoration)
        #expect(resolved.assets.vinylDisc == Self.noir.assets.vinylDisc)
        #expect(resolved.assets.preview == Self.noir.assets.preview)
        #expect(resolved.layoutId == .vinyl)
        #expect(resolved.typography == Self.noir.typography)
        #expect(resolved.shape == Self.noir.shape)
        #expect(resolved.motion == Self.noir.motion)

        var lightOnly = Self.noir
        lightOnly.appearance = .light
        lightOnly.lightColors = lightOnly.darkColors
        lightOnly.darkColors = nil
        let forcedDark = ThemeResolver.resolve(lightOnly, policy: .dark, systemIsDark: false)
        #expect(forcedDark.usedModeFallback)
        #expect(forcedDark.colors == DefaultTheme.darkColors)

        // auto 主题少了某个模式的颜色（Swift 代码定义时可能发生）也按 ※ 处理
        var missingDark = Self.noir
        missingDark.appearance = .auto
        missingDark.lightColors = PartialThemeColors(DefaultTheme.lightColors)
        missingDark.darkColors = nil
        #expect(ThemeResolver.resolve(missingDark, policy: .system, systemIsDark: true).usedModeFallback)
        #expect(!ThemeResolver.resolve(missingDark, policy: .system, systemIsDark: false).usedModeFallback)
    }

    @Test func autoThemeFollowsSystemWithDarkTokens() throws {
        let json = S.manifest(["darkTokens": "{\"background\": \"#000000\", \"accent\": \"#9D9AFF\"}"])
        let manifest = try ThemeManifestParser.parse(Data(json.utf8), appVersion: S.appVersion).manifest
        let light = ThemeResolver.resolve(manifest, policy: .system, systemIsDark: false)
        let dark = ThemeResolver.resolve(manifest, policy: .system, systemIsDark: true)
        #expect(light.mode == .light)
        #expect(dark.mode == .dark)
        #expect(light.colors.background == S.color("#101010"))
        #expect(dark.colors.background == S.color("#000000"))
        #expect(light.colors.accent == S.color("#7D7AFF"))
        #expect(dark.colors.accent == S.color("#9D9AFF"))
        #expect(dark.colors.surface == S.color("#202020"))
        #expect(light.colors.progress == DefaultTheme.lightColors.progress)
        #expect(dark.colors.progress == DefaultTheme.darkColors.progress)
        #expect(!light.usedModeFallback && !dark.usedModeFallback)
    }

    @Test func appliesContrastFallbacksAndIsIdempotent() throws {
        let data = try S.manifestData(
            inArchive: S.repoRoot.appending(path: "ThemeSpec/fixtures/warn-low-contrast.mtheme")
        )
        let manifest = try ThemeManifestParser.parse(data, appVersion: S.appVersion).manifest
        let light = ThemeResolver.resolve(manifest, mode: .light)
        #expect(light.colors.textPrimary == .black)
        #expect(light.colors.textSecondary == DefaultTheme.lightColors.textSecondary)
        #expect(light.colors.accent == DefaultTheme.lightColors.accent)
        #expect(light.colors.background == S.color("#F4F4F4"))
        #expect(light.contrastFallbacks.count == 3)

        let report = ThemeValidator.checkReadability(manifest)
        for mode in ThemeColorMode.allCases {
            let original = ThemeResolver.resolve(manifest, mode: mode)
            let adjusted = ThemeResolver.resolve(report.manifest, mode: mode)
            #expect(adjusted.colors == original.colors)
            #expect(adjusted.contrastFallbacks.isEmpty)
        }
    }

    @Test func defaultThemeResolvesToItself() {
        for policy in AppearanceMode.allCases {
            for systemIsDark in [false, true] {
                let resolved = ThemeResolver.resolve(DefaultTheme.manifest, policy: policy, systemIsDark: systemIsDark)
                #expect(!resolved.usedModeFallback)
                #expect(resolved.colors == DefaultTheme.colors(for: resolved.mode))
                #expect(resolved.contrastFallbacks.isEmpty)
                #expect(resolved.themeId == DefaultTheme.id)
            }
        }
    }
}
