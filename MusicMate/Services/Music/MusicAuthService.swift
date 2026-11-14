import Foundation
import MusicKit
import Observation

/// Apple Music 授权与订阅状态（App 内唯一实例，由 `AppEnvironment` 持有并注入视图树）。
///
/// - `refresh()`：读取当前授权；已授权时读取订阅，并开始监听 `MusicSubscription.subscriptionUpdates`
///   （始终只有一个监听 Task）；启动与回到前台时调用，并发调用合并为一次。不会弹授权框。
/// - `request()`：弹出系统授权框，只在用户操作时调用（如引导页按钮）。
/// - DEBUG_PANEL 下可用 `simulate(_:)` 模拟各种状态；模拟期间不调用任何 MusicKit 授权 / 订阅接口。
@MainActor
@Observable
final class MusicAuthService {
    /// 授权状态（对应 `MusicAuthorization.Status`）。
    nonisolated enum Authorization: String, CaseIterable, Hashable, Sendable {
        case notDetermined, denied, restricted, authorized
    }

    /// 订阅状态。
    nonisolated enum Subscription: Hashable, Sendable {
        /// 未授权，或尚未取得订阅信息。
        case unknown
        /// 可以播放 Apple Music 曲库内容。
        case active(hasCloudLibraryEnabled: Bool)
        /// 没有有效订阅；`canBecomeSubscriber` 为 true 时可以展示订阅入口。
        case notSubscribed(canBecomeSubscriber: Bool)
        /// 读取订阅信息失败。
        case unavailable

        /// 写日志用的状态名（不含内容）。
        var logName: String {
            switch self {
            case .unknown: "unknown"
            case let .active(cloud): "active(cloudLibrary: \(cloud))"
            case let .notSubscribed(canBecome): "notSubscribed(canBecomeSubscriber: \(canBecome))"
            case .unavailable: "unavailable"
            }
        }
    }

    private(set) var authorization: Authorization
    private(set) var subscription: Subscription = .unknown

    var isAuthorized: Bool { authorization == .authorized }

    /// 能否播放 Apple Music 曲库内容（已授权且订阅有效）。
    var canPlayCatalogContent: Bool {
        guard isAuthorized, case .active = subscription else { return false }
        return true
    }

    /// 能否展示订阅入口（已授权、没有订阅、且 Apple 允许该账户订阅）。
    var canBecomeSubscriber: Bool {
        isAuthorized && subscription == .notSubscribed(canBecomeSubscriber: true)
    }

    /// 已确定没有订阅：已授权，且读到了 notSubscribed。订阅状态未知（刚启动）或读取失败（如离线）时为 false——
    /// 这时不能判为需要订阅：曲库条目按可播放处理，真正播放失败时再按错误提示（`PlayerCoordinator.playability`）。
    var isConfirmedNotSubscribed: Bool {
        guard isAuthorized, case .notSubscribed = subscription else { return false }
        return true
    }

    @ObservationIgnored private let log: AppLog
    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    /// - Parameter initialStatus: 初始授权状态；nil 时读取 `MusicAuthorization.currentStatus`。
    init(log: AppLog, initialStatus: MusicAuthorization.Status? = nil) {
        self.log = log
        self.authorization = Self.authorization(from: initialStatus ?? MusicAuthorization.currentStatus)
    }

    // MARK: 请求与刷新

    /// 请求授权（未决定时弹系统授权框，已决定时直接返回）。已授权时接着读取订阅状态。
    @discardableResult
    func request() async -> Authorization {
        #if DEBUG_PANEL
        if let simulatedState {
            if simulatedState == .notDetermined { simulate(.authorizedSubscribed) }
            return authorization
        }
        #endif
        let status = Self.authorization(from: await MusicAuthorization.request())
        #if DEBUG_PANEL
        // 等待授权框期间开启了模拟：以模拟为准。
        guard simulatedState == nil else { return authorization }
        #endif
        log.info(.auth, "request: \(status.rawValue)")
        await update(to: status)
        return authorization
    }

    /// 重新读取授权与订阅状态（启动、回到前台时调用）。正在刷新时等待那一次完成，不重复请求。
    func refresh() async {
        #if DEBUG_PANEL
        guard simulatedState == nil else { return }
        #endif
        if let refreshTask {
            await refreshTask.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.update(to: Self.authorization(from: MusicAuthorization.currentStatus))
            self.refreshTask = nil
        }
        refreshTask = task
        await task.value
    }

    /// 应用授权状态：已授权时开始监听并读取订阅，否则停止监听、订阅状态置为 unknown。
    private func update(to status: Authorization) async {
        #if DEBUG_PANEL
        guard simulatedState == nil else { return }
        #endif
        if status != authorization {
            let event = authorization == .authorized ? "authorization revoked" : "authorization changed"
            log.info(.auth, "\(event): \(status.rawValue)")
            authorization = status
        }
        guard status == .authorized else {
            stopListening()
            subscription = .unknown
            return
        }
        startListening()
        await refreshSubscription()
    }

    private func refreshSubscription() async {
        do {
            apply(try await MusicSubscription.current)
        } catch {
            guard acceptsLiveUpdates else { return }
            log.error(.auth, "subscription failed: \(AppLog.code(of: error))")
            subscription = .unavailable
        }
    }

    private func apply(_ value: MusicSubscription) {
        guard acceptsLiveUpdates else { return }
        let next = Self.subscription(
            canPlayCatalogContent: value.canPlayCatalogContent,
            canBecomeSubscriber: value.canBecomeSubscriber,
            hasCloudLibraryEnabled: value.hasCloudLibraryEnabled
        )
        guard next != subscription else { return }
        subscription = next
        log.info(.auth, "subscription: \(next.logName)")
    }

    /// 真实的订阅结果只在已授权、且没有模拟时生效。
    private var acceptsLiveUpdates: Bool {
        #if DEBUG_PANEL
        guard simulatedState == nil else { return false }
        #endif
        return isAuthorized
    }

    private func startListening() {
        guard updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            for await value in MusicSubscription.subscriptionUpdates {
                guard let self, !Task.isCancelled else { return }
                self.apply(value)
            }
        }
    }

    private func stopListening() {
        updatesTask?.cancel()
        updatesTask = nil
    }

    // MARK: 映射

    nonisolated static func subscription(
        canPlayCatalogContent: Bool,
        canBecomeSubscriber: Bool,
        hasCloudLibraryEnabled: Bool
    ) -> Subscription {
        canPlayCatalogContent
            ? .active(hasCloudLibraryEnabled: hasCloudLibraryEnabled)
            : .notSubscribed(canBecomeSubscriber: canBecomeSubscriber)
    }

    nonisolated static func authorization(from status: MusicAuthorization.Status) -> Authorization {
        switch status {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .restricted: .restricted
        case .authorized: .authorized
        @unknown default: .denied
        }
    }

    // MARK: 调试模拟

    #if DEBUG_PANEL
    /// 调试面板可模拟的授权 / 订阅状态。
    nonisolated enum SimulatedState: String, CaseIterable, Hashable, Sendable {
        /// `authorizedSubscriptionUnavailable`：已授权、订阅读取失败（如离线），订阅状态未确定。
        case authorizedSubscribed, authorizedNotSubscribed, authorizedSubscriptionUnavailable, denied, notDetermined
    }

    /// 正在模拟的状态；nil 表示使用真实状态。
    private(set) var simulatedState: SimulatedState?

    /// 开始或结束模拟。模拟期间停止监听订阅变化、不调用 MusicKit；传 nil 结束模拟并重新读取真实状态。
    func simulate(_ state: SimulatedState?) {
        simulatedState = state
        guard let state else {
            authorization = Self.authorization(from: MusicAuthorization.currentStatus)
            subscription = .unknown
            log.debug(.debug, "auth simulation off")
            Task { [weak self] in await self?.refresh() }
            return
        }
        stopListening()
        switch state {
        case .authorizedSubscribed:
            authorization = .authorized
            subscription = .active(hasCloudLibraryEnabled: true)
        case .authorizedNotSubscribed:
            authorization = .authorized
            subscription = .notSubscribed(canBecomeSubscriber: true)
        case .authorizedSubscriptionUnavailable:
            authorization = .authorized
            subscription = .unavailable
        case .denied:
            authorization = .denied
            subscription = .unknown
        case .notDetermined:
            authorization = .notDetermined
            subscription = .unknown
        }
        log.debug(.debug, "auth simulation: \(state.rawValue)")
    }
    #endif
}
