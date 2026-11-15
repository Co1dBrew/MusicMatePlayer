import SwiftUI

/// 专辑 / 歌单 / 艺人详情的值类型路由。
///
/// 进入：`NavigationLink(value: MusicDetailRoute.album(album)) { … }`；
/// 注册：所在 NavigationStack 的**根视图**调用一次 `.musicDetailDestinations()`（搜索页已注册；资料库等其他标签各自注册一次），
/// 详情页之间的跳转（艺人 → 专辑）复用同一注册，详情页自身不要再注册。
nonisolated enum MusicDetailRoute: Hashable, Sendable {
    case album(AlbumItem)
    case playlist(PlaylistItem)
    case artist(ArtistItem)
}

extension View {
    /// 为所在 NavigationStack 注册 `MusicDetailRoute` 的目的页；目的页挂 `.extendsToDockedPlayer()`（常驻栏旁铺满，GAP1）。
    func musicDetailDestinations() -> some View {
        navigationDestination(for: MusicDetailRoute.self) { route in
            Group {
                switch route {
                case .album(let album): AlbumDetailView(album: album)
                case .playlist(let playlist): PlaylistDetailView(playlist: playlist)
                case .artist(let artist): ArtistDetailView(artist: artist)
                }
            }
            .extendsToDockedPlayer()
        }
    }
}

/// 详情页加载状态。
enum DetailLoadState<Value> {
    case loading
    case loaded(Value)
    case failed(MusicDataError)

    var value: Value? {
        if case .loaded(let value) = self { return value }
        return nil
    }
}

// MARK: - 状态视图

/// 空 / 失败 / 提示状态（主题字体与颜色）。有 `actionTitle` 时显示一个按钮（重试等）。
struct MusicStatusView: View {
    let systemImage: String
    let title: String
    var message: String?
    var actionTitle: String?
    var action: (() -> Void)?

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .themedFont(.largeTitle)
                .foregroundStyle(theme.colors.textSecondary)
                .accessibilityHidden(true)
            Text(title)
                .themedFont(.title3, weight: .semibold)
                .foregroundStyle(theme.colors.textPrimary)
                .multilineTextAlignment(.center)
            if let message {
                Text(message)
                    .themedFont(.callout)
                    .foregroundStyle(theme.colors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle).frame(minWidth: 120)
                }
                .buttonStyle(.themedPrimary)
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 40)
        .frame(maxWidth: .infinity)
    }
}

/// 加载中。
struct MusicLoadingView: View {
    let title: String

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
            Text(title)
                .themedFont(.callout)
                .foregroundStyle(theme.colors.textSecondary)
        }
        .padding(.vertical, 40)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// 详情页里放在 List 中的加载 / 失败 / 空状态行。
struct DetailStatusRow<Value>: View {
    let state: DetailLoadState<Value>
    let emptyTitle: String
    let retry: () -> Void

    var body: some View {
        Group {
            switch state {
            case .loading:
                MusicLoadingView(title: String(localized: "正在加载…"))
            case .failed(let error):
                MusicStatusView(
                    systemImage: "exclamationmark.triangle",
                    title: String(localized: "加载失败"),
                    message: error.localizedDescription,
                    actionTitle: String(localized: "重试"),
                    action: retry
                )
            case .loaded:
                MusicStatusView(systemImage: "music.note", title: emptyTitle)
            }
        }
        .listRowSeparator(.hidden)
        .themedListRowBackground()
    }
}

// MARK: - 卡片与头部

/// 专辑 / 歌单 / 艺人卡片（搜索结果横排、艺人页专辑网格）。放进 `NavigationLink(value:)`，外面加 `.buttonStyle(.plain)`。
struct CollectionCard: View {
    let artwork: ArtworkSource?
    let title: String
    var subtitle: String?
    var size: CGFloat = 140
    var circular = false
    /// VoiceOver 朗读的类别（“专辑”“歌单”“艺人”）。
    let kind: String

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: circular ? .center : .leading, spacing: 4) {
            if circular {
                ArtworkView(source: artwork, size: size).clipShape(Circle())
            } else {
                ArtworkView(source: artwork, size: size)
            }
            Text(title)
                .themedFont(.subheadline, weight: .medium)
                .foregroundStyle(theme.colors.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(circular ? .center : .leading)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .themedFont(.caption)
                    .foregroundStyle(theme.colors.textSecondary)
                    .lineLimit(1)
            }
        }
        .frame(width: size, alignment: circular ? .top : .topLeading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text([kind, title, subtitle].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "，")))
    }
}

/// 详情页头部：封面、标题、副标题、说明、“播放”“随机播放”。
struct DetailHeader: View {
    let artwork: ArtworkSource?
    let title: String
    var subtitle: String?
    var caption: String?
    var circular = false
    /// 播放按钮使用的曲目；为空（加载中、没有曲目）时按钮停用。
    let tracks: [TrackItem]

    @Environment(PlayerCoordinator.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 10) {
            Group {
                if circular {
                    ArtworkView(source: artwork, size: 180).clipShape(Circle())
                } else {
                    ArtworkView(source: artwork, size: 220)
                }
            }
            .padding(.bottom, 6)
            Text(title)
                .themedFont(.title2, weight: .bold)
                .foregroundStyle(theme.colors.textPrimary)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .themedFont(.headline)
                    .foregroundStyle(theme.colors.accent)
                    .multilineTextAlignment(.center)
            }
            if let caption, !caption.isEmpty {
                Text(caption)
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
            }
            HStack(spacing: 12) {
                Button { play(shuffled: false) } label: {
                    Label("播放", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                Button { play(shuffled: true) } label: {
                    Label("随机播放", systemImage: "shuffle").frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.themedPrimary)
            .disabled(tracks.isEmpty)
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private func play(shuffled: Bool) {
        let tracks = tracks, player = player, router = router
        Task { await TrackListPlayback.play(tracks, shuffled: shuffled, player: player, router: router) }
    }
}

/// List 分组标题（主题字体）。
struct DetailSectionHeader: View {
    let title: String

    @Environment(\.theme) private var theme

    var body: some View {
        Text(title)
            .themedFont(.title3, weight: .bold)
            .foregroundStyle(theme.colors.textPrimary)
            .textCase(nil)
            .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    /// 详情 / 搜索页 List 的统一外观（主题背景、无系统底色）。
    func musicListStyle() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .themedBackground()
    }
}
