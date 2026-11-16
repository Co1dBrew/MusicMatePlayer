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

/// 多选的底部操作栏（挂在 `.safeAreaBar(edge: .bottom)`，贴底部）：单行紧凑栏（约 48 pt 高），左侧小字“已选 N 首”，
/// 右侧“播放下一首”“稍后播放”“加入歌单…”三个小按钮（小图标 + 小字；放不下时只留图标，无障碍标签不变），没选时按钮禁用。
///
/// - 加入队列只交可播放的曲目（`player.playNext` / `addToQueue`，队列为空时只建立队列、不开播），成功后提示并退出选择模式；
///   失败（`player.lastError`）由全局反馈显示，保留选择。
/// - “加入歌单…”把选中的曲目（按 `displayedTracks` 的显示顺序）交给调用方，由调用方决定加到哪里：资料库 / 重复歌曲页弹出
///   `AddToPlaylistSheet`（Apple Music 歌单）；每日推荐页把按钮名改为“添加到歌单…”（`addToPlaylistTitle`），弹出 MusicMate 歌单选择器。
/// - 正在播放电台或个性化流时不能插队（`QueueEditingPolicy`）：“播放下一首”“稍后播放”禁用，栏内首行小字说明“正在播放电台，不能加入队列”；“加入歌单…”照常。
struct TrackSelectionBar: View {
    let selection: TrackSelectionModel
    /// 当前列表的显示顺序（决定交出去的曲目顺序）。
    let displayedTracks: [TrackItem]
    /// 加入歌单按钮的名称（默认“加入歌单…”）。
    var addToPlaylistTitle = String(localized: "加入歌单…")
    let onAddToPlaylist: ([TrackItem]) -> Void

    @Environment(PlayerCoordinator.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme
    @State private var isEnqueuing = false

    var body: some View {
        let policy = player.queueEditingPolicy
        VStack(alignment: .leading, spacing: 0) {
            if let note = policy.insertUnavailableNote {
                Text(note)
                    .themedFont(.caption2)
                    .foregroundStyle(theme.colors.textSecondary)
                    .lineLimit(2)
                    .padding(.top, 6)
            }
            // 放得下时按钮带小字，否则只留图标。
            ViewThatFits(in: .horizontal) {
                row(policy: policy, showsTitles: true)
                row(policy: policy, showsTitles: false)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedCard(padded: false)
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }

    private func row(policy: QueueEditingPolicy, showsTitles: Bool) -> some View {
        HStack(spacing: 2) {
            Text(TrackSelectionText.selectedCount(selection.count))
                .themedFont(.footnote, weight: .semibold)
                .foregroundStyle(theme.colors.textSecondary)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 8)
            Group {
                Group {
                    action(
                        String(localized: "播放下一首"), systemImage: "text.line.first.and.arrowtriangle.forward",
                        showsTitle: showsTitles
                    ) {
                        enqueue(next: true)
                    }
                    action(
                        String(localized: "稍后播放"), systemImage: "text.line.last.and.arrowtriangle.forward",
                        showsTitle: showsTitles
                    ) {
                        enqueue(next: false)
                    }
                }
                .disabled(!policy.allows(.insert))
                action(addToPlaylistTitle, systemImage: "text.badge.plus", showsTitle: showsTitles) {
                    onAddToPlaylist(selection.selectedTracks(orderedBy: displayedTracks))
                }
            }
            .disabled(selection.isEmpty || isEnqueuing)
        }
        .frame(minHeight: 48)
    }

    private func action(
        _ title: String, systemImage: String, showsTitle: Bool, perform: @escaping () -> Void
    ) -> some View {
        Button(action: perform) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .themedFont(.footnote, weight: .semibold)
                    .accessibilityHidden(true)
                if showsTitle {
                    Text(title)
                        .themedFont(.caption, weight: .medium)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 6)
            .frame(minWidth: 44, minHeight: 44)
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
