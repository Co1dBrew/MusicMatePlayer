import Foundation

/// 主题包内的路径规则，与 tools/themekit.py 的 `entry_path_problem` / `asset_path_problem` 逐条一致。
///
/// - manifest 里 `assets` 引用的路径由 `ThemeManifestParser` 用 `assetPathProblem` 检查（unsafePath）；
/// - 压缩包条目路径的检查（包级导入）复用 `entryPathProblem`。
///
/// 所有比较都按 Unicode 标量进行，不做规范化等价（和 Python 一样）。返回的问题描述是中文短语，
/// 用于拼接提示文案。
public enum ThemePathRules {
    /// 包内条目路径的问题；没问题返回 nil。目录条目允许一个结尾的 "/"。
    public static func entryPathProblem(_ name: String) -> String? {
        let scalars = Array(name.unicodeScalars)
        if scalars.isEmpty {
            return "文件名为空"
        }
        if scalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return "包含控制字符（含 NUL）"
        }
        if scalars.contains("\\") {
            return "包含反斜杠"
        }
        if scalars[0] == "/" {
            return "是绝对路径"
        }
        if scalars.count >= 2, isASCIILetter(scalars[0]), scalars[1] == ":" {
            return "带盘符（绝对路径）"
        }
        var body = scalars[...]
        if body.last == "/" {
            body = body.dropLast()
        }
        for segment in body.split(separator: "/", omittingEmptySubsequences: false) {
            if segment.count == 2, segment.allSatisfy({ $0 == "." }) {
                return "包含 .. 段（路径穿越）"
            }
            if segment.count == 1, segment.first == "." {
                return "包含 . 段"
            }
            if segment.isEmpty {
                return "包含空路径段（//）"
            }
        }
        return nil
    }

    /// manifest 引用的资源路径的问题：必须是包内相对路径，并且位于 `assets/` 下。没问题返回 nil。
    public static func assetPathProblem(_ path: String) -> String? {
        if path.unicodeScalars.isEmpty {
            return "为空"
        }
        if let problem = entryPathProblem(path) {
            return problem
        }
        if !path.utf8.starts(with: "assets/".utf8) || path.utf8.last == UInt8(ascii: "/") {
            return "不在 assets/ 下（必须写包内相对路径，例如 assets/background.webp）"
        }
        return nil
    }

    private static func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
        ("A"..."Z").contains(scalar) || ("a"..."z").contains(scalar)
    }
}
