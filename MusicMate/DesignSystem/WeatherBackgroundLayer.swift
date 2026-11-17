import MusicMateCore
import SwiftUI

/// 天气背景效果的绘制（FR-WX-09）：`ThemedBackgroundView` 在背景图、纹理之上、内容之下叠这一层，
/// 不盖住封面、文字与控件；不参与无障碍、不接收点击（由外层 `ThemedBackgroundView` 统一设置）。
///
/// - 静态色调：强度 = `WeatherBackgroundTint.safeOpacity(for:tint:maxOpacity:)`，按当前主题配色与 ThemeValidator 的阈值
///   把关（文字、强调色叠色后仍达标；对比度紧的主题会降到很低或 0）。
/// - 粒子：只在 `effect.drawsParticles` 时画（减弱动态效果、低电量模式时不画，只留静态色调）。用 `Canvas` +
///   `TimelineView(.animation(minimumInterval:))`（约 30 fps，雾 15 fps），数量按尺寸缩放并有上限；位置由时间直接算出，
///   不保存状态。
struct WeatherBackgroundLayer: View {
    let effect: WeatherBackgroundEffect
    /// 当前主题解析后的颜色（RGBA，供对比度计算）。
    let colors: ThemeColors
    let isDark: Bool

    var body: some View {
        let tintOpacity = WeatherBackgroundTint.safeOpacity(
            for: colors, tint: effect.tint.color, maxOpacity: effect.tint.maxOpacity
        )
        ZStack {
            if tintOpacity > 0 {
                WeatherTintView(tint: effect.tint, opacity: tintOpacity)
            }
            if effect.drawsParticles {
                WeatherParticlesView(
                    kind: effect.kind,
                    color: Color(particleColor),
                    opacity: particleOpacity(tintOpacity: tintOpacity),
                    frameInterval: effect.particleFrameInterval
                )
            }
        }
    }

    /// 粒子颜色取主题自己的文字色（深色主题用主文字色、浅色主题用次文字色），与主题协调，又一定看得见。
    private var particleColor: RGBAColor {
        isDark ? colors.textPrimary : colors.textSecondary
    }

    /// 粒子的不透明度都很低。雨丝是 1 pt 左右的细线、雪花是几 pt 的小点，不会成为文字的背景，不参与对比度把关；
    /// 雾带是大面积的柔和色块，可能落在文字后面，所以和静态色调一样按主题把关（对照叠了色调之后的背景）。
    private func particleOpacity(tintOpacity: Double) -> Double {
        switch effect.kind {
        case .lightRain: return 0.20
        case .heavyRain: return 0.26
        case .snow: return isDark ? 0.55 : 0.45
        case .fog:
            var tinted = colors
            tinted.background = WeatherBackgroundTint.tinted(colors.background, with: effect.tint.color, opacity: tintOpacity)
            return WeatherBackgroundTint.safeOpacity(for: tinted, tint: particleColor, maxOpacity: isDark ? 0.10 : 0.08)
        case .overcast, .sunGlow, .nightDim: return 0
        }
    }
}

/// 静态色调：整体薄薄一层，或右上角的暖色光晕。
private struct WeatherTintView: View {
    let tint: WeatherBackgroundEffect.Tint
    let opacity: Double

    var body: some View {
        let color = Color(tint.color)
        switch tint.shape {
        case .wash:
            color.opacity(opacity)
        case .cornerGlow:
            GeometryReader { proxy in
                RadialGradient(
                    stops: [
                        .init(color: color.opacity(opacity), location: 0),
                        .init(color: color.opacity(opacity * 0.45), location: 0.45),
                        .init(color: color.opacity(0), location: 1),
                    ],
                    center: .topTrailing,
                    startRadius: 0,
                    endRadius: max(proxy.size.width, proxy.size.height) * 0.85
                )
            }
        }
    }
}

/// 粒子层。整层只描一次 / 填一次路径，几十到一百多个粒子的开销很小。
private struct WeatherParticlesView: View {
    let kind: WeatherBackgroundEffect.Kind
    let color: Color
    let opacity: Double
    let frameInterval: TimeInterval

    var body: some View {
        TimelineView(.animation(minimumInterval: frameInterval)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            Canvas { graphics, size in
                let count = WeatherBackgroundEffect.particleCount(for: kind, in: size)
                guard count > 0, opacity > 0 else { return }
                switch kind {
                case .lightRain, .heavyRain:
                    drawRain(in: &graphics, size: size, count: count, time: time, heavy: kind == .heavyRain)
                case .snow:
                    drawSnow(in: &graphics, size: size, count: count, time: time)
                case .fog:
                    drawFog(in: &graphics, size: size, count: count, time: time)
                case .overcast, .sunGlow, .nightDim:
                    break
                }
            }
        }
    }

    /// 斜雨丝：向左下落，雨滴头在下、尾巴在右上。
    private func drawRain(in graphics: inout GraphicsContext, size: CGSize, count: Int, time: TimeInterval, heavy: Bool) {
        let slant = 0.26
        let baseSpeed = heavy ? 900.0 : 640.0
        let baseLength = heavy ? 26.0 : 17.0
        let width = Double(size.width)
        let height = Double(size.height)
        var path = Path()
        for index in 0 ..< count {
            let length = baseLength * (0.7 + 0.6 * Self.unit(index, 1))
            let speed = baseSpeed * (0.8 + 0.4 * Self.unit(index, 2))
            let span = height + length
            let y = (Self.unit(index, 3) * span + time * speed).truncatingRemainder(dividingBy: span)
            // 起点横向多铺出 slant × 高度，让从右边斜着进来的雨丝也能覆盖整屏。
            let x = Self.unit(index, 4) * (width + slant * height) - slant * y
            path.move(to: CGPoint(x: x, y: y))
            path.addLine(to: CGPoint(x: x + slant * length, y: y - length))
        }
        graphics.stroke(
            path,
            with: .color(color.opacity(opacity)),
            style: StrokeStyle(lineWidth: heavy ? 1.2 : 1, lineCap: .round)
        )
    }

    /// 雪花：缓慢下落并左右轻摆的小圆点。
    private func drawSnow(in graphics: inout GraphicsContext, size: CGSize, count: Int, time: TimeInterval) {
        let width = Double(size.width)
        let height = Double(size.height)
        var path = Path()
        for index in 0 ..< count {
            let radius = 1.2 + 1.8 * Self.unit(index, 1)
            let speed = 26 + 34 * Self.unit(index, 2)
            let span = height + 2 * radius
            let y = (Self.unit(index, 3) * span + time * speed).truncatingRemainder(dividingBy: span) - radius
            let sway = (5 + 12 * Self.unit(index, 4)) * sin(time * (0.25 + 0.35 * Self.unit(index, 5)) * 2 * .pi + Self.unit(index, 6) * 2 * .pi)
            let x = Self.unit(index, 7) * width + sway
            path.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
        }
        graphics.fill(path, with: .color(color.opacity(opacity)))
    }

    /// 雾带：几条很宽的柔和横带（上下边缘淡出），各自以 40–65 秒的周期左右漂移。
    private func drawFog(in graphics: inout GraphicsContext, size: CGSize, count: Int, time: TimeInterval) {
        let width = Double(size.width)
        let height = Double(size.height)
        let gradient = Gradient(colors: [color.opacity(0), color.opacity(opacity), color.opacity(0)])
        for index in 0 ..< count {
            let bandHeight = height * (0.12 + 0.08 * Self.unit(index, 1))
            let centerY = height * (0.1 + 0.8 * (Double(index) + 0.3 + 0.4 * Self.unit(index, 2)) / Double(count))
            let period = 40 + 25 * Self.unit(index, 3)
            let drift = sin(time / period * 2 * .pi + Self.unit(index, 4) * 2 * .pi) * width * 0.18
            let rect = CGRect(x: -width * 0.3 + drift, y: centerY - bandHeight / 2, width: width * 1.6, height: bandHeight)
            graphics.fill(
                Path(ellipseIn: rect),
                with: .linearGradient(
                    gradient,
                    startPoint: CGPoint(x: rect.midX, y: rect.minY),
                    endPoint: CGPoint(x: rect.midX, y: rect.maxY)
                )
            )
        }
    }

    /// 由粒子序号与用途（salt）得到 0..<1 的固定伪随机数（SplitMix64），每帧位置只由时间决定。
    private static func unit(_ index: Int, _ salt: UInt64) -> Double {
        var value = UInt64(truncatingIfNeeded: index) &* 0x9E37_79B9_7F4A_7C15 &+ salt &* 0xD1B5_4A32_D192_ED03
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        value ^= value >> 31
        return Double(value >> 11) / Double(UInt64(1) << 53)
    }
}
