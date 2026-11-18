import Foundation

/// 温度文字：按系统设置的温度单位（摄氏 / 华氏）换算、取整，不带单位字母，如“14°”。
/// App 的天气卡片、“天气与音乐”页与小组件（``WeatherWidgetContent``）共用，单位与取整规则一致。
public enum WeatherTemperatureText {
    public static func string(celsius: Double, locale: Locale = .autoupdatingCurrent) -> String {
        let formatter = MeasurementFormatter()
        formatter.locale = locale
        formatter.unitStyle = .short
        formatter.unitOptions = .temperatureWithoutUnit
        formatter.numberFormatter.maximumFractionDigits = 0
        formatter.numberFormatter.roundingMode = .halfUp
        // 取整后为 0 的负数（如 -0.3）写“0°”，不写“-0°”。
        let value = celsius.rounded() == 0 ? 0 : celsius
        return formatter.string(from: Measurement(value: value, unit: UnitTemperature.celsius))
    }
}
