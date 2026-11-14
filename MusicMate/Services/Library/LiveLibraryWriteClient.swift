import Foundation
import MusicKit
import MusicMateCore

/// `LibraryWriteClient` 的 MusicKit 实现（`MusicLibrary.shared`，SDK 见 sdk-api-notes 2.5）。只由 `PlaylistWriteGateway` 调用。
///
/// - 曲目经 `MusicKitRepository.resolveSongs(_:)` 解析（libraryId → catalogId → isrc）；
/// - 歌单优先用本次运行中写入接口返回的 `Playlist`（刚建好的歌单按 ID 可能还查不到，待真机确认），否则按 ID 用
///   `MusicLibraryRequest<Playlist>` 查，查不到 → `.playlistNotFound`；
/// - `add(_:to:)` 一次只能加一首：逐首追加，中途失败抛 `LibraryPartialWriteError`；
/// - 错误经 `classify(_:)` 归类（日志由网关记，只记错误码）。
final class LiveLibraryWriteClient: LibraryWriteClient {
    private let resolver: MusicKitRepository
    /// 最近一次解析得到的条目 ID → Song。网关串行执行，解析后紧接着写入同一批，所以每次解析时整体替换。
    private var songs: [String: Song] = [:]
    /// 本次运行中写入接口返回的歌单对象（最多 20 个，满了清空）。
    private var playlists: [String: Playlist] = [:]

    init(resolver: MusicKitRepository) {
        self.resolver = resolver
    }

    func resolve(_ refs: [TrackRef]) async throws -> [LibraryWriteItem?] {
        let found: [Song?]
        do {
            found = try await resolver.resolveSongs(refs)
        } catch {
            throw Self.classify(error)
        }
        songs.removeAll(keepingCapacity: true)
        var items: [LibraryWriteItem?] = []
        items.reserveCapacity(refs.count)
        for (ref, song) in zip(refs, found) {
            guard let song else {
                items.append(nil)
                continue
            }
            songs[song.id.rawValue] = song
            items.append(LibraryWriteItem(ref: ref, itemID: song.id.rawValue))
        }
        return items
    }

    func createPlaylist(name: String, description: String?, items: [LibraryWriteItem]) async throws -> String {
        let resolved = try musicKitSongs(for: items)
        do {
            let playlist = try await MusicLibrary.shared.createPlaylist(
                name: name,
                description: description,
                authorDisplayName: nil,
                items: resolved
            )
            remember(playlist, id: playlist.id.rawValue)
            return playlist.id.rawValue
        } catch {
            throw Self.classify(error)
        }
    }

    func add(_ items: [LibraryWriteItem], toPlaylist playlistID: String) async throws {
        let resolved = try musicKitSongs(for: items)
        var playlist = try await libraryPlaylist(id: playlistID)
        for (index, song) in resolved.enumerated() {
            do {
                playlist = try await MusicLibrary.shared.add(song, to: playlist)
            } catch {
                throw LibraryPartialWriteError(writtenCount: index, error: Self.classify(error))
            }
        }
        remember(playlist, id: playlistID)
    }

    func replaceItems(_ items: [LibraryWriteItem], inPlaylist playlistID: String) async throws {
        let resolved = try musicKitSongs(for: items)
        let playlist = try await libraryPlaylist(id: playlistID)
        do {
            remember(try await MusicLibrary.shared.edit(playlist, items: resolved), id: playlistID)
        } catch {
            throw Self.classify(error)
        }
    }

    func playlistEntries(id playlistID: String) async throws -> [TrackRef] {
        let playlist = try await libraryPlaylist(id: playlistID, preferCached: false)
        do {
            let detailed = try await playlist.with([.tracks], preferredSource: .library)
            let tracks = detailed.tracks.map { Array($0) } ?? []
            return tracks.compactMap { TrackRef(libraryId: $0.id.rawValue) }
        } catch {
            throw Self.classify(error)
        }
    }

    /// MusicKit / 系统错误 → `LibraryWriteError`。
    nonisolated static func classify(_ error: any Error) -> LibraryWriteError {
        if let error = error as? LibraryWriteError { return error }
        if let error = error as? LibraryPartialWriteError { return error.error }
        if let error = error as? MusicLibrary.Error {
            if error == .permissionDenied { return .notAuthorized }
            if error == .playlistNotInLibrary { return .playlistNotFound }
            return .unknown("library.\(error.rawValue)")
        }
        return LibraryWriteError(MusicKitRepository.mapError(error))
    }

    // MARK: 内部

    private func musicKitSongs(for items: [LibraryWriteItem]) throws -> [Song] {
        try items.map { item in
            guard let song = songs[item.itemID] else { throw LibraryWriteError.unknown("unresolvedItem") }
            return song
        }
    }

    private func libraryPlaylist(id: String, preferCached: Bool = true) async throws -> Playlist {
        if preferCached, let cached = playlists[id] { return cached }
        let found: Playlist?
        do {
            var request = MusicLibraryRequest<Playlist>()
            request.filter(matching: \.id, equalTo: MusicItemID(id))
            request.limit = 1
            found = try await request.response().items.first
        } catch {
            throw Self.classify(error)
        }
        guard let found else { throw LibraryWriteError.playlistNotFound }
        return found
    }

    private func remember(_ playlist: Playlist, id: String) {
        if playlists.count >= 20 { playlists.removeAll() }
        playlists[id] = playlist
    }
}
