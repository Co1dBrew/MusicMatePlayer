import MusicMateCore
import SwiftUI
import UIKit
import WidgetKit

// 天气与音乐小组件（PRD FR-WX-13）的界面。本目录（MusicMateShared/）同时编进小组件扩展（MusicMateWidgets）与 App：
// App 只在调试预览页（`Features/Debug/WeatherWidgetPreviewScreen.swift`，仅 DEBUG_PANEL）与单测里用到。
// 显示什么文字、点按去哪由 Core 的 `WeatherWidgetContent` 决定，这里只管排版与图片。
// 尺寸由调用方传入：扩展读 `@Environment(\.widgetFamily)`，App 里设不了它。

/// 小组件一个时刻的展示数据：显示什么（``WeatherWidgetContent/State``）与读好的图。图读不到为 nil：插图换成渐变底色，
/// Apple 天气标识换成文字（``WeatherWidgetContent/attributionFallbackText``）。
nonisolated struct WeatherWidgetDisplay {
    var state: WeatherWidgetContent.State
    /// 插图（主屏幕两种用）。
    var artwork: UIImage?
    /// Apple 天气标识，浅色外观用（深色字）。
    var attributionMarkLight: UIImage?
    /// Apple 天气标识，深色外观用（浅色字）。
    var attributionMarkDark: UIImage?

    /// 从 App Group 容器读图（布局见 `WeatherWidgetSnapshot` 的“文件”一节），`states` 每项一份、顺序相同。
    /// 同名插图只读一次（时间线上相邻几小时常是同一张，共用一个 `UIImage`）；没有容器时图都为 nil。
    nonisolated static func load(_ states: [WeatherWidgetContent.State], containerURL: URL?) -> [WeatherWidgetDisplay] {
        guard let containerURL else { return states.map { WeatherWidgetDisplay(state: $0) } }
        func image(at url: URL) -> UIImage? {
            UIImage(contentsOfFile: url.path(percentEncoded: false))
        }
        let markLight = image(at: WeatherWidgetSnapshot.attributionMarkFileURL(darkAppearance: false, in: containerURL))
        let markDark = image(at: WeatherWidgetSnapshot.attributionMarkFileURL(darkAppearance: true, in: containerURL))
        var artworks: [String: UIImage?] = [:]
        return states.map { state in
            let name = state.artworkName
            let artwork: UIImage?
            if let cached = artworks[name] {
                artwork = cached
            } else {
                artwork = image(at: WeatherWidgetSnapshot.artworkFileURL(named: name, in: containerURL))
                artworks[name] = artwork
            }
            return WeatherWidgetDisplay(
                state: state, artwork: artwork, attributionMarkLight: markLight, attributionMarkDark: markDark
            )
        }
    }
}

extension WeatherWidgetContent.Family {
    /// 6.9 英寸 iPhone 上的大小（pt）：App 内预览页与单测按它画（小组件里由系统给尺寸）。
    var referenceSize: CGSize {
        switch self {
        case .small: CGSize(width: 170, height: 170)
        case .medium: CGSize(width: 364, height: 170)
        case .circular: CGSize(width: 72, height: 72)
        case .rectangular: CGSize(width: 172, height: 76)
        }
    }
}

/// 天气与音乐小组件的界面，四种尺寸。挂了容器底色（`containerBackground(for: .widget)`，App 里不显示）与点按深链（`widgetURL`）；
/// 插图画在内容里（配置里 `contentMarginsDisabled()`，铺满整个小组件），文字的边距自己留。
/// 动态字体最大到 xxLarge，再大的字号由 `minimumScaleFactor` 缩小，不溢出。
struct WeatherWidgetView: View {
    let display: WeatherWidgetDisplay
    let family: WeatherWidgetContent.Family

    var body: some View {
        let content = WeatherWidgetContent(state: display.state, family: family)
        layout(content)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .widgetURL(content.tapURL)
            .containerBackground(for: .widget) {
                containerBackground
            }
    }

    @ViewBuilder
    private func layout(_ content: WeatherWidgetContent) -> some View {
        switch family {
        case .small: WeatherWidgetSmallLayout(content: content, display: display)
        case .medium: WeatherWidgetMediumLayout(content: content, display: display)
        case .circular: WeatherWidgetCircularLayout(content: content)
        case .rectangular: WeatherWidgetRectangularLayout(content: content)
        }
    }

    @ViewBuilder
    private var containerBackground: some View {
        switch family {
        case .small, .medium: WeatherWidgetFallbackBackground()
        case .circular: AccessoryWidgetBackground()
        case .rectangular: Color.clear
        }
    }
}

// MARK: - 主屏幕

/// 小尺寸：插图（居中裁成 1:1，PRD 9A.2）+ 情境名 + 播放符号；不显示温度等数值（R14）。
private struct WeatherWidgetSmallLayout: View {
    let content: WeatherWidgetContent
    let display: WeatherWidgetDisplay

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            WeatherWidgetArtwork(image: display.artwork)
            WeatherWidgetScrim(startPoint: .bottom, endPoint: .top)
            Group {
                if content.hasWeather {
                    HStack(spacing: 6) {
                        Text(content.headline)
                            .font(.title3.weight(.semibold))
                        Spacer(minLength: 0)
                        if content.showsPlaySymbol {
                            Image(systemName: "play.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.tint)
                                .widgetAccentable()
                        }
                    }
                } else {
                    WeatherWidgetMessage(content: content)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(14)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(content.accessibilityLabel))
    }
}

/// 中尺寸：插图 + 温度、天气 + “播放 · 情境” + Apple 天气标识与“法律说明”（R14）。文字在左边（插图的叠字区），主体在右上。
private struct WeatherWidgetMediumLayout: View {
    let content: WeatherWidgetContent
    let display: WeatherWidgetDisplay

    var body: some View {
        ZStack(alignment: .topLeading) {
            WeatherWidgetArtwork(image: display.artwork)
            WeatherWidgetScrim(startPoint: .leading, endPoint: .trailing)
            VStack(alignment: .leading, spacing: 8) {
                Group {
                    if content.hasWeather {
                        weatherInfo
                    } else {
                        WeatherWidgetMessage(content: content)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(content.accessibilityLabel))
                if content.showsAttribution {
                    WeatherWidgetAttribution(display: display)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var weatherInfo: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(content.headline)
                    .font(.system(.title, design: .rounded, weight: .semibold))
                if let detail = content.detail {
                    Text(detail)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 6)
            if let action = content.actionText {
                Label(action, systemImage: "play.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(.tint))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// 没有天气时（主屏幕两种）：标题“天气与音乐”+ 说明。
private struct WeatherWidgetMessage: View {
    let content: WeatherWidgetContent

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(content.headline)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let detail = content.detail {
                Text(detail)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(3)
            }
        }
    }
}

/// Apple 天气标识（按深浅色取图，读不到时显示文字）与“法律说明”链接（打开 App 的法律说明深链）。
private struct WeatherWidgetAttribution: View {
    let display: WeatherWidgetDisplay
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 8) {
            if let mark = colorScheme == .dark ? display.attributionMarkDark : display.attributionMarkLight {
                Image(uiImage: mark)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 13)
            } else {
                Text(verbatim: WeatherWidgetContent.attributionFallbackText)
                    .font(.caption2.weight(.semibold))
            }
            Link(destination: WeatherWidgetContent.legalLinkURL) {
                Text(WeatherWidgetContent.legalLinkTitle)
                    .font(.caption2)
                    .underline()
            }
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(WeatherWidgetContent.attributionAccessibilityLabel))
    }
}

/// 插图铺满、居中裁切；读不到时用渐变底色。
private struct WeatherWidgetArtwork: View {
    let image: UIImage?

    var body: some View {
        if let image {
            // Color.clear 占满给定的大小，插图按比例铺满后居中裁切（不会把外层撑大）。
            Color.clear
                .overlay {
                    Image(uiImage: image)
                        .resizable()
                        .widgetAccentedRenderingMode(.desaturated)
                        .scaledToFill()
                }
                .clipped()
                .accessibilityHidden(true)
        } else {
            WeatherWidgetFallbackBackground()
        }
    }
}

/// 叠在插图上、衬文字的渐变：系统背景色（浅色白、深色黑）从文字一侧渐隐，深浅色下文字都看得清。
private struct WeatherWidgetScrim: View {
    let startPoint: UnitPoint
    let endPoint: UnitPoint

    var body: some View {
        let base = Color(uiColor: .systemBackground)
        LinearGradient(
            stops: [
                .init(color: base.opacity(0.9), location: 0),
                .init(color: base.opacity(0.6), location: 0.45),
                .init(color: base.opacity(0), location: 0.9),
            ],
            startPoint: startPoint,
            endPoint: endPoint
        )
        .accessibilityHidden(true)
    }
}

/// 插图读不到时的底色（也是主屏幕两种的容器底色）：蓝灰渐变。
private struct WeatherWidgetFallbackBackground: View {
    var body: some View {
        LinearGradient(
            colors: [Color(red: 0.56, green: 0.68, blue: 0.82), Color(red: 0.28, green: 0.37, blue: 0.53)],
            startPoint: .topTrailing,
            endPoint: .bottomLeading
        )
    }
}

// MARK: - 锁屏

/// 锁屏圆形：情境图标 + 情境名（不显示数值，R14）。
private struct WeatherWidgetCircularLayout: View {
    let content: WeatherWidgetContent

    var body: some View {
        VStack(spacing: 2) {
            if let symbol = content.symbolName {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                    .widgetAccentable()
            }
            Text(content.headline)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(content.accessibilityLabel))
    }
}

/// 锁屏矩形：情境图标 + 情境名 + “点按播放”（不显示数值，R14）。
private struct WeatherWidgetRectangularLayout: View {
    let content: WeatherWidgetContent

    var body: some View {
        HStack(spacing: 8) {
            if let symbol = content.symbolName {
                Image(systemName: symbol)
                    .font(.title2.weight(.semibold))
                    .widgetAccentable()
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(content.headline)
                    .font(.headline)
                    .lineLimit(1)
                    .widgetAccentable()
                if let detail = content.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .minimumScaleFactor(0.6)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(content.accessibilityLabel))
    }
}
