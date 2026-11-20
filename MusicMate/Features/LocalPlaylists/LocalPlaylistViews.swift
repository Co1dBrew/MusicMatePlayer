import SwiftUI

// MARK: - 资料库 > 歌单 里的本机歌单

nonisolated enum LocalPlaylistText {
    /// 歌单名称后的角标：与 Apple Music 资料库里的歌单区分。
    static var badge: String { String(localized: "仅 MusicMate") }

    static func trackCount(_ count: Int) -> String {
        count == 0 ? String(localized: "还没有歌曲") : String(localized: "\(count) 首歌")
    }
}

/// 本机歌单的新建 / 重命名 / 删除流程状态（弹窗由 `localPlaylistEditing(_:)` 显示）。
struct LocalPlaylistEditing {
    var isCreating = false
    var renaming: LocalPlaylist?
    var deleting: LocalPlaylist?
    var nameDraft = ""

    mutating func beginCreating() {
        nameDraft = ""
        isCreating = true
    }

    mutating func beginRenaming(_ playlist: LocalPlaylist) {
        nameDraft = playlist.name
        renaming = playlist
    }
}

/// 资料库“歌单”列表里的本机歌单行：和 Apple Music 资料库的歌单排在同一个列表里（在最前面，最近创建的在前），
/// 名称后带“仅 MusicMate”角标。左滑：删除、重命名；长按：设为快速收藏歌单、重命名、删除。
struct LocalPlaylistLibraryRows: View {
    /// 资料库的筛选词（按名称筛选）。
    let filterText: String
    @Binding var editing: LocalPlaylistEditing

    @Environment(LocalPlaylistStore.self) private var store
    @Environment(AppRouter.self) private var router

    /// 筛选后要显示的本机歌单（名称包含筛选词，不分大小写；筛选词为空时全部）。
    nonisolated static func visible(_ playlists: [LocalPlaylist], filterText: String) -> [LocalPlaylist] {
        let term = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return playlists }
        return playlists.filter { $0.name.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        ForEach(Self.visible(store.playlists, filterText: filterText)) { playlist in
            NavigationLink {
                LocalPlaylistDetailView(playlistID: playlist.id)
                    .extendsToDockedPlayer()
            } label: {
                LibraryLocalPlaylistRow(playlist: playlist, isFavorites: store.favoritesPlaylistID == playlist.id)
            }
            .themedListRowBackground()
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) { editing.deleting = playlist } label: {
                    Label("删除", systemImage: "trash")
                }
                Button { editing.beginRenaming(playlist) } label: {
                    Label("重命名", systemImage: "pencil")
                }
            }
            .contextMenu {
                if store.favoritesPlaylistID != playlist.id {
                    Button { setFavorites(playlist) } label: {
                        Label("设为快速收藏歌单", systemImage: "star")
                    }
                }
                Button { editing.beginRenaming(playlist) } label: {
                    Label("重命名", systemImage: "pencil")
                }
                Button(role: .destructive) { editing.deleting = playlist } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
    }

    private func setFavorites(_ playlist: LocalPlaylist) {
        do {
            try store.setFavoritesPlaylist(id: playlist.id)
            router.showNotice(String(localized: "快速收藏将加入“\(playlist.name)”"), systemImage: "star.fill")
        } catch {
            router.showNotice(error.localizedDescription, systemImage: "exclamationmark.triangle")
        }
    }
}

extension View {
    /// 本机歌单的新建 / 重命名 / 删除弹窗（状态在 `LocalPlaylistEditing`）。
    func localPlaylistEditing(_ editing: Binding<LocalPlaylistEditing>) -> some View {
        modifier(LocalPlaylistEditingAlerts(editing: editing))
    }
}

private struct LocalPlaylistEditingAlerts: ViewModifier {
    @Binding var editing: LocalPlaylistEditing

    @Environment(LocalPlaylistStore.self) private var store
    @Environment(AppRouter.self) private var router

    func body(content: Content) -> some View {
        content
            .alert(Text("新建 MusicMate 歌单"), isPresented: $editing.isCreating) {
                TextField(text: $editing.nameDraft, prompt: Text("歌单名称")) { Text("歌单名称") }
                Button("新建") { report { try store.createPlaylist(name: editing.nameDraft) } }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只保存在 MusicMate 里，不会出现在“音乐”App；之后可以在歌单里导入到 Apple Music。")
            }
            .alert(Text("重命名歌单"), isPresented: renamingBinding) {
                TextField(text: $editing.nameDraft, prompt: Text("歌单名称")) { Text("歌单名称") }
                Button("保存") {
                    guard let playlist = editing.renaming else { return }
                    report { try store.rename(id: playlist.id, to: editing.nameDraft) }
                }
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog(
                Text("删除“\(editing.deleting?.name ?? "")”？"),
                isPresented: deletingBinding,
                titleVisibility: .visible
            ) {
                Button("删除歌单", role: .destructive) {
                    guard let playlist = editing.deleting else { return }
                    report { try store.delete(id: playlist.id) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("歌单和里面的歌曲记录会从 MusicMate 里删除，不影响你的 Apple Music 资料库。")
            }
    }

    private var renamingBinding: Binding<Bool> {
        Binding(get: { editing.renaming != nil }, set: { if !$0 { editing.renaming = nil } })
    }

    private var deletingBinding: Binding<Bool> {
        Binding(get: { editing.deleting != nil }, set: { if !$0 { editing.deleting = nil } })
    }

    private func report(_ work: () throws -> Void) {
        do {
            try work()
        } catch {
            router.showNotice(error.localizedDescription, systemImage: "exclamationmark.triangle")
        }
    }
}

// MARK: - 歌单详情

/// 本机歌单的内容：播放 / 随机播放、点歌播放；“编辑”里删除、拖动排序；
/// “导入到 Apple Music…”把里面的歌写进资料库歌单（新建同名歌单，或加入 MusicMate 创建过的歌单；`AddToPlaylistSheet`）。
struct LocalPlaylistDetailView: View {
    let playlistID: UUID

    @Environment(AppEnvironment.self) private var environment
    /// 正在进行的“导入到 Apple Music”流程（非 nil 时弹出面板）。
    @State private var export: ExportSession?

    private struct ExportSession: Identifiable {
        let id = UUID()
        let model: AddToPlaylistModel
    }
    @Environment(LocalPlaylistStore.self) private var store
    @Environment(PlayerCoordinator.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let playlist = store.playlist(id: playlistID)
        let tracks = playlist?.tracks ?? []
        List {
            if let playlist {
                header(playlist, tracks: tracks)
                    .listRowSeparator(.hidden)
                    .themedListRowBackground()
                if tracks.isEmpty {
                    MusicStatusView(
                        systemImage: "music.note",
                        title: String(localized: "这个歌单还没有歌曲"),
                        message: String(localized: "在正在播放页点星标收藏，或点“添加到…”选这个歌单。")
                    )
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
                    .themedListRowBackground()
                } else {
                    ForEach(Array(playlist.entries.enumerated()), id: \.element.id) { index, _ in
                        TrackRow(tracks: tracks, index: index, detail: .artist)
                            .themedListRowBackground()
                    }
                    .onDelete { offsets in
                        let ids = Set(offsets.map { playlist.entries[$0].id })
                        report { try store.removeEntries(ids, from: playlistID) }
                    }
                    .onMove { source, destination in
                        report { try store.moveEntries(in: playlistID, from: source, to: destination) }
                    }
                }
            }
        }
        .musicListStyle()
        .navigationTitle(Text(playlist?.name ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !tracks.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { EditButton() }
            }
        }
        // 竖向栏时竖条里的导航栏按钮：返回，有歌时再加编辑（F5，主界面的听歌识曲按钮据此避开）。
        .sideBarToolbarItems(tracks.isEmpty ? 1 : 2)
        .onChange(of: playlist == nil) { _, isGone in
            if isGone { dismiss() }
        }
        .sheet(item: $export) { session in
            AddToPlaylistSheet(model: session.model)
        }
    }

    /// 导入到 Apple Music：歌单里的全部歌曲（显示顺序），新歌单名称预填为本机歌单的名称。本机歌单本身不变。
    private func beginExport(_ playlist: LocalPlaylist) {
        export = ExportSession(model: AddToPlaylistModel(
            tracks: playlist.entries.map(\.ref),
            gateway: environment.playlistGateway,
            suggestedName: playlist.name
        ))
    }

    private func header(_ playlist: LocalPlaylist, tracks: [TrackItem]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(playlist.name)
                    .themedFont(.title2, weight: .bold)
                    .foregroundStyle(theme.colors.textPrimary)
                Text(LocalPlaylistText.trackCount(tracks.count) + " · " + String(localized: "只保存在 MusicMate 里"))
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
            }
            if !tracks.isEmpty {
                HStack(spacing: 12) {
                    Button {
                        Task { await TrackListPlayback.play(tracks, shuffled: false, player: player, router: router) }
                    } label: {
                        Label("播放", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.themedPrimary)
                    Button {
                        Task { await TrackListPlayback.play(tracks, shuffled: true, player: player, router: router) }
                    } label: {
                        Label("随机播放", systemImage: "shuffle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.themedPrimary)
                }
                Button {
                    beginExport(playlist)
                } label: {
                    Label("导入到 Apple Music…", systemImage: "square.and.arrow.up.on.square")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(theme.colors.accent)
                .accessibilityHint(Text("把这个歌单里的歌写进 Apple Music 资料库的歌单"))
            }
        }
        .padding(.vertical, 4)
    }

    private func report(_ work: () throws -> Void) {
        do {
            try work()
        } catch {
            router.showNotice(error.localizedDescription, systemImage: "exclamationmark.triangle")
        }
    }
}

// MARK: - “添加到…”面板

/// 一次批量加入歌单的结果（“添加到歌单”多首）：给调用方显示“已添加 N 首到「歌单名」”。
nonisolated struct LocalPlaylistBatchAddResult: Sendable, Equatable {
    var playlistName: String
    /// 实际加入的首数。
    var added: Int
    /// 跳过的首数（已在歌单里的、重复的或不能保存的）。
    var skipped: Int

    /// “已添加 N 首到「歌单名」”，有跳过的再补“（M 首已在歌单里，已跳过）”；一首都没加时说明都已在里面。
    var notice: String {
        guard added > 0 else { return String(localized: "这些歌曲已经都在「\(playlistName)」里") }
        let base = String(localized: "已添加 \(added) 首到「\(playlistName)」")
        guard skipped > 0 else { return base }
        return base + String(localized: "（\(skipped) 首已在歌单里，已跳过）")
    }
}

extension LocalPlaylistStore {
    /// 把多首一次加入歌单（保持顺序，已在里面的跳过），返回加入 / 跳过的数量与歌单名。
    func addAll(_ tracks: [TrackItem], to id: UUID) throws(LocalPlaylistError) -> LocalPlaylistBatchAddResult {
        let added = try add(tracks, to: id)
        return LocalPlaylistBatchAddResult(
            playlistName: playlist(id: id)?.name ?? "", added: added, skipped: max(0, tracks.count - added)
        )
    }
}

/// 为一首或多首歌选 MusicMate 歌单（本机歌单，含“我的收藏”），也可以当场新建歌单并加入。
/// - 一首（`init(track:)`，正在播放页、识曲）：点一行加入，已在里面的再点一下移出。
/// - 多首（`init(tracks:onAdded:)`，每日推荐页）：点一行（或新建）把全部加入、已在里面的跳过，关闭面板并把结果交给 `onAdded`。
struct LocalPlaylistPickerSheet: View {
    private let tracks: [TrackItem]
    private let onAdded: ((LocalPlaylistBatchAddResult) -> Void)?

    @Environment(LocalPlaylistStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var newName = ""
    @State private var errorMessage: String?

    init(track: TrackItem) {
        tracks = [track]
        onAdded = nil
    }

    init(tracks: [TrackItem], onAdded: @escaping (LocalPlaylistBatchAddResult) -> Void) {
        self.tracks = tracks
        self.onAdded = onAdded
    }

    /// 多首模式：点一行把全部加入。
    private var isBatch: Bool { onAdded != nil }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        ArtworkView(source: tracks.first?.artwork, size: 44)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: headerTitle)
                                .themedFont(.body, weight: .medium)
                                .foregroundStyle(theme.colors.textPrimary)
                                .lineLimit(1)
                            Text(verbatim: headerSubtitle)
                                .themedFont(.footnote)
                                .foregroundStyle(theme.colors.textSecondary)
                                .lineLimit(1)
                        }
                    }
                }
                .themedListRowBackground()

                Section {
                    if store.playlists.isEmpty {
                        Text("还没有歌单，在下面新建一个。")
                            .themedFont(.body)
                            .foregroundStyle(theme.colors.textSecondary)
                    } else {
                        ForEach(store.playlists) { playlist in
                            let isMember = tracks.allSatisfy { playlist.contains($0.ref) }
                            Button {
                                choose(playlist, isMember: isMember)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: store.favoritesPlaylistID == playlist.id ? "star.fill" : "music.note.list")
                                        .foregroundStyle(theme.colors.accent)
                                        .frame(minWidth: 28)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(playlist.name)
                                            .themedFont(.body, weight: .medium)
                                            .foregroundStyle(theme.colors.textPrimary)
                                            .lineLimit(1)
                                        Text(LocalPlaylistText.trackCount(playlist.entries.count))
                                            .themedFont(.footnote)
                                            .foregroundStyle(theme.colors.textSecondary)
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: isMember ? "checkmark.circle.fill" : (isBatch ? "plus.circle" : "circle"))
                                        .themedFont(.title3)
                                        .foregroundStyle(isMember ? theme.colors.accent : theme.colors.textSecondary)
                                        .accessibilityHidden(true)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityValue(Text(isMember ? (isBatch ? "已全部在这个歌单里" : "已加入") : "未加入"))
                            .accessibilityHint(Text(isBatch ? "点按把这些歌曲加入这个歌单" : (isMember ? "点按从这个歌单移出" : "点按加入这个歌单")))
                        }
                    }
                } header: {
                    Text("歌单")
                } footer: {
                    if isBatch {
                        Text("点一下把这 \(tracks.count) 首加入，已在歌单里的跳过。歌单只保存在 MusicMate 里。")
                    } else {
                        Text("点一下加入，再点一下移出。歌单只保存在 MusicMate 里。")
                    }
                }
                .themedListRowBackground()

                Section {
                    TextField(text: $newName, prompt: Text("歌单名称")) { Text("歌单名称") }
                        .themedFont(.body)
                        .submitLabel(.done)
                        .onSubmit(createAndAdd)
                    Button(action: createAndAdd) {
                        Label("新建歌单并加入", systemImage: "plus").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.themedPrimary)
                    .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("新建歌单")
                } footer: {
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(theme.colors.danger)
                    }
                }
                .themedListRowBackground()
            }
            .scrollContentBackground(.hidden)
            .themedBackground()
            .navigationTitle(Text("添加到歌单"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(isBatch ? "取消" : "完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        // 从正在播放页弹出时会继承那里的居中对齐。
        .multilineTextAlignment(.leading)
    }

    private var headerTitle: String {
        guard isBatch else { return tracks.first?.title ?? "" }
        return String(localized: "\(tracks.count) 首歌曲")
    }

    private var headerSubtitle: String {
        guard isBatch else { return tracks.first?.artistName ?? "" }
        return tracks.prefix(3).map(\.title).joined(separator: "、") + (tracks.count > 3 ? "…" : "")
    }

    private func choose(_ playlist: LocalPlaylist, isMember: Bool) {
        if isBatch {
            attempt {
                let result = try store.addAll(tracks, to: playlist.id)
                finish(result)
            }
            return
        }
        guard let track = tracks.first else { return }
        attempt {
            if isMember {
                try store.remove(track.ref, from: playlist.id)
            } else {
                try store.add(track, to: playlist.id)
            }
        }
    }

    private func createAndAdd() {
        attempt {
            let playlist = try store.createPlaylist(name: newName)
            if isBatch {
                let result = try store.addAll(tracks, to: playlist.id)
                finish(result)
            } else if let track = tracks.first {
                try store.add(track, to: playlist.id)
            }
            newName = ""
        }
    }

    /// 多首加入完成：交出结果并关闭面板。
    private func finish(_ result: LocalPlaylistBatchAddResult) {
        onAdded?(result)
        dismiss()
    }

    private func attempt(_ work: () throws -> Void) {
        do {
            try work()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - 正在播放页的两个按钮

/// 正在播放页的“快速收藏”（星标，一键加入 / 移出快速收藏歌单）与“添加到…”（选歌单）。
/// 位置由 `NowPlayingTrackInfo` 决定：靠左排版时在歌名、艺人右侧，居中排版时在曲目信息下方。
/// 环境里没有歌单存储（预览）时不显示；电台推送的曲目不能保存，两个按钮置灰。
/// 操作结果写进 `feedback`（几秒后清空），由 `NowPlayingSaveFeedback` 显示。
struct NowPlayingSaveButtons: View {
    let track: TrackItem
    @Binding var feedback: String?
    /// 排列方向：曲目信息下方横排；竖条里的组合（`NowPlayingSaveGroup`）竖排。
    var axis: Axis = .horizontal

    @Environment(LocalPlaylistStore.self) private var store: LocalPlaylistStore?
    @Environment(\.theme) private var theme

    @State private var isPickingPlaylist = false
    @State private var feedbackSerial = 0

    var body: some View {
        if let store {
            let canSave = LocalPlaylistStore.canSave(track)
            let isFavorite = store.isFavorite(track)
            let layout = axis == .vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Button {
                    toggleFavorite(in: store)
                } label: {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .contentTransition(.symbolEffect(.replace))
                        // 写在图标上：按钮样式自己设了前景色，写在按钮外面不生效。
                        .foregroundStyle(isFavorite ? theme.colors.accent : theme.colors.textPrimary)
                }
                .buttonStyle(.themedIcon(.title3))
                .accessibilityLabel(Text(isFavorite ? "取消收藏" : "收藏"))
                .accessibilityHint(Text(Self.favoriteHint(playlistName: store.favoritesPlaylist?.name)))

                Button {
                    isPickingPlaylist = true
                } label: {
                    Image(systemName: "text.badge.plus")
                }
                .buttonStyle(.themedIcon(.title3))
                .accessibilityLabel(Text("添加到歌单…"))
            }
            .disabled(!canSave)
            .opacity(canSave ? 1 : 0.4)
            .sheet(isPresented: $isPickingPlaylist) {
                LocalPlaylistPickerSheet(track: track)
                    .environment(store)
            }
            .onChange(of: track.id) { feedback = nil }
        }
    }

    nonisolated static func favoriteHint(playlistName: String?) -> String {
        playlistName.map { String(localized: "加入或移出“\($0)”") }
            ?? String(localized: "第一次收藏会新建歌单“\(LocalPlaylistStore.defaultFavoritesName)”")
    }

    nonisolated static func message(for change: LocalPlaylistStore.FavoriteChange) -> String {
        switch change {
        case let .added(name): String(localized: "已收藏到“\(name)”")
        case let .removed(name): String(localized: "已从“\(name)”移出")
        }
    }

    private func toggleFavorite(in store: LocalPlaylistStore) {
        do {
            show(Self.message(for: try store.toggleFavorite(track)))
        } catch {
            show(error.localizedDescription)
        }
    }

    private func show(_ message: String) {
        feedbackSerial += 1
        let serial = feedbackSerial
        feedback = message
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            if serial == feedbackSerial { feedback = nil }
        }
    }
}

/// 收藏操作的结果提示（一行小字）；电台推送的曲目显示不能收藏的说明。没有内容时不占位。
struct NowPlayingSaveFeedback: View {
    let track: TrackItem
    let message: String?

    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            if let message {
                Text(message)
            } else if !LocalPlaylistStore.canSave(track) {
                Text("电台推送的歌曲无法收藏")
            }
        }
        .themedFont(.footnote)
        .foregroundStyle(theme.colors.textSecondary)
        .lineLimit(1)
        .animation(.default, value: message)
    }
}

/// 竖条里的“收藏 / 添加到歌单”组合：两个按钮竖排，包在一块独立的玻璃底里，放在听歌识曲按钮下方（主界面与全屏播放页同一位置）。
/// 操作对象是正在播放的曲目；没有曲目时不显示。结果用全局提示条显示。
struct NowPlayingSaveGroup: View {
    static let width: CGFloat = 52

    @Environment(PlayerCoordinator.self) private var player: PlayerCoordinator?
    @Environment(AppRouter.self) private var router: AppRouter?
    @State private var feedback: String?

    var body: some View {
        if let track = player?.nowPlaying {
            NowPlayingSaveButtons(track: track, feedback: $feedback, axis: .vertical)
                // 竖条宽度固定，按钮不随字号放大超出竖条（同竖条里的收起按钮）。
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .padding(.vertical, 4)
                .frame(width: Self.width)
                .glassEffect(.regular, in: .capsule)
                .onChange(of: feedback) { _, message in
                    if let message { router?.showNotice(message) }
                }
        }
    }
}

extension EnvironmentValues {
    /// 收藏 / 添加到歌单的按钮是否放在屏幕一侧的竖条里（有竖向栏时为 true，曲目信息里就不再放）。
    @Entry var nowPlayingSaveButtonsInSideBar = false
}
