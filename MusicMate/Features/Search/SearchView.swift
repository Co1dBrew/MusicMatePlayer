import SwiftUI

/// “搜索”标签的根视图（外层 NavigationStack 由 `MainTabView` 提供）。
/// 范围：Apple Music 曲库 / 我的资料库；输入防抖 300 ms（`SearchModel`）；结果按歌曲 / 艺人 / 专辑 / 歌单分组，
/// 艺人、专辑、歌单经 `MusicDetailRoute` 推入详情页（本视图注册 `.musicDetailDestinations()`）。
struct SearchView: View {
    /// 歌曲分组收起时显示的条数。
    static let songPreviewCount = 5
    /// “最近搜索”最多显示的个数。
    static let recentQueryLimit = 10

    @Environment(AppEnvironment.self) private var environment
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme
    @State private var model = SearchModel()
    @State private var isConfirmingClearRecents = false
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
            prepareModel()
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

    private func prepareModel() {
        model.setRepository(environment.repository)
        model.setHistory(environment.searchHistory)
    }

    private func consumePendingSearch() {
        guard router.pendingSearchQuery != nil else { return }
        prepareModel()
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
                let recents = recentQueries
                if recents.isEmpty {
                    MusicStatusView(
                        systemImage: "magnifyingglass",
                        title: String(localized: "搜索音乐"),
                        message: model.scope == .catalog
                            ? String(localized: "在 Apple Music 曲库中搜索歌曲、艺人、专辑和歌单。")
                            : String(localized: "在你的资料库中搜索歌曲、艺人、专辑和歌单。")
                    )
                    .frame(maxHeight: .infinity)
                } else {
                    recentSearches(recents)
                }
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

    // MARK: 最近搜索

    /// 搜索框为空且“记录搜索与识曲记录”开启时的最近搜索词（新的在前）；开关关闭时为空（已有记录保留，只是不显示）。
    private var recentQueries: [String] {
        guard SearchModel.normalizedTerm(model.query) == nil, environment.personalization.recommendationSignalsEnabled else { return [] }
        return environment.searchHistory.recentQueries(limit: Self.recentQueryLimit)
    }

    private func recentSearches(_ queries: [String]) -> some View {
        List {
            Section {
                ForEach(queries, id: \.self) { term in
                    Button { model.searchRecent(term) } label: {
                        Label(term, systemImage: "clock.arrow.circlepath")
                            .themedFont(.body)
                            .foregroundStyle(theme.colors.textPrimary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text(term))
                    .accessibilityHint(Text("填入并搜索"))
                    .themedListRowBackground()
                }
            } header: {
                HStack {
                    DetailSectionHeader(title: String(localized: "最近搜索"))
                    Spacer(minLength: 8)
                    Button { isConfirmingClearRecents = true } label: {
                        Text("清除")
                            .themedFont(.callout, weight: .semibold)
                            .foregroundStyle(theme.colors.accent)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("清除最近搜索"))
                    .confirmationDialog(Text("清除全部搜索记录？"), isPresented: $isConfirmingClearRecents, titleVisibility: .visible) {
                        Button("清除全部搜索记录", role: .destructive) { clearRecents() }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("将删除这台设备上的全部搜索记录，无法恢复。")
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
    }

    private func clearRecents() {
        do {
            try environment.searchHistory.clearAll()
        } catch {
            router.showNotice(String(localized: "清除搜索记录失败，请稍后再试"), systemImage: "exclamationmark.triangle")
        }
    }

    // MARK: 结果

    private var resultsList: some View {
        let results = model.results
        return List {
            if !results.songs.isEmpty {
                Section {
                    let visible = model.showsAllSongs ? results.songs.count : min(results.songs.count, Self.songPreviewCount)
                    ForEach(0 ..< visible, id: \.self) { index in
                        TrackRow(tracks: results.songs, index: index, onPlay: { model.didPlay(results.songs[index]) })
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
                        .buttonStyle(SearchResultLinkStyle { model.didOpen(.artist(artist)) })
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
                        .buttonStyle(SearchResultLinkStyle { model.didOpen(.album(album)) })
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
                        .buttonStyle(SearchResultLinkStyle { model.didOpen(.playlist(playlist)) })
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
        prepareModel()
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

/// 搜索结果里专辑 / 艺人 / 歌单卡片的链接样式：外观同 `.plain`，触发（点按、VoiceOver、键盘）时先调用 `onTrigger`
/// （记“从搜索结果打开”），再照常推入详情页。
private struct SearchResultLinkStyle: PrimitiveButtonStyle {
    let onTrigger: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        Button {
            onTrigger()
            configuration.trigger()
        } label: {
            configuration.label
        }
        .buttonStyle(.plain)
    }
}
