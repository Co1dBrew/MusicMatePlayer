import Foundation

/// 收听时的天气（PRD FR-WX-10），附在 ``ListeningEvent/weather`` 上。
///
/// 只有情境、昼夜、温度带三项：不含坐标、城市名或任何位置字段，也不要往这里加。
/// 和收听记录一起只存在本机；清除收听日志时一起清除。
public struct ListeningWeather: Sendable, Hashable, Codable {
    /// 当时的天气情境（同时满足多个时，调用方传主要情境）。
    public var scene: WeatherScene
    /// 当时是否白天。
    public var isDaylight: Bool
    /// 当时（体感）温度所在的温度带。
    public var temperatureBand: TemperatureBand

    public init(scene: WeatherScene, isDaylight: Bool, temperatureBand: TemperatureBand) {
        self.scene = scene
        self.isDaylight = isDaylight
        self.temperatureBand = temperatureBand
    }
}

/// 收听记录的天气汇总（纯函数）。
public enum ListeningWeatherSummary {
    /// 一组记录（如“查看记录”里的一天）的主要天气：带天气的记录里出现次数最多的情境；
    /// 次数并列时取其中最新一条记录（`startAt` 最晚）的情境，再并列按 ``WeatherScene`` 的声明顺序。
    /// 结果与记录的先后顺序无关。没有带天气的记录时为 `nil`（未知，不显示天气图标）。
    public static func primaryScene(of events: some Sequence<ListeningEvent>) -> WeatherScene? {
        var counts: [WeatherScene: Int] = [:]
        var latest: [WeatherScene: Date] = [:]
        for event in events {
            guard let scene = event.weather?.scene else { continue }
            counts[scene, default: 0] += 1
            if latest[scene].map({ event.startAt > $0 }) ?? true { latest[scene] = event.startAt }
        }
        var best: (scene: WeatherScene, count: Int, latest: Date)?
        for scene in WeatherScene.allCases {
            guard let count = counts[scene], let date = latest[scene] else { continue }
            // 只有严格更多（或同样多但更晚）才替换：完全并列时保留声明顺序靠前的情境。
            if let current = best, (count, date) <= (current.count, current.latest) { continue }
            best = (scene, count, date)
        }
        return best?.scene
    }
}
