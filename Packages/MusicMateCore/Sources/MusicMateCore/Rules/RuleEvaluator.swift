import Foundation

/// 智能歌单规则求值（PRD FR-LIB-02）：条件按 AND 组合，三值逻辑。
///
/// 纯函数、无状态，可在任意线程调用（App 应放到主线程外）。单次线性扫描：耗时与歌曲数 × 条件数成正比；
/// 条件文本与相对日期只预处理一次，歌曲文本只在用到时规范化，每首歌每个字段最多一次。
public enum RuleEvaluator {
    /// 用 `rule` 的条件对资料库歌曲求值，见 ``evaluate(predicates:tracks:now:context:)``。
    public static func evaluate(
        _ rule: SmartRule,
        tracks: some Sequence<RuleTrack>,
        now: Date,
        context: RuleEvaluationContext = .empty
    ) -> RuleEvaluation {
        evaluate(predicates: rule.predicates, tracks: tracks, now: now, context: context)
    }

    /// 对资料库歌曲求值：任一条件不匹配 → 不匹配；否则任一条件未知 → 未知；否则匹配。没有条件时全部匹配。
    ///
    /// 没有 `libraryId` 的条目（曲库内容）不参与求值，只计入 ``RuleEvaluation/skippedNonLibraryCount``。
    /// "收听时天气"条件用 `context` 里的收听次数；默认 ``RuleEvaluationContext/empty``（没有收听记录，这类条件都不匹配）。
    public static func evaluate(
        predicates: [RulePredicate],
        tracks: some Sequence<RuleTrack>,
        now: Date,
        context: RuleEvaluationContext = .empty
    ) -> RuleEvaluation {
        let compiled = predicates.map { CompiledRulePredicate($0, now: now) }
        var matched: [RuleTrack] = []
        var unknown: [RuleEvaluation.UnknownTrack] = []
        var notMatchedCount = 0
        var skippedNonLibraryCount = 0
        var unknownCountsByPredicate = Array(repeating: 0, count: predicates.count)

        nextTrack: for track in tracks {
            guard track.isLibraryItem else {
                skippedNonLibraryCount += 1
                continue
            }
            var text = RuleTrackText(track)
            var unknownIndices: [Int] = []
            for (index, predicate) in compiled.enumerated() {
                switch predicate.outcome(for: track, text: &text, context: context) {
                case .match:
                    break
                case .noMatch:
                    notMatchedCount += 1
                    continue nextTrack
                case .unknown:
                    unknownIndices.append(index)
                }
            }
            if unknownIndices.isEmpty {
                matched.append(track)
            } else {
                for index in unknownIndices {
                    unknownCountsByPredicate[index] += 1
                }
                unknown.append(RuleEvaluation.UnknownTrack(track: track, unknownPredicateIndices: unknownIndices))
            }
        }

        return RuleEvaluation(
            matched: matched,
            unknown: unknown,
            notMatchedCount: notMatchedCount,
            skippedNonLibraryCount: skippedNonLibraryCount,
            unknownCountsByPredicate: unknownCountsByPredicate,
            warnings: RuleWarning.warnings(for: predicates),
            evaluatedAt: now
        )
    }
}

/// 一次求值的结果。``matched`` 与 ``unknown`` 保持输入顺序。
public struct RuleEvaluation: Sendable, Hashable {
    /// 无法判定的歌曲，以及导致未知的条件。
    public struct UnknownTrack: Sendable, Hashable {
        public let track: RuleTrack
        /// 判为未知的条件在条件列表中的下标，升序、非空。
        public let unknownPredicateIndices: [Int]
    }

    /// 命中的歌曲。
    public let matched: [RuleTrack]
    /// 无法判定的歌曲（没有条件不匹配，但至少一个条件未知）：单独列出，不当作命中或不命中。
    public let unknown: [UnknownTrack]
    /// 不命中的歌曲数。
    public let notMatchedCount: Int
    /// 因不是资料库条目而跳过的条目数（不计入 ``totalCount``）。
    public let skippedNonLibraryCount: Int
    /// 下标与条件列表对应：该条件在"未知"歌曲里判为未知的次数，如"12 首歌缺少播放次数"。
    public let unknownCountsByPredicate: [Int]
    /// 规则警告，同 ``RuleWarning/warnings(for:)``。
    public let warnings: [RuleWarning]
    /// 求值时刻（相对天数以此为准）；App 可写回 ``SmartRule/lastEvaluatedAt``。
    public let evaluatedAt: Date

    /// 命中数。
    public var matchedCount: Int { matched.count }
    /// 未知数。
    public var unknownCount: Int { unknown.count }
    /// 参与求值的资料库歌曲数 = 命中 + 未知 + 不命中。
    public var totalCount: Int { matched.count + unknown.count + notMatchedCount }
    /// 命中歌曲的引用，供 ``SyncPlanner`` 使用。
    public var matchedRefs: [TrackRef] { matched.map(\.ref) }

    /// 前 `limit` 首命中歌曲（按输入顺序），用于条件页预览。
    public func sample(limit: Int) -> [RuleTrack] {
        Array(matched.prefix(max(0, limit)))
    }
}

/// 规则提示与降级警告（PRD FR-LIB-02"无法获取的属性给出降级行为和规则警告"、15 R2）。文案由 App 本地化。
public enum RuleWarning: Sendable, Hashable {
    /// 规则没有条件：会命中资料库全部歌曲。
    case noPredicates
    /// 第 `index` 个条件无效（文本为空、天数 < 1、次数阈值 < 0、收听时天气的次数 < 1），对所有歌曲都是未知。
    case invalidPredicate(index: Int)
    /// 第 `index` 个条件当前版本无法识别（来自更新版本的 App），对所有歌曲都是未知。
    case unsupportedPredicate(index: Int)
    /// 这些条件用到上次播放时间：系统给出的值可能只反映本设备；缺失的歌曲列入"未知"。
    case lastPlayedMayReflectThisDeviceOnly(predicateIndices: [Int])
    /// 这些条件用到播放次数：部分歌曲可能没有该数据，列入"未知"而不是当作 0。
    case playCountMayBeMissing(predicateIndices: [Int])

    /// 是否应阻止保存与同步（需先修改规则）；降级警告只需展示。
    public var isBlocking: Bool {
        switch self {
        case .noPredicates, .invalidPredicate, .unsupportedPredicate: true
        case .lastPlayedMayReflectThisDeviceOnly, .playCountMayBeMissing: false
        }
    }

    /// 条件列表的警告：先是阻断项（按条件顺序），再是降级警告。
    public static func warnings(for predicates: [RulePredicate]) -> [RuleWarning] {
        guard !predicates.isEmpty else { return [.noPredicates] }
        var warnings: [RuleWarning] = []
        var lastPlayedIndices: [Int] = []
        var playCountIndices: [Int] = []
        for (index, predicate) in predicates.enumerated() {
            switch predicate.field {
            case .unsupported:
                warnings.append(.unsupportedPredicate(index: index))
                continue
            case .lastPlayed:
                lastPlayedIndices.append(index)
            case .playCount:
                playCountIndices.append(index)
            case .genre, .artist, .addedDate, .listeningWeather:
                break
            }
            if !predicate.isValid {
                warnings.append(.invalidPredicate(index: index))
            }
        }
        if !lastPlayedIndices.isEmpty {
            warnings.append(.lastPlayedMayReflectThisDeviceOnly(predicateIndices: lastPlayedIndices))
        }
        if !playCountIndices.isEmpty {
            warnings.append(.playCountMayBeMissing(predicateIndices: playCountIndices))
        }
        return warnings
    }
}
