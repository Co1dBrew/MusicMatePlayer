import MusicMateCore
import SwiftUI

/// 播放队列：当前曲目（高亮）+ 接下来的条目（`TrackRowLabel`）。
/// 删除（左滑或“编辑”）、拖动排序都交给协调器（`NowPlayingActions`）；VoiceOver 另有“上移 / 下移 / 从队列移除”。
/// 正在播放的曲目不能移除，尝试时给出提示；示例内容模式只显示、不可编辑。
/// 播电台时（`QueueEditingPolicy`）：标题换成电台名（直播电台加“直播”），下面说明“电台的曲目由 Apple Music 安排”，
/// 不显示“编辑”、左滑删除、拖动排序与 VoiceOver 的上移 / 下移 / 移除。
/// 标题栏、分区标题与各行的左右内边距统一取 `horizontalInset`（主题 spacing）：内嵌卡片、常驻栏和 sheet 里都不贴边
/// （plain List 默认的行边距在卡片里会变成 0，Duo 内屏实测行与分区标题贴着卡片边）。行底色（当前曲目高亮）仍铺满整行。
/// 点“接下来”的某一行跳过去播放（`NowPlayingActions.play`，VoiceOver 动作“播放这首”）；点“正在播放”那一行不做事；
/// 编辑模式下、电台（`QueueEditingPolicy` 的 `.jump`）与示例内容不跳转。点按与左滑删除、拖动排序互不影响。
/// 紧凑样式（`isCompact`，常驻栏用）：标题行更矮；“正在播放 / 接下来”改成同一分区里的矮标签行（小字、不吸顶，
/// 省掉 plain List 分区标题上方的系统留白）；曲目行高不变（保证点按区域）。
struct QueueView: View {
    let source: NowPlayingSource
    let actions: NowPlayingActions
    /// 以 sheet 打开时的“完成”；内嵌在页面里时为 nil。
    let onDone: (() -> Void)?
    let isCompact: Bool

    @Environment(\.theme) private var theme
    @State private var editMode: EditMode = .inactive
    @State private var hint: String?

    init(source: NowPlayingSource, actions: NowPlayingActions, onDone: (() -> Void)? = nil, isCompact: Bool = false) {
        self.source = source
        self.actions = actions
        self.onDone = onDone
        self.isCompact = isCompact
    }

    /// 标题行按钮（“编辑”“完成”）的高度：常规 44 pt；紧凑 32 pt（宽度仍至少 44）。
    nonisolated static func headerButtonHeight(isCompact: Bool) -> CGFloat {
        isCompact ? 32 : 44
    }

    /// 队列的左右内边距：主题 `spacing`（8–24），至少 12。内嵌队列上方的控件也用它，与队列行左右对齐。
    nonisolated static func horizontalInset(spacing: Double) -> CGFloat {
        max(12, CGFloat(spacing))
    }

    private var inset: CGFloat { Self.horizontalInset(spacing: theme.shape.spacing) }

    var body: some View {
        let queue = source.queue
        let currentIndex = source.currentIndex.flatMap { queue.indices.contains($0) ? $0 : nil }
        let start = QueueIndexMapping.upcomingStart(currentIndex: currentIndex, count: queue.count)
        let upcoming = Array(queue[start...])
        let policy = source.queuePolicy
        let editable = actions.isInteractive && policy.allowsQueueEditing
        let canEdit = editable && !upcoming.isEmpty
        let canJump = actions.isInteractive && policy.allows(.jump)
        VStack(spacing: 0) {
            header(canEdit: canEdit, station: policy.station)
            if let note = policy.queueNote {
                Text(note)
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, inset)
                    .padding(.bottom, 6)
            }
            if queue.isEmpty {
                emptyState
            } else {
                list(current: currentIndex.map { queue[$0] }, upcoming: upcoming, start: start, editable: editable, canJump: canJump)
            }
        }
        .environment(\.editMode, $editMode)
        .overlay(alignment: .bottom) { hintBanner }
        .onChange(of: canEdit) { _, editable in
            if !editable { editMode = .inactive }
        }
    }

    private func header(canEdit: Bool, station: StationItem?) -> some View {
        HStack(spacing: 12) {
            if let station {
                stationTitle(station)
            } else {
                Text("播放队列")
                    .themedFont(isCompact ? .subheadline : .headline, weight: .semibold)
                    .foregroundStyle(theme.colors.textPrimary)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            if canEdit {
                Button {
                    editMode = editMode.isEditing ? .inactive : .active
                } label: {
                    (editMode.isEditing ? Text("完成编辑") : Text("编辑"))
                        .themedFont(.subheadline, weight: .semibold)
                        .frame(minWidth: 44, minHeight: Self.headerButtonHeight(isCompact: isCompact))
                        .contentShape(Rectangle())
                }
                .foregroundStyle(theme.colors.accent)
            }
            if let onDone {
                Button(action: onDone) {
                    Text("完成")
                        .themedFont(.subheadline, weight: .semibold)
                        .frame(minWidth: 44, minHeight: Self.headerButtonHeight(isCompact: isCompact))
                        .contentShape(Rectangle())
                }
                .foregroundStyle(theme.colors.accent)
            }
        }
        .padding(.horizontal, inset)
    }

    /// 电台时的标题：小字“电台”+ 电台名（直播电台加“直播”）。
    private func stationTitle(_ station: StationItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("电台")
                .themedFont(.caption, weight: .semibold)
                .foregroundStyle(theme.colors.textSecondary)
            HStack(spacing: 6) {
                Text(verbatim: station.name)
                    .themedFont(.headline, weight: .semibold)
                    .foregroundStyle(theme.colors.textPrimary)
                    .lineLimit(1)
                if station.isLive {
                    StationLiveBadge()
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(station.isLive ? Text("电台：\(station.name)，直播") : Text("电台：\(station.name)"))
        .accessibilityAddTraits(.isHeader)
    }

    private func list(current: QueueItem?, upcoming: [QueueItem], start: Int, editable: Bool, canJump: Bool) -> some View {
        let compact = isCompact
        return List {
            if compact {
                // 紧凑：plain List 的分区标题上方有一段系统留白（Duo 常驻栏实测每个约 25 pt），
                // 改成两行矮的标签行、全在一个分区里（不吸顶）；曲目行不变。
                Section {
                    if let current {
                        compactSectionLabel("正在播放")
                        currentRow(current, editable: editable)
                    }
                    compactSectionLabel("接下来")
                    upcomingContent(upcoming, start: start, editable: editable, canJump: canJump)
                }
            } else {
                if let current {
                    Section {
                        currentRow(current, editable: editable)
                    } header: {
                        sectionHeader("正在播放")
                    }
                }
                Section {
                    upcomingContent(upcoming, start: start, editable: editable, canJump: canJump)
                } header: {
                    sectionHeader("接下来")
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // 紧凑：标签行不按系统的最小行高（44）撑高；曲目行本身高于 44，不受影响。
        .transformEnvironment(\.defaultMinListRowHeight) { height in
            if compact { height = 0 }
        }
    }

    @ViewBuilder
    private func upcomingContent(_ upcoming: [QueueItem], start: Int, editable: Bool, canJump: Bool) -> some View {
        if upcoming.isEmpty {
            Text("后面没有其他歌曲")
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.textSecondary)
                .listRowBackground(Color.clear)
                .listRowInsets(.horizontal, inset)
        } else {
            ForEach(Array(upcoming.enumerated()), id: \.element.id) { offset, item in
                upcomingRow(item, offset: offset, count: upcoming.count, start: start, editable: editable, canJump: canJump)
            }
            .onDelete(perform: editable ? { offsets in
                for offset in offsets {
                    actions.remove(upcoming[offset])
                }
            } : nil)
            .onMove(perform: editable ? { from, to in
                actions.moveUpcoming(from: from, to: to, upcomingStart: start)
            } : nil)
        }
    }

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .themedFont(.footnote, weight: .semibold)
            .foregroundStyle(theme.colors.textSecondary)
            .listRowInsets(.horizontal, inset)
    }

    /// 紧凑样式的分区标签：一行小字（约 24 pt 高），不可删除、不可拖动，VoiceOver 仍读作标题。
    private func compactSectionLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .themedFont(.caption, weight: .semibold)
            .foregroundStyle(theme.colors.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .listRowInsets(EdgeInsets(top: 6, leading: inset, bottom: 2, trailing: inset))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .deleteDisabled(true)
            .moveDisabled(true)
    }

    private func currentRow(_ item: QueueItem, editable: Bool) -> some View {
        TrackRowLabel(track: item.track, playability: source.playability(of: item.track), leading: .artwork, detail: .artist) {
            Image(systemName: "speaker.wave.2.fill")
                .foregroundStyle(theme.colors.accent)
                .accessibilityHidden(true)
        }
        .accessibilityValue(Text("正在播放"))
        .listRowBackground(theme.colors.accent.opacity(0.14))
        .listRowInsets(.horizontal, inset)
        .deleteDisabled(true)
        .moveDisabled(true)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if editable {
                Button {
                    showHint(String(localized: "正在播放的歌曲不能从队列移除。"))
                } label: {
                    Label("移除", systemImage: "minus.circle")
                }
                .tint(theme.colors.textSecondary)
            }
        }
    }

    /// “接下来”的一行：点按跳过去播放（编辑模式下不跳转，左滑与拖动交给 List）。
    private func upcomingRow(_ item: QueueItem, offset: Int, count: Int, start: Int, editable: Bool, canJump: Bool) -> some View {
        let jumpable = canJump && !editMode.isEditing
        return TrackRowLabel(track: item.track, playability: source.playability(of: item.track), leading: .artwork, detail: .artist)
            .contentShape(Rectangle())
            .onTapGesture {
                guard jumpable else { return }
                Task { await actions.play(item) }
            }
            .accessibilityAddTraits(jumpable ? .isButton : [])
            .listRowBackground(Color.clear)
            .listRowInsets(.horizontal, inset)
            .deleteDisabled(!editable)
            .moveDisabled(!editable)
            .accessibilityActions {
                if jumpable {
                    Button("播放这首") {
                        Task { await actions.play(item) }
                    }
                }
                if editable {
                    if offset > 0 {
                        Button("上移") {
                            actions.moveUpcoming(from: [offset], to: offset - 1, upcomingStart: start)
                        }
                    }
                    if offset < count - 1 {
                        Button("下移") {
                            actions.moveUpcoming(from: [offset], to: offset + 2, upcomingStart: start)
                        }
                    }
                    Button("从队列移除") {
                        actions.remove(item)
                    }
                }
            }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "music.note.list")
                .themedFont(.largeTitle)
                .foregroundStyle(theme.colors.textSecondary)
                .accessibilityHidden(true)
            Text("队列为空")
                .themedFont(.headline, weight: .semibold)
                .foregroundStyle(theme.colors.textPrimary)
            Text("在搜索或资料库里长按歌曲，选“下一首播放”或“加入队列”。")
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var hintBanner: some View {
        if let hint {
            Text(hint)
                .themedFont(.footnote, weight: .semibold)
                .foregroundStyle(theme.colors.onAccent)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Capsule().fill(theme.colors.accent))
                .padding(12)
                .onTapGesture { self.hint = nil }
                .task(id: hint) {
                    try? await Task.sleep(for: .seconds(3))
                    if self.hint == hint { self.hint = nil }
                }
        }
    }

    private func showHint(_ message: String) {
        hint = message
        AccessibilityNotification.Announcement(message).post()
    }
}
