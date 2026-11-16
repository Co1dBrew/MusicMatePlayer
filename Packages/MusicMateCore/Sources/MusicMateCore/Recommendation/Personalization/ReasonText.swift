import Foundation

/// 推荐理由等中文文案里嵌入名字（艺人名、搜索词等）时的空格规则。
///
/// 相邻两段相接处，一侧是中日韩文字（汉字、假名、谚文），另一侧是拉丁字母、数字等半角字符时加一个空格；
/// 两侧都是中日韩文字，或任一侧是中文标点、全角字符、空白时直接相接。例如：
/// “你常听 Mira Solano”“Mira Solano 的热门歌”“你常听苏晚晴”“苏晚晴的热门歌”“和苏晚晴风格相近：Mira Solano”。
enum ReasonText {
    /// 依次拼接 `parts`（空串跳过），按上面的规则在相接处加空格。
    static func join(_ parts: String...) -> String {
        var result = ""
        for part in parts where !part.isEmpty {
            if let left = result.last, let right = part.first, needsSpace(between: left, and: right) {
                result.append(" ")
            }
            result.append(part)
        }
        return result
    }

    /// `left` 与 `right` 相接时是否加空格：恰好一侧是中日韩文字、另一侧是半角的非空白字符。
    static func needsSpace(between left: Character, and right: Character) -> Bool {
        switch (kind(of: left), kind(of: right)) {
        case (.cjkLetter, .other), (.other, .cjkLetter): true
        default: false
        }
    }

    private enum Kind {
        /// 汉字、假名、谚文、注音等。
        case cjkLetter
        /// 中文标点、全角字符、空白：两侧都不加空格。
        case neutral
        /// 拉丁字母、数字、半角标点等其他字符。
        case other
    }

    private static func kind(of character: Character) -> Kind {
        guard !character.isWhitespace, let scalar = character.unicodeScalars.first else { return .neutral }
        return switch scalar.value {
        case 0x1100...0x11FF, 0x2E80...0x2FFF, 0x3040...0x30FF, 0x3100...0x31FF, 0x3400...0x4DBF,
             0x4E00...0x9FFF, 0xA960...0xA97F, 0xAC00...0xD7FF, 0xF900...0xFAFF, 0xFF66...0xFFDC,
             0x20000...0x3FFFF:
            .cjkLetter
        case 0x3000...0x303F, 0xFE10...0xFE1F, 0xFE30...0xFE4F, 0xFF00...0xFF65, 0xFFE0...0xFFEF:
            .neutral
        default:
            .other
        }
    }
}
