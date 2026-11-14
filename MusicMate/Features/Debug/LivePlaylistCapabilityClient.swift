#if DEBUG_PANEL
import Foundation
import MusicKit

/// 能力矩阵探测的实时实现：直接调 `MusicLibrary`（1.1 的同步写入走 PlaylistWriteGateway，这里只给调试面板用）。
/// 记住探测过程中拿到的 MusicKit 对象（歌曲、各歌单最新版本），对外只给 ID。
final class LivePlaylistCapabilityClient: PlaylistCapabilityClient {
    private var songs: [String: Song] = [:]
    private var playlists: [String: Playlist] = [:]

    private nonisolated enum ProbeError: LocalizedError {
        case missingItem(String)

        var errorDescription: String? {
            switch self {
            case let .missingItem(id): "探测过程中找不到条目 \(id)"
            }
        }
    }

    func unavailableReason() -> String? {
        #if targetEnvironment(simulator)
        return "模拟器上没有 Apple Music 资料库，无法探测；请在登录了 Apple Music 的真机上运行。"
        #else
        let status = MusicAuthorization.currentStatus
        guard status == .authorized else {
            return "未授权访问 Apple Music（当前：\(status)），请先授权再运行。"
        }
        return nil
        #endif
    }

    func librarySongs(limit: Int) async throws -> [PlaylistProbeSong] {
        var request = MusicLibraryRequest<Song>()
        request.limit = limit
        let response = try await request.response()
        var result: [PlaylistProbeSong] = []
        for song in response.items {
            songs[song.id.rawValue] = song
            result.append(PlaylistProbeSong(id: song.id.rawValue))
        }
        return result
    }

    func createPlaylist(name: String, description: String, items: [PlaylistProbeSong]) async throws -> PlaylistProbeHandle {
        let resolved = try items.map { try musicKitSong(for: $0) }
        let playlist = try await MusicLibrary.shared.createPlaylist(
            name: name,
            description: description,
            authorDisplayName: nil,
            items: resolved
        )
        playlists[playlist.id.rawValue] = playlist
        return PlaylistProbeHandle(id: playlist.id.rawValue)
    }

    func add(_ song: PlaylistProbeSong, to handle: PlaylistProbeHandle) async throws {
        let item = try musicKitSong(for: song)
        let playlist = try musicKitPlaylist(for: handle)
        playlists[handle.id] = try await MusicLibrary.shared.add(item, to: playlist)
    }

    func edit(_ handle: PlaylistProbeHandle, items: [PlaylistProbeSong]) async throws {
        let resolved = try items.map { try musicKitSong(for: $0) }
        let playlist = try musicKitPlaylist(for: handle)
        playlists[handle.id] = try await MusicLibrary.shared.edit(playlist, items: resolved)
    }

    func edit(_ handle: PlaylistProbeHandle, name: String, description: String) async throws {
        let playlist = try musicKitPlaylist(for: handle)
        playlists[handle.id] = try await MusicLibrary.shared.edit(playlist, name: name, description: description)
    }

    func readBack(_ handle: PlaylistProbeHandle) async throws -> PlaylistProbeContents {
        let playlist = try musicKitPlaylist(for: handle)
        let detailed: Playlist
        do {
            detailed = try await playlist.with([.tracks], preferredSource: .library)
        } catch {
            detailed = try await playlist.with([.tracks])
        }
        let tracks = detailed.tracks.map { Array($0) } ?? []
        return PlaylistProbeContents(
            name: detailed.name,
            description: detailed.standardDescription ?? detailed.shortDescription,
            itemIDs: tracks.map { itemID(for: $0) }
        )
    }

    // MARK: 内部

    private func musicKitSong(for song: PlaylistProbeSong) throws -> Song {
        guard let value = songs[song.id] else { throw ProbeError.missingItem(song.id) }
        return value
    }

    private func musicKitPlaylist(for handle: PlaylistProbeHandle) throws -> Playlist {
        guard let value = playlists[handle.id] else { throw ProbeError.missingItem(handle.id) }
        return value
    }

    /// 歌单条目 → 探测歌曲 ID：ID 对得上就用；对不上（歌单条目可能换了 ID）再按标题 + 艺人找回。
    private func itemID(for track: Track) -> String {
        let id = track.id.rawValue
        if songs[id] != nil { return id }
        if let match = songs.first(where: { $0.value.title == track.title && $0.value.artistName == track.artistName }) {
            return match.key
        }
        return id
    }
}
#endif
