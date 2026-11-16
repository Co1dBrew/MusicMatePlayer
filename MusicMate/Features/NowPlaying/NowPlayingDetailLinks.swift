import Observation
import SwiftUI

/// 正在播放页 / 常驻栏里点歌名、艺人名：经 `MusicRepository` 找到这首歌所在的专辑 / 它的艺人，成功后交给
/// `AppRouter.openDetail(_:)`（收起完整播放器、在当前标签推入；主题、设置标签改去资料库）。
/// 一次只解析一个（`resolving` 非 nil 时再点不做事，界面据此显示小进度）；多位艺人时先放进 `artistChoices` 让用户选。
/// 找不到 / 失败只给轻提示（`router.showNotice`），不跳转；取消（视图消失）时不提示、不跳转。
@MainActor
@Observable
final class NowPlayingDetailLinks {
    enum Target: Hashable {
        case album
        case artist
    }

    static let albumNotFoundMessage = String(localized: "找不到这首歌所在的专辑")
    static let artistNotFoundMessage = String(localized: "找不到这位艺人")

    /// 正在解析的目标；nil 表示空闲。
    private(set) var resolving: Target?
    /// 多位艺人时待选择的艺人（确认对话框）；nil 表示不显示。
    var artistChoices: [ArtistItem]?

    @ObservationIgnored private var task: Task<Void, Never>?

    /// 能否点：真实曲目（不是引擎认不出来的占位条目）。电台、猜你喜欢流里的真实曲目照常可点。
    static func isLinkable(_ track: TrackItem) -> Bool {
        !track.isPlaybackPlaceholder
    }

    /// 点歌名（界面用；后台解析，视图消失时 `cancel()`）。
    func openAlbum(of track: TrackItem, repository: any MusicRepository, router: AppRouter) {
        guard resolving == nil else { return }
        task = Task { await resolveAlbum(of: track, repository: repository, router: router) }
    }

    /// 点艺人名（界面用；后台解析，视图消失时 `cancel()`）。
    func openArtist(of track: TrackItem, repository: any MusicRepository, router: AppRouter) {
        guard resolving == nil else { return }
        task = Task { await resolveArtist(of: track, repository: repository, router: router) }
    }

    /// 多位艺人时选定一位。
    func choose(_ artist: ArtistItem, router: AppRouter) {
        artistChoices = nil
        router.openDetail(.artist(artist))
    }

    /// 取消进行中的解析（视图消失）：不提示、不跳转。
    func cancel() {
        task?.cancel()
        task = nil
    }

    func resolveAlbum(of track: TrackItem, repository: any MusicRepository, router: AppRouter) async {
        guard resolving == nil, Self.isLinkable(track) else { return }
        resolving = .album
        defer { resolving = nil }
        do {
            let album = try await repository.album(containing: track)
            guard !Task.isCancelled else { return }
            if let album {
                router.openDetail(.album(album))
            } else {
                router.showNotice(Self.albumNotFoundMessage, systemImage: "exclamationmark.circle")
            }
        } catch {
            guard !Self.isCancellation(error) else { return }
            router.showNotice(Self.albumNotFoundMessage, systemImage: "exclamationmark.circle")
        }
    }

    func resolveArtist(of track: TrackItem, repository: any MusicRepository, router: AppRouter) async {
        guard resolving == nil, Self.isLinkable(track) else { return }
        resolving = .artist
        defer { resolving = nil }
        do {
            let artists = try await repository.artists(of: track)
            guard !Task.isCancelled else { return }
            switch artists.count {
            case 0: router.showNotice(Self.artistNotFoundMessage, systemImage: "exclamationmark.circle")
            case 1: router.openDetail(.artist(artists[0]))
            default: artistChoices = artists
            }
        } catch {
            guard !Self.isCancellation(error) else { return }
            router.showNotice(Self.artistNotFoundMessage, systemImage: "exclamationmark.circle")
        }
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? MusicDataError) == .cancelled || Task.isCancelled
    }
}

// MARK: - 界面

/// `NowPlayingTrackInfo` 里的歌名与艺人名：实时页里真实曲目的歌名前往所在专辑、艺人名前往艺人页（多位艺人时弹出选择）；
/// 示例内容（主题预览）与占位条目只是文字。外观与原来的文字相同，只多按压态；解析中名字旁显示小进度、两个按钮都不响应。
struct NowPlayingTrackTitleLinks: View {
    let track: TrackItem
    let isInteractive: Bool
    let alignment: HorizontalAlignment
    let lineLimit: Int?

    @Environment(\.theme) private var theme

    var body: some View {
        if isInteractive, NowPlayingDetailLinks.isLinkable(track) {
            LinkedTitles(track: track, alignment: alignment, title: title, artist: artist)
        } else {
            title
            artist
        }
    }

    private var title: some View {
        Text(track.title)
            .themedFont(.title2, weight: .bold)
            .foregroundStyle(theme.colors.textPrimary)
            .lineLimit(lineLimit)
    }

    private var artist: some View {
        Text(track.artistName)
            .themedFont(.body)
            .foregroundStyle(theme.colors.textSecondary)
            .lineLimit(lineLimit)
    }

    /// 可点的版本（只在实时页里建，才读 App 环境）。
    private struct LinkedTitles<Title: View, Artist: View>: View {
        let track: TrackItem
        let alignment: HorizontalAlignment
        let title: Title
        let artist: Artist

        @Environment(AppEnvironment.self) private var environment
        @Environment(AppRouter.self) private var router
        @Environment(\.theme) private var theme
        @State private var links = NowPlayingDetailLinks()

        var body: some View {
            VStack(alignment: alignment, spacing: 4) {
                Button {
                    links.openAlbum(of: track, repository: environment.repository, router: router)
                } label: {
                    label(title, isResolving: links.resolving == .album)
                }
                .accessibilityLabel(Text("\(track.title)，前往专辑"))
                .accessibilityValue(links.resolving == .album ? Text("正在查找") : Text(verbatim: ""))

                if !track.artistName.isEmpty {
                    Button {
                        links.openArtist(of: track, repository: environment.repository, router: router)
                    } label: {
                        label(artist, isResolving: links.resolving == .artist)
                    }
                    .accessibilityLabel(Text("\(track.artistName)，前往艺人"))
                    .accessibilityValue(links.resolving == .artist ? Text("正在查找") : Text(verbatim: ""))
                    // 艺人名一行（正文字号）加上下 6 pt 仍不到 44 pt：点按区往下补足（外观、排版不变）。
                    .buttonStyle(NowPlayingTextLinkStyle(minimumHitHeight: 44))
                    .confirmationDialog(
                        "选择艺人",
                        isPresented: isChoosingArtist,
                        titleVisibility: .visible,
                        presenting: links.artistChoices
                    ) { artists in
                        ForEach(artists) { artist in
                            Button(artist.name) { links.choose(artist, router: router) }
                        }
                    }
                }
            }
            .buttonStyle(NowPlayingTextLinkStyle())
            .disabled(links.resolving != nil)
            .onDisappear { links.cancel() }
        }

        private func label(_ text: some View, isResolving: Bool) -> some View {
            HStack(spacing: 6) {
                text
                if isResolving {
                    ProgressView()
                        .controlSize(.small)
                        .tint(theme.colors.textSecondary)
                        .accessibilityHidden(true)
                }
            }
        }

        private var isChoosingArtist: Binding<Bool> {
            Binding(
                get: { links.artistChoices != nil },
                set: { if !$0 { links.artistChoices = nil } }
            )
        }
    }
}

/// 歌名 / 艺人名按钮：外观就是原来的文字，按下时变淡；点按区上下各多 6 pt（不改变排版），文字行高不足 44 pt 时好点一些。
/// 显式样式也让常驻栏 List 行里的两个按钮各自响应，不把整行变成点按区。
/// `minimumHitHeight`：点按区（含上下 6 pt）至少这么高，不够时只往下补（上面是歌名，不往上多占），同样不改变排版。
private struct NowPlayingTextLinkStyle: ButtonStyle {
    var minimumHitHeight: CGFloat = 0

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            // 只用来点按的透明区，顶边与上面的点按区对齐、至少 `minimumHitHeight` 高；背景不参与排版。
            .background(alignment: .top) {
                Color.clear
                    .frame(minHeight: minimumHitHeight)
                    .contentShape(Rectangle())
            }
            .padding(.vertical, -6)
            .opacity(configuration.isPressed ? 0.5 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - 标签导航栈里推入

extension View {
    /// 标签根视图（在 NavigationStack **里面**）用：取走 `AppRouter.pendingDetail` 里给本标签的详情页，用
    /// `.musicDetailDestination(_:)` 的状态推入（不重复注册 `musicDetailDestinations()`，栈里其余链接照常靠根视图的注册）。
    /// 只挂在能推入音乐详情的标签上（`AppTab.showsMusicDetails`：首页、搜索、资料库）。
    func pendingMusicDetail(for tab: AppTab) -> some View {
        modifier(PendingMusicDetailHost(tab: tab))
    }
}

private struct PendingMusicDetailHost: ViewModifier {
    let tab: AppTab

    @Environment(AppRouter.self) private var router
    @State private var route: MusicDetailRoute?

    func body(content: Content) -> some View {
        content
            .musicDetailDestination($route)
            // 刚切到的标签第一次出现时取（标签内容按需加载），已加载的标签观察到新请求时取。
            .onAppear(perform: consume)
            .onChange(of: router.pendingDetail) { consume() }
    }

    private func consume() {
        guard let next = router.takePendingDetail(for: tab) else { return }
        route = next
    }
}
