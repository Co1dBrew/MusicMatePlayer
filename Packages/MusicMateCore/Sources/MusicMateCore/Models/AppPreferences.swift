import Foundation

/// App 偏好设置。
///
/// 解码向前兼容：缺字段、值为 `null` 或类型不符时取该字段默认值，不报错。
public struct AppPreferences: Sendable, Hashable, Codable {
    /// 全部取默认值。
    public static let `default` = AppPreferences()

    /// 是否已完成首次引导。
    public var hasCompletedOnboarding: Bool
    /// 是否记录听歌（1.1 功能）。默认关闭，只在用户主动开启后记录。
    public var listeningLogEnabled: Bool
    /// 是否显示开启听歌记录的邀请。
    public var showsListeningLogInvite: Bool

    public init(
        hasCompletedOnboarding: Bool = false,
        listeningLogEnabled: Bool = false,
        showsListeningLogInvite: Bool = true
    ) {
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.listeningLogEnabled = listeningLogEnabled
        self.showsListeningLogInvite = showsListeningLogInvite
    }

    private enum CodingKeys: String, CodingKey {
        case hasCompletedOnboarding, listeningLogEnabled, showsListeningLogInvite
    }

    /// 向前兼容解码：任一字段缺失或无法识别时取该字段默认值。顶层不是 JSON 对象时仍会抛错。
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = Self.default
        hasCompletedOnboarding = (try? container.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding))
            ?? fallback.hasCompletedOnboarding
        listeningLogEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .listeningLogEnabled))
            ?? fallback.listeningLogEnabled
        showsListeningLogInvite = (try? container.decodeIfPresent(Bool.self, forKey: .showsListeningLogInvite))
            ?? fallback.showsListeningLogInvite
    }
}
