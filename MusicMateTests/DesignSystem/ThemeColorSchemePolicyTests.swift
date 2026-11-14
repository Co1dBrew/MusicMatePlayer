import MusicMateCore
import SwiftUI
import Testing
@testable import MusicMate

/// 有效配色方案：用户强制 → 主题声明的单一模式 → 系统。
struct ThemeColorSchemePolicyTests {
    @Test(arguments: AppearanceMode.allCases, ThemeAppearance.allCases)
    func overrideAndEffectiveScheme(policy: AppearanceMode, appearance: ThemeAppearance) {
        let expectedOverride: ColorScheme? = switch (policy, appearance) {
        case (.light, _): .light
        case (.dark, _): .dark
        case (.system, .light): .light
        case (.system, .dark): .dark
        case (.system, .auto): nil
        }
        #expect(ThemeColorSchemePolicy.override(policy: policy, themeAppearance: appearance) == expectedOverride)

        for system in [ColorScheme.light, .dark] {
            let effective = ThemeColorSchemePolicy.effective(policy: policy, themeAppearance: appearance, system: system)
            #expect(effective == (expectedOverride ?? system))
            // 与 Core 的渲染模式一致：Token 的颜色模式与界面配色方案不会错开。
            let mode = ThemeResolver.effectiveMode(appearance: appearance, policy: policy, systemIsDark: system == .dark)
            #expect(effective == (mode == .dark ? .dark : .light))
        }
    }

    @Test func autoThemeFollowingSystemNeverOverrides() {
        #expect(ThemeColorSchemePolicy.override(policy: .system, themeAppearance: .auto) == nil)
        #expect(ThemeColorSchemePolicy.effective(policy: .system, themeAppearance: .auto, system: .dark) == .dark)
        #expect(ThemeColorSchemePolicy.effective(policy: .system, themeAppearance: .auto, system: .light) == .light)
    }

    @Test func userPolicyBeatsThemeDeclaration() {
        // 只有深色的主题被用户强制为浅色：用浅色（颜色由 Core 回退到默认主题浅色）。
        #expect(ThemeColorSchemePolicy.effective(policy: .light, themeAppearance: .dark, system: .dark) == .light)
        #expect(ThemeColorSchemePolicy.effective(policy: .dark, themeAppearance: .light, system: .light) == .dark)
    }
}
