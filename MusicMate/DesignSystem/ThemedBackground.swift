import MusicMateCore
import SwiftUI

extension View {
    /// 页面背景，按 ThemeSpec 7.4 从下到上：background 色 → 背景图（cover 铺满，按 focus 裁切，× opacity）
    /// → 纹理（平铺，× opacity）→ 天气背景效果（打开时，`WeatherBackgroundLayer`）→ 装饰图（只在给出 `decoration` 位置时显示，
    /// 位置由布局模板决定）。
    /// 背景铺到安全区以外，装饰图留在内容区域内；都不参与无障碍、不接收点击。
    func themedBackground(decoration: UnitPoint? = nil) -> some View {
        modifier(ThemedBackgroundModifier(decoration: decoration))
    }
}

/// 主题背景层（`.themedBackground()` 用它）。单独使用时请自己加 `.ignoresSafeArea()`。
struct ThemedBackgroundView: View {
    @Environment(\.theme) private var theme
    @Environment(\.weatherBackgroundEffect) private var weatherEffect

    var body: some View {
        ZStack {
            theme.colors.background
            if let background = theme.assets.background {
                ThemeImageView(
                    source: background.source,
                    packageDirectory: theme.packageDirectory,
                    fill: .cover(focus: background.focus)
                )
                .opacity(background.opacity)
            }
            if let texture = theme.assets.texture {
                ThemeImageView(source: texture.source, packageDirectory: theme.packageDirectory, fill: .tile)
                    .opacity(texture.opacity)
            }
            // 天气背景效果（FR-WX-09，设置 > 外观里打开）：在背景图、纹理之上，仍在内容之下；强度按当前主题的对比度把关。
            if let weatherEffect {
                WeatherBackgroundLayer(effect: weatherEffect, colors: theme.tokens.colors, isDark: theme.colorScheme == .dark)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct ThemedBackgroundModifier: ViewModifier {
    /// 装饰图最多占内容区域的宽、高比例。
    private static let decorationWidthFraction: CGFloat = 0.5
    private static let decorationHeightFraction: CGFloat = 0.35

    let decoration: UnitPoint?
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            // 先加的 background 在上层：装饰图压在背景图上、内容之下。
            .background {
                if let decoration, let image = theme.assets.decoration {
                    decorationLayer(image, at: decoration)
                }
            }
            .background {
                ThemedBackgroundView()
                    .ignoresSafeArea()
            }
    }

    private func decorationLayer(_ image: ThemeImageRef, at placement: UnitPoint) -> some View {
        GeometryReader { proxy in
            let inset = theme.shape.spacing
            let box = CGSize(
                width: max(0, proxy.size.width * Self.decorationWidthFraction),
                height: max(0, proxy.size.height * Self.decorationHeightFraction)
            )
            let room = CGSize(
                width: max(0, proxy.size.width - 2 * inset - box.width),
                height: max(0, proxy.size.height - 2 * inset - box.height)
            )
            ThemeImageView(source: image.source, packageDirectory: theme.packageDirectory, fill: .fit(alignment: placement))
                .frame(width: box.width, height: box.height)
                .position(
                    x: inset + room.width * placement.x + box.width / 2,
                    y: inset + room.height * placement.y + box.height / 2
                )
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

#Preview("主题背景") {
    TabView {
        ForEach(BuiltInThemes.all) { definition in
            let mode: ThemeColorMode = definition.manifest.appearance == .light ? .light : .dark
            let theme = Theme.preview(definition, mode: mode)
            VStack(spacing: 12) {
                Text(definition.displayName).themedFont(.largeTitle)
                Text(verbatim: definition.id).themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
            }
            .foregroundStyle(theme.colors.textPrimary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .themedBackground(decoration: .bottomTrailing)
            .environment(\.theme, theme)
            .environment(\.colorScheme, theme.colorScheme)
        }
    }
    .tabViewStyle(.page)
}
