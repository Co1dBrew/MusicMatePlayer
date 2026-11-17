import CoreGraphics
import MusicMateCore
import SwiftUI

/// 天气背景效果（PRD FR-WX-09）：叠在主题背景层上的一层轻量效果——静态色调 + 可选的粒子（雨丝、雪花、雾带）。
/// 选哪种效果是纯函数 ``select(enabled:category:isDaylight:reduceMotion:lowPowerMode:)``；
/// `.themeRoot(_:weather:)` 算好后放进 `@Environment(\.weatherBackgroundEffect)`，`ThemedBackgroundView` 读取并绘制
/// （`WeatherBackgroundLayer`）。只是渲染层：不读写播放状态，也不触发任何播放命令。
nonisolated struct WeatherBackgroundEffect: Equatable, Sendable {
    /// 效果种类。
    nonisolated enum Kind: Equatable, Sendable {
        /// 小雨：稀疏的斜雨丝。
        case lightRain
        /// 大雨 / 雷暴：更密、更长的斜雨丝。
        case heavyRain
        /// 雪 / 雨夹雪：缓慢飘落的雪花。
        case snow
        /// 雾霾：缓慢横向漂移的雾带。
        case fog
        /// 多云（白天）：整体灰调。
        case overcast
        /// 晴 / 少云（白天）：角落的暖色光晕。
        case sunGlow
        /// 夜里没有降水、雾时：只整体轻微压暗。
        case nightDim

        /// 这种效果有没有粒子（减弱动态效果、低电量模式时不画）。
        var hasParticles: Bool {
            switch self {
            case .lightRain, .heavyRain, .snow, .fog: true
            case .overcast, .sunGlow, .nightDim: false
            }
        }
    }

    /// 静态色调的铺法。
    nonisolated enum TintShape: Equatable, Sendable {
        /// 整个背景薄薄一层。
        case wash
        /// 从右上角散开的光晕（中心最浓，向外淡出）。
        case cornerGlow
    }

    /// 静态色调。
    nonisolated struct Tint: Equatable, Sendable {
        var color: RGBAColor
        /// 设计上的最大不透明度（光晕取中心处）。实际强度还要经 `WeatherBackgroundTint.safeOpacity(for:tint:maxOpacity:)`
        /// 按当前主题的对比度把关（`WeatherBackgroundLayer` 里算）。
        var maxOpacity: Double
        var shape: TintShape
    }

    var kind: Kind
    /// 夜里（`isDaylight == false`）：色调统一换成压暗。
    var isNight: Bool
    var tint: Tint
    /// 是否画粒子：有粒子的种类，且没开减弱动态效果、不在低电量模式。为 false 时只留静态色调，什么都不动。
    var drawsParticles: Bool

    // MARK: 选择

    /// 选择效果。开关关闭、没有天气数据（`category == nil`）、白天大风时返回 nil（什么都不加）。
    /// `isDaylight` 未知时按白天处理。
    static func select(
        enabled: Bool,
        category: WeatherCategory?,
        isDaylight: Bool?,
        reduceMotion: Bool,
        lowPowerMode: Bool
    ) -> WeatherBackgroundEffect? {
        guard enabled, let category else { return nil }
        let isNight = isDaylight == false
        let kind: Kind
        switch category {
        case .lightRain: kind = .lightRain
        case .heavyRain, .thunderstorm: kind = .heavyRain
        case .snow, .sleet: kind = .snow
        case .fog: kind = .fog
        case .cloudy: kind = isNight ? .nightDim : .overcast
        case .clear, .partlyCloudy: kind = isNight ? .nightDim : .sunGlow
        case .windy:
            guard isNight else { return nil }
            kind = .nightDim
        }
        return WeatherBackgroundEffect(
            kind: kind,
            isNight: isNight,
            tint: isNight ? Palette.night : Palette.dayTint(kind, category: category),
            drawsParticles: kind.hasParticles && !reduceMotion && !lowPowerMode
        )
    }

    /// 各效果的色调。不透明度都很低，且只是上限：深色 / 浅色、对比度紧的主题会被 `WeatherBackgroundTint` 再压低。
    nonisolated enum Palette {
        /// 夜间压暗：接近黑的深蓝。
        static let night = Tint(color: rgb(0x0B, 0x10, 0x26), maxOpacity: 0.16, shape: .wash)

        static func dayTint(_ kind: Kind, category: WeatherCategory) -> Tint {
            switch kind {
            case .lightRain: Tint(color: rgb(0x4A, 0x5A, 0x70), maxOpacity: 0.08, shape: .wash)
            case .heavyRain: Tint(color: rgb(0x34, 0x40, 0x52), maxOpacity: 0.12, shape: .wash)
            case .snow: Tint(color: rgb(0xC9, 0xD6, 0xE3), maxOpacity: 0.10, shape: .wash)
            case .fog: Tint(color: rgb(0xB4, 0xBC, 0xC6), maxOpacity: 0.14, shape: .wash)
            case .overcast: Tint(color: rgb(0x7A, 0x82, 0x8C), maxOpacity: 0.12, shape: .wash)
            // 少云比晴淡一些。
            case .sunGlow: Tint(color: rgb(0xFF, 0xB2, 0x47), maxOpacity: category == .clear ? 0.24 : 0.16, shape: .cornerGlow)
            case .nightDim: night
            }
        }

        private static func rgb(_ red: Int, _ green: Int, _ blue: Int) -> RGBAColor {
            RGBAColor(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
        }
    }

    // MARK: 粒子预算

    /// 粒子数量：按面积缩放，并有上限（大屏、多栏时不会越画越多），避免耗电。没有粒子的种类、零尺寸为 0。
    static func particleCount(for kind: Kind, in size: CGSize) -> Int {
        let area = Double(max(0, size.width) * max(0, size.height))
        guard area > 0 else { return 0 }
        let areaPerParticle: Double
        let cap: Int
        switch kind {
        case .lightRain: (areaPerParticle, cap) = (9000, 60)
        case .heavyRain: (areaPerParticle, cap) = (3600, 140)
        case .snow: (areaPerParticle, cap) = (7000, 80)
        case .fog: return 4
        case .overcast, .sunGlow, .nightDim: return 0
        }
        return min(cap, Int(area / areaPerParticle))
    }

    /// 粒子刷新的最小间隔：约 30 fps；雾带移动很慢，15 fps 就够。
    var particleFrameInterval: TimeInterval { kind == .fog ? 1.0 / 15 : 1.0 / 30 }
}

private nonisolated struct WeatherBackgroundEffectKey: EnvironmentKey {
    static let defaultValue: WeatherBackgroundEffect? = nil
}

extension EnvironmentValues {
    /// 当前的天气背景效果（`.themeRoot(_:weather:)` 注入；默认 nil，预览、单测与开关关闭时什么都不加）。
    nonisolated var weatherBackgroundEffect: WeatherBackgroundEffect? {
        get { self[WeatherBackgroundEffectKey.self] }
        set { self[WeatherBackgroundEffectKey.self] = newValue }
    }
}
