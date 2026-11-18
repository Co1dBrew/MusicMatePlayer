import MusicMateCore
import SwiftUI

/// 天气回顾（1.4 FR-WX-12，只在 App 内，不做分享图或年度报告）：“天气与音乐”页的“天气回顾”推入（推入处挂 `.extendsToDockedPlayer()`）。
/// 状态见 ``WeatherRecapModel``：
/// - 收听日志没开 → 说明 + “收听日志设置”（同“为你推荐”页本地卡片的入口：在当前导航栈推入 `ListeningLogSettingsView`）；
/// - 本月有天气记录的天数不足 5 天 → “还差 N 天”与 X/5 进度；
/// - 够了 → 这个月的亮点（Core 给的文字，如“最热的那天（11月5日）你在听《…》”），再按情境各一张卡：图标、名字、有收听的天数、
///   播放次数、最常听的歌（对应到资料库时用 `TrackRow`，点按播放，可播性同别处；对应不到时只显示文字）与艺人；
/// - 页底：只在这台设备上统计、不上传、不做分享图的说明，以及 Apple 天气标识与法律说明链接（`WeatherAttributionView`）。
/// 日志开关或内容变了（`changeToken`）、换了数据仓库时随 `.task(id:)` 重新统计；下拉刷新重读日志。
struct WeatherRecapView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.theme) private var theme
    @State private var model: WeatherRecapModel

    init(environment: AppEnvironment) {
        _model = State(initialValue: WeatherRecapModel(environment: environment))
    }

    /// 门槛天数（只用于说明文字；判断以 Core 的结果为准）。
    private static let requiredDays = WeatherRecapConfig().minimumDays

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                content(model.status)
                footer
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .themedBackground()
        .navigationTitle(Text("天气回顾"))
        .task(id: loadKey) { await model.loadIfNeeded(from: environment.repository) }
        .refreshable { await model.refresh(from: environment.repository) }
    }

    private struct LoadKey: Equatable {
        let isLogEnabled: Bool
        let logToken: Int
        let repository: ObjectIdentifier
    }

    private var loadKey: LoadKey {
        LoadKey(
            isLogEnabled: model.recorder.isEnabled,
            logToken: model.recorder.changeToken,
            repository: ObjectIdentifier(environment.repository)
        )
    }

    // MARK: 顶部

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: WeatherRecapText.monthTitle(displayedMonth))
                .themedFont(.title3, weight: .semibold)
                .foregroundStyle(theme.colors.textPrimary)
            Text(summary)
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var displayedMonth: WeatherRecapMonth {
        if case let .ready(content) = model.status { return content.recap.month }
        return model.month
    }

    private var summary: LocalizedStringKey {
        if case let .ready(content) = model.status {
            return "本月有 \(content.recap.daysWithWeather) 天记下了天气，看看不同天气里你都在听什么。"
        }
        return "看看这个月不同天气里你都在听什么。"
    }

    // MARK: 内容

    @ViewBuilder
    private func content(_ status: WeatherRecapModel.Status) -> some View {
        switch status {
        case .logUnavailable:
            WeatherRecapNote(
                systemImage: "exclamationmark.triangle",
                title: "收听日志暂不可用",
                message: "暂时读不到这台设备上的收听日志，天气回顾没法统计，稍后再试。"
            )
        case .logDisabled:
            WeatherRecapNote(
                systemImage: "clock.arrow.circlepath",
                title: "天气回顾需要打开收听日志",
                message: "打开后，在本 App 里播放的歌会连同当时的天气记在这台设备上；本月有 \(Self.requiredDays) 天的天气记录就能看到回顾。"
            ) {
                NavigationLink {
                    ListeningLogSettingsView()
                        .extendsToDockedPlayer()
                } label: {
                    Label("收听日志设置", systemImage: "gearshape")
                        .themedFont(.subheadline, weight: .semibold)
                        .frame(minHeight: ThemeMetrics.minimumHitSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.colors.accent)
                .accessibilityHint(Text("打开收听日志设置页"))
            }
        case .computing:
            progress("正在统计本月的收听…")
        case .loadingLibrary:
            progress("正在读取资料库…")
        case .failed:
            WeatherRecapNote(
                systemImage: "exclamationmark.triangle",
                title: "没能读取资料库",
                message: "最常听的歌和艺人要对照资料库统计，请稍后重试。"
            ) {
                Button {
                    Task { await model.retry(from: environment.repository) }
                } label: {
                    Label("重试", systemImage: "arrow.clockwise")
                        .themedFont(.subheadline, weight: .semibold)
                        .frame(minHeight: ThemeMetrics.minimumHitSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.colors.accent)
            }
        case let .insufficient(days, required):
            insufficientContent(days: days, required: required)
        case let .ready(content):
            readyContent(content)
        }
    }

    private func progress(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(text)
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.textSecondary)
        }
        .frame(maxWidth: .infinity, minHeight: 120)
        .accessibilityElement(children: .combine)
    }

    private func insufficientContent(days: Int, required: Int) -> some View {
        let missing = max(required - days, 0)
        return WeatherRecapNote(
            systemImage: "calendar.badge.clock",
            title: "本月有天气记录的日子还差 \(missing) 天",
            message: "在本 App 里播放时取得到天气（先在“天气设置”里设好位置），那天就算一天天气记录；本月满 \(required) 天就能看到回顾。"
        ) {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: Double(min(days, required)), total: Double(max(required, 1)))
                    .tint(theme.colors.accent)
                Text("\(days)/\(required) 天")
                    .themedFont(.footnote, weight: .semibold)
                    .foregroundStyle(theme.colors.textSecondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("本月有天气记录的天数"))
            .accessibilityValue(Text("\(days)/\(required) 天"))
        }
    }

    // MARK: 回顾

    private func readyContent(_ content: WeatherRecapContent) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            if !content.recap.highlights.isEmpty {
                highlightsSection(content.recap.highlights)
            }
            VStack(alignment: .leading, spacing: 12) {
                ShelfSectionHeader(title: "不同天气里")
                ForEach(content.rows) { row in
                    sceneCard(row)
                }
            }
        }
    }

    private func highlightsSection(_ highlights: [WeatherRecapHighlight]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ShelfSectionHeader(title: "这个月的亮点")
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(highlights.enumerated()), id: \.offset) { index, highlight in
                    if index > 0 {
                        Divider()
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: WeatherRecapText.symbolName(for: highlight.kind))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(theme.colors.accent)
                            .frame(width: 24)
                            .accessibilityHidden(true)
                        Text(verbatim: highlight.text)
                            .themedFont(.body)
                            .foregroundStyle(theme.colors.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .themedCard()
        }
    }

    private func sceneCard(_ row: WeatherRecapSceneRow) -> some View {
        let stats = row.stats
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: stats.scene.symbolName)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(theme.colors.accent)
                    .themedFont(.title3)
                    .frame(width: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: stats.scene.displayName)
                        .themedFont(.headline, weight: .semibold)
                        .foregroundStyle(theme.colors.textPrimary)
                    Text("有收听的 \(stats.days) 天 · 播放 \(stats.listenCount) 次")
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            topTrack(row)
            topArtist(stats.topArtist)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedCard()
    }

    private func topTrack(_ row: WeatherRecapSceneRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("最常听的歌")
                .themedFont(.caption, weight: .semibold)
                .foregroundStyle(theme.colors.textSecondary)
                .accessibilityHidden(true)
            if let track = row.stats.topTrack {
                if let item = row.topItem {
                    TrackRow(tracks: [item], index: 0, detail: .artist) {
                        Text("\(track.playCount) 次")
                            .themedFont(.footnote)
                            .foregroundStyle(theme.colors.textSecondary)
                    }
                    .accessibilityValue(Text("最常听的歌，播放 \(track.playCount) 次"))
                } else {
                    Text("《\(track.title)》· \(track.artistName) · \(track.playCount) 次")
                        .themedFont(.subheadline)
                        .foregroundStyle(theme.colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(Text("最常听的歌：\(track.title)，\(track.artistName)，播放 \(track.playCount) 次"))
                }
            } else {
                Text("暂无记录")
                    .themedFont(.subheadline)
                    .foregroundStyle(theme.colors.textSecondary)
                    .accessibilityLabel(Text("最常听的歌：暂无记录"))
            }
        }
    }

    private func topArtist(_ artist: WeatherRecapArtist?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("最常听的艺人")
                .themedFont(.caption, weight: .semibold)
                .foregroundStyle(theme.colors.textSecondary)
            if let artist {
                Text("\(artist.name) · \(artist.playCount) 次")
                    .themedFont(.subheadline)
                    .foregroundStyle(theme.colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("暂无记录")
                    .themedFont(.subheadline)
                    .foregroundStyle(theme.colors.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: 页底

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text("天气回顾只在这台设备上根据收听日志统计，不上传，也不做分享图。")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "lock.iphone")
            }
            .themedFont(.footnote)
            .foregroundStyle(theme.colors.textSecondary)
            WeatherAttributionView()
        }
    }
}

/// 天气回顾的说明卡片：图标、标题、说明，下面可放操作或进度。
private struct WeatherRecapNote<Actions: View>: View {
    let systemImage: String
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    @ViewBuilder var actions: Actions

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: systemImage)
                    .foregroundStyle(theme.colors.accent)
                    .accessibilityHidden(true)
                Text(title)
                    .themedFont(.headline, weight: .semibold)
                    .foregroundStyle(theme.colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityAddTraits(.isHeader)
            Text(message)
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            actions
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedCard()
    }
}

extension WeatherRecapNote where Actions == EmptyView {
    init(systemImage: String, title: LocalizedStringKey, message: LocalizedStringKey) {
        self.init(systemImage: systemImage, title: title, message: message) { EmptyView() }
    }
}
