import SwiftUI

/// Apple 天气标识与法律说明链接（FR-WX-01：凡显示天气数据的地方都要有，缺了会被审核拒绝）。
///
/// 用法：在显示天气的卡片 / 页面里放一个 `WeatherAttributionView()`。它读环境里的 `WeatherStore`，出现时取一次来源标识
/// （之后在内存里复用）；还没取到或取失败时显示 `WeatherAttributionInfo.fallback` 的服务名文字与法律说明链接。
/// 标识图按浅 / 深色取 `combinedMarkLightURL` / `combinedMarkDarkURL`，加载失败时也显示服务名文字。
/// 视觉高约 14 pt（随 Dynamic Type 缩放）；整个视图是一个打开法律说明页的链接，触控区域补到 44 pt，不改变布局高度。
struct WeatherAttributionView: View {
    @Environment(WeatherStore.self) private var weather
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme
    @ScaledMetric(relativeTo: .caption2) private var markHeight: CGFloat = 14

    var body: some View {
        let attribution = weather.attribution ?? .fallback
        let touchPadding = max(0, (44 - markHeight) / 2)
        Link(destination: attribution.legalPageURL) {
            HStack(spacing: 6) {
                mark(for: attribution)
                Text("法律说明")
                    .themedFont(.caption2)
                    .underline()
            }
            .foregroundStyle(theme.colors.textSecondary)
            .frame(minHeight: markHeight)
            // 触控区域补到 44 pt，再用负边距收回，布局高度不变。
            .padding(.vertical, touchPadding)
            .contentShape(Rectangle())
            .padding(.vertical, -touchPadding)
        }
        .accessibilityLabel(Text("天气数据来源：\(attribution.serviceName)，法律说明"))
        .accessibilityHint(Text("打开天气数据的法律说明网页"))
        .task { await weather.loadAttribution() }
    }

    @ViewBuilder
    private func mark(for attribution: WeatherAttributionInfo) -> some View {
        if let url = colorScheme == .dark ? attribution.combinedMarkDarkURL : attribution.combinedMarkLightURL {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image
                        .resizable()
                        .scaledToFit()
                        .frame(height: markHeight)
                } else if phase.error != nil {
                    serviceName(attribution)
                } else {
                    Color.clear.frame(width: markHeight * 4, height: markHeight)
                }
            }
        } else {
            serviceName(attribution)
        }
    }

    private func serviceName(_ attribution: WeatherAttributionInfo) -> some View {
        Text(verbatim: attribution.serviceName)
            .themedFont(.caption2, weight: .semibold)
    }
}
