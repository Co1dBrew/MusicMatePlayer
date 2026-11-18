import Foundation
import MusicMateCore

/// 手选的城市（设置 > 天气与通知 > 位置）。城市名只用于界面显示，不写日志。
nonisolated struct WeatherLocation: Codable, Sendable, Hashable {
    var displayName: String
    var latitude: Double
    var longitude: Double

    var coordinate: WeatherCoordinate { WeatherCoordinate(latitude: latitude, longitude: longitude) }

    /// 缓存键（`WeatherCachePolicy.locationKey`）；坐标无效时为 nil。
    var cacheKey: String? { WeatherCachePolicy.locationKey(latitude: latitude, longitude: longitude) }
}

/// 取天气用的位置。
nonisolated enum WeatherLocationSetting: Codable, Sendable, Hashable {
    /// 未设置：天气不可用（`WeatherUnavailableReason.noLocation`）。
    case none
    /// 手选城市（不需要定位权限）。
    case manual(WeatherLocation)
    /// 使用当前位置：每次取天气时经 ``WeatherCoordinateSource`` 定位一次；没有坐标来源或取不到坐标时按“没有位置”处理。
    case currentLocation

    /// 写日志用：只有种类，不含城市名与坐标。
    var logName: String {
        switch self {
        case .none: "none"
        case .manual: "manual"
        case .currentLocation: "currentLocation"
        }
    }

    /// 手选的城市；不是手选时为 nil。
    var manualLocation: WeatherLocation? {
        if case let .manual(location) = self { location } else { nil }
    }
}

/// 天气设置（`StoreKey.weatherSettings`，随备份）。
///
/// 解码时缺少的字段用默认值，认不出的位置按未设置处理，不会让整份设置解码失败（以后加字段照此写）。
nonisolated struct WeatherSettings: Codable, Sendable, Hashable {
    var location: WeatherLocationSetting
    /// 推荐（猜你喜欢、每日推荐）是否参考天气。默认开启。
    var recommendationUsesWeather: Bool
    /// 上一次手选的城市：“使用当前位置”没有权限或定位失败时退回这里；没有手选过为 nil。
    /// 旧数据没有这个字段时取 `location` 里的手选城市。
    var lastManualLocation: WeatherLocation?
    /// 天气提醒（FR-WX-08）：四类开关（默认全关）、早晨时间、每天上限、免打扰。设置页改用
    /// `WeatherReminderScheduler.updateSettings(_:)`（写入后一并重排、预约 / 取消后台刷新）。
    var reminders: WeatherReminderSettings
    /// 情境播放时显示实时活动（FR-WX-15，`WeatherSceneLiveActivityController`）：锁屏与灵动岛显示情境名、温度与正在播放的歌。
    /// 默认关闭。只存本机：不在 iCloud 同步的字段表（`SettingsSyncFields`）里。
    var sceneLiveActivityEnabled: Bool

    init(
        location: WeatherLocationSetting = .none,
        recommendationUsesWeather: Bool = true,
        lastManualLocation: WeatherLocation? = nil,
        reminders: WeatherReminderSettings = WeatherReminderSettings(),
        sceneLiveActivityEnabled: Bool = false
    ) {
        self.location = location
        self.recommendationUsesWeather = recommendationUsesWeather
        self.lastManualLocation = lastManualLocation ?? location.manualLocation
        self.reminders = reminders
        self.sceneLiveActivityEnabled = sceneLiveActivityEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case location
        case recommendationUsesWeather
        case lastManualLocation
        case reminders
        case sceneLiveActivityEnabled
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        location = (try? container.decodeIfPresent(WeatherLocationSetting.self, forKey: .location)) ?? WeatherLocationSetting.none
        recommendationUsesWeather = (try? container.decodeIfPresent(Bool.self, forKey: .recommendationUsesWeather)) ?? true
        lastManualLocation = (try? container.decodeIfPresent(WeatherLocation.self, forKey: .lastManualLocation)) ?? location.manualLocation
        reminders = (try? container.decodeIfPresent(WeatherReminderSettings.self, forKey: .reminders)) ?? WeatherReminderSettings()
        sceneLiveActivityEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .sceneLiveActivityEnabled)) ?? false
    }
}

/// 取不到当前位置的原因（日志只记 ``logCode``）。
nonisolated enum WeatherLocationFailure: Sendable, Hashable {
    /// 还没决定过定位权限（自动刷新不弹授权框）。
    case notDetermined
    /// 拒绝了定位权限，或系统定位服务关闭。
    case denied
    /// 定位权限受限（家长控制、设备管理）。
    case restricted
    /// 定位超时。
    case timedOut
    /// 定位失败（含没有坐标来源）；`code` 只写日志。
    case failed(code: String)

    /// 权限问题（拒绝 / 受限）：自动刷新时也退回手选城市，并提示可以去系统设置里允许。
    var isPermissionProblem: Bool { self == .denied || self == .restricted }

    var logCode: String {
        switch self {
        case .notDetermined: "notDetermined"
        case .denied: "denied"
        case .restricted: "restricted"
        case .timedOut: "timedOut"
        case let .failed(code): "failed:" + code
        }
    }
}

/// “使用当前位置”取坐标的结果。
nonisolated enum WeatherCoordinateResult: Sendable, Hashable {
    case located(WeatherCoordinate)
    case failed(WeatherLocationFailure)
}

/// “使用当前位置”的坐标来源（``CurrentLocationCoordinateSource`` 接 CoreLocation：“使用 App 期间”的粗略定位，
/// 每次取天气时定位一次，不在后台持续定位）。
///
/// 赋给 ``WeatherStore/coordinateSource``；没有赋值时“使用当前位置”按没有位置处理。
@MainActor
protocol WeatherCoordinateSource: AnyObject {
    /// 定位一次，返回粗略坐标或失败原因。`requestingAuthorization` 为 true（用户点了“使用当前位置”）且还没决定过权限时
    /// 先申请；为 false（自动刷新）时不弹授权框，按 `.notDetermined` 失败。
    func currentCoordinate(requestingAuthorization: Bool) async -> WeatherCoordinateResult
    /// 本机是否已有定位权限（只读，不弹授权框）：iCloud 同步写回“使用当前位置”前判断（`SettingsSyncField.weather`）。
    var isAuthorized: Bool { get }
}

/// 本月 WeatherKit 请求次数（R15 配额，`StoreKey.weatherRequestUsage`）：按公历年月计，换月从 0 开始。
nonisolated struct WeatherRequestUsage: Codable, Sendable, Hashable {
    /// 计数所属的年月，如 "2026-11"。
    var month: String
    var count: Int

    init(month: String = "", count: Int = 0) {
        self.month = month
        self.count = count
    }

    /// `date` 所在月份的请求次数（记录不是这个月的为 0）。
    func requests(inMonthOf date: Date, calendar: Calendar) -> Int {
        month == Self.monthKey(for: date, calendar: calendar) ? count : 0
    }

    /// 在 `date` 记一次请求：换月时从 1 开始。
    func recording(at date: Date, calendar: Calendar) -> WeatherRequestUsage {
        let key = Self.monthKey(for: date, calendar: calendar)
        return WeatherRequestUsage(month: key, count: key == month ? count + 1 : 1)
    }

    /// "年-月"，月份补零；自己拼数字，不受语言与地区设置影响。
    static func monthKey(for date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month], from: date)
        let year = parts.year ?? 0
        let month = parts.month ?? 0
        return String(year) + "-" + (month < 10 ? "0" : "") + String(month)
    }
}

extension StoreKey {
    /// 天气设置（`WeatherSettings`，随备份）。
    static let weatherSettings = StoreKey(rawValue: "weatherSettings")
    /// 最近一份天气快照（`WeatherSnapshot`；写入时排除备份）。
    static let weatherSnapshot = StoreKey(rawValue: "weatherSnapshot")
    /// 本月 WeatherKit 请求次数（`WeatherRequestUsage`；写入时排除备份）。
    static let weatherRequestUsage = StoreKey(rawValue: "weatherRequestUsage")
    /// 最近一次“使用当前位置”在前台定位得到的坐标（`WeatherCoordinate`；写入时排除备份，换位置时删除）：后台刷新不定位，用它。
    static let weatherLastLocatedCoordinate = StoreKey(rawValue: "weatherLastLocatedCoordinate")
}
