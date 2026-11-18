import ActivityKit
import Foundation
import MusicMateCore
import Observation

/// 实时活动的系统接口（ActivityKit），只管 ``WeatherSceneActivityAttributes`` 这一种。单测换成假的。
/// 更新与结束不等完成：真实实现按调用顺序依次交给系统。
@MainActor
protocol WeatherSceneActivityClient: AnyObject {
    /// 系统是否允许本 App 显示实时活动（系统设置 > MusicMate > 实时活动）。
    var areActivitiesEnabled: Bool { get }
    /// 现有活动（本 App 开始、还没结束的，含上次运行留下的）的 ID。
    var activityIDs: [String] { get }
    /// 开始一个活动，返回它的 ID。App 不在前台、系统不允许、同时活动太多时抛错。
    func start(_ state: WeatherSceneActivityAttributes.ContentState) throws -> String
    /// 更新内容；活动已经不在（用户在锁屏上划掉、系统结束）时什么也不做。
    func update(id: String, state: WeatherSceneActivityAttributes.ContentState)
    /// 立即结束，从锁屏与灵动岛移除。
    func end(id: String)
}

/// ActivityKit 实现：本地开始与更新（不用推送）。
final class ActivityKitWeatherSceneActivityClient: WeatherSceneActivityClient {
    typealias ContentState = WeatherSceneActivityAttributes.ContentState

    /// 上一个更新 / 结束：后一个等前一个交给系统之后再做，系统收到的顺序与调用顺序相同。
    private var pending: Task<Void, Never>?

    var areActivitiesEnabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    var activityIDs: [String] { Activity<WeatherSceneActivityAttributes>.activities.map(\.id) }

    func start(_ state: ContentState) throws -> String {
        let activity = try Activity<WeatherSceneActivityAttributes>.request(
            attributes: WeatherSceneActivityAttributes(),
            content: ActivityContent(state: state, staleDate: nil),
            pushType: nil
        )
        return activity.id
    }

    func update(id: String, state: ContentState) {
        enqueue { await ActivityKitWeatherSceneActivityClient.update(id: id, state: state) }
    }

    func end(id: String) {
        enqueue { await ActivityKitWeatherSceneActivityClient.end(id: id) }
    }

    private func enqueue(_ operation: @escaping @Sendable () async -> Void) {
        let previous = pending
        pending = Task {
            await previous?.value
            await operation()
        }
    }

    private nonisolated static func update(id: String, state: ContentState) async {
        guard let activity = Activity<WeatherSceneActivityAttributes>.activities.first(where: { $0.id == id }) else { return }
        await activity.update(ActivityContent(state: state, staleDate: nil))
    }

    private nonisolated static func end(id: String) async {
        guard let activity = Activity<WeatherSceneActivityAttributes>.activities.first(where: { $0.id == id }) else { return }
        await activity.end(nil, dismissalPolicy: .immediate)
    }
}

/// 情境播放的实时活动（PRD FR-WX-15）：情境连续播放时在锁屏与灵动岛显示情境名、温度与正在播放的歌。
///
/// 规则（`reconcile()`，单测覆盖）：
/// - 设置“情境播放时显示实时活动”（`WeatherSettings.sceneLiveActivityEnabled`，默认关）开着、系统允许、App 在前台时，
///   情境流（`PlaybackStreamInfo.scene` 不为 nil）一开始就开始；“猜你喜欢”等非情境流不显示。
/// - 换歌、温度变了、换了情境时更新；内容相同不更新。
/// - 情境流结束（改播别的、停止、清空队列：`currentStream` 变为 nil 或不再带情境）或关掉开关时立即结束。
/// - App 不在前台时不开始（ActivityKit 要求前台）；回到前台时情境流还在就补上。
/// - 用户在锁屏上划掉、或系统结束了活动：同一段情境流里不再重新开始（换了情境、下一段情境流照常开始）。
/// - 启动时（`start()`）结束上次运行留下的活动（进程被结束时活动不会自己消失）。
///
/// 输入经 `source` 读（`AppEnvironment` 接设置、播放器与天气）；`start()` 之后用 `Observations` 跟踪 `source` 读到的可观察属性，
/// 变了就 `reconcile()`。单测宿主里 `AppEnvironment.start()` 不跑，不碰 ActivityKit。日志只记事件与错误码，不记歌名、艺人。
@Observable
final class WeatherSceneLiveActivityController {
    typealias ContentState = WeatherSceneActivityAttributes.ContentState

    /// 一次判断用到的输入。
    nonisolated struct Source: Equatable, Sendable {
        /// 设置“情境播放时显示实时活动”。
        var isEnabled = false
        /// 正在播放的情境流的情境（`PlaybackStreamInfo.scene`）；不在情境流（含“猜你喜欢”）为 nil。
        var scene: WeatherScene?
        /// 正在播放的歌名。
        var songTitle: String?
        /// 正在播放的歌的艺人名。
        var artistName: String?
        /// 当前温度（摄氏）；没有天气时为 nil。
        var temperatureCelsius: Double?
    }

    /// 系统是否允许本 App 显示实时活动（设置页据此提示）。`start()`、回到前台、要开始活动与 `refreshSystemPermission()` 时重读。
    private(set) var isSystemEnabled = true

    private let client: any WeatherSceneActivityClient
    private let log: AppLog
    private let locale: Locale
    private let source: @MainActor @Sendable () -> Source
    /// 本进程开始、还在显示的活动；没有为 nil。
    @ObservationIgnored private var activityID: String?
    /// 最近交给系统的内容（相同就不再更新）。
    @ObservationIgnored private var shownState: ContentState?
    @ObservationIgnored private var isForeground = false
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var observation: Task<Void, Never>?

    init(
        client: any WeatherSceneActivityClient,
        log: AppLog,
        locale: Locale = .autoupdatingCurrent,
        source: @escaping @MainActor @Sendable () -> Source
    ) {
        self.client = client
        self.log = log
        self.locale = locale
        self.source = source
    }

    // MARK: 生命周期

    /// 启动后调用一次（`AppEnvironment.start()`）：读系统是否允许，结束上次运行留下的活动，判断一次，之后跟踪 `source`。
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        updateSystemPermission()
        let leftovers = client.activityIDs
        for id in leftovers {
            client.end(id: id)
        }
        if !leftovers.isEmpty {
            log.info(.weather, "live activity: ended \(leftovers.count) leftover")
        }
        reconcile()
        let source = self.source
        observation = Task { [weak self] in
            let changes = Observations { source() }
            for await _ in changes {
                guard let self else { return }
                self.reconcile()
            }
        }
    }

    /// 回到前台（`AppEnvironment.sceneDidBecomeActive()`）：记下在前台；已经 `start()` 过就重读系统是否允许、判断一次
    /// （在后台开播的情境流这时补上实时活动）。
    func sceneDidBecomeActive() {
        isForeground = true
        guard hasStarted else { return }
        updateSystemPermission()
        reconcile()
    }

    /// 进入后台（`MusicMateApp`）：之后不开始新的活动，已有的照常更新、结束。
    func sceneDidEnterBackground() {
        isForeground = false
    }

    /// 重读系统是否允许（设置页出现、回到前台时）。
    func refreshSystemPermission() {
        updateSystemPermission()
    }

    // MARK: 判断

    /// 按当前输入开始、更新或结束实时活动（规则见类型说明）。重复调用没有副作用：内容相同不更新。
    func reconcile() {
        let input = source()
        guard input.isEnabled, let scene = input.scene else {
            endActivity(reason: input.isEnabled ? "streamEnded" : "disabled")
            return
        }
        let state = Self.contentState(
            scene: scene,
            songTitle: input.songTitle,
            artistName: input.artistName,
            temperatureCelsius: input.temperatureCelsius,
            locale: locale
        )
        if let id = activityID {
            if shownState?.sceneRawValue != state.sceneRawValue, !client.activityIDs.contains(id) {
                // 换了情境（新的情境流），上一个活动已被用户划掉或被系统结束：当作没有活动，下面重新开始。
                activityID = nil
                shownState = nil
            } else {
                // 同一段情境流里活动不在了（用户划掉）也只是更新（系统忽略），不重新开始。
                guard state != shownState else { return }
                client.update(id: id, state: state)
                shownState = state
                return
            }
        }
        guard isForeground else { return }
        updateSystemPermission()
        guard isSystemEnabled else { return }
        do {
            activityID = try client.start(state)
            shownState = state
            log.info(.weather, "live activity started")
        } catch {
            log.error(.weather, "live activity start failed: \(AppLog.code(of: error))")
        }
    }

    /// 实时活动的内容：情境名与图标、温度文字（按系统温度单位；没有天气为 nil）、正在播放的歌。
    nonisolated static func contentState(
        scene: WeatherScene,
        songTitle: String?,
        artistName: String?,
        temperatureCelsius: Double?,
        locale: Locale = .autoupdatingCurrent
    ) -> ContentState {
        ContentState(
            sceneRawValue: scene.rawValue,
            sceneName: scene.displayName,
            symbolName: scene.symbolName,
            temperatureText: temperatureCelsius.map { WeatherTemperatureText.string(celsius: $0, locale: locale) },
            songTitle: songTitle,
            artistName: artistName
        )
    }

    private func endActivity(reason: String) {
        guard let id = activityID else { return }
        client.end(id: id)
        activityID = nil
        shownState = nil
        log.info(.weather, "live activity ended: \(reason)")
    }

    private func updateSystemPermission() {
        let enabled = client.areActivitiesEnabled
        if enabled != isSystemEnabled { isSystemEnabled = enabled }
    }
}
