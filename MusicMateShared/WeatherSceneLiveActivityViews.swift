import ActivityKit
import MusicMateCore
import SwiftUI
import UIKit

// 情境播放的实时活动（PRD FR-WX-15）：类型与锁屏横幅、灵动岛的视图。本目录（MusicMateShared/）同时编进小组件扩展与 App：
// 扩展的 `WeatherSceneLiveActivityWidget`（`ActivityConfiguration`）显示它们；App 开始 / 更新 / 结束活动
// （`Services/Weather/WeatherSceneLiveActivityController.swift`），调试预览页（`Features/Debug/WeatherSceneLiveActivityPreviewScreen.swift`，
// 仅 DEBUG_PANEL）画同一份视图。
//
// WeatherKit 标识规则（R14）：显示温度的锁屏横幅与灵动岛展开区同时显示 Apple 天气标识与“法律说明”链接；放不下链接的
// 紧凑 / 最小只放情境图标与名字，不放温度。没有温度时不显示标识区。

/// 情境播放的实时活动。系统按类型名把 App 开始的活动交给扩展里的 `ActivityConfiguration`，发布后不要改名。
/// 情境也放在内容里：换了情境（新的情境流）只更新内容，不用重新开始活动（开始要求 App 在前台）。
nonisolated struct WeatherSceneActivityAttributes: ActivityAttributes, Sendable {
    /// 只放展示用的字符串（ActivityKit 限制内容约 4 KB；每项最多 ``maxTextLength`` 个字符）。
    nonisolated struct ContentState: Codable, Hashable, Sendable {
        /// `WeatherScene.rawValue`。
        var sceneRawValue: String
        /// 情境名（`WeatherScene.displayName`），如“雨天”；灵动岛紧凑区也用它。
        var sceneName: String
        /// 情境图标（SF Symbols 名，`WeatherScene.symbolName`）。
        var symbolName: String
        /// 当前温度（``WeatherTemperatureText``），如“14°”；没有天气时为 nil，不显示温度与标识区。
        var temperatureText: String?
        /// 正在播放的歌名；还没有歌（正在挑选）时为 nil。
        var songTitle: String?
        /// 正在播放的歌的艺人名。
        var artistName: String?

        /// 每项最多的字符数，超出的截断（歌名、艺人名可能很长）。
        static let maxTextLength = 80

        init(
            sceneRawValue: String,
            sceneName: String,
            symbolName: String,
            temperatureText: String?,
            songTitle: String?,
            artistName: String?
        ) {
            self.sceneRawValue = Self.clamped(sceneRawValue)
            self.sceneName = Self.clamped(sceneName)
            self.symbolName = Self.clamped(symbolName)
            self.temperatureText = temperatureText.map(Self.clamped)
            self.songTitle = songTitle.map(Self.clamped)
            self.artistName = artistName.map(Self.clamped)
        }

        private static func clamped(_ text: String) -> String {
            text.count > maxTextLength ? String(text.prefix(maxTextLength)) : text
        }
    }

    /// 整体点按：打开 App 的首页天气卡片（`MusicMateDeepLink.weatherHome`）。
    static let tapURL = MusicMateDeepLink.weatherHome.url
}

/// Apple 天气标识图（从 App Group 读，`WeatherWidgetPublisher` 写入，与小组件同一份）；读不到为 nil，显示文字。
nonisolated struct WeatherSceneActivityMarks {
    /// 浅色外观用（深色字）。
    var light: UIImage?
    /// 深色外观用（浅色字）。
    var dark: UIImage?

    /// 没有容器（模拟器构建不签名）时都为 nil。
    static func load(containerURL: URL?) -> WeatherSceneActivityMarks {
        guard let containerURL else { return WeatherSceneActivityMarks() }
        func image(darkAppearance: Bool) -> UIImage? {
            let url = WeatherWidgetSnapshot.attributionMarkFileURL(darkAppearance: darkAppearance, in: containerURL)
            return UIImage(contentsOfFile: url.path(percentEncoded: false))
        }
        return WeatherSceneActivityMarks(light: image(darkAppearance: false), dark: image(darkAppearance: true))
    }
}

/// 锁屏横幅：情境图标与名字、正在播放的歌，右侧温度；有温度时最下面一行 Apple 天气标识与法律链接。
struct WeatherSceneActivityBanner: View {
    let state: WeatherSceneActivityAttributes.ContentState
    let marks: WeatherSceneActivityMarks

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                WeatherSceneActivitySceneIcon(state: state)
                    .font(.title2)
                    .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: state.sceneName)
                        .font(.headline)
                        .lineLimit(1)
                    WeatherSceneActivitySongLine(state: state)
                }
                Spacer(minLength: 8)
                if let temperature = state.temperatureText {
                    WeatherSceneActivityTemperature(text: temperature)
                }
            }
            if state.temperatureText != nil {
                WeatherSceneActivityAttribution(marks: marks)
            }
        }
        .padding(16)
    }
}

/// 灵动岛展开区左侧：情境图标与名字。
struct WeatherSceneActivityExpandedLeading: View {
    let state: WeatherSceneActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 6) {
            WeatherSceneActivitySceneIcon(state: state)
            Text(verbatim: state.sceneName)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.leading, 4)
    }
}

/// 灵动岛展开区右侧：温度（没有天气时空着）。
struct WeatherSceneActivityExpandedTrailing: View {
    let state: WeatherSceneActivityAttributes.ContentState

    var body: some View {
        if let temperature = state.temperatureText {
            WeatherSceneActivityTemperature(text: temperature)
                .padding(.trailing, 4)
        }
    }
}

/// 灵动岛展开区下方：正在播放的歌；有温度时下面一行 Apple 天气标识与法律链接。
struct WeatherSceneActivityExpandedBottom: View {
    let state: WeatherSceneActivityAttributes.ContentState
    let marks: WeatherSceneActivityMarks

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            WeatherSceneActivitySongLine(state: state)
            if state.temperatureText != nil {
                WeatherSceneActivityAttribution(marks: marks)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }
}

/// 情境图标（灵动岛紧凑区左侧与最小，锁屏与展开区也用它）。
struct WeatherSceneActivitySceneIcon: View {
    let state: WeatherSceneActivityAttributes.ContentState

    var body: some View {
        Image(systemName: state.symbolName)
            .symbolRenderingMode(.multicolor)
            .accessibilityLabel(Text(verbatim: state.sceneName))
    }
}

/// 灵动岛紧凑区右侧：情境名（不放温度：这里放不下标识与法律链接）。
struct WeatherSceneActivityCompactName: View {
    let state: WeatherSceneActivityAttributes.ContentState

    var body: some View {
        Text(verbatim: state.sceneName)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(maxWidth: 64)
    }
}

/// 正在播放的歌：“歌名 · 艺人”；还没有歌时“正在挑选下一首”。
private struct WeatherSceneActivitySongLine: View {
    let state: WeatherSceneActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "music.note")
                .accessibilityHidden(true)
            if let title = state.songTitle {
                if let artist = state.artistName, !artist.isEmpty {
                    Text(verbatim: title + " · " + artist)
                } else {
                    Text(verbatim: title)
                }
            } else {
                Text("正在挑选下一首")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

/// 温度（不带单位字母，如“14°”）。
private struct WeatherSceneActivityTemperature: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.title2.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
            .accessibilityLabel(Text("当前温度 \(text)"))
    }
}

/// Apple 天气标识（按深浅色取图，读不到时显示文字）与“法律说明”链接（打开 App 的法律说明深链）。
private struct WeatherSceneActivityAttribution: View {
    let marks: WeatherSceneActivityMarks
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 8) {
            if let mark = colorScheme == .dark ? marks.dark : marks.light {
                Image(uiImage: mark)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 12)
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
