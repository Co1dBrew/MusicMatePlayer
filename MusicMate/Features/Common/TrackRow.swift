import SwiftUI

/// 歌曲行左侧显示的内容。
enum TrackRowLeading: Hashable {
    /// 封面（默认）。
    case artwork
    /// 序号（专辑曲目）。
    case number(Int)
    /// 不显示。
    case none
}

/// 歌曲行第二行显示的内容。
enum TrackRowDetail: Hashable {
    case artistAndAlbum
    case artist
    case album
    /// 指定的文字（例如首页“猜你喜欢”的“艺人 · 推荐理由”）。
    case text(String)
    case none
}

/// 可交互的歌曲行（搜索、详情页、资料库共用）。
///
/// - 可播性来自 `player.playability(of:)`：可播 → 点按 `player.play(tracks, startAt: index)`；
///   需要订阅 → 显示“需订阅”，点按打开官方订阅页（`router.presentSubscriptionOffer`）；不可播放 → 置灰、标注“不可播放”，点按给出说明。
/// - 长按菜单、左右滑动：“下一首播放”“加入队列”（`showsQueueActions: false` 关掉，例如队列页自己定义操作）；
///   正在播放电台时不能插队，这两项不显示（`QueueEditingPolicy`）。
/// - VoiceOver 读作一个按钮（标题、艺人、专辑、可播性）；需要补充状态时在外面加 `.accessibilityValue(…)`。
/// - 只想要外观（例如队列页自定义点按行为）用 `TrackRowLabel`。
struct TrackRow<Trailing: View>: View {
    let tracks: [TrackItem]
    let index: Int
    var leading: TrackRowLeading
    var detail: TrackRowDetail
    var showsQueueActions: Bool
    let trailing: Trailing
    /// 点按开始播放时调用（交给播放器之前；需订阅、不可播时不调用）。搜索页用它记“从搜索结果播放”。
    var onPlay: (() -> Void)?

    @Environment(PlayerCoordinator.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme

    /// - Parameters:
    ///   - tracks: 点按播放时交给播放器的整个列表；`tracks[index]` 是本行。
    ///   - trailing: 行尾附加内容（时长、播放次数、状态图标等）。
    init(
        tracks: [TrackItem],
        index: Int,
        leading: TrackRowLeading = .artwork,
        detail: TrackRowDetail = .artistAndAlbum,
        showsQueueActions: Bool = true,
        onPlay: (() -> Void)? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.tracks = tracks
        self.index = index
        self.leading = leading
        self.detail = detail
        self.showsQueueActions = showsQueueActions
        self.onPlay = onPlay
        self.trailing = trailing()
    }

    private var track: TrackItem { tracks[index] }

    var body: some View {
        let playability = player.playability(of: track)
        let allowsInsert = QueueEditingPolicy(station: player.currentStation).allows(.insert)
        Button {
            activate(playability)
        } label: {
            TrackRowLabel(track: track, playability: playability, leading: leading, detail: detail) { trailing }
        }
        .accessibilityLabel(Text(track.accessibilityDescription(playability: playability)))
        .accessibilityHint(Text(Self.hint(for: playability, allowsInsert: allowsInsert)))
        .contextMenu {
            if showsQueueActions { menuItems(for: playability, allowsInsert: allowsInsert) }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if showsQueueActions, allowsInsert, playability == .playable {
                Button { enqueue(next: true) } label: {
                    Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                .tint(theme.colors.accent)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if showsQueueActions, allowsInsert, playability == .playable {
                Button { enqueue(next: false) } label: {
                    Label("加入队列", systemImage: "text.line.last.and.arrowtriangle.forward")
                }
                .tint(theme.colors.progress)
            }
        }
    }

    @ViewBuilder
    private func menuItems(for playability: Playability, allowsInsert: Bool) -> some View {
        switch playability {
        case .playable:
            if allowsInsert {
                Button { enqueue(next: true) } label: {
                    Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                Button { enqueue(next: false) } label: {
                    Label("加入队列", systemImage: "text.line.last.and.arrowtriangle.forward")
                }
            }
        case .requiresSubscription:
            Button { presentSubscriptionOffer() } label: {
                Label("了解 Apple Music", systemImage: "music.note")
            }
        case .unavailable:
            EmptyView()
        }
    }

    private func activate(_ playability: Playability) {
        switch playability {
        case .playable:
            onPlay?()
            let player = player, tracks = tracks, index = index
            Task { await player.play(tracks, startAt: index) }
        case .requiresSubscription:
            presentSubscriptionOffer()
        case .unavailable:
            router.showNotice(String(localized: "这首歌目前无法播放"), systemImage: "nosign")
        }
    }

    private func presentSubscriptionOffer() {
        router.presentSubscriptionOffer(itemID: track.ref.catalogId, message: .playMusic)
    }

    private func enqueue(next: Bool) {
        let player = player, router = router, track = track
        Task {
            if next {
                await player.playNext([track])
            } else {
                await player.addToQueue([track])
            }
            guard player.lastError == nil else { return }
            router.showNotice(
                next ? String(localized: "将在下一首播放") : String(localized: "已加入播放队列"),
                systemImage: next ? "text.line.first.and.arrowtriangle.forward" : "text.line.last.and.arrowtriangle.forward"
            )
        }
    }

    private static func hint(for playability: Playability, allowsInsert: Bool) -> String {
        switch playability {
        case .playable: allowsInsert ? String(localized: "播放。长按可加入队列") : String(localized: "播放")
        case .requiresSubscription: String(localized: "需要订阅 Apple Music，打开订阅介绍")
        case .unavailable: String(localized: "无法播放")
        }
    }
}

extension TrackRow where Trailing == EmptyView {
    init(
        tracks: [TrackItem],
        index: Int,
        leading: TrackRowLeading = .artwork,
        detail: TrackRowDetail = .artistAndAlbum,
        showsQueueActions: Bool = true,
        onPlay: (() -> Void)? = nil
    ) {
        self.init(tracks: tracks, index: index, leading: leading, detail: detail, showsQueueActions: showsQueueActions, onPlay: onPlay) {
            EmptyView()
        }
    }
}

/// 歌曲行的外观（无交互）：封面 / 序号、标题、艺人 / 专辑、可播性标记、行尾附加内容。触控高度 ≥ 44 pt。
struct TrackRowLabel<Trailing: View>: View {
    let track: TrackItem
    let playability: Playability
    var leading: TrackRowLeading = .artwork
    var detail: TrackRowDetail = .artistAndAlbum
    let trailing: Trailing

    @Environment(\.theme) private var theme

    init(
        track: TrackItem,
        playability: Playability,
        leading: TrackRowLeading = .artwork,
        detail: TrackRowDetail = .artistAndAlbum,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.track = track
        self.playability = playability
        self.leading = leading
        self.detail = detail
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 12) {
            leadingView
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .themedFont(.body, weight: .medium)
                    .foregroundStyle(theme.colors.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    badge
                    if let subtitle = track.rowSubtitle(detail) {
                        Text(subtitle)
                            .themedFont(.subheadline)
                            .foregroundStyle(theme.colors.textSecondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .opacity(playability == .unavailable ? 0.45 : 1)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var leadingView: some View {
        switch leading {
        case .artwork:
            ArtworkView(source: track.artwork, size: 48)
        case .number(let number):
            Text(number, format: .number)
                .themedFont(.subheadline)
                .monospacedDigit()
                .foregroundStyle(theme.colors.textSecondary)
                .frame(minWidth: 28)
        case .none:
            EmptyView()
        }
    }

    @ViewBuilder
    private var badge: some View {
        switch playability {
        case .playable:
            EmptyView()
        case .requiresSubscription:
            Text("需订阅")
                .themedFont(.caption2, weight: .semibold)
                .foregroundStyle(theme.colors.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .overlay { Capsule().stroke(theme.colors.accent, lineWidth: 1) }
        case .unavailable:
            Label("不可播放", systemImage: "nosign")
                .labelStyle(.titleAndIcon)
                .themedFont(.caption2, weight: .semibold)
                .foregroundStyle(theme.colors.textSecondary)
        }
    }
}

extension TrackRowLabel where Trailing == EmptyView {
    init(track: TrackItem, playability: Playability, leading: TrackRowLeading = .artwork, detail: TrackRowDetail = .artistAndAlbum) {
        self.init(track: track, playability: playability, leading: leading, detail: detail) { EmptyView() }
    }
}

extension TrackItem {
    /// 歌曲行第二行文字。
    func rowSubtitle(_ detail: TrackRowDetail) -> String? {
        switch detail {
        case .artistAndAlbum:
            if let albumTitle, !albumTitle.isEmpty { return "\(artistName) · \(albumTitle)" }
            return artistName
        case .artist:
            return artistName
        case .album:
            return albumTitle ?? artistName
        case let .text(text):
            return text
        case .none:
            return nil
        }
    }

    /// VoiceOver 朗读内容：标题、艺人、专辑、可播性。
    func accessibilityDescription(playability: Playability) -> String {
        var parts = [title, artistName]
        if let albumTitle, !albumTitle.isEmpty { parts.append(albumTitle) }
        switch playability {
        case .playable: break
        case .requiresSubscription: parts.append(String(localized: "需要订阅"))
        case .unavailable: parts.append(String(localized: "不可播放"))
        }
        return parts.joined(separator: "，")
    }
}

/// 整个列表的“播放”“随机播放”（专辑、歌单、艺人热门歌曲）。
/// 没有可播的曲目时：有需要订阅的 → 打开官方订阅页；否则提示没有可播放的歌曲。
enum TrackListPlayback {
    static func play(_ tracks: [TrackItem], shuffled: Bool, player: PlayerCoordinator, router: AppRouter) async {
        let playable = tracks.filter { player.playability(of: $0) == .playable }
        guard let first = tracks.firstIndex(where: { player.playability(of: $0) == .playable }) else {
            if let locked = tracks.first(where: { player.playability(of: $0) == .requiresSubscription }) {
                router.presentSubscriptionOffer(itemID: locked.ref.catalogId, message: .playMusic)
            } else {
                router.showNotice(String(localized: "没有可以播放的歌曲"), systemImage: "nosign")
            }
            return
        }
        if shuffled {
            await player.play(playable.shuffled(), startAt: 0)
        } else {
            await player.play(tracks, startAt: first)
        }
    }
}
