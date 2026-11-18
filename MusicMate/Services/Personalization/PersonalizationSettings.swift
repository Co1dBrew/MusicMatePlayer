import Foundation
import MusicMateCore
import Observation

/// “猜你喜欢 / 每日推荐”的本机信号设置（AppEnvironment 持有唯一实例 `env.personalization`）：
/// `recommendationSignalsEnabled` 即“记录搜索与识曲记录”（偏好 `AppPreferences.recommendationSignalsEnabled`，默认关闭）。
///
/// - 创建时读取偏好；`setRecommendationSignalsEnabled(_:)` 写入时先重新读取偏好、只改这一项再保存
///   （同 `ListeningRecorder.setEnabled`），不会覆盖 AppRouter、收听日志等写入的其他偏好。
/// - 关闭只停止记录（`SearchHistoryStore` / `RecognitionHistoryStore` 的 `record` 不再写入），已有记录不删，
///   与收听日志一致；清除由各自的 `clearAll()` 负责。收听日志的开关仍是 `ListeningRecorder` 的 `isEnabled`。
@MainActor
@Observable
final class PersonalizationSettings {
    /// 是否记录搜索与识曲记录（创建时读取）。
    private(set) var recommendationSignalsEnabled: Bool
    /// 开关变了就加 1。
    private(set) var changeToken = 0

    /// 开关变了时调用（含同步写回）。由 `SettingsSyncAdapter` 设置（FR-SYNC-01）。
    @ObservationIgnored var onEnabledChange: (@MainActor () -> Void)?

    @ObservationIgnored private let store: JSONFileStore
    @ObservationIgnored private let log: AppLog

    init(store: JSONFileStore, log: AppLog) {
        self.store = store
        self.log = log
        recommendationSignalsEnabled = store.load(AppPreferences.self, forKey: .preferences)?.recommendationSignalsEnabled ?? false
    }

    /// 打开 / 关闭“记录搜索与识曲记录”并写入偏好（保留其他偏好）。关闭时已有记录不删。
    /// 偏好保存失败时只记日志，本次运行仍按新设置。
    func setRecommendationSignalsEnabled(_ enabled: Bool) {
        var preferences = store.load(AppPreferences.self, forKey: .preferences) ?? .default
        preferences.recommendationSignalsEnabled = enabled
        do {
            try store.save(preferences, forKey: .preferences)
        } catch {
            log.error(.store, "save preferences failed: \(AppLog.code(of: error))")
        }
        guard enabled != recommendationSignalsEnabled else { return }
        recommendationSignalsEnabled = enabled
        changeToken &+= 1
        log.info(.store, enabled ? "recommendation signals enabled" : "recommendation signals disabled")
        onEnabledChange?()
    }
}
