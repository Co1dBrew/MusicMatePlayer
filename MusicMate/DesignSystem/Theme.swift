import Foundation
import MusicMateCore
import SwiftUI

/// SwiftUI 侧的主题值（PRD FR-TH-01/03、12.3；ARCHITECTURE 第 4 节）。由 `ResolvedThemeTokens` 构造，
/// 经 `@Environment(\.theme)` 下发；页面的颜色、字体、形状、动效一律从这里取，不硬编码。
///
/// - 根视图用 `.themeRoot(_:weather:)` 注入当前主题；没有注入时（预览、单测）是默认主题浅色 `Theme.defaultLight`。
/// - 主题中心预览别的主题：`Theme(tokens: store.resolvedTokens(for: definition, systemIsDark:),
///   packageDirectory: definition.packageDirectory)`。
nonisolated struct Theme: Equatable, Sendable {
    /// 构造用的 Token：模式已确定，颜色已补齐并做过对比度回退。
    let tokens: ResolvedThemeTokens
    /// 全部颜色角色。
    let colors: ThemePalette
    /// 字体（系统字体 + design / 字重 / 缩放，保持 Dynamic Type）与字距。页面用 `.themedFont(_:)`。
    let typography: ThemeTypography
    /// 动效参数；Reduce Motion 打开时为 none。
    let motion: ThemeMotion
    /// 导入主题的包根目录（`.packageFile` 图片相对它）；内置主题为 nil。
    let packageDirectory: URL?

    init(tokens: ResolvedThemeTokens, packageDirectory: URL? = nil, reduceMotion: Bool = false) {
        self.tokens = tokens
        colors = ThemePalette(tokens.colors)
        typography = ThemeTypography(tokens.typography)
        motion = ThemeMotion(tokens.motion, reduceMotion: reduceMotion)
        self.packageDirectory = packageDirectory
    }

    var id: String { tokens.themeId }
    /// 渲染模式对应的配色方案（与 `.themeRoot(_:weather:)` 给窗口的一致）。
    var colorScheme: ColorScheme { tokens.mode == .dark ? .dark : .light }
    /// 形状与布局参数（pt；shadowOpacity、artworkScale 为比例）。
    var shape: ShapeTokens { tokens.shape }
    /// 正在播放页的布局模板。
    var layoutId: ThemeLayoutID { tokens.layoutId }
    /// 图片引用（模式回退时已去掉 background 与 texture）。`.packageFile` 配合 `packageDirectory` 使用。
    var assets: ThemeAssets { tokens.assets }
    /// 主题没有声明当前模式，颜色改用了默认主题（界面可以给出提示）。
    var usedModeFallback: Bool { tokens.usedModeFallback }
    /// 阴影颜色：黑色 × shadowOpacity。
    var shadowColor: Color { Color.black.opacity(tokens.shape.shadowOpacity) }

    /// 环境默认值：默认主题浅色。
    static let defaultLight = Theme(tokens: ThemeResolver.resolve(DefaultTheme.manifest, mode: .light))

    /// 按指定模式渲染某个主题（预览、主题列表里分别看浅色和深色）。导入主题与 ThemeStore 一样先过可读性回退。
    static func preview(_ definition: ThemeDefinition, mode: ThemeColorMode, reduceMotion: Bool = false) -> Theme {
        let tokens = ThemeStore.resolve(definition, policy: mode == .dark ? .dark : .light, systemIsDark: mode == .dark)
        return Theme(tokens: tokens, packageDirectory: definition.packageDirectory, reduceMotion: reduceMotion)
    }
}

/// 主题的全部颜色角色（`ThemeColorRole`）→ SwiftUI `Color`。
nonisolated struct ThemePalette: Equatable, Sendable {
    let background: Color
    let surface: Color
    let surfaceSecondary: Color
    let textPrimary: Color
    let textSecondary: Color
    let accent: Color
    let progress: Color
    let separator: Color
    let danger: Color
    let onAccent: Color

    init(_ colors: ThemeColors) {
        background = Color(colors.background)
        surface = Color(colors.surface)
        surfaceSecondary = Color(colors.surfaceSecondary)
        textPrimary = Color(colors.textPrimary)
        textSecondary = Color(colors.textSecondary)
        accent = Color(colors.accent)
        progress = Color(colors.progress)
        separator = Color(colors.separator)
        danger = Color(colors.danger)
        onAccent = Color(colors.onAccent)
    }

    subscript(role: ThemeColorRole) -> Color {
        switch role {
        case .background: background
        case .surface: surface
        case .surfaceSecondary: surfaceSecondary
        case .textPrimary: textPrimary
        case .textSecondary: textSecondary
        case .accent: accent
        case .progress: progress
        case .separator: separator
        case .danger: danger
        case .onAccent: onAccent
        }
    }
}

/// 动效参数。Reduce Motion 打开时视为 none（不做旋转、视差、弹性等动画），由 `.themeRoot(_:weather:)` 读取系统设置后传入。
nonisolated struct ThemeMotion: Equatable, Sendable {
    let preset: MotionPreset
    /// 0–1；preset 为 none 时为 0。
    let intensity: Double
    /// 秒。
    let duration: Double

    init(_ tokens: MotionTokens, reduceMotion: Bool) {
        preset = reduceMotion ? .none : tokens.preset
        intensity = preset == .none ? 0 : tokens.intensity
        duration = tokens.duration
    }

    /// 是否做装饰动画（唱片旋转、图片淡入、按下缩放等）。
    var isEnabled: Bool { preset != .none }

    /// 状态变化用的动画；none 时为 nil（`withAnimation(nil)` 即不做动画）。
    var animation: Animation? {
        switch preset {
        case .none: nil
        case .subtle: .smooth(duration: duration)
        case .lively: .spring(duration: duration, bounce: 0.15 + 0.25 * intensity)
        }
    }
}

extension ThemeDefinition {
    /// 导入主题的包根目录（manifest 里 `.packageFile` 路径相对它）；内置主题为 nil。
    nonisolated var packageDirectory: URL? {
        switch origin {
        case .builtIn: nil
        case .imported(let directory): directory
        }
    }
}

extension Color {
    /// Core 的 sRGB 颜色 → SwiftUI。
    nonisolated init(_ rgba: RGBAColor) {
        self.init(.sRGB, red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha)
    }
}

private nonisolated struct ThemeEnvironmentKey: EnvironmentKey {
    static let defaultValue = Theme.defaultLight
}

extension EnvironmentValues {
    /// 当前主题（`.themeRoot(_:weather:)` 注入；默认是默认主题浅色）。
    nonisolated var theme: Theme {
        get { self[ThemeEnvironmentKey.self] }
        set { self[ThemeEnvironmentKey.self] = newValue }
    }
}
