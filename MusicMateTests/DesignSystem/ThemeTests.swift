import Foundation
import MusicMateCore
import SwiftUI
import Testing
@testable import MusicMate

/// SwiftUI 侧的主题值：颜色、字体（fontScale + Dynamic Type）、动效（Reduce Motion）。
@MainActor
struct ThemeTests {
    private static func tokens(_ definition: ThemeDefinition, _ mode: ThemeColorMode) -> ResolvedThemeTokens {
        ThemeStore.resolve(definition, policy: mode == .dark ? .dark : .light, systemIsDark: mode == .dark)
    }

    // MARK: 颜色

    @Test(arguments: BuiltInThemes.all)
    func colorsMatchTokens(definition: ThemeDefinition) {
        let environment = EnvironmentValues()
        for mode in ThemeColorMode.allCases {
            let tokens = Self.tokens(definition, mode)
            let theme = Theme(tokens: tokens)
            #expect(theme.colorScheme == (mode == .dark ? ColorScheme.dark : .light))
            for role in ThemeColorRole.allCases {
                let expected = tokens.colors[role]
                let resolved = theme.colors[role].resolve(in: environment)
                #expect(abs(Double(resolved.red) - expected.red) < 0.002, "\(definition.id) \(mode) \(role) red")
                #expect(abs(Double(resolved.green) - expected.green) < 0.002, "\(definition.id) \(mode) \(role) green")
                #expect(abs(Double(resolved.blue) - expected.blue) < 0.002, "\(definition.id) \(mode) \(role) blue")
                #expect(abs(Double(resolved.opacity) - expected.alpha) < 0.002, "\(definition.id) \(mode) \(role) alpha")
            }
        }
    }

    @Test func translucentColorKeepsAlpha() {
        let color = RGBAColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 0.5)
        let resolved = Color(color).resolve(in: EnvironmentValues())
        #expect(abs(Double(resolved.opacity) - 0.5) < 0.002)
        #expect(abs(Double(resolved.green) - 0.4) < 0.002)
    }

    @Test func environmentDefaultIsDefaultThemeLight() {
        let theme = EnvironmentValues().theme
        #expect(theme == Theme.defaultLight)
        #expect(theme.id == DefaultTheme.id)
        #expect(theme.colorScheme == .light)
        #expect(theme.packageDirectory == nil)
        #expect(theme.motion.preset == MotionTokens.default.preset)
    }

    @Test func packageDirectoryComesFromImportedOrigin() {
        let directory = URL(filePath: "/tmp/themes/sample", directoryHint: .isDirectory)
        var imported = BuiltInThemes.noir
        imported.origin = .imported(directory: directory)
        #expect(imported.packageDirectory == directory)
        #expect(BuiltInThemes.noir.packageDirectory == nil)
        #expect(Theme.preview(imported, mode: .dark).packageDirectory == directory)
    }

    @Test func shapeLayoutAndAssetsPassThrough() {
        let tokens = Self.tokens(BuiltInThemes.vinyl, .light)
        let theme = Theme(tokens: tokens)
        #expect(theme.shape == tokens.shape)
        #expect(theme.layoutId == .vinyl)
        #expect(theme.assets == tokens.assets)
        #expect(theme.assets.vinylDisc != nil)
    }

    // MARK: 动效

    @Test func reduceMotionTurnsMotionOff() {
        let tokens = Self.tokens(BuiltInThemes.neon, .dark)
        #expect(tokens.motion.preset == .lively)

        let normal = Theme(tokens: tokens).motion
        #expect(normal.preset == .lively)
        #expect(normal.isEnabled)
        #expect(normal.animation != nil)
        #expect(normal.intensity == tokens.motion.intensity)

        let reduced = Theme(tokens: tokens, reduceMotion: true).motion
        #expect(reduced.preset == MotionPreset.none)
        #expect(!reduced.isEnabled)
        #expect(reduced.animation == nil)
        #expect(reduced.intensity == 0)
    }

    @Test func nonePresetHasNoAnimation() {
        var tokens = Self.tokens(BuiltInThemes.defaultTheme, .light)
        tokens.motion = MotionTokens(preset: .none, intensity: 0.8, duration: 0.5)
        let motion = Theme(tokens: tokens).motion
        #expect(!motion.isEnabled)
        #expect(motion.animation == nil)
        #expect(motion.intensity == 0)
    }

    // MARK: 字体

    @Test func fontScaleMultipliesBaseSize() {
        var tokens = Self.tokens(BuiltInThemes.defaultTheme, .light)
        tokens.typography.fontScale = 1.0
        let plain = Theme(tokens: tokens).typography
        #expect(abs(plain.pointSize(.body, dynamicTypeSize: .large) - 17) < 0.01)
        #expect(abs(plain.pointSize(.largeTitle, dynamicTypeSize: .large) - 34) < 0.01)

        tokens.typography.fontScale = 1.2
        let scaled = Theme(tokens: tokens).typography
        // UIFontMetrics 会把结果对齐到屏幕像素（3x 下 20.4 → 20.33），允许半个 2x 像素的误差。
        #expect(abs(scaled.pointSize(.body, dynamicTypeSize: .large) - 20.4) <= 0.26)
        #expect(abs(scaled.pointSize(.caption, dynamicTypeSize: .large) - 14.4) <= 0.26)
        #expect(scaled.pointSize(.body, dynamicTypeSize: .large) > plain.pointSize(.body, dynamicTypeSize: .large))
        // 两种缩放叠加：大字号下仍比 1.0 倍大 1.2 倍左右。
        let ratio = scaled.pointSize(.body, dynamicTypeSize: .accessibility3) / plain.pointSize(.body, dynamicTypeSize: .accessibility3)
        #expect(abs(ratio - 1.2) < 0.02)
    }

    @Test(arguments: ThemeTextStyle.allCases)
    func dynamicTypeEnlargesFonts(style: ThemeTextStyle) {
        let typography = Theme.defaultLight.typography
        let sizes = DynamicTypeSize.allCases.map { typography.pointSize(style, dynamicTypeSize: $0) }
        #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $0 <= $1 + 0.001 }, "\(style) sizes \(sizes)")
        #expect(typography.pointSize(style, dynamicTypeSize: .xxxLarge) > typography.pointSize(style, dynamicTypeSize: .large))
        #expect(typography.pointSize(style, dynamicTypeSize: .accessibility3) > typography.pointSize(style, dynamicTypeSize: .xxxLarge))
    }

    @Test func outOfRangeFontScaleIsClamped() {
        var tokens = Self.tokens(BuiltInThemes.defaultTheme, .light)
        tokens.typography.fontScale = 3
        #expect(Theme(tokens: tokens).typography.fontScale == TypographyTokens.fontScaleRange.upperBound)
    }

    @Test func weightsComeFromThemeThenControlThenStyle() {
        var tokens = Self.tokens(BuiltInThemes.defaultTheme, .light)
        tokens.typography.titleWeight = nil
        tokens.typography.bodyWeight = nil
        let plain = Theme(tokens: tokens).typography
        #expect(plain.weight(.headline) == .semibold)
        #expect(plain.weight(.title) == .regular)
        #expect(plain.weight(.body) == .regular)
        #expect(plain.weight(.body, preferred: .bold) == .bold)

        tokens.typography.titleWeight = .heavy
        tokens.typography.bodyWeight = .medium
        let themed = Theme(tokens: tokens).typography
        #expect(themed.weight(.title2) == .heavy)
        #expect(themed.weight(.headline, preferred: .regular) == .heavy)
        #expect(themed.weight(.footnote) == .medium)
        #expect(themed.weight(.body, preferred: .bold) == .medium)
    }

    @Test func designAndTrackingFollowTokens() {
        let paper = Theme.preview(BuiltInThemes.paper, mode: .light).typography
        #expect(paper.design == .serif)
        #expect(abs(paper.tracking - BuiltInThemes.paper.manifest.typography.letterSpacing) < 0.0001)
        #expect(Theme.preview(BuiltInThemes.neon, mode: .dark).typography.design == .rounded)
        #expect(Theme.defaultLight.typography.design == .default)
    }
}
