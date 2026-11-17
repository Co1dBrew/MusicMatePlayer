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
    /// 正在播放电台：电台的歌曲由 Apple Music 安排，不能"下一首播放""稍后播放"（`PlayerCoordinator` 拒绝，不交给引擎）。
    case stationQueueNotEditable
    /// 正在播放个性化流（关联值为流的名称，如“猜你喜欢”）：下一首由提供者现场挑选，不能"下一首播放""稍后播放"（协调器拒绝）。
    case streamQueueNotEditable(String)
    /// 个性化流暂时没有更多可推荐的歌（提供者返回 nil）：第一首就取不到时不开播；播放中取不到时播完已有的就停下。
    case streamExhausted
    /// 天气情境连续播放暂时没有更多适合这个情境的歌（提供者的 `exhaustedError`）：行为同 `streamExhausted`，只是文案不同。
    case sceneStreamExhausted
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
        case .notPlayable, .queueEmpty, .stationQueueNotEditable, .streamQueueNotEditable, .streamExhausted,
             .sceneStreamExhausted: .none
        }
    }

    var errorDescription: String? {
        switch self {
        case .notAuthorized: String(localized: "没有访问 Apple Music 的权限")
        case .subscriptionRequired: String(localized: "播放这首歌需要 Apple Music 订阅")
        case .notPlayable: String(localized: "这首歌目前无法播放")
        case .network: String(localized: "无法连接到 Apple Music")
        case .queueEmpty: String(localized: "播放队列是空的")
        case .stationQueueNotEditable: String(localized: "正在播放电台，不能调整播放队列")
        case .streamQueueNotEditable(let title): String(localized: "\(title)播放中不能插队")
        case .streamExhausted: String(localized: "暂时没有更多可推荐的歌")
        case .sceneStreamExhausted: String(localized: "暂时没有更多适合这个情境的歌")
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
        case .stationQueueNotEditable: String(localized: "电台的歌曲由 Apple Music 安排。想排队播放，请先播放专辑、歌单或歌曲。")
        case .streamQueueNotEditable(let title): String(localized: "\(title)会根据你的喜好实时挑选下一首。想排队播放，请先播放专辑、歌单或歌曲。")
        case .streamExhausted: String(localized: "多听几首或收藏一些歌后再试。")
        case .sceneStreamExhausted: String(localized: "换个情境，或多听几首、收藏一些歌后再试。")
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
        case .stationQueueNotEditable: "stationQueueNotEditable"
        case .streamQueueNotEditable: "streamQueueNotEditable"
        case .streamExhausted: "streamExhausted"
        case .sceneStreamExhausted: "sceneStreamExhausted"
        case .unknown(let code): "unknown(\(code))"
        }
    }

    /// 提示框文案（见 `PlayerErrorMessage`）：`station` 为失败的电台（`PlayerCoordinator.lastErrorStation`）时用电台的说法。
    func message(station: StationItem?) -> PlayerErrorMessage {
        PlayerErrorMessage(error: self, station: station)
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

/// 播放错误提示框的文案（纯数据，可单测；`AppFeedbackHost` 用）。开播电台因没有订阅而失败时换成电台的说法
/// （“播放电台需要 Apple Music 订阅”），歌曲仍是 `PlayerError` 原文案；`recoveryAction` 一律不变。
nonisolated struct PlayerErrorMessage: Hashable, Sendable {
    let error: PlayerError
    /// 提示框标题。
    let title: String
    /// 提示框正文（建议）。
    let suggestion: String?

    /// `station`：失败的是播放这个电台的命令（`PlayerCoordinator.lastErrorStation`）；歌曲、队列等其他命令为 nil。
    init(error: PlayerError, station: StationItem? = nil) {
        self.error = error
        if station != nil, error == .subscriptionRequired {
            title = String(localized: "播放电台需要 Apple Music 订阅")
            suggestion = String(localized: "订阅 Apple Music 后即可收听电台。")
        } else {
            title = error.errorDescription ?? String(localized: "播放出错")
            suggestion = error.recoverySuggestion
        }
    }

    var recoveryAction: PlayerError.RecoveryAction { error.recoveryAction }
}
