import BackgroundTasks
import Foundation
import MusicMateCore
import Observation
import UserNotifications

// 本地天气提醒（1.4 FR-WX-08）的 App 侧：通知权限、把 Core `WeatherReminderPlanner` 排出的提醒排成本地通知、
// 已发记录、后台刷新与通知上的“播放”。提醒设置界面与同意流程在设置页。

// MARK: - 通知中心

/// 排程用到的本地通知操作（`LiveWeatherNotificationCenter` 接 `UNUserNotificationCenter`；单测换假实现）。
protocol WeatherNotificationCenter: AnyObject {
    func add(_ request: UNNotificationRequest) async throws
    func removePendingRequests(withIdentifiers identifiers: [String])
    /// 还没发出的通知请求（含别的用途的，按 id 前缀区分）。
    func pendingRequests() async -> [UNNotificationRequest]
    func authorizationStatus() async -> UNAuthorizationStatus
    /// 申请提醒与声音权限（还没决定过时弹系统授权框）；返回是否允许。
    func requestAuthorization() async throws -> Bool
}

/// 接 `UNUserNotificationCenter.current()`；用到时才取，创建本对象不碰通知中心。
final class LiveWeatherNotificationCenter: WeatherNotificationCenter {
    private var center: UNUserNotificationCenter { .current() }

    func add(_ request: UNNotificationRequest) async throws {
        try await center.add(request)
    }

    func removePendingRequests(withIdentifiers identifiers: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func pendingRequests() async -> [UNNotificationRequest] {
        await center.pendingNotificationRequests()
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    func requestAuthorization() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .sound])
    }
}

// MARK: - 后台刷新

/// 预约 / 取消天气提醒的后台刷新（`LiveWeatherBackgroundRefresh` 接 `BGTaskScheduler`；单测换假实现）。
protocol WeatherBackgroundRefreshScheduling: AnyObject {
    func submit(earliestBeginDate: Date)
    func cancel()
}

/// 接 `BGTaskScheduler`：任务 ID 为 ``WeatherReminderScheduler/backgroundTaskIdentifier``（Info.plist
/// `BGTaskSchedulerPermittedIdentifiers` 已登记，后台模式含 fetch；处理在 `MusicMateApp` 的 `.backgroundTask(.appRefresh)`）。
final class LiveWeatherBackgroundRefresh: WeatherBackgroundRefreshScheduling {
    private let log: AppLog

    init(log: AppLog) {
        self.log = log
    }

    func submit(earliestBeginDate: Date) {
        let request = BGAppRefreshTaskRequest(identifier: WeatherReminderScheduler.backgroundTaskIdentifier)
        request.earliestBeginDate = earliestBeginDate
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // 模拟器不支持后台任务（unavailable）；只记错误码。
            log.error(.weather, "background refresh submit failed: \(AppLog.code(of: error))")
        }
    }

    func cancel() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: WeatherReminderScheduler.backgroundTaskIdentifier)
    }
}

// MARK: - 记录

/// 天气提醒的本机记录（`StoreKey.weatherReminderLedger`，排除备份）。缺字段或类型不对的字段解码为默认值。
nonisolated struct WeatherReminderLedger: Codable, Sendable, Hashable {
    /// 已排未发：本 App 加进通知中心、还没到发出时间的提醒。重排前把发出时间已过的记为已发。
    var scheduled: [PlannedWeatherReminder] = []
    /// 已发记录（`WeatherReminderPlanner.prunedHistory` 剪过）。
    var history: [WeatherReminderRecord] = []
    /// 上次提醒过（或看到过）下雪的季节键（`WeatherReminderPlanner.snowSeasonKey`）。
    var lastSnowSeasonKey: String?
    /// 每天的最高温（°C），键为公历 "yyyy-MM-dd"（排程时区），只留最近 3 天；昨天的传给排程的 `yesterdayHigh`。
    var dailyHighs: [String: Double] = [:]

    init() {}

    private enum CodingKeys: String, CodingKey {
        case scheduled, history, lastSnowSeasonKey, dailyHighs
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        scheduled = (try? container.decodeIfPresent([PlannedWeatherReminder].self, forKey: .scheduled)) ?? []
        history = (try? container.decodeIfPresent([WeatherReminderRecord].self, forKey: .history)) ?? []
        lastSnowSeasonKey = try? container.decodeIfPresent(String.self, forKey: .lastSnowSeasonKey)
        dailyHighs = (try? container.decodeIfPresent([String: Double].self, forKey: .dailyHighs)) ?? [:]
    }
}

extension StoreKey {
    /// 天气提醒的已排未发、已发记录、首雪季节键与每日最高温（`WeatherReminderLedger`；写入时排除备份）。
    static let weatherReminderLedger = StoreKey(rawValue: "weatherReminderLedger")
}

extension WeatherReminderKind {
    /// 界面上的名称（设置页、调试面板）。
    var displayName: String {
        switch self {
        case .precipitation: String(localized: "降水提醒")
        case .weatherChange: String(localized: "天气变化")
        case .sunset: String(localized: "日落提醒")
        case .morningGreeting: String(localized: "早晨问候")
        }
    }
}

extension UNAuthorizationStatus {
    /// 写日志、调试面板用。
    var logName: String {
        switch self {
        case .notDetermined: "notDetermined"
        case .denied: "denied"
        case .authorized: "authorized"
        case .provisional: "provisional"
        case .ephemeral: "ephemeral"
        @unknown default: "unknown"
        }
    }

    /// 可以发天气提醒：允许或临时允许。
    var allowsWeatherReminders: Bool { self == .authorized || self == .provisional }
}

// MARK: - 排程

/// 本地天气提醒的排程（1.4 FR-WX-08，`AppEnvironment.weatherReminders`，整个进程只有一个）。
///
/// - 规则在 Core `WeatherReminderPlanner`（未来 24 小时、免打扰、同类 6 小时、每天上限）；这里负责通知权限、取预报、
///   排成本地通知（日历触发器、普通中断级别）、已发记录与后台刷新。
/// - 时机：App 启动后与每次回到前台（天气刷新完成后）、后台刷新任务（不定位）、提醒设置改动后、调试面板。
/// - 通知点按经 ``handleNotificationResponse(actionIdentifier:sceneRawValue:)``（`AppNotificationDelegate` 转来）。
/// - 日志（`AppLog` 分类 `weather`）只记提醒类型、数量、权限状态与错误码，不记城市、坐标与歌名。
/// - `allowsSystemRequests == false`（单测宿主里的正式环境）时不碰通知中心与后台任务。
@Observable
final class WeatherReminderScheduler {
    /// 天气提醒的通知 id 前缀（Core `PlannedWeatherReminder.id` 为 `weather.<类型>.<yyyyMMddHHmm>`）。
    nonisolated static let identifierPrefix = "weather."
    /// 通知类别：带“播放”按钮（`AppNotificationDelegate.categories` 注册）。
    nonisolated static let categoryIdentifier = "WEATHER_REMINDER"
    nonisolated static let playActionIdentifier = "PLAY"
    nonisolated static let threadIdentifier = "weather"
    /// userInfo 键：情境 rawValue（“播放”开始的情境）/ 提醒类型 rawValue。
    nonisolated static let sceneUserInfoKey = "scene"
    nonisolated static let kindUserInfoKey = "kind"
    /// 后台刷新任务 ID（Info.plist 登记的 `$(PRODUCT_BUNDLE_IDENTIFIER).weather-refresh`）。
    nonisolated static let backgroundTaskIdentifier = (Bundle.main.bundleIdentifier ?? "MusicMate") + ".weather-refresh"
    /// 下一次后台刷新最早在多久之后（实际时间由系统决定）。
    nonisolated static let backgroundRefreshInterval: TimeInterval = 60 * 60

    /// 已排未发的提醒（按发出时间排序；调试面板列出）。
    private(set) var scheduled: [PlannedWeatherReminder]
    /// 最近一次读到的通知权限；还没读过为 nil。
    private(set) var authorizationStatus: UNAuthorizationStatus? = nil

    /// 点通知上的“播放”：开始该情境的连续播放（`AppEnvironment` 接 `startWeatherSceneStream(_:)`）。
    @ObservationIgnored var onPlay: ((WeatherScene) -> Void)?
    /// 点通知本身：打开首页天气卡片（`AppEnvironment` 接 `router.showHomeRoot()`）。
    @ObservationIgnored var onOpen: (() -> Void)?

    @ObservationIgnored private var ledger: WeatherReminderLedger
    @ObservationIgnored private var rescheduleTask: Task<Void, Never>? = nil
    /// 逐分钟降水跟着快照取：同一份快照（位置 + 取得时间）只取一次。
    @ObservationIgnored private var minuteCache: (snapshotID: String, minutes: [WeatherMinuteForecast]?)? = nil
    private let weather: WeatherStore
    private let center: any WeatherNotificationCenter
    private let backgroundRefresh: any WeatherBackgroundRefreshScheduling
    private let store: JSONFileStore
    private let log: AppLog
    private let allowsSystemRequests: Bool
    private let calendar: Calendar
    private let now: () -> Date

    /// `calendar` 只取时区（排程、触发器的年月日时分、每日最高温的日期）；正式环境用 `Calendar.current`。
    init(
        weather: WeatherStore,
        center: any WeatherNotificationCenter,
        backgroundRefresh: any WeatherBackgroundRefreshScheduling,
        store: JSONFileStore,
        log: AppLog,
        allowsSystemRequests: Bool = true,
        calendar: Calendar = .current,
        now: @escaping () -> Date = { Date() }
    ) {
        self.weather = weather
        self.center = center
        self.backgroundRefresh = backgroundRefresh
        self.store = store
        self.log = log
        self.allowsSystemRequests = allowsSystemRequests
        self.calendar = calendar
        self.now = now
        let ledger = store.load(WeatherReminderLedger.self, forKey: .weatherReminderLedger) ?? WeatherReminderLedger()
        self.ledger = ledger
        self.scheduled = ledger.scheduled
    }

    // MARK: 设置与权限（设置页用）

    /// 改提醒设置（开关、早晨时间、每日上限、免打扰）：写入 `WeatherStore.settings.reminders`，按是否还有开启的提醒
    /// 预约或取消后台刷新，再重排。打开开关前的说明与权限申请（``requestAuthorization()``）由设置页负责。
    func updateSettings(_ reminders: WeatherReminderSettings) async {
        weather.setReminderSettings(reminders)
        updateBackgroundRefresh()
        await reschedule()
    }

    /// 改一项的写法：`await env.weatherReminders.updateSettings { $0.setEnabled(true, for: .precipitation) }`。
    func updateSettings(_ change: (inout WeatherReminderSettings) -> Void) async {
        var reminders = weather.settings.reminders
        change(&reminders)
        await updateSettings(reminders)
    }

    /// 读一次通知权限（更新 ``authorizationStatus``）。
    @discardableResult
    func refreshAuthorizationStatus() async -> UNAuthorizationStatus {
        guard allowsSystemRequests else { return .notDetermined }
        let status = await center.authorizationStatus()
        if status != authorizationStatus { log.info(.weather, "notification auth: \(status.logName)") }
        authorizationStatus = status
        return status
    }

    /// 申请通知权限（设置页在用户看过说明、确认开启提醒之后调用；还没决定过时弹系统授权框，之后只读状态）。
    /// 返回是否可以发提醒。
    func requestAuthorization() async -> Bool {
        guard allowsSystemRequests else { return false }
        do {
            _ = try await center.requestAuthorization()
        } catch {
            log.error(.weather, "notification auth request failed: \(AppLog.code(of: error))")
        }
        return await refreshAuthorizationStatus().allowsWeatherReminders
    }

    // MARK: 排程

    /// 按当前设置与预报重排（App 启动后、回到前台、后台刷新、设置改动后）。同时只跑一个，后来的排在后面。
    ///
    /// 先把已排未发里发出时间已过的记为已发；没有开启任何一类、或通知权限不是允许 / 临时允许 → 撤掉全部未发出的天气提醒；
    /// 否则刷新天气（新鲜时不请求；`locating == false` 时不定位，后台用）后排出未来 24 小时的提醒，先撤掉旧的未发出提醒
    /// 再加新的（id 稳定）。取不到天气时保留已排的提醒。`now` 为 nil 时用本对象的时钟。
    func reschedule(now: Date? = nil, locating: Bool = true) async {
        guard allowsSystemRequests else { return }
        // 串成链：每次等前一次结束（同 WeatherStore 的刷新）。
        let previous = rescheduleTask
        let task = Task {
            await previous?.value
            await performReschedule(now: now, locating: locating)
        }
        rescheduleTask = task
        await task.value
        if rescheduleTask == task { rescheduleTask = nil }
    }

    /// 有开启的提醒时预约一次后台刷新（最早约 1 小时后，实际时间由系统决定），全部关闭时取消。
    /// 进入后台、后台刷新结束、提醒设置改动时调用。
    func updateBackgroundRefresh() {
        guard allowsSystemRequests else { return }
        if weather.settings.reminders.hasAnyEnabled {
            backgroundRefresh.submit(earliestBeginDate: now().addingTimeInterval(Self.backgroundRefreshInterval))
        } else {
            backgroundRefresh.cancel()
        }
    }

    /// 后台刷新任务：不定位（手选城市或最近一次在前台取得的位置）刷新天气、重排，再约下一次。
    func handleBackgroundRefresh() async {
        log.info(.weather, "reminders background refresh")
        await reschedule(locating: false)
        updateBackgroundRefresh()
    }

    // MARK: 通知点按

    /// 用户点了天气通知：“播放” → 开始通知里情境的连续播放（先打开 App 再播放）；点通知本身 → 打开首页（天气卡片）。
    func handleNotificationResponse(actionIdentifier: String, sceneRawValue: String?) {
        switch actionIdentifier {
        case Self.playActionIdentifier:
            guard let scene = sceneRawValue.flatMap(WeatherScene.init(rawValue:)) else {
                log.info(.weather, "reminder action: play without scene")
                onOpen?()
                return
            }
            log.info(.weather, "reminder action: play \(scene.rawValue)")
            onPlay?(scene)
        case UNNotificationDefaultActionIdentifier:
            log.info(.weather, "reminder action: open")
            onOpen?()
        default:
            break
        }
    }

    // MARK: 内部

    private func performReschedule(now explicitNow: Date?, locating: Bool) async {
        recordDelivered(now: explicitNow ?? now())
        let settings = weather.settings.reminders
        guard settings.hasAnyEnabled else {
            await removeAllPending(reason: "off")
            return
        }
        let status = await refreshAuthorizationStatus()
        guard status.allowsWeatherReminders else {
            await removeAllPending(reason: "auth " + status.logName)
            return
        }
        await weather.refresh(locating: locating)
        guard var snapshot = weather.snapshot else {
            log.info(.weather, "reminders: no weather, kept \(ledger.scheduled.count)")
            return
        }
        let current = explicitNow ?? now()
        rememberObservations(from: snapshot, now: current)
        if settings.precipitationEnabled, snapshot.minutes == nil {
            snapshot.minutes = await minutes(for: snapshot)
        }
        let planned = WeatherReminderPlanner.plan(
            snapshot: snapshot,
            yesterdayHigh: yesterdayHigh(now: current),
            lastSnowSeasonKey: ledger.lastSnowSeasonKey,
            latitude: weather.locationLatitude,
            settings: settings,
            history: ledger.history,
            now: current,
            calendar: calendar
        )
        // 拿到新预报：先撤掉旧的（不再成立的就此消失），再按新结果加（id 稳定，同一条提醒照旧）。
        await removeAllPending(reason: nil)
        var added: [PlannedWeatherReminder] = []
        for reminder in planned {
            do {
                try await center.add(request(for: reminder))
                added.append(reminder)
            } catch {
                log.error(.weather, "reminder add failed: \(reminder.kind.rawValue) \(AppLog.code(of: error))")
            }
        }
        ledger.scheduled = added
        saveLedger()
        scheduled = added
        let kinds = added.map(\.kind.rawValue).joined(separator: ",")
        log.info(.weather, "reminders: scheduled \(added.count) [\(kinds)] auth \(status.logName)")
    }

    /// 已排未发里发出时间已过的（之前没被撤销，所以已经发出）记入已发记录；首雪提醒发出后存它的季节键。
    private func recordDelivered(now: Date) {
        let delivered = ledger.scheduled.filter { $0.fireDate <= now }
        let pruned = WeatherReminderPlanner.prunedHistory(ledger.history, now: now)
        guard !delivered.isEmpty || pruned.count != ledger.history.count else { return }
        ledger.scheduled.removeAll { $0.fireDate <= now }
        ledger.history = WeatherReminderPlanner.prunedHistory(pruned + delivered.map { WeatherReminderRecord($0) }, now: now)
        if let season = delivered.compactMap(\.snowSeasonKey).last {
            ledger.lastSnowSeasonKey = season
        }
        saveLedger()
        scheduled = ledger.scheduled
        if !delivered.isEmpty {
            log.info(.weather, "reminders delivered: \(delivered.map(\.kind.rawValue).joined(separator: ","))")
        }
    }

    /// 撤掉本 App 全部未发出的天气提醒：通知中心里 id 以 `weather.` 开头的，加上记录里已排未发的。
    private func removeAllPending(reason: String?) async {
        let pendingIDs = await center.pendingRequests().map(\.identifier).filter { $0.hasPrefix(Self.identifierPrefix) }
        let ids = Set(pendingIDs + ledger.scheduled.map(\.id)).sorted()
        if !ids.isEmpty {
            center.removePendingRequests(withIdentifiers: ids)
        }
        if !ledger.scheduled.isEmpty {
            ledger.scheduled = []
            saveLedger()
        }
        scheduled = []
        if let reason, !ids.isEmpty {
            log.info(.weather, "reminders: removed \(ids.count) (\(reason))")
        }
    }

    /// 记下今天的最高温（留最近 3 天）；看到当季正在下雪时记下季节键（之后的雪不再算“入冬后第一场雪”）。
    private func rememberObservations(from snapshot: WeatherSnapshot, now: Date) {
        var changed = false
        if let today = WeatherStore.dailyForecast(containing: now, in: snapshot.daily) {
            let key = dayKey(for: now)
            if ledger.dailyHighs[key] != today.highTemperature {
                ledger.dailyHighs[key] = today.highTemperature
                let kept = Set(ledger.dailyHighs.keys.sorted().suffix(3))
                ledger.dailyHighs = ledger.dailyHighs.filter { kept.contains($0.key) }
                changed = true
            }
        }
        if snapshot.current.category == .snow,
           let season = WeatherReminderPlanner.snowSeasonKey(for: now, latitude: weather.locationLatitude, calendar: calendar),
           season != ledger.lastSnowSeasonKey {
            ledger.lastSnowSeasonKey = season
            changed = true
        }
        if changed { saveLedger() }
    }

    private func yesterdayHigh(now: Date) -> Double? {
        guard let yesterday = gregorian.date(byAdding: .day, value: -1, to: now) else { return nil }
        return ledger.dailyHighs[dayKey(for: yesterday)]
    }

    /// 公历 "yyyy-MM-dd"（排程时区）；自己拼数字，不受语言与地区设置影响。
    private func dayKey(for date: Date) -> String {
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        func padded(_ value: Int?) -> String {
            let number = value ?? 0
            return (number < 10 ? "0" : "") + String(number)
        }
        return String(parts.year ?? 0) + "-" + padded(parts.month) + "-" + padded(parts.day)
    }

    private var gregorian: Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian
    }

    /// 逐分钟降水（降水提醒用）：同一份快照只取一次，取不到为 nil（只按逐小时排）。不定位：用快照所在的位置。
    private func minutes(for snapshot: WeatherSnapshot) async -> [WeatherMinuteForecast]? {
        let snapshotID = snapshot.locationKey + "@" + String(snapshot.fetchedAt.timeIntervalSinceReferenceDate)
        if let minuteCache, minuteCache.snapshotID == snapshotID { return minuteCache.minutes }
        do {
            let minutes = try await weather.minuteForecast(locating: false)
            minuteCache = (snapshotID, minutes)
            return minutes
        } catch {
            // WeatherStore 已记错误码；下次重排再试。
            return nil
        }
    }

    /// 一条提醒的通知请求：日历触发器（年月日时分，不重复）。
    private func request(for reminder: PlannedWeatherReminder) -> UNNotificationRequest {
        let content = Self.makeContent(title: reminder.title, body: reminder.body, scene: reminder.scene, kind: reminder.kind.rawValue)
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: reminder.fireDate)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        return UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger)
    }

    /// 通知内容：默认声音、带“播放”的类别、归在同一组、普通中断级别（不用“时效性”）、userInfo 带情境与类型。
    static func makeContent(title: String, body: String, scene: WeatherScene, kind: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = categoryIdentifier
        content.threadIdentifier = threadIdentifier
        content.interruptionLevel = .active
        content.userInfo = [sceneUserInfoKey: scene.rawValue, kindUserInfoKey: kind]
        return content
    }

    private func saveLedger() {
        do {
            try store.save(ledger, forKey: .weatherReminderLedger, excludedFromBackup: true)
        } catch {
            log.error(.weather, "reminder ledger save failed: \(AppLog.code(of: error))")
        }
    }
}

#if DEBUG_PANEL
extension WeatherReminderScheduler {
    /// 调试面板“立即发一条测试通知”：5 秒后发，不经排程规则（不受每日上限、免打扰与同类间隔限制），用当前情境；
    /// 还没决定过通知权限时先申请。id 不以 `weather.` 开头，重排不会撤掉它，也不记入已发记录。返回是否已排上。
    @discardableResult
    func sendTestNotification() async -> Bool {
        guard allowsSystemRequests else { return false }
        var status = await refreshAuthorizationStatus()
        if status == .notDetermined {
            _ = await requestAuthorization()
            status = authorizationStatus ?? .notDetermined
        }
        guard status.allowsWeatherReminders else { return false }
        let scene = weather.currentScene ?? .sunny
        let content = Self.makeContent(
            title: String(localized: "测试 · 天气提醒"),
            body: String(localized: "这是一条测试通知（\(scene.displayName)），点“播放”开始这个情境的连续播放。"),
            scene: scene,
            kind: "test"
        )
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        let request = UNNotificationRequest(identifier: "debug.weather-test." + UUID().uuidString, content: content, trigger: trigger)
        do {
            try await center.add(request)
            log.debug(.debug, "test notification scheduled")
            return true
        } catch {
            log.error(.weather, "test notification failed: \(AppLog.code(of: error))")
            return false
        }
    }
}
#endif
