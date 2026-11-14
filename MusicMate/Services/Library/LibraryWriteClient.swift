import Foundation
import MusicMateCore

/// 资料库写入错误（`PlaylistWriteGateway` 统一归类）。
///
/// 前四种对应 PRD 12.1 的错误恢复分类：权限、歌单不存在、网络、未知；其余是网关在发请求前的拒绝原因。
nonisolated enum LibraryWriteError: Error, Sendable, Hashable, LocalizedError {
    /// 权限：未授权、授权已撤回，或系统拒绝写入资料库。不重试。
    case notAuthorized
    /// 目标歌单不存在（多半是用户在“音乐”App 里删了）。不重试；网关随即注销该歌单。
    case playlistNotFound
    /// 网络或服务暂时不可用。网关按退避有限次重试。
    case network
    /// 其他错误（只含错误码）。
    case unknown(String)
    /// 不是本 App 创建的歌单：拒绝，不发请求（FR-LIB-03）。
    case notAppCreated
    /// 当前同步分支不支持替换内容（分支 B）。
    case replaceUnavailable
    /// 歌单名称为空。
    case invalidName
    /// 调用方已取消，界面不提示。
    case cancelled

    /// 是否自动重试：只有网络类。
    var isRetryable: Bool { self == .network }

    /// 日志用错误码（不含歌单名、曲目信息）。
    var logCode: String {
        switch self {
        case .notAuthorized: "notAuthorized"
        case .playlistNotFound: "playlistNotFound"
        case .network: "network"
        case let .unknown(code): "unknown(\(code))"
        case .notAppCreated: "notAppCreated"
        case .replaceUnavailable: "replaceUnavailable"
        case .invalidName: "invalidName"
        case .cancelled: "cancelled"
        }
    }

    var errorDescription: String? {
        switch self {
        case .notAuthorized: String(localized: "没有访问资料库的权限。请在“设置”中允许 MusicMate 访问 Apple Music 后重试。")
        case .playlistNotFound: String(localized: "找不到这个歌单，它可能已在“音乐”App 中被删除。")
        case .network: String(localized: "网络连接出现问题，请稍后重试。")
        case .unknown: String(localized: "写入资料库失败，请稍后重试。")
        case .notAppCreated: String(localized: "只能修改由 MusicMate 创建的歌单。")
        case .replaceUnavailable: String(localized: "当前的同步方式只会加入歌曲，不能替换歌单内容。")
        case .invalidName: String(localized: "歌单名称不能为空。")
        case .cancelled: String(localized: "已取消。")
        }
    }

    /// 数据层错误（解析曲目时）→ 写入错误。
    init(_ error: MusicDataError) {
        switch error {
        case .notAuthorized: self = .notAuthorized
        case .network, .unavailable: self = .network
        case .cancelled: self = .cancelled
        case .notFound: self = .unknown("notFound")
        case let .unknown(code): self = .unknown(code)
        }
    }

    /// 兜底归类：客户端应已抛 `LibraryWriteError`（或 `LibraryPartialWriteError`）；其余按取消、网络、未知处理。
    static func classify(_ error: any Error) -> LibraryWriteError {
        if let error = error as? LibraryWriteError { return error }
        if let error = error as? LibraryPartialWriteError { return error.error }
        if let error = error as? MusicDataError { return LibraryWriteError(error) }
        if error is CancellationError { return .cancelled }
        if let error = error as? URLError { return error.code == .cancelled ? .cancelled : .network }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return nsError.code == NSURLErrorCancelled ? .cancelled : .network
        }
        return .unknown("\(nsError.domain)#\(nsError.code)")
    }
}

/// 逐首写入的一批中途失败：前 `writtenCount` 首已写入。网关据此只重试其余的，同步服务只提交已写入的，避免重复追加。
nonisolated struct LibraryPartialWriteError: Error, Sendable, Hashable {
    let writtenCount: Int
    let error: LibraryWriteError
}

/// 已解析、可写入的条目。`itemID` 是写入客户端内部的条目 ID（MusicKit 实现为 Song ID）。
nonisolated struct LibraryWriteItem: Sendable, Hashable {
    let ref: TrackRef
    let itemID: String
}

/// 资料库写入的底层接口：实时实现 `LiveLibraryWriteClient`（MusicKit），`#if DEBUG_PANEL` 下另有 `MockLibraryWriteClient`。
///
/// 只由 `PlaylistWriteGateway` 调用：授权检查、串行、分批、节流、重试与歌单归属都在网关里，这里只管调用与错误归类
/// （尽量抛 `LibraryWriteError`；逐首追加中途失败抛 `LibraryPartialWriteError`）。
@MainActor
protocol LibraryWriteClient: AnyObject {
    /// 解析曲目引用：结果与输入一一对应，解析不到为 nil。
    func resolve(_ refs: [TrackRef]) async throws -> [LibraryWriteItem?]
    /// 新建歌单并写入 `items`（可为空），返回歌单 ID。
    func createPlaylist(name: String, description: String?, items: [LibraryWriteItem]) async throws -> String
    /// 按顺序追加到歌单末尾；中途失败抛 `LibraryPartialWriteError`。
    func add(_ items: [LibraryWriteItem], toPlaylist playlistID: String) async throws
    /// 用 `items` 替换歌单内容（`edit(_:items:)`，只在分支 A 使用）。
    func replaceItems(_ items: [LibraryWriteItem], inPlaylist playlistID: String) async throws
    /// 重新从资料库读歌单条目（不只信写入接口的返回值）；歌单不存在抛 `LibraryWriteError.playlistNotFound`。
    func playlistEntries(id playlistID: String) async throws -> [TrackRef]
}
