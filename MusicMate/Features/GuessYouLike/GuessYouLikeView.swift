import MusicMateCore
import SwiftUI

/// 什么时候（重新）检查“猜你喜欢”要不要算：页面出现、信号或开关变化（`PreferenceSignalsCollector.changeToken`）、换数据仓库。
struct GuessYouLikeTrigger: Equatable {
    var changeToken: Int
    var repository: ObjectIdentifier

    init(environment: AppEnvironment) {
        changeToken = environment.signalsCollector.changeToken
        repository = ObjectIdentifier(environment.repository)
    }
}

/// “猜你喜欢”详情页（推入页，不带 NavigationStack；从首页“查看全部”、“为你推荐”页的入口卡片与截图钩子推入）。
/// - 顶部偏好摘要（各来源信号数、常听艺人与流派）；两个开关没全开时一行提示 +“去设置”（推入收听日志设置页）。
/// - “播放全部”“随机播放”（`TrackListPlayback`）+ 最多 50 首：`TrackRow`（可播性、队列操作）+ 下方一行推荐理由。
/// - 不可用 / 失败用 `ShelfMessageView` 说明原因；下拉刷新重算（已显示的内容保留到新结果回来）。
/// - 页面底部“按主题”：原“为你推荐”页的本地规则卡片（N2，`LocalRecommendationsSection`），猜你喜欢有结果后才开始算，有卡片才显示。
/// 外层 `MusicAccessGate(.library)`：没有权限时整页说明。进入、下拉刷新只读数据，不发播放命令。
struct GuessYouLikeView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var model: GuessYouLikeModel?
    /// “按主题”的本地规则卡片（需要 AppEnvironment 的服务，页面第一次出现时创建）。
    @State private var themes: LocalRecommendationsModel?

    var body: some View {
        MusicAccessGate(requirement: .library) {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if let model {
                        GuessYouLikeContent(model: model) {
                            Task { await model.refresh(repository: ObjectIdentifier(environment.repository)) }
                        }
                    } else {
                        GuessYouLikeLoadingView()
                    }
                    themeSection
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 12)
                // 标签栏与迷你播放条已计入安全区；再留一点，滚到底时最后一张卡与玻璃栏之间有间距。
                .padding(.bottom, 24)
            }
            .refreshable {
                await model?.refresh(repository: ObjectIdentifier(environment.repository))
                // “按主题”排在后面重算：重读收听日志，资料库快照在有效期内沿用缓存。
                await themes?.refresh(from: environment.repository)
            }
            .themedBackground()
            .task(id: GuessYouLikeTrigger(environment: environment)) {
                if themes == nil { themes = LocalRecommendationsModel(environment: environment) }
                let model = model ?? GuessYouLikeModel(environment: environment)
                if self.model == nil { self.model = model }
                await model.loadIfNeeded(repository: ObjectIdentifier(environment.repository))
            }
            // 挂在始终存在的滚动视图上；猜你喜欢有结果后才开始，不和首屏争抢。
            .task(id: themeTrigger) {
                guard themeTrigger.isReady, let themes else { return }
                await themes.loadIfNeeded(from: environment.repository)
            }
        }
        .navigationTitle(Text("猜你喜欢"))
        // 首页“查看全部”、“为你推荐”页的入口卡片与截图钩子都推入本页，在页面里挂一次（常驻栏旁铺满，GAP1）。
        .extendsToDockedPlayer()
    }

    /// “按主题”：只在算出卡片时显示（日志未开启、记录不足等状态不在这里说明——摘要上方的提示已引导去设置）。
    @ViewBuilder
    private var themeSection: some View {
        if let themes, case let .cards(cards) = themes.status, !cards.isEmpty {
            LocalRecommendationsSection(model: themes, title: "按主题")
        }
    }

    private var themeTrigger: GuessYouLikeThemeTrigger {
        GuessYouLikeThemeTrigger(
            hasModel: themes != nil,
            isReady: model?.isSettled ?? false,
            repository: ObjectIdentifier(environment.repository),
            isListeningLogEnabled: environment.listening.isEnabled,
            listeningLogChange: environment.listening.changeToken
        )
    }
}

private struct GuessYouLikeThemeTrigger: Equatable {
    var hasModel: Bool
    var isReady: Bool
    var repository: ObjectIdentifier
    var isListeningLogEnabled: Bool
    var listeningLogChange: Int
}

// MARK: - 内容

private struct GuessYouLikeContent: View {
    let model: GuessYouLikeModel
    let onRetry: () -> Void
    @Environment(\.theme) private var theme

    /// 理由行与歌名左对齐：`TrackRowLabel` 的封面 48 pt + 间距 12 pt。
    private static let reasonIndent: CGFloat = 60

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            summary
            if !model.areSignalsFullyEnabled {
                GuessYouLikeSettingsHint()
            }
            switch model.phase {
            case .idle, .loading:
                GuessYouLikeLoadingView()
            case let .loaded(entries):
                GuessYouLikePlayButtons(tracks: entries.map(\.track))
                list(entries)
            case let .unavailable(message):
                ShelfMessageView(systemImage: "sparkles", title: "暂时没有推荐", message: message)
            case let .failed(reason):
                ShelfMessageView(systemImage: "exclamationmark.triangle", title: "猜你喜欢没有生成出来", message: reason, retry: onRetry)
            }
        }
        .padding(.horizontal)
    }

    /// “根据你的收听 12 次、收藏 8 首……”+“常听：X、Y · 流派：G”；都没有时不显示。
    @ViewBuilder
    private var summary: some View {
        if let summary = model.summary, summary.sourcesLine != nil || summary.tasteLine != nil {
            VStack(alignment: .leading, spacing: 4) {
                if let line = summary.sourcesLine {
                    Text(verbatim: line)
                        .themedFont(.subheadline, weight: .medium)
                        .foregroundStyle(theme.colors.textPrimary)
                }
                if let line = summary.tasteLine {
                    Text(verbatim: line)
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
        }
    }

    private func list(_ entries: [GuessYouLikeEntry]) -> some View {
        let tracks = entries.map(\.track)
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                VStack(alignment: .leading, spacing: 2) {
                    TrackRow(tracks: tracks, index: index, leading: .artwork, detail: .artistAndAlbum)
                        .accessibilityValue(Text(verbatim: entry.reason))
                    Text(verbatim: entry.reason)
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                        .lineLimit(2)
                        .padding(.leading, Self.reasonIndent)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 6)
                if index < entries.count - 1 {
                    Divider().overlay(theme.colors.separator)
                }
            }
        }
    }
}

private struct GuessYouLikeLoadingView: View {
    var body: some View {
        ProgressView()
            .frame(maxWidth: .infinity, minHeight: 160)
            .accessibilityLabel(Text("正在生成猜你喜欢"))
    }
}

/// 收听日志或“记录搜索与识曲记录”没开时：一行提示 +“去设置”（推入收听日志设置页，两个开关都在那里）。
private struct GuessYouLikeSettingsHint: View {
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lightbulb")
                .foregroundStyle(theme.colors.accent)
                .accessibilityHidden(true)
            Text("开启收听日志与搜索记录后，推荐会更准")
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            NavigationLink {
                ListeningLogSettingsView()
            } label: {
                Text("去设置")
                    .themedFont(.subheadline, weight: .semibold)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.colors.accent)
            .accessibilityHint(Text("打开收听日志设置"))
        }
    }
}

/// “播放全部”“随机播放”：可播的曲目按顺序 / 打乱播放；没有可播的时打开订阅页或提示（`TrackListPlayback`）。
private struct GuessYouLikePlayButtons: View {
    let tracks: [TrackItem]
    @Environment(PlayerCoordinator.self) private var player
    @Environment(AppRouter.self) private var router

    var body: some View {
        HStack(spacing: 12) {
            Button {
                play(shuffled: false)
            } label: {
                Label("播放全部", systemImage: "play.fill").frame(maxWidth: .infinity)
            }
            Button {
                play(shuffled: true)
            } label: {
                Label("随机播放", systemImage: "shuffle").frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.themedPrimary)
        .disabled(tracks.isEmpty)
    }

    private func play(shuffled: Bool) {
        let tracks = tracks, player = player, router = router
        Task { await TrackListPlayback.play(tracks, shuffled: shuffled, player: player, router: router) }
    }
}
