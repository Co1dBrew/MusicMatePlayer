import Foundation
import MusicMateCore
import SwiftUI

// MARK: 版本

/// App 版本与构建号（Info.plist），设置 > 关于与诊断信息共用。
nonisolated struct AppVersionInfo: Equatable, Sendable {
    var version: String
    var build: String

    /// “1.0.0 (12)”
    var displayText: String { "\(version) (\(build))" }

    static func from(infoDictionary: [String: Any]?) -> AppVersionInfo {
        AppVersionInfo(
            version: infoDictionary?["CFBundleShortVersionString"] as? String ?? "—",
            build: infoDictionary?["CFBundleVersion"] as? String ?? "—"
        )
    }

    static var current: AppVersionInfo { from(infoDictionary: Bundle.main.infoDictionary) }
}

// MARK: 网址

/// 隐私政策与支持网址：`Config/Shared.xcconfig` 的 `PRIVACY_POLICY_URL` / `SUPPORT_URL` → Info.plist 的
/// `MMPrivacyPolicyURL` / `MMSupportURL`。设置 > 关于 > 隐私说明、设置 > 帮助在非 nil 时显示可点击链接。
/// 空值、没展开的 `$(…)`、不是 http(s) 或没有主机名（xcconfig 里没把 `//` 写成 `/$()/` 时会被截成 `https:`）一律为 nil。
nonisolated struct AppLinks: Equatable, Sendable {
    var privacyPolicy: URL?
    var support: URL?

    static func from(infoDictionary: [String: Any]?) -> AppLinks {
        AppLinks(
            privacyPolicy: url(from: infoDictionary?["MMPrivacyPolicyURL"]),
            support: url(from: infoDictionary?["MMSupportURL"])
        )
    }

    static var current: AppLinks { from(infoDictionary: Bundle.main.infoDictionary) }

    static func url(from value: Any?) -> URL? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host(), !host.isEmpty
        else { return nil }
        return url
    }
}

// MARK: Apple Music 状态

/// 授权与订阅状态的中文描述（设置页与诊断信息共用）。
nonisolated enum MusicAccessText {
    static func authorization(_ value: MusicAuthService.Authorization) -> String {
        switch value {
        case .notDetermined: String(localized: "尚未授权")
        case .denied: String(localized: "已拒绝")
        case .restricted: String(localized: "受限制")
        case .authorized: String(localized: "已授权")
        }
    }

    static func subscription(
        _ value: MusicAuthService.Subscription,
        authorization: MusicAuthService.Authorization
    ) -> String {
        guard authorization == .authorized else { return String(localized: "授权后可查看") }
        switch value {
        case .unknown:
            return String(localized: "未知")
        case let .active(hasCloudLibraryEnabled):
            return hasCloudLibraryEnabled
                ? String(localized: "已订阅（已开启同步资料库）")
                : String(localized: "已订阅（未开启同步资料库）")
        case let .notSubscribed(canBecomeSubscriber):
            return canBecomeSubscriber ? String(localized: "未订阅（可以订阅）") : String(localized: "未订阅")
        case .unavailable:
            return String(localized: "无法获取")
        }
    }
}

/// 设置页 Apple Music 分组按状态给出的操作（纯函数，可单测）。
nonisolated enum SettingsMusicAction: Equatable, Sendable {
    /// 尚未决定：“授权”，调 `auth.request()`。
    case requestAuthorization
    /// 拒绝或受限：“去设置”，打开系统设置。
    case openSystemSettings
    /// 已授权、未订阅且可以订阅：“了解 Apple Music”，经 router 打开订阅页。
    case learnAboutAppleMusic

    static func resolve(
        authorization: MusicAuthService.Authorization,
        subscription: MusicAuthService.Subscription
    ) -> SettingsMusicAction? {
        switch authorization {
        case .notDetermined:
            return .requestAuthorization
        case .denied, .restricted:
            return .openSystemSettings
        case .authorized:
            if case .notSubscribed(canBecomeSubscriber: true) = subscription { return .learnAboutAppleMusic }
            return nil
        }
    }

    var title: String {
        switch self {
        case .requestAuthorization: String(localized: "授权")
        case .openSystemSettings: String(localized: "去设置")
        case .learnAboutAppleMusic: String(localized: "了解 Apple Music")
        }
    }

    var systemImage: String {
        switch self {
        case .requestAuthorization: "music.note"
        case .openSystemSettings: "gear"
        case .learnAboutAppleMusic: "info.circle"
        }
    }
}

// MARK: 外观模式

extension AppearanceMode {
    /// 设置页选择器的文案。
    nonisolated var settingsTitle: String {
        switch self {
        case .system: String(localized: "跟随系统")
        case .light: String(localized: "浅色")
        case .dark: String(localized: "深色")
        }
    }
}

extension ThemeStore {
    /// 外观模式选择器的绑定：写入经 `setAppearanceMode(_:)`（立即保存到 ActiveAppearance）。
    var appearanceModeBinding: Binding<AppearanceMode> {
        Binding(
            get: { self.appearanceMode },
            set: { self.setAppearanceMode($0) }
        )
    }
}

// MARK: 缓存

/// 设置 > 存储与缓存。可清理的只有缓存：主题图片的解码缓存（内存）与网络图片缓存（URLCache 的磁盘部分，远程封面等）。
/// 已导入主题（ThemeLibrary 目录）、设置与外观（JSONFileStore）、资料库与听歌数据都不碰；清掉的图片需要时重新加载。
struct CacheMaintenance {
    var imageLoader: ThemeImageLoader = .shared
    var urlCache: URLCache = .shared

    /// 可清理缓存的大致字节数。
    func usage() -> Int64 {
        Int64(imageLoader.cachedByteCount) + Int64(urlCache.currentDiskUsage)
    }

    func clear() {
        imageLoader.removeAll()
        urlCache.removeAllCachedResponses()
    }
}
