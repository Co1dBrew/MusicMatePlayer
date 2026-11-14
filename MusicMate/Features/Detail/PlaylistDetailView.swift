import SwiftUI

/// 歌单详情：头部（封面、名称、编者、简介、播放 / 随机播放）+ 曲目列表。
/// 经 `MusicDetailRoute.playlist` 推入（见 `musicDetailDestinations()`），本身不带 NavigationStack。
struct PlaylistDetailView: View {
    let playlist: PlaylistItem

    @Environment(AppEnvironment.self) private var environment
    @State private var state: DetailLoadState<[TrackItem]> = .loading
    @State private var attempt = 0

    var body: some View {
        List {
            DetailHeader(
                artwork: playlist.artwork,
                title: playlist.name,
                subtitle: playlist.curatorName,
                caption: playlist.shortDescription,
                tracks: state.value ?? []
            )
            .listRowSeparator(.hidden)
            .themedListRowBackground()

            if let tracks = state.value, !tracks.isEmpty {
                ForEach(tracks.indices, id: \.self) { index in
                    TrackRow(tracks: tracks, index: index, detail: .artist)
                        .themedListRowBackground()
                }
            } else {
                DetailStatusRow(state: state, emptyTitle: String(localized: "这个歌单还没有歌曲")) {
                    state = .loading
                    attempt += 1
                }
            }
        }
        .musicListStyle()
        .navigationTitle(Text(playlist.name))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: attempt) { await load() }
    }

    private func load() async {
        if state.value != nil { return }
        do {
            state = .loaded(try await environment.repository.playlistTracks(playlist))
        } catch {
            guard let failure = MusicDataError.reportable(error) else { return }
            state = .failed(failure)
        }
    }
}
