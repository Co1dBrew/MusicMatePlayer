import Foundation

/// 天气背景效果（PRD FR-WX-09）的色调把关：色调按不透明度叠到主题背景色上之后，文字与强调色的对比度仍要达到
/// ``ThemeValidator`` 的阈值。纯函数；App 用它按当前主题算出每种天气色调实际能用的强度。
///
/// 规则：从不透明度 0 往上加，直到第一次有一条要求不达标为止，返回这之前的最大值（不超过 `maxOpacity`）。
/// 本来就达标的要求保持阈值；本来就不达标的（主题自己的问题）只要求不比原来更差——会拉低它对比度的色调因此降到 0，
/// 能提高对比度的色调（例如深色主题上的压暗）不受限制。
public enum WeatherBackgroundTint {
    /// 把 `tint` 按 `opacity`（夹到 0…1）叠到 `background` 上得到的不透明颜色。
    /// 两者自身的 alpha 都不参与：背景视为不透明，色调的强度只由 `opacity` 决定。
    public static func tinted(_ background: RGBAColor, with tint: RGBAColor, opacity: Double) -> RGBAColor {
        var layer = tint
        layer.alpha = clamped(opacity)
        return layer.composited(over: RGBAColor(red: background.red, green: background.green, blue: background.blue))
    }

    /// 能让每个文字色叠色后对比度仍 ≥ `minimumContrast` 的最大不透明度（0…`maxOpacity`，`maxOpacity` 先夹到 0…1）。
    /// 叠色前就不到 `minimumContrast` 的文字色只要求不比原来更差。没有文字色时返回夹过的 `maxOpacity`。
    public static func safeOpacity(
        background: RGBAColor,
        textColors: [RGBAColor],
        tint: RGBAColor,
        maxOpacity: Double,
        minimumContrast: Double
    ) -> Double {
        search(
            background: background,
            tint: tint,
            maxOpacity: maxOpacity,
            requirements: textColors.map { Requirement(foreground: $0, minimum: minimumContrast, surface: nil) }
        )
    }

    /// 按主题配色与 ThemeValidator 的规则把关：`ThemeValidator.fallbackOrder` 里每个前景角色在
    /// `requirements(for:)` 中对照 background / surface 的要求（主文字 4.5、次文字 3.0、强调色 / 进度 / 危险色 3.0）。
    /// background 换成叠了色调的颜色；surface 叠在它上面再比（不透明的 surface 透不出色调，对比度不变）。
    /// onAccent 对照的是 accent，与背景无关，不受影响。
    public static func safeOpacity(for colors: ThemeColors, tint: RGBAColor, maxOpacity: Double) -> Double {
        var requirements: [Requirement] = []
        for role in ThemeValidator.fallbackOrder {
            for requirement in ThemeValidator.requirements(for: role) {
                switch requirement.backdrop {
                case .background:
                    requirements.append(Requirement(foreground: colors[role], minimum: requirement.minimum, surface: nil))
                case .surface:
                    requirements.append(Requirement(foreground: colors[role], minimum: requirement.minimum, surface: colors.surface))
                default:
                    continue
                }
            }
        }
        return search(background: colors.background, tint: tint, maxOpacity: maxOpacity, requirements: requirements)
    }

    // MARK: - 实现

    /// 一条对比度要求：前景色直接在背景上（`surface == nil`），或在叠于背景之上的 surface 上。
    private struct Requirement {
        var foreground: RGBAColor
        var minimum: Double
        var surface: RGBAColor?

        func ratio(over background: RGBAColor) -> Double {
            let backdrop = surface.map { $0.composited(over: background) } ?? background
            return RGBAColor.contrastRatio(foreground: foreground, over: backdrop)
        }
    }

    /// 粗扫的步数；找到第一个不达标的点后在它与上一个达标点之间二分。
    private static let scanSteps = 100
    private static let bisectionSteps = 24

    private static func search(
        background: RGBAColor,
        tint: RGBAColor,
        maxOpacity: Double,
        requirements: [Requirement]
    ) -> Double {
        let limit = clamped(maxOpacity)
        guard limit > 0, !requirements.isEmpty else { return limit }
        let original = tinted(background, with: tint, opacity: 0)
        // 每条要求的底线：达标的保持阈值，本来不达标的不比原来更差。
        let floors = requirements.map { min($0.minimum, $0.ratio(over: original)) }
        func passes(_ opacity: Double) -> Bool {
            let backdrop = tinted(background, with: tint, opacity: opacity)
            return zip(requirements, floors).allSatisfy { requirement, floor in requirement.ratio(over: backdrop) >= floor }
        }
        // 叠色后的亮度不一定随不透明度单调变化，所以从 0 往上扫，取与 0 相连的那一段达标区间的上端。
        var passing = 0.0
        var failing: Double?
        for step in 1 ... scanSteps {
            let opacity = limit * Double(step) / Double(scanSteps)
            if passes(opacity) {
                passing = opacity
            } else {
                failing = opacity
                break
            }
        }
        guard var failing else { return limit }
        for _ in 0 ..< bisectionSteps {
            let middle = (passing + failing) / 2
            if passes(middle) { passing = middle } else { failing = middle }
        }
        return passing
    }

    private static func clamped(_ value: Double) -> Double {
        guard !value.isNaN else { return 0 }
        return min(max(value, 0), 1)
    }
}
