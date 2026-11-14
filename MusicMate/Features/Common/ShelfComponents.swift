import SwiftUI

// 首页与“为你推荐”共用的分区组件：分区标题、空态 / 失败态卡片、横向货架在竖向标签栏下的裁剪。

/// 分区标题（title2 粗体，VoiceOver 标为标题）。
struct ShelfSectionHeader: View {
    private let title: Text
    @Environment(\.theme) private var theme

    init(title: LocalizedStringKey) {
        self.title = Text(title)
    }

    /// 标题来自数据（Apple Music 货架标题、带艺人名的标题）时用，不当作本地化键。
    init(verbatim title: String) {
        self.title = Text(verbatim: title)
    }

    var body: some View {
        title
            .themedFont(.title2, weight: .bold)
            .foregroundStyle(theme.colors.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// 分区的空态与失败态卡片（失败时带“重试”）。
struct ShelfMessageView: View {
    let systemImage: String
    let title: LocalizedStringKey
    let message: String
    var retry: (() -> Void)?
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .themedFont(.title2)
                .foregroundStyle(theme.colors.textSecondary)
                .accessibilityHidden(true)
            Text(title)
                .themedFont(.headline)
                .foregroundStyle(theme.colors.textPrimary)
            Text(message)
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
            if let retry {
                Button(action: retry) {
                    Label("重试", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.themedPrimary)
                .padding(.top, 4)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .themedCard()
    }
}

/// 系统把标签栏摆成竖向悬浮条时（iPhone Duo 外屏；iOS 27.1 起 `toolbarVerticalEdge` 非 nil），把横向货架裁在安全区内。
/// 安全区已含竖条（列宽、滚到底的边距都按它算），但 ScrollView 在滚动方向上会铺进安全区，静止时第二列从竖条的玻璃下面穿过、
/// 和标签图标叠在一起。裁的是外层 frame（布局在安全区内），不是 ScrollView 自己。其他情况（普通 iPhone、横屏、iPad）不变。
struct VerticalToolbarShelfClip: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.modifier(Clip())
        } else {
            content
        }
    }

    @available(iOS 27.1, *)
    private struct Clip: ViewModifier {
        @Environment(\.toolbarVerticalEdge) private var verticalEdge

        func body(content: Content) -> some View {
            if verticalEdge != nil {
                content
                    .frame(maxWidth: .infinity)
                    .clipped()
            } else {
                content
            }
        }
    }
}
