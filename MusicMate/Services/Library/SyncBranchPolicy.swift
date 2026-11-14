import Foundation
import MusicMateCore
import Observation

/// 规则歌单的同步分支（PRD FR-LIB-02，由 M0 能力矩阵二选一）：
/// - A（`.replace`）"同步后与规则一致"：用命中结果替换歌单内容，要求 `edit(_:items:)` 是替换语义；
/// - B（`.append`）"只增不减"：只追加新命中的歌曲；需要与规则一致的歌单时"另存为新歌单"。
///
/// 决定顺序：调试面板覆盖（仅 DEBUG_PANEL）→ 能力探测报告显示 `edit(_:items:)` 是替换语义（仅 DEBUG_PANEL，
/// 报告由调试面板在真机生成）→ 发布默认 `shippingDefault`（B）。
@Observable
final class SyncBranchPolicy {
    nonisolated enum Source: String, Sendable, Hashable {
        case shippingDefault
        case capabilityReport
        case debugOverride
    }

    /// 发布默认：B。Release 没有能力探测报告：M0 在真机确认 `edit(_:items:)` 是替换语义后，改成 `.replace` 即让正式版走分支 A。
    nonisolated static let shippingDefault: PlaylistSyncMode = .append

    private(set) var mode: PlaylistSyncMode = SyncBranchPolicy.shippingDefault
    private(set) var source: Source = .shippingDefault
    /// 是否可以替换歌单内容（分支 A）。
    var allowsReplace: Bool { mode == .replace }

    @ObservationIgnored private let store: JSONFileStore
    @ObservationIgnored private let log: AppLog

    init(store: JSONFileStore, log: AppLog) {
        self.store = store
        self.log = log
        reload()
    }

    /// 重新读取能力报告与调试覆盖（同步服务每次准备时调用；调试面板跑完探测后也可调用）。
    func reload() {
        #if DEBUG_PANEL
        let override = store.load(DebugSyncBranchOverride.self, forKey: .debugSyncBranchOverride)?.mode
        let report = store.load(PlaylistCapabilityReport.self, forKey: .playlistCapabilityReport)
        let resolved = Self.resolve(debugOverride: override, editItemsReplaces: report?.editItemsBehavior == .replaces)
        #else
        let resolved = Self.resolve(debugOverride: nil, editItemsReplaces: false)
        #endif
        guard resolved.mode != mode || resolved.source != source else { return }
        mode = resolved.mode
        source = resolved.source
        log.info(.music, "sync branch: \(resolved.mode.rawValue) (\(resolved.source.rawValue))")
    }

    /// 纯函数：覆盖 → 能力报告 → 发布默认。
    nonisolated static func resolve(
        debugOverride: PlaylistSyncMode?,
        editItemsReplaces: Bool
    ) -> (mode: PlaylistSyncMode, source: Source) {
        if let debugOverride { return (debugOverride, .debugOverride) }
        if editItemsReplaces { return (.replace, .capabilityReport) }
        return (shippingDefault, .shippingDefault)
    }

    #if DEBUG_PANEL
    /// 调试面板覆盖同步分支（nil = 不覆盖）。保存在本地存储里，重启后仍生效。
    var debugOverride: PlaylistSyncMode? {
        get { store.load(DebugSyncBranchOverride.self, forKey: .debugSyncBranchOverride)?.mode }
        set {
            do {
                if let newValue {
                    try store.save(DebugSyncBranchOverride(mode: newValue), forKey: .debugSyncBranchOverride)
                } else {
                    try store.remove(forKey: .debugSyncBranchOverride)
                }
            } catch {
                log.error(.debug, "sync branch override not saved: \(AppLog.code(of: error))")
            }
            reload()
        }
    }
    #endif
}

extension PlaylistSyncMode {
    /// 界面上的同步方式名称（PRD FR-LIB-02 表述）。
    var branchTitle: String {
        switch self {
        case .replace: String(localized: "同步后与规则一致")
        case .append: String(localized: "只增不减")
        }
    }

    /// 同步方式说明（二次确认、规则详情用）。
    var branchExplanation: String {
        switch self {
        case .replace:
            String(localized: "同步时会移除已不符合规则的歌曲，歌单内容与规则命中结果一致。")
        case .append:
            String(localized: "同步只加入新命中的歌曲，不会移除已不符合规则的歌曲。需要与规则完全一致的歌单时，可以“另存为新歌单”。")
        }
    }

    /// 是否提供"另存为新歌单"（分支 B）。
    var offersSaveAsNew: Bool { self == .append }
}

#if DEBUG_PANEL
private nonisolated struct DebugSyncBranchOverride: Codable {
    var mode: PlaylistSyncMode
}

extension StoreKey {
    /// 调试面板对同步分支的覆盖（`SyncBranchPolicy.debugOverride`）。
    nonisolated static let debugSyncBranchOverride = StoreKey(rawValue: "debugSyncBranchOverride")
}
#endif
