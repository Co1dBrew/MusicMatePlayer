import MusicMateCore
import SwiftUI

/// “为你推荐”整页（PRD FR-REC-02）。页面本身不带 NavigationStack，由所在标签的 NavigationStack 推入；
/// 该栈的根视图要注册 `.musicDetailDestinations()`（首页已注册）。
/// - 来自 Apple Music 推荐：每个货架 = 标题（没有时为“为你推荐”）+ 推荐理由 + 来源标签 + 横向卡片（专辑 / 歌单 → 详情页，
///   电台 → 播放）。返回空时说明可能与地区、账号或推荐还在生成有关，不说成“你没有偏好”。
/// - 相似艺人（→ 艺人详情）与电台（→ 播放）：以最近播放为种子，种子拿不到或返回空时整块不显示。
/// - 根据本地规则（N2，`LocalRecommendationsSection` + `LocalRecommendationsModel`）：Apple Music 推荐有结果（或失败）后才开始
///   读收听日志与资料库快照、在主线程外计算；日志未开启 / 数据不足时只给说明（或一次性邀请），不编造卡片。
///
/// 进入、下拉刷新只读数据，不发播放命令；只有用户点电台卡片、本地推荐的歌曲或“播放”才开播（播放错误由 AppFeedbackHost 统一弹出）。
struct RecommendationsView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var model = RecommendationsModel()
    /// 本地推荐（需要 AppEnvironment 的服务，页面第一次出现时创建）。
    @State private var local: LocalRecommendationsModel?

    var body: some View {
        MusicAccessGate(requirement: .catalog) {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    AppleRecommendationsSection(model: model)
                    SimilarArtistsSection(model: model)
                    SeededStationsSection(model: model)
                    localRecommendationsSection
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 12)
                // 标签栏与迷你播放条已计入安全区；再留一点，滚到底时最后一张卡与玻璃栏之间有间距。
                .padding(.bottom, 24)
            }
            .refreshable {
                model.setRepository(environment.repository)
                await model.refresh()
                // 本地推荐排在 Apple 部分之后重算：重读收听日志，资料库快照在 10 分钟内沿用缓存。
                await local?.refresh(from: environment.repository)
            }
            .themedBackground()
            .task(id: ObjectIdentifier(environment.repository)) {
                if local == nil { local = LocalRecommendationsModel(environment: environment) }
                model.setRepository(environment.repository)
                await model.loadIfNeeded()
            }
            // 挂在始终存在的滚动视图上（本地部分“等待中”时不显示任何内容，挂在它上面不会触发）。
            .task(id: localTrigger) {
                guard localTrigger.isAppleSettled, let local else { return }
                await local.loadIfNeeded(from: environment.repository)
            }
        }
        .navigationTitle(Text("为你推荐"))
        // 首页“查看全部”与截图钩子都推入本页，在页面里挂一次（常驻栏旁铺满，GAP1）。
        .extendsToDockedPlayer()
    }

    /// 根据本地规则（N2）：卡片的来源标签为 `RecommendationSourceBadge(source: .localRules)`。
    @ViewBuilder
    private var localRecommendationsSection: some View {
        if let local {
            LocalRecommendationsSection(model: local)
        }
    }

    /// 本地推荐什么时候（重新）检查要不要计算：Apple Music 推荐有结果后、换数据仓库、收听日志开关变化（如在邀请卡上开启）、
    /// 日志内容变化（清空收听记录等，`changeToken`）。页面不可见时的变化等下次出现（`.task` 重新执行）再检查。
    private var localTrigger: LocalRecommendationsTrigger {
        LocalRecommendationsTrigger(
            hasModel: local != nil,
            repository: ObjectIdentifier(environment.repository),
            isAppleSettled: LocalRecommendationsModel.isReady(after: model.applePhase),
            isListeningLogEnabled: environment.listening.isEnabled,
            listeningLogChange: environment.listening.changeToken
        )
    }
}

private struct LocalRecommendationsTrigger: Equatable {
    var hasModel: Bool
    var repository: ObjectIdentifier
    var isAppleSettled: Bool
    var isListeningLogEnabled: Bool
    var listeningLogChange: Int
}

// MARK: - 来自 Apple Music 推荐

private struct AppleRecommendationsSection: View {
    let model: RecommendationsModel

    var body: some View {
        switch model.applePhase {
        case .idle, .loading:
            VStack(alignment: .leading, spacing: 12) {
                RecommendationSourceBadge(source: .appleMusic)
                    .padding(.horizontal)
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 160)
                    .accessibilityLabel(Text("正在加载 Apple Music 推荐"))
            }
        case .empty:
            VStack(alignment: .leading, spacing: 12) {
                RecommendationSourceBadge(source: .appleMusic)
                ShelfMessageView(
                    systemImage: "sparkles",
                    title: "暂时没有推荐",
                    message: String(localized: "Apple Music 暂时没有给出推荐。这不代表你没有偏好——可能与所在地区、账号状态有关，也可能推荐还在生成中，稍后再来看看。")
                )
            }
            .padding(.horizontal)
        case let .failed(reason):
            VStack(alignment: .leading, spacing: 12) {
                RecommendationSourceBadge(source: .appleMusic)
                ShelfMessageView(systemImage: "exclamationmark.triangle", title: "推荐没有加载出来", message: reason) {
                    Task { await model.retryApple() }
                }
            }
            .padding(.horizontal)
        case let .loaded(shelves):
            ForEach(shelves) { shelf in
                RecommendationShelfView(shelf: shelf)
            }
        }
    }
}

/// 一个 Apple Music 推荐货架：标题（没有时为“为你推荐”）、推荐理由（有就显示）、来源标签、横向卡片。
struct RecommendationShelfView: View {
    let shelf: RecommendationShelf
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                ShelfSectionHeader(verbatim: Self.title(for: shelf))
                if let reason = shelf.reason, !reason.isEmpty {
                    Text(reason)
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                }
                RecommendationSourceBadge(source: .appleMusic)
            }
            .padding(.horizontal)
            RecommendationCarousel {
                ForEach(shelf.items) { item in
                    RecommendedItemCard(item: item)
                }
            }
        }
    }

    /// 货架标题：Apple Music 没给（或为空白）时用“为你推荐”。
    static func title(for shelf: RecommendationShelf) -> String {
        if let title = shelf.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        return String(localized: "为你推荐")
    }
}

/// 推荐用的横向货架，与首页一致：按卡片对齐滚动、隐藏滚动条、左右留 16，竖向标签栏下裁在安全区内。
struct RecommendationCarousel<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 16) {
                content
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .modifier(VerticalToolbarShelfClip())
    }
}

/// 推荐货架里的一张卡片：专辑 / 歌单进详情页；电台没有详情页，点按即播放。
struct RecommendedItemCard: View {
    let item: RecommendedItem

    var body: some View {
        switch item {
        case let .album(album):
            NavigationLink(value: MusicDetailRoute.album(album)) {
                CollectionCard(artwork: album.artwork, title: album.title, subtitle: album.artistName, kind: String(localized: "专辑"))
            }
            .buttonStyle(.plain)
        case let .playlist(playlist):
            NavigationLink(value: MusicDetailRoute.playlist(playlist)) {
                CollectionCard(
                    artwork: playlist.artwork,
                    title: playlist.name,
                    subtitle: playlist.curatorName,
                    kind: String(localized: "歌单")
                )
            }
            .buttonStyle(.plain)
        case let .station(station):
            StationCard(station: station, caption: station.providerName)
        }
    }
}

/// 电台卡片（电台没有详情页）。按 `player.playability(of:)`：可播放 → 点按 `player.play(station:)`（失败由 AppFeedbackHost 弹出）；
/// 需订阅 → 封面上锁、“需订阅”，点按打开订阅页；不可播放 → 置灰、“暂时无法播放”，点按给出说明。直播电台在封面上标“直播”。
struct StationCard: View {
    let station: StationItem
    /// 名称下的说明（种子、提供方等）；可播放时显示，没有时不显示。
    var caption: String?
    var size: CGFloat = 140

    @Environment(PlayerCoordinator.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme

    var body: some View {
        let playability = player.playability(of: station)
        Button { activate(playability) } label: {
            VStack(alignment: .leading, spacing: 4) {
                ArtworkView(source: station.artwork, size: size)
                    .opacity(playability == .unavailable ? 0.45 : 1)
                    .overlay(alignment: .topLeading) {
                        if station.isLive {
                            StationLiveBadge().padding(6)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        statusIcon(for: playability).padding(6)
                    }
                Text(station.name)
                    .themedFont(.subheadline, weight: .medium)
                    .foregroundStyle(theme.colors.textPrimary)
                    .lineLimit(2)
                if let detail = detail(for: playability), !detail.isEmpty {
                    Text(detail)
                        .themedFont(.caption)
                        .foregroundStyle(theme.colors.textSecondary)
                        .lineLimit(2)
                }
            }
            .frame(width: size, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(accessibilityText(for: playability)))
        .accessibilityHint(Text(hint(for: playability)))
    }

    /// 封面右下角：可播放为播放标记（与进详情页的专辑 / 歌单卡区分），需订阅为锁，不可播放为禁止标记。
    private func statusIcon(for playability: Playability) -> some View {
        let (systemImage, foreground, background): (String, Color, Color) = switch playability {
        case .playable: ("play.fill", theme.colors.onAccent, theme.colors.accent)
        case .requiresSubscription: ("lock.fill", theme.colors.textPrimary, theme.colors.surface)
        case .unavailable: ("nosign", theme.colors.textSecondary, theme.colors.surface)
        }
        return Image(systemName: systemImage)
            .themedFont(.caption, weight: .semibold)
            .foregroundStyle(foreground)
            .frame(width: 28, height: 28)
            .background(background, in: Circle())
            .accessibilityHidden(true)
    }

    private func detail(for playability: Playability) -> String? {
        switch playability {
        case .playable: caption
        case .requiresSubscription: String(localized: "需订阅 Apple Music")
        case .unavailable: String(localized: "暂时无法播放")
        }
    }

    private func accessibilityText(for playability: Playability) -> String {
        var parts = [String(localized: "电台"), station.name]
        if station.isLive { parts.append(String(localized: "直播")) }
        if let detail = detail(for: playability), !detail.isEmpty { parts.append(detail) }
        return parts.joined(separator: "，")
    }

    private func hint(for playability: Playability) -> String {
        switch playability {
        case .playable: String(localized: "播放这个电台")
        case .requiresSubscription: String(localized: "打开 Apple Music 订阅页")
        case .unavailable: String(localized: "这个电台目前无法播放")
        }
    }

    private func activate(_ playability: Playability) {
        switch playability {
        case .playable:
            let player = player, station = station
            Task { await player.play(station: station) }
        case .requiresSubscription:
            router.presentSubscriptionOffer(message: .playMusic)
        case .unavailable:
            router.showNotice(String(localized: "这个电台目前无法播放"), systemImage: "nosign")
        }
    }
}

/// 直播电台的“直播”标记（强调色胶囊）。电台卡片封面、正在播放页的电台标签、队列页标题共用；
/// 不单独朗读，所在元素的无障碍标签自己带“直播”。
struct StationLiveBadge: View {
    @Environment(\.theme) private var theme

    var body: some View {
        Text("直播")
            .themedFont(.caption, weight: .bold)
            .foregroundStyle(theme.colors.onAccent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(theme.colors.accent, in: Capsule())
            .accessibilityHidden(true)
    }
}

// MARK: - 相似艺人与电台（以最近播放为种子）

/// 分区标题 + 来源标签（相似艺人与电台都由 Apple Music 返回）。
private struct AppleSourcedHeader: View {
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ShelfSectionHeader(verbatim: title)
            RecommendationSourceBadge(source: .appleMusic)
        }
        .padding(.horizontal)
    }
}

/// 相似艺人 / 电台加载中（种子还没确定，先用通用标题）。
private struct SeededSectionLoading: View {
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AppleSourcedHeader(title: title)
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 120)
                .accessibilityLabel(Text("正在加载\(title)"))
        }
    }
}

private struct SimilarArtistsSection: View {
    let model: RecommendationsModel

    var body: some View {
        switch model.similarArtistsPhase {
        case .idle, .empty:
            EmptyView()
        case .loading:
            SeededSectionLoading(title: String(localized: "相似艺人"))
        case let .failed(reason):
            VStack(alignment: .leading, spacing: 12) {
                AppleSourcedHeader(title: String(localized: "相似艺人"))
                ShelfMessageView(systemImage: "exclamationmark.triangle", title: "相似艺人没有加载出来", message: reason) {
                    Task { await model.retrySimilarArtists() }
                }
                .padding(.horizontal)
            }
        case let .loaded(result):
            VStack(alignment: .leading, spacing: 12) {
                AppleSourcedHeader(title: result.title)
                RecommendationCarousel {
                    ForEach(result.artists) { artist in
                        NavigationLink(value: MusicDetailRoute.artist(artist)) {
                            CollectionCard(artwork: artist.artwork, title: artist.name, size: 110, circular: true, kind: String(localized: "艺人"))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

private struct SeededStationsSection: View {
    let model: RecommendationsModel

    var body: some View {
        switch model.stationsPhase {
        case .idle, .empty:
            EmptyView()
        case .loading:
            SeededSectionLoading(title: String(localized: "电台"))
        case let .failed(reason):
            VStack(alignment: .leading, spacing: 12) {
                AppleSourcedHeader(title: String(localized: "电台"))
                ShelfMessageView(systemImage: "exclamationmark.triangle", title: "电台没有加载出来", message: reason) {
                    Task { await model.retryStations() }
                }
                .padding(.horizontal)
            }
        case let .loaded(stations):
            VStack(alignment: .leading, spacing: 12) {
                AppleSourcedHeader(title: String(localized: "电台"))
                RecommendationCarousel {
                    ForEach(stations) { seeded in
                        StationCard(station: seeded.station, caption: seeded.caption)
                    }
                }
            }
        }
    }
}
