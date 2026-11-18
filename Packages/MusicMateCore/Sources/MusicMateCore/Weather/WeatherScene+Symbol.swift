extension WeatherScene {
    /// 情境图标（SF Symbol 名）：App 的“天气与音乐”页情境入口、收听记录，以及锁屏小组件（FR-WX-13）共用。
    /// Core 不依赖界面框架，只给名字，由界面层 `Image(systemName:)` 显示。
    public var symbolName: String {
        switch self {
        case .rainy: "cloud.rain"
        case .snowy: "snowflake"
        case .sunny: "sun.max"
        case .overcast: "cloud"
        case .foggy: "cloud.fog"
        case .windy: "wind"
        case .muggyNight: "moon.haze"
        case .cold: "thermometer.snowflake"
        case .earlyMorning: "sunrise"
        case .sunset: "sunset"
        case .night: "moon.stars"
        }
    }
}
