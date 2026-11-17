import Foundation
import MusicMateCore

/// 取天气用的坐标（度）。只在内存里传，不写日志；缓存键用 `WeatherCachePolicy.locationKey` 取整后的值。
nonisolated struct WeatherCoordinate: Codable, Sendable, Hashable {
    var latitude: Double
    var longitude: Double
}

/// 天气数据来源（FR-WX-01）：实时为 ``WeatherKitWeatherProvider``，`#if DEBUG_PANEL` 下可换成 `MockWeatherProvider`。
///
/// 只由 ``WeatherStore`` 调用（缓存、请求计数、静默降级都在 store 里），视图不直接用。返回 Core 的天气类型。
protocol WeatherProviding: AnyObject {
    /// 一次请求取当前天气、逐小时预报（当前整点起 48 小时内）与逐日预报（今天起最多 10 天）。
    /// `locationKey` 原样写进快照；`fetchedAt` 由 store 按自己的时钟改写；`minutes` 为 nil（逐分钟降水另取）。
    func snapshot(for coordinate: WeatherCoordinate, locationKey: String) async throws(WeatherProviderError) -> WeatherSnapshot

    /// 逐分钟降水（只给降水提醒用，接下来约一小时）。该地区没有逐分钟数据时为 nil。
    func minuteForecast(for coordinate: WeatherCoordinate) async throws(WeatherProviderError) -> [WeatherMinuteForecast]?

    /// Apple 天气标识与法律说明链接。
    func attribution() async throws(WeatherProviderError) -> WeatherAttributionInfo
}

/// 取天气失败的原因（不含坐标、城市名，可直接写日志）。
nonisolated enum WeatherProviderError: Error, Sendable, Hashable {
    /// 没有网络或连不上服务器。
    case offline
    /// 授权或配额问题：缺少 WeatherKit 能力、令牌无效、超出调用额度。
    case notAuthorized
    /// 其他请求失败；`code` 为 `AppLog.code(of:)` 的错误码。
    case requestFailed(code: String)

    /// 写日志用的错误码。
    var logCode: String {
        switch self {
        case .offline: "offline"
        case .notAuthorized: "notAuthorized"
        case let .requestFailed(code): "requestFailed(\(code))"
        }
    }

    /// 对应的天气不可用原因：离线为 `.offline`，其余（含授权、配额）为 `.failed`。
    var unavailableReason: WeatherUnavailableReason {
        self == .offline ? .offline : .failed
    }
}

/// 天气数据的来源标识（WeatherKit `WeatherAttribution` 的 App 侧副本）。界面用 `WeatherAttributionView`。
nonisolated struct WeatherAttributionInfo: Sendable, Hashable {
    /// 服务名：标识图还没有或加载不出来时显示这段文字。
    var serviceName: String
    /// 法律说明页。
    var legalPageURL: URL
    /// 浅色模式用的组合标识图。
    var combinedMarkLightURL: URL?
    /// 深色模式用的组合标识图。
    var combinedMarkDarkURL: URL?

    /// 本地占位：标识还没取到（或取失败）时显示服务名文字与法律说明链接；模拟天气也用它。
    static let fallback = WeatherAttributionInfo(
        serviceName: "Apple Weather",
        legalPageURL: URL(string: "https://weatherkit.apple.com/legal-attribution.html")!,
        combinedMarkLightURL: nil,
        combinedMarkDarkURL: nil
    )
}
