import MusicMateCore
import SwiftUI

/// 推荐的来源标注（PRD FR-REC-02：“来自 Apple Music 推荐”与“根据本地规则”两种，不混用）。
/// 文案取 Core 的 `RecommendationSource.label`；两种来源的图标与配色也不同，一眼能分开。放在分区标题下方或卡片上。
///
///     RecommendationSourceBadge(source: .appleMusic)   // Apple Music 返回的推荐货架、相似艺人、电台
///     RecommendationSourceBadge(source: .localRules)   // 本 App 在端上按本地规则算出的推荐（LocalRecommender）
struct RecommendationSourceBadge: View {
    let source: RecommendationSource
    @Environment(\.theme) private var theme

    var body: some View {
        Label {
            Text(verbatim: source.label)
        } icon: {
            Image(systemName: source.badgeSystemImage)
        }
        .themedFont(.caption, weight: .semibold)
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(tint.opacity(0.14), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("来源：\(source.label)"))
    }

    private var tint: Color {
        switch source {
        case .appleMusic: theme.colors.accent
        case .localRules: theme.colors.textSecondary
        }
    }
}

extension RecommendationSource {
    /// 来源标注的图标（两种来源各用一个）。
    var badgeSystemImage: String {
        switch self {
        case .appleMusic: "sparkles"
        case .localRules: "iphone"
        }
    }
}
