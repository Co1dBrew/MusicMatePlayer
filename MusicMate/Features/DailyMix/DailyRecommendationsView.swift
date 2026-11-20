import Combine
import MusicMateCore
import SwiftUI
import UIKit

/// “每日推荐”页（推入页，不带 NavigationStack；从首页与“为你推荐”页的入口卡片、截图钩子推入）。
/// - 顶部日期行（“11月15日 · 每天更新”，取这份推荐的日键）与“共 N 首”；有说明（资料库兜底 / 冷启动）时一条横幅。
/// - “播放全部”“随机播放”（只含已换到真正曲目的条目，`TrackListPlayback`）+ 列表：`TrackRow`（可播性、队列操作）
///   + 下方一行角标（“资料库” / “Apple Music”）与来源理由；没换到曲目的占位行照样显示标题 / 艺人，但不可播放（置灰）。
/// - “添加到歌单”（播放按钮旁或下一行）：把全部可播放条目一次加入用户选的 MusicMate 歌单（`LocalPlaylistPickerSheet(tracks:onAdded:)`，
///   含“我的收藏”、可新建；已在歌单里的跳过），完成后提示“已添加 N 首到「歌单名」”。
/// - 导航栏“选择”进入多选（`TrackSelectionModel` + `SelectableTrackRow`，只有可播放的行能选）：工具栏“全选 / 取消全选”“完成”，
///   底部 `TrackSelectionBar`：“播放下一首 / 稍后播放”（不能插队时按 `QueueEditingPolicy` 禁用）与“添加到歌单…”（同上，加入 MusicMate 歌单）；
///   加入队列或歌单成功后退出选择模式。
/// - 生成中整页显示进度与 `loadingMessage`；没有可推荐的 / 读取失败用 `ShelfMessageView` 说明并可重试；
///   已显示内容时后台重试 / 解析（`isWorking`）在导航栏显示小进度。
/// - 重载：`.task(id: model.currentDayKey)`、回前台（scenePhase 变为 active）、系统日期变化
///   （`significantTimeChangeNotification`：App 一直在前台跨过零点时日键不会自己重新求值）、下拉刷新，都调 `load()`。
/// 外层 `MusicAccessGate(.library)`：没有权限时整页说明。进入、下拉刷新只读数据，不发播放命令。
struct DailyRecommendationsView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var model: DailyRecommendationsModel?

    var body: some View {
        MusicAccessGate(requirement: .library) {
            Group {
                if let model {
                    DailyRecommendationsContent(model: model)
                } else {
                    DailyRecommendationsLoadingView()
                        .frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .themedBackground()
            .onAppear {
                if model == nil { model = DailyRecommendationsModel(environment: environment) }
            }
        }
        .navigationTitle(Text("每日推荐"))
        // 首页与“为你推荐”页的入口卡片、截图钩子都推入本页，在页面里挂一次（常驻栏旁铺满，GAP1）。
        .extendsToDockedPlayer()
    }
}

// MARK: - 显示规则

/// 每日推荐页与入口卡片的显示规则（纯函数，可单测）。
nonisolated enum DailyRecommendationsPresentation {
    /// 每首的角标：资料库歌曲（或资料库来源）为“资料库”，其余（来自曲库）为“Apple Music”。
    nonisolated enum Origin: Sendable, Hashable {
        case library
        case appleMusic

        init(item: DailyMixItem) {
            self = item.isInLibrary || !item.source.isCatalog ? .library : .appleMusic
        }

        var label: String {
            switch self {
            case .library: String(localized: "资料库")
            case .appleMusic: "Apple Music"
            }
        }

        var accessibilityLabel: String {
            switch self {
            case .library: String(localized: "来自你的资料库")
            case .appleMusic: String(localized: "来自 Apple Music")
            }
        }

        var systemImage: String {
            switch self {
            case .library: "music.note.house"
            case .appleMusic: "sparkles"
            }
        }
    }

    /// 列表的一行：条目、角标，以及点按本行时交给 `TrackRow` 的列表与位置。
    nonisolated struct Row: Sendable, Hashable, Identifiable {
        var entry: DailyRecommendationEntry
        var origin: Origin
        /// 已换到曲目的行：所有已换到的曲目（按显示顺序；占位的不进队列）；占位行：只有它自己（不可播放，点按给出说明）。
        var queue: [TrackItem]
        var queueIndex: Int

        var id: String { entry.id }
    }

    /// 顶部日期行：日键 `yyyy-MM-dd` → “11月15日 · 每天更新”（直接取日键的月、日，不受系统语言与日历影响）；认不出时只有“每天更新”。
    static func dateLine(dayKey: String) -> String {
        let parts = dayKey.split(separator: "-")
        guard parts.count == 3, let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day) else {
            return String(localized: "每天更新")
        }
        return String(localized: "\(month)月\(day)日 · 每天更新")
    }

    static func countLine(_ count: Int) -> String {
        String(localized: "共 \(count) 首")
    }

    /// “播放全部”“随机播放”的曲目：只含已换到真正曲目的条目（占位的不可播放），按显示顺序。
    static func playableTracks(_ entries: [DailyRecommendationEntry]) -> [TrackItem] {
        entries.filter(\.isResolved).map(\.track)
    }

    static func rows(_ entries: [DailyRecommendationEntry]) -> [Row] {
        let playable = playableTracks(entries)
        var nextPlayable = 0
        return entries.map { entry in
            let origin = Origin(item: entry.item)
            guard entry.isResolved else {
                return Row(entry: entry, origin: origin, queue: [entry.track], queueIndex: 0)
            }
            defer { nextPlayable += 1 }
            return Row(entry: entry, origin: origin, queue: playable, queueIndex: nextPlayable)
        }
    }

    /// 导航栏的小进度：已显示内容（或空状态、失败说明）时后台在生成 / 解析；整页 loading 时已有大进度，不重复。
    static func showsToolbarProgress(phase: DailyRecommendationsPhase, isWorking: Bool) -> Bool {
        guard isWorking else { return false }
        switch phase {
        case .idle, .loading: return false
        case .loaded, .unavailable, .failed: return true
        }
    }

    static func bannerSystemImage(for note: DailyMixNote) -> String {
        switch note {
        case .libraryOnlyNotSubscribed: "music.note.house"
        case .libraryOnlyOffline: "wifi.slash"
        case .coldStart: "sparkles"
        }
    }

    // MARK: 入口卡片

    /// 入口卡片副标题：已有今天的推荐 → “今天 N 首 · 每天更新”，否则 “每天更新 30 首”。
    static func cardSubtitle(todayCount: Int?) -> String {
        if let todayCount, todayCount > 0 {
            return String(localized: "今天 \(todayCount) 首 · 每天更新")
        }
        return String(localized: "每天更新 \(DailyRecommendationsModel.targetCount) 首")
    }

    /// 缓存里 `day` 那天的推荐有几首：`current` 是当天的且非空（离线兜底的也算，当天页面照样显示它）；没有为 nil。
    static func todayCount(in cache: DailyRecommendationsCache?, day: String) -> Int? {
        guard let current = cache?.current, current.isCurrent(day: day), !current.items.isEmpty else { return nil }
        return current.items.count
    }
}

extension View {
    /// 系统日期“重大变化”时调用 `action`：过了零点、改了时区或系统时间（UIKit 在主线程发出；App 挂起期间发生的排队到回前台再发）。
    /// App 一直在前台跨过零点时，`.task(id:)` 里的日键不会自己重新求值，靠它触发重载。
    func onSignificantTimeChange(perform action: @escaping () -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            action()
        }
    }
}

// MARK: - 内容

private struct DailyRecommendationsContent: View {
    let model: DailyRecommendationsModel
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.theme) private var theme
    @State private var selection = TrackSelectionModel()
    /// 正在为哪些曲目选歌单（弹出 MusicMate 歌单选择器）。
    @State private var playlistPick: DailyPlaylistPick?

    /// 角标与理由行和歌名左对齐：`TrackRowLabel` 的封面 48 pt + 间距 12 pt。
    private static let reasonIndent: CGFloat = 60
    /// 选择模式下行首多出的勾选圈（`SelectableTrackRow`：最小宽 28 pt + 间距 12 pt）。
    private static let selectionIndent: CGFloat = 40

    /// 平时：`TrackRow`（点按播放、队列操作）；选择模式：可播放的行换成 `SelectableTrackRow`（点按只勾选），占位行保持置灰、不可选。
    @ViewBuilder
    private func trackRow(_ row: DailyRecommendationsPresentation.Row) -> some View {
        if selection.isSelecting, row.entry.isResolved {
            SelectableTrackRow(track: row.entry.track, isSelected: selection.isSelected(row.entry.track), detail: .artistAndAlbum) {
                selection.toggle(row.entry.track)
            }
            .buttonStyle(.plain)
        } else {
            TrackRow(tracks: row.queue, index: row.queueIndex, leading: .artwork, detail: .artistAndAlbum)
                .disabled(selection.isSelecting)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let note = model.note {
                    DailyRecommendationsNoteBanner(note: note)
                }
                switch model.phase {
                case .idle, .loading:
                    DailyRecommendationsLoadingView()
                case let .loaded(entries, _, _):
                    let playable = DailyRecommendationsPresentation.playableTracks(entries)
                    DailyRecommendationsPlayButtons(tracks: playable) {
                        playlistPick = DailyPlaylistPick(tracks: playable, fromSelection: false)
                    }
                    list(DailyRecommendationsPresentation.rows(entries))
                case let .unavailable(message):
                    ShelfMessageView(systemImage: "calendar", title: "今天暂时没有推荐", message: message, retry: reload)
                case let .failed(reason):
                    ShelfMessageView(
                        systemImage: "exclamationmark.triangle", title: "每日推荐没有生成出来", message: reason, retry: reload
                    )
                }
            }
            .padding(.horizontal)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12)
            // 标签栏与迷你播放条已计入安全区；再留一点，滚到底时最后一行与玻璃栏之间有间距。
            .padding(.bottom, 24)
        }
        .refreshable { await model.load() }
        .task(id: model.currentDayKey) { await model.load() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { reload() }
        }
        .onSignificantTimeChange(perform: reload)
        .safeAreaBar(edge: .bottom) {
            if selection.isSelecting {
                TrackSelectionBar(
                    selection: selection, displayedTracks: playableTracks, addToPlaylistTitle: String(localized: "添加到歌单…")
                ) { tracks in
                    playlistPick = DailyPlaylistPick(tracks: tracks, fromSelection: true)
                }
            }
        }
        .sheet(item: $playlistPick) { pick in
            LocalPlaylistPickerSheet(tracks: pick.tracks) { result in
                router.showNotice(result.notice, systemImage: "text.badge.plus")
                if pick.fromSelection { selection.end() }
            }
            .environment(environment.localPlaylists)
        }
        // 换了一天的推荐（或变为空 / 失败）：可选的曲目没了，退出选择模式。
        .onChange(of: playableTracks.isEmpty) { _, isEmpty in
            if isEmpty { selection.end() }
        }
        .toolbar {
            if DailyRecommendationsPresentation.showsToolbarProgress(phase: model.phase, isWorking: model.isWorking) {
                ToolbarItem(placement: .topBarTrailing) {
                    ProgressView()
                        .accessibilityLabel(Text("正在更新每日推荐"))
                }
            }
            selectionToolbar
        }
        // 竖向栏时竖条里的导航栏按钮数（F5，主界面的听歌识曲按钮据此避开）。
        .sideBarToolbarItems(sideBarToolbarItemCount)
    }

    /// 竖条里的导航栏按钮数，与上面的 `toolbar` 一致：返回 + 更新中的进度圈 +“选择”（有可选的曲目时），
    /// 选择模式下“选择”换成“全选 / 取消全选”“完成”。最多 4 个。
    private var sideBarToolbarItemCount: Int {
        let progress = DailyRecommendationsPresentation.showsToolbarProgress(phase: model.phase, isWorking: model.isWorking) ? 1 : 0
        let selectionItems = selection.isSelecting ? 2 : (playableTracks.isEmpty ? 0 : 1)
        return 1 + progress + selectionItems
    }

    /// 当前可播放（可选、可加入歌单）的曲目，按显示顺序；没有内容时为空。
    private var playableTracks: [TrackItem] {
        guard case let .loaded(entries, _, _) = model.phase else { return [] }
        return DailyRecommendationsPresentation.playableTracks(entries)
    }

    /// “选择”；选择模式下“全选 / 取消全选”“完成”。
    @ToolbarContentBuilder
    private var selectionToolbar: some ToolbarContent {
        let tracks = playableTracks
        if selection.isSelecting {
            ToolbarItem(placement: .topBarTrailing) {
                if selection.containsAll(tracks) {
                    Button("取消全选") { selection.clear() }
                } else {
                    Button("全选") { selection.selectAll(tracks) }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { selection.end() }
            }
        } else if !tracks.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                Button("选择") { selection.begin() }
            }
        }
    }

    private func reload() {
        let model = model
        Task { await model.load() }
    }

    /// “11月15日 · 每天更新”（这份推荐的日键；还没有内容时用现在的日键）+“共 N 首”；这份推荐参考了当天天气时，下面再加
    /// 一行天气说明与 Apple 天气标识（`weatherLine(_:)`，FR-WX-05），没有时同 1.3。
    private var header: some View {
        let loaded = loadedSummary
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: DailyRecommendationsPresentation.dateLine(dayKey: loaded?.day ?? model.currentDayKey))
                    .themedFont(.subheadline, weight: .medium)
                    .foregroundStyle(theme.colors.textPrimary)
                Spacer(minLength: 8)
                if let count = loaded?.count {
                    Text(verbatim: DailyRecommendationsPresentation.countLine(count))
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            if let headline = model.weatherHeadline {
                weatherLine(headline)
            }
        }
    }

    /// 当天天气说明（如“今天小雨转阴 · 多了些适合雨天的歌”，来自这份推荐，当天不变）+ Apple 天气标识与法律说明链接
    /// （PRD：显示天气数据的地方都要附标识）。说明是一段文字，旁白整句读出；标识是单独可点的链接。
    private func weatherLine(_ headline: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: headline)
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            WeatherAttributionView()
        }
    }

    private var loadedSummary: (day: String, count: Int)? {
        if case let .loaded(entries, day, _) = model.phase { return (day, entries.count) }
        return nil
    }

    private func list(_ rows: [DailyRecommendationsPresentation.Row]) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                VStack(alignment: .leading, spacing: 4) {
                    trackRow(row)
                        .accessibilityValue(Text(verbatim: "\(row.origin.accessibilityLabel)，\(row.entry.reason)"))
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        DailyMixOriginBadge(origin: row.origin)
                        Text(verbatim: row.entry.reason)
                            .themedFont(.footnote)
                            .foregroundStyle(theme.colors.textSecondary)
                            .lineLimit(2)
                    }
                    .padding(.leading, Self.reasonIndent + (selection.isSelecting ? Self.selectionIndent : 0))
                    // 占位行（不可播放）：TrackRow 已置灰，理由行跟着淡一些。
                    .opacity(row.entry.isResolved ? 1 : 0.6)
                    .accessibilityHidden(true)
                }
                .padding(.vertical, 6)
                if index < rows.count - 1 {
                    Divider().overlay(theme.colors.separator)
                }
            }
        }
    }
}

private struct DailyRecommendationsLoadingView: View {
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(verbatim: DailyRecommendationsModel.loadingMessage)
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 200)
        .accessibilityElement(children: .combine)
    }
}

/// 资料库兜底（未订阅 / 连不上 Apple Music）与冷启动的说明（`DailyMixNote.message`）。
private struct DailyRecommendationsNoteBanner: View {
    let note: DailyMixNote
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: DailyRecommendationsPresentation.bannerSystemImage(for: note))
                .foregroundStyle(theme.colors.accent)
                .accessibilityHidden(true)
            Text(verbatim: note.message)
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(theme.colors.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// 每首的小角标（样式同 `RecommendationSourceBadge`，小一号）：“资料库”或“Apple Music”。
private struct DailyMixOriginBadge: View {
    let origin: DailyRecommendationsPresentation.Origin
    @Environment(\.theme) private var theme

    var body: some View {
        Label {
            Text(verbatim: origin.label)
        } icon: {
            Image(systemName: origin.systemImage)
        }
        .themedFont(.caption2, weight: .semibold)
        .foregroundStyle(tint)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.14), in: Capsule())
    }

    private var tint: Color {
        switch origin {
        case .library: theme.colors.textSecondary
        case .appleMusic: theme.colors.accent
        }
    }
}

/// “播放全部”“随机播放”：可播的曲目按顺序 / 打乱播放；没有可播的时打开订阅页或提示（`TrackListPlayback`）。
/// “添加到歌单”：把这些曲目交给 `onAddToPlaylist`（弹出 MusicMate 歌单选择器）。放得下时三个按钮一行，否则“添加到歌单”排到下一行。
private struct DailyRecommendationsPlayButtons: View {
    let tracks: [TrackItem]
    let onAddToPlaylist: () -> Void
    @Environment(PlayerCoordinator.self) private var player
    @Environment(AppRouter.self) private var router

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                playAll
                shuffle
                addToPlaylist
            }
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    playAll
                    shuffle
                }
                addToPlaylist
            }
        }
        .buttonStyle(.themedPrimary)
        .disabled(tracks.isEmpty)
    }

    private var playAll: some View {
        Button {
            play(shuffled: false)
        } label: {
            Label("播放全部", systemImage: "play.fill").frame(maxWidth: .infinity)
        }
    }

    private var shuffle: some View {
        Button {
            play(shuffled: true)
        } label: {
            Label("随机播放", systemImage: "shuffle").frame(maxWidth: .infinity)
        }
    }

    private var addToPlaylist: some View {
        Button(action: onAddToPlaylist) {
            Label("添加到歌单", systemImage: "text.badge.plus").frame(maxWidth: .infinity)
        }
        .accessibilityHint(Text("把这 \(tracks.count) 首加入 MusicMate 歌单"))
    }

    private func play(shuffled: Bool) {
        let tracks = tracks, player = player, router = router
        Task { await TrackListPlayback.play(tracks, shuffled: shuffled, player: player, router: router) }
    }
}

/// 每日推荐页的一次“添加到歌单”：要加入的曲目；来自选择模式时加入后退出选择模式。
private struct DailyPlaylistPick: Identifiable {
    let id = UUID()
    let tracks: [TrackItem]
    let fromSelection: Bool
}
