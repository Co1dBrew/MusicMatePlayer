import Foundation

/// 当前外观设置（PRD 12.2）：本地持久化，启动时恢复。只经 `ThemeStore` 读写。
///
/// 解码向前兼容：缺字段、值为 `null` 或类型不符、未知枚举原始值，都回退为默认值，不报错。
public struct ActiveAppearance: Sendable, Hashable, Codable {
    /// 内置默认主题 ID。
    public static let defaultThemeId = "app.musicmate.default"
    /// 默认 App 图标 ID。
    public static let defaultIconId = "default"
    /// 全部取默认值。
    public static let `default` = ActiveAppearance()

    /// 当前主题 ID。
    public var themeId: String
    /// 浅色 / 深色模式。
    public var appearanceMode: AppearanceMode
    /// App 图标的选择方式。
    public var iconMode: IconMode
    /// 选中的 App 图标 ID。
    public var selectedIconId: String
    /// 因失去 Pro 权益被切回默认主题之前用的主题 ID；权益恢复时据此还原。用户自己换过主题、或已还原后为 `nil`。
    public var revertedThemeId: String?
    /// 天气背景效果（设置 > 外观，PRD FR-WX-09）。默认关；1.4 之前的文件没有这个字段，也是关。
    public var weatherBackgroundEffectsEnabled: Bool

    public init(
        themeId: String = ActiveAppearance.defaultThemeId,
        appearanceMode: AppearanceMode = .system,
        iconMode: IconMode = .manual,
        selectedIconId: String = ActiveAppearance.defaultIconId,
        revertedThemeId: String? = nil,
        weatherBackgroundEffectsEnabled: Bool = false
    ) {
        self.themeId = themeId
        self.appearanceMode = appearanceMode
        self.iconMode = iconMode
        self.selectedIconId = selectedIconId
        self.revertedThemeId = revertedThemeId
        self.weatherBackgroundEffectsEnabled = weatherBackgroundEffectsEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case themeId, appearanceMode, iconMode, selectedIconId, revertedThemeId, weatherBackgroundEffectsEnabled
    }

    /// 向前兼容解码：任一字段缺失或无法识别时取该字段默认值。顶层不是 JSON 对象时仍会抛错。
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = Self.default
        themeId = (try? container.decodeIfPresent(String.self, forKey: .themeId))
            ?? fallback.themeId
        appearanceMode = (try? container.decodeIfPresent(String.self, forKey: .appearanceMode))
            .flatMap(AppearanceMode.init(rawValue:)) ?? fallback.appearanceMode
        iconMode = (try? container.decodeIfPresent(String.self, forKey: .iconMode))
            .flatMap(IconMode.init(rawValue:)) ?? fallback.iconMode
        selectedIconId = (try? container.decodeIfPresent(String.self, forKey: .selectedIconId))
            ?? fallback.selectedIconId
        revertedThemeId = (try? container.decodeIfPresent(String.self, forKey: .revertedThemeId)) ?? nil
        weatherBackgroundEffectsEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .weatherBackgroundEffectsEnabled))
            ?? fallback.weatherBackgroundEffectsEnabled
    }
}

/// 外观模式。
public enum AppearanceMode: String, Sendable, Hashable, Codable, CaseIterable {
    /// 跟随系统。
    case system
    /// 始终浅色。
    case light
    /// 始终深色。
    case dark
}

/// App 图标的选择方式。
public enum IconMode: String, Sendable, Hashable, Codable, CaseIterable {
    /// 使用用户手动选择的图标。
    case manual
    /// 跟随当前主题建议的图标。
    case followTheme
}
