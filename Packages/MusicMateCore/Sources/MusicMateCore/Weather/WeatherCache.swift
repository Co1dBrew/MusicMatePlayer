import Foundation

/// 天气缓存的键与新鲜度（FR-WX-01）：当前天气 30 分钟、逐小时预报 1 小时、逐日预报 3 小时。
/// 逐分钟降水不在这里：只在排降水提醒时现取。
public struct WeatherCachePolicy: Sendable, Hashable {
    /// 缓存的数据种类。
    public enum Kind: String, Codable, Sendable, Hashable, CaseIterable {
        case current
        case hourly
        case daily
    }

    /// 当前天气的有效期（秒）。
    public var currentMaxAge: TimeInterval = 30 * 60
    /// 逐小时预报的有效期（秒）。
    public var hourlyMaxAge: TimeInterval = 60 * 60
    /// 逐日预报的有效期（秒）。
    public var dailyMaxAge: TimeInterval = 3 * 60 * 60

    public init() {}

    /// 产品默认值。
    public static let standard = WeatherCachePolicy()

    /// `kind` 的有效期（秒）。
    public func maxAge(for kind: Kind) -> TimeInterval {
        switch kind {
        case .current: currentMaxAge
        case .hourly: hourlyMaxAge
        case .daily: dailyMaxAge
        }
    }

    /// 取得后还不到有效期（0 ≤ now − fetchedAt < 有效期）为新鲜，正好到期算过期。
    /// `fetchedAt` 晚于 `now`（系统时间被往回调过）也算过期，免得一直用旧数据。
    public func isFresh(kind: Kind, fetchedAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(fetchedAt)
        return age >= 0 && age < maxAge(for: kind)
    }

    /// 缓存键：纬度、经度各四舍五入到两位小数（0.01° 约 1.1 公里），拼成 `"纬度,经度"`，如 `"31.23,121.47"`。
    ///
    /// 自己拼数字，不经 `NumberFormatter` / `String(format:)`，不受语言与地区设置影响（小数点总是 "."）；
    /// 取整后为 0 的负数写成 "0.00"。坐标不是有限值或超出范围（纬度 -90...90、经度 -180...180）时为 nil，
    /// 例如 CoreLocation 的无效坐标 (-180, -180)。键里不含原始坐标，日志里也不要记它。
    public static func locationKey(latitude: Double, longitude: Double) -> String? {
        guard latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude), (-180...180).contains(longitude)
        else { return nil }
        return hundredths(latitude) + "," + hundredths(longitude)
    }

    private static func hundredths(_ degrees: Double) -> String {
        let scaled = Int((degrees * 100).rounded())
        let magnitude = abs(scaled)
        let fraction = magnitude % 100
        return (scaled < 0 ? "-" : "") + String(magnitude / 100) + "." + (fraction < 10 ? "0" : "") + String(fraction)
    }
}
