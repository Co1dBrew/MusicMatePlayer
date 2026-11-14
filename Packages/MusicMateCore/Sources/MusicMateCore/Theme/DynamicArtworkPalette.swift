import Foundation

/// 动态封面配色（manifest `dynamicArtworkColors`，ThemeSpec/README）：由当前歌曲封面的主色派生 accent / progress，
/// 并给背景加一点封面色调。纯函数；App 在正在播放页调用，结果只作用于该页。
///
/// 规则：
/// - 只改 accent、progress、background 三个角色；textPrimary、textSecondary、danger、onAccent、surface 等保持主题原值。
/// - 结果满足 v1 全部对比度要求（`ThemeValidator.requirements(for:)`：accent / progress 对背景 ≥ 3:1，onAccent 对
///   accent ≥ 4.5:1，文字对背景的要求在加背景色调后也要成立）。封面主色不达标时保持色相与饱和度、沿明度找最接近
///   的达标值；明度在 `lightnessRange` 内都不达标，该角色保持主题原值。背景色调只在整套颜色仍全部达标时采用。
/// - 封面主色接近灰阶（饱和度低于 `minimumSaturation`）时不派生，整套保持主题原值。
public enum DynamicArtworkPalette {
    /// 封面主色的最低饱和度（HSL）；更灰的封面不派生。
    public static let minimumSaturation = 0.12
    /// 背景向封面主色混合的比例。
    public static let backgroundTintAmount = 0.06
    /// 调整明度的范围：太接近黑 / 白就看不出封面颜色了。
    public static let lightnessRange: ClosedRange<Double> = 0.08...0.92
    /// 在 `lightnessRange` 里试的明度个数。
    static let lightnessSteps = 168

    /// 派生后的整套颜色；不派生（灰阶封面、主题自身不达标）或派生不出达标值时，对应角色保持 `base` 的值。
    public static func colors(base: ThemeColors, artworkColor: RGBAColor) -> ThemeColors {
        guard meetsRequirements(base) else { return base }
        let seed = artworkColor.composited(over: base.background)
        guard seed.hsl.saturation >= minimumSaturation else { return base }

        var result = base
        var tinted = base
        tinted.background = base.background.mixed(with: seed, amount: backgroundTintAmount)
        if meetsRequirements(tinted) {
            result = tinted
        }
        for role in [ThemeColorRole.accent, .progress] {
            if let color = closestReadable(to: seed, role: role, in: result) {
                result[role] = color
            }
        }
        return meetsRequirements(result) ? result : base
    }

    /// 整套颜色是否满足 v1 全部对比度要求（与 `ThemeValidator` 相同的要求与背景取法）。
    public static func meetsRequirements(_ colors: ThemeColors) -> Bool {
        ThemeValidator.fallbackOrder.allSatisfy { isReadable($0, in: colors, involving: nil) }
    }

    /// 与 `seed` 色相、饱和度相同，满足 `role` 相关要求、明度最接近的颜色；`seed` 本身达标就用它。
    static func closestReadable(to seed: RGBAColor, role: ThemeColorRole, in colors: ThemeColors) -> RGBAColor? {
        func readable(_ candidate: RGBAColor) -> Bool {
            var trial = colors
            trial[role] = candidate
            return ThemeValidator.fallbackOrder.allSatisfy { isReadable($0, in: trial, involving: role) }
        }
        if readable(seed) {
            return seed
        }
        let hsl = seed.hsl
        let span = lightnessRange.upperBound - lightnessRange.lowerBound
        var best: (color: RGBAColor, distance: Double)?
        for step in 0...lightnessSteps {
            let lightness = lightnessRange.lowerBound + span * Double(step) / Double(lightnessSteps)
            let distance = abs(lightness - hsl.lightness)
            if let best, best.distance <= distance { continue }
            let candidate = RGBAColor(hue: hsl.hue, saturation: hsl.saturation, lightness: lightness)
            if readable(candidate) {
                best = (candidate, distance)
            }
        }
        return best?.color
    }

    /// `foreground` 的要求是否都满足；`involving` 不为 nil 时只看与该角色有关的（它是前景或背景）。
    private static func isReadable(_ foreground: ThemeColorRole, in colors: ThemeColors, involving role: ThemeColorRole?) -> Bool {
        ThemeValidator.requirements(for: foreground).allSatisfy { requirement in
            if let role, foreground != role, requirement.backdrop != role {
                return true
            }
            let ratio = RGBAColor.contrastRatio(foreground: colors[foreground], over: backdrop(requirement.backdrop, in: colors))
            return ratio >= requirement.minimum
        }
    }

    /// 与 `ThemeValidator` 一致：背景按原值，其他背景角色（surface、accent）先合成到背景上。
    private static func backdrop(_ role: ThemeColorRole, in colors: ThemeColors) -> RGBAColor {
        role == .background ? colors.background : colors[role].composited(over: colors.background)
    }
}

extension RGBAColor {
    /// HSL 分量：色相 0..<1，饱和度、明度 0...1（不含 alpha）。
    public var hsl: (hue: Double, saturation: Double, lightness: Double) {
        let r = min(max(red, 0), 1)
        let g = min(max(green, 0), 1)
        let b = min(max(blue, 0), 1)
        let high = max(r, g, b)
        let low = min(r, g, b)
        let lightness = (high + low) / 2
        let delta = high - low
        guard delta > 1e-9 else { return (0, 0, lightness) }
        let saturation = min(1, delta / (1 - abs(2 * lightness - 1)))
        var hue: Double
        if high == r {
            hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
        } else if high == g {
            hue = (b - r) / delta + 2
        } else {
            hue = (r - g) / delta + 4
        }
        hue /= 6
        if hue < 0 { hue += 1 }
        return (hue, saturation, lightness)
    }

    /// 由 HSL 构造（色相按 1 取模，饱和度、明度截到 0...1）。
    public init(hue: Double, saturation: Double, lightness: Double, alpha: Double = 1) {
        let s = min(max(saturation, 0), 1)
        let l = min(max(lightness, 0), 1)
        let h = (hue - hue.rounded(.down)) * 6
        let chroma = (1 - abs(2 * l - 1)) * s
        let x = chroma * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1))
        let (r, g, b): (Double, Double, Double)
        switch Int(h) {
        case 0: (r, g, b) = (chroma, x, 0)
        case 1: (r, g, b) = (x, chroma, 0)
        case 2: (r, g, b) = (0, chroma, x)
        case 3: (r, g, b) = (0, x, chroma)
        case 4: (r, g, b) = (x, 0, chroma)
        default: (r, g, b) = (chroma, 0, x)
        }
        let m = l - chroma / 2
        self.init(red: r + m, green: g + m, blue: b + m, alpha: alpha)
    }

    /// 按 `amount`（0...1）向 `other` 线性混合（含 alpha）。
    public func mixed(with other: RGBAColor, amount: Double) -> RGBAColor {
        let t = min(max(amount, 0), 1)
        return RGBAColor(
            red: red + (other.red - red) * t,
            green: green + (other.green - green) * t,
            blue: blue + (other.blue - blue) * t,
            alpha: alpha + (other.alpha - alpha) * t
        )
    }
}
