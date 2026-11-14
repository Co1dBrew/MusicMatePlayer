import MusicMateCore
import SwiftUI

/// “首页”标签的根视图（外层 NavigationStack 由 `MainTabView` 提供）：继续播放、最近播放、为你推荐（1.2）、今日主题推荐。
/// - 进入首页、下拉刷新只读数据，不发任何播放命令；只有用户点“继续播放”、某首歌或电台卡片才开播（冷启动恢复的队列保持暂停）。
/// - “最近播放”与“为你推荐”需要音乐权限，各自单独包一个 `MusicAccessGate`（嵌入样式：没有权限时只在该区块显示一张紧凑的说明卡片）；
///   继续播放卡片和主题推荐位没有权限也显示。
/// - “为你推荐”区块（`HomeRecommendationsSection`）只显示 Apple Music 推荐第一个货架的前几项，“查看全部”推入整页 `RecommendationsView`；
///   状态用 `RecommendationsModel`（只加载 Apple 那一块），下拉刷新与最近播放一起刷新。
struct HomeView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(PlayerCoordinator.self) private var player
    @Environment(MusicAuthService.self) private var auth
    @State private var model = HomeModel()
    /// “为你推荐”区块：只用到 Apple Music 推荐（`loadAppleIfNeeded()` / `refreshApple()`）。
    @State private var recommendations = RecommendationsModel()
    #if DEBUG_PANEL
    /// `-MMDemoScreen recommendations[:empty|failed|local]`：首页第一次出现时推入“为你推荐”整页（`local` 先写入示例收听日志）。
    /// 正式入口“查看全部”是 `NavigationLink { RecommendationsView() }`，不能由代码触发，所以截图钩子仍用这一处。
    @State private var isShowingDemoRecommendations = false
    @State private var didApplyDemoScreen = false
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let card = ContinuePlayingCardState(player: player) {
                    ContinuePlayingCard(state: card) {
                        Task { await model.continuePlaying(with: player) }
                    }
                    .padding(.horizontal)
                }
                recentlyPlayed
                HomeRecommendationsSection(model: recommendations)
                HomeThemeRecommendationSection()
                    .padding(.horizontal)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12)
            // 标签栏与迷你播放条（tabViewBottomAccessory）已计入安全区；再留一点，滚到底时最后一张卡与玻璃栏之间有间距。
            .padding(.bottom, 24)
        }
        .refreshable { await refresh() }
        .themedBackground()
        .navigationTitle(Text("首页"))
        // 本标签 NavigationStack 的根：首页“为你推荐”区块与整页里的专辑 / 歌单 / 艺人链接都用这一处注册。
        .musicDetailDestinations()
        #if DEBUG_PANEL
        .navigationDestination(isPresented: $isShowingDemoRecommendations) {
            RecommendationsView()
        }
        .onAppear { applyDemoScreen() }
        #endif
    }

    #if DEBUG_PANEL
    /// 先按启动参数设好假数据的推荐模拟结果，再推入整页，保证整页第一次加载就用上它。
    private func applyDemoScreen() {
        guard !didApplyDemoScreen else { return }
        didApplyDemoScreen = true
        guard case let .recommendations(mode)? = AppDemoScreen.fromLaunchArguments() else { return }
        environment.prepareRecommendationsDemo(mode)
        guard mode.writesSampleListeningLog else {
            isShowingDemoRecommendations = true
            return
        }
        // 本地推荐：示例收听日志写完再推入，整页读到的就是示例记录。
        let environment = environment
        Task {
            await environment.prepareLocalRecommendationsDemo()
            isShowingDemoRecommendations = true
        }
    }
    #endif

    private var recentlyPlayed: some View {
        VStack(alignment: .leading, spacing: 12) {
            ShelfSectionHeader(title: "最近播放")
                .padding(.horizontal)
            MusicAccessGate(requirement: .catalog, style: .embedded) {
                HomeRecentlyPlayedSection(model: model)
                    .task(id: ObjectIdentifier(environment.repository)) {
                        model.setRepository(environment.repository)
                        await model.loadIfNeeded()
                    }
            }
        }
    }

    /// 下拉刷新：两张卡片直接读播放器与主题，随时是新的；最近播放与“为你推荐”同时重新读取（各自保留旧内容到新结果回来）。
    /// 没有音乐权限时都不请求。
    private func refresh() async {
        let access = MusicAccessStatus.resolve(
            authorization: auth.authorization,
            subscription: auth.subscription,
            requirement: .catalog
        )
        guard !access.blocksContent else { return }
        let home = model, recommendations = recommendations
        home.setRepository(environment.repository)
        recommendations.setRepository(environment.repository)
        async let recent: Void = home.refresh()
        async let picks: Void = recommendations.refreshApple()
        _ = await (recent, picks)
    }
}

// MARK: - 继续播放

/// 上次的曲目（封面、曲名、进度）与“继续播放”按钮；只有点按钮才开播。
private struct ContinuePlayingCard: View {
    let state: ContinuePlayingCardState
    let onContinue: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ArtworkView(source: state.track.artwork, size: 72)
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.statusText)
                        .themedFont(.caption, weight: .semibold)
                        .foregroundStyle(theme.colors.accent)
                    Text(state.track.title)
                        .themedFont(.headline)
                        .foregroundStyle(theme.colors.textPrimary)
                        .lineLimit(2)
                    Text(state.track.artistName)
                        .themedFont(.subheadline)
                        .foregroundStyle(theme.colors.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)

            VStack(alignment: .leading, spacing: 4) {
                if let progress = state.progress {
                    ProgressView(value: progress)
                        .tint(theme.colors.progress)
                }
                Text(state.progressText)
                    .themedFont(.caption)
                    .monospacedDigit()
                    .foregroundStyle(theme.colors.textSecondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("播放进度"))
            .accessibilityValue(Text(state.spokenProgress))

            Button(action: onContinue) {
                if state.isStarting {
                    ProgressView()
                } else {
                    Label("继续播放", systemImage: "play.fill")
                }
            }
            .buttonStyle(.themedPrimary)
            .disabled(state.isStarting)
            .accessibilityLabel(Text("继续播放"))
            .accessibilityHint(Text("播放 \(state.track.title)"))
        }
        .themedCard()
        .frame(maxWidth: 600, alignment: .leading)
    }
}

// MARK: - 最近播放

/// 最近播放：横向翻看的歌曲列（每列 4 首，点按播放整个列表）；加载中、空、失败（重试）。
private struct HomeRecentlyPlayedSection: View {
    let model: HomeModel
    @Environment(\.theme) private var theme

    private static let rowsPerColumn = 4

    var body: some View {
        switch model.recentPhase {
        case .idle, .loading:
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 120)
                .accessibilityLabel(Text("正在加载最近播放"))
        case .empty:
            ShelfMessageView(
                systemImage: "clock.arrow.circlepath",
                title: "还没有播放记录",
                message: String(localized: "播放过的歌曲会显示在这里。")
            )
            .padding(.horizontal)
        case let .failed(reason):
            ShelfMessageView(systemImage: "exclamationmark.triangle", title: "最近播放没有加载出来", message: reason) {
                Task { await model.retry() }
            }
            .padding(.horizontal)
        case let .loaded(tracks):
            carousel(tracks)
        }
    }

    private func carousel(_ tracks: [TrackItem]) -> some View {
        let columns = stride(from: 0, to: tracks.count, by: Self.rowsPerColumn).map { start in
            Array(start ..< min(start + Self.rowsPerColumn, tracks.count))
        }
        return ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(columns, id: \.self) { indices in
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(indices, id: \.self) { index in
                            TrackRow(tracks: tracks, index: index, leading: .artwork, detail: .artist, showsQueueActions: true)
                                .padding(.vertical, 6)
                            if index != indices.last {
                                Divider().overlay(theme.colors.separator)
                            }
                        }
                    }
                    .containerRelativeFrame(.horizontal) { length, _ in min(length * 0.86, 360) }
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .modifier(VerticalToolbarShelfClip())
    }
}

// MARK: - 主题推荐

/// 今日主题推荐：一套与当前主题不同的内置主题（按日期轮换）。卡片本身用当前 App 主题的配色与字体（`.themedCard()`），
/// 推荐主题的配色只在左侧色样里展示——整卡用推荐主题画时，浅色主题（如纸本）在系统深色下会让压在卡片上的玻璃迷你播放条、
/// 标签栏白字看不清。“去看看”切到主题标签。
/// 只读 ThemeStore：不应用主题、不读 Pro 状态。
private struct HomeThemeRecommendationSection: View {
    @Environment(ThemeStore.self) private var themes
    @Environment(AppRouter.self) private var router
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let pick = HomeThemeRecommendation.pick(from: themes.builtInThemes, activeThemeID: themes.activeThemeID, on: .now) {
            let tokens = themes.resolvedTokens(for: pick, systemIsDark: colorScheme == .dark)
            VStack(alignment: .leading, spacing: 12) {
                ShelfSectionHeader(title: "今日主题推荐")
                HomeThemeRecommendationCard(definition: pick, tokens: tokens) {
                    router.selectedTab = .themes
                }
            }
        }
    }
}

private struct HomeThemeRecommendationCard: View {
    let definition: ThemeDefinition
    /// 推荐主题的 Token，只给色样用。
    let tokens: ResolvedThemeTokens
    let onOpen: () -> Void
    /// 当前 App 主题（卡片本身的配色与字体），不是推荐的主题。
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                ThemeSwatchView(tokens: tokens, size: CGSize(width: 96, height: 64))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(definition.displayName)
                        .themedFont(.title3, weight: .semibold)
                        .foregroundStyle(theme.colors.textPrimary)
                    if let summary = definition.manifest.description, !summary.isEmpty {
                        Text(summary)
                            .themedFont(.footnote)
                            .foregroundStyle(theme.colors.textSecondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)

            Button(action: onOpen) {
                Label("去看看", systemImage: "arrow.right.circle")
            }
            .buttonStyle(.themedPrimary)
            .accessibilityLabel(Text("去看看主题“\(definition.displayName)”"))
            .accessibilityHint(Text("切到主题标签"))
        }
        .themedCard()
        .frame(maxWidth: 600, alignment: .leading)
    }
}
