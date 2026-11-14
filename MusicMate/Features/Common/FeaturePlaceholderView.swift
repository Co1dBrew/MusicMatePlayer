import SwiftUI

/// 尚未实现的页面占位（各标签页的根视图在对应单元完成前使用）。
struct FeaturePlaceholderView: View {
    let systemImage: String
    let title: LocalizedStringKey
    let message: LocalizedStringKey

    @Environment(\.theme) private var theme

    var body: some View {
        ViewThatFits(in: .vertical) {
            panel
            ScrollView { panel }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .themedBackground()
    }

    private var panel: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .themedFont(.largeTitle, weight: .semibold)
                .foregroundStyle(theme.colors.textSecondary)
                .accessibilityHidden(true)
            Text(title)
                .themedFont(.title3, weight: .semibold)
                .foregroundStyle(theme.colors.textPrimary)
            Text(message)
                .themedFont(.body)
                .foregroundStyle(theme.colors.textSecondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 440)
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}
