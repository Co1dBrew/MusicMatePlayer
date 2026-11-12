import Foundation

/// 播放失败的原因。`PlaybackEngine` 的播放类方法只抛这一种（队列编辑抛 `QueueEditError`）；
/// 调用方任务被取消、或被更新的 `setQueue` 取代时抛 `CancellationError`，调用方应静默忽略。
///
/// 每种错误都对应一个可操作的界面反馈（`recoveryAction`）。
nonisolated enum PlayerError: Error, Hashable, Sendable, LocalizedError {
    /// 没有访问 Apple Music / 媒体资料库的权限，或授权已被撤回。
    case notAuthorized
    /// 播放需要 Apple Music 订阅（账户不具备播放目录内容的能力）。
    case subscriptionRequired
    /// 这首歌无法播放：已下架、当前地区不可用、解析不到对应的 MusicKit 条目等。
    case notPlayable
    /// 网络不可用、请求超时或服务暂时不可用。
    case network
    /// 队列里没有可播放的内容。
    case queueEmpty
    /// 其他错误；关联值是错误码（如 `MPErrorDomain#0`），不含内容信息。
    case unknown(String)

    /// 界面上给用户的下一步操作。
    nonisolated enum RecoveryAction: Hashable, Sendable {
        /// 显示"重试"。
        case retry
        /// 引导去系统"设置"打开权限。
        case openSettings
        /// 展示 Apple Music 订阅页。
        case showSubscriptionOffer
        /// 只提示，不提供操作（例如换一首歌）。
        case none
    }

    var recoveryAction: RecoveryAction {
        switch self {
        case .notAuthorized: .openSettings
        case .subscriptionRequired: .showSubscriptionOffer
        case .network, .unknown: .retry
        case .notPlayable, .queueEmpty: .none
        }
    }

    var errorDescription: String? {
        switch self {
        case .notAuthorized: String(localized: "没有访问 Apple Music 的权限")
        case .subscriptionRequired: String(localized: "播放这首歌需要 Apple Music 订阅")
        case .notPlayable: String(localized: "这首歌目前无法播放")
        case .network: String(localized: "无法连接到 Apple Music")
        case .queueEmpty: String(localized: "播放队列是空的")
        case .unknown(let code): String(localized: "播放时出现未知错误（\(code)）")
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .notAuthorized: String(localized: "请在“设置”中允许本 App 访问 Apple Music 与媒体资料库。")
        case .subscriptionRequired: String(localized: "订阅 Apple Music 后即可播放完整歌曲。")
        case .notPlayable: String(localized: "它可能已从 Apple Music 下架，或在当前地区不可用。")
        case .network: String(localized: "请检查网络连接后重试。")
        case .queueEmpty: String(localized: "先选择要播放的歌曲。")
        case .unknown: String(localized: "请稍后重试；如果问题持续，可在诊断页导出日志反馈。")
        }
    }

    /// 写日志用的错误码，不含任何内容信息。
    var logCode: String {
        switch self {
        case .notAuthorized: "notAuthorized"
        case .subscriptionRequired: "subscriptionRequired"
        case .notPlayable: "notPlayable"
        case .network: "network"
        case .queueEmpty: "queueEmpty"
        case .unknown(let code): "unknown(\(code))"
        }
    }

    /// 把数据层错误转成播放错误。返回 `nil` 表示请求被取消（调用方应按取消处理）。
    static func from(_ error: MusicDataError) -> PlayerError? {
        switch error {
        case .notAuthorized: .notAuthorized
        case .network, .unavailable: .network
        case .notFound: .notPlayable
        case .cancelled: nil
        case .unknown(let code): .unknown(code)
        }
    }
}
