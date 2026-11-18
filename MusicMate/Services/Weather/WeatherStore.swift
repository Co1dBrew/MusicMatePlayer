import Foundation
import MusicMateCore

/// 取不到天气的原因（``WeatherState/unavailable(_:)``）。
nonisolated enum WeatherUnavailableReason: Sendable, Hashable {
    /// 没有设置位置，或“使用当前位置”时取不到坐标。
    case noLocation
    /// 没有网络。
    case offline
    /// 请求失败，含授权与配额问题（错误码见 ``WeatherStore/lastErrorCode``）。
    case failed
}

/// 天气状态（``WeatherStore/state``）。
nonisolated enum WeatherState: Sendable, Equatable {
    /// 还没取过（启动后、换位置后，等 `refresh()`）。
    case idle
    /// 正在取，且手上没有这个位置的天气可显示。
    case loading
    case available(WeatherSnapshot)
    case unavailable(WeatherUnavailableReason)
}

/// 一次性的位置提示（``WeatherStore/locationNotice``）：“使用当前位置”没有权限或定位失败、已退回手选城市（或未设置）时给出。
/// 界面显示后调 ``WeatherStore/dismissLocationNotice()``；改位置时自动清掉。
nonisolated struct WeatherLocationNotice: Sendable, Hashable {
    nonisolated enum Reason: Sendable, Hashable {
        /// 定位权限被拒或受限（含系统定位服务关闭）。
        case permissionDenied
        /// 定位失败或超时。
        case locationFailed
    }

    var reason: Reason
    /// 退回了上一次手选的城市；为 false 时没有手选过，位置改为未设置。
    var fellBackToManual: Bool

    /// 界面文案。
    var message: String {
        switch (reason, fellBackToManual) {
        case (.permissionDenied, true): String(localized: "没有定位权限，已改用手选城市。可以在系统设置中允许 MusicMate 使用位置。")
        case (.permissionDenied, false): String(localized: "没有定位权限。可以在系统设置中允许 MusicMate 使用位置，或者选择一个城市。")
        case (.locationFailed, true): String(localized: "暂时无法取得当前位置，已改用手选城市。")
        case (.locationFailed, false): String(localized: "暂时无法取得当前位置。可以稍后再试，或者选择一个城市。")
        }
    }

    /// 是否给“打开系统设置”按钮（权限问题才给）。
    var suggestsSystemSettings: Bool { reason == .permissionDenied }
}

/// 天气服务（1.4 FR-WX-01，`AppEnvironment.weather`，整个进程只有一个）：位置设置、取天气、当前情境、来源标识。
///
/// - 位置：手选城市不需要定位权限；“使用当前位置”经 ``coordinateSource`` 在真正要取天气时定位一次（上次定位取到的天气还新鲜时不定位）。
///   用户点“使用当前位置”（``useCurrentLocation()``）时权限被拒 / 受限、定位失败或超时，以及自动刷新时发现权限被收回，
///   位置改回上一次手选的城市（没有手选过为未设置）并给出 ``locationNotice``；自动刷新不弹授权框，偶发的定位失败不改设置。
/// - 一次请求取当前 + 逐小时 + 逐日，按当前天气 30 分钟（`WeatherCachePolicy.current`）判断是否新鲜，新鲜时不请求。
/// - 缓存：内存 + `StoreKey.weatherSnapshot`（最近一份，排除备份），按 `WeatherCachePolicy.locationKey` 区分位置。
///   快照的 `fetchedAt` 以本对象的时钟为准。
/// - 计数：每次调用数据来源取快照或逐分钟降水 +1（`StoreKey.weatherRequestUsage`，按公历年月归零）。
/// - 取不到天气时只更新 `state`，不弹窗、不抛到界面。
/// - 日志（`AppLog` 分类 `weather`）只记类别、温度带、请求结果与错误码，不记坐标与城市名。
/// - `allowsRequests == false`（单测宿主里的正式环境）时不请求，状态只来自本地缓存。
@Observable
final class WeatherStore {
    /// 当前状态。同一位置刷新期间保持原来的 available（见 ``isRefreshing``）。
    private(set) var state: WeatherState = .idle {
        didSet { if state != oldValue { onWeatherChange?() } }
    }
    private(set) var settings: WeatherSettings
    /// 来源标识（``loadAttribution()`` 取到后缓存在内存）；还没取到为 nil，界面显示 `WeatherAttributionInfo.fallback`。
    private(set) var attribution: WeatherAttributionInfo? = nil {
        didSet { if attribution != oldValue { onWeatherChange?() } }
    }
    /// ``state`` 或 ``attribution`` 变了时调用（取到新天气、变成不可用、位置清空 / 换位置、换数据来源、取到来源标识）：
    /// `AppEnvironment` 用它把天气发布给小组件（`WeatherWidgetPublisher`，FR-WX-13）。同步调用，不要在里面改天气。
    @ObservationIgnored var onWeatherChange: (() -> Void)?
    /// ``settings`` 改了、存下之后调用（位置、推荐参考天气、天气提醒设置，含 iCloud 同步写回引起的）：设置同步
    /// （`SettingsSyncField.weather`）据此差分。同步调用，不要在里面改设置。
    @ObservationIgnored var onSettingsChange: (@MainActor () -> Void)?
    /// 本月请求次数的记录（读次数用 ``monthlyRequestCount``）。
    private(set) var requestUsage: WeatherRequestUsage
    /// 最近一次请求失败的错误码（取到快照后清空），诊断用。
    private(set) var lastErrorCode: String? = nil
    /// 正在向数据来源取快照。
    private(set) var isRefreshing = false
    /// 数据来源（实时 / 模拟），调试开关经 ``replaceProvider(_:)`` 更换。
    private(set) var provider: any WeatherProviding

    /// 一次性的位置提示（退回手选城市后给出）；界面显示后调 ``dismissLocationNotice()``。
    private(set) var locationNotice: WeatherLocationNotice? = nil
    /// ``useCurrentLocation()`` 进行中（申请权限、定位、取天气）。
    private(set) var isLocating = false

    /// “使用当前位置”的坐标来源；为 nil 时当前位置按“没有位置”处理。
    @ObservationIgnored var coordinateSource: (any WeatherCoordinateSource)?

    /// 上次“使用当前位置”定位得到的缓存键（只在内存，换位置时清掉）：这个位置的天气还新鲜时自动刷新不再定位。
    @ObservationIgnored private var currentLocationKey: String? = nil
    /// 最近一次“使用当前位置”在前台定位得到的坐标（`StoreKey.weatherLastLocatedCoordinate`，排除备份；换位置时清掉）：
    /// 不定位的刷新（后台刷新天气提醒，`refresh(locating: false)`）用它，不为后台任务定位（FR-WX-08）。
    @ObservationIgnored private var lastLocatedCoordinate: WeatherCoordinate? = nil
    @ObservationIgnored private var cachedSnapshot: WeatherSnapshot? = nil
    @ObservationIgnored private var refreshTask: Task<Void, Never>? = nil
    @ObservationIgnored private var attributionTask: Task<Void, Never>? = nil
    /// 位置或数据来源每改一次加 1：进行中的请求回来时发现变了就作废。
    @ObservationIgnored private var revision = 0
    private let store: JSONFileStore
    private let log: AppLog
    private let allowsRequests: Bool
    private let policy: WeatherCachePolicy
    private let calendar: Calendar
    private let now: () -> Date

    init(
        provider: any WeatherProviding,
        store: JSONFileStore,
        log: AppLog,
        coordinateSource: (any WeatherCoordinateSource)? = nil,
        allowsRequests: Bool = true,
        policy: WeatherCachePolicy = .standard,
        calendar: Calendar = Calendar(identifier: .gregorian),
        now: @escaping () -> Date = { Date() }
    ) {
        self.provider = provider
        self.store = store
        self.log = log
        self.coordinateSource = coordinateSource
        self.allowsRequests = allowsRequests
        self.policy = policy
        self.calendar = calendar
        self.now = now
        self.settings = store.load(WeatherSettings.self, forKey: .weatherSettings) ?? WeatherSettings()
        self.requestUsage = store.load(WeatherRequestUsage.self, forKey: .weatherRequestUsage) ?? WeatherRequestUsage()
        self.cachedSnapshot = store.load(WeatherSnapshot.self, forKey: .weatherSnapshot)
        self.lastLocatedCoordinate = store.load(WeatherCoordinate.self, forKey: .weatherLastLocatedCoordinate)
        self.state = restoredState()
    }

    // MARK: 读天气

    /// 有天气时的快照（`state` 为 available）。
    var snapshot: WeatherSnapshot? {
        switch state {
        case let .available(snapshot): snapshot
        default: nil
        }
    }

    var current: WeatherCurrent? { snapshot?.current }
    /// 当前天气的类别（10 类）。
    var currentCategory: WeatherCategory? { snapshot?.current.category }
    /// 按体感温度分的温度带。
    var temperatureBand: TemperatureBand? { snapshot?.current.temperatureBand }
    /// WeatherKit 的白天标记。
    var isDaylight: Bool? { snapshot?.current.isDaylight }
    /// 今天（包含此刻的那一天）的逐日预报。
    var today: WeatherDailyForecast? { snapshot.flatMap { Self.dailyForecast(containing: now(), in: $0.daily) } }
    /// 此刻的情境（首页卡片“播放 · 雨天”、情境播放用）；没有天气时为 nil。
    var currentScene: WeatherScene? { scene(at: now()) }
    /// 推荐用的情境：关闭“推荐参考天气”或没有天气时为 nil。
    var recommendationScene: WeatherScene? { settings.recommendationUsesWeather ? currentScene : nil }
    /// 本月（公历）的请求次数，换月后读到 0。
    var monthlyRequestCount: Int { requestUsage.requests(inMonthOf: now(), calendar: calendar) }

    /// 所在地纬度（天气提醒分南北半球的雪季用）：手选城市的，或最近一次定位的；未知为 nil。不写日志。
    var locationLatitude: Double? {
        switch settings.location {
        case .none: nil
        case let .manual(location): location.latitude
        case .currentLocation: lastLocatedCoordinate?.latitude
        }
    }

    /// `date` 时的情境：当前天气 + 包含 `date` 那天的日出日落（`WeatherSceneMatcher.primaryScene`）。
    func scene(at date: Date) -> WeatherScene? {
        guard let snapshot else { return nil }
        let day = Self.dailyForecast(containing: date, in: snapshot.daily)
        return WeatherSceneMatcher.primaryScene(for: snapshot.current, now: date, sunrise: day?.sunrise, sunset: day?.sunset)
    }

    /// 收听日志给一条记录附加的天气（PRD FR-WX-10）：`date`（记录的开始时间）时的情境、昼夜与温度带。
    /// 没有天气、或手上的数据覆盖不到 `date` 时为 nil（记录不带天气，视为未知）。规则见 ``listeningWeather(at:in:)``。
    /// 只有这三个字段：不含坐标、城市名。
    func listeningWeather(at date: Date) -> ListeningWeather? {
        guard let snapshot else { return nil }
        return Self.listeningWeather(at: date, in: snapshot)
    }

    /// 当前天气可以代表的时间范围：观测时间前后各 1 小时。
    nonisolated static let listeningWeatherCurrentTolerance: TimeInterval = 60 * 60

    /// `snapshot` 里 `date` 时的天气：优先用覆盖 `date` 的逐小时预报（该小时开始 ≤ `date` < 开始 + 1 小时），
    /// 否则在 `date` 与当前天气的观测时间相差不超过 1 小时时用当前天气，都没有为 nil。
    /// 情境的匹配方式同 ``scene(at:)``（包含 `date` 那天的日出日落），但天气类别、昼夜、体感温度都取自选中的那条数据；
    /// 温度带按体感温度分。
    nonisolated static func listeningWeather(at date: Date, in snapshot: WeatherSnapshot) -> ListeningWeather? {
        let weather: WeatherCurrent
        if let hour = snapshot.hourly.last(where: { $0.date <= date && date.timeIntervalSince($0.date) < 60 * 60 }) {
            weather = WeatherCurrent(
                date: hour.date,
                condition: hour.condition,
                category: hour.category,
                isDaylight: hour.isDaylight,
                temperature: hour.temperature,
                apparentTemperature: hour.apparentTemperature
            )
        } else if abs(date.timeIntervalSince(snapshot.current.date)) <= listeningWeatherCurrentTolerance {
            weather = snapshot.current
        } else {
            return nil
        }
        let day = dailyForecast(containing: date, in: snapshot.daily)
        let scene = WeatherSceneMatcher.primaryScene(for: weather, now: date, sunrise: day?.sunrise, sunset: day?.sunset)
        return ListeningWeather(scene: scene, isDaylight: weather.isDaylight, temperatureBand: weather.temperatureBand)
    }

    /// `daily` 里包含 `date` 的那一天：开始时间不晚于 `date`、相差不到 24 小时（WeatherKit 的逐日预报从所在地 0 点开始）。
    nonisolated static func dailyForecast(containing date: Date, in daily: [WeatherDailyForecast]) -> WeatherDailyForecast? {
        daily.last { $0.date <= date && date.timeIntervalSince($0.date) < 24 * 60 * 60 }
    }

    // MARK: 设置

    /// 改位置（城市选择、设置页用）。只更新状态与设置，不请求：改完调 ``refresh(force:)`` 取新位置的天气。
    /// 手选城市同时记为 `lastManualLocation`；清掉 ``locationNotice``。“使用当前位置”请用 ``useCurrentLocation()``（会申请权限）。
    func setLocation(_ location: WeatherLocationSetting) {
        locationNotice = nil
        guard location != settings.location else { return }
        settings.location = location
        if let manual = location.manualLocation { settings.lastManualLocation = manual }
        currentLocationKey = nil
        clearLastLocatedCoordinate()
        saveSettings()
        revision += 1
        state = restoredState()
        log.info(.weather, "location: \(location.logName)")
    }

    /// 改为“使用当前位置”并取天气（首页卡片、城市选择、设置页的按钮）：还没决定过定位权限时先弹系统授权框，再定位一次。
    /// 权限被拒 / 受限、定位失败或超时：位置改回上一次手选的城市（没有手选过为未设置），给出 ``locationNotice``，再取那里的天气。
    /// 不弹错误、不抛到界面。单测宿主（`allowsRequests == false`）里只改设置。
    func useCurrentLocation() async {
        setLocation(.currentLocation)
        guard allowsRequests else { return }
        isLocating = true
        defer { isLocating = false }
        await enqueueRefresh(force: false, userInitiated: true)
    }

    /// 界面显示过 ``locationNotice`` 后清掉。
    func dismissLocationNotice() {
        locationNotice = nil
    }

    /// 推荐是否参考天气。
    func setRecommendationUsesWeather(_ enabled: Bool) {
        guard enabled != settings.recommendationUsesWeather else { return }
        settings.recommendationUsesWeather = enabled
        saveSettings()
    }

    /// 情境播放时显示实时活动（FR-WX-15）。只写设置；实时活动由 `WeatherSceneLiveActivityController` 跟着设置开始 / 结束。
    func setSceneLiveActivityEnabled(_ enabled: Bool) {
        guard enabled != settings.sceneLiveActivityEnabled else { return }
        settings.sceneLiveActivityEnabled = enabled
        saveSettings()
        log.info(.weather, "scene live activity setting: \(enabled)")
    }

    /// 天气提醒设置（FR-WX-08）。只写设置；重排与后台刷新由 `WeatherReminderScheduler.updateSettings(_:)` 负责（设置页调用它）。
    func setReminderSettings(_ reminders: WeatherReminderSettings) {
        guard reminders != settings.reminders else { return }
        settings.reminders = reminders
        saveSettings()
        let enabled = WeatherReminderKind.allCases.filter { reminders.isEnabled($0) }.map(\.rawValue)
        log.info(.weather, "reminder settings: [\(enabled.joined(separator: ","))] limit \(reminders.dailyLimit)")
    }

    // MARK: 请求

    /// 取当前位置的天气：缓存是同一位置且新鲜（当前天气 30 分钟内）时直接用；`force` 时总是请求。
    /// 同时只有一个请求：每次调用排在前一次之后，等它结束再按新鲜度判断（一般就不用再请求了）。
    /// 强制刷新失败而缓存仍新鲜时照用缓存；否则失败进 `.unavailable`。
    /// `locating == false`（后台刷新天气提醒）时不定位：“使用当前位置”改用最近一次前台定位的坐标，没有就不取、状态不变。
    func refresh(force: Bool = false, locating: Bool = true) async {
        await enqueueRefresh(force: force, userInitiated: false, locating: locating)
    }

    /// `userInitiated`：用户点了“使用当前位置”（可以弹授权框，失败就退回手选城市）。
    private func enqueueRefresh(force: Bool, userInitiated: Bool, locating: Bool = true) async {
        guard allowsRequests else { return }
        // 串成链而不是循环等待：等一个已结束的任务不会让出主线程，循环等会把主线程占死。
        let previous = refreshTask
        let task = Task {
            await previous?.value
            await performRefresh(force: force, userInitiated: userInitiated, locating: locating)
        }
        refreshTask = task
        await task.value
        if refreshTask == task { refreshTask = nil }
    }

    /// 逐分钟降水（降水提醒用，现取、不缓存，每次调用计一次请求）。
    /// 没有位置或该地区没有逐分钟数据时为 nil；请求失败时抛出（同时记 `lastErrorCode`）。
    /// `locating == false` 时不定位（同 ``refresh(force:locating:)``），天气提醒排程用。
    func minuteForecast(locating: Bool = true) async throws(WeatherProviderError) -> [WeatherMinuteForecast]? {
        guard allowsRequests else { return nil }
        guard case let .resolved(coordinate, _) = await resolveTarget(requestingAuthorization: false, locating: locating) else {
            return nil
        }
        recordRequest()
        do {
            let minutes = try await provider.minuteForecast(for: coordinate)
            log.info(.weather, "minutes ok: \(minutes.map { String($0.count) } ?? "none")")
            return minutes
        } catch {
            lastErrorCode = error.logCode
            log.error(.weather, "minutes failed: \(error.logCode)")
            throw error
        }
    }

    /// 取一次来源标识并缓存在内存（换数据来源时清掉）；取不到时 `attribution` 仍为 nil。不计入请求次数。
    func loadAttribution() async {
        guard allowsRequests, attribution == nil else { return }
        if let running = attributionTask {
            await running.value
            return
        }
        let source = provider
        let task = Task {
            do throws(WeatherProviderError) {
                let info = try await source.attribution()
                if provider === source { attribution = info }
            } catch {
                log.error(.weather, "attribution failed: \(error.logCode)")
            }
        }
        attributionTask = task
        await task.value
        if attributionTask == task { attributionTask = nil }
    }

    /// 换数据来源（调试开关“使用模拟天气”）：清掉缓存的快照与来源标识，进行中的请求结果作废；之后调 ``refresh(force:)``。
    func replaceProvider(_ newProvider: any WeatherProviding) {
        guard newProvider !== provider else { return }
        provider = newProvider
        revision += 1
        attribution = nil
        lastErrorCode = nil
        cachedSnapshot = nil
        if store.exists(forKey: .weatherSnapshot) {
            do {
                try store.remove(forKey: .weatherSnapshot)
            } catch {
                log.error(.weather, "snapshot remove failed: \(AppLog.code(of: error))")
            }
        }
        state = restoredState()
    }

    // MARK: 内部

    private func performRefresh(force: Bool, userInitiated: Bool, locating: Bool = true) async {
        let startRevision = revision
        // 不定位（后台）且还没有前台定位过的坐标：不取、状态不变（回到前台时再定位）。
        if !locating, settings.location == .currentLocation, lastLocatedCoordinate == nil { return }
        // 使用当前位置：上次定位取到的天气还新鲜时直接用，不再定位（真正要取天气时才定位）；用户点“使用当前位置”时总是定位。
        if !force, !userInitiated, settings.location == .currentLocation,
           let key = currentLocationKey, let cached = freshCache(for: key) {
            if state != .available(cached) { state = .available(cached) }
            return
        }
        let resolution = await resolveTarget(requestingAuthorization: userInitiated, locating: locating)
        guard revision == startRevision else { return }
        let target: (coordinate: WeatherCoordinate, key: String)
        switch resolution {
        case let .resolved(coordinate, key):
            target = (coordinate, key)
        case .noLocation:
            markNoLocation()
            return
        case let .locationFailed(failure):
            // 用户刚点了“使用当前位置”，或权限被收回：退回手选城市并提示，接着取那里的天气。
            // 自动刷新时的偶发失败（还没决定过权限、定位失败或超时）不改设置：上次定位的天气还新鲜就照用，否则这次没有天气。
            guard userInitiated || failure.isPermissionProblem else {
                if let key = currentLocationKey, let cached = freshCache(for: key) {
                    state = .available(cached)
                } else {
                    markNoLocation()
                }
                return
            }
            fallBackFromCurrentLocation(after: failure)
            await performRefresh(force: false, userInitiated: false)
            return
        }
        if settings.location == .currentLocation { currentLocationKey = target.key }
        if !force, let cached = freshCache(for: target.key) {
            if state != .available(cached) { state = .available(cached) }
            return
        }
        if snapshot?.locationKey != target.key { state = .loading }
        isRefreshing = true
        defer { isRefreshing = false }
        recordRequest()
        do {
            var fetched = try await provider.snapshot(for: target.coordinate, locationKey: target.key)
            // 期间改了位置或换了数据来源：结果作废（新的刷新会再取）。
            guard revision == startRevision else { return }
            fetched.locationKey = target.key
            fetched.fetchedAt = now()
            cachedSnapshot = fetched
            persist(fetched)
            lastErrorCode = nil
            state = .available(fetched)
            log.info(.weather, "refresh ok: \(fetched.current.category.rawValue) \(fetched.current.temperatureBand.rawValue)")
        } catch {
            guard revision == startRevision else { return }
            lastErrorCode = error.logCode
            log.error(.weather, "refresh failed: \(error.logCode)")
            if let cached = freshCache(for: target.key) {
                state = .available(cached)
            } else {
                state = .unavailable(error.unavailableReason)
            }
        }
    }

    private enum TargetResolution {
        /// 坐标与缓存键。
        case resolved(WeatherCoordinate, String)
        /// 没有位置（未设置、坐标无效，或“使用当前位置”但没有坐标来源）。
        case noLocation
        /// “使用当前位置”取不到坐标。
        case locationFailed(WeatherLocationFailure)
    }

    /// 当前设置对应的坐标与缓存键。`requestingAuthorization` 见 ``WeatherCoordinateSource/currentCoordinate(requestingAuthorization:)``。
    /// `locating == false` 时“使用当前位置”不定位，用最近一次前台定位的坐标（没有为 `.noLocation`）。
    private func resolveTarget(requestingAuthorization: Bool, locating: Bool = true) async -> TargetResolution {
        let coordinate: WeatherCoordinate
        switch settings.location {
        case .none:
            return .noLocation
        case let .manual(location):
            coordinate = location.coordinate
        case .currentLocation:
            if !locating {
                guard let lastLocatedCoordinate else { return .noLocation }
                coordinate = lastLocatedCoordinate
            } else {
                guard let coordinateSource else {
                    return requestingAuthorization ? .locationFailed(.failed(code: "noSource")) : .noLocation
                }
                switch await coordinateSource.currentCoordinate(requestingAuthorization: requestingAuthorization) {
                case let .located(located):
                    coordinate = located
                    rememberLocatedCoordinate(located)
                case let .failed(failure):
                    return .locationFailed(failure)
                }
            }
        }
        guard let key = WeatherCachePolicy.locationKey(latitude: coordinate.latitude, longitude: coordinate.longitude) else {
            return settings.location == .currentLocation ? .locationFailed(.failed(code: "invalidCoordinate")) : .noLocation
        }
        return .resolved(coordinate, key)
    }

    /// 记下前台定位得到的坐标（只在“使用当前位置”时；排除备份）。
    private func rememberLocatedCoordinate(_ coordinate: WeatherCoordinate) {
        guard settings.location == .currentLocation, coordinate != lastLocatedCoordinate else { return }
        lastLocatedCoordinate = coordinate
        do {
            try store.save(coordinate, forKey: .weatherLastLocatedCoordinate, excludedFromBackup: true)
        } catch {
            log.error(.weather, "located coordinate save failed: \(AppLog.code(of: error))")
        }
    }

    private func clearLastLocatedCoordinate() {
        lastLocatedCoordinate = nil
        guard store.exists(forKey: .weatherLastLocatedCoordinate) else { return }
        do {
            try store.remove(forKey: .weatherLastLocatedCoordinate)
        } catch {
            log.error(.weather, "located coordinate remove failed: \(AppLog.code(of: error))")
        }
    }

    private func markNoLocation() {
        if state != .unavailable(.noLocation) { log.info(.weather, "unavailable: noLocation") }
        state = .unavailable(.noLocation)
    }

    /// “使用当前位置”失败：改回上一次手选的城市（没有为未设置）并给出一次性提示。
    private func fallBackFromCurrentLocation(after failure: WeatherLocationFailure) {
        let manual = settings.lastManualLocation
        setLocation(manual.map(WeatherLocationSetting.manual) ?? .none)
        locationNotice = WeatherLocationNotice(
            reason: failure.isPermissionProblem ? .permissionDenied : .locationFailed,
            fellBackToManual: manual != nil
        )
        log.info(.weather, "current location fallback: \(failure.logCode) -> \(settings.location.logName)")
    }

    /// 不请求时能给出的状态：没有位置为 noLocation；缓存是这个位置的且新鲜为 available；否则 idle（等 refresh）。
    private func restoredState() -> WeatherState {
        switch settings.location {
        case .none:
            return .unavailable(.noLocation)
        case let .manual(location):
            guard let key = location.cacheKey else { return .unavailable(.noLocation) }
            return freshCache(for: key).map(WeatherState.available) ?? .idle
        case .currentLocation:
            return .idle
        }
    }

    private func freshCache(for key: String) -> WeatherSnapshot? {
        guard let cachedSnapshot, cachedSnapshot.locationKey == key,
              policy.isFresh(kind: .current, fetchedAt: cachedSnapshot.fetchedAt, now: now())
        else { return nil }
        return cachedSnapshot
    }

    private func recordRequest() {
        requestUsage = requestUsage.recording(at: now(), calendar: calendar)
        do {
            try store.save(requestUsage, forKey: .weatherRequestUsage, excludedFromBackup: true)
        } catch {
            log.error(.weather, "usage save failed: \(AppLog.code(of: error))")
        }
    }

    private func persist(_ snapshot: WeatherSnapshot) {
        do {
            try store.save(snapshot, forKey: .weatherSnapshot, excludedFromBackup: true)
        } catch {
            log.error(.weather, "snapshot save failed: \(AppLog.code(of: error))")
        }
    }

    private func saveSettings() {
        do {
            try store.save(settings, forKey: .weatherSettings)
        } catch {
            log.error(.weather, "settings save failed: \(AppLog.code(of: error))")
        }
        onSettingsChange?()
    }
}
