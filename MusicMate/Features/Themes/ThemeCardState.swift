import Foundation
import MusicMateCore

/// 主题卡片（与预览页）的显示状态：锁定、使用中、标签与 VoiceOver 文案。纯逻辑，单测覆盖。
struct ThemeCardState {
    let id: String
    let name: String
    /// 作者（去掉首尾空白后为空视为没有）。
    let author: String?
    let version: String
    let layout: ThemeLayoutID
    let isBuiltIn: Bool
    /// 需要 Pro（Pro 内置主题与全部导入主题），与当前权益无关。
    let requiresPro: Bool
    /// 当前权益下锁定：显示锁标，点“应用”先弹购买页。
    let isLocked: Bool
    /// 正在使用。
    let isActive: Bool

    init(theme: ThemeDefinition, activeThemeID: String, isPro: Bool) {
        id = theme.id
        name = theme.displayName
        author = ThemeText.trimmedNonEmpty(theme.manifest.author)
        version = theme.manifest.version.description
        layout = theme.manifest.layoutId
        isBuiltIn = theme.isBuiltIn
        requiresPro = ThemeStore.requiresPro(theme)
        isLocked = !isPro && requiresPro
        isActive = theme.id == activeThemeID
    }

    /// 锁定时购买页突出的功能：内置主题 → 全部内置主题；导入主题 → 导入主题包。
    var proFeature: ProFeature { isBuiltIn ? .premiumThemes : .importThemes }

    var layoutName: String { ThemeText.layoutName(layout) }

    /// VoiceOver 标签：名称、作者、布局、版本、是否需要 Pro、是否使用中。
    var accessibilityLabel: String {
        var parts = [name]
        if let author { parts.append(String(localized: "作者 \(author)")) }
        parts.append(String(localized: "\(layoutName)布局"))
        parts.append(String(localized: "版本 \(version)"))
        if isLocked { parts.append(String(localized: "需要 Pro")) }
        if isActive { parts.append(String(localized: "使用中")) }
        return parts.joined(separator: "，")
    }
}

/// 主题中心、预览、导入面板共用的界面文案。
enum ThemeText {
    static func layoutName(_ layout: ThemeLayoutID) -> String {
        switch layout {
        case .classic: String(localized: "经典")
        case .vinyl: String(localized: "黑胶")
        }
    }

    static func appearanceName(_ appearance: ThemeAppearance) -> String {
        switch appearance {
        case .light: String(localized: "仅浅色")
        case .dark: String(localized: "仅深色")
        case .auto: String(localized: "浅色与深色")
        }
    }

    static func modeName(_ mode: ThemeColorMode) -> String {
        mode == .dark ? String(localized: "深色") : String(localized: "浅色")
    }

    static func roleName(_ role: ThemeColorRole) -> String {
        switch role {
        case .background: String(localized: "背景色")
        case .surface: String(localized: "卡片底色")
        case .surfaceSecondary: String(localized: "次级底色")
        case .textPrimary: String(localized: "主要文字色")
        case .textSecondary: String(localized: "次要文字色")
        case .accent: String(localized: "强调色")
        case .progress: String(localized: "进度条颜色")
        case .separator: String(localized: "分隔线颜色")
        case .danger: String(localized: "警示色")
        case .onAccent: String(localized: "强调色上的文字色")
        }
    }

    /// 对比度回退说明，例如“强调色（深色）对比度不足，已改用默认值。”
    static func fallbackMessage(_ fallback: ContrastFallback) -> String {
        let role = roleName(fallback.role)
        let mode = modeName(fallback.mode)
        let message = fallback.method == .blackOrWhite
            ? String(localized: "\(role)（\(mode)）对比度不足，已改用黑色或白色。")
            : String(localized: "\(role)（\(mode)）对比度不足，已改用默认值。")
        return fallback.resolved ? message : message + String(localized: "调整后仍可能不易阅读。")
    }

    static func resolutionTitle(_ resolution: ThemeImportResolution) -> String {
        switch resolution {
        case .install: String(localized: "安装")
        case .replace: String(localized: "替换")
        case .saveAsCopy: String(localized: "另存为副本")
        }
    }

    /// 同 ID 冲突的说明；没有冲突为 nil。
    static func conflictMessage(_ conflict: ThemeImportConflict, incomingVersion: SemanticVersion) -> String? {
        switch conflict {
        case .none:
            nil
        case .sameVersion(let existing):
            String(localized: "已安装同一版本的“\(existing.displayName)”（\(incomingVersion.description)）。可以替换现有主题，或另存为一份副本。")
        case .differentVersion(let existing):
            String(localized: "已安装“\(existing.displayName)”版本 \(existing.definition.manifest.version.description)，这个主题包是版本 \(incomingVersion.description)。可以替换为这个版本，或另存为一份副本。")
        }
    }

    /// 显示名是否合法：去掉首尾空白后 1–40 个字符（与 `ThemeLibrary.rename` 的规则一致；最终以它的结果为准）。
    static func isValidDisplayName(_ name: String) -> Bool {
        guard let trimmed = trimmedNonEmpty(name) else { return false }
        return trimmed.count <= ThemeManifest.maxNameLength
    }

    static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
