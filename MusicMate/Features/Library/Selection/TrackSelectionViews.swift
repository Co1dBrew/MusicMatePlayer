import SwiftUI

/// 选择模式下的歌曲行（资料库多选、重复曲目页共用）：左侧勾选圈 + `TrackRowLabel`（可播性标记照常显示），
/// 点按只切换勾选、不播放；没有长按 / 滑动的队列操作（批量操作在 `TrackSelectionBar`）。
/// VoiceOver 读作一个按钮，选中时带“已选定”特征；行尾属性等补充信息由外面 `.accessibilityValue(…)` 给出。
struct SelectableTrackRow<Trailing: View>: View {
    let track: TrackItem
    let isSelected: Bool
    var detail: TrackRowDetail
    let toggle: () -> Void
    let trailing: Trailing

    @Environment(PlayerCoordinator.self) private var player
    @Environment(\.theme) private var theme

    init(
        track: TrackItem,
        isSelected: Bool,
        detail: TrackRowDetail = .artistAndAlbum,
        toggle: @escaping () -> Void,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.track = track
        self.isSelected = isSelected
        self.detail = detail
        self.toggle = toggle
        self.trailing = trailing()
    }

    var body: some View {
        let playability = player.playability(of: track)
        Button(action: toggle) {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .themedFont(.title3)
                    .foregroundStyle(isSelected ? theme.colors.accent : theme.colors.textSecondary)
                    .frame(minWidth: 28)
                TrackRowLabel(track: track, playability: playability, detail: detail) { trailing }
            }
        }
        .accessibilityLabel(Text(track.accessibilityDescription(playability: playability)))
        .accessibilityHint(Text(isSelected ? String(localized: "点按取消选择") : String(localized: "点按选择")))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension SelectableTrackRow where Trailing == EmptyView {
    init(track: TrackItem, isSelected: Bool, detail: TrackRowDetail = .artistAndAlbum, toggle: @escaping () -> Void) {
        self.init(track: track, isSelected: isSelected, detail: detail, toggle: toggle) { EmptyView() }
    }
}

/// 多选的底部操作栏（挂在 `.safeAreaBar(edge: .bottom)`）：“已选 N 首”、“播放下一首”“稍后播放”“加入歌单…”，没选时按钮禁用。
///
/// - 加入队列只交可播放的曲目（`player.playNext` / `addToQueue`，队列为空时只建立队列、不开播），成功后提示并退出选择模式；
///   失败（`player.lastError`）由全局反馈显示，保留选择。
/// - “加入歌单…”把选中的曲目（按 `displayedTracks` 的显示顺序）交给调用方，由调用方弹出 `AddToPlaylistSheet`。
/// - 正在播放电台时不能插队（`QueueEditingPolicy`）：“播放下一首”“稍后播放”禁用，栏内说明“正在播放电台，不能加入队列”；“加入歌单…”照常。
struct TrackSelectionBar: View {
    let selection: TrackSelectionModel
    /// 当前列表的显示顺序（决定交出去的曲目顺序）。
    let displayedTracks: [TrackItem]
    let onAddToPlaylist: ([TrackItem]) -> Void

    @Environment(PlayerCoordinator.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme
    @State private var isEnqueuing = false

    var body: some View {
        let policy = QueueEditingPolicy(station: player.currentStation)
        VStack(spacing: 4) {
            Text(TrackSelectionText.selectedCount(selection.count))
                .themedFont(.footnote, weight: .semibold)
                .foregroundStyle(theme.colors.textSecondary)
            if let note = policy.insertUnavailableNote {
                Text(note)
                    .themedFont(.caption)
                    .foregroundStyle(theme.colors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 8) {
                Group {
                    action(String(localized: "播放下一首"), systemImage: "text.line.first.and.arrowtriangle.forward") {
                        enqueue(next: true)
                    }
                    action(String(localized: "稍后播放"), systemImage: "text.line.last.and.arrowtriangle.forward") {
                        enqueue(next: false)
                    }
                }
                .disabled(!policy.allows(.insert))
                action(String(localized: "加入歌单…"), systemImage: "text.badge.plus") {
                    onAddToPlaylist(selection.selectedTracks(orderedBy: displayedTracks))
                }
            }
            .disabled(selection.isEmpty || isEnqueuing)
        }
        .frame(maxWidth: .infinity)
        .themedCard()
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func action(_ title: String, systemImage: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .themedFont(.title3)
                    .accessibilityHidden(true)
                Text(title)
                    .themedFont(.caption, weight: .medium)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text(title))
    }

    private func enqueue(next: Bool) {
        let tracks = selection.selectedTracks(orderedBy: displayedTracks)
        let playable = tracks.filter { player.playability(of: $0) == .playable }
        guard !playable.isEmpty else {
            router.showNotice(TrackSelectionText.nothingPlayable, systemImage: "nosign")
            return
        }
        let player = player, router = router, selection = selection
        let skipped = tracks.count - playable.count
        isEnqueuing = true
        Task {
            if next {
                await player.playNext(playable)
            } else {
                await player.addToQueue(playable)
            }
            isEnqueuing = false
            guard player.lastError == nil else { return }
            router.showNotice(
                TrackSelectionText.queuedNotice(count: playable.count, skipped: skipped, next: next),
                systemImage: next ? "text.line.first.and.arrowtriangle.forward" : "text.line.last.and.arrowtriangle.forward"
            )
            selection.end()
        }
    }
}
