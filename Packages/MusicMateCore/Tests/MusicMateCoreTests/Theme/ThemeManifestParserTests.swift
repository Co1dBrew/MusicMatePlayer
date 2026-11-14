import Foundation
import Testing
@testable import MusicMateCore

private typealias S = ThemeTestSupport

private func invalid(_ detail: String) -> ThemeImportError {
    ThemeImportError(code: .manifestInvalid, detail: detail)
}

struct ThemeManifestSchemaTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let value: String?
        let error: ThemeImportError
        var testDescription: String { value ?? "（缺失）" }
    }

    static let cases: [Case] = [
        Case(value: nil, error: invalid("缺少必填字段 schemaVersion（v1 主题写 1）。")),
        Case(value: "\"1\"", error: invalid("schemaVersion 必须是整数 1（不要写成 1.0 或 \"1\"），当前为 \"1\"。")),
        Case(value: "1.0", error: invalid("schemaVersion 必须是整数 1（不要写成 1.0 或 \"1\"），当前为 1.0。")),
        Case(value: "1e0", error: invalid("schemaVersion 必须是整数 1（不要写成 1.0 或 \"1\"），当前为 1.0。")),
        Case(value: "true", error: invalid("schemaVersion 必须是整数 1（不要写成 1.0 或 \"1\"），当前为 true。")),
        Case(value: "null", error: invalid("schemaVersion 必须是整数 1（不要写成 1.0 或 \"1\"），当前为 null。")),
        Case(value: "0", error: invalid("schemaVersion 必须 ≥ 1，当前为 0。")),
        Case(value: "-0", error: invalid("schemaVersion 必须 ≥ 1，当前为 0。")),
        Case(value: "-3", error: invalid("schemaVersion 必须 ≥ 1，当前为 -3。")),
        Case(
            value: "2",
            error: ThemeImportError(code: .unsupportedSchemaVersion, detail: "schemaVersion = 2，App 只支持 1。这个主题需要更新版本的 App。")
        ),
    ]

    @Test(arguments: cases)
    func rejectsInvalidSchemaVersion(_ testCase: Case) {
        let diagnosis = S.diagnose(S.manifest(["schemaVersion": testCase.value]))
        #expect(diagnosis.errors == [testCase.error])
        #expect(diagnosis.warnings.isEmpty)
        #expect(diagnosis.manifest == nil)
    }

    @Test func newerSchemaStopsEveryOtherCheck() {
        let json = #"{"schemaVersion": 2, "id": "app.musicmate.x", "name": "https://example.com", "brandNew": {}}"#
        let diagnosis = S.diagnose(json)
        #expect(diagnosis.errors.map(\.code) == [.unsupportedSchemaVersion])
        #expect(diagnosis.warnings.isEmpty)
        #expect(!diagnosis.checkedAsV1)

        let huge = S.diagnose(S.manifest(["schemaVersion": "100000000000000000000"]))
        #expect(huge.errors.map(\.code) == [.unsupportedSchemaVersion])
    }

    @Test func parseThrowsTheFirstErrorInThemekitOrder() {
        // 顺序：schemaVersion → URL → 身份字段 → 外观 → tokens → darkTokens → assets
        let json = #"{"id": "app.musicmate.x", "description": "javascript:void(0)"}"#
        let diagnosis = S.diagnose(json)
        #expect(diagnosis.errors.map(\.code) == [
            .manifestInvalid, .embeddedURL, .reservedId, .manifestInvalid, .manifestInvalid, .manifestInvalid,
        ])
        do throws(ThemeImportError) {
            _ = try ThemeManifestParser.parse(Data(json.utf8), appVersion: S.appVersion)
            Issue.record("应当抛出错误")
        } catch {
            #expect(error == invalid("缺少必填字段 schemaVersion（v1 主题写 1）。"))
            #expect(error.errorDescription == ThemeErrorCode.manifestInvalid.message)
            #expect(error.failureReason == "缺少必填字段 schemaVersion（v1 主题写 1）。")
        }
    }

    @Test func parseReturnsManifestLevelWarnings() throws {
        let json = S.manifest(["layoutId": S.quoted("grid"), "extra": "1"])
        let parsed = try ThemeManifestParser.parse(Data(json.utf8), appVersion: S.appVersion)
        #expect(parsed.warnings.map(\.code) == [.unknownLayoutId, .unknownField])
        #expect(parsed.manifest.layoutId == .classic)
    }
}

struct ThemeManifestIdentityTests {
    @Test(arguments: ["com.example.theme", "a.b.c", "com.example.my-theme.v2", "com.-x.y", "0.1.2", "app.musicmatex.theme"])
    func acceptsValidIDs(_ id: String) {
        let diagnosis = S.diagnose(S.manifest(["id": S.quoted(id)]))
        #expect(diagnosis.errors.isEmpty)
        #expect(diagnosis.manifest?.id == id)
    }

    @Test(arguments: [
        "com.example", "Com.example.theme", "com..theme", "com.example.theme.", ".com.example.theme",
        "-com.example.theme", "com.example.théme", "com_example.theme.x", "com.example.theme ", "ｃom.example.theme",
        "com.example.\u{212A}",
    ])
    func rejectsMalformedIDs(_ id: String) {
        let diagnosis = S.diagnose(S.manifest(["id": S.quoted(id)]))
        #expect(diagnosis.errors == [
            invalid("id “\(id)” 格式不对：只能用小写字母、数字、- 和 .，至少三段，例如 com.yourname.theme.noir。"),
        ])
    }

    @Test(arguments: ["app.musicmate.custom", "APP.MusicMate.Custom", "app.musicmate.X Y", "App.musicmate."])
    func reservedPrefixIsCheckedBeforeFormat(_ id: String) {
        let diagnosis = S.diagnose(S.manifest(["id": S.quoted(id)]))
        #expect(diagnosis.errors == [
            ThemeImportError(
                code: .reservedId,
                detail: "id “\(id)” 使用了保留前缀 app.musicmate.（只给内置主题用），请换成你自己的反向域名。"
            ),
        ])
    }

    @Test func builtInThemesMayUseTheReservedPrefix() throws {
        let json = S.manifest(["id": S.quoted("app.musicmate.default")])
        let parsed = try ThemeManifestParser.parse(Data(json.utf8), appVersion: S.appVersion, allowReservedID: true)
        #expect(parsed.manifest.id == "app.musicmate.default")
        // 长度与格式照样检查
        let bad = S.diagnose(S.manifest(["id": S.quoted("app.musicmate.Bad")]), allowReservedID: true)
        #expect(bad.errors.map(\.code) == [.manifestInvalid])
    }

    @Test func idTypeAndLength() {
        let longest = "com.example." + String(repeating: "a", count: 88)
        #expect(longest.unicodeScalars.count == 100)
        #expect(S.diagnose(S.manifest(["id": S.quoted(longest)])).errors.isEmpty)
        #expect(S.diagnose(S.manifest(["id": S.quoted(longest + "a")])).errors == [invalid("id 有 101 个字符，超过上限 100。")])
        #expect(S.diagnose(S.manifest(["id": "123"])).errors == [invalid("id 必须是字符串。")])
        #expect(S.diagnose(S.manifest(["id": nil])).errors == [
            invalid("缺少必填字段 id（反向域名，例如 com.yourname.theme.noir）。"),
        ])
    }

    @Test(arguments: [#""   ""#, #""\u3000""#, #""\t\n""#, #""""#, "null", "5"])
    func blankOrNonStringNamesAreRejected(_ value: String) {
        let diagnosis = S.diagnose(S.manifest(["name": value]))
        #expect(diagnosis.errors == [invalid("name 必须是非空字符串。")])
    }

    @Test func nameLengthCountsUnicodeScalars() {
        func nameErrors(_ name: String) -> [ThemeImportError] {
            S.diagnose(S.manifest(["name": S.quoted(name)])).errors
        }
        // 零宽空格不是 Python 的空白字符
        #expect(nameErrors("\u{200B}").isEmpty)
        #expect(nameErrors(String(repeating: "字", count: 40)).isEmpty)
        #expect(nameErrors(String(repeating: "字", count: 41)) == [
            invalid("name 有 41 个字符，超过上限 40（按 Unicode 标量计数）。"),
        ])
        // e + 组合重音：20 个字符 = 40 个标量；21 个字符 = 42 个标量
        #expect(nameErrors(String(repeating: "e\u{301}", count: 20)).isEmpty)
        let combining = String(repeating: "e\u{301}", count: 21)
        #expect(combining.count == 21)
        #expect(nameErrors(combining) == [invalid("name 有 42 个字符，超过上限 40（按 Unicode 标量计数）。")])
        // 家庭 emoji：每个 5 个标量
        #expect(nameErrors(String(repeating: "👨‍👩‍👧", count: 8)).isEmpty)
        #expect(nameErrors(String(repeating: "👨‍👩‍👧", count: 9)) == [
            invalid("name 有 45 个字符，超过上限 40（按 Unicode 标量计数）。"),
        ])
    }

    @Test func optionalTextProblemsAreWarnings() throws {
        let diagnosis = S.diagnose(S.manifest([
            "author": S.quoted(String(repeating: "a", count: 61)),
            "description": "7",
        ]))
        #expect(diagnosis.errors.isEmpty)
        #expect(diagnosis.warnings == [
            ThemeWarning(code: .invalidOptionalValue, path: "author", detail: "author 有 61 个字符，超过上限 60（按 Unicode 标量计数），App 会忽略它。"),
            ThemeWarning(code: .invalidOptionalValue, path: "description", detail: "description 必须是字符串，App 会忽略它。"),
        ])
        let manifest = try #require(diagnosis.manifest)
        #expect(manifest.author == nil)
        #expect(manifest.description == nil)

        let kept = try #require(S.diagnose(S.manifest([
            "author": S.quoted(String(repeating: "作", count: 60)),
            "description": S.quoted(String(repeating: "d", count: 200)),
        ])).manifest)
        #expect(kept.author?.unicodeScalars.count == 60)
        #expect(kept.description?.unicodeScalars.count == 200)
    }

    @Test func versionFields() throws {
        #expect(S.diagnose(S.manifest(["version": S.quoted("1.0")])).errors == [
            invalid("version = \"1.0\" 格式不对，必须是 主版本.次版本.修订号（例如 1.0.0）。"),
        ])
        #expect(S.diagnose(S.manifest(["version": "1"])).errors == [
            invalid("version = 1 格式不对，必须是 主版本.次版本.修订号（例如 1.0.0）。"),
        ])
        #expect(S.diagnose(S.manifest(["version": nil])).errors == [
            invalid("缺少必填字段 version（主版本.次版本.修订号，例如 1.0.0）。"),
        ])

        #expect(S.diagnose(S.manifest(["minAppVersion": S.quoted("1.0.1")])).errors == [
            ThemeImportError(code: .appVersionTooLow, detail: "主题要求 App ≥ 1.0.1，当前 App 版本是 1.0.0。"),
        ])
        #expect(S.diagnose(S.manifest(["minAppVersion": "null"])).errors == [
            invalid("minAppVersion = null 格式不对，必须是 主版本.次版本.修订号（例如 1.0.0）。"),
        ])
        let same = try #require(S.diagnose(S.manifest(["minAppVersion": S.quoted("1.0.0")])).manifest)
        #expect(same.minAppVersion == S.appVersion)
        let newerApp = S.diagnose(
            S.manifest(["minAppVersion": S.quoted("1.5.0")]),
            appVersion: SemanticVersion(major: 2, minor: 0, patch: 0)
        )
        #expect(newerApp.errors.isEmpty)
    }
}

struct ThemeManifestTokenTests {
    @Test func requiredColorProblems() throws {
        let missing = S.diagnose(S.manifest(["tokens": S.tokens(["accent": nil])]))
        #expect(missing.errors == [ThemeImportError(code: .missingRequiredToken, detail: "缺少必填颜色 tokens.accent。")])
        #expect(!missing.requiredColorsOK)

        let malformed = S.diagnose(S.manifest(["tokens": S.tokens(["accent": S.quoted("#FFF"), "surface": "null"])]))
        #expect(malformed.errors == [
            ThemeImportError(code: .invalidToken, detail: "tokens.surface = null 不是合法颜色（#RRGGBB 或 #RRGGBBAA）。"),
            ThemeImportError(code: .invalidToken, detail: "tokens.accent = \"#FFF\" 不是合法颜色（#RRGGBB 或 #RRGGBBAA）。"),
        ])

        // 键名区分大小写
        let wrongCase = S.diagnose(S.manifest(["tokens": S.tokens(["accent": nil, "Accent": S.quoted("#7D7AFF")])]))
        #expect(wrongCase.errors.map(\.code) == [.missingRequiredToken])
        #expect(wrongCase.warnings == [
            ThemeWarning(code: .unknownField, path: "tokens.Accent", detail: "tokens.Accent 不是 v1 定义的 Token，App 会忽略（兼容风险）。"),
        ])

        #expect(S.diagnose(S.manifest(["tokens": nil])).errors == [
            invalid("缺少必填字段 tokens（颜色、字体、形状 Token 对象）。"),
        ])
        #expect(S.diagnose(S.manifest(["tokens": "[]"])).errors == [invalid("tokens 必须是 JSON 对象。")])

        let lowercase = try #require(S.diagnose(S.manifest(["tokens": S.tokens(["accent": S.quoted("#7d7aff80")])])).manifest)
        #expect(lowercase.lightColors?.accent == S.color("#7D7AFF80"))
    }

    @Test func invalidOptionalColorsAreIgnored() throws {
        let diagnosis = S.diagnose(S.manifest(["tokens": S.tokens([
            "onAccent": S.quoted("#12345"),
            "progress": S.quoted("blue"),
            "separator": S.quoted("#C6C6C8"),
        ])]))
        #expect(diagnosis.errors.isEmpty)
        // 按 themekit 的检查顺序（surfaceSecondary、progress、separator、danger、onAccent），不是 JSON 里的顺序
        #expect(diagnosis.warnings == [
            ThemeWarning(
                code: .invalidOptionalValue,
                path: "tokens.progress",
                detail: "tokens.progress = \"blue\" 不是合法颜色，App 会忽略并使用默认主题同模式的值。"
            ),
            ThemeWarning(
                code: .invalidOptionalValue,
                path: "tokens.onAccent",
                detail: "tokens.onAccent = \"#12345\" 不是合法颜色，App 会忽略并使用黑/白中与 accent 对比度更高者。"
            ),
        ])
        let colors = try #require(diagnosis.manifest?.lightColors)
        #expect(colors.progress == nil)
        #expect(colors.onAccent == nil)
        #expect(colors.separator == S.color("#C6C6C8"))
    }

    @Test func numericTokensAreClampedOrIgnored() throws {
        let diagnosis = S.diagnose(S.manifest(["tokens": S.tokens([
            "fontScale": "0.5",
            "letterSpacing": "-1",
            "cornerRadius": "40",
            "artworkRadius": "18.5",
            "borderWidth": "4.00001",
            "shadowRadius": "1e400",
            "shadowOpacity": "true",
            "spacing": S.quoted("16"),
            "artworkScale": "0.6",
        ])]))
        #expect(diagnosis.errors.isEmpty)
        #expect(diagnosis.warnings == [
            ThemeWarning(code: .valueClamped, path: "tokens.fontScale", detail: "tokens.fontScale = 0.5 超出范围 0.85–1.25，App 会钳制为 0.85。"),
            ThemeWarning(code: .valueClamped, path: "tokens.letterSpacing", detail: "tokens.letterSpacing = -1 超出范围 -0.5–2，App 会钳制为 -0.5。"),
            ThemeWarning(code: .valueClamped, path: "tokens.cornerRadius", detail: "tokens.cornerRadius = 40 超出范围 0–32，App 会钳制为 32。"),
            ThemeWarning(code: .valueClamped, path: "tokens.borderWidth", detail: "tokens.borderWidth = 4 超出范围 0–4，App 会钳制为 4。"),
            ThemeWarning(
                code: .invalidOptionalValue,
                path: "tokens.shadowRadius",
                detail: "tokens.shadowRadius = Infinity 不是数字，App 会忽略并使用默认值 10。"
            ),
            ThemeWarning(
                code: .invalidOptionalValue,
                path: "tokens.shadowOpacity",
                detail: "tokens.shadowOpacity = true 不是数字，App 会忽略并使用默认值 0.25。"
            ),
            ThemeWarning(
                code: .invalidOptionalValue,
                path: "tokens.spacing",
                detail: "tokens.spacing = \"16\" 不是数字，App 会忽略并使用默认值 16。"
            ),
        ])
        let manifest = try #require(diagnosis.manifest)
        #expect(manifest.typography.fontScale == 0.85)
        #expect(manifest.typography.letterSpacing == -0.5)
        #expect(manifest.shape.cornerRadius == 32)
        #expect(manifest.shape.artworkRadius == 18.5)
        #expect(manifest.shape.borderWidth == 4)
        #expect(manifest.shape.shadowRadius == 10)
        #expect(manifest.shape.shadowOpacity == 0.25)
        #expect(manifest.shape.spacing == 16)
        #expect(manifest.shape.artworkScale == 0.6)
    }

    @Test func enumTokensAndUnknownKeys() throws {
        let diagnosis = S.diagnose(S.manifest(["tokens": S.tokens([
            "fontDesign": S.quoted("Serif"),
            "titleWeight": S.quoted("black"),
            "bodyWeight": S.quoted("semibold"),
            "miniPlayerStyle": S.quoted("docked"),
            "cornerradius": "4",
        ])]))
        #expect(diagnosis.errors.isEmpty)
        #expect(diagnosis.warnings == [
            ThemeWarning(
                code: .invalidOptionalValue,
                path: "tokens.fontDesign",
                detail: "tokens.fontDesign = \"Serif\" 不是可选值（default / serif / rounded / monospaced），App 会忽略并使用默认值 default。"
            ),
            ThemeWarning(
                code: .invalidOptionalValue,
                path: "tokens.titleWeight",
                detail: "tokens.titleWeight = \"black\" 不是可选值（regular / medium / semibold / bold / heavy），App 会忽略并使用App 默认样式。"
            ),
            ThemeWarning(code: .unknownField, path: "tokens.cornerradius", detail: "tokens.cornerradius 不是 v1 定义的 Token，App 会忽略（兼容风险）。"),
        ])
        let manifest = try #require(diagnosis.manifest)
        #expect(manifest.typography.fontDesign == .default)
        #expect(manifest.typography.titleWeight == nil)
        #expect(manifest.typography.bodyWeight == .semibold)
        #expect(manifest.shape.miniPlayerStyle == .docked)
    }

    @Test func darkTokensOverlayTokensOnlyForAuto() throws {
        let auto = S.diagnose(S.manifest([
            "darkTokens": ##"{"background": "#000000", "accent": "#9D9AFF"}"##,
        ]))
        #expect(auto.errors.isEmpty)
        #expect(auto.warnings.isEmpty)
        let manifest = try #require(auto.manifest)
        #expect(manifest.lightColors?.background == S.color("#101010"))
        #expect(manifest.darkColors?.background == S.color("#000000"))
        #expect(manifest.darkColors?.accent == S.color("#9D9AFF"))
        #expect(manifest.darkColors?.textPrimary == S.color("#FFFFFF"))  // 没覆盖的沿用 tokens

        let dark = S.diagnose(S.manifest(["appearance": S.quoted("dark"), "darkTokens": ##"{"background": "#000000"}"##]))
        #expect(dark.warnings == [
            ThemeWarning(
                code: .darkTokensIgnored,
                path: "darkTokens",
                detail: "appearance 为 dark，darkTokens 只在 auto 时作为深色覆盖值，App 会忽略它。"
            ),
        ])
        let darkManifest = try #require(dark.manifest)
        #expect(darkManifest.lightColors == nil)
        #expect(darkManifest.darkColors?.background == S.color("#101010"))
    }

    @Test func darkTokensProblemsAreWarnings() {
        let diagnosis = S.diagnose(S.manifest([
            "darkTokens": #"{"accent": "nope", "cornerRadius": 4, "foo": 1}"#,
        ]))
        #expect(diagnosis.errors.isEmpty)
        #expect(diagnosis.warnings == [
            ThemeWarning(
                code: .invalidOptionalValue,
                path: "darkTokens.accent",
                detail: "darkTokens.accent = \"nope\" 不是合法颜色，App 会忽略，深色模式沿用 tokens.accent（未声明则用默认值）。"
            ),
            ThemeWarning(
                code: .invalidOptionalValue,
                path: "darkTokens.cornerRadius",
                detail: "darkTokens 只接受颜色键；cornerRadius 会被忽略（字体与形状只在 tokens 里写，两种模式共用）。"
            ),
            ThemeWarning(code: .unknownField, path: "darkTokens.foo", detail: "darkTokens.foo 不是 v1 定义的 Token，App 会忽略（兼容风险）。"),
        ])

        // 不是对象：先于 appearance 判断
        let notObject = S.diagnose(S.manifest(["appearance": S.quoted("light"), "darkTokens": "[]"]))
        #expect(notObject.warnings == [
            ThemeWarning(code: .invalidOptionalValue, path: "darkTokens", detail: "darkTokens 必须是 JSON 对象，App 会忽略它。"),
        ])
    }
}

struct ThemeManifestPresentationTests {
    @Test func presentationFields() throws {
        let diagnosis = S.diagnose(S.manifest([
            "layoutId": S.quoted("Vinyl"),
            "appearance": S.quoted("Dark"),
            "motionPreset": S.quoted("fast"),
            "motion": #"{"intensity": 2, "duration": 0.05, "speed": 1}"#,
            "dynamicArtworkColors": S.quoted("yes"),
            "suggestedAppIconId": S.quoted("Noir"),
        ]))
        #expect(diagnosis.errors.isEmpty)
        #expect(diagnosis.warnings == [
            ThemeWarning(
                code: .unknownLayoutId,
                path: "layoutId",
                detail: "layoutId = \"Vinyl\" 不是 1.0 提供的布局（classic / vinyl），App 会回退为 classic。"
            ),
            ThemeWarning(
                code: .invalidOptionalValue,
                path: "appearance",
                detail: "appearance = \"Dark\" 不是可选值（light / dark / auto），App 会忽略并使用默认值 auto。"
            ),
            ThemeWarning(
                code: .invalidOptionalValue,
                path: "motionPreset",
                detail: "motionPreset = \"fast\" 不是可选值（none / subtle / lively），App 会忽略并使用默认值 subtle。"
            ),
            ThemeWarning(code: .valueClamped, path: "motion.intensity", detail: "motion.intensity = 2 超出范围 0–1，App 会钳制为 1。"),
            ThemeWarning(code: .valueClamped, path: "motion.duration", detail: "motion.duration = 0.05 超出范围 0.1–1，App 会钳制为 0.1。"),
            ThemeWarning(code: .unknownField, path: "motion.speed", detail: "motion.speed 不是 v1 定义的字段，App 会忽略。"),
            ThemeWarning(
                code: .invalidOptionalValue,
                path: "dynamicArtworkColors",
                detail: "dynamicArtworkColors 必须是 true 或 false，App 会按 false 处理。"
            ),
            ThemeWarning(
                code: .unknownAppIconId,
                path: "suggestedAppIconId",
                detail: "suggestedAppIconId = \"Noir\" 不是预置图标（default / noir / vinyl / neon）。主题照常可用，但开启“图标跟随主题”时App 不会切换图标，并会提示用户。"
            ),
        ])
        let manifest = try #require(diagnosis.manifest)
        #expect(manifest.layoutId == .classic)
        #expect(manifest.appearance == .auto)
        #expect(manifest.motion == MotionTokens(preset: .subtle, intensity: 1, duration: 0.1))
        #expect(!manifest.dynamicArtworkColors)
        #expect(manifest.suggestedAppIconId == "Noir")
        #expect(manifest.presetAppIconId == nil)
    }

    @Test func validPresentationValues() throws {
        let manifest = try #require(S.diagnose(S.manifest([
            "layoutId": S.quoted("vinyl"),
            "appearance": S.quoted("light"),
            "motionPreset": S.quoted("lively"),
            "motion": #"{"intensity": 0.8, "duration": 1}"#,
            "dynamicArtworkColors": "true",
            "suggestedAppIconId": S.quoted("neon"),
        ])).manifest)
        #expect(manifest.layoutId == .vinyl)
        #expect(manifest.appearance == .light)
        #expect(manifest.lightColors?.background == S.color("#101010"))
        #expect(manifest.darkColors == nil)
        #expect(manifest.declaredColors(for: .dark) == nil)
        #expect(manifest.motion == MotionTokens(preset: .lively, intensity: 0.8, duration: 1))
        #expect(manifest.dynamicArtworkColors)
        #expect(manifest.presetAppIconId == "neon")
    }

    @Test func unknownRootFieldsAreWarnings() {
        let diagnosis = S.diagnose(S.manifest(["Name": S.quoted("x"), "$schema": S.quoted("v1")]))
        #expect(diagnosis.errors.isEmpty)
        #expect(diagnosis.warnings == [
            ThemeWarning(code: .unknownField, path: "Name", detail: "根字段 “Name” 不是 v1 定义的字段，App 会忽略（兼容风险）。"),
            ThemeWarning(code: .unknownField, path: "$schema", detail: "根字段 “$schema” 不是 v1 定义的字段，App 会忽略（兼容风险）。"),
        ])
    }

    struct NullCase: Sendable, CustomTestStringConvertible {
        let field: String
        let errors: [ThemeErrorCode]
        let warnings: [ThemeWarningCode]
        var testDescription: String { field }
    }

    static let nullCases: [NullCase] = [
        NullCase(field: "name", errors: [.manifestInvalid], warnings: []),
        NullCase(field: "id", errors: [.manifestInvalid], warnings: []),
        NullCase(field: "version", errors: [.manifestInvalid], warnings: []),
        NullCase(field: "tokens", errors: [.manifestInvalid], warnings: []),
        NullCase(field: "author", errors: [], warnings: [.invalidOptionalValue]),
        NullCase(field: "description", errors: [], warnings: [.invalidOptionalValue]),
        NullCase(field: "minAppVersion", errors: [.manifestInvalid], warnings: []),
        NullCase(field: "layoutId", errors: [], warnings: [.unknownLayoutId]),
        NullCase(field: "appearance", errors: [], warnings: [.invalidOptionalValue]),
        NullCase(field: "motionPreset", errors: [], warnings: [.invalidOptionalValue]),
        NullCase(field: "motion", errors: [], warnings: [.invalidOptionalValue]),
        NullCase(field: "dynamicArtworkColors", errors: [], warnings: [.invalidOptionalValue]),
        NullCase(field: "suggestedAppIconId", errors: [], warnings: [.unknownAppIconId]),
        NullCase(field: "darkTokens", errors: [], warnings: [.invalidOptionalValue]),
        NullCase(field: "assets", errors: [.manifestInvalid], warnings: []),
    ]

    /// null 不等于“没写”：必填字段报错，可选字段按类型错误处理。
    @Test(arguments: nullCases)
    func nullIsATypeError(_ testCase: NullCase) {
        let diagnosis = S.diagnose(S.manifest([testCase.field: "null"]))
        #expect(diagnosis.errors.map(\.code) == testCase.errors)
        #expect(diagnosis.warnings.map(\.code) == testCase.warnings)
    }

    @Test func nullTokens() {
        let diagnosis = S.diagnose(S.manifest(["tokens": S.tokens([
            "background": "null", "progress": "null", "cornerRadius": "null", "fontDesign": "null",
        ])]))
        #expect(diagnosis.errors.map(\.code) == [.invalidToken])
        #expect(diagnosis.warnings.map(\.code) == [.invalidOptionalValue, .invalidOptionalValue, .invalidOptionalValue])
    }
}

struct ThemeManifestAssetTests {
    @Test func validAssets() throws {
        let assets = """
        {"background": {"path": "assets/bg.webp", "focus": [0.2, 0.8], "opacity": 0.6},
         "texture": {"path": "assets/texture.png", "opacity": 0.3},
         "decoration": {"path": "assets/deco.png"},
         "vinylDisc": {"path": "assets/disc.png"},
         "preview": "assets/preview.webp"}
        """
        let diagnosis = S.diagnose(S.manifest(["assets": assets]))
        #expect(diagnosis.errors.isEmpty)
        #expect(diagnosis.warnings.isEmpty)
        let manifest = try #require(diagnosis.manifest)
        #expect(manifest.assets == ThemeAssets(
            background: ThemeImageRef(source: .packageFile("assets/bg.webp"), focus: ThemeFocusPoint(x: 0.2, y: 0.8), opacity: 0.6),
            texture: ThemeImageRef(source: .packageFile("assets/texture.png"), opacity: 0.3),
            decoration: ThemeImageRef(source: .packageFile("assets/deco.png")),
            vinylDisc: ThemeImageRef(source: .packageFile("assets/disc.png")),
            preview: .packageFile("assets/preview.webp")
        ))
        #expect(manifest.assets.packageFiles.count == 5)
    }

    @Test func focusAndOpacityProblemsAreWarnings() throws {
        let clamped = S.diagnose(S.manifest([
            "assets": #"{"background": {"path": "assets/bg.webp", "focus": [-1, 1.5], "opacity": 1.5}}"#,
        ]))
        #expect(clamped.errors.isEmpty)
        #expect(clamped.warnings == [
            ThemeWarning(
                code: .valueClamped,
                path: "assets.background.focus",
                detail: "assets.background.focus[0] = -1 超出范围 0–1，App 会钳制为 0。"
            ),
            ThemeWarning(
                code: .valueClamped,
                path: "assets.background.focus",
                detail: "assets.background.focus[1] = 1.5 超出范围 0–1，App 会钳制为 1。"
            ),
            ThemeWarning(
                code: .valueClamped,
                path: "assets.background.opacity",
                detail: "assets.background.opacity = 1.5 超出范围 0–1，App 会钳制为 1。"
            ),
        ])
        let background = try #require(clamped.manifest?.assets.background)
        #expect(background.focus == ThemeFocusPoint(x: 0, y: 1))
        #expect(background.opacity == 1)

        for focus in [#""center""#, "[0.5]", "[true, 0.5]", "[0.5, 0.5, 0.5]", "null", "[1e400, 0]"] {
            let diagnosis = S.diagnose(S.manifest([
                "assets": #"{"background": {"path": "assets/bg.webp", "focus": \#(focus)}}"#,
            ]))
            #expect(diagnosis.warnings == [
                ThemeWarning(
                    code: .invalidOptionalValue,
                    path: "assets.background.focus",
                    detail: "assets.background.focus 必须是两个 0–1 之间的数字 [x, y]，App 会使用默认值 [0.5, 0.5]。"
                ),
            ], "focus = \(focus)")
            #expect(diagnosis.manifest?.assets.background?.focus == .center)
        }
    }

    @Test func slotStructureProblems() {
        let diagnosis = S.diagnose(S.manifest([
            "assets": """
            {"texture": {"path": "assets/t.png", "focus": [0, 0]},
             "decoration": {"path": "assets/d.png", "opacity": 0.5},
             "icon": "assets/icon.png",
             "background": "assets/bg.webp",
             "vinylDisc": {},
             "preview": 1}
            """,
        ]))
        #expect(diagnosis.errors == [
            invalid("assets.background 必须是对象，例如 {\"path\": \"assets/background.png\"}。"),
            invalid("assets.vinylDisc.path 缺失或不是字符串。"),
            invalid("assets.preview 必须是字符串路径，例如 \"assets/preview.webp\"。"),
        ])
        #expect(diagnosis.warnings == [
            ThemeWarning(
                code: .unknownField,
                path: "assets.texture.focus",
                detail: "assets.texture.focus 不是 v1 定义的字段（texture 只支持 path / opacity），App 会忽略。"
            ),
            ThemeWarning(
                code: .unknownField,
                path: "assets.decoration.opacity",
                detail: "assets.decoration.opacity 不是 v1 定义的字段（decoration 只支持 path），App 会忽略。"
            ),
            ThemeWarning(
                code: .unknownField,
                path: "assets.icon",
                detail: "assets.icon 不是 v1 支持的资源槽位（background / texture / decoration / vinylDisc / preview），App 会忽略。"
            ),
        ])
        #expect(S.diagnose(S.manifest(["assets": "[]"])).errors == [invalid("assets 必须是 JSON 对象。")])
    }

    @Test(arguments: [
        "../x.png", "assets/../x.png", "/assets/x.png", "images/x.png", "assets\\\\x.png", "assets/", "assets//x.png",
        "assets/./x.png", "C:/assets/x.png", "", "x.png", "Assets/x.png",
    ])
    func unsafeAssetPathsAreRejected(_ path: String) {
        let diagnosis = S.diagnose(S.manifest(["assets": "{\"decoration\": {\"path\": \"\(path)\"}}"]))
        #expect(diagnosis.errors.map(\.code) == [.unsafePath])
        #expect(diagnosis.manifest == nil)
    }

    @Test func unsafePathDetail() {
        let diagnosis = S.diagnose(S.manifest(["assets": #"{"preview": "../x.png"}"#]))
        #expect(diagnosis.errors == [
            ThemeImportError(code: .unsafePath, detail: "assets.preview 的路径 \"../x.png\" 包含 .. 段（路径穿越）。"),
        ])
    }
}
