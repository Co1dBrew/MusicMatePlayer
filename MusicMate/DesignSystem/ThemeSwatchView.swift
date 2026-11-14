import MusicMateCore
import SwiftUI

/// 主题色样（主题中心卡片用）：background 底上一块 surface 卡片，内有 textPrimary / textSecondary 两条“文字”
/// 和一个 accent 圆点。只用传入的 Token（通常是 `store.resolvedTokens(for:systemIsDark:)`），不读环境主题；
/// 装饰性，不参与无障碍（卡片自己显示主题名）。
struct ThemeSwatchView: View {
    let tokens: ResolvedThemeTokens
    var size = CGSize(width: 72, height: 48)

    var body: some View {
        let palette = ThemePalette(tokens.colors)
        let radius = min(tokens.shape.cornerRadius, size.height / 4)
        let outer = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let inset = size.height * 0.14
        ZStack {
            outer.fill(palette.background)
            RoundedRectangle(cornerRadius: max(0, radius - inset / 2), style: .continuous)
                .fill(palette.surface)
                .padding(inset)
            VStack(alignment: .leading, spacing: size.height * 0.08) {
                Capsule()
                    .fill(palette.textPrimary)
                    .frame(width: size.width * 0.42, height: size.height * 0.1)
                Capsule()
                    .fill(palette.textSecondary)
                    .frame(width: size.width * 0.28, height: size.height * 0.08)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(inset * 2)
            Circle()
                .fill(palette.accent)
                .frame(width: size.height * 0.26, height: size.height * 0.26)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(inset * 2)
        }
        .frame(width: size.width, height: size.height)
        .overlay {
            outer.strokeBorder(palette.separator, lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}

#Preview("主题色样") {
    VStack(alignment: .leading, spacing: 12) {
        ForEach(BuiltInThemes.all) { definition in
            HStack(spacing: 12) {
                ForEach(ThemeColorMode.allCases, id: \.self) { mode in
                    ThemeSwatchView(tokens: ThemeStore.resolve(
                        definition,
                        policy: mode == .dark ? .dark : .light,
                        systemIsDark: mode == .dark
                    ))
                }
                Text(definition.displayName).themedFont(.subheadline)
            }
        }
    }
    .padding()
}
