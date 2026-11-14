import Foundation
import MusicMateCore

/// 本 App 创建的歌单（FR-LIB-03 写入边界的依据）。只存本机。
nonisolated struct AppCreatedPlaylist: Codable, Hashable, Sendable, Identifiable {
    /// 资料库歌单 ID。
    var id: String
    /// 创建时的名称（之后在“音乐”App 里改名不会同步回来）。
    var name: String
    var createdAt: Date
    /// 由哪条规则创建；手动批量加歌新建的为 nil。
    var sourceRuleID: UUID?
}

extension StoreKey {
    /// 本 App 创建的歌单登记（`AppCreatedPlaylistStore`）。
    nonisolated static let appCreatedPlaylists = StoreKey(rawValue: "appCreatedPlaylists")
}

/// 本 App 创建的歌单登记（经 JSONFileStore，键 `StoreKey.appCreatedPlaylists`）。
/// `PlaylistWriteGateway` 新建成功即登记，只对登记过的歌单追加、替换；歌单已不存在时注销。
///
/// 文件损坏时（JSONFileStore 已隔离）视为空；文件在但读不了（如设备尚未解锁）时拒绝覆盖，查询一律当作没有登记。
final class AppCreatedPlaylistStore {
    nonisolated enum StoreError: Error, Hashable, Sendable {
        /// 文件存在但读不了：不覆盖，避免丢掉已有登记。
        case unreadable
    }

    private nonisolated struct Contents: Codable {
        var schemaVersion: Int
        var playlists: [AppCreatedPlaylist]
    }

    private static let schemaVersion = 1
    private let fileStore: JSONFileStore

    init(fileStore: JSONFileStore) {
        self.fileStore = fileStore
    }

    /// 全部登记，最近创建的在前；读不了时为空。
    func all() -> [AppCreatedPlaylist] {
        ((try? load()) ?? []).sorted { $0.createdAt > $1.createdAt }
    }

    func playlist(id: String) -> AppCreatedPlaylist? {
        (try? load())?.first { $0.id == id }
    }

    func contains(_ id: String) -> Bool {
        playlist(id: id) != nil
    }

    /// 登记（同 ID 的旧登记被替换）。
    func register(_ playlist: AppCreatedPlaylist) throws {
        var list = try load()
        list.removeAll { $0.id == playlist.id }
        list.append(playlist)
        try save(list)
    }

    /// 注销，返回是否确有删除。
    @discardableResult
    func remove(id: String) throws -> Bool {
        var list = try load()
        guard list.contains(where: { $0.id == id }) else { return false }
        list.removeAll { $0.id == id }
        try save(list)
        return true
    }

    private func load() throws -> [AppCreatedPlaylist] {
        if let contents = fileStore.load(Contents.self, forKey: .appCreatedPlaylists) {
            return contents.playlists
        }
        if fileStore.exists(forKey: .appCreatedPlaylists) { throw StoreError.unreadable }
        return []
    }

    private func save(_ list: [AppCreatedPlaylist]) throws {
        try fileStore.save(Contents(schemaVersion: Self.schemaVersion, playlists: list), forKey: .appCreatedPlaylists)
    }
}
