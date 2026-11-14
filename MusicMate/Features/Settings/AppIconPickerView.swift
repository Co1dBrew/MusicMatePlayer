import MusicMateCore
import SwiftUI

/// 设置 > 外观 > App 图标（FR-IC-01）：预置图标缩略图网格（选中态、“当前主题建议”、默认标记）与“图标跟随主题”开关。
/// 备用图标经 `ProLockedButton` 门控；切换失败显示原因与重试。系统的更换确认由 iOS 弹出。
/// 自身不带 NavigationStack，由设置页推入。
struct AppIconPickerView: View {
    @Environment(AppIconManager.self) private var icons
    @Environment(\.theme) private var theme

    @ScaledMetric(relativeTo: .body) private var minCellWidth: CGFloat = 136

    var body: some View {
        @Bindable var icons = icons
        ScrollView {
            VStack(alignment: .leading, spacing: theme.shape.spacing) {
                followToggle(isOn: $icons.iconFollowsTheme)
                if let notice = icons.followNotice {
                    noticeCard(notice)
                }
                if let failure = icons.lastError {
                    failureCard(failure)
                }
                if !icons.supportsAlternateIcons {
                    messageCard(Text("这台设备不支持更换 App 图标。"), systemImage: "info.circle.fill", color: theme.colors.textSecondary)
                }
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: minCellWidth), spacing: theme.shape.spacing)],
                    spacing: theme.shape.spacing
                ) {
                    ForEach(icons.options) { option in
                        cell(for: option)
                    }
                }
                Text("更换图标时，系统会弹出提示。")
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
            }
            .padding(theme.shape.spacing)
        }
        .themedBackground()
        .navigationTitle(Text("App 图标"))
    }

    // MARK: 网格

    @ViewBuilder
    private func cell(for option: AppIconOption) -> some View {
        let isSelected = option.id == icons.currentIconID
        let label = AppIconCell(
            option: option,
            isSelected: isSelected,
            isSuggested: option.id == icons.suggestedIconID,
            isLocked: icons.isLocked(option)
        )
        Group {
            if option.isPro {
                ProLockedButton(.alternateIcons, showsLock: false) { choose(option) } label: { label }
            } else {
                Button { choose(option) } label: { label }
            }
        }
        .buttonStyle(.plain)
        .disabled(icons.isChanging || !icons.supportsAlternateIcons)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func choose(_ option: AppIconOption) {
        Task { await icons.setIcon(id: option.id) }
    }

    // MARK: 开关与提示

    private func followToggle(isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 4) {
                Text("图标跟随主题")
                    .themedFont(.body, weight: .semibold)
                    .foregroundStyle(theme.colors.textPrimary)
                Text("应用主题时，如果主题建议了 App 内置的图标，就自动换上；否则保持当前图标。")
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
            }
        }
        .tint(theme.colors.accent)
        .disabled(!icons.supportsAlternateIcons)
        .themedCard()
    }

    private func noticeCard(_ notice: AppIconManager.FollowNotice) -> some View {
        HStack(alignment: .top, spacing: 8) {
            messageRow(Text(verbatim: notice.message), systemImage: "info.circle.fill", color: theme.colors.accent)
            Button { icons.dismissFollowNotice() } label: {
                Label("关闭提示", systemImage: "xmark")
            }
            .buttonStyle(.themedIcon(.footnote))
        }
        .themedCard()
    }

    private func failureCard(_ failure: AppIconManager.Failure) -> some View {
        VStack(alignment: .leading, spacing: theme.shape.spacing) {
            HStack(alignment: .top, spacing: 8) {
                messageRow(Text(verbatim: failure.message), systemImage: "exclamationmark.triangle.fill", color: theme.colors.danger)
                Button { icons.dismissError() } label: {
                    Label("关闭错误提示", systemImage: "xmark")
                }
                .buttonStyle(.themedIcon(.footnote))
            }
            Button {
                Task { await icons.retry() }
            } label: {
                Label("重试", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.themedPrimary)
            .disabled(icons.isChanging)
        }
        .themedCard()
    }

    private func messageCard(_ text: Text, systemImage: String, color: Color) -> some View {
        messageRow(text, systemImage: systemImage, color: color)
            .themedCard()
    }

    private func messageRow(_ text: Text, systemImage: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            text
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 网格里的一格：缩略图（选中描边、未解锁锁标）、名称与标记。整格作为一个无障碍元素朗读。
private struct AppIconCell: View {
    let option: AppIconOption
    let isSelected: Bool
    let isSuggested: Bool
    let isLocked: Bool

    @Environment(\.theme) private var theme
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 72

    var body: some View {
        let corner = iconSize * 0.225
        VStack(spacing: 8) {
            Image(option.previewImageName)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: iconSize, height: iconSize)
                .clipShape(.rect(cornerRadius: corner, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .strokeBorder(theme.colors.separator, lineWidth: 1)
                }
                .padding(5)
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: corner + 5, style: .continuous)
                            .strokeBorder(theme.colors.accent, lineWidth: 3)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if isLocked {
                        Image(systemName: "lock.fill")
                            .imageScale(.small)
                            .foregroundStyle(theme.colors.onAccent)
                            .padding(5)
                            .background(Circle().fill(theme.colors.accent))
                    }
                }
            HStack(spacing: 4) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(theme.colors.accent)
                }
                Text(verbatim: option.title)
                    .themedFont(.subheadline, weight: .semibold)
                    .foregroundStyle(theme.colors.textPrimary)
            }
            VStack(spacing: 4) {
                if option.isDefault {
                    badge(Text("默认"), emphasized: false)
                }
                if isSuggested {
                    badge(Text("当前主题建议"), emphasized: true)
                }
                if !option.isDefault, !isSuggested {
                    // 占位，保持各格高度一致。
                    badge(Text(verbatim: " "), emphasized: false).hidden()
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .padding(.vertical, 12)
        .padding(.horizontal, 8)
        .themedCard(padded: false)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityText))
    }

    private func badge(_ text: Text, emphasized: Bool) -> some View {
        text
            .themedFont(.caption, weight: .medium)
            .foregroundStyle(emphasized ? theme.colors.onAccent : theme.colors.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule().fill(emphasized ? theme.colors.accent : theme.colors.surfaceSecondary))
    }

    private var accessibilityText: String {
        var parts = [option.title]
        if isSelected { parts.append(String(localized: "当前图标")) }
        if option.isDefault { parts.append(String(localized: "默认图标")) }
        if isSuggested { parts.append(String(localized: "当前主题建议")) }
        if isLocked { parts.append(String(localized: "需要 Pro")) }
        return parts.joined(separator: "，")
    }
}

#if DEBUG_PANEL
#Preview {
    let environment = AppEnvironment.preview()
    NavigationStack {
        AppIconPickerView()
    }
    .environment(environment.icons)
    .environment(environment.themes)
    .environment(environment.entitlements)
}
#endif
