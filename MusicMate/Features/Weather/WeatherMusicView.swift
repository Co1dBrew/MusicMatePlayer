import MusicMateCore
import SwiftUI

/// “天气与音乐”页（1.4 FR-WX-03）：首页天气卡片点空白处推入（推入处挂 `.extendsToDockedPlayer()`）。
/// - 顶部：同首页卡片的 ``WeatherBanner``（插图、概要、“播放 · 雨天”、Apple 天气标识）；没有天气时为“天气暂不可用”与原因；
/// - 未来 12 小时（``WeatherHourlyStrip``，横向）：时间、天气图标（按类别与昼夜）、温度；没有天气时不显示；
/// - 按情境播放：全部 11 个 `WeatherScene`，不管当前天气都能手选，点了 `startWeatherSceneStream(scene)`；当前情境描边并标“现在的天气”；
/// - 天气设置：`router.openSettings(.weather)`（切到设置标签推入“天气与通知”）。
/// - 天气回顾（FR-WX-12）：情境与天气设置之间的一行，推入 ``WeatherRecapView``（本月各情境下有收听的天数、最常听的歌与艺人、亮点条目）。
struct WeatherMusicView: View {
    @Environment(WeatherStore.self) private var weather
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme
    @State private var starter = GuessYouLikeStarter()
    /// 正在开播的情境（显示小进度）。
    @State private var startingScene: WeatherScene?
    #if DEBUG_PANEL
    /// `-MMDemoScreen weatherRecap[:insufficient]`：本页第一次出现时再推入“天气回顾”。
    @State private var showsDemoRecap = false
    @State private var didApplyDemoScreen = false
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                    .padding(.horizontal)
                if let snapshot = weather.snapshot {
                    let hours = WeatherHourlyStrip.entries(from: snapshot.hourly, now: Date())
                    if !hours.isEmpty {
                        hourlySection(hours)
                    }
                }
                scenesSection
                VStack(spacing: 12) {
                    recapEntry
                    settingsEntry
                }
                .padding(.horizontal)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .themedBackground()
        .navigationTitle(Text("天气与音乐"))
        #if DEBUG_PANEL
        .navigationDestination(isPresented: $showsDemoRecap) {
            WeatherRecapView(environment: environment)
                .extendsToDockedPlayer()
        }
        .onAppear {
            guard !didApplyDemoScreen else { return }
            didApplyDemoScreen = true
            if case .weatherRecap? = AppDemoScreen.fromLaunchArguments() { showsDemoRecap = true }
        }
        #endif
    }

    // MARK: 顶部

    @ViewBuilder
    private var header: some View {
        if let snapshot = weather.snapshot {
            WeatherBanner(summary: WeatherCardSummary(
                snapshot: snapshot,
                location: weather.settings.location,
                today: weather.today,
                scene: weather.currentScene
            ))
        } else {
            WeatherCardFrame {
                VStack(alignment: .leading, spacing: 4) {
                    Text("天气暂不可用")
                        .themedFont(.headline, weight: .semibold)
                        .foregroundStyle(theme.colors.textPrimary)
                    Text(unavailableMessage)
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            } backdrop: {
                WeatherArtworkView(imageName: WeatherArtworkName.resolve(category: nil, isDaylight: true))
                    .overlay { WeatherCardScrim() }
            }
        }
    }

    private var unavailableMessage: LocalizedStringKey {
        switch weather.state {
        case .unavailable(.noLocation):
            "还没有设置位置，可以在下面的“天气设置”里选择城市。情境照样可以选来播放。"
        case .idle, .loading:
            "正在获取天气…"
        default:
            "暂时取不到天气，稍后再试。情境照样可以选来播放。"
        }
    }

    // MARK: 未来 12 小时

    private func hourlySection(_ hours: [WeatherHourlyForecast]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ShelfSectionHeader(title: "未来 12 小时")
                .padding(.horizontal)
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(Array(hours.enumerated()), id: \.element.date) { index, hour in
                        hourCell(
                            hour,
                            isNow: index == 0 && Calendar.current.isDate(hour.date, equalTo: Date(), toGranularity: .hour)
                        )
                    }
                }
                .padding(.horizontal, 8)
            }
            .scrollIndicators(.hidden)
            .themedCard(padded: false)
            .padding(.horizontal)
        }
    }

    private func hourCell(_ hour: WeatherHourlyForecast, isNow: Bool) -> some View {
        let time = isNow ? String(localized: "现在") : hour.date.formatted(.dateTime.hour())
        let temperature = WeatherTemperatureText.string(celsius: hour.temperature)
        return VStack(spacing: 8) {
            Text(verbatim: time)
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
            // 多色版的云是白色，浅色卡片上看不清：统一用 accent 分层渲染。
            Image(systemName: hour.category.symbolName(isDaylight: hour.isDaylight))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(theme.colors.accent)
                .themedFont(.title3)
                .frame(height: 28)
            Text(verbatim: temperature)
                .themedFont(.subheadline, weight: .semibold)
                .foregroundStyle(theme.colors.textPrimary)
        }
        .frame(minWidth: 52)
        .padding(.vertical, 12)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(time)，\(hour.category.displayName)，\(temperature)"))
    }

    // MARK: 情境

    private var scenesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            ShelfSectionHeader(title: "按情境播放")
                .padding(.horizontal)
            Text("不管现在是什么天气，都可以选一个情境，按你的喜好连续播放。")
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                ForEach(WeatherScene.allCases, id: \.self) { scene in
                    sceneButton(scene)
                }
            }
            .padding(.horizontal)
        }
    }

    private func sceneButton(_ scene: WeatherScene) -> some View {
        let isCurrent = scene == weather.currentScene
        let isStarting = starter.isStarting && startingScene == scene
        let shape = RoundedRectangle(cornerRadius: theme.shape.cornerRadius, style: .continuous)
        return Button {
            guard !starter.isStarting else { return }
            startingScene = scene
            starter.start { environment.startWeatherSceneStream(scene) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: scene.symbolName)
                    .themedFont(.title3)
                    .foregroundStyle(theme.colors.accent)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: scene.displayName)
                        .themedFont(.subheadline, weight: .semibold)
                        .foregroundStyle(theme.colors.textPrimary)
                    if isCurrent {
                        Text("现在的天气")
                            .themedFont(.caption)
                            .foregroundStyle(theme.colors.accent)
                    }
                }
                Spacer(minLength: 4)
                if isStarting {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "play.fill")
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .themedCard(padded: false)
            .overlay {
                if isCurrent {
                    shape.strokeBorder(theme.colors.accent, lineWidth: 2)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: isCurrent ? String(localized: "\(scene.displayName)，现在的天气") : scene.displayName))
        .accessibilityHint(Text("按这个情境连续播放"))
    }

    // MARK: 天气回顾

    private var recapEntry: some View {
        NavigationLink {
            WeatherRecapView(environment: environment)
                .extendsToDockedPlayer()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "calendar")
                    .foregroundStyle(theme.colors.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("天气回顾")
                        .foregroundStyle(theme.colors.textPrimary)
                    Text("这个月各种天气里你都听了什么")
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .themedFont(.footnote, weight: .semibold)
                    .foregroundStyle(theme.colors.textSecondary)
            }
            .themedFont(.body)
            .frame(maxWidth: .infinity, minHeight: ThemeMetrics.minimumHitSize, alignment: .leading)
            .themedCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("查看本月在各种天气里的收听回顾"))
    }

    // MARK: 天气设置

    private var settingsEntry: some View {
        Button {
            router.openSettings(.weather)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "gearshape")
                    .foregroundStyle(theme.colors.accent)
                Text("天气设置")
                    .foregroundStyle(theme.colors.textPrimary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .themedFont(.footnote, weight: .semibold)
                    .foregroundStyle(theme.colors.textSecondary)
            }
            .themedFont(.body)
            .frame(maxWidth: .infinity, minHeight: ThemeMetrics.minimumHitSize, alignment: .leading)
            .themedCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("在设置里打开天气与通知"))
    }
}
