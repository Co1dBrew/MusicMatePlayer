import Foundation

// MARK: - 公开接口

/// 解析并规范化后的 manifest，以及 manifest 层面的警告。
///
/// 可读性（对比度回退）的警告不在这里：拿到结果后调用 `ThemeValidator.checkReadability(_:)`，
/// 得到回退后的 manifest 与 `contrastFallback` / `contrastUnresolved` 警告。
public struct ParsedManifest: Sendable, Hashable {
    public var manifest: ThemeManifest
    public var warnings: [ThemeWarning]

    public init(manifest: ThemeManifest, warnings: [ThemeWarning] = []) {
        self.manifest = manifest
        self.warnings = warnings
    }
}

/// manifest.json 的解析与校验。
///
/// 规则与 `tools/themekit.py` 的 `parse_manifest_bytes` + `_ManifestChecker` 一一对应（同样的输入得到同样的错误码、
/// 警告码与规范化结果）。资源文件是否存在、图片格式与像素等包级检查不在这里。
public enum ThemeManifestParser {
    /// 同一个 manifest 最多报告几条 embeddedURL 错误（themekit 不设上限；这里防止恶意 manifest 生成大量长路径文本）。
    static let maxReportedURLErrors = 20

    /// 解析 manifest.json 的原始字节（可带 UTF-8 BOM）。有任何错误时抛出第一个错误（与 themekit 报告的顺序相同）。
    /// - Parameter allowReservedID: 内置主题用：允许 `app.musicmate.` 前缀（id 的长度与格式仍然检查）。
    public static func parse(
        _ data: Data,
        appVersion: SemanticVersion,
        allowReservedID: Bool = false
    ) throws(ThemeImportError) -> ParsedManifest {
        let diagnosis = diagnose(data, appVersion: appVersion, allowReservedID: allowReservedID, includeReadability: false)
        if let first = diagnosis.errors.first {
            throw first
        }
        guard let manifest = diagnosis.manifest else {
            throw ThemeImportError(code: .manifestInvalid)
        }
        return ParsedManifest(manifest: manifest, warnings: diagnosis.warnings)
    }
}

// MARK: - 完整诊断（与 themekit 的报告逐项对应，供测试与工具使用）

struct ManifestDiagnosis: Sendable {
    var errors: [ThemeImportError] = []
    var warnings: [ThemeWarning] = []
    /// 没有任何错误时才有。
    var manifest: ThemeManifest?
    /// schemaVersion 不比 App 新、其余字段已按 v1 检查过（themekit 的 run() 返回非 None）。
    var checkedAsV1 = false
    var appearance: ThemeAppearance = .auto
    /// tokens 里的合法颜色。
    var tokenColors = PartialThemeColors()
    /// darkTokens 里的合法颜色（只在 appearance 为 auto 时收集）。
    var darkTokenColors = PartialThemeColors()
    var requiredColorsOK = false
    /// assets 里路径格式合法的引用（有其他错误时也有）：包级检查据此核对文件是否存在（themekit 同样照查）。
    var assets = ThemeAssets.empty
    /// 可读性回退（includeReadability 且必填颜色都合法时才计算；有其他错误也照算，与 themekit 一致）。
    var fallbacks: [ContrastFallback] = []

    var errorCodes: Set<ThemeErrorCode> { Set(errors.map(\.code)) }
    var warningCodes: Set<ThemeWarningCode> { Set(warnings.map(\.code)) }
}

extension ThemeManifestParser {
    /// 逐项检查并收集全部错误与警告（parse 只取第一个错误）。
    static func diagnose(
        _ data: Data,
        appVersion: SemanticVersion,
        allowReservedID: Bool = false,
        includeReadability: Bool = true
    ) -> ManifestDiagnosis {
        if data.count > ThemeManifest.maxManifestBytes {
            return invalid("manifest.json 有 \(formatBytes(data.count))，超过上限 256 KB。")
        }
        let raw = [UInt8](data)
        let body: [UInt8] = raw.starts(with: [0xEF, 0xBB, 0xBF]) ? Array(raw.dropFirst(3)) : raw
        if let offset = firstInvalidUTF8Offset(body) {
            return invalid("manifest.json 不是合法的 UTF-8（第 \(offset) 字节附近）。")
        }
        let parsed = Result(catching: { () throws(JSONSyntaxError) -> JSONDocument in
            try StrictJSONParser.parse(body)
        })
        let document: JSONDocument
        switch parsed {
        case .success(let value):
            document = value
        case .failure(let error):
            return invalid(jsonErrorDetail(error.message))
        }
        guard let root = document.root.object else {
            return invalid("manifest.json 顶层必须是 JSON 对象（{ ... }）。")
        }

        var checker = ManifestChecker(root: root, appVersion: appVersion, allowReservedID: allowReservedID)
        let checkedAsV1 = checker.run()
        var diagnosis = ManifestDiagnosis()
        diagnosis.errors = checker.errors
        diagnosis.warnings = checker.warnings
        diagnosis.checkedAsV1 = checkedAsV1
        guard checkedAsV1 else { return diagnosis }
        diagnosis.appearance = checker.appearance
        diagnosis.tokenColors = checker.tokenColors
        diagnosis.darkTokenColors = checker.darkTokenColors
        diagnosis.requiredColorsOK = checker.requiredColorsOK
        diagnosis.assets = checker.assets
        diagnosis.manifest = checker.makeManifest()

        if includeReadability && checker.requiredColorsOK {
            let appearance = checker.appearance
            let declared = ThemeManifest.declaredColors(
                appearance: appearance,
                tokens: checker.tokenColors,
                darkTokens: checker.darkTokenColors
            )
            let darkTokenRoles = Set(checker.darkTokenColors.declaredRoles)
            for mode in appearance.declaredModes {
                guard let colors = mode == .light ? declared.light : declared.dark else { continue }
                diagnosis.fallbacks += ThemeValidator.evaluate(mode: mode, declared: colors).fallbacks
            }
            diagnosis.warnings += ThemeValidator.makeWarnings(for: diagnosis.fallbacks) { fallback in
                fallback.mode == .dark && appearance == .auto && darkTokenRoles.contains(fallback.role)
            }
        }
        return diagnosis
    }

    private static func invalid(_ detail: String) -> ManifestDiagnosis {
        var diagnosis = ManifestDiagnosis()
        diagnosis.errors = [ThemeImportError(code: .manifestInvalid, detail: detail)]
        return diagnosis
    }

    /// StrictJSONParser 的错误 → themekit 风格的文案。
    static func jsonErrorDetail(_ message: String) -> String {
        if message.hasPrefix("键 ") {
            return "manifest.json 中\(message)。"
        }
        if let colon = message.firstIndex(of: "：") {
            let position = message[..<colon]
            let reason = message[message.index(after: colon)...]
            if reason.hasPrefix("含有不成对的") {
                return "manifest.json 在\(position)处\(reason)。"
            }
            return "manifest.json 不是合法 JSON：\(position)，\(reason)。"
        }
        return "manifest.json 不是合法 JSON：\(message)。"
    }

    /// 第一个非法 UTF-8 序列的起始字节偏移（与 Python `UnicodeDecodeError.start` 一致）；合法时为 nil。
    static func firstInvalidUTF8Offset(_ bytes: [UInt8]) -> Int? {
        var index = 0
        let count = bytes.count
        while index < count {
            let lead = bytes[index]
            if lead < 0x80 {
                index += 1
                continue
            }
            let continuationCount: Int
            var firstRange: ClosedRange<UInt8> = 0x80...0xBF
            switch lead {
            case 0xC2...0xDF: continuationCount = 1
            case 0xE0: continuationCount = 2; firstRange = 0xA0...0xBF
            case 0xE1...0xEC, 0xEE...0xEF: continuationCount = 2
            case 0xED: continuationCount = 2; firstRange = 0x80...0x9F
            case 0xF0: continuationCount = 3; firstRange = 0x90...0xBF
            case 0xF1...0xF3: continuationCount = 3
            case 0xF4: continuationCount = 3; firstRange = 0x80...0x8F
            default: return index
            }
            for offset in 1...continuationCount {
                guard index + offset < count else { return index }
                let range: ClosedRange<UInt8> = offset == 1 ? firstRange : 0x80...0xBF
                guard range.contains(bytes[index + offset]) else { return index }
            }
            index += continuationCount + 1
        }
        return nil
    }

    /// 与 themekit `format_bytes` 一致。
    static func formatBytes(_ count: Int) -> String {
        if count < 1024 {
            return "\(count) B"
        }
        if count < 1024 * 1024 {
            return String(format: "%.1f KB", Double(count) / 1024)
        }
        return String(format: "%.2f MB", Double(count) / 1_048_576)
    }

    /// 与 themekit `_fmt_num` 一致（浮点数保留最多 4 位小数并去掉末尾的 0）。
    static func fmtNum(_ value: Double) -> String {
        var text = String(format: "%.4f", value)
        while text.hasSuffix("0") {
            text.removeLast()
        }
        if text.hasSuffix(".") {
            text.removeLast()
        }
        return text.isEmpty || text == "-0" ? "0" : text
    }

    static func fmtNum(_ number: JSONNumber) -> String {
        number.isInteger ? number.pythonText : fmtNum(number.value)
    }

    /// 字符串的 `_show`（JSON 引号转义，超过 60 个标量截断）。
    static func showString(_ text: String) -> String {
        PythonJSONText.show { $0.appendQuoted(text) }
    }

    /// Python `str.strip()` 会去掉的空白字符。
    static func isPythonWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x1C...0x1F, 0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
            true
        default:
            false
        }
    }

    /// `[a-z0-9]+(\.[a-z0-9-]+){2,}` 的完整匹配（只认 ASCII）。
    static func isValidIDFormat(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        let segments = bytes.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        guard segments.count >= 3 else { return false }
        for (index, segment) in segments.enumerated() {
            guard !segment.isEmpty else { return false }
            for byte in segment {
                let isLetterOrDigit = (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte)
                guard isLetterOrDigit || (index > 0 && byte == UInt8(ascii: "-")) else { return false }
            }
        }
        return true
    }

    /// 不区分大小写的保留前缀判断（与 Python `id.lower().startswith(...)` 一致）。
    static func hasReservedPrefix(_ id: String) -> Bool {
        id.lowercased().utf8.starts(with: ThemeManifest.reservedIDPrefix.utf8)
    }

    static func choices<Value: CaseIterable & RawRepresentable>(_ type: Value.Type) -> String
    where Value.RawValue == String {
        Value.allCases.map(\.rawValue).joined(separator: " / ")
    }
}

extension CaseIterable where Self: RawRepresentable, Self.RawValue == String {
    /// 按 Unicode 标量逐个比较取值（不做规范等价，与 Python 的 `==` / `in` 一致）。
    static func exact(_ text: String) -> Self? {
        allCases.first { $0.rawValue.isExactly(text) }
    }
}

// MARK: - 逐字段检查（对应 themekit `_ManifestChecker`）

struct ManifestChecker {
    static let rootFields = [
        "schemaVersion", "id", "name", "author", "description", "version", "minAppVersion",
        "layoutId", "appearance", "tokens", "darkTokens", "assets", "motionPreset", "motion",
        "dynamicArtworkColors", "suggestedAppIconId",
    ]
    static let numberTokenKeys = [
        "fontScale", "letterSpacing", "cornerRadius", "artworkRadius", "borderWidth",
        "shadowRadius", "shadowOpacity", "spacing", "artworkScale",
    ]
    static let enumTokenKeys = ["fontDesign", "titleWeight", "bodyWeight", "miniPlayerStyle"]
    static let tokenKeys = ThemeColorRole.allCases.map(\.rawValue) + numberTokenKeys + enumTokenKeys
    static let motionKeys = ["intensity", "duration"]

    let root: JSONObject
    let appVersion: SemanticVersion
    let allowReservedID: Bool

    private(set) var errors: [ThemeImportError] = []
    private(set) var warnings: [ThemeWarning] = []

    // 规范化结果
    private(set) var id: String?
    private(set) var name: String?
    private(set) var author: String?
    private(set) var description: String?
    private(set) var version: SemanticVersion?
    private(set) var minAppVersion: SemanticVersion?
    private(set) var layoutId: ThemeLayoutID = .classic
    private(set) var appearance: ThemeAppearance = .auto
    private(set) var typography = TypographyTokens.default
    private(set) var shape = ShapeTokens.default
    private(set) var motion = MotionTokens.default
    private(set) var dynamicArtworkColors = false
    private(set) var suggestedAppIconId: String?
    private(set) var assets = ThemeAssets.empty
    private(set) var tokenColors = PartialThemeColors()
    private(set) var darkTokenColors = PartialThemeColors()
    private(set) var requiredColorsOK = false

    init(root: JSONObject, appVersion: SemanticVersion, allowReservedID: Bool) {
        self.root = root
        self.appVersion = appVersion
        self.allowReservedID = allowReservedID
    }

    private mutating func error(_ code: ThemeErrorCode, _ detail: String) {
        errors.append(ThemeImportError(code: code, detail: detail))
    }

    private mutating func warn(_ code: ThemeWarningCode, _ detail: String, path: String) {
        warnings.append(ThemeWarning(code: code, path: path, detail: detail))
    }

    /// 返回 false 表示 schemaVersion 比 App 支持的新：其余字段不再按 v1 解释。
    mutating func run() -> Bool {
        if let schema = root["schemaVersion"] {
            if let number = schema.number, number.isInteger {
                if number.value < 1 {
                    error(.manifestInvalid, "schemaVersion 必须 ≥ 1，当前为 \(number.pythonText)。")
                } else if number.value > Double(ThemeManifest.supportedSchemaVersion) {
                    error(
                        .unsupportedSchemaVersion,
                        "schemaVersion = \(number.pythonText)，App 只支持 \(ThemeManifest.supportedSchemaVersion)。这个主题需要更新版本的 App。"
                    )
                    return false
                }
            } else {
                error(.manifestInvalid, "schemaVersion 必须是整数 1（不要写成 1.0 或 \"1\"），当前为 \(schema.preview)。")
            }
        } else {
            error(.manifestInvalid, "缺少必填字段 schemaVersion（v1 主题写 1）。")
        }

        checkEmbeddedURLs()
        checkIdentity()
        checkPresentation()
        checkTokens()
        checkDarkTokens()
        checkAssets()
        for key in root.keys where !Self.rootFields.contains(where: { $0.isExactly(key) }) {
            warn(.unknownField, "根字段 “\(key)” 不是 v1 定义的字段，App 会忽略（兼容风险）。", path: key)
        }
        return true
    }

    /// 没有任何错误时得到规范化的 manifest。
    func makeManifest() -> ThemeManifest? {
        guard errors.isEmpty, let id, let name, let version else { return nil }
        let colors = ThemeManifest.declaredColors(appearance: appearance, tokens: tokenColors, darkTokens: darkTokenColors)
        return ThemeManifest(
            id: id,
            name: name,
            author: author,
            description: description,
            version: version,
            minAppVersion: minAppVersion,
            layoutId: layoutId,
            appearance: appearance,
            lightColors: colors.light,
            darkColors: colors.dark,
            typography: typography,
            shape: shape,
            motion: motion,
            dynamicArtworkColors: dynamicArtworkColors,
            suggestedAppIconId: suggestedAppIconId,
            assets: assets
        )
    }

    // MARK: 内嵌 URL（值与键名都查，对应 `_walk_strings`）

    private enum WalkItem {
        case value(node: Int, path: Int)
        case key(String, path: Int)
    }

    private enum PathComponent {
        case member(String)
        case element(Int)
    }

    private struct PathEntry {
        let parent: Int
        let component: PathComponent
    }

    private mutating func checkEmbeddedURLs() {
        let nodes = root.document.nodes
        // 0 号是根（空路径）；路径文本只在报错时才拼。
        var entries = [PathEntry(parent: -1, component: .element(0))]
        var stack: [WalkItem] = []
        for member in root.members.reversed() {
            entries.append(PathEntry(parent: 0, component: .member(member.key)))
            stack.append(.value(node: member.value, path: entries.count - 1))
            stack.append(.key(member.key, path: entries.count - 1))
        }
        var reported = 0
        while let item = stack.popLast() {
            let text: String
            let pathID: Int
            let isKey: Bool
            switch item {
            case .key(let key, let path):
                text = key
                pathID = path
                isKey = true
            case .value(let index, let path):
                switch nodes[index] {
                case .string(let value):
                    text = value
                    pathID = path
                    isKey = false
                case .object(let members):
                    for member in members.reversed() {
                        entries.append(PathEntry(parent: path, component: .member(member.key)))
                        stack.append(.value(node: member.value, path: entries.count - 1))
                        stack.append(.key(member.key, path: entries.count - 1))
                    }
                    continue
                case .array(let elements):
                    for (offset, element) in elements.enumerated().reversed() {
                        entries.append(PathEntry(parent: path, component: .element(offset)))
                        stack.append(.value(node: element, path: entries.count - 1))
                    }
                    continue
                case .number, .bool, .null:
                    continue
                }
            }
            let scalars = Array(text.unicodeScalars)
            guard let match = EmbeddedURLDetector.firstMatch(in: scalars) else { continue }
            reported += 1
            guard reported <= ThemeManifestParser.maxReportedURLErrors else { return }
            let path = Self.pathText(pathID, entries) + (isKey ? "（键名）" : "")
            let lower = max(0, match.lowerBound - 10)
            let upper = min(scalars.count, match.upperBound + 30)
            let excerpt = String(String.UnicodeScalarView(scalars[lower..<upper]))
            error(.embeddedURL, "\(path) 包含 URL（“…\(excerpt)…”）。主题包不允许内嵌任何网址，作者主页等信息也不能写。")
        }
    }

    /// 与 `_walk_strings` 的路径写法一致：成员 `a.b`（父路径为空时只写键名），数组元素 `a[0]`。
    private static func pathText(_ id: Int, _ entries: [PathEntry]) -> String {
        var chain: [PathComponent] = []
        var cursor = id
        while cursor > 0 {
            chain.append(entries[cursor].component)
            cursor = entries[cursor].parent
        }
        var path = ""
        for component in chain.reversed() {
            switch component {
            case .member(let key):
                path = path.isEmpty ? key : path + "." + key
            case .element(let offset):
                path += "[\(offset)]"
            }
        }
        return path
    }

    // MARK: 身份字段

    private mutating func checkIdentity() {
        if let value = root["id"] {
            if let text = value.string {
                let length = text.unicodeScalars.count
                if ThemeManifestParser.hasReservedPrefix(text) && !allowReservedID {
                    error(.reservedId, "id “\(text)” 使用了保留前缀 app.musicmate.（只给内置主题用），请换成你自己的反向域名。")
                } else if length > ThemeManifest.maxIDLength {
                    error(.manifestInvalid, "id 有 \(length) 个字符，超过上限 \(ThemeManifest.maxIDLength)。")
                } else if !ThemeManifestParser.isValidIDFormat(text) {
                    error(
                        .manifestInvalid,
                        "id “\(text)” 格式不对：只能用小写字母、数字、- 和 .，至少三段，例如 com.yourname.theme.noir。"
                    )
                } else {
                    id = text
                }
            } else {
                error(.manifestInvalid, "id 必须是字符串。")
            }
        } else {
            error(.manifestInvalid, "缺少必填字段 id（反向域名，例如 com.yourname.theme.noir）。")
        }

        if let value = root["name"] {
            if let text = value.string, !text.unicodeScalars.allSatisfy(ThemeManifestParser.isPythonWhitespace) {
                let length = text.unicodeScalars.count
                if length > ThemeManifest.maxNameLength {
                    error(.manifestInvalid, "name 有 \(length) 个字符，超过上限 \(ThemeManifest.maxNameLength)（按 Unicode 标量计数）。")
                } else {
                    name = text
                }
            } else {
                error(.manifestInvalid, "name 必须是非空字符串。")
            }
        } else {
            error(.manifestInvalid, "缺少必填字段 name（1–40 个字符）。")
        }

        author = optionalText("author", limit: ThemeManifest.maxAuthorLength)
        description = optionalText("description", limit: ThemeManifest.maxDescriptionLength)

        if let value = root["version"] {
            if let text = value.string, let parsed = SemanticVersion(text) {
                version = parsed
            } else {
                error(.manifestInvalid, "version = \(value.preview) 格式不对，必须是 主版本.次版本.修订号（例如 1.0.0）。")
            }
        } else {
            error(.manifestInvalid, "缺少必填字段 version（主版本.次版本.修订号，例如 1.0.0）。")
        }

        if let value = root["minAppVersion"] {
            if let text = value.string, let parsed = SemanticVersion(text) {
                minAppVersion = parsed
                if parsed > appVersion {
                    error(.appVersionTooLow, "主题要求 App ≥ \(text)，当前 App 版本是 \(appVersion)。")
                }
            } else {
                error(.manifestInvalid, "minAppVersion = \(value.preview) 格式不对，必须是 主版本.次版本.修订号（例如 1.0.0）。")
            }
        }
    }

    private mutating func optionalText(_ key: String, limit: Int) -> String? {
        guard let value = root[key] else { return nil }
        guard let text = value.string else {
            warn(.invalidOptionalValue, "\(key) 必须是字符串，App 会忽略它。", path: key)
            return nil
        }
        let length = text.unicodeScalars.count
        if length > limit {
            warn(.invalidOptionalValue, "\(key) 有 \(length) 个字符，超过上限 \(limit)（按 Unicode 标量计数），App 会忽略它。", path: key)
            return nil
        }
        return text
    }

    // MARK: 布局、外观、动效、图标

    private mutating func checkPresentation() {
        if let value = root["layoutId"] {
            if let text = value.string, let layout = ThemeLayoutID.exact(text) {
                layoutId = layout
            } else {
                layoutId = .classic
                warn(
                    .unknownLayoutId,
                    "layoutId = \(value.preview) 不是 1.0 提供的布局（\(ThemeManifestParser.choices(ThemeLayoutID.self))），App 会回退为 classic。",
                    path: "layoutId"
                )
            }
        }
        appearance = enumValue(root, "appearance", default: ThemeAppearance.auto, prefix: "") ?? .auto
        let preset = enumValue(root, "motionPreset", default: MotionPreset.subtle, prefix: "") ?? .subtle

        var intensity = MotionTokens.default.intensity
        var duration = MotionTokens.default.duration
        if let value = root["motion"] {
            if let object = value.object {
                intensity = number(object, "intensity", MotionTokens.intensityRange, default: intensity, prefix: "motion")
                duration = number(object, "duration", MotionTokens.durationRange, default: duration, prefix: "motion")
                for key in object.keys where !Self.motionKeys.contains(where: { $0.isExactly(key) }) {
                    warn(.unknownField, "motion.\(key) 不是 v1 定义的字段，App 会忽略。", path: "motion." + key)
                }
            } else {
                warn(
                    .invalidOptionalValue,
                    "motion 必须是对象（{\"intensity\": 0.5, \"duration\": 0.35}），App 会忽略它。",
                    path: "motion"
                )
            }
        }
        motion = MotionTokens(preset: preset, intensity: intensity, duration: duration)

        if let value = root["dynamicArtworkColors"] {
            if let flag = value.bool {
                dynamicArtworkColors = flag
            } else {
                dynamicArtworkColors = false
                warn(.invalidOptionalValue, "dynamicArtworkColors 必须是 true 或 false，App 会按 false 处理。", path: "dynamicArtworkColors")
            }
        }

        if let value = root["suggestedAppIconId"] {
            // 字符串原样保留（不是预置图标也能显示“建议图标”）；不是字符串时为 nil。
            suggestedAppIconId = value.string
            let isPreset = value.string.map { icon in
                ThemeManifest.presetAppIconIDs.contains { $0.isExactly(icon) }
            } ?? false
            if !isPreset {
                let presets = ThemeManifest.presetAppIconIDs.joined(separator: " / ")
                warn(
                    .unknownAppIconId,
                    "suggestedAppIconId = \(value.preview) 不是预置图标（\(presets)）。主题照常可用，但开启“图标跟随主题”时App 不会切换图标，并会提示用户。",
                    path: "suggestedAppIconId"
                )
            }
        }
    }

    // MARK: tokens / darkTokens

    private mutating func checkTokens() {
        guard let value = root["tokens"] else {
            error(.manifestInvalid, "缺少必填字段 tokens（颜色、字体、形状 Token 对象）。")
            return
        }
        guard let tokens = value.object else {
            error(.manifestInvalid, "tokens 必须是 JSON 对象。")
            return
        }

        requiredColorsOK = true
        for role in ThemeColorRole.required {
            let path = "tokens." + role.rawValue
            if let item = tokens[role.rawValue] {
                if let text = item.string, let color = RGBAColor(hex: text) {
                    tokenColors[role] = color
                } else {
                    error(.invalidToken, "\(path) = \(item.preview) 不是合法颜色（#RRGGBB 或 #RRGGBBAA）。")
                    requiredColorsOK = false
                }
            } else {
                error(.missingRequiredToken, "缺少必填颜色 \(path)。")
                requiredColorsOK = false
            }
        }
        for role in ThemeColorRole.optional {
            guard let item = tokens[role.rawValue] else { continue }
            let path = "tokens." + role.rawValue
            if let text = item.string, let color = RGBAColor(hex: text) {
                tokenColors[role] = color
            } else {
                let fallback = role == .onAccent ? "黑/白中与 accent 对比度更高者" : "默认主题同模式的值"
                warn(.invalidOptionalValue, "\(path) = \(item.preview) 不是合法颜色，App 会忽略并使用\(fallback)。", path: path)
            }
        }

        // 数值 Token（顺序与 themekit NUMBER_TOKENS 相同）
        let base = (typography: TypographyTokens.default, shape: ShapeTokens.default)
        typography.fontScale = number(tokens, "fontScale", TypographyTokens.fontScaleRange, default: base.typography.fontScale, prefix: "tokens")
        typography.letterSpacing = number(tokens, "letterSpacing", TypographyTokens.letterSpacingRange, default: base.typography.letterSpacing, prefix: "tokens")
        shape.cornerRadius = number(tokens, "cornerRadius", ShapeTokens.cornerRadiusRange, default: base.shape.cornerRadius, prefix: "tokens")
        shape.artworkRadius = number(tokens, "artworkRadius", ShapeTokens.artworkRadiusRange, default: base.shape.artworkRadius, prefix: "tokens")
        shape.borderWidth = number(tokens, "borderWidth", ShapeTokens.borderWidthRange, default: base.shape.borderWidth, prefix: "tokens")
        shape.shadowRadius = number(tokens, "shadowRadius", ShapeTokens.shadowRadiusRange, default: base.shape.shadowRadius, prefix: "tokens")
        shape.shadowOpacity = number(tokens, "shadowOpacity", ShapeTokens.shadowOpacityRange, default: base.shape.shadowOpacity, prefix: "tokens")
        shape.spacing = number(tokens, "spacing", ShapeTokens.spacingRange, default: base.shape.spacing, prefix: "tokens")
        shape.artworkScale = number(tokens, "artworkScale", ShapeTokens.artworkScaleRange, default: base.shape.artworkScale, prefix: "tokens")

        // 枚举 Token（顺序与 themekit ENUM_TOKENS 相同）
        typography.fontDesign = enumValue(tokens, "fontDesign", default: ThemeFontDesign.default, prefix: "tokens") ?? .default
        typography.titleWeight = enumValue(tokens, "titleWeight", default: ThemeFontWeight?.none, prefix: "tokens")
        typography.bodyWeight = enumValue(tokens, "bodyWeight", default: ThemeFontWeight?.none, prefix: "tokens")
        shape.miniPlayerStyle = enumValue(tokens, "miniPlayerStyle", default: MiniPlayerStyle.floating, prefix: "tokens") ?? .floating

        for key in tokens.keys where !Self.tokenKeys.contains(where: { $0.isExactly(key) }) {
            warn(.unknownField, "tokens.\(key) 不是 v1 定义的 Token，App 会忽略（兼容风险）。", path: "tokens." + key)
        }
    }

    private mutating func checkDarkTokens() {
        guard let value = root["darkTokens"] else { return }
        guard let dark = value.object else {
            warn(.invalidOptionalValue, "darkTokens 必须是 JSON 对象，App 会忽略它。", path: "darkTokens")
            return
        }
        guard appearance == .auto else {
            warn(
                .darkTokensIgnored,
                "appearance 为 \(appearance.rawValue)，darkTokens 只在 auto 时作为深色覆盖值，App 会忽略它。",
                path: "darkTokens"
            )
            return
        }
        for (key, item) in dark.entries {
            let path = "darkTokens." + key
            if let role = ThemeColorRole.exact(key) {
                if let text = item.string, let color = RGBAColor(hex: text) {
                    darkTokenColors[role] = color
                } else {
                    warn(
                        .invalidOptionalValue,
                        "\(path) = \(item.preview) 不是合法颜色，App 会忽略，深色模式沿用 tokens.\(key)（未声明则用默认值）。",
                        path: path
                    )
                }
            } else if Self.tokenKeys.contains(where: { $0.isExactly(key) }) {
                warn(
                    .invalidOptionalValue,
                    "darkTokens 只接受颜色键；\(key) 会被忽略（字体与形状只在 tokens 里写，两种模式共用）。",
                    path: path
                )
            } else {
                warn(.unknownField, "\(path) 不是 v1 定义的 Token，App 会忽略（兼容风险）。", path: path)
            }
        }
    }

    // MARK: assets（结构与路径格式；文件是否存在、是否合法图片属于包级检查）

    private static func allowedAssetKeys(_ slot: ThemeAssetSlot) -> [String] {
        switch slot {
        case .background: ["path", "focus", "opacity"]
        case .texture: ["path", "opacity"]
        case .decoration, .vinylDisc: ["path"]
        case .preview: []
        }
    }

    private mutating func checkAssets() {
        guard let value = root["assets"] else { return }
        guard let object = value.object else {
            error(.manifestInvalid, "assets 必须是 JSON 对象。")
            return
        }
        var result = ThemeAssets()
        for (slotName, spec) in object.entries {
            let path = "assets." + slotName
            guard let slot = ThemeAssetSlot.exact(slotName) else {
                warn(
                    .unknownField,
                    "\(path) 不是 v1 支持的资源槽位（\(ThemeManifestParser.choices(ThemeAssetSlot.self))），App 会忽略。",
                    path: path
                )
                continue
            }
            let file: String
            var focus = ThemeFocusPoint.center
            var opacity = 1.0
            if slot == .preview {
                guard let text = spec.string else {
                    error(.manifestInvalid, "assets.preview 必须是字符串路径，例如 \"assets/preview.webp\"。")
                    continue
                }
                file = text
            } else {
                guard let specObject = spec.object else {
                    error(.manifestInvalid, "\(path) 必须是对象，例如 {\"path\": \"assets/\(slotName).png\"}。")
                    continue
                }
                let allowed = Self.allowedAssetKeys(slot)
                for key in specObject.keys where !allowed.contains(where: { $0.isExactly(key) }) {
                    warn(
                        .unknownField,
                        "\(path).\(key) 不是 v1 定义的字段（\(slotName) 只支持 \(allowed.joined(separator: " / "))），App 会忽略。",
                        path: path + "." + key
                    )
                }
                guard let text = specObject["path"]?.string else {
                    error(.manifestInvalid, "\(path).path 缺失或不是字符串。")
                    continue
                }
                file = text
                if allowed.contains("focus") {
                    focus = focusPoint(specObject, prefix: path)
                }
                if allowed.contains("opacity") {
                    opacity = number(specObject, "opacity", ThemeImageRef.opacityRange, default: 1.0, prefix: path)
                }
            }
            if let problem = ThemePathRules.assetPathProblem(file) {
                error(.unsafePath, "\(path) 的路径 \(ThemeManifestParser.showString(file)) \(problem)。")
                continue
            }
            let source = ThemeImageSource.packageFile(file)
            switch slot {
            case .background: result.background = ThemeImageRef(source: source, focus: focus, opacity: opacity)
            case .texture: result.texture = ThemeImageRef(source: source, opacity: opacity)
            case .decoration: result.decoration = ThemeImageRef(source: source)
            case .vinylDisc: result.vinylDisc = ThemeImageRef(source: source)
            case .preview: result.preview = source
            }
        }
        assets = result
    }

    private mutating func focusPoint(_ spec: JSONObject, prefix: String) -> ThemeFocusPoint {
        let path = prefix + ".focus"
        guard let value = spec["focus"] else { return .center }
        guard let items = value.array, items.count == 2,
              let x = items[0].number, x.isFiniteNumber,
              let y = items[1].number, y.isFiniteNumber
        else {
            warn(.invalidOptionalValue, "\(path) 必须是两个 0–1 之间的数字 [x, y]，App 会使用默认值 [0.5, 0.5]。", path: path)
            return .center
        }
        var coordinates: [Double] = []
        for (offset, number) in [x, y].enumerated() {
            if number.value < 0 || number.value > 1 {
                let clamped = min(max(number.value, 0), 1)
                warn(
                    .valueClamped,
                    "\(path)[\(offset)] = \(ThemeManifestParser.fmtNum(number)) 超出范围 0–1，App 会钳制为 \(ThemeManifestParser.fmtNum(clamped))。",
                    path: path
                )
                coordinates.append(clamped)
            } else {
                coordinates.append(number.value)
            }
        }
        return ThemeFocusPoint(x: coordinates[0], y: coordinates[1])
    }

    // MARK: 通用：数值与枚举

    private mutating func number(
        _ object: JSONObject,
        _ key: String,
        _ range: ClosedRange<Double>,
        default fallback: Double,
        prefix: String
    ) -> Double {
        let path = prefix + "." + key
        guard let value = object[key] else { return fallback }
        guard let number = value.number, number.isFiniteNumber else {
            warn(
                .invalidOptionalValue,
                "\(path) = \(value.preview) 不是数字，App 会忽略并使用默认值 \(ThemeManifestParser.fmtNum(fallback))。",
                path: path
            )
            return fallback
        }
        if number.value < range.lowerBound || number.value > range.upperBound {
            let clamped = min(max(number.value, range.lowerBound), range.upperBound)
            let lower = ThemeManifestParser.fmtNum(range.lowerBound)
            let upper = ThemeManifestParser.fmtNum(range.upperBound)
            warn(
                .valueClamped,
                "\(path) = \(ThemeManifestParser.fmtNum(number)) 超出范围 \(lower)–\(upper)，App 会钳制为 \(ThemeManifestParser.fmtNum(clamped))。",
                path: path
            )
            return clamped
        }
        return number.value
    }

    private mutating func enumValue<Value: CaseIterable & RawRepresentable>(
        _ object: JSONObject,
        _ key: String,
        default fallback: Value?,
        prefix: String
    ) -> Value? where Value.RawValue == String {
        let path = prefix.isEmpty ? key : prefix + "." + key
        guard let value = object[key] else { return fallback }
        if let text = value.string, let match = Value.exact(text) {
            return match
        }
        let fallbackText = fallback.map { "默认值 \($0.rawValue)" } ?? "App 默认样式"
        warn(
            .invalidOptionalValue,
            "\(path) = \(value.preview) 不是可选值（\(ThemeManifestParser.choices(Value.self))），App 会忽略并使用\(fallbackText)。",
            path: path
        )
        return fallback
    }
}

// MARK: - 内嵌 URL 检测

/// 与 themekit `URL_PATTERN`（IGNORECASE + search）等价的线性扫描：
/// `[a-z][a-z0-9+.\-]*://` 或 `(?<![a-z0-9])(?:data:(?:[a-z]+/[a-z0-9.+\-]+)?[;,]|javascript:|vbscript:)`。
enum EmbeddedURLDetector {
    private static let schemeSeparator = Array("://".utf8)
    private static let javascript = Array("javascript:".utf8)
    private static let vbscript = Array("vbscript:".utf8)
    private static let data = Array("data:".utf8)

    /// 第一个匹配的标量范围（与 Python `search` 的最左匹配相同）。
    static func firstMatch(in scalars: [Unicode.Scalar]) -> Range<Int>? {
        let folded = scalars.map(fold)
        let count = folded.count
        guard folded.contains(UInt8(ascii: ":")) else { return nil }
        // runEnd[p]：从 p 起第一个不是 [a-z0-9+.-] 的位置
        var runEnd = [Int](repeating: count, count: count + 1)
        var position = count - 1
        while position >= 0 {
            runEnd[position] = isSchemeCharacter(folded[position]) ? runEnd[position + 1] : position
            position -= 1
        }
        for start in 0..<count where isLetter(folded[start]) {
            let schemeEnd = runEnd[start]
            if matches(folded, at: schemeEnd, schemeSeparator) {
                return start..<(schemeEnd + schemeSeparator.count)
            }
            if start > 0 && isLetterOrDigit(folded[start - 1]) {
                continue
            }
            if matches(folded, at: start, javascript) {
                return start..<(start + javascript.count)
            }
            if matches(folded, at: start, vbscript) {
                return start..<(start + vbscript.count)
            }
            if matches(folded, at: start, data) {
                let afterColon = start + data.count
                var typeEnd = afterColon
                while typeEnd < count && isLetter(folded[typeEnd]) {
                    typeEnd += 1
                }
                if typeEnd > afterColon && typeEnd < count && folded[typeEnd] == UInt8(ascii: "/") {
                    let subtypeEnd = runEnd[typeEnd + 1]
                    if subtypeEnd > typeEnd + 1 && subtypeEnd < count && isDelimiter(folded[subtypeEnd]) {
                        return start..<(subtypeEnd + 1)
                    }
                }
                if afterColon < count && isDelimiter(folded[afterColon]) {
                    return start..<(afterColon + 1)
                }
            }
        }
        return nil
    }

    /// Python 正则 IGNORECASE 下的 ASCII 等价：大写转小写；İ/ı → i，ſ → s，K（开尔文符号）→ k；其余非 ASCII → 0。
    private static func fold(_ scalar: Unicode.Scalar) -> UInt8 {
        let value = scalar.value
        if value < 0x80 {
            let byte = UInt8(value)
            return (0x41...0x5A).contains(byte) ? byte | 0x20 : byte
        }
        switch value {
        case 0x130, 0x131: return UInt8(ascii: "i")
        case 0x17F: return UInt8(ascii: "s")
        case 0x212A: return UInt8(ascii: "k")
        default: return 0
        }
    }

    private static func isLetter(_ byte: UInt8) -> Bool { (0x61...0x7A).contains(byte) }

    private static func isLetterOrDigit(_ byte: UInt8) -> Bool { isLetter(byte) || (0x30...0x39).contains(byte) }

    private static func isSchemeCharacter(_ byte: UInt8) -> Bool {
        isLetterOrDigit(byte) || byte == UInt8(ascii: "+") || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "-")
    }

    private static func isDelimiter(_ byte: UInt8) -> Bool { byte == UInt8(ascii: ";") || byte == UInt8(ascii: ",") }

    private static func matches(_ folded: [UInt8], at start: Int, _ literal: [UInt8]) -> Bool {
        guard start + literal.count <= folded.count else { return false }
        for offset in 0..<literal.count where folded[start + offset] != literal[offset] {
            return false
        }
        return true
    }
}
