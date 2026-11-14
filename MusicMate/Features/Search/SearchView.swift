import SwiftUI

/// “搜索”标签的根视图（外层 NavigationStack 由 `MainTabView` 提供）。
/// 范围：Apple Music 曲库 / 我的资料库；输入防抖 300 ms（`SearchModel`）；结果按歌曲 / 艺人 / 专辑 / 歌单分组，
/// 艺人、专辑、歌单经 `MusicDetailRoute` 推入详情页（本视图注册 `.musicDetailDestinations()`）。
struct SearchView: View {
    /// 歌曲分组收起时显示的条数。
    static let songPreviewCount = 5

    @Environment(AppEnvironment.self) private var environment
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme
    @State private var model = SearchModel()
    /// 自然语言选曲面板（入口卡片在搜索框为空时显示）。
    @State private var naturalSelection: NaturalSelectionRequest?
    #if DEBUG_PANEL
    @State private var didApplyDemoNaturalSelection = false
    #endif

    var body: some View {
        MusicAccessGate(requirement: .catalog) {
            content
        }
        .navigationTitle(Text("搜索"))
        .musicDetailDestinations()
        .onAppear {
            model.setRepository(environment.repository)
            consumePendingSearch()
        }
        .onChange(of: ObjectIdentifier(environment.repository)) {
            model.setRepository(environment.repository)
        }
        // 自然语言选曲“搜索 Apple Music”：AppRouter 的待搜索词 → 填入并立即在曲库中搜索，取走即清空。
        .onChange(of: router.pendingSearchQuery) { consumePendingSearch() }
        .sheet(item: $naturalSelection) { request in
            NaturalSelectionView(request: request)
        }
        #if DEBUG_PANEL
        .task { applyDemoQuery() }
        .task(id: router.selectedTab) { applyDemoNaturalSelection() }
        #endif
    }

    private func consumePendingSearch() {
        guard router.pendingSearchQuery != nil else { return }
        model.setRepository(environment.repository)
        model.consumePendingSearch(from: router)
    }

    private var content: some View {
        stateContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .themedBackground()
            .safeAreaBar(edge: .top) { scopePicker }
            .searchable(text: $model.query, prompt: Text("歌曲、艺人、专辑、歌单"))
            .onSubmit(of: .search) { model.submit() }
    }

    private var scopePicker: some View {
        Picker(selection: $model.scope) {
            ForEach(SearchScope.allCases) { scope in
                Text(scope.title).tag(scope)
            }
        } label: {
            Text("搜索范围")
        }
        .pickerStyle(.segmented)
        .controlSize(.large)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var stateContent: some View {
        switch model.phase {
        case .idle:
            VStack(spacing: 0) {
                // 端上模型不可用时完全不显示入口（不是禁用）。
                if NaturalSelectionEntry.isVisible(availability: environment.naturalSelection.availability, searchPhase: model.phase) {
                    NaturalSelectionEntryCard { naturalSelection = NaturalSelectionRequest() }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                }
                MusicStatusView(
                    systemImage: "magnifyingglass",
                    title: String(localized: "搜索音乐"),
                    message: model.scope == .catalog
                        ? String(localized: "在 Apple Music 曲库中搜索歌曲、艺人、专辑和歌单。")
                        : String(localized: "在你的资料库中搜索歌曲、艺人、专辑和歌单。")
                )
                .frame(maxHeight: .infinity)
            }
        case .loading:
            MusicLoadingView(title: String(localized: "正在搜索…"))
        case .empty:
            emptyState
        case .failed(let error):
            MusicStatusView(
                systemImage: "exclamationmark.triangle",
                title: String(localized: "搜索失败"),
                message: error.localizedDescription,
                actionTitle: String(localized: "重试"),
                action: { model.retry() }
            )
        case .results:
            resultsList
        }
    }

    private var emptyState: some View {
        let term = model.activeTerm ?? model.query
        let other: SearchScope = model.scope == .catalog ? .library : .catalog
        return MusicStatusView(
            systemImage: "magnifyingglass",
            title: String(localized: "没有找到“\(term)”"),
            message: model.scope == .catalog
                ? String(localized: "Apple Music 曲库中没有匹配的结果，换个关键词试试。")
                : String(localized: "你的资料库中没有匹配的结果，换个关键词试试。"),
            actionTitle: other == .catalog ? String(localized: "在 Apple Music 曲库中搜索") : String(localized: "在我的资料库中搜索"),
            action: { model.scope = other }
        )
    }

    // MARK: 结果

    private var resultsList: some View {
        let results = model.results
        return List {
            if !results.songs.isEmpty {
                Section {
                    let visible = model.showsAllSongs ? results.songs.count : min(results.songs.count, Self.songPreviewCount)
                    ForEach(0 ..< visible, id: \.self) { index in
                        TrackRow(tracks: results.songs, index: index)
                            .themedListRowBackground()
                    }
                    songsFooter(results)
                } header: {
                    DetailSectionHeader(title: String(localized: "歌曲"))
                }
            }
            if !results.artists.isEmpty {
                Section {
                    shelf(results.artists) { artist in
                        NavigationLink(value: MusicDetailRoute.artist(artist)) {
                            CollectionCard(artwork: artist.artwork, title: artist.name, size: 110, circular: true, kind: String(localized: "艺人"))
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    DetailSectionHeader(title: String(localized: "艺人"))
                }
            }
            if !results.albums.isEmpty {
                Section {
                    shelf(results.albums) { album in
                        NavigationLink(value: MusicDetailRoute.album(album)) {
                            CollectionCard(artwork: album.artwork, title: album.title, subtitle: album.artistName, kind: String(localized: "专辑"))
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    DetailSectionHeader(title: String(localized: "专辑"))
                }
            }
            if !results.playlists.isEmpty {
                Section {
                    shelf(results.playlists) { playlist in
                        NavigationLink(value: MusicDetailRoute.playlist(playlist)) {
                            CollectionCard(artwork: playlist.artwork, title: playlist.name, subtitle: playlist.curatorName, kind: String(localized: "歌单"))
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    DetailSectionHeader(title: String(localized: "歌单"))
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
    }

    /// 歌曲分组末尾：收起时“显示全部歌曲”；展开后（曲库）“加载更多” / 加载中 / 失败重试。
    @ViewBuilder
    private func songsFooter(_ results: SearchResults) -> some View {
        if !model.showsAllSongs {
            if results.songs.count > Self.songPreviewCount || results.songsNextOffset != nil {
                footerButton(String(localized: "显示全部歌曲"), systemImage: "chevron.down") {
                    model.showsAllSongs = true
                }
            }
        } else if model.isLoadingMore {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityLabel(Text("正在加载更多歌曲"))
                .listRowSeparator(.hidden)
                .themedListRowBackground()
        } else if model.loadMoreError != nil {
            footerButton(String(localized: "加载失败，轻点重试"), systemImage: "arrow.clockwise") { model.loadMore() }
        } else if model.canLoadMore {
            footerButton(String(localized: "加载更多歌曲"), systemImage: "ellipsis") { model.loadMore() }
        }
    }

    private func footerButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .themedFont(.callout, weight: .semibold)
                .foregroundStyle(theme.colors.accent)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .listRowSeparator(.hidden)
        .themedListRowBackground()
    }

    /// 横向滚动的一排卡片（艺人 / 专辑 / 歌单）。
    private func shelf<Item: Identifiable, Card: View>(
        _ items: [Item],
        @ViewBuilder card: @escaping (Item) -> Card
    ) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(items) { item in card(item) }
            }
        }
        .scrollIndicators(.hidden)
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 12, trailing: 0))
        .listRowSeparator(.hidden)
        .themedListRowBackground()
    }

    #if DEBUG_PANEL
    /// 截图钩子 `-MMDemoScreen search:<关键词>`：预填关键词并立即搜索（假数据由 `RootView` 打开）。
    private func applyDemoQuery() {
        guard case let .search(term)? = AppDemoScreen.fromLaunchArguments(), !term.isEmpty, model.query.isEmpty else { return }
        model.setRepository(environment.repository)
        model.query = term
        model.submit()
    }

    /// 截图钩子 `-MMDemoScreen naturalSelection[:review]`：打开自然语言选曲面板并预填示例描述；review 时自动生成、停在审核页。
    /// 等 `RootView` 打开假数据与模拟模型并切到搜索标签之后才打开。
    private func applyDemoNaturalSelection() {
        guard case let .naturalSelection(review)? = AppDemoScreen.fromLaunchArguments(),
              router.selectedTab == .search, environment.useMockData, !didApplyDemoNaturalSelection else { return }
        didApplyDemoNaturalSelection = true
        naturalSelection = NaturalSelectionRequest(initialText: AppDemoScreen.naturalSelectionText(review: review), generatesOnAppear: review)
    }
    #endif
}
