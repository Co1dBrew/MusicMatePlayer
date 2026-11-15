import SwiftUI

// MARK: - 入口（资料库 > 歌单）

/// 资料库“歌单”种类顶部的入口行：进入本机歌单列表。
struct LocalPlaylistsEntryRow: View {
    @Environment(LocalPlaylistStore.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        NavigationLink {
            LocalPlaylistListView()
                .extendsToDockedPlayer()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "star.square.on.square")
                    .themedFont(.title3)
                    .foregroundStyle(theme.colors.accent)
                    .frame(minWidth: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("MusicMate 歌单")
                        .themedFont(.body, weight: .medium)
                        .foregroundStyle(theme.colors.textPrimary)
                    Text(LocalPlaylistText.entrySummary(count: store.playlists.count))
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .themedFont(.footnote, weight: .semibold)
                    .foregroundStyle(theme.colors.textSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

nonisolated enum LocalPlaylistText {
    static func entrySummary(count: Int) -> String {
        count == 0
            ? String(localized: "只保存在本 App 里，不会出现在“音乐”App")
            : String(localized: "\(count) 个歌单 · 只保存在本 App 里")
    }

    static func trackCount(_ count: Int) -> String {
        count == 0 ? String(localized: "还没有歌曲") : String(localized: "\(count) 首歌")
    }
}

// MARK: - 歌单列表

/// 本机歌单列表：新建、重命名、删除、设为快速收藏的目标。
struct LocalPlaylistListView: View {
    @Environment(LocalPlaylistStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme

    @State private var isCreating = false
    @State private var renaming: LocalPlaylist?
    @State private var deleting: LocalPlaylist?
    @State private var nameDraft = ""

    var body: some View {
        List {
            if store.playlists.isEmpty {
                MusicStatusView(
                    systemImage: "music.note.list",
                    title: String(localized: "还没有歌单"),
                    message: String(localized: "这里的歌单只保存在 MusicMate 里，不会出现在“音乐”App，可以随时增删。"),
                    actionTitle: String(localized: "新建歌单"),
                    action: beginCreating
                )
                .frame(maxWidth: .infinity)
                .listRowSeparator(.hidden)
                .themedListRowBackground()
            } else {
                Section {
                    ForEach(store.playlists) { playlist in
                        NavigationLink {
                            LocalPlaylistDetailView(playlistID: playlist.id)
                                .extendsToDockedPlayer()
                        } label: {
                            row(playlist)
                        }
                        .themedListRowBackground()
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) { deleting = playlist } label: {
                                Label("删除", systemImage: "trash")
                            }
                            Button { beginRenaming(playlist) } label: {
                                Label("重命名", systemImage: "pencil")
                            }
                        }
                        .contextMenu {
                            if store.favoritesPlaylistID != playlist.id {
                                Button { setFavorites(playlist) } label: {
                                    Label("设为快速收藏歌单", systemImage: "star")
                                }
                            }
                            Button { beginRenaming(playlist) } label: {
                                Label("重命名", systemImage: "pencil")
                            }
                            Button(role: .destructive) { deleting = playlist } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                } footer: {
                    Text("这些歌单只保存在 MusicMate 里，不会出现在“音乐”App 或其他设备上。带星标的是快速收藏歌单，可在 设置 > 快速收藏 里更改。")
                }
            }
        }
        .musicListStyle()
        .navigationTitle(Text("MusicMate 歌单"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: beginCreating) {
                    Label("新建歌单", systemImage: "plus")
                }
            }
        }
        .alert(Text("新建歌单"), isPresented: $isCreating) {
            TextField(text: $nameDraft, prompt: Text("歌单名称")) { Text("歌单名称") }
            Button("新建") { create() }
            Button("取消", role: .cancel) {}
        }
        .alert(Text("重命名歌单"), isPresented: renamingBinding) {
            TextField(text: $nameDraft, prompt: Text("歌单名称")) { Text("歌单名称") }
            Button("保存") { rename() }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog(
            Text("删除“\(deleting?.name ?? "")”？"),
            isPresented: deletingBinding,
            titleVisibility: .visible
        ) {
            Button("删除歌单", role: .destructive) { delete() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("歌单和里面的歌曲记录会从 MusicMate 里删除，不影响你的 Apple Music 资料库。")
        }
    }

    private func row(_ playlist: LocalPlaylist) -> some View {
        HStack(spacing: 12) {
            ArtworkView(source: playlist.entries.first?.track.artwork, size: 48)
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
            if store.favoritesPlaylistID == playlist.id {
                Image(systemName: "star.fill")
                    .foregroundStyle(theme.colors.accent)
                    .accessibilityLabel(Text("快速收藏歌单"))
            }
        }
    }

    private var renamingBinding: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var deletingBinding: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private func beginCreating() {
        nameDraft = ""
        isCreating = true
    }

    private func beginRenaming(_ playlist: LocalPlaylist) {
        nameDraft = playlist.name
        renaming = playlist
    }

    private func create() {
        report { try store.createPlaylist(name: nameDraft) }
    }

    private func rename() {
        guard let playlist = renaming else { return }
        report { try store.rename(id: playlist.id, to: nameDraft) }
    }

    private func delete() {
        guard let playlist = deleting else { return }
        report { try store.delete(id: playlist.id) }
    }

    private func setFavorites(_ playlist: LocalPlaylist) {
        report {
            try store.setFavoritesPlaylist(id: playlist.id)
            router.showNotice(String(localized: "快速收藏将加入“\(playlist.name)”"), systemImage: "star.fill")
        }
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

/// 本机歌单的内容：播放 / 随机播放、点歌播放；“编辑”里删除、拖动排序。
struct LocalPlaylistDetailView: View {
    let playlistID: UUID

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
        .onChange(of: playlist == nil) { _, isGone in
            if isGone { dismiss() }
        }
    }

    private func header(_ playlist: LocalPlaylist, tracks: [TrackItem]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(playlist.name)
                    .themedFont(.title2, weight: .bold)
                    .foregroundStyle(theme.colors.textPrimary)
                Text(LocalPlaylistText.trackCount(tracks.count) + " · " + String(localized: "只保存在本 App 里"))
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

/// 为一首歌选歌单：点一行加入，已在里面的再点一下移出；也可以当场新建歌单并加入。
struct LocalPlaylistPickerSheet: View {
    let track: TrackItem

    @Environment(LocalPlaylistStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var newName = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        ArtworkView(source: track.artwork, size: 44)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .themedFont(.body, weight: .medium)
                                .foregroundStyle(theme.colors.textPrimary)
                                .lineLimit(1)
                            Text(track.artistName)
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
                            let isMember = playlist.contains(track.ref)
                            Button {
                                toggle(playlist, isMember: isMember)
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
                                    Image(systemName: isMember ? "checkmark.circle.fill" : "circle")
                                        .themedFont(.title3)
                                        .foregroundStyle(isMember ? theme.colors.accent : theme.colors.textSecondary)
                                        .accessibilityHidden(true)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityValue(Text(isMember ? "已加入" : "未加入"))
                            .accessibilityHint(Text(isMember ? "点按从这个歌单移出" : "点按加入这个歌单"))
                        }
                    }
                } header: {
                    Text("歌单")
                } footer: {
                    Text("点一下加入，再点一下移出。歌单只保存在 MusicMate 里。")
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
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        // 从正在播放页弹出时会继承那里的居中对齐。
        .multilineTextAlignment(.leading)
    }

    private func toggle(_ playlist: LocalPlaylist, isMember: Bool) {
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
            try store.add(track, to: playlist.id)
            newName = ""
        }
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
