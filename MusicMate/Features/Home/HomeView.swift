import MusicMateCore
import SwiftUI

/// “首页”标签的根视图（外层 NavigationStack 由 `MainTabView` 提供）：继续播放、猜你喜欢、最近播放、为你推荐（1.2）。
/// （原“今日主题推荐”区块按真机反馈 UI5 删除；原“为你推荐”下方的本地推荐入口行被“猜你喜欢”取代。）
/// - 进入首页、下拉刷新只读数据，不发任何播放命令；只有用户点“继续播放”、某首歌或电台卡片才开播（冷启动恢复的队列保持暂停）。
/// - “猜你喜欢”“最近播放”与“为你推荐”需要音乐权限，各自单独包一个 `MusicAccessGate`（嵌入样式：没有权限时只在该区块显示一张紧凑的说明卡片）；
///   继续播放卡片没有权限也显示；右侧有常驻“正在播放”栏（宽布局）时不显示。
/// - “猜你喜欢”区块（`HomeGuessYouLikeSection`）显示前 8 首，“查看全部”推入详情页 `GuessYouLikeView`；状态用首页持有的 `GuessYouLikeModel`。
/// - “为你推荐”区块（`HomeRecommendationsSection`）只显示 Apple Music 推荐第一个货架的前几项，“查看全部”推入整页 `RecommendationsView`；
///   状态用 `RecommendationsModel`（只加载 Apple 那一块），下拉刷新与最近播放、猜你喜欢一起刷新。
struct HomeView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(PlayerCoordinator.self) private var player
    @Environment(MusicAuthService.self) private var auth
    /// 右侧是否显示着常驻“正在播放”栏（宽布局）。
    @Environment(\.isDockedPlayerShown) private var isDockedPlayerShown
    @State private var model = HomeModel()
    /// “猜你喜欢”区块（需要 AppEnvironment 的服务，区块第一次加载时创建）。
    @State private var guessYouLike: GuessYouLikeModel?
    /// “为你推荐”区块：只用到 Apple Music 推荐（`loadAppleIfNeeded()` / `refreshApple()`）。
    @State private var recommendations = RecommendationsModel()
    #if DEBUG_PANEL
    /// `-MMDemoScreen recommendations[:empty|failed]` / `recommendations:local` / `guessYouLike` / `dailyRecommendations[:…]`：
    /// 首页第一次出现时推入“为你推荐”整页、“猜你喜欢”页或“每日推荐”页（`local` 先写入示例收听日志，`guessYouLike` 先写入各种示例信号，
    /// `dailyRecommendations` 再设好曲库 / 订阅的模拟并删掉每日推荐缓存）。
    /// 正式入口“查看全部”是 `NavigationLink`，不能由代码触发，所以截图钩子仍用这一处。
    @State private var demoDestination: HomeDemoDestination?
    @State private var didApplyDemoScreen = false
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                // 有常驻栏时不显示：常驻栏里已经是同一首歌和播放按钮（用户反馈：重复、占地方）。
                if !isDockedPlayerShown, let card = ContinuePlayingCardState(player: player) {
                    ContinuePlayingCard(state: card) {
                        Task { await model.continuePlaying(with: player) }
                    }
                    .padding(.horizontal)
                }
                HomeGuessYouLikeSection(model: $guessYouLike)
                recentlyPlayed
                HomeRecommendationsSection(model: recommendations)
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
        .navigationDestination(item: $demoDestination) { destination in
            switch destination {
            case .recommendations: RecommendationsView()
            case .guessYouLike: GuessYouLikeView()
            case .dailyRecommendations: DailyRecommendationsView()
            }
        }
        .onAppear { applyDemoScreen() }
        #endif
    }

    #if DEBUG_PANEL
    /// 先按启动参数设好假数据的模拟结果与示例信号，再推入页面，保证页面第一次加载就用上它们。
    private func applyDemoScreen() {
        guard !didApplyDemoScreen else { return }
        didApplyDemoScreen = true
        let environment = environment
        switch AppDemoScreen.fromLaunchArguments() {
        case let .recommendations(mode)?:
            environment.prepareRecommendationsDemo(mode)
            guard mode.opensGuessYouLike else {
                demoDestination = .recommendations
                return
            }
            // local：原“根据本地规则”卡片已移到“猜你喜欢”页底部的“按主题”；示例收听日志写完再推入，页面读到的就是示例记录。
            Task {
                await environment.prepareLocalRecommendationsDemo()
                demoDestination = .guessYouLike
            }
        case .guessYouLike?:
            // 两个开关、示例收听日志 / 搜索 / 识曲 / 收藏写完再推入。
            Task {
                await environment.prepareGuessYouLikeDemo()
                demoDestination = .guessYouLike
            }
        case let .dailyRecommendations(mode)?:
            // 示例信号、曲库 / 订阅的模拟设好、旧缓存删掉后再推入，页面第一次 `load()` 就当场生成。
            Task {
                await environment.prepareDailyRecommendationsDemo(mode)
                demoDestination = .dailyRecommendations
            }
        default:
            break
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

    /// 下拉刷新：继续播放卡片直接读播放器，随时是新的；猜你喜欢、最近播放与“为你推荐”同时重新读取（各自保留旧内容到新结果回来）。
    /// 没有音乐权限时都不请求。
    private func refresh() async {
        let access = MusicAccessStatus.resolve(
            authorization: auth.authorization,
            subscription: auth.subscription,
            requirement: .catalog
        )
        guard !access.blocksContent else { return }
        let home = model, recommendations = recommendations, guessYouLike = guessYouLike
        let repository = ObjectIdentifier(environment.repository)
        home.setRepository(environment.repository)
        recommendations.setRepository(environment.repository)
        async let recent: Void = home.refresh()
        async let picks: Void = recommendations.refreshApple()
        async let guessed: Void = Self.refresh(guessYouLike, repository: repository)
        _ = await (recent, picks, guessed)
    }

    /// 猜你喜欢的模型在区块第一次加载时才创建；还没有就不用刷新（区块出现时会自己加载）。
    private static func refresh(_ model: GuessYouLikeModel?, repository: ObjectIdentifier) async {
        await model?.refresh(repository: repository)
    }
}

#if DEBUG_PANEL
/// 截图钩子推入的页面（`HomeView.applyDemoScreen()`）。
enum HomeDemoDestination: Hashable {
    case recommendations
    case guessYouLike
    case dailyRecommendations
}
#endif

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
            HomeTrackCarousel(tracks: tracks)
        }
    }
}

/// 首页横向翻看的歌曲列（每列 `rowsPerColumn` 首；`TrackRow`：点按从这首开始播放整个列表，长按 / 滑动加入队列），
/// 已套 `VerticalToolbarShelfClip`。“最近播放”（每列 4 首，第二行艺人）与“猜你喜欢”（每列 2 首，第二行“艺人 · 理由”）共用。
struct HomeTrackCarousel: View {
    let tracks: [TrackItem]
    var rowsPerColumn = 4
    /// 第 i 首的第二行；默认艺人名。
    var detail: (Int) -> TrackRowDetail = { _ in .artist }
    /// 第 i 首补充给 VoiceOver 的说明（如推荐理由）；nil 不加。
    var accessibilityValue: (Int) -> String? = { _ in nil }
    @Environment(\.theme) private var theme

    var body: some View {
        let perColumn = max(1, rowsPerColumn)
        let columns = stride(from: 0, to: tracks.count, by: perColumn).map { start in
            Array(start ..< min(start + perColumn, tracks.count))
        }
        return ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(columns, id: \.self) { indices in
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(indices, id: \.self) { index in
                            TrackRow(tracks: tracks, index: index, leading: .artwork, detail: detail(index), showsQueueActions: true)
                                .accessibilityValue(ifPresent: accessibilityValue(index))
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

private extension View {
    /// 有说明时补到 VoiceOver 的值里。
    @ViewBuilder
    func accessibilityValue(ifPresent value: String?) -> some View {
        if let value {
            accessibilityValue(Text(verbatim: value))
        } else {
            self
        }
    }
}
