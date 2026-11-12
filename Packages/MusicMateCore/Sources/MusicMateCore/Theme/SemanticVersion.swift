/// `主版本.次版本.修订号`，三段都是 ASCII 数字（允许前导零，按整数比较）。
public struct SemanticVersion: Sendable, Hashable, Comparable, CustomStringConvertible {
    public var major: Int
    public var minor: Int
    public var patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// 严格解析 `x.y.z`（整串匹配 `[0-9]+\.[0-9]+\.[0-9]+`，不接受空白、前缀 v、预发布后缀）。
    /// 超出 Int 范围的段按 Int.max 处理（只影响与同样巨大的版本号比较，App 版本不会这么大）。
    public init?(_ text: String) {
        var parts: [Int] = []
        var current = 0
        var digits = 0
        for byte in text.utf8 {
            if byte == UInt8(ascii: ".") {
                guard digits > 0, parts.count < 2 else { return nil }
                parts.append(current)
                current = 0
                digits = 0
            } else if byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") {
                let digit = Int(byte - UInt8(ascii: "0"))
                let (shifted, overflow1) = current.multipliedReportingOverflow(by: 10)
                let (sum, overflow2) = shifted.addingReportingOverflow(digit)
                current = overflow1 || overflow2 ? Int.max : sum
                digits += 1
            } else {
                return nil
            }
        }
        guard digits > 0, parts.count == 2 else { return nil }
        self.init(major: parts[0], minor: parts[1], patch: current)
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}
