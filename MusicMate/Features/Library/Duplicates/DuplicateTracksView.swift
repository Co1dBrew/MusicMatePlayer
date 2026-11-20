import MusicMateCore
import SwiftUI

/// 重复歌曲页（PRD FR-LIB-04，不是 Pro）：由资料库页左上角"查找重复歌曲"推入，不带 NavigationStack。
///
/// - 打开即读资料库快照（进度可见、可取消；10 分钟内复用缓存），主线程外检测（`DuplicateTracksModel`）；"刷新资料库"与下拉刷新重新读取。
/// - 顶部摘要"找到 N 组可能重复的歌曲（共 M 首）"；分区"同一录音"（ISRC 相同）与"可能重复"（无 ISRC，按标题 + 艺人 + 时长）。
///   每行：标题、艺人 · 专辑（`TrackRowLabel`），行尾时长、播放次数、加入时间（没有的显示"未知"）。
/// - 点一首从它开始播放本组（`TrackRow`，便于对比各个版本）；"选择"进入多选（`TrackSelectionModel` + `TrackSelectionBar`：
///   播放下一首 / 稍后播放 / 加入歌单）。离开本页、换数据仓库时退出选择模式。
/// - 只展示、不删除：页脚提示到"音乐"App 里删除。
struct DuplicateTracksView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.theme) private var theme
    @State private var model: DuplicateTracksModel?
    @State private var selection = TrackSelectionModel()
    /// 最近一次弹出的加入歌单流程（`onDismiss` 据此决定是否退出选择模式）。
    @State private var addToPlaylist: AddToPlaylistModel?
    @State private var isShowingAddToPlaylist = false

    var body: some View {
        MusicAccessGate(requirement: .library) {
            content
                .task {
                    if model == nil {
                        model = DuplicateTracksModel(provider: environment.librarySnapshot)
                    }
                    await model?.load(from: environment.repository)
                }
                .onDisappear { selection.end() }
        }
        .navigationTitle(Text("重复歌曲"))
        .onChange(of: ObjectIdentifier(environment.repository)) {
            selection.end()
            Task { await model?.load(from: environment.repository) }
        }
        .sheet(isPresented: $isShowingAddToPlaylist, onDismiss: {
            // 全部加入成功才退出选择模式；取消或失败时保留选择，可以再试。
            if addToPlaylist?.didFinishSuccessfully == true { selection.end() }
        }) {
            if let addToPlaylist {
                AddToPlaylistSheet(model: addToPlaylist)
            }
        }
    }

    private var displayedItems: [TrackItem] {
        model?.result?.displayedItems ?? []
    }

    private var content: some View {
        Group {
            if let model {
                list(model)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .themedBackground()
        .toolbar { toolbarContent }
        // 竖向栏时竖条里的导航栏按钮：返回 +“选择”，选择模式下返回 +“全选”“完成”（F5，主界面的听歌识曲按钮据此避开）。
        .sideBarToolbarItems(selection.isSelecting ? 3 : 2)
        .safeAreaBar(edge: .bottom) {
            if selection.isSelecting {
                TrackSelectionBar(selection: selection, displayedTracks: displayedItems) { tracks in
                    presentAddToPlaylist(tracks)
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if selection.isSelecting {
            ToolbarItem(placement: .topBarTrailing) {
                Button("全选") { selection.selectAll(displayedItems) }
                    .disabled(selection.containsAll(displayedItems))
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { selection.end() }
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Button("选择") { selection.begin() }
                    .disabled(displayedItems.isEmpty)
            }
        }
    }

    private func list(_ model: DuplicateTracksModel) -> some View {
        List {
            summarySection(model)
            if let result = model.result {
                groupSections(.sameRecording, groups: result.sameRecording)
                groupSections(.possibleDuplicate, groups: result.possibleDuplicates)
            }
            Section {
            } footer: {
                Text(DuplicateTracksText.deletionNote)
            }
        }
        .scrollContentBackground(.hidden)
        .refreshable { await model.refresh(from: environment.repository) }
    }

    private func summarySection(_ model: DuplicateTracksModel) -> some View {
        Section {
            switch model.status {
            case .results:
                if let result = model.result {
                    Text(DuplicateTracksText.summary(result))
                        .themedFont(.headline)
                        .foregroundStyle(theme.colors.textPrimary)
                }
            case .empty:
                ContentUnavailableView {
                    Label("没有发现重复歌曲", systemImage: "checkmark.circle")
                } description: {
                    Text("没有 ISRC 相同、或标题与艺人相同且时长相近的歌曲。")
                }
            case .idle, .loading, .computing, .failed:
                // 读取进度（可取消）、失败（重试）、计算中、尚未读取。
                SmartRuleLibraryStatusView(provider: model.provider) {
                    Task { await model.refresh(from: environment.repository) }
                }
            }
            if let failure = model.refreshFailure {
                Text(failure.errorDescription ?? String(localized: "读取资料库失败。"))
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.danger)
            }
            if let library = model.library {
                SmartRuleLibraryFooterRow(library: library, isLoading: model.provider.isLoading) {
                    Task { await model.refresh(from: environment.repository) }
                }
            }
        }
        .themedListRowBackground()
    }

    /// 每组一个 Section（视觉上分开）；该分区的标题与说明放在第一组的 header。
    private func groupSections(_ kind: DuplicateKind, groups: [DuplicateTracksResult.Group]) -> some View {
        ForEach(Array(groups.enumerated()), id: \.element.id) { offset, group in
            Section {
                ForEach(group.items.indices, id: \.self) { index in
                    row(group.items, index: index)
                }
            } header: {
                if offset == 0 {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(DuplicateTracksText.sectionTitle(kind, groupCount: groups.count))
                            .themedFont(.headline)
                            .foregroundStyle(theme.colors.textPrimary)
                        Text(DuplicateTracksText.sectionNote(kind))
                            .themedFont(.footnote)
                            .foregroundStyle(theme.colors.textSecondary)
                    }
                    .textCase(nil)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                }
            }
            .themedListRowBackground()
        }
    }

    @ViewBuilder
    private func row(_ items: [TrackItem], index: Int) -> some View {
        let track = items[index]
        if selection.isSelecting {
            SelectableTrackRow(track: track, isSelected: selection.isSelected(track), detail: .artistAndAlbum) {
                selection.toggle(track)
            } trailing: {
                DuplicateTrackAttributes(track: track)
            }
            .accessibilityValue(Text(DuplicateTracksText.accessibilityDescription(for: track)))
        } else {
            TrackRow(tracks: items, index: index, detail: .artistAndAlbum) {
                DuplicateTrackAttributes(track: track)
            }
            .accessibilityValue(Text(DuplicateTracksText.accessibilityDescription(for: track)))
        }
    }

    private func presentAddToPlaylist(_ tracks: [TrackItem]) {
        addToPlaylist = AddToPlaylistModel(tracks: tracks.map(\.ref), gateway: environment.playlistGateway)
        isShowingAddToPlaylist = true
    }
}

/// 行尾属性：时长、播放次数、加入时间（VoiceOver 不读，由行的 accessibilityValue 朗读）。
private struct DuplicateTrackAttributes: View {
    let track: TrackItem

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            ForEach(Array(DuplicateTracksText.attributeLines(for: track).enumerated()), id: \.offset) { _, line in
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

/// 资料库页工具栏左上角的"查找重复歌曲"入口（不是 Pro，所有种类都显示）。
struct DuplicateTracksEntryButton: View {
    @Binding var isShowingDuplicates: Bool

    var body: some View {
        Button {
            isShowingDuplicates = true
        } label: {
            Label("查找重复歌曲", systemImage: "square.on.square")
                .labelStyle(.iconOnly)
        }
        .accessibilityLabel(Text("查找重复歌曲"))
    }
}
