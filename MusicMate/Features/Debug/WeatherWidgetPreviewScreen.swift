#if DEBUG_PANEL
import MusicMateCore
import SwiftUI
import UIKit

/// 小组件预览（截图钩子 `-MMDemoScreen widgetPreview[:<类别>[:night]]` / `widgetPreview:noLocation`，见 `AppDemoScreen`）：
/// 把天气与音乐小组件（FR-WX-13）的四种尺寸按真实大小（6.9 英寸 iPhone）排开，界面与小组件扩展是同一份
/// （`MusicMateShared/WeatherWidgetViews.swift`）。主屏幕两种浅色、深色各一份；锁屏两种放在深色底上模拟锁屏。
///
/// 数据读 App 刚写进 App Group 的文件（与小组件读同一份，取时间线上现在显示的那一项）；拿不到容器或文件时
/// 用内存里现算的 `WeatherWidgetSnapshot`（插图从 App 资源读，没有 Apple 天气标识图）。每两秒重读一次（App 取到来源标识后会再写一次）。
struct WeatherWidgetPreviewScreen: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    @State private var preview: Preview?

    private struct Preview {
        var display: WeatherWidgetDisplay
        /// 数据从哪来（显示在标题下）。
        var source: String
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                if let preview {
                    HStack(spacing: 12) {
                        homeScreenWidget(.small, preview.display, colorScheme: .light)
                        homeScreenWidget(.small, preview.display, colorScheme: .dark)
                    }
                    homeScreenWidget(.medium, preview.display, colorScheme: .light)
                    homeScreenWidget(.medium, preview.display, colorScheme: .dark)
                    lockScreen(preview.display)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(16)
        }
        .task { await reloadPeriodically() }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("小组件预览")
                    .font(.title2.weight(.bold))
                Text(preview?.source ?? "正在读取…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("关闭")
        }
    }

    private func homeScreenWidget(
        _ family: WeatherWidgetContent.Family, _ display: WeatherWidgetDisplay, colorScheme: ColorScheme
    ) -> some View {
        let size = family.referenceSize
        return WeatherWidgetView(display: display, family: family)
            .frame(width: size.width, height: size.height)
            .background(Color(uiColor: .systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .environment(\.colorScheme, colorScheme)
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
    }

    /// 锁屏两种：深色底模拟锁屏，圆形垫一层半透明圆（系统的 `AccessoryWidgetBackground` 在 App 里不显示）。
    private func lockScreen(_ display: WeatherWidgetDisplay) -> some View {
        let circular = WeatherWidgetContent.Family.circular.referenceSize
        let rectangular = WeatherWidgetContent.Family.rectangular.referenceSize
        return HStack(spacing: 16) {
            WeatherWidgetView(display: display, family: .circular)
                .frame(width: circular.width, height: circular.height)
                .background(Circle().fill(.white.opacity(0.18)))
            WeatherWidgetView(display: display, family: .rectangular)
                .frame(width: rectangular.width, height: rectangular.height)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.16, green: 0.2, blue: 0.34), Color(red: 0.05, green: 0.06, blue: 0.12)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        )
        .environment(\.colorScheme, .dark)
    }

    private func reloadPeriodically() async {
        while !Task.isCancelled {
            await environment.weatherWidgets.waitUntilIdle()
            preview = loadPreview(now: .now)
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func loadPreview(now: Date) -> Preview {
        if let container = AppGroup.current?.containerURL(),
           let data = try? Data(contentsOf: WeatherWidgetSnapshot.fileURL(in: container)),
           let snapshot = try? WeatherWidgetSnapshot(jsonData: data) {
            let state = Self.currentState(WeatherWidgetContent.timeline(for: snapshot, now: now), now: now)
            let display = WeatherWidgetDisplay.load([state], containerURL: container).first ?? WeatherWidgetDisplay(state: state)
            let time = snapshot.generatedAt.formatted(date: .omitted, time: .standard)
            return Preview(display: display, source: "App Group 里的 \(WeatherWidgetSnapshot.fileName)（\(time) 写入）")
        }
        let source = BundleWidgetArtworkSource()
        let input = WeatherWidgetInput(state: environment.weather.state, attribution: environment.weather.attribution)
        let snapshot = input.map {
            WeatherWidgetFileWriter.makeSnapshot($0, availableArtwork: source.availableArtworkNames(), now: now)
        }
        let state = Self.currentState(WeatherWidgetContent.timeline(for: snapshot, now: now), now: now)
        let artwork = source.pngData(named: state.artworkName, maxPixelSize: WeatherWidgetFileWriter.artworkMaxPixelSize)
            .flatMap(UIImage.init(data:))
        return Preview(display: WeatherWidgetDisplay(state: state, artwork: artwork), source: "内存里现算（App Group 不可用）")
    }

    /// 时间线上 `now` 显示的那一项：开始时间不晚于 `now` 的最后一项。
    private static func currentState(_ items: [WeatherWidgetContent.TimelineItem], now: Date) -> WeatherWidgetContent.State {
        items.last { $0.date <= now }?.state ?? items.first?.state ?? .unavailable
    }
}
#endif
