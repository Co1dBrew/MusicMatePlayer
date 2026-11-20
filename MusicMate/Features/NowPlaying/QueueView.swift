import MusicMateCore
import SwiftUI

/// 播放队列：当前曲目（高亮）+ 接下来的条目（`TrackRowLabel`）。
/// 删除（左滑或“编辑”）、拖动排序都交给协调器（`NowPlayingActions`）；VoiceOver 另有“上移 / 下移 / 从队列移除”。
/// 正在播放的曲目不能移除，尝试时给出提示；示例内容模式只显示、不可编辑。
/// 播电台时（`QueueEditingPolicy`）：标题换成电台名（直播电台加“直播”），下面说明“电台的曲目由 Apple Music 安排”，
/// 不显示“编辑”、左滑删除、拖动排序与 VoiceOver 的上移 / 下移 / 移除。
/// 播个性化流时（`QueueEditingPolicy.isStream`）：标题换成流的名称，下面说明“猜你喜欢会根据你的喜好实时挑选下一首”，
/// 只显示“正在播放”、不显示“接下来”（引擎里预取的那一首也不显示，见 `QueueDisplay`），同样不可编辑、不跳转。
/// 标题栏、分区标题与各行的左右内边距统一取 `horizontalInset`（主题 spacing）：内嵌卡片、常驻栏和 sheet 里都不贴边
/// （plain List 默认的行边距在卡片里会变成 0，Duo 内屏实测行与分区标题贴着卡片边）。行底色（当前曲目高亮）仍铺满整行。
/// 点“接下来”的某一行跳过去播放（`NowPlayingActions.play`，VoiceOver 动作“播放这首”）；点“正在播放”那一行不做事；
/// 编辑模式下、电台（`QueueEditingPolicy` 的 `.jump`）与示例内容不跳转。点按与左滑删除、拖动排序互不影响。
/// 紧凑样式（`isCompact`，常驻栏用）：标题行更矮；“正在播放 / 接下来”改成同一分区里的矮标签行（小字、不吸顶，
/// 省掉 plain List 分区标题上方的系统留白）；曲目行高不变（保证点按区域）。
/// 带头部行（`init(source:actions:rowInset:leadingRow:)`，常驻栏单列与 Duo 外屏整页滚动的播放页 `NowPlayingQueuePage` 用）：
/// 头部是同一个 List 的第一行（不可编辑、无分隔线、透明背景），标题行、电台说明、空队列与曲目行都在这个 List 里，
/// 整个 List 一起滚动（队列没有自己的滚动区）；编辑模式只影响队列行。标题行带 `headerRowID`，可以滚到队列那一段。
struct QueueView: View {
    let source: NowPlayingSource
    let actions: NowPlayingActions
    /// 以 sheet 打开时的“完成”；内嵌在页面里时为 nil。
    let onDone: (() -> Void)?
    let isCompact: Bool
    /// 放在同一个 List 最前面的一行（常驻栏单列的播放器头部）；nil 时标题行在 List 之外、只有曲目行滚动。
    private let leadingRow: AnyView?
    /// 左右内边距（与头部行对齐时由调用方给）；nil 时取 `horizontalInset`。
    private let rowInset: CGFloat?

    @Environment(\.theme) private var theme
    @State private var editMode: EditMode = .inactive
    @State private var hint: String?

    init(source: NowPlayingSource, actions: NowPlayingActions, onDone: (() -> Void)? = nil, isCompact: Bool = false) {
        self.source = source
        self.actions = actions
        self.onDone = onDone
        self.isCompact = isCompact
        self.leadingRow = nil
        self.rowInset = nil
    }

    /// 常驻栏单列：`leadingRow` 作为 List 的第一行，后面接紧凑样式的队列，没有卡片、整栏一起滚动。
    /// `rowInset` 是头部与队列各行共用的左右内边距。
    init(source: NowPlayingSource, actions: NowPlayingActions, rowInset: CGFloat, @ViewBuilder leadingRow: () -> some View) {
        self.source = source
        self.actions = actions
        self.onDone = nil
        self.isCompact = true
        self.leadingRow = AnyView(leadingRow())
        self.rowInset = rowInset
    }

    /// 带头部行时标题行（“播放队列 / 编辑”）的 id：整页滚动的播放页一打开就滚到这里（截图钩子 `…:queue`，`NowPlayingQueuePage`）。
    static let headerRowID = "queue.header"

    /// 标题行按钮（“编辑”“完成”）的高度：常规 44 pt；紧凑 32 pt（宽度仍至少 44）。
    nonisolated static func headerButtonHeight(isCompact: Bool) -> CGFloat {
        isCompact ? 32 : 44
    }

    /// 队列的左右内边距：主题 `spacing`（8–24），至少 12。内嵌队列上方的控件也用它，与队列行左右对齐。
    nonisolated static func horizontalInset(spacing: Double) -> CGFloat {
        max(12, CGFloat(spacing))
    }

    private var inset: CGFloat { rowInset ?? Self.horizontalInset(spacing: theme.shape.spacing) }

    var body: some View {
        let queue = source.queue
        let policy = source.queuePolicy
        let display = QueueDisplay(queue: queue, currentIndex: source.currentIndex, policy: policy)
        let start = display.upcomingStart
        let upcoming = display.upcoming
        let showsUpcoming = display.showsUpcoming
        let editable = actions.isInteractive && policy.allowsQueueEditing
        let canEdit = editable && !upcoming.isEmpty
        let canJump = actions.isInteractive && policy.allows(.jump)
        let current = display.current
        Group {
            if let leadingRow {
                // 头部、标题行、说明、空队列与曲目行都在同一个 List 里，一起滚动。
                List {
                    Section {
                        leadingRow
                            .listRowInsets(EdgeInsets(top: 0, leading: inset, bottom: 0, trailing: inset))
                            .staticQueueRow()
                        header(canEdit: canEdit, policy: policy)
                            .listRowInsets(EdgeInsets(top: 4, leading: inset, bottom: 0, trailing: inset))
                            .staticQueueRow()
                            .id(Self.headerRowID)
                        if let note = policy.queueNote {
                            noteText(note)
                                .listRowInsets(EdgeInsets(top: 0, leading: inset, bottom: 6, trailing: inset))
                                .staticQueueRow()
                        }
                        if queue.isEmpty {
                            emptyState
                                .listRowInsets(EdgeInsets())
                                .staticQueueRow()
                        } else {
                            compactRows(current: current, upcoming: upcoming, start: start, editable: editable, canJump: canJump, showsUpcoming: showsUpcoming)
                        }
                    }
                    .listSectionSeparator(.hidden)
                }
                .queueListStyle(isCompact: true)
            } else {
                VStack(spacing: 0) {
                    header(canEdit: canEdit, policy: policy)
                        .padding(.horizontal, inset)
                    if let note = policy.queueNote {
                        noteText(note)
                            .padding(.horizontal, inset)
                            .padding(.bottom, 6)
                    }
                    if queue.isEmpty {
                        emptyState
                    } else {
                        list(current: current, upcoming: upcoming, start: start, editable: editable, canJump: canJump, showsUpcoming: showsUpcoming)
                    }
                }
            }
        }
        .environment(\.editMode, $editMode)
        .overlay(alignment: .bottom) { hintBanner }
        .onChange(of: canEdit) { _, editable in
            if !editable { editMode = .inactive }
        }
    }

    private func header(canEdit: Bool, policy: QueueEditingPolicy) -> some View {
        HStack(spacing: 12) {
            if let station = policy.station {
                stationTitle(station)
            } else if let stream = policy.stream {
                streamTitle(stream)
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
                // 标题行放进 List 时（带头部行）只响应按钮自己的点按区。
                .buttonStyle(.borderless)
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
    }

    private func noteText(_ note: String) -> some View {
        Text(note)
            .themedFont(.footnote)
            .foregroundStyle(theme.colors.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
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

    /// 个性化流时的标题：小字（`queueCaption`，默认“个性化推荐”；天气情境流是“根据天气”）+ 流的名称（如“猜你喜欢”“雨天”）。
    /// 没有电台的直播标记。
    private func streamTitle(_ stream: PlaybackStreamInfo) -> some View {
        let caption = stream.queueCaption ?? String(localized: "个性化推荐")
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: caption)
                .themedFont(.caption, weight: .semibold)
                .foregroundStyle(theme.colors.textSecondary)
            Text(verbatim: stream.title)
                .themedFont(.headline, weight: .semibold)
                .foregroundStyle(theme.colors.textPrimary)
                .lineLimit(1)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(caption)：\(stream.title)"))
        .accessibilityAddTraits(.isHeader)
    }

    private func list(
        current: QueueItem?, upcoming: [QueueItem], start: Int, editable: Bool, canJump: Bool, showsUpcoming: Bool
    ) -> some View {
        List {
            if isCompact {
                Section {
                    compactRows(current: current, upcoming: upcoming, start: start, editable: editable, canJump: canJump, showsUpcoming: showsUpcoming)
                }
            } else {
                if let current {
                    Section {
                        currentRow(current, editable: editable)
                    } header: {
                        sectionHeader("正在播放")
                    }
                }
                if showsUpcoming {
                    Section {
                        upcomingContent(upcoming, start: start, editable: editable, canJump: canJump)
                    } header: {
                        sectionHeader("接下来")
                    }
                }
            }
        }
        .queueListStyle(isCompact: isCompact)
    }

    /// 紧凑样式的曲目部分：plain List 的分区标题上方有一段系统留白（Duo 常驻栏实测每个约 25 pt），
    /// 改成两行矮的标签行、与曲目行同在一个分区里（不吸顶）；曲目行不变。
    @ViewBuilder
    private func compactRows(
        current: QueueItem?, upcoming: [QueueItem], start: Int, editable: Bool, canJump: Bool, showsUpcoming: Bool
    ) -> some View {
        if let current {
            compactSectionLabel("正在播放")
            currentRow(current, editable: editable)
        }
        if showsUpcoming {
            compactSectionLabel("接下来")
            upcomingContent(upcoming, start: start, editable: editable, canJump: canJump)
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

private extension View {
    /// List 里不属于队列条目的静态行（头部、标题行、说明、空队列）：透明背景、无分隔线、不能删除或拖动。
    func staticQueueRow() -> some View {
        listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .deleteDisabled(true)
            .moveDisabled(true)
    }

    /// 队列 List 的共同样式：plain、透明背景；紧凑时标签行不按系统的最小行高（44）撑高（曲目行本身高于 44，不受影响）。
    func queueListStyle(isCompact: Bool) -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .transformEnvironment(\.defaultMinListRowHeight) { height in
                if isCompact { height = 0 }
            }
    }
}
