import MusicMateCore
import SwiftUI

/// 天气卡片的外框（首页天气卡片、无位置卡片、占位、“天气与音乐”页顶部共用）：`backdrop`（插图与渐变等）铺满并按主题圆角裁切；
/// 高度随宽度（``WeatherCardMetrics``，宽 / 高夹在 16:9 到 3:1 之间），内容放不下（大字号）时按内容加高；`content` 放在左下角。
struct WeatherCardFrame<Content: View, Backdrop: View>: View {
    private let content: Content
    private let backdrop: Backdrop
    @Environment(\.theme) private var theme
    /// 卡片宽度；量到之前按 ``WeatherCardMetrics/preferredHeight``。
    @State private var width: CGFloat = 0

    init(@ViewBuilder content: () -> Content, @ViewBuilder backdrop: () -> Backdrop) {
        self.content = content()
        self.backdrop = backdrop()
    }

    var body: some View {
        content
            .padding(theme.shape.spacing)
            .frame(
                maxWidth: .infinity,
                minHeight: WeatherCardMetrics.imageHeight(forWidth: width),
                alignment: .bottomLeading
            )
            .background { backdrop }
            .clipShape(RoundedRectangle(cornerRadius: theme.shape.cornerRadius, style: .continuous))
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                width = newWidth
            }
    }
}

/// 天气插图（静态图）：铺满给定区域（`scaledToFill`），裁掉多出的部分；装饰图，不参与无障碍。
/// 深色模式下压暗一层：9A.2 规定浅色 / 深色共用一张图，雪、晴这类浅色插图在深色页面上会太亮，由 App 叠色协调。
struct WeatherArtworkView: View {
    let imageName: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Color.clear
            .overlay {
                Image(imageName)
                    .resizable()
                    .scaledToFill()
            }
            .overlay(Color.black.opacity(colorScheme == .dark ? 0.35 : 0))
            .clipped()
            .accessibilityHidden(true)
    }
}

/// 叠在插图上的半透明渐变（主题 surface 色，左浓右淡）：左下角的文字、按钮与 Apple 天气标识按主题文字色画在上面，
/// 浅色 / 深色模式都清楚；右侧露出插图主体（9A.2：主体在右上方）。
struct WeatherCardScrim: View {
    @Environment(\.theme) private var theme

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: theme.colors.surface.opacity(0.92), location: 0),
                .init(color: theme.colors.surface.opacity(0.78), location: 0.45),
                .init(color: theme.colors.surface.opacity(0), location: 0.85),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
        .accessibilityHidden(true)
    }
}

/// 有天气时的卡片（首页天气卡片、“天气与音乐”页顶部）：插图 + 渐变，左下角城市、天气文字、当前温度、今天最高 / 最低、
/// “播放 · 雨天”（`startWeatherSceneStream(scene)`，开播中小进度、不重复开播）与 Apple 天气标识。
/// - `opensWeatherMusic`（首页）：插图层是推入“天气与音乐”页的 `NavigationLink`；概要文字不接收点按，点它与空白处都落到链接上；
///   播放按钮与标识链接在上层、各自响应，不触发推入。
/// - 无障碍：首页由链接读合并后的描述（“上海，小雨，14°，最高 16° 最低 11°”），页面顶部由概要读；按钮各自有标签。
struct WeatherBanner: View {
    let summary: WeatherCardSummary
    var opensWeatherMusic = false
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.theme) private var theme
    @State private var starter = GuessYouLikeStarter()

    var body: some View {
        WeatherCardFrame {
            VStack(alignment: .leading, spacing: 10) {
                info
                if let scene = summary.scene {
                    playButton(scene)
                }
                WeatherAttributionView()
            }
        } backdrop: {
            if opensWeatherMusic {
                NavigationLink {
                    WeatherMusicView()
                        .extendsToDockedPlayer()
                } label: {
                    artwork
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: summary.accessibilityText()))
                .accessibilityHint(Text("打开天气与音乐"))
            } else {
                artwork
            }
        }
    }

    private var artwork: some View {
        WeatherArtworkView(imageName: summary.imageName())
            .overlay { WeatherCardScrim() }
            .contentShape(Rectangle())
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: summary.cityName)
                .themedFont(.headline, weight: .semibold)
                .foregroundStyle(theme.colors.textPrimary)
            HStack(alignment: .lastTextBaseline, spacing: 10) {
                Text(verbatim: WeatherTemperatureText.string(celsius: summary.temperature))
                    .themedFont(.largeTitle, weight: .semibold)
                    .foregroundStyle(theme.colors.textPrimary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: summary.conditionText)
                        .foregroundStyle(theme.colors.textPrimary)
                    if let highLow = summary.highLowText() {
                        Text(verbatim: highLow)
                            .foregroundStyle(theme.colors.textSecondary)
                    }
                }
                .themedFont(.footnote)
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: summary.accessibilityText()))
        .accessibilityHidden(opensWeatherMusic)
    }

    private func playButton(_ scene: WeatherScene) -> some View {
        let title = WeatherCardSummary.playTitle(for: scene)
        return Button {
            starter.start { environment.startWeatherSceneStream(scene) }
        } label: {
            HStack(spacing: 6) {
                if starter.isStarting {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "play.fill")
                }
                Text(verbatim: title)
            }
        }
        .buttonStyle(.themedPrimary)
        .disabled(starter.isStarting)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityHint(Text("按当前天气的情境连续播放"))
    }
}
