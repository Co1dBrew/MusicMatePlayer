import Foundation
import Testing
@testable import MusicMateCore

/// 主题测试的公共工具：仓库路径、最小合法 manifest 的拼装、诊断入口。
enum ThemeTestSupport {
    /// 仓库根目录（本文件在 Packages/MusicMateCore/Tests/MusicMateCoreTests/Theme/ 下）。
    static let repoRoot: URL = {
        var url = URL(filePath: #filePath)
        for _ in 0..<6 {
            url = url.deletingLastPathComponent()
        }
        return url
    }()

    static let appVersion = SemanticVersion(major: 1, minor: 0, patch: 0)

    /// 浅色、深色两种模式下都通过可读性检查的必填颜色（JSON 文本）。
    static let baseTokens: [(key: String, value: String)] = [
        ("background", quoted("#101010")),
        ("surface", quoted("#202020")),
        ("textPrimary", quoted("#FFFFFF")),
        ("textSecondary", quoted("#C0C0C0")),
        ("accent", quoted("#7D7AFF")),
    ]

    static let baseMembers: [(key: String, value: String)] = [
        ("schemaVersion", "1"),
        ("id", quoted("com.example.theme.test")),
        ("name", quoted("Test")),
        ("version", quoted("1.0.0")),
        ("tokens", tokens()),
    ]

    /// JSON 字符串字面量：只转义 `"` 与 `\`，其余字符原样写入（不要传控制字符）。
    static func quoted(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }

    /// 最小合法 manifest 上做修改：值是 JSON 文本，nil 表示删掉该字段；不在基础字段里的键按顺序追加。
    static func manifest(_ changes: KeyValuePairs<String, String?> = [:]) -> String {
        object(baseMembers, changes)
    }

    /// 基础 tokens 对象上做修改（规则同 `manifest(_:)`）。
    static func tokens(_ changes: KeyValuePairs<String, String?> = [:]) -> String {
        object(baseTokens, changes)
    }

    static func object(_ base: [(key: String, value: String)], _ changes: KeyValuePairs<String, String?>) -> String {
        var members = base
        for (key, value) in changes {
            // 键名按标量精确比较（K 与开尔文符号 K、é 与 e + ◌́ 是不同的键）
            if let index = members.firstIndex(where: { $0.key.isExactly(key) }) {
                if let value {
                    members[index].value = value
                } else {
                    members.remove(at: index)
                }
            } else if let value {
                members.append((key, value))
            }
        }
        return "{" + members.map { quoted($0.key) + ": " + $0.value }.joined(separator: ", ") + "}"
    }

    static func diagnose(
        _ json: String,
        appVersion: SemanticVersion = ThemeTestSupport.appVersion,
        allowReservedID: Bool = false
    ) -> ManifestDiagnosis {
        diagnose(Data(json.utf8), appVersion: appVersion, allowReservedID: allowReservedID)
    }

    static func diagnose(
        _ data: Data,
        appVersion: SemanticVersion = ThemeTestSupport.appVersion,
        allowReservedID: Bool = false
    ) -> ManifestDiagnosis {
        ThemeManifestParser.diagnose(data, appVersion: appVersion, allowReservedID: allowReservedID)
    }

    static func color(_ hex: String) -> RGBAColor {
        guard let color = RGBAColor(hex: hex) else {
            Issue.record("不是合法颜色：\(hex)")
            return .black
        }
        return color
    }

    static func colors(_ pairs: KeyValuePairs<ThemeColorRole, String>) -> PartialThemeColors {
        var colors = PartialThemeColors()
        for (role, hex) in pairs {
            colors[role] = color(hex)
        }
        return colors
    }

    /// 读出 .mtheme 里的 manifest.json（根目录，或唯一外层文件夹里）。
    static func manifestData(inArchive url: URL) throws -> Data {
        let files = try ZipArchiveIO.readFiles(at: url)
        if let data = files["manifest.json"] {
            return data
        }
        let nested = files.filter { path, _ in
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            return parts.count == 2 && parts[1] == "manifest.json" && !parts[0].hasPrefix("__MACOSX")
        }
        try #require(nested.count == 1, "\(url.lastPathComponent) 里找不到唯一的 manifest.json")
        return try #require(nested.first?.value)
    }

    static func readRepoFile(_ relativePath: String) throws -> Data {
        try Data(contentsOf: repoRoot.appending(path: relativePath))
    }
}
