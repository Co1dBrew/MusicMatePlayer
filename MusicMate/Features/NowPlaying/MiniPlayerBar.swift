import MusicMateCore
import SwiftUI

/// 迷你播放条显示的内容（纯数据，单测覆盖）。没有当前曲目时为 nil：iOS 26.1+ 不显示播放条，26.0 显示“未在播放”。
/// 冷启动恢复后 PlayerCoordinator 立即给出上次的曲目且为暂停，这里照常显示（不会开播）。
struct MiniPlayerBarState: Hashable {
    let track: TrackItem
    /// 播放中或正在开播：按钮显示“暂停”。
    let isPlaying: Bool
    /// 有下一首可切（不在队尾，或开了重复）。
    let canSkipToNext: Bool
    /// 正在播放的电台名（播普通列表为 nil）。
    let stationName: String?

    init?(
        nowPlaying: TrackItem?,
        status: PlayerStatus,
        queueCount: Int,
        currentIndex: Int?,
        repeatMode: RepeatMode,
        stationName: String? = nil
    ) {
        guard let nowPlaying else { return nil }
        track = nowPlaying
        isPlaying = status == .playing || status == .loading
        let hasNext = currentIndex.map { $0 < queueCount - 1 } ?? false
        canSkipToNext = queueCount > 0 && (hasNext || repeatMode != .off)
        self.stationName = stationName
    }

    init?(player: PlayerCoordinator) {
        self.init(
            nowPlaying: player.nowPlaying,
            status: player.status,
            queueCount: player.queue.count,
            currentIndex: player.currentIndex,
            repeatMode: player.repeatMode,
            stationName: player.currentStation?.name
        )
    }

    /// 副标题：艺人；播电台时为“艺人 · 电台名”（艺人为空时只有电台名）。
    var subtitle: String {
        guard let stationName, !stationName.isEmpty else { return track.artistName }
        return track.artistName.isEmpty ? stationName : "\(track.artistName) · \(stationName)"
    }

    var playPauseTitle: String {
        isPlaying ? String(localized: "暂停") : String(localized: "播放")
    }

    var playPauseSystemImage: String {
        isPlaying ? "pause.fill" : "play.fill"
    }
}

extension View {
    /// 在 TabView 上挂迷你播放条（`.tabViewBottomAccessory`）。iOS 26.1+ 只在有当前曲目时显示；
    /// 26.0 没有 `isEnabled:` 版本，附件始终挂着，无曲目时为“未在播放”。
    /// `isSuppressed`：宽布局显示常驻“正在播放 / 队列”栏时传 true，迷你播放条不显示
    /// （26.1+ 关掉附件；26.0 附件关不掉，内容留空，取舍见 `MiniPlayerAccessory`）。
    func miniPlayerAccessory(isSuppressed: Bool = false) -> some View {
        modifier(MiniPlayerAccessory(isSuppressed: isSuppressed))
    }
}

private struct MiniPlayerAccessory: ViewModifier {
    /// 常驻栏显示中：迷你播放条不显示（两者互斥，`AdaptiveLayoutPolicy.showsMiniPlayer`）。
    let isSuppressed: Bool
    @Environment(PlayerCoordinator.self) private var player

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: AdaptiveLayoutPolicy.showsMiniPlayer(
                isDockedPlayerVisible: isSuppressed, hasCurrentTrack: player.nowPlaying != nil
            )) {
                MiniPlayerBar()
            }
        } else {
            // iOS 26.0：没有 `isEnabled:`，附件始终挂着；常驻栏显示时只把附件内容留空。
            // 取舍：按条件挂 / 不挂附件（if / else 两个分支）能连附件一起去掉，但两个分支是不同的视图身份，跨过 860 pt 阈值
            // （旋转、分屏 / 台前调度调整窗口、Duo 横竖持）时 TabView 会被重建：各标签的 NavigationStack 退回根页、标签里的
            // @State 重置（选中的标签在 router 里，不受影响），违背“旋转 / 开合只是视图变化、各标签状态保留”（MainTabView）。
            // 留空内容不改变视图结构、不丢状态，代价是系统很可能仍画一个空的附件胶囊（26.0 无法关掉；未在 26.0 真机确认，
            // 见 M0 F8 / F12）。只影响 iOS 26.0，26.1+ 走上面的分支。
            content.tabViewBottomAccessory {
                if AdaptiveLayoutPolicy.showsMiniPlayerInPersistentAccessory(isDockedPlayerVisible: isSuppressed) {
                    MiniPlayerBar()
                }
            }
        }
    }
}

/// 迷你播放条：封面、标题 / 艺人、播放 / 暂停、下一首；点击封面与标题打开完整播放器。
/// 标签栏收起（`.inline`）时变窄：只留封面、标题与播放 / 暂停。
struct MiniPlayerBar: View {
    @Environment(PlayerCoordinator.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            if let state = MiniPlayerBarState(player: player) {
                bar(state)
            } else {
                idle
            }
        }
        // 播放条高度由系统决定，限制最大字号以免截断；完整播放器不受限。
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private var isInline: Bool { placement == .inline }
    private var artworkSize: CGFloat { isInline ? 28 : 36 }

    private func bar(_ state: MiniPlayerBarState) -> some View {
        HStack(spacing: 4) {
            Button {
                router.presentNowPlaying()
            } label: {
                HStack(spacing: 10) {
                    ArtworkView(source: state.track.artwork, size: artworkSize)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(state.track.title)
                            .themedFont(.subheadline, weight: .semibold)
                            .foregroundStyle(theme.colors.textPrimary)
                        if !isInline {
                            Text(state.subtitle)
                                .themedFont(.caption)
                                .foregroundStyle(theme.colors.textSecondary)
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("正在播放：\(state.track.title)，\(state.subtitle)"))
            .accessibilityHint(Text("打开播放页"))

            Button {
                Task { await player.togglePlayPause() }
            } label: {
                Label(state.playPauseTitle, systemImage: state.playPauseSystemImage)
            }
            .buttonStyle(.themedIcon(.title3))

            if !isInline {
                Button {
                    Task { await player.skipToNext() }
                } label: {
                    Label("下一首", systemImage: "forward.fill")
                }
                .buttonStyle(.themedIcon(.title3))
                .disabled(!state.canSkipToNext)
            }
        }
        .padding(.leading, isInline ? 8 : 12)
        .padding(.trailing, 6)
    }

    /// 只在 iOS 26.0 出现（没有曲目也必须显示播放条）。
    private var idle: some View {
        HStack(spacing: 10) {
            Image(systemName: "music.note")
                .themedFont(.subheadline, weight: .semibold)
                .foregroundStyle(theme.colors.textSecondary)
                .frame(width: artworkSize, height: artworkSize)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(theme.colors.surfaceSecondary))
                .accessibilityHidden(true)
            Text("未在播放")
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .accessibilityElement(children: .combine)
    }
}
