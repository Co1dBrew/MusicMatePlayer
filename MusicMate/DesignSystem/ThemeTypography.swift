import MusicMateCore
import SwiftUI
import UIKit

/// 主题字体用的文字样式，与系统 Dynamic Type 文字样式一一对应。
nonisolated enum ThemeTextStyle: CaseIterable, Sendable {
    case largeTitle
    case title
    case title2
    case title3
    case headline
    case body
    case callout
    case subheadline
    case footnote
    case caption
    case caption2

    /// 系统默认文字大小（Dynamic Type 为 `.large`）时的字号，pt。
    var baseSize: CGFloat {
        switch self {
        case .largeTitle: 34
        case .title: 28
        case .title2: 22
        case .title3: 20
        case .headline: 17
        case .body: 17
        case .callout: 16
        case .subheadline: 15
        case .footnote: 13
        case .caption: 12
        case .caption2: 11
        }
    }

    /// 用来按 Dynamic Type 缩放的系统文字样式。
    var uiTextStyle: UIFont.TextStyle {
        switch self {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .body: .body
        case .callout: .callout
        case .subheadline: .subheadline
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        }
    }

    /// 标题类样式用主题的 titleWeight，其余用 bodyWeight。
    var isTitle: Bool {
        switch self {
        case .largeTitle, .title, .title2, .title3, .headline: true
        case .body, .callout, .subheadline, .footnote, .caption, .caption2: false
        }
    }

    /// 主题与控件都没有指定字重时的系统默认字重。
    var defaultWeight: Font.Weight {
        self == .headline ? .semibold : .regular
    }
}

/// 主题字体：只用系统字体，叠加 design、字重、fontScale 与字距；字号按 Dynamic Type 缩放。
nonisolated struct ThemeTypography: Equatable, Sendable {
    let design: Font.Design
    /// 叠加在 Dynamic Type 之上的缩放（已夹到 `TypographyTokens.fontScaleRange`）。
    let fontScale: Double
    /// nil = 由控件决定。
    let titleWeight: Font.Weight?
    let bodyWeight: Font.Weight?
    /// 字距（pt），用 `.tracking`。
    let tracking: CGFloat

    init(_ tokens: TypographyTokens) {
        design = switch tokens.fontDesign {
        case .default: .default
        case .serif: .serif
        case .rounded: .rounded
        case .monospaced: .monospaced
        }
        let range = TypographyTokens.fontScaleRange
        fontScale = min(max(tokens.fontScale, range.lowerBound), range.upperBound)
        titleWeight = tokens.titleWeight.map(Self.fontWeight)
        bodyWeight = tokens.bodyWeight.map(Self.fontWeight)
        tracking = tokens.letterSpacing
    }

    /// 字号：样式的基准字号 × fontScale，再用 `UIFontMetrics` 按 Dynamic Type 缩放。
    func pointSize(_ style: ThemeTextStyle, dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        return UIFontMetrics(forTextStyle: style.uiTextStyle)
            .scaledValue(for: style.baseSize * fontScale, compatibleWith: traits)
    }

    /// 字重：主题声明了对应字重（titleWeight / bodyWeight）时用主题的，否则用控件给的 `preferred`，再否则用样式默认字重。
    func weight(_ style: ThemeTextStyle, preferred: Font.Weight? = nil) -> Font.Weight {
        (style.isTitle ? titleWeight : bodyWeight) ?? preferred ?? style.defaultWeight
    }

    func font(_ style: ThemeTextStyle, weight preferred: Font.Weight? = nil, dynamicTypeSize: DynamicTypeSize) -> Font {
        .system(size: pointSize(style, dynamicTypeSize: dynamicTypeSize), weight: weight(style, preferred: preferred), design: design)
    }

    private static func fontWeight(_ weight: ThemeFontWeight) -> Font.Weight {
        switch weight {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        }
    }
}

extension View {
    /// 一次应用主题字体与字距，字号随 Dynamic Type 变化重算。
    /// `weight` 是控件自己的默认字重：主题声明了对应字重（titleWeight / bodyWeight）时以主题为准。
    func themedFont(_ style: ThemeTextStyle, weight: Font.Weight? = nil) -> some View {
        modifier(ThemedFontModifier(style: style, weight: weight))
    }
}

private struct ThemedFontModifier: ViewModifier {
    let style: ThemeTextStyle
    let weight: Font.Weight?

    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content
            .font(theme.typography.font(style, weight: weight, dynamicTypeSize: dynamicTypeSize))
            .tracking(theme.typography.tracking)
    }
}

#Preview("主题字体") {
    ScrollView {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(ThemeTextStyle.allCases, id: \.self) { style in
                Text(verbatim: "\(style) 文字示例").themedFont(style)
            }
        }
        .padding()
    }
    .environment(\.theme, .preview(BuiltInThemes.paper, mode: .light))
}
