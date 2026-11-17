import Foundation
import MusicMateCore
import Observation
import UserNotifications

// 天气提醒（1.4 FR-WX-08）打开前的同意流程与首页天气卡片的一次性邀请（审核条款 4.5.4：推广性质的通知必须事先明确同意）。
// 通知权限的读取 / 申请与排程在 `WeatherReminderScheduler`；界面见 `WeatherReminderConsentViews.swift`（说明 sheet、提示、邀请行）
// 与设置页的 `WeatherReminderSettingsSection`。

/// 同意流程的本机记录（`StoreKey.weatherReminderConsent`）。
nonisolated struct WeatherReminderConsentRecord: Codable, Sendable, Hashable {
    /// 看过说明并点了“继续”：之后通知已允许时打开开关不再弹说明。
    var hasAcknowledgedExplanation: Bool
    /// 首页天气卡片的邀请出现过（第一次出现就记，只问一次）。
    var hasShownHomeInvite: Bool

    init(hasAcknowledgedExplanation: Bool = false, hasShownHomeInvite: Bool = false) {
        self.hasAcknowledgedExplanation = hasAcknowledgedExplanation
        self.hasShownHomeInvite = hasShownHomeInvite
    }

    private enum CodingKeys: String, CodingKey {
        case hasAcknowledgedExplanation, hasShownHomeInvite
    }

    /// 缺字段按 false（以后加字段照此写）。
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hasAcknowledgedExplanation = try container.decodeIfPresent(Bool.self, forKey: .hasAcknowledgedExplanation) ?? false
        hasShownHomeInvite = try container.decodeIfPresent(Bool.self, forKey: .hasShownHomeInvite) ?? false
    }
}

extension StoreKey {
    /// 天气提醒同意流程的记录（`WeatherReminderConsentRecord`：是否确认过说明、首页邀请是否出现过）。
    static let weatherReminderConsent = StoreKey(rawValue: "weatherReminderConsent")
}

/// 打开天气提醒的同意流程与首页一次性邀请（`AppEnvironment.weatherReminderConsent`；设置页开关与首页邀请共用这一份状态，
/// 说明 sheet 与“去系统设置”提示由根视图的 `weatherReminderConsentPresenter()` 显示）。可单测（`WeatherReminderConsentModelTests`）。
///
/// 打开任一类提醒（``setEnabled(_:for:)`` / ``requestEnable(_:)``；开关先显示为开，等结果）：
/// - 通知权限已被拒 → 不弹说明，提示“可以在系统设置中允许 MusicMate 发送通知”（带“打开系统设置”），开关回到关闭。
/// - 已允许（含临时允许）且确认过说明 → 直接打开。
/// - 其余（还没决定，或已允许但没确认过说明）→ 弹说明（会发哪几类、每天最多几条、免打扰、可能不准、随时可关）：
///   “继续”（``confirmExplanation()``）记“已确认” → `requestAuthorization()` → 允许则打开，拒绝则开关回到关闭并提示去系统设置（E2E-24）；
///   “暂不开启”或下滑关掉（``declineExplanation()``）→ 开关回到关闭，不申请权限。
/// 关掉开关、改问候时间 / 每天最多 / 免打扰不需要同意：``update(_:)`` 立即写入设置（界面不闪回），再让 scheduler 预约 / 取消后台刷新并重排。
///
/// 首页邀请“下雨前提醒我？”（只问一次，规则同 1.3 的个性化邀请）：卡片显示天气时调 ``showHomeInviteIfEligible()``——没开任何提醒、
/// 从没出现过（`hasShownHomeInvite`）、不在单测宿主里 → 显示，并且**第一次出现就记为已显示**；本次运行一直显示，直到点了
/// “开启”（``acceptHomeInvite()``：收起，走同一个说明 → 权限流程打开降水提醒）或“不用了”（``dismissHomeInvite()``）。
@MainActor
@Observable
final class WeatherReminderConsentModel {
    /// 正在等说明 / 权限结果的那一类：开关先显示为开；“暂不开启”、拒绝后回到关闭。
    private(set) var pendingKind: WeatherReminderKind?
    /// 说明 sheet 是否显示。
    private(set) var isExplanationPresented = false
    /// “可以在系统设置中允许 MusicMate 发送通知”提示（拒绝后，或权限之前已被拒时打开开关）；提示关掉时由界面置回 false。
    var isDeniedNoticePresented = false
    /// 首页邀请本次运行是否在显示（界面读 ``showsHomeInvite``）。
    private(set) var isHomeInviteVisible = false
    /// 本机记录（是否确认过说明、首页邀请是否出现过）。
    private(set) var record: WeatherReminderConsentRecord

    @ObservationIgnored private let weather: WeatherStore
    @ObservationIgnored private let scheduler: WeatherReminderScheduler
    @ObservationIgnored private let store: JSONFileStore
    @ObservationIgnored private let log: AppLog
    @ObservationIgnored private let suppressesHomeInvite: Bool
    /// 时间选择器与时分互转用的日历（正式环境 `.current`，与 DatePicker 一致）。
    @ObservationIgnored private let calendar: Calendar

    /// - Parameter suppressesHomeInvite: 单测宿主里为 true（不显示首页邀请，也不写记录）。
    init(
        weather: WeatherStore,
        scheduler: WeatherReminderScheduler,
        store: JSONFileStore,
        log: AppLog,
        suppressesHomeInvite: Bool = false,
        calendar: Calendar = .current
    ) {
        self.weather = weather
        self.scheduler = scheduler
        self.store = store
        self.log = log
        self.suppressesHomeInvite = suppressesHomeInvite
        self.calendar = calendar
        record = store.load(WeatherReminderConsentRecord.self, forKey: .weatherReminderConsent) ?? WeatherReminderConsentRecord()
    }

    /// 当前的提醒设置（`WeatherStore.settings.reminders`）。
    var reminders: WeatherReminderSettings { weather.settings.reminders }

    /// 是否确认过说明。
    var hasAcknowledgedExplanation: Bool { record.hasAcknowledgedExplanation }

    /// 开关显示的值：已开启，或正在等说明 / 权限。
    func isOn(_ kind: WeatherReminderKind) -> Bool {
        reminders.isEnabled(kind) || pendingKind == kind
    }

    // MARK: 打开 / 关掉

    /// 设置页开关（同步调用）：打开走同意流程（先同步记下“正在打开”，开关不跳回），关掉立即生效。
    func setEnabled(_ enabled: Bool, for kind: WeatherReminderKind) {
        if enabled {
            guard pendingKind == nil, !reminders.isEnabled(kind) else { return }
            pendingKind = kind
            Task { await requestEnable(kind) }
        } else if pendingKind == kind {
            isExplanationPresented = false
            pendingKind = nil
        } else {
            update { $0.setEnabled(false, for: kind) }
        }
    }

    /// 打开一类提醒的同意流程（规则见类型说明）。
    func requestEnable(_ kind: WeatherReminderKind) async {
        guard pendingKind == nil || pendingKind == kind else { return }
        pendingKind = kind
        let status = await scheduler.refreshAuthorizationStatus()
        // 读权限期间开关又被关掉。
        guard pendingKind == kind else { return }
        if status == .denied {
            pendingKind = nil
            isDeniedNoticePresented = true
            log.info(.weather, "reminder consent: notifications denied (\(kind.rawValue))")
        } else if status.allowsWeatherReminders, record.hasAcknowledgedExplanation {
            await enable(kind)
        } else {
            isExplanationPresented = true
            log.info(.weather, "reminder consent: explanation shown (\(kind.rawValue))")
        }
    }

    /// 说明里的“继续”：记“已确认” → 申请通知权限 → 允许则打开，拒绝则开关回到关闭并提示去系统设置。
    func confirmExplanation() async {
        guard isExplanationPresented, let kind = pendingKind else { return }
        isExplanationPresented = false
        saveRecord { $0.hasAcknowledgedExplanation = true }
        let granted = await scheduler.requestAuthorization()
        guard pendingKind == kind else { return }
        if granted {
            await enable(kind)
        } else {
            pendingKind = nil
            isDeniedNoticePresented = true
            log.info(.weather, "reminder consent: authorization declined (\(kind.rawValue))")
        }
    }

    /// 说明里的“暂不开启”，或下滑关掉说明：开关回到关闭，不申请权限。
    func declineExplanation() {
        guard isExplanationPresented else { return }
        isExplanationPresented = false
        pendingKind = nil
        log.info(.weather, "reminder consent: explanation declined")
    }

    private func enable(_ kind: WeatherReminderKind) async {
        // 先写设置再清“正在打开”（同一轮里做完，开关不闪回）。
        let task = update { $0.setEnabled(true, for: kind) }
        pendingKind = nil
        log.info(.weather, "reminder enabled: \(kind.rawValue)")
        await task.value
    }

    // MARK: 设置值（不需要同意）

    /// 立即写入提醒设置（界面马上更新），再让 scheduler 读最新设置：预约 / 取消后台刷新并重排。返回重排的任务（单测等它）。
    @discardableResult
    func update(_ change: (inout WeatherReminderSettings) -> Void) -> Task<Void, Never> {
        var settings = weather.settings.reminders
        change(&settings)
        weather.setReminderSettings(settings)
        let scheduler = scheduler
        return Task { await scheduler.updateSettings { _ in } }
    }

    /// 每天最多几条（1...3，超出收进范围）。
    @discardableResult
    func setDailyLimit(_ limit: Int) -> Task<Void, Never> {
        update { $0.dailyLimit = limit }
    }

    /// 早晨问候的时间（时间选择器选出的时刻）。
    @discardableResult
    func setMorningTime(_ date: Date) -> Task<Void, Never> {
        let time = timeOfDay(from: date)
        return update { $0.morningTime = time }
    }

    /// 免打扰开始。
    @discardableResult
    func setQuietHoursStart(_ date: Date) -> Task<Void, Never> {
        let time = timeOfDay(from: date)
        return update { $0.quietHoursStart = time }
    }

    /// 免打扰结束（早于开始即到次日）。
    @discardableResult
    func setQuietHoursEnd(_ date: Date) -> Task<Void, Never> {
        let time = timeOfDay(from: date)
        return update { $0.quietHoursEnd = time }
    }

    /// 时间选择器显示用：今天的这一时刻（按 `calendar` 的时区）。
    func pickerDate(for time: WeatherReminderTimeOfDay) -> Date {
        time.date(on: Date(), calendar: calendar) ?? Date()
    }

    /// 时间选择器选出的时刻 → 时分（按 `calendar` 的时区）。
    func timeOfDay(from date: Date) -> WeatherReminderTimeOfDay {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        return WeatherReminderTimeOfDay(hour: components.hour ?? 0, minute: components.minute ?? 0)
    }

    // MARK: 首页邀请（只问一次）

    /// 首页邀请现在是否显示：本次运行出现过、还没点选，且仍然没开任何提醒。
    var showsHomeInvite: Bool {
        isHomeInviteVisible && !reminders.hasAnyEnabled
    }

    /// 首页天气卡片显示天气时调用：没开任何提醒、从没出现过、不在单测宿主里 → 显示，并立即记为已显示。
    func showHomeInviteIfEligible() {
        guard !isHomeInviteVisible, !suppressesHomeInvite, !record.hasShownHomeInvite, !reminders.hasAnyEnabled else { return }
        presentHomeInvite()
    }

    /// 邀请里的“开启”：收起，走同一个说明 → 权限流程打开降水提醒。
    func acceptHomeInvite() async {
        isHomeInviteVisible = false
        log.info(.weather, "reminder invite accepted")
        guard !reminders.isEnabled(.precipitation) else { return }
        await requestEnable(.precipitation)
    }

    /// 邀请里的“不用了”：收起（已记为出现过，不再出现）。
    func dismissHomeInvite() {
        isHomeInviteVisible = false
        log.info(.weather, "reminder invite dismissed")
    }

    private func presentHomeInvite() {
        isHomeInviteVisible = true
        saveRecord { $0.hasShownHomeInvite = true }
        log.info(.weather, "reminder invite shown")
    }

    private func saveRecord(_ change: (inout WeatherReminderConsentRecord) -> Void) {
        change(&record)
        do {
            try store.save(record, forKey: .weatherReminderConsent)
        } catch {
            log.error(.store, "save weather reminder consent failed: \(AppLog.code(of: error))")
        }
    }

    #if DEBUG_PANEL
    /// 截图钩子 `weatherHome:<类别>:invite`：不看“出现过”的记录，直接显示首页邀请（出现即照常记下）。
    func forceHomeInviteForDemo() {
        presentHomeInvite()
    }

    /// 截图钩子 `weatherReminderConsent`：直接弹出打开该类提醒前的说明（不读通知权限）。
    func presentExplanationForDemo(_ kind: WeatherReminderKind) {
        pendingKind = kind
        isExplanationPresented = true
    }
    #endif
}

extension WeatherReminderKind {
    /// 设置页开关下、说明 sheet 里的一行说明。
    var settingsDescription: String {
        switch self {
        case .precipitation: String(localized: "预计开始下雨或下雪前提醒")
        case .weatherChange: String(localized: "明显降温或升温、入冬第一场雪、持续降水后转晴时提醒")
        case .sunset: String(localized: "晴或少云、看得到日落时，日落前 15 分钟提醒")
        case .morningGreeting: String(localized: "每天在你选的时间说说今天的天气")
        }
    }

    /// 说明 sheet 里的图标。
    var symbolName: String {
        switch self {
        case .precipitation: "cloud.rain"
        case .weatherChange: "thermometer.medium"
        case .sunset: "sunset"
        case .morningGreeting: "sun.horizon"
        }
    }
}

extension WeatherReminderTimeOfDay {
    /// “7:30”“22:00”（24 小时制）。
    var displayText: String {
        minute < 10 ? "\(hour):0\(minute)" : "\(hour):\(minute)"
    }
}

extension WeatherReminderSettings {
    /// 免打扰时段的文字：“22:00 – 次日 8:00”（结束早于开始即跨午夜）/“13:00 – 15:00”；开始与结束相同（不设免打扰）为 nil。
    var quietHoursText: String? {
        guard hasQuietHours else { return nil }
        let start = quietHoursStart.displayText
        let end = quietHoursEnd.displayText
        return quietHoursEnd < quietHoursStart
            ? String(localized: "\(start) – 次日 \(end)")
            : String(localized: "\(start) – \(end)")
    }
}
