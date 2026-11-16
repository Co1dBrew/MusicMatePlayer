import SwiftUI

/// 艺人详情：头部（圆形头像、名称、流派、播放 / 随机播放热门歌曲）+ 热门歌曲 + 专辑网格（点开专辑详情）。
/// 经 `MusicDetailRoute.artist` 推入（见 `musicDetailDestinations()`），本身不带 NavigationStack。
struct ArtistDetailView: View {
    let artist: ArtistItem

    @Environment(AppEnvironment.self) private var environment
    @State private var state: DetailLoadState<ArtistDetail> = .loading
    @State private var attempt = 0
    /// 点开的专辑（`MusicDetailButton` 写入，`.musicDetailDestination` 推入）。
    @State private var openedAlbum: MusicDetailRoute?

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 16, alignment: .top)]

    var body: some View {
        List {
            DetailHeader(
                artwork: artist.artwork,
                title: artist.name,
                caption: artist.genreNames.prefix(3).joined(separator: " · "),
                circular: true,
                tracks: state.value?.topSongs ?? []
            )
            .listRowSeparator(.hidden)
            .themedListRowBackground()

            if let detail = state.value, !(detail.topSongs.isEmpty && detail.albums.isEmpty) {
                if !detail.topSongs.isEmpty {
                    Section {
                        ForEach(detail.topSongs.indices, id: \.self) { index in
                            TrackRow(tracks: detail.topSongs, index: index, detail: .album)
                                .themedListRowBackground()
                        }
                    } header: {
                        DetailSectionHeader(title: String(localized: "热门歌曲"))
                    }
                }
                if !detail.albums.isEmpty {
                    Section {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                            ForEach(detail.albums) { album in
                                MusicDetailButton(route: .album(album), selection: $openedAlbum) {
                                    CollectionCard(
                                        artwork: album.artwork,
                                        title: album.title,
                                        subtitle: album.releaseDate?.formatted(.dateTime.year()),
                                        size: 150,
                                        kind: String(localized: "专辑")
                                    )
                                }
                            }
                        }
                        .padding(.vertical, 8)
                        .listRowSeparator(.hidden)
                        .themedListRowBackground()
                    } header: {
                        DetailSectionHeader(title: String(localized: "专辑"))
                    }
                }
            } else {
                DetailStatusRow(state: state, emptyTitle: String(localized: "暂时没有这位艺人的歌曲和专辑")) {
                    state = .loading
                    attempt += 1
                }
            }
        }
        .musicListStyle()
        // 专辑网格整个在 List 的一行里：行里放多个 NavigationLink 时点一张会把每张都推入（返回时一页页倒退），
        // 所以卡片用 MusicDetailButton、在这里推入（见 MusicDetailRoute）。
        .musicDetailDestination($openedAlbum)
        .navigationTitle(Text(artist.name))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: attempt) { await load() }
    }

    private func load() async {
        if state.value != nil { return }
        do {
            state = .loaded(try await environment.repository.artistDetail(artist))
        } catch {
            guard let failure = MusicDataError.reportable(error) else { return }
            state = .failed(failure)
        }
    }
}
