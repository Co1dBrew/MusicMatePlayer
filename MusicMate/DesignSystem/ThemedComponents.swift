import MusicMateCore
import SwiftUI

// MARK: - 卡片与列表行

extension View {
    /// 卡片：surface 背景、cornerRadius 圆角、borderWidth 描边（separator 色）、主题阴影；
    /// `padded` 为 true 时内边距取主题 spacing，内容按圆角裁切。
    func themedCard(padded: Bool = true) -> some View {
        modifier(ThemedCardModifier(padded: padded))
    }

    /// 列表行：surface 背景、separator 色分隔线。所在 List 请加 `.scrollContentBackground(.hidden)` 与
    /// `.themedBackground()`，让主题背景透出来。
    func themedListRowBackground() -> some View {
        modifier(ThemedListRowModifier())
    }
}

private struct ThemedCardModifier: ViewModifier {
    let padded: Bool
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.shape.cornerRadius, style: .continuous)
        content
            .padding(padded ? theme.shape.spacing : 0)
            .clipShape(shape)
            .background {
                shape
                    .fill(theme.colors.surface)
                    .shadow(color: theme.shadowColor, radius: theme.shape.shadowRadius, y: theme.shape.shadowRadius / 3)
            }
            .overlay {
                if theme.shape.borderWidth > 0 {
                    shape.strokeBorder(theme.colors.separator, lineWidth: theme.shape.borderWidth)
                }
            }
    }
}

private struct ThemedListRowModifier: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .listRowBackground(theme.colors.surface)
            .listRowSeparatorTint(theme.colors.separator)
    }
}

// MARK: - 按钮

/// 触控区下限（PRD 13 节：可交互控件 ≥ 44×44 pt）。
nonisolated enum ThemeMetrics {
    static let minimumHitSize: CGFloat = 44
}

/// 主按钮：accent 底、onAccent 字（headline），圆角取 cornerRadius，高度 ≥ 44。禁用时改用 surfaceSecondary / textSecondary。
/// 需要占满宽度时给标签加 `.frame(maxWidth: .infinity)`。
struct ThemedPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ThemedPrimaryButton(configuration: configuration)
    }
}

/// 图标按钮：触控区 ≥ 44×44；默认 textPrimary 色图标，`prominent` 时为 accent 圆底 + onAccent 图标（如播放键）。
/// 标签用 `Label("播放", systemImage: "play.fill")`（样式里只显示图标，VoiceOver 读文字），或给 Image 加 `accessibilityLabel`。
struct ThemedIconButtonStyle: ButtonStyle {
    var textStyle: ThemeTextStyle = .title3
    var prominent: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        ThemedIconButton(configuration: configuration, textStyle: textStyle, prominent: prominent)
    }
}

extension ButtonStyle where Self == ThemedPrimaryButtonStyle {
    /// `.buttonStyle(.themedPrimary)`
    static var themedPrimary: ThemedPrimaryButtonStyle { ThemedPrimaryButtonStyle() }
}

extension ButtonStyle where Self == ThemedIconButtonStyle {
    /// `.buttonStyle(.themedIcon)`
    static var themedIcon: ThemedIconButtonStyle { ThemedIconButtonStyle() }

    /// `.buttonStyle(.themedIcon(.largeTitle, prominent: true))`
    static func themedIcon(_ textStyle: ThemeTextStyle, prominent: Bool = false) -> ThemedIconButtonStyle {
        ThemedIconButtonStyle(textStyle: textStyle, prominent: prominent)
    }
}

private struct ThemedPrimaryButton: View {
    let configuration: ButtonStyleConfiguration

    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.shape.cornerRadius, style: .continuous)
        configuration.label
            .themedFont(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(isEnabled ? theme.colors.onAccent : theme.colors.textSecondary)
            .padding(.horizontal, theme.shape.spacing)
            .padding(.vertical, 12)
            .frame(minWidth: ThemeMetrics.minimumHitSize, minHeight: ThemeMetrics.minimumHitSize)
            .background(isEnabled ? theme.colors.accent : theme.colors.surfaceSecondary, in: shape)
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed && theme.motion.isEnabled ? 0.97 : 1)
            .animation(theme.motion.animation, value: configuration.isPressed)
    }
}

private struct ThemedIconButton: View {
    let configuration: ButtonStyleConfiguration
    let textStyle: ThemeTextStyle
    let prominent: Bool

    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .labelStyle(.iconOnly)
            .themedFont(textStyle, weight: .semibold)
            .foregroundStyle(foreground)
            .padding(prominent ? 14 : 0)
            .frame(minWidth: ThemeMetrics.minimumHitSize, minHeight: ThemeMetrics.minimumHitSize)
            .background {
                if prominent {
                    Circle().fill(isEnabled ? theme.colors.accent : theme.colors.surfaceSecondary)
                }
            }
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
            .scaleEffect(configuration.isPressed && theme.motion.isEnabled ? 0.92 : 1)
            .animation(theme.motion.animation, value: configuration.isPressed)
    }

    private var foreground: Color {
        if !isEnabled {
            return theme.colors.textSecondary
        }
        return prominent ? theme.colors.onAccent : theme.colors.textPrimary
    }
}

#Preview("卡片与按钮") {
    ScrollView {
        VStack(spacing: 24) {
            ForEach(BuiltInThemes.all) { definition in
                let theme = Theme.preview(definition, mode: definition.manifest.appearance == .light ? .light : .dark)
                VStack(alignment: .leading, spacing: 12) {
                    Text(definition.displayName).themedFont(.headline)
                        .foregroundStyle(theme.colors.textPrimary)
                    Text("卡片正文示例").themedFont(.subheadline)
                        .foregroundStyle(theme.colors.textSecondary)
                    HStack {
                        Button("应用主题") {}
                            .buttonStyle(.themedPrimary)
                        Button("不可用") {}
                            .buttonStyle(.themedPrimary)
                            .disabled(true)
                        Spacer()
                        Button {} label: { Label("上一首", systemImage: "backward.fill") }
                            .buttonStyle(.themedIcon)
                        Button {} label: { Label("播放", systemImage: "play.fill") }
                            .buttonStyle(.themedIcon(.title2, prominent: true))
                    }
                }
                .themedCard()
                .padding()
                .themedBackground()
                .environment(\.theme, theme)
                .environment(\.colorScheme, theme.colorScheme)
            }
        }
    }
}

#Preview("列表行") {
    List {
        ForEach(0..<6) { index in
            HStack(spacing: 12) {
                ArtworkView(source: .placeholder(seed: "row-\(index)"), size: 44)
                Text(verbatim: "示例曲目 \(index + 1)").themedFont(.body)
            }
            .themedListRowBackground()
        }
    }
    .scrollContentBackground(.hidden)
    .themedBackground()
    .environment(\.theme, .preview(BuiltInThemes.noir, mode: .dark))
    .environment(\.colorScheme, .dark)
}
