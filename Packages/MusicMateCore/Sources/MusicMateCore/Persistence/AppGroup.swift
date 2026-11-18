import Foundation

/// App 与小组件扩展共用的 App Group（PRD FR-WX-13：经 App Group 共享天气缓存）。放在 Core 里，两边都能用。
///
/// 组标识不在代码里写死前缀：App（`Config/Info.plist`）与小组件（`MusicMateWidgets/Info.plist`）的 Info.plist 都有
/// `MMAppGroupIdentifier = group.$(BUNDLE_ID_PREFIX).musicmate`，构建时展开，与两边 entitlements 的
/// `com.apple.security.application-groups` 一致；运行时从当前进程的 Info.plist 读。
/// 取不到（键缺失、值为空或没展开、签名没带这个 App Group）时一律返回 nil，调用方按“没有共享容器”处理，不崩溃。
public struct AppGroup: Sendable, Equatable {
    /// Info.plist 里组标识的键。
    public static let infoPlistKey = "MMAppGroupIdentifier"

    /// 组标识，形如 `group.<前缀>.musicmate`。
    public let identifier: String

    /// 当前进程（App 或小组件）Info.plist 声明的 App Group；没有或无效时为 nil。
    public static var current: AppGroup? { from(infoDictionary: Bundle.main.infoDictionary) }

    /// 从 Info.plist 字典取组标识：去掉首尾空白；必须以 `group.` 开头且后面非空，不含没展开的 `$(`。
    public static func from(infoDictionary: [String: Any]?) -> AppGroup? {
        guard let raw = infoDictionary?[infoPlistKey] as? String else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "group."
        guard value.hasPrefix(prefix), value.count > prefix.count, !value.contains("$(") else { return nil }
        return AppGroup(identifier: value)
    }

    /// 共享容器目录。签名没带这个 App Group 时系统返回 nil。
    public func containerURL(fileManager: FileManager = .default) -> URL? {
        fileManager.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }
}
