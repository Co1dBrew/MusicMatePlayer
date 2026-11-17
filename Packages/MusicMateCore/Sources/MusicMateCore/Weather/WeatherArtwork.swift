import Foundation

/// 天气插图名（9A.2）：`weather-<情境>-<day|night>`，通用图 `weather-unavailable`。
///
/// 代码只按名字取图：App 按 ``candidateImageNames(category:isDaylight:)`` 的顺序找第一张存在的图，
/// 设计稿到了把同名图片放进 `Assets.xcassets/Weather/` 即可替换。
public enum WeatherArtwork {
    /// 取不到天气时的通用图。
    public static let unavailableImageName = "weather-unavailable"

    /// 某个情境的白天 / 夜间版图名，如 `weather-partly-cloudy-night`。
    public static func imageName(category: WeatherCategory, isDaylight: Bool) -> String {
        "weather-\(category.assetKey)-\(isDaylight ? "day" : "night")"
    }

    /// 按顺序尝试的图名：白天只有白天版；夜间先夜间版、缺少时用白天版；没有天气（`category` 为 nil）时为通用图。
    public static func candidateImageNames(category: WeatherCategory?, isDaylight: Bool) -> [String] {
        guard let category else { return [unavailableImageName] }
        let day = imageName(category: category, isDaylight: true)
        return isDaylight ? [day] : [imageName(category: category, isDaylight: false), day]
    }
}
