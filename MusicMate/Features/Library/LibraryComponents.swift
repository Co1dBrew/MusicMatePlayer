import SwiftUI

/// 资料库的分页列表：按 `list.phase` 显示载入中 / 空态 / 失败（重试）/ 列表；
/// 每行出现时检查是否需要加载下一页，列表底部显示加载进度、失败重试或条目总数。
struct LibraryPagedList<Item: Identifiable & Sendable, Row: View, Leading: View>: View {
    let list: LibraryListModel<Item>
    /// `leading` 里的行数（歌单种类：本机歌单）。大于 0 时，资料库这一侧还在载入 / 为空 / 失败也照常显示这些行。
    var leadingCount = 0
    /// 排在资料库条目前面的行（同一个列表里）。
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let row: ([Item], Int) -> Row

    @Environment(\.theme) private var theme

    var body: some View {
        if leadingCount > 0, list.phase != .loaded {
            leadingOnlyList
        } else {
            switch list.phase {
            case .idle, .loading:
                MusicLoadingView(title: String(localized: "正在载入\(list.kind.displayName)…"))
            case .empty:
                emptyState
            case .failed(let error):
                MusicStatusView(
                    systemImage: "exclamationmark.triangle",
                    title: String(localized: "载入\(list.kind.displayName)失败"),
                    message: error.localizedDescription,
                    actionTitle: String(localized: "重试"),
                    action: { list.retry() }
                )
            case .loaded:
                loadedList
            }
        }
    }

    /// 只有 `leading` 的行可显示时（资料库这一侧还没有内容）：这些行 + 一行资料库的状态。
    private var leadingOnlyList: some View {
        List {
            leading()
            Group {
                switch list.phase {
                case .idle, .loading:
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在载入资料库中的\(list.kind.displayName)…")
                            .themedFont(.footnote)
                            .foregroundStyle(theme.colors.textSecondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                case .failed(let error):
                    Button {
                        list.retry()
                    } label: {
                        Label(
                            String(localized: "载入资料库中的\(list.kind.displayName)失败：\(error.localizedDescription) 点按重试"),
                            systemImage: "arrow.clockwise"
                        )
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.accent)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                case .empty, .loaded:
                    Text("共 \(leadingCount) 项")
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .themedListRowBackground()
            .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await list.refresh() }
    }

    private var loadedList: some View {
        let items = list.items
        return List {
            leading()
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                row(items, index)
                    .themedListRowBackground()
                    .onAppear { list.loadMoreIfNeeded(after: item.id) }
            }
            footer
                .themedListRowBackground()
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // 下拉刷新：资料库可能在“音乐”App 或其他设备上改过。
        .refreshable { await list.refresh() }
    }

    @ViewBuilder
    private var footer: some View {
        if let error = list.loadMoreError {
            Button {
                list.retry()
            } label: {
                Label(String(localized: "载入更多失败：\(error.localizedDescription) 点按重试"), systemImage: "arrow.clockwise")
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.accent)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else if list.hasMore || list.isLoadingMore {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityLabel(Text("正在载入更多"))
                .onAppear { list.loadMore() }
        } else {
            Text("共 \(list.items.count + leadingCount) 项")
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        let name = list.kind.displayName
        if list.genre != nil {
            MusicStatusView(
                systemImage: "line.3.horizontal.decrease.circle",
                title: String(localized: "没有符合条件的\(name)"),
                message: String(localized: "换个关键词或流派试试。"),
                actionTitle: String(localized: "显示全部流派"),
                action: { list.setGenre(nil) }
            )
        } else if list.isFiltered {
            MusicStatusView(
                systemImage: "line.3.horizontal.decrease.circle",
                title: String(localized: "没有符合条件的\(name)"),
                message: String(localized: "换个关键词试试。")
            )
        } else {
            MusicStatusView(
                systemImage: "music.note.list",
                title: String(localized: "资料库中还没有\(name)"),
                message: String(localized: "添加到资料库的\(name)会显示在这里。"),
                actionTitle: String(localized: "重新载入"),
                action: { list.reload() }
            )
        }
    }
}

extension LibraryPagedList where Leading == EmptyView {
    init(list: LibraryListModel<Item>, @ViewBuilder row: @escaping ([Item], Int) -> Row) {
        self.init(list: list, leadingCount: 0, leading: { EmptyView() }, row: row)
    }
}

/// 右上角排序菜单：只列该种类支持的排序，另选方向。
struct LibrarySortMenu<Item: Identifiable & Sendable>: View {
    let list: LibraryListModel<Item>

    var body: some View {
        Menu {
            Picker(selection: Binding(get: { list.sort }, set: { list.setSort($0) })) {
                ForEach(list.supportedSorts, id: \.self) { sort in
                    Text(sort.displayName).tag(sort)
                }
            } label: {
                Text("排序方式")
            }
            Picker(selection: Binding(get: { list.ascending }, set: { list.setAscending($0) })) {
                Text(list.sort.directionName(ascending: list.sort.defaultAscending)).tag(list.sort.defaultAscending)
                Text(list.sort.directionName(ascending: !list.sort.defaultAscending)).tag(!list.sort.defaultAscending)
            } label: {
                Text("顺序")
            }
        } label: {
            Label("排序", systemImage: "arrow.up.arrow.down")
        }
        .accessibilityLabel(Text("排序"))
        .accessibilityValue(Text("\(list.sort.displayName)，\(list.sort.directionName(ascending: list.ascending))"))
    }
}

/// 歌曲的流派筛选标签（候选从已加载歌曲汇总）。
struct LibraryGenreChips: View {
    let list: LibraryListModel<TrackItem>

    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                chip(String(localized: "全部流派"), isSelected: list.genre == nil) { list.setGenre(nil) }
                ForEach(list.genreOptions, id: \.self) { genre in
                    chip(genre, isSelected: list.genre == genre) {
                        list.setGenre(list.genre == genre ? nil : genre)
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
    }

    private func chip(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .themedFont(.subheadline, weight: .medium)
                .foregroundStyle(isSelected ? theme.colors.onAccent : theme.colors.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Capsule().fill(isSelected ? theme.colors.accent : theme.colors.surfaceSecondary))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 资料库歌曲行：TrackRow + 行尾属性（流派、播放次数、上次播放、加入时间；流派未知时不显示流派，其余没有的显示“未知 / 暂无记录”）。
struct LibrarySongRow: View {
    let tracks: [TrackItem]
    let index: Int

    var body: some View {
        let track = tracks[index]
        TrackRow(tracks: tracks, index: index, detail: .artist) {
            LibrarySongAttributes(track: track)
        }
        .accessibilityValue(Text(LibraryAttributeFormatter().accessibilityDescription(for: track)))
    }
}

/// 选择模式下的资料库歌曲行：点按只勾选、不播放（`SelectableTrackRow`），行尾属性同 `LibrarySongRow`。
struct LibrarySelectableSongRow: View {
    let track: TrackItem
    let selection: TrackSelectionModel

    var body: some View {
        SelectableTrackRow(track: track, isSelected: selection.isSelected(track), detail: .artist) {
            selection.toggle(track)
        } trailing: {
            LibrarySongAttributes(track: track)
        }
        .accessibilityValue(Text(LibraryAttributeFormatter().accessibilityDescription(for: track)))
    }
}

/// 歌曲行尾属性（VoiceOver 不读，由行的 accessibilityValue 朗读）。
private struct LibrarySongAttributes: View {
    let track: TrackItem

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            ForEach(LibraryAttributeFormatter().summaryLines(for: track), id: \.self) { line in
                Text(line)
                    .lineLimit(1)
            }
        }
        .themedFont(.caption)
        .foregroundStyle(theme.colors.textSecondary)
        .multilineTextAlignment(.trailing)
        .accessibilityHidden(true)
    }
}

struct LibraryAlbumRow: View {
    let album: AlbumItem

    @Environment(\.theme) private var theme

    var body: some View {
        LibraryItemRowLayout(
            artwork: album.artwork,
            title: album.title,
            subtitle: album.trackCount > 0
                ? String(localized: "\(album.artistName) · \(album.trackCount) 首")
                : album.artistName
        )
    }
}

struct LibraryArtistRow: View {
    let artist: ArtistItem

    var body: some View {
        LibraryItemRowLayout(artwork: artist.artwork, title: artist.name, subtitle: artist.genreNames.first, circular: true)
    }
}

struct LibraryPlaylistRow: View {
    let playlist: PlaylistItem

    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        HStack(spacing: 8) {
            LibraryItemRowLayout(
                artwork: playlist.artwork,
                title: playlist.name,
                subtitle: playlist.curatorName ?? playlist.shortDescription
            )
            PlaylistQuickPlayButton(name: playlist.name) { [repository = environment.repository] in
                try await repository.playlistTracks(playlist)
            }
        }
    }
}

/// 歌单行尾的“直接播放”按钮：不用点进歌单，从第一首能播的歌开始播放整个歌单。
/// 资料库歌单要先取曲目（取的时候显示进度）；取不到或是空歌单时用提示条说明。
struct PlaylistQuickPlayButton: View {
    let name: String
    var isDisabled = false
    let tracks: () async throws -> [TrackItem]

    @Environment(PlayerCoordinator.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme
    @State private var isLoading = false

    var body: some View {
        Button {
            guard !isLoading else { return }
            isLoading = true
            Task {
                defer { isLoading = false }
                do {
                    let tracks = try await tracks()
                    guard !tracks.isEmpty else {
                        router.showNotice(String(localized: "这个歌单还没有歌曲"), systemImage: "music.note")
                        return
                    }
                    await TrackListPlayback.play(tracks, shuffled: false, player: player, router: router)
                } catch is CancellationError {
                } catch {
                    router.showNotice(error.localizedDescription, systemImage: "exclamationmark.triangle")
                }
            }
        } label: {
            ZStack {
                if isLoading {
                    ProgressView()
                } else {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(theme.colors.accent)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.35 : 1)
        .accessibilityLabel(Text("播放“\(name)”"))
    }
}

/// 歌单列表里的本机歌单行：外观同资料库歌单，名称后带“仅 MusicMate”角标；快速收藏歌单另带星标。
struct LibraryLocalPlaylistRow: View {
    let playlist: LocalPlaylist
    let isFavorites: Bool

    var body: some View {
        HStack(spacing: 8) {
            LibraryItemRowLayout(
                artwork: playlist.entries.first?.track.artwork,
                title: playlist.name,
                subtitle: LocalPlaylistText.trackCount(playlist.entries.count),
                badge: LocalPlaylistText.badge,
                showsStar: isFavorites
            )
            .accessibilityValue(Text(isFavorites ? "只保存在 MusicMate 里，快速收藏歌单" : "只保存在 MusicMate 里"))
            PlaylistQuickPlayButton(name: playlist.name, isDisabled: playlist.entries.isEmpty) { playlist.tracks }
        }
    }
}

/// 专辑 / 艺人 / 歌单行的共用外观：封面 + 标题（+ 角标、星标）+ 副标题。
private struct LibraryItemRowLayout: View {
    let artwork: ArtworkSource?
    let title: String
    var subtitle: String?
    var circular = false
    /// 标题后的小角标（本机歌单用）。
    var badge: String?
    var showsStar = false

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            if circular {
                ArtworkView(source: artwork, size: 56).clipShape(Circle())
            } else {
                ArtworkView(source: artwork, size: 56)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .themedFont(.body, weight: .medium)
                        .foregroundStyle(theme.colors.textPrimary)
                        .lineLimit(1)
                    if let badge {
                        Text(badge)
                            .themedFont(.caption2, weight: .semibold)
                            .foregroundStyle(theme.colors.accent)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(theme.colors.accent.opacity(0.15)))
                            .fixedSize()
                    }
                    if showsStar {
                        Image(systemName: "star.fill")
                            .themedFont(.caption)
                            .foregroundStyle(theme.colors.accent)
                            .accessibilityHidden(true)
                    }
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .themedFont(.subheadline)
                        .foregroundStyle(theme.colors.textSecondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
