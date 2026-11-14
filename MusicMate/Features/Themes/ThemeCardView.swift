import MusicMateCore
import SwiftUI

/// 主题中心网格里的卡片：缩略图、名称、作者（可选）、布局标签、版本、Pro 锁标、“使用中”标记。
/// 整张卡片是一个无障碍元素，标签见 `ThemeCardState.accessibilityLabel`。
struct ThemeCardView: View {
    let definition: ThemeDefinition
    let state: ThemeCardState
    let tokens: ResolvedThemeTokens

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ThemeThumbnailView(definition: definition, tokens: tokens)
                .aspectRatio(4.0 / 3.0, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: theme.shape.artworkRadius, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    badges.padding(6)
                }
            Text(state.name)
                .themedFont(.headline)
                .foregroundStyle(theme.colors.textPrimary)
                .lineLimit(2)
            // 没有作者时也占一行（透明），让同一行的卡片等高。
            Text(state.author ?? " ")
                .themedFont(.caption)
                .foregroundStyle(theme.colors.textSecondary)
                .lineLimit(1)
                .opacity(state.author == nil ? 0 : 1)
            HStack(spacing: 6) {
                ThemeTag(text: state.layoutName)
                Text(verbatim: "v\(state.version)")
                    .themedFont(.caption2)
                    .foregroundStyle(theme.colors.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedCard()
        .overlay {
            if state.isActive {
                RoundedRectangle(cornerRadius: theme.shape.cornerRadius, style: .continuous)
                    .strokeBorder(theme.colors.accent, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(state.accessibilityLabel))
        .accessibilityAddTraits(state.isActive ? .isSelected : [])
    }

    private var badges: some View {
        HStack(spacing: 4) {
            if state.isActive {
                ThemeBadge(text: "使用中", systemImage: "checkmark.circle.fill", prominent: true)
            }
            if state.isLocked {
                ThemeBadge(text: "Pro", systemImage: "lock.fill")
            }
        }
    }
}

/// 主题缩略图：导入主题带预览图时显示预览图（等比完整显示、不裁切，竖版预览图两侧露出该主题的背景色）；否则用该主题的 Token 实时画一个迷你“正在播放”示意
/// （占位封面 + 标题条 + 进度条，不用真实封面）。装饰图，不参与无障碍。
struct ThemeThumbnailView: View {
    let definition: ThemeDefinition
    let tokens: ResolvedThemeTokens

    var body: some View {
        let local = Theme(tokens: tokens, packageDirectory: definition.packageDirectory)
        Group {
            if !definition.isBuiltIn, let preview = definition.manifest.assets.preview {
                ThemeImageView(source: preview, packageDirectory: definition.packageDirectory, fill: .fit(alignment: .center))
                    .background(local.colors.background)
            } else {
                MiniNowPlayingSketch(seed: definition.id)
            }
        }
        .environment(\.theme, local)
        .accessibilityHidden(true)
    }
}

/// 迷你“正在播放”示意：颜色全部取环境里的（该卡片的）主题。
private struct MiniNowPlayingSketch: View {
    let seed: String

    @Environment(\.theme) private var theme

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let cover = max(8, min(width * 0.42, height * 0.46))
            VStack(spacing: height * 0.045) {
                artwork(size: cover)
                VStack(spacing: height * 0.025) {
                    Capsule()
                        .fill(theme.colors.textPrimary)
                        .frame(width: width * 0.46, height: max(3, height * 0.045))
                    Capsule()
                        .fill(theme.colors.textSecondary)
                        .frame(width: width * 0.3, height: max(2, height * 0.032))
                }
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.colors.separator)
                    Capsule()
                        .fill(theme.colors.progress)
                        .frame(width: width * 0.62 * 0.4)
                }
                .frame(width: width * 0.62, height: max(2, height * 0.025))
                HStack(spacing: width * 0.08) {
                    Circle().fill(theme.colors.textSecondary).frame(width: cover * 0.14)
                    Circle().fill(theme.colors.accent).frame(width: cover * 0.24)
                    Circle().fill(theme.colors.textSecondary).frame(width: cover * 0.14)
                }
            }
            .frame(width: width, height: height)
        }
        .themedBackground()
    }

    @ViewBuilder
    private func artwork(size: CGFloat) -> some View {
        if theme.layoutId == .vinyl {
            ZStack {
                Circle().fill(theme.colors.surfaceSecondary)
                Circle()
                    .strokeBorder(theme.colors.separator, lineWidth: max(1, size * 0.02))
                    .padding(size * 0.12)
                ArtworkView(source: .placeholder(seed: seed), size: size * 0.42)
                    .clipShape(Circle())
            }
            .frame(width: size, height: size)
        } else {
            ArtworkView(source: .placeholder(seed: seed), size: size)
        }
    }
}

// MARK: - 主题中心共用的小组件

/// 分区标题。
struct ThemeSectionHeader: View {
    let title: LocalizedStringKey

    @Environment(\.theme) private var theme

    var body: some View {
        Text(title)
            .themedFont(.title3, weight: .bold)
            .foregroundStyle(theme.colors.textPrimary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// 小标签（布局等）。
struct ThemeTag: View {
    let text: String

    @Environment(\.theme) private var theme

    var body: some View {
        Text(text)
            .themedFont(.caption2, weight: .semibold)
            .foregroundStyle(theme.colors.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(theme.colors.surfaceSecondary))
    }
}

/// 标记（“使用中”、Pro 锁）。
struct ThemeBadge: View {
    let text: LocalizedStringKey
    let systemImage: String
    var prominent = false

    @Environment(\.theme) private var theme

    var body: some View {
        Label(text, systemImage: systemImage)
            .labelStyle(.titleAndIcon)
            .themedFont(.caption2, weight: .semibold)
            .foregroundStyle(prominent ? theme.colors.onAccent : theme.colors.textPrimary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Capsule().fill(prominent ? theme.colors.accent : theme.colors.surface))
    }
}

/// 元信息的一行：左标题、右值。
struct ThemeInfoRow: View {
    let title: LocalizedStringKey
    let value: String

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.textSecondary)
            Spacer(minLength: 12)
            Text(value)
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.textPrimary)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// 一条说明（警告、对比度回退、冲突、图标跟随结果）：图标 + 文字，可带一行细节。
struct ThemeNoteRow: View {
    let text: String
    var detail: String?
    var systemImage = "exclamationmark.triangle"

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: systemImage)
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(text)
                    .themedFont(.subheadline)
                    .foregroundStyle(theme.colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .themedFont(.caption)
                        .foregroundStyle(theme.colors.textSecondary)
                }
            }
            Spacer(minLength: 0)
        }
        .themedCard()
        .accessibilityElement(children: .combine)
    }
}

/// 可关闭的提示条（Pro 失效回退、图标跟随主题没换图标的原因）。
struct ThemeNoticeBanner: View {
    let message: String
    let systemImage: String
    let onDismiss: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: systemImage)
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.accent)
                .accessibilityHidden(true)
            Text(message)
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onDismiss) {
                Label("关闭提示", systemImage: "xmark")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.themedIcon(.footnote))
        }
        .themedCard()
    }
}
