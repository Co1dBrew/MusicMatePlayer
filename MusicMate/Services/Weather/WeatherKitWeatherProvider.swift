import CoreLocation
import Foundation
import MusicMateCore
import WeatherKit

/// 实时天气（WeatherKit `WeatherService.shared`）。需要 `com.apple.developer.weatherkit` 能力（`MusicMate.entitlements`）。
///
/// 当前、逐小时、逐日在同一次 `weather(for:including:)` 里取（算一次调用）；逐分钟降水单独取。
/// WeatherKit 的类型在这里转成 Core 类型；转换与错误归类都是 `nonisolated static`，可单测。
final class WeatherKitWeatherProvider: WeatherProviding {
    /// 逐小时预报保留的时长：当前整点起 48 小时。
    nonisolated static let hourlyWindow: TimeInterval = 48 * 60 * 60
    /// 逐日预报最多保留的天数。
    nonisolated static let maximumDays = 10

    private let service: WeatherService

    init(service: WeatherService = .shared) {
        self.service = service
    }

    func snapshot(for coordinate: WeatherCoordinate, locationKey: String) async throws(WeatherProviderError) -> WeatherSnapshot {
        let now = Date()
        let hourStart = Calendar.current.dateInterval(of: .hour, for: now)?.start ?? now
        let hourEnd = hourStart.addingTimeInterval(Self.hourlyWindow)
        // 从今天 0 点取起（仍是一次请求）：已过去的几个小时只给每日推荐归纳当天天气（FR-WX-05）。
        let dayStart = Calendar.current.startOfDay(for: now)
        do {
            let (current, hourly, daily) = try await service.weather(
                for: Self.location(coordinate),
                including: .current, .hourly(startDate: min(dayStart, hourStart), endDate: hourEnd), .daily
            )
            let hours = Self.partition(hourly.forecast, date: \.date, dayStart: dayStart, hourStart: hourStart, hourEnd: hourEnd)
            return WeatherSnapshot(
                locationKey: locationKey,
                fetchedAt: Date(),
                current: Self.current(current),
                hourly: hours.upcoming.map(Self.hour),
                daily: daily.forecast.prefix(Self.maximumDays).map(Self.day),
                pastHourly: hours.past.map(Self.hour)
            )
        } catch {
            throw Self.classify(error)
        }
    }

    func minuteForecast(for coordinate: WeatherCoordinate) async throws(WeatherProviderError) -> [WeatherMinuteForecast]? {
        do {
            let minutes = try await service.weather(for: Self.location(coordinate), including: .minute)
            return minutes.map { $0.forecast.map(Self.minute) }
        } catch {
            throw Self.classify(error)
        }
    }

    func attribution() async throws(WeatherProviderError) -> WeatherAttributionInfo {
        do {
            let attribution = try await service.attribution
            return WeatherAttributionInfo(
                serviceName: attribution.serviceName,
                legalPageURL: attribution.legalPageURL,
                combinedMarkLightURL: attribution.combinedMarkLightURL,
                combinedMarkDarkURL: attribution.combinedMarkDarkURL
            )
        } catch {
            throw Self.classify(error)
        }
    }

    // MARK: 转换

    /// 把一次取得的逐小时数据分成“今天已过去的”（`dayStart` ≤ 时间 < `hourStart`）与“从当前整点起的”
    /// （`hourStart` ≤ 时间 < `hourEnd`），其余丢掉；保持原来的先后顺序。
    nonisolated static func partition<Item>(
        _ items: [Item], date: (Item) -> Date, dayStart: Date, hourStart: Date, hourEnd: Date
    ) -> (past: [Item], upcoming: [Item]) {
        (
            items.filter { date($0) >= dayStart && date($0) < hourStart },
            items.filter { date($0) >= hourStart && date($0) < hourEnd }
        )
    }

    nonisolated static func location(_ coordinate: WeatherCoordinate) -> CLLocation {
        CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }

    nonisolated static func current(_ weather: CurrentWeather) -> WeatherCurrent {
        WeatherCurrent(
            date: weather.date,
            condition: conditionCode(weather.condition),
            isDaylight: weather.isDaylight,
            temperature: celsius(weather.temperature),
            apparentTemperature: celsius(weather.apparentTemperature)
        )
    }

    nonisolated static func hour(_ weather: HourWeather) -> WeatherHourlyForecast {
        WeatherHourlyForecast(
            date: weather.date,
            condition: conditionCode(weather.condition),
            isDaylight: weather.isDaylight,
            temperature: celsius(weather.temperature),
            apparentTemperature: celsius(weather.apparentTemperature),
            precipitationChance: weather.precipitationChance,
            precipitationAmount: millimeters(weather.precipitationAmount)
        )
    }

    nonisolated static func day(_ weather: DayWeather) -> WeatherDailyForecast {
        WeatherDailyForecast(
            date: weather.date,
            condition: conditionCode(weather.condition),
            highTemperature: celsius(weather.highTemperature),
            lowTemperature: celsius(weather.lowTemperature),
            sunrise: weather.sun.sunrise,
            sunset: weather.sun.sunset,
            precipitationChance: weather.precipitationChance,
            snowfallAmount: millimeters(weather.precipitationAmountByType.snowfallAmount.amount)
        )
    }

    nonisolated static func minute(_ weather: MinuteWeather) -> WeatherMinuteForecast {
        WeatherMinuteForecast(
            date: weather.date,
            precipitationIntensity: millimetersPerHour(weather.precipitationIntensity),
            precipitationChance: weather.precipitationChance
        )
    }

    /// WeatherKit 天气状况 → Core 状况码（case 名相同）；SDK 新增的状况为 `.unknown`。
    nonisolated static func conditionCode(_ condition: WeatherCondition) -> WeatherConditionCode {
        switch condition {
        case .blizzard: .blizzard
        case .blowingDust: .blowingDust
        case .blowingSnow: .blowingSnow
        case .breezy: .breezy
        case .clear: .clear
        case .cloudy: .cloudy
        case .drizzle: .drizzle
        case .flurries: .flurries
        case .foggy: .foggy
        case .freezingDrizzle: .freezingDrizzle
        case .freezingRain: .freezingRain
        case .frigid: .frigid
        case .hail: .hail
        case .haze: .haze
        case .heavyRain: .heavyRain
        case .heavySnow: .heavySnow
        case .hot: .hot
        case .hurricane: .hurricane
        case .isolatedThunderstorms: .isolatedThunderstorms
        case .mostlyClear: .mostlyClear
        case .mostlyCloudy: .mostlyCloudy
        case .partlyCloudy: .partlyCloudy
        case .rain: .rain
        case .scatteredThunderstorms: .scatteredThunderstorms
        case .sleet: .sleet
        case .smoky: .smoky
        case .snow: .snow
        case .strongStorms: .strongStorms
        case .sunFlurries: .sunFlurries
        case .sunShowers: .sunShowers
        case .thunderstorms: .thunderstorms
        case .tropicalStorm: .tropicalStorm
        case .windy: .windy
        case .wintryMix: .wintryMix
        @unknown default: .unknown
        }
    }

    nonisolated static func celsius(_ value: Measurement<UnitTemperature>) -> Double {
        value.converted(to: .celsius).value
    }

    nonisolated static func millimeters(_ value: Measurement<UnitLength>) -> Double {
        value.converted(to: .millimeters).value
    }

    /// 降水强度：WeatherKit 用速度单位表示，换成毫米 / 小时（1 m/s = 3 600 000 mm/h）。
    nonisolated static func millimetersPerHour(_ value: Measurement<UnitSpeed>) -> Double {
        value.converted(to: .metersPerSecond).value * 3_600_000
    }

    // MARK: 错误

    /// 把 WeatherKit / 网络错误归成三类：离线、授权或配额、其他请求失败（带错误码）。
    nonisolated static func classify(_ error: any Error) -> WeatherProviderError {
        if let weatherError = error as? WeatherError {
            switch weatherError {
            case .permissionDenied: return .notAuthorized
            case .unknown: return .requestFailed(code: "WeatherError.unknown")
            @unknown default: return .requestFailed(code: AppLog.code(of: error))
            }
        }
        if let urlError = error as? URLError, offlineCodes.contains(urlError.code) {
            return .offline
        }
        // 缺少 WeatherKit 能力或令牌无效时，抛出的是守护进程的认证错误（WeatherDaemon.WDSJWTAuthenticatorServiceListener.Errors）。
        if (error as NSError).domain.contains("JWTAuthenticator") {
            return .notAuthorized
        }
        return .requestFailed(code: AppLog.code(of: error))
    }

    nonisolated private static let offlineCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff,
        .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
    ]
}
