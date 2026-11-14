import MusicMateCore
import SwiftUI

/// 有效配色方案（ThemeSpec README 第 6 节；与 Core `ThemeResolver.effectiveMode` 一致）：
/// 用户强制浅色 / 深色 → 用它；跟随系统时，只声明 light 或 dark 的主题 → 用主题的；auto 主题 → 系统。
nonisolated enum ThemeColorSchemePolicy {
    /// 需要覆盖系统时的配色方案；nil 表示跟随系统（不设置 `preferredColorScheme`）。
    static func override(policy: AppearanceMode, themeAppearance: ThemeAppearance) -> ColorScheme? {
        switch policy {
        case .light: .light
        case .dark: .dark
        case .system:
            switch themeAppearance {
            case .light: .light
            case .dark: .dark
            case .auto: nil
            }
        }
    }

    /// 实际配色方案：有覆盖用覆盖值，否则用系统的。
    static func effective(policy: AppearanceMode, themeAppearance: ThemeAppearance, system: ColorScheme) -> ColorScheme {
        override(policy: policy, themeAppearance: themeAppearance) ?? system
    }
}

extension View {
    /// 根视图注入主题（只在 App 根上用一次）：按策略 → 主题声明模式 → 系统得出配色方案，只在需要覆盖时设置
    /// `preferredColorScheme`；解析当前主题的 Token，把 `Theme` 放进 `@Environment(\.theme)`，并设 `.tint(accent)`。
    /// Reduce Motion 打开时注入的 `theme.motion` 为 none。
    func themeRoot(_ store: ThemeStore) -> some View {
        modifier(ThemeRootModifier(store: store))
    }
}

private struct ThemeRootModifier: ViewModifier {
    let store: ThemeStore

    /// 修饰符上方的配色方案。不覆盖时它就是系统的；覆盖后整个窗口（包括这里）都会变成覆盖值，那时用不到它。
    @Environment(\.colorScheme) private var environmentColorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let active = store.activeTheme
        let override = ThemeColorSchemePolicy.override(
            policy: store.appearanceMode,
            themeAppearance: active.manifest.appearance
        )
        let scheme = override ?? environmentColorScheme
        let theme = Theme(
            tokens: store.resolvedTokens(systemIsDark: scheme == .dark),
            packageDirectory: active.packageDirectory,
            reduceMotion: reduceMotion
        )
        content
            .environment(\.theme, theme)
            .tint(theme.colors.accent)
            .preferredColorScheme(override)
    }
}
