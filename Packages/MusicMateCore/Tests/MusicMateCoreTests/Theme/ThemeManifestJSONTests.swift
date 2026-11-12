import Foundation
import Testing
@testable import MusicMateCore

private typealias S = ThemeTestSupport

private func invalid(_ detail: String) -> ThemeImportError {
    ThemeImportError(code: .manifestInvalid, detail: detail)
}

/// JSON 层面：编码、大小、语法、重复键、代理项、嵌套深度。
struct ThemeManifestJSONTests {
    @Test func duplicateKeysAreRejectedByExactScalars() {
        let duplicate = S.diagnose(#"{"schemaVersion": 1, "schemaVersion": 1}"#)
        #expect(duplicate.errors == [invalid("manifest.json 中键 “schemaVersion” 在同一个对象里出现了不止一次。")])

        let nested = S.diagnose(S.manifest(["tokens": "{\"accent\": \"#7D7AFF\", \"accent\": \"#7D7AFF\"}"]))
        #expect(nested.errors == [invalid("manifest.json 中键 “accent” 在同一个对象里出现了不止一次。")])

        // 开尔文符号 K 与 K、预组合 é 与 e + ◌́ 在 Swift 的 == 下相等，但在 JSON 里是不同的键
        let distinct = S.diagnose(S.manifest(["\u{212A}": "1", "K": "2", "\u{E9}": "3", "e\u{301}": "4"]))
        #expect(distinct.errors.isEmpty)
        #expect(distinct.warnings.map(\.code) == [.unknownField, .unknownField, .unknownField, .unknownField])
        #expect(distinct.warnings.map { Array(($0.path ?? "").unicodeScalars.map(\.value)) } == [
            [0x212A], [0x4B], [0xE9], [0x65, 0x301],
        ])
    }

    @Test(arguments: [
        #"{"schemaVersion": 1,}"#,
        #"{"schemaVersion": NaN}"#,
        #"{"schemaVersion": Infinity}"#,
        "{\"schemaVersion\": 1 // 注释\n}",
        "{'schemaVersion': 1}",
        #"{"schemaVersion": 01}"#,
        #"{"schemaVersion": 1} {}"#,
        #"{"name": "a\x"}"#,
        "",
        "   ",
    ])
    func malformedJSONIsManifestInvalid(_ json: String) {
        let diagnosis = S.diagnose(json)
        #expect(diagnosis.errors.count == 1)
        #expect(diagnosis.errors.first?.code == .manifestInvalid)
        #expect(diagnosis.errors.first?.detail.hasPrefix("manifest.json 不是合法 JSON：") == true)
    }

    @Test(arguments: ["[]", "\"theme\"", "1", "null"])
    func topLevelMustBeAnObject(_ json: String) {
        #expect(S.diagnose(json).errors == [invalid("manifest.json 顶层必须是 JSON 对象（{ ... }）。")])
    }

    @Test func byteOrderMarkIsStrippedOnce() {
        let bom = Data([0xEF, 0xBB, 0xBF])
        let json = Data(S.manifest().utf8)
        #expect(S.diagnose(bom + json).errors.isEmpty)
        #expect(S.diagnose(bom + bom + json).errors.map(\.code) == [.manifestInvalid])
    }

    @Test func invalidUTF8ReportsTheByteOffset() {
        var data = Data(#"{"name": ""#.utf8)
        data.append(0xFF)
        data.append(contentsOf: Data(#""}"#.utf8))
        #expect(S.diagnose(data).errors == [invalid("manifest.json 不是合法的 UTF-8（第 10 字节附近）。")])
        // 偏移量按去掉 BOM 之后计算（同 Python 的 UnicodeDecodeError.start）
        #expect(S.diagnose(Data([0xEF, 0xBB, 0xBF]) + data).errors == [
            invalid("manifest.json 不是合法的 UTF-8（第 10 字节附近）。"),
        ])
    }

    @Test func utf8ValidatorMatchesPythonDecoder() {
        let offset = ThemeManifestParser.firstInvalidUTF8Offset
        #expect(offset(Array("abc 中文 🎵".utf8)) == nil)
        #expect(offset([0xC0, 0x80]) == 0)  // 过长编码
        #expect(offset([0xE0, 0x80, 0x80]) == 0)  // 过长编码
        #expect(offset([0x41, 0xED, 0xA0, 0x80]) == 1)  // UTF-8 编码的代理项
        #expect(offset([0xF4, 0x90, 0x80, 0x80]) == 0)  // 超过 U+10FFFF
        #expect(offset([0x41, 0x42, 0xE4, 0xB8]) == 2)  // 截断
        #expect(offset([0x80]) == 0)
        #expect(offset([0xF5, 0x80, 0x80, 0x80]) == 0)
        #expect(offset([0xF0, 0x9F, 0x8E, 0xB5, 0xE4, 0x41]) == 4)
    }

    @Test func surrogateEscapes() throws {
        let lone = S.diagnose(S.manifest(["name": #""\uD800""#]))
        #expect(lone.errors.count == 1)
        #expect(lone.errors.first?.code == .manifestInvalid)
        let detail = lone.errors.first?.detail ?? ""
        #expect(detail.hasPrefix("manifest.json 在第 1 行第"))
        #expect(detail.contains("不成对的 UTF-16 代理项转义"))

        #expect(S.diagnose(S.manifest(["name": #""\uDFB5x""#])).errors.map(\.code) == [.manifestInvalid])
        let pair = try #require(S.diagnose(S.manifest(["name": #""\uD83C\uDFB5""#])).manifest)
        #expect(pair.name == "🎵")
    }

    @Test func sizeLimitCountsBytesIncludingBOM() {
        let base = S.manifest()
        let limit = ThemeManifest.maxManifestBytes
        #expect(limit == 262_144)
        let exact = base + String(repeating: " ", count: limit - base.utf8.count)
        #expect(S.diagnose(exact).errors.isEmpty)
        #expect(S.diagnose(exact + " ").errors == [invalid("manifest.json 有 256.0 KB，超过上限 256 KB。")])
        #expect(S.diagnose(Data([0xEF, 0xBB, 0xBF]) + Data(exact.utf8)).errors.map(\.code) == [.manifestInvalid])
    }

    @Test func nestingDepthLimit() {
        func nested(_ depth: Int) -> String {
            S.manifest(["x": String(repeating: "[", count: depth) + String(repeating: "]", count: depth)])
        }
        // 根对象算 1 层：988 层数组 + 根 = 989 层
        let deepest = S.diagnose(nested(StrictJSONParser.maxNestingDepth - 1))
        #expect(deepest.errors.isEmpty)
        #expect(deepest.warnings.map(\.code) == [.unknownField])
        let tooDeep = S.diagnose(nested(StrictJSONParser.maxNestingDepth))
        #expect(tooDeep.errors.map(\.code) == [.manifestInvalid])
        #expect(tooDeep.errors.first?.detail.contains("嵌套超过 989 层") == true)
    }

    @Test func formattingHelpersMatchThemekit() {
        #expect(ThemeManifestParser.formatBytes(0) == "0 B")
        #expect(ThemeManifestParser.formatBytes(1023) == "1023 B")
        #expect(ThemeManifestParser.formatBytes(1024) == "1.0 KB")
        #expect(ThemeManifestParser.formatBytes(262_145) == "256.0 KB")
        #expect(ThemeManifestParser.formatBytes(1_048_576) == "1.00 MB")
        #expect(ThemeManifestParser.formatBytes(20 * 1_048_576) == "20.00 MB")

        #expect(ThemeManifestParser.fmtNum(0.5) == "0.5")
        #expect(ThemeManifestParser.fmtNum(2.0) == "2")
        #expect(ThemeManifestParser.fmtNum(-0.0) == "0")
        #expect(ThemeManifestParser.fmtNum(-0.00001) == "0")
        #expect(ThemeManifestParser.fmtNum(0.85) == "0.85")
        #expect(ThemeManifestParser.fmtNum(30.0001) == "30.0001")
        #expect(ThemeManifestParser.fmtNum(1.23456) == "1.2346")
        #expect(ThemeManifestParser.fmtNum(1e20) == "100000000000000000000")
    }
}

/// 内嵌 URL：值与键名都检查，规则同 themekit 的 URL_PATTERN（IGNORECASE）。
struct ThemeEmbeddedURLTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let text: String
        let match: Range<Int>?
        var testDescription: String { text }
    }

    static let cases: [Case] = [
        Case(text: "see https://x.y", match: 4..<12),
        Case(text: "ftp://", match: 0..<6),
        Case(text: "a+b.c-d://", match: 0..<10),
        Case(text: "1http://x", match: 1..<8),
        Case(text: "a b://", match: 2..<6),
        Case(text: "javascript:alert(1)", match: 0..<11),
        Case(text: "JaVaScRiPt:", match: 0..<11),
        Case(text: "-javascript:", match: 1..<12),
        Case(text: "vbscript:x", match: 0..<9),
        Case(text: "data:image/png;base64,AAA", match: 0..<15),
        Case(text: "data:image/svg+xml,<svg>", match: 0..<19),
        Case(text: "data:,x", match: 0..<6),
        Case(text: "data:;x", match: 0..<6),
        Case(text: "x data:text/plain;", match: 2..<18),
        // IGNORECASE 下与 ASCII 字母等价的非 ASCII 字符
        Case(text: "java\u{17F}cript:", match: 0..<11),
        Case(text: "javascr\u{130}pt:", match: 0..<11),
        Case(text: "javascr\u{131}pt:", match: 0..<11),
        Case(text: "\u{212A}://", match: 0..<4),
        // 不算 URL
        Case(text: "javascr\u{456}pt:", match: nil),
        Case(text: "xjavascript:", match: nil),
        Case(text: "2javascript:", match: nil),
        Case(text: "metadata:x", match: nil),
        Case(text: "data:text", match: nil),
        Case(text: "data:image/,x", match: nil),
        Case(text: "mailto:someone@example.com", match: nil),
        Case(text: "http:/x", match: nil),
        Case(text: "://x", match: nil),
        Case(text: "例子：http：//x", match: nil),
        Case(text: "", match: nil),
    ]

    @Test(arguments: cases)
    func detector(_ testCase: Case) {
        #expect(EmbeddedURLDetector.firstMatch(in: Array(testCase.text.unicodeScalars)) == testCase.match)
    }

    @Test func urlInValueIsAnError() {
        let diagnosis = S.diagnose(S.manifest(["description": S.quoted("主页 https://example.com")]))
        #expect(diagnosis.errors == [
            ThemeImportError(
                code: .embeddedURL,
                detail: "description 包含 URL（“…主页 https://example.com…”）。主题包不允许内嵌任何网址，作者主页等信息也不能写。"
            ),
        ])
    }

    @Test func excerptKeepsTenScalarsBeforeAndThirtyAfter() {
        let text = String(repeating: "x", count: 20) + " http://y" + String(repeating: "z", count: 40)
        let diagnosis = S.diagnose(S.manifest(["author": S.quoted(text)]))
        let excerpt = String(repeating: "x", count: 9) + " http://y" + String(repeating: "z", count: 29)
        #expect(diagnosis.errors.map(\.detail) == [
            "author 包含 URL（“…\(excerpt)…”）。主题包不允许内嵌任何网址，作者主页等信息也不能写。",
        ])
    }

    @Test func urlPathsCoverKeysAndArrayElements() {
        let diagnosis = S.diagnose(S.manifest([
            "tokens": S.tokens(["http://a": "1"]),
            "javascript:x": "[\"ok\", [\"data:,1\"]]",
            "assets": #"{"background": {"path": "assets/bg.webp", "focus": ["vbscript:", 0.5]}}"#,
        ]))
        #expect(diagnosis.errors.map(\.code) == [.embeddedURL, .embeddedURL, .embeddedURL, .embeddedURL])
        #expect(diagnosis.errors.map { String($0.detail.prefix(while: { $0 != " " })) } == [
            "tokens.http://a（键名）",
            "javascript:x（键名）",
            "javascript:x[1][0]",
            "assets.background.focus[0]",
        ])
    }

    @Test func emptyKeysFollowPythonPathRules() {
        // 父路径为空时成员路径只写键名（Python 的 `"%s.%s" % (path, k) if path else k`）
        let diagnosis = S.diagnose(S.manifest(["": #"{"": {"k": "ftp://x"}}"#]))
        #expect(diagnosis.errors.map { String($0.detail.prefix(while: { $0 != " " })) } == ["k"])
    }

    @Test func reportedURLErrorsAreCapped() {
        let urls = (0..<25).map { "\"http://example.com/\($0)\"" }.joined(separator: ", ")
        let diagnosis = S.diagnose(S.manifest(["links": "[\(urls)]"]))
        #expect(diagnosis.errors.count == ThemeManifestParser.maxReportedURLErrors)
        #expect(diagnosis.errors.allSatisfy { $0.code == .embeddedURL })
    }
}
