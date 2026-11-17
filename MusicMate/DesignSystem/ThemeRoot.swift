import Combine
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
    /// 同时按天气背景效果开关、`weather` 的当前天气、减弱动态效果与低电量模式选出 `WeatherBackgroundEffect`，
    /// 放进 `@Environment(\.weatherBackgroundEffect)`（各页的 `ThemedBackgroundView` 绘制；`weather` 为 nil 时没有效果）。
    func themeRoot(_ store: ThemeStore, weather: WeatherStore? = nil) -> some View {
        modifier(ThemeRootModifier(store: store, weather: weather))
    }
}

private struct ThemeRootModifier: ViewModifier {
    let store: ThemeStore
    let weather: WeatherStore?

    /// 低电量模式：天气背景效果暂停粒子，只留静态色调（`NSProcessInfoPowerStateDidChange` 时更新）。
    @State private var lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled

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
        // 天气背景效果（FR-WX-09）：只是渲染层，选择是纯函数，不碰播放。
        let weatherEffect = WeatherBackgroundEffect.select(
            enabled: store.weatherBackgroundEffectsEnabled,
            category: weather?.currentCategory,
            isDaylight: weather?.isDaylight,
            reduceMotion: reduceMotion,
            lowPowerMode: lowPowerMode
        )
        content
            .environment(\.theme, theme)
            .environment(\.weatherBackgroundEffect, weatherEffect)
            .tint(theme.colors.accent)
            .preferredColorScheme(override)
            // 系统可能在任意线程发这个通知：回主线程再读当前值。
            .onReceive(
                NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: DispatchQueue.main)
            ) { _ in
                lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
    }
}
