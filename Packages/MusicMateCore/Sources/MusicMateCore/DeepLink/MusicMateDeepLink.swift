import Foundation

/// App 的深链（URL scheme ``scheme``，App 在 Info.plist 的 `CFBundleURLTypes` 里注册）。小组件点按、
/// 控制中心按钮（`OpenURLIntent`）用它打开 App，并说明要做什么。
///
/// | 深链 | URL |
/// | --- | --- |
/// | `.playScene(.rainy)` | `musicmate://weather/play?scene=rainy`（值为 ``WeatherScene`` 的 rawValue） |
/// | `.playScene(nil)`（当前情境） | `musicmate://weather/play` |
/// | `.weatherLegal` | `musicmate://weather/legal` |
/// | `.weatherHome` | `musicmate://weather` |
///
/// 解析（``init(url:)``）：scheme、host 不分大小写；路径末尾的 `/` 与其余查询参数忽略；`scene` 缺失或为空是当前情境。
/// scheme 不是 `musicmate`、host 或路径不认识、`scene` 的值不认识（如更新版本才有的情境）时为 nil：
/// App 只是被打开、什么也不做，不猜一个情境开播。
public enum MusicMateDeepLink: Hashable, Sendable {
    /// 开始该情境的连续播放；nil 为当前情境。
    case playScene(WeatherScene?)
    /// Apple 天气数据的法律说明。
    case weatherLegal
    /// 天气页（“天气与音乐”）。
    case weatherHome

    /// URL scheme。
    public static let scheme = "musicmate"
    private static let weatherHost = "weather"
    private static let sceneQueryName = "scene"

    public var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = Self.weatherHost
        switch self {
        case let .playScene(scene):
            components.path = "/play"
            if let scene {
                components.queryItems = [URLQueryItem(name: Self.sceneQueryName, value: scene.rawValue)]
            }
        case .weatherLegal:
            components.path = "/legal"
        case .weatherHome:
            break
        }
        // 各部分都是固定的 ASCII、路径以 / 开头；拼不出来只可能是这里写错了。
        guard let url = components.url else { preconditionFailure("MusicMateDeepLink: 拼不出 URL") }
        return url
    }

    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.host?.lowercased() == Self.weatherHost
        else { return nil }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        switch path {
        case "":
            self = .weatherHome
        case "/legal":
            self = .weatherLegal
        case "/play":
            let value = components.queryItems?.first(where: { $0.name == Self.sceneQueryName })?.value ?? ""
            if value.isEmpty {
                self = .playScene(nil)
            } else if let scene = WeatherScene(rawValue: value) {
                self = .playScene(scene)
            } else {
                return nil
            }
        default:
            return nil
        }
    }
}
