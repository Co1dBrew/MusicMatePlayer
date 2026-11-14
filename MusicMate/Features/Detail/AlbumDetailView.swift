import SwiftUI

/// 专辑详情：头部（封面、标题、艺人、年份与曲目数、播放 / 随机播放）+ 曲目列表。
/// 经 `MusicDetailRoute.album` 推入（见 `musicDetailDestinations()`），本身不带 NavigationStack。
struct AlbumDetailView: View {
    let album: AlbumItem

    @Environment(AppEnvironment.self) private var environment
    @State private var state: DetailLoadState<[TrackItem]> = .loading
    @State private var attempt = 0

    var body: some View {
        List {
            DetailHeader(
                artwork: album.artwork,
                title: album.title,
                subtitle: album.artistName,
                caption: caption,
                tracks: state.value ?? []
            )
            .listRowSeparator(.hidden)
            .themedListRowBackground()

            if let tracks = state.value, !tracks.isEmpty {
                ForEach(tracks.indices, id: \.self) { index in
                    TrackRow(tracks: tracks, index: index, leading: .number(index + 1), detail: .artist)
                        .themedListRowBackground()
                }
            } else {
                DetailStatusRow(state: state, emptyTitle: String(localized: "这张专辑暂时没有可显示的歌曲")) {
                    state = .loading
                    attempt += 1
                }
            }
        }
        .musicListStyle()
        .navigationTitle(Text(album.title))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: attempt) { await load() }
    }

    private var caption: String {
        var parts: [String] = []
        if let year = album.releaseDate?.formatted(.dateTime.year()) { parts.append(year) }
        if album.trackCount > 0 { parts.append(String(localized: "\(album.trackCount) 首歌曲")) }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        if state.value != nil { return }
        do {
            state = .loaded(try await environment.repository.albumTracks(album))
        } catch {
            guard let failure = MusicDataError.reportable(error) else { return }
            state = .failed(failure)
        }
    }
}
