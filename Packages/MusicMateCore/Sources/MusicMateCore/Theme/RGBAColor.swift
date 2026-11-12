import Foundation

/// sRGB 颜色，分量 0–1。对应 manifest 里的 `#RRGGBB` / `#RRGGBBAA`（没有 alpha 时为 1）。
///
/// 对比度计算按 ThemeSpec/README 附录 C 的约定（与 tools/themekit.py 一致）：
/// - 带 alpha 的颜色先在 sRGB 空间与其下层背景混合：`前景 × a + 背景 × (1 − a)`，中间不取整；
/// - 再按 WCAG 2.x 计算相对亮度与对比度 `(L亮 + 0.05) / (L暗 + 0.05)`。
public struct RGBAColor: Sendable, Hashable, CustomStringConvertible {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public static let black = RGBAColor(red: 0, green: 0, blue: 0)
    public static let white = RGBAColor(red: 1, green: 1, blue: 1)

    /// 解析 `#RRGGBB` 或 `#RRGGBBAA`（大小写均可，必须带 `#`，不允许空白或其他长度）。
    public init?(hex: String) {
        let bytes = Array(hex.utf8)
        guard bytes.count == 7 || bytes.count == 9, bytes[0] == UInt8(ascii: "#") else { return nil }
        var components: [Double] = []
        var index = 1
        while index < bytes.count {
            guard let high = Self.hexDigit(bytes[index]), let low = Self.hexDigit(bytes[index + 1]) else { return nil }
            components.append(Double(high * 16 + low) / 255.0)
            index += 2
        }
        self.init(
            red: components[0],
            green: components[1],
            blue: components[2],
            alpha: components.count == 4 ? components[3] : 1
        )
    }

    /// 大写 hex：不透明时为 `#RRGGBB`，否则 `#RRGGBBAA`。分量先钳制到 0–1，再乘 255 四舍六入五成双（同 Python round）。
    public var hexString: String {
        var text = "#" + [red, green, blue].map(Self.hexByte).joined()
        if alpha != 1 {
            text += Self.hexByte(alpha)
        }
        return text
    }

    public var description: String { hexString }

    /// 是否完全不透明。
    public var isOpaque: Bool { alpha >= 1 }

    /// 合成到背景上，得到不透明颜色。背景自身的 alpha 不参与（视为不透明）。
    public func composited(over backdrop: RGBAColor) -> RGBAColor {
        let a = alpha
        return RGBAColor(
            red: red * a + backdrop.red * (1 - a),
            green: green * a + backdrop.green * (1 - a),
            blue: blue * a + backdrop.blue * (1 - a)
        )
    }

    /// WCAG 2.x 相对亮度（只看 RGB；带 alpha 的颜色请先用 `composited(over:)` 合成）。
    public var relativeLuminance: Double {
        0.2126 * Self.linearized(red) + 0.7152 * Self.linearized(green) + 0.0722 * Self.linearized(blue)
    }

    /// WCAG 2.x 对比度，范围 1–21，与参数顺序无关（只看 RGB；带 alpha 的颜色请先合成）。
    public static func contrastRatio(_ first: RGBAColor, _ second: RGBAColor) -> Double {
        let a = first.relativeLuminance
        let b = second.relativeLuminance
        let (high, low) = a >= b ? (a, b) : (b, a)
        return (high + 0.05) / (low + 0.05)
    }

    /// 前景（可带 alpha）叠在不透明背景上的对比度：先合成再计算。
    public static func contrastRatio(foreground: RGBAColor, over backdrop: RGBAColor) -> Double {
        contrastRatio(foreground.composited(over: backdrop), backdrop)
    }

    private static func linearized(_ channel: Double) -> Double {
        channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }

    private static func hexDigit(_ byte: UInt8) -> Int? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): Int(byte - UInt8(ascii: "0"))
        case UInt8(ascii: "a")...UInt8(ascii: "f"): Int(byte - UInt8(ascii: "a")) + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): Int(byte - UInt8(ascii: "A")) + 10
        default: nil
        }
    }

    private static func hexByte(_ component: Double) -> String {
        let clamped = component.isNaN ? 0 : min(max(component, 0), 1)
        let value = Int((clamped * 255).rounded(.toNearestOrEven))
        let digits = Array("0123456789ABCDEF")
        return String([digits[value / 16], digits[value % 16]])
    }
}
