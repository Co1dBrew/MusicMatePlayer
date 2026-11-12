import Foundation

// 可读性检查与对比度回退：ThemeSpec/README.md 第 5.3 节与附录 C，结果与 tools/themekit.py 的
// resolve_mode_colors + evaluate_readability 一致（同样的颜色得到同样的回退值与对比度，比较时不取整）。

/// 颜色取值来源。
public enum ThemeColorSource: String, Sendable, Hashable, Codable {
    /// manifest 声明的值（tokens；auto 主题的深色模式还包括 darkTokens 的覆盖值）。
    case declared
    /// 没有声明，取默认主题同模式的值（附录 A）。
    case defaultTheme
    /// 没有声明的 onAccent：黑/白中与 accent 对比度更高者。
    case computed
}

/// 对比度不达标时换成了什么。
public enum ContrastFallbackMethod: String, Sendable, Hashable, Codable {
    /// 默认主题同模式的值（它通过该角色的全部检查时才用）。
    case defaultTheme
    /// 默认主题的值也不达标：黑/白中最低对比度更高者（相等取白）。
    case blackOrWhite
}

/// 一条可读性要求：前景对某个下层颜色的最低对比度。
public struct ContrastRequirement: Sendable, Hashable {
    public var backdrop: ThemeColorRole
    public var minimum: Double

    public init(backdrop: ThemeColorRole, minimum: Double) {
        self.backdrop = backdrop
        self.minimum = minimum
    }
}

/// 一次对比度测量。
public struct ContrastMeasurement: Sendable, Hashable {
    /// 对照的下层角色（background / surface / accent）。
    public var backdrop: ThemeColorRole
    /// 实际参与计算的不透明下层颜色（已按附录 C 合成）。
    public var backdropColor: RGBAColor
    /// 对比度，未取整（显示时保留两位小数）。
    public var ratio: Double
    public var minimum: Double

    public var passes: Bool { ratio >= minimum }
}

/// 一次对比度回退。
public struct ContrastFallback: Sendable, Hashable {
    public var mode: ThemeColorMode
    public var role: ThemeColorRole
    public var originalColor: RGBAColor
    public var originalSource: ThemeColorSource
    public var newColor: RGBAColor
    public var method: ContrastFallbackMethod
    /// 回退前不达标的测量（对照角色、对比度、要求）。
    public var failedPairs: [ContrastMeasurement]
    /// 回退前、后该角色全部测量中的最低对比度（未取整）。
    public var minRatioBefore: Double
    public var minRatioAfter: Double
    /// 回退后是否全部达标；false 时另有一条 contrastUnresolved 警告。
    public var resolved: Bool
}

/// `ThemeValidator.checkReadability(_:)` 的结果。
public struct ReadabilityReport: Sendable, Hashable {
    /// 回退后的 manifest：只改写发生了回退的角色，其余保持原样。
    public var manifest: ThemeManifest
    /// 先浅色后深色，每个模式内按 `ThemeValidator.fallbackOrder`。
    public var fallbacks: [ContrastFallback]
    /// 每次回退一条 contrastFallback；回退后仍不达标再加一条 contrastUnresolved（文案与 themekit 一致）。
    public var warnings: [ThemeWarning]

    /// 原样就全部达标（没有任何回退）。
    public var isFullyReadable: Bool { fallbacks.isEmpty }
    /// 有回退后仍不达标的颜色（background 与 surface 明暗差太大）。
    public var hasUnresolvedContrast: Bool { fallbacks.contains { !$0.resolved } }
}

public enum ThemeValidator {
    /// 检查与回退的顺序。后面的检查使用前面回退后的值（例如 onAccent 对照的是回退后的 accent）。
    public static let fallbackOrder: [ThemeColorRole] = [
        .textPrimary, .textSecondary, .accent, .progress, .danger, .onAccent,
    ]

    /// 前景角色的可读性要求；不在 `fallbackOrder` 里的角色没有要求。
    public static func requirements(for role: ThemeColorRole) -> [ContrastRequirement] {
        switch role {
        case .textPrimary:
            [ContrastRequirement(backdrop: .background, minimum: 4.5), ContrastRequirement(backdrop: .surface, minimum: 4.5)]
        case .textSecondary:
            [ContrastRequirement(backdrop: .background, minimum: 3.0), ContrastRequirement(backdrop: .surface, minimum: 3.0)]
        case .accent, .progress, .danger:
            [ContrastRequirement(backdrop: .background, minimum: 3.0)]
        case .onAccent:
            [ContrastRequirement(backdrop: .accent, minimum: 4.5)]
        case .background, .surface, .surfaceSecondary, .separator:
            []
        }
    }

    /// 逐个已声明模式（先浅后深）检查对比度，不达标的前景颜色按 默认主题值 → 黑/白 回退。
    ///
    /// 没有声明颜色的模式不检查（App 在那个模式整套使用默认主题颜色）。
    /// 警告路径：auto 主题深色模式里，与浅色值不同的颜色记为来自 darkTokens（manifest 已把 darkTokens 合并进
    /// darkColors，无法区分“darkTokens 写了与 tokens 相同的值”的情况；导入流程里的 `ThemeManifestParser.diagnose`
    /// 知道确切来源）。
    public static func checkReadability(_ manifest: ThemeManifest) -> ReadabilityReport {
        var adjusted = manifest
        var fallbacks: [ContrastFallback] = []
        for mode in manifest.appearance.declaredModes {
            guard let declared = manifest.declaredColors(for: mode) else { continue }
            let evaluation = evaluate(mode: mode, declared: declared)
            guard !evaluation.fallbacks.isEmpty else { continue }
            var updated = declared
            for fallback in evaluation.fallbacks {
                updated[fallback.role] = fallback.newColor
            }
            switch mode {
            case .light: adjusted.lightColors = updated
            case .dark: adjusted.darkColors = updated
            }
            fallbacks += evaluation.fallbacks
        }
        let warnings = makeWarnings(for: fallbacks) { fallback in
            fallback.mode == .dark && manifest.appearance == .auto && fallback.originalSource == .declared
                && manifest.darkColors?[fallback.role] != manifest.lightColors?[fallback.role]
        }
        return ReadabilityReport(manifest: adjusted, fallbacks: fallbacks, warnings: warnings)
    }

    // MARK: - 计算（对应 themekit resolve_mode_colors + evaluate_readability）

    struct ModeEvaluation: Sendable {
        /// 补齐并回退后的完整颜色。
        var colors: ThemeColors
        var sources: [ThemeColorRole: ThemeColorSource]
        var fallbacks: [ContrastFallback]
    }

    /// 某个模式：已声明颜色 → 补齐（默认主题值 / 计算 onAccent）→ 按顺序检查并回退。
    static func evaluate(mode: ThemeColorMode, declared: PartialThemeColors) -> ModeEvaluation {
        let defaults = DefaultTheme.colors(for: mode)
        var current = defaults
        var sources: [ThemeColorRole: ThemeColorSource] = [:]
        for role in ThemeColorRole.allCases {
            if let value = declared[role] {
                current[role] = value
                sources[role] = .declared
            } else {
                sources[role] = role == .onAccent ? .computed : .defaultTheme
            }
        }
        // 附录 C：带 alpha 的 background 先合成到模式底色（浅色白、深色黑），surface 再合成到 background 上。
        let base: RGBAColor = mode == .light ? .white : .black
        let background = current.background.composited(over: base)
        let surface = current.surface.composited(over: background)

        func measure(_ role: ThemeColorRole, _ color: RGBAColor) -> [ContrastMeasurement] {
            requirements(for: role).map { requirement in
                let backdrop: RGBAColor
                switch requirement.backdrop {
                case .background: backdrop = background
                case .surface: backdrop = surface
                default: backdrop = current.accent.composited(over: background)
                }
                return ContrastMeasurement(
                    backdrop: requirement.backdrop,
                    backdropColor: backdrop,
                    ratio: RGBAColor.contrastRatio(foreground: color, over: backdrop),
                    minimum: requirement.minimum
                )
            }
        }

        func lowestRatio(_ measurements: [ContrastMeasurement]) -> Double {
            measurements.reduce(Double.infinity) { min($0, $1.ratio) }
        }

        func blackOrWhite(_ role: ThemeColorRole) -> RGBAColor {
            var best = RGBAColor.white
            var bestRatio = -1.0
            for candidate in [RGBAColor.white, RGBAColor.black] {  // 相等时取白色
                let ratio = lowestRatio(measure(role, candidate))
                if ratio > bestRatio {
                    best = candidate
                    bestRatio = ratio
                }
            }
            return best
        }

        var fallbacks: [ContrastFallback] = []
        for role in fallbackOrder {
            if role == .onAccent && declared.onAccent == nil {
                current.onAccent = blackOrWhite(.onAccent)
            }
            let original = current[role]
            let before = measure(role, original)
            let failed = before.filter { !$0.passes }
            guard !failed.isEmpty else { continue }
            let candidate = defaults[role]
            let replacement: RGBAColor
            let method: ContrastFallbackMethod
            if measure(role, candidate).allSatisfy(\.passes) {
                replacement = candidate
                method = .defaultTheme
            } else {
                replacement = blackOrWhite(role)
                method = .blackOrWhite
            }
            current[role] = replacement
            let after = measure(role, replacement)
            fallbacks.append(ContrastFallback(
                mode: mode,
                role: role,
                originalColor: original,
                originalSource: sources[role] ?? .declared,
                newColor: replacement,
                method: method,
                failedPairs: failed,
                minRatioBefore: lowestRatio(before),
                minRatioAfter: lowestRatio(after),
                resolved: after.allSatisfy(\.passes)
            ))
        }
        return ModeEvaluation(colors: current, sources: sources, fallbacks: fallbacks)
    }

    /// contrastFallback / contrastUnresolved 警告，文案与 themekit `_check_theme` 一致。
    /// - Parameter fromDarkTokens: 这个回退的原值是否来自 darkTokens（决定警告路径与“（darkTokens）”标注）。
    static func makeWarnings(
        for fallbacks: [ContrastFallback],
        fromDarkTokens: (ContrastFallback) -> Bool
    ) -> [ThemeWarning] {
        var warnings: [ThemeWarning] = []
        for fallback in fallbacks {
            let role = fallback.role.rawValue
            let mode = fallback.mode.label
            let isDarkToken = fromDarkTokens(fallback)
            let failed = fallback.failedPairs.map { pair in
                "与 \(pair.backdrop.rawValue) \(String(format: "%.2f", pair.ratio)):1（要求 ≥ \(String(format: "%.1f", pair.minimum))）"
            }.joined(separator: "，")
            let sourceNote: String
            if isDarkToken {
                sourceNote = "（darkTokens）"
            } else {
                switch fallback.originalSource {
                case .declared: sourceNote = ""
                case .defaultTheme: sourceNote = "（未声明，默认主题值）"
                case .computed: sourceNote = "（自动计算）"
                }
            }
            let how = fallback.method == .defaultTheme ? "默认主题同模式的值" : "黑/白中对比度更高者"
            let after = String(format: "%.2f", fallback.minRatioAfter)
            let from = fallback.originalColor.hexString
            let to = fallback.newColor.hexString
            warnings.append(ThemeWarning(
                code: .contrastFallback,
                path: (isDarkToken ? "darkTokens." : "tokens.") + role,
                detail: "\(mode)模式 \(role) \(from)\(sourceNote) \(failed)，App 会回退为 \(to)（\(how)），回退后最低对比度 \(after):1。"
            ))
            if !fallback.resolved {
                warnings.append(ThemeWarning(
                    code: .contrastUnresolved,
                    path: "tokens." + role,
                    detail: "\(mode)模式 \(role) 回退为 \(to) 后仍不达标（最低 \(after):1）：background 与 surface 明暗差太大，请调整这两个背景色。"
                ))
            }
        }
        return warnings
    }
}

extension ThemeColorMode {
    /// 中文名（警告文案用）。
    var label: String {
        switch self {
        case .light: "浅色"
        case .dark: "深色"
        }
    }
}
