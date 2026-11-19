import SwiftUI

/// “资料库”标签的根视图（外层 NavigationStack 由 `MainTabView` 提供）。
///
/// - 顶部切换 歌单 / 歌曲 / 专辑 / 艺人（歌单在最前，也是默认种类；歌单行尾有直接播放按钮）；右上角排序菜单（只列该种类支持的排序）与方向；搜索框过滤当前列表；歌曲另有流派标签。
/// - 固定头部（真机反馈 UI5）：大号“资料库”标题 + 分段栏（+ 流派条）在列表之上、不参与滚动，只有下面的列表上下滚动；
///   导航栏 inline 且不显示标题（`toolbar(removing: .title)`，只留工具栏按钮），没有大标题收缩、不会被分段栏盖住，也不会出现两个标题；
///   搜索固定为右上角按钮（`DefaultToolbarItem(kind: .search, placement: .topBarTrailing)` + `.searchToolbarBehavior(.minimize)`），
///   否则 iPhone 默认把搜索框放进导航栏抽屉，排到固定标题上面。
///   `navigationTitle` 仍设为“资料库”（返回按钮、无权限时 `MusicAccessGate` 的说明页用）。
/// - 列表分页懒加载（`LibraryModel`，每页 100，滚到末尾自动加载下一页）。
/// - 专辑、歌单、艺人经 `MusicDetailRoute` 推入详情页（本视图注册 `.musicDetailDestinations()`）。
/// - 1.1 起左上角有“智能歌单”入口（Pro，`SmartRulesEntryButton`），规则歌单的写入在 `Features/SmartRules/` 里经同步服务完成；
///   旁边是“查找重复歌曲”（`DuplicateTracksEntryButton`，不是 Pro，所有种类都显示）→ `DuplicateTracksView`。
/// - 1.1 起歌曲种类右上角“选择”进入多选（`TrackSelectionModel`，不是 Pro）：点行只勾选不播放，工具栏变为“全选”“完成”，
///   底部操作栏“播放下一首 / 稍后播放 / 加入歌单…”（`TrackSelectionBar`，加入歌单经 `AddToPlaylistSheet` → `PlaylistWriteGateway`）。
///   切换种类、离开本页（切标签、推入其他页、失去权限）、换数据仓库时退出选择模式并清空。
/// - 竖向栏时（iOS 27.1+ `toolbarVerticalEdge` 非 nil，导航栏按钮与标签栏排进屏幕一侧的竖条，F2）：智能歌单、查找重复歌曲、
///   排序、选择 / 新建歌单收进“更多”菜单，竖条里只留“更多”和系统搜索；选择模式只留“全选”“完成”和搜索。
///   竖条里的按钮数登记给主界面（`sideBarToolbarItems(_:in:)`），听歌识曲按钮据此避开；竖条放不下识曲按钮时“更多”里多一项“听歌识曲”。
///   没有竖向栏时工具栏不变。
struct LibraryView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(EntitlementStore.self) private var entitlements
    @Environment(AppRouter.self) private var router
    @Environment(MusicRecognitionService.self) private var recognition: MusicRecognitionService?
    @Environment(SideBarToolbarRegistry.self) private var sideBarToolbars: SideBarToolbarRegistry?
    @Environment(\.theme) private var theme
    @State private var model = LibraryModel()
    @State private var selection = TrackSelectionModel()
    /// 最近一次弹出的加入歌单流程（关闭后保留到下次弹出，`onDismiss` 据此决定是否退出选择模式）。
    @State private var addToPlaylist: AddToPlaylistModel?
    @State private var isShowingAddToPlaylist = false
    @State private var isShowingSmartRules = false
    @State private var isShowingDuplicates = false
    /// “更多”菜单里的智能歌单未解锁时弹出的 Pro 购买页（菜单项里挂的弹窗不会弹出，由本页弹，行为同 `ProLockedButton`）。
    @State private var smartRulesPaywall: ProFeature?
    /// 本机歌单的新建 / 重命名 / 删除弹窗状态。
    @State private var localPlaylistEditing = LocalPlaylistEditing()

    var body: some View {
        MusicAccessGate(requirement: .library) {
            VerticalTabBarReader { hasVerticalBar in
                content(compactToolbar: hasVerticalBar)
            }
                .onAppear {
                    model.setRepository(environment.repository)
                    model.activate()
                }
                .onDisappear { selection.end() }
        }
        .navigationTitle(Text("资料库"))
        .musicDetailDestinations()
        .onChange(of: ObjectIdentifier(environment.repository)) {
            selection.end()
            model.setRepository(environment.repository)
        }
        // 本 App 新建了歌单或往歌单里加了歌（加入歌单、智能歌单同步）：歌单列表重新加载。
        .onChange(of: environment.playlistGateway.libraryChangeCount) {
            model.playlistsDidChange()
        }
        .sheet(isPresented: $isShowingAddToPlaylist, onDismiss: {
            // 全部加入成功才退出选择模式；取消或失败时保留选择，可以再试。
            if addToPlaylist?.didFinishSuccessfully == true { selection.end() }
        }) {
            if let addToPlaylist {
                AddToPlaylistSheet(model: addToPlaylist)
            }
        }
        #if DEBUG_PANEL
        .task { await applyDemoScreen() }
        #endif
    }

    /// - Parameter compactToolbar: 竖向栏时为 true：次要按钮收进“更多”菜单（见类型说明）。
    private func content(compactToolbar: Bool) -> some View {
        // 头部与列表上下排开：头部不在滚动区里，列表只在自己的区域内滚动（不会滚到标题下面）。
        VStack(spacing: 0) {
            header
            listContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .themedBackground()
        .safeAreaBar(edge: .bottom) {
            if selection.isSelecting {
                TrackSelectionBar(selection: selection, displayedTracks: model.songs.items) { tracks in
                    presentAddToPlaylist(tracks)
                }
            }
        }
        // 标题由头部显示：导航栏 inline、去掉系统标题，只留工具栏按钮（不收缩、不重复）。
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        .searchable(text: $model.filterText, prompt: Text("筛选\(model.selectedKind.displayName)"))
        .searchToolbarBehavior(.minimize)
        .toolbar { toolbarContent(compact: compactToolbar) }
        .sideBarToolbarItems(toolbarItemCount(compact: compactToolbar), in: .library)
        .proPaywall(feature: $smartRulesPaywall)
        .localPlaylistEditing($localPlaylistEditing)
        .navigationDestination(isPresented: $isShowingSmartRules) {
            SmartRuleListView(presentsSampleEditor: presentsSampleEditor)
                .extendsToDockedPlayer()
        }
        .navigationDestination(isPresented: $isShowingDuplicates) {
            DuplicateTracksView()
                .extendsToDockedPlayer()
        }
    }

    @ToolbarContentBuilder
    private func toolbarContent(compact: Bool) -> some ToolbarContent {
        if !compact {
            ToolbarItem(placement: .topBarLeading) {
                SmartRulesEntryButton(isShowingRules: $isShowingSmartRules)
            }
            ToolbarItem(placement: .topBarLeading) {
                DuplicateTracksEntryButton(isShowingDuplicates: $isShowingDuplicates)
            }
        }
        if selection.isSelecting {
            ToolbarItem(placement: .topBarTrailing) {
                Button("全选") { selection.selectAll(model.songs.items) }
                    .disabled(selection.containsAll(model.songs.items))
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { selection.end() }
            }
        } else if compact {
            ToolbarItem(placement: .topBarTrailing) { moreMenu }
        } else {
            if model.selectedKind == .songs {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("选择") { selection.begin() }
                        .disabled(model.songs.items.isEmpty)
                }
            }
            if model.selectedKind == .playlists {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        localPlaylistEditing.beginCreating()
                    } label: {
                        Label("新建 MusicMate 歌单", systemImage: "plus")
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) { sortMenu }
        }
        // 搜索固定为右上角按钮（iPad 原本如此）：iPhone 默认放在导航栏抽屉里，会排到固定的“资料库”标题上面。
        DefaultToolbarItem(kind: .search, placement: .topBarTrailing)
    }

    /// 竖条里的导航栏按钮数（含系统搜索按钮），与 `toolbarContent(compact:)` 一致。
    private func toolbarItemCount(compact: Bool) -> Int {
        let search = 1
        if selection.isSelecting { return (compact ? 0 : 2) + 2 + search }
        if compact { return 1 + search }
        let selectOrCreate = model.selectedKind == .songs || model.selectedKind == .playlists ? 1 : 0
        return 2 + selectOrCreate + 1 + search
    }

    /// 竖向栏时的“更多”菜单：选择 / 新建歌单、排序（子菜单）、智能歌单、查找重复歌曲；竖条放不下识曲按钮时再加“听歌识曲”。
    /// 选择模式下不显示（这些项在选择模式里原本就没有，或会离开本页、结束选择）。
    private var moreMenu: some View {
        Menu {
            Section {
                if model.selectedKind == .songs {
                    Button { selection.begin() } label: {
                        Label("选择", systemImage: "checkmark.circle")
                    }
                    .disabled(model.songs.items.isEmpty)
                }
                if model.selectedKind == .playlists {
                    Button { localPlaylistEditing.beginCreating() } label: {
                        Label("新建 MusicMate 歌单", systemImage: "plus")
                    }
                }
                sortMenu
            }
            Section {
                let isLocked = SmartRulesEntry.isLocked(entitlements)
                Button {
                    // 同 `SmartRulesEntryButton`（`ProLockedButton`）：已解锁推入智能歌单，未解锁弹出 Pro 购买页。
                    if SmartRulesEntry.isLocked(entitlements) {
                        smartRulesPaywall = .smartRules
                    } else {
                        isShowingSmartRules = true
                    }
                } label: {
                    Label("智能歌单", systemImage: "wand.and.stars")
                    if isLocked { Text("需要 Pro") }
                }
                .accessibilityHint(isLocked ? Text("需要 Pro，轻点查看购买选项") : Text(verbatim: ""))
                Button { isShowingDuplicates = true } label: {
                    Label("查找重复歌曲", systemImage: "square.on.square")
                }
            }
            if sideBarToolbars?.isRecognitionButtonHidden == true, let recognition {
                Section {
                    Button { router.startRecognition(with: recognition) } label: {
                        Label("听歌识曲", systemImage: "shazam.logo.fill")
                    }
                }
            }
        } label: {
            Label("更多", systemImage: "ellipsis.circle")
        }
        .accessibilityLabel(Text("更多"))
    }

    /// 固定头部：大号标题、分段栏、流派条（歌曲种类且有已知流派时）。不参与列表滚动，选择模式下照常显示。
    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("资料库")
                .themedFont(.largeTitle, weight: .bold)
                .foregroundStyle(theme.colors.textPrimary)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 16)

            VStack(spacing: 4) {
                Picker(selection: kindBinding) {
                    ForEach(LibraryContentKind.displayOrder, id: \.self) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                } label: {
                    Text("资料库内容")
                }
                .pickerStyle(.segmented)
                .controlSize(.large)
                .padding(.horizontal, 16)

                if model.selectedKind == .songs, !model.songs.genreOptions.isEmpty {
                    LibraryGenreChips(list: model.songs)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    /// 切换种类即退出选择模式（选择只在歌曲种类）。
    private var kindBinding: Binding<LibraryContentKind> {
        Binding(
            get: { model.selectedKind },
            set: { kind in
                if kind != model.selectedKind { selection.end() }
                model.selectedKind = kind
            }
        )
    }

    @ViewBuilder
    private var sortMenu: some View {
        switch model.selectedKind {
        case .songs: LibrarySortMenu(list: model.songs)
        case .albums: LibrarySortMenu(list: model.albums)
        case .artists: LibrarySortMenu(list: model.artists)
        case .playlists: LibrarySortMenu(list: model.playlists)
        }
    }

    @ViewBuilder
    private var listContent: some View {
        switch model.selectedKind {
        case .songs:
            LibraryPagedList(list: model.songs) { tracks, index in
                if selection.isSelecting {
                    LibrarySelectableSongRow(track: tracks[index], selection: selection)
                } else {
                    LibrarySongRow(tracks: tracks, index: index)
                }
            }
        case .albums:
            LibraryPagedList(list: model.albums) { albums, index in
                NavigationLink(value: MusicDetailRoute.album(albums[index])) {
                    LibraryAlbumRow(album: albums[index])
                }
            }
        case .artists:
            LibraryPagedList(list: model.artists) { artists, index in
                NavigationLink(value: MusicDetailRoute.artist(artists[index])) {
                    LibraryArtistRow(artist: artists[index])
                }
            }
        case .playlists:
            // 本机歌单（只存在 MusicMate 里，带“仅 MusicMate”角标）和资料库歌单在同一个列表里，本机歌单在前。
            LibraryPagedList(
                list: model.playlists,
                leadingCount: LocalPlaylistLibraryRows.visible(
                    environment.localPlaylists.playlists, filterText: model.filterText
                ).count
            ) {
                LocalPlaylistLibraryRows(filterText: model.filterText, editing: $localPlaylistEditing)
            } row: { playlists, index in
                NavigationLink(value: MusicDetailRoute.playlist(playlists[index])) {
                    LibraryPlaylistRow(playlist: playlists[index])
                }
            }
        }
    }

    private func presentAddToPlaylist(_ tracks: [TrackItem]) {
        addToPlaylist = AddToPlaylistModel(tracks: tracks.map(\.ref), gateway: environment.playlistGateway)
        isShowingAddToPlaylist = true
    }

    #if DEBUG_PANEL
    /// 截图钩子：`library:<songs|albums|artists|playlists>` 切到对应种类；`smartRules` / `smartRuleEditor` 推入智能歌单；
    /// `librarySelect` / `addToPlaylist` 歌曲列表进入选择模式并预选前 3 首（后者再弹出加入歌单面板）；`duplicates` 推入重复歌曲页。
    private func applyDemoScreen() async {
        switch AppDemoScreen.fromLaunchArguments() {
        case let .library(kind)?:
            model.setRepository(environment.repository)
            model.selectedKind = kind
        case .smartRules?, .smartRuleEditor?:
            model.setRepository(environment.repository)
            isShowingSmartRules = true
        case .duplicates?:
            model.setRepository(environment.repository)
            isShowingDuplicates = true
        case let screen? where screen == .librarySelect || screen == .addToPlaylist:
            model.setRepository(environment.repository)
            model.selectedKind = .songs
            // 等第一页载入（假数据默认延迟 250 ms），最多约 5 秒。
            for _ in 0 ..< 50 where model.songs.items.isEmpty {
                try? await Task.sleep(for: .milliseconds(100))
            }
            selection.begin()
            for track in model.songs.items.prefix(3) {
                selection.toggle(track)
            }
            if screen == .addToPlaylist {
                presentAddToPlaylist(selection.selectedTracks(orderedBy: model.songs.items))
            }
        default:
            break
        }
    }
    #endif

    /// 截图钩子 `-MMDemoScreen smartRuleEditor`：规则列表打开后弹出示例规则的编辑器。
    private var presentsSampleEditor: Bool {
        #if DEBUG_PANEL
        AppDemoScreen.fromLaunchArguments() == .smartRuleEditor
        #else
        false
        #endif
    }
}
