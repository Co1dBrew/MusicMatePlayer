import Foundation
import Testing
@testable import MusicMateCore

struct WeatherBackgroundTintTests {
    private func hex(_ value: String) -> RGBAColor { RGBAColor(hex: value)! }

    /// 叠色后这些文字色里最低的对比度。
    private func lowestRatio(_ background: RGBAColor, _ texts: [RGBAColor], tint: RGBAColor, opacity: Double) -> Double {
        let tinted = WeatherBackgroundTint.tinted(background, with: tint, opacity: opacity)
        return texts.map { RGBAColor.contrastRatio(foreground: $0, over: tinted) }.min() ?? .infinity
    }

    private func safe(_ background: RGBAColor, _ texts: [RGBAColor], tint: RGBAColor, max: Double, minimum: Double) -> Double {
        WeatherBackgroundTint.safeOpacity(
            background: background, textColors: texts, tint: tint, maxOpacity: max, minimumContrast: minimum
        )
    }

    @Test func tintedCompositesOverOpaqueBackground() {
        let mixed = WeatherBackgroundTint.tinted(.white, with: .black, opacity: 0.25)
        #expect(abs(mixed.red - 0.75) < 1e-9 && abs(mixed.green - 0.75) < 1e-9 && abs(mixed.blue - 0.75) < 1e-9)
        #expect(mixed.isOpaque)
        // 色调自身的 alpha 不参与；不透明度 0 原样返回背景。
        #expect(WeatherBackgroundTint.tinted(hex("#123456"), with: RGBAColor(red: 1, green: 0, blue: 0, alpha: 0.1), opacity: 0) == hex("#123456"))
    }

    // MARK: 深色主题

    @Test func darkThemeLimitsBrighteningTintAtThreshold() {
        let background = hex("#121212")
        let texts = [RGBAColor.white, hex("#8E8E93")]
        let fog = hex("#C9D3DD")
        let opacity = safe(background, texts, tint: fog, max: 0.6, minimum: 3.0)
        #expect(opacity > 0.05 && opacity < 0.6)
        #expect(lowestRatio(background, texts, tint: fog, opacity: opacity) >= 3.0)
        #expect(lowestRatio(background, texts, tint: fog, opacity: opacity + 0.005) < 3.0)
    }

    @Test func darkThemeKeepsFullDimming() {
        // 深色背景上压暗只会提高浅色文字的对比度：给满 maxOpacity。
        let opacity = safe(hex("#1A1A1F"), [.white, hex("#A1A1A6")], tint: hex("#0B1026"), max: 0.2, minimum: 4.5)
        #expect(opacity == 0.2)
    }

    // MARK: 浅色主题

    @Test func lightThemeLimitsDimmingByStrictestText() {
        let texts = [hex("#1C1C1E"), hex("#6E6E73")]
        let loose = safe(.white, texts, tint: .black, max: 1, minimum: 3.0)
        let strict = safe(.white, texts, tint: .black, max: 1, minimum: 4.5)
        #expect(loose > strict)
        #expect(strict > 0)
        #expect(lowestRatio(.white, texts, tint: .black, opacity: strict) >= 4.5)
        #expect(lowestRatio(.white, texts, tint: .black, opacity: strict + 0.005) < 4.5)
        // 小的 maxOpacity 远低于极限：原样给出。
        #expect(safe(.white, texts, tint: .black, max: 0.05, minimum: 3.0) == 0.05)
    }

    // MARK: 本来就紧 / 不达标

    @Test func tightContrastDropsNearZero() {
        // #949494 在白底上约 3.03:1，刚过 3.0：压暗一点点就不达标。
        let texts = [hex("#949494")]
        let opacity = safe(.white, texts, tint: .black, max: 0.3, minimum: 3.0)
        #expect(opacity >= 0 && opacity < 0.01)
        #expect(lowestRatio(.white, texts, tint: .black, opacity: opacity) >= 3.0)
    }

    @Test func failingContrastNeverGetsWorse() {
        // #A0A0A0 在 #E0E0E0 上远不到 3.0：拉低对比度的色调降到 0，提高对比度的不受限制。
        let background = hex("#E0E0E0")
        let texts = [hex("#A0A0A0")]
        #expect(safe(background, texts, tint: .black, max: 0.3, minimum: 3.0) == 0)
        #expect(safe(background, texts, tint: .white, max: 0.3, minimum: 3.0) == 0.3)
    }

    @Test func maxOpacityIsClamped() {
        let texts = [RGBAColor.black]
        // 色调与背景相同：对比度不变，给满（不超过 1）。
        #expect(safe(.white, texts, tint: .white, max: 2, minimum: 4.5) == 1)
        #expect(safe(.white, texts, tint: .black, max: 0, minimum: 4.5) == 0)
        #expect(safe(.white, texts, tint: .black, max: -1, minimum: 4.5) == 0)
        #expect(safe(.white, texts, tint: .black, max: .nan, minimum: 4.5) == 0)
        #expect(safe(.white, [], tint: .black, max: 0.4, minimum: 4.5) == 0.4)
    }

    // MARK: 主题配色 + ThemeValidator 阈值

    @Test func themeColorsKeepValidatorThresholds() {
        let tints = [hex("#0B1026"), hex("#FFB247"), hex("#7A828C"), hex("#C9D3DD"), .white, .black]
        for mode in [ThemeColorMode.light, .dark] {
            let colors = ThemeResolver.resolve(DefaultTheme.manifest, mode: mode).colors
            for tint in tints {
                let opacity = WeatherBackgroundTint.safeOpacity(for: colors, tint: tint, maxOpacity: 0.6)
                #expect(opacity >= 0 && opacity <= 0.6)
                let tinted = WeatherBackgroundTint.tinted(colors.background, with: tint, opacity: opacity)
                for role in ThemeValidator.fallbackOrder {
                    for requirement in ThemeValidator.requirements(for: role) where requirement.backdrop == .background {
                        let before = RGBAColor.contrastRatio(foreground: colors[role], over: colors.background)
                        let after = RGBAColor.contrastRatio(foreground: colors[role], over: tinted)
                        #expect(after >= min(requirement.minimum, before), "\(mode) \(tint) \(role)")
                    }
                }
            }
        }
    }

    @Test func themeColorsTightAccentLimitsTint() {
        // 强调色只比 3.0 高一点：即使文字很宽裕，色调也被强调色压到很低。
        var colors = ThemeResolver.resolve(DefaultTheme.manifest, mode: .light).colors
        colors.background = .white
        colors.surface = .white
        colors.textPrimary = .black
        colors.textSecondary = hex("#555555")
        colors.accent = hex("#949494")
        colors.progress = colors.accent
        colors.danger = hex("#555555")
        #expect(WeatherBackgroundTint.safeOpacity(for: colors, tint: .black, maxOpacity: 0.3) < 0.01)
        colors.accent = hex("#555555")
        colors.progress = colors.accent
        #expect(WeatherBackgroundTint.safeOpacity(for: colors, tint: .black, maxOpacity: 0.3) > 0.1)
    }
}
