import MusicMateCore
import SwiftUI

/// “加入歌单”面板：选歌单（本 App 创建、不绑定规则）或新建 → 确认 → 写入进度 → 结果（已加入 / 跳过 / 失败重试、去设置）。
/// 写入中不能关闭。流程在 `AddToPlaylistModel`。
struct AddToPlaylistSheet: View {
    @Bindable var model: AddToPlaylistModel
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                stageContent
            }
            .scrollContentBackground(.hidden)
            .themedBackground()
            .navigationTitle(Text("加入歌单"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.result == nil ? "取消" : "完成") { dismiss() }
                        .disabled(model.isWriting)
                }
            }
            .alert(Text("加入歌单？"), isPresented: $model.isAwaitingConfirmation) {
                Button("加入") { Task { await model.confirm() } }
                Button("取消", role: .cancel) {}
            } message: {
                Text(model.pendingDestination.map { AddToPlaylistText.confirmationMessage($0, count: model.tracks.count) } ?? "")
            }
        }
        .interactiveDismissDisabled(model.isWriting)
    }

    @ViewBuilder
    private var stageContent: some View {
        switch model.stage {
        case .choosing:
            choosing
        case let .writing(destination):
            writing(destination)
        case let .finished(result):
            finished(result)
        }
    }

    // MARK: 选目标

    @ViewBuilder
    private var choosing: some View {
        Section {
            Text(AddToPlaylistText.selectionSummary(count: model.tracks.count))
                .themedFont(.body)
                .foregroundStyle(theme.colors.textPrimary)
        }
        .themedListRowBackground()
        Section {
            TextField(text: $model.newPlaylistName, prompt: Text("歌单名称")) {
                Text("歌单名称")
            }
            .themedFont(.body)
            .submitLabel(.done)
            .onSubmit { model.chooseNewPlaylist() }
            Button {
                model.chooseNewPlaylist()
            } label: {
                Label("新建歌单并加入", systemImage: "plus").frame(maxWidth: .infinity)
            }
            .buttonStyle(.themedPrimary)
            .disabled(!model.canCreatePlaylist)
        } header: {
            Text("新建歌单")
        } footer: {
            if model.newNameIssue == .tooLong {
                Text(AddToPlaylistModel.NameIssue.tooLong.message)
                    .foregroundStyle(theme.colors.danger)
            } else {
                Text("名称最多 \(AddToPlaylistModel.maxNameLength) 个字。")
            }
        }
        .themedListRowBackground()
        Section {
            if model.playlists.isEmpty {
                Text("还没有由 MusicMate 创建的歌单。")
                    .themedFont(.body)
                    .foregroundStyle(theme.colors.textSecondary)
            } else {
                ForEach(model.playlists) { playlist in
                    Button {
                        model.choose(playlist)
                    } label: {
                        playlistRow(playlist)
                    }
                    .disabled(!model.canSubmit)
                    .accessibilityHint(Text("加入这个歌单"))
                }
            }
        } header: {
            Text("加入已有歌单")
        } footer: {
            Text("只能加入由 MusicMate 创建的歌单。智能歌单同步的歌单不在此列：下次同步可能覆盖手动加入的歌曲。")
        }
        .themedListRowBackground()
    }

    private func playlistRow(_ playlist: AppCreatedPlaylist) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "music.note.list")
                .themedFont(.title3)
                .foregroundStyle(theme.colors.accent)
                .frame(minWidth: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name)
                    .themedFont(.body, weight: .medium)
                    .foregroundStyle(theme.colors.textPrimary)
                    .lineLimit(1)
                Text(AddToPlaylistText.createdLine(playlist.createdAt))
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    // MARK: 写入中

    private func writing(_ destination: AddToPlaylistModel.Destination) -> some View {
        Section {
            ProgressView(value: Double(model.writtenCount), total: Double(max(model.tracks.count, 1))) {
                Text("正在写入资料库，请保持 App 打开…").themedFont(.body)
            } currentValueLabel: {
                Text("已写入 \(model.writtenCount) / \(model.tracks.count) 首").themedFont(.footnote)
            }
        } header: {
            Text(AddToPlaylistText.destinationTitle(destination))
        }
        .themedListRowBackground()
    }

    // MARK: 结果

    @ViewBuilder
    private func finished(_ result: AddToPlaylistResult) -> some View {
        Section {
            ForEach(AddToPlaylistText.summaryLines(result), id: \.self) { line in
                Text(line)
                    .themedFont(.body)
                    .foregroundStyle(theme.colors.textPrimary)
            }
            if let failure = result.failure {
                Text(failure.errorDescription ?? "")
                    .themedFont(.body)
                    .foregroundStyle(theme.colors.danger)
            }
        } header: {
            Text(AddToPlaylistText.resultTitle(result))
        }
        .themedListRowBackground()
        if result.canRetry || result.offersSettings {
            Section {
                if result.canRetry {
                    Button {
                        Task { await model.retry() }
                    } label: {
                        Label("重试", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .buttonStyle(.borderless)
                }
                if result.offersSettings {
                    Button {
                        openURL.openAppSettings()
                    } label: {
                        Label("去设置", systemImage: "gear")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .buttonStyle(.borderless)
                }
            } footer: {
                if result.canRetry {
                    Text(AddToPlaylistText.retryFootnote(result))
                }
            }
            .themedListRowBackground()
        }
    }
}
