import Foundation
import MusicMateCore
import Observation

// MARK: - 条件（编辑器状态）

/// 编辑器里的一个条件；`predicate(calendar:)` 转成 Core 的 `RulePredicate`（规则内按 AND 组合）。
nonisolated struct SmartRuleCondition: Identifiable, Hashable, Sendable {
    nonisolated enum Field: String, CaseIterable, Identifiable, Sendable {
        case genre, artist, addedDate, lastPlayed, playCount
        /// 来自更新版本、当前无法识别的条件：原样保留，只能删除。
        case unsupported

        var id: Self { self }
        /// 可以新增的字段。
        static let editable: [Field] = [.genre, .artist, .addedDate, .lastPlayed, .playCount]
    }

    nonisolated enum DateOperator: String, CaseIterable, Identifiable, Sendable {
        case withinLastDays, notWithinLastDays, before, after
        var id: Self { self }
        var usesDays: Bool { self == .withinLastDays || self == .notWithinLastDays }
    }

    nonisolated enum PlayedOperator: String, CaseIterable, Identifiable, Sendable {
        case withinLastDays, notWithinLastDays
        var id: Self { self }
    }

    let id: UUID
    var field: Field
    var textOperator: RuleTextOperator = .equals
    var text = ""
    var dateOperator: DateOperator = .withinLastDays
    var playedOperator: PlayedOperator = .notWithinLastDays
    var days = 30
    /// "早于 / 晚于某日"选中的那一天。
    var day: Date
    var comparison: RuleComparison = .greaterThan
    var threshold = 5
    /// 无法识别的条件原样保留（写回时不丢）。
    var preserved: RulePredicate?

    init(field: Field, day: Date, id: UUID = UUID()) {
        self.id = id
        self.field = field
        self.day = day
    }

    init(_ predicate: RulePredicate, calendar: Calendar, id: UUID = UUID()) {
        self.init(field: .unsupported, day: calendar.startOfDay(for: .now), id: id)
        switch predicate {
        case let .genre(op, text):
            field = .genre; textOperator = op; self.text = text
        case let .artist(op, text):
            field = .artist; textOperator = op; self.text = text
        case let .addedWithinLastDays(days):
            field = .addedDate; dateOperator = .withinLastDays; self.days = days
        case let .addedNotWithinLastDays(days):
            field = .addedDate; dateOperator = .notWithinLastDays; self.days = days
        case let .addedBefore(date):
            field = .addedDate; dateOperator = .before; day = calendar.startOfDay(for: date)
        case let .addedAfter(date):
            field = .addedDate; dateOperator = .after; day = Self.previousDay(date, calendar: calendar)
        case let .playedWithinLastDays(days):
            field = .lastPlayed; playedOperator = .withinLastDays; self.days = days
        case let .notPlayedWithinLastDays(days):
            field = .lastPlayed; playedOperator = .notWithinLastDays; self.days = days
        case let .playCount(comparison, threshold):
            field = .playCount; self.comparison = comparison; self.threshold = threshold
        case .unsupported:
            field = .unsupported; preserved = predicate
        }
    }

    /// 转成 Core 条件。"早于某日"传该日 0 点、"晚于某日"传次日 0 点（本地时区，`calendar` 决定）。
    func predicate(calendar: Calendar) -> RulePredicate {
        switch field {
        case .genre: .genre(textOperator, text)
        case .artist: .artist(textOperator, text)
        case .addedDate:
            switch dateOperator {
            case .withinLastDays: .addedWithinLastDays(days)
            case .notWithinLastDays: .addedNotWithinLastDays(days)
            case .before: .addedBefore(calendar.startOfDay(for: day))
            case .after: .addedAfter(Self.nextDay(day, calendar: calendar))
            }
        case .lastPlayed:
            playedOperator == .withinLastDays ? .playedWithinLastDays(days) : .notPlayedWithinLastDays(days)
        case .playCount: .playCount(comparison, threshold)
        // 只由无法识别的条件产生；万一缺失，给一个无效条件让保存被拦下。
        case .unsupported: preserved ?? .genre(.equals, "")
        }
    }

    static func nextDay(_ date: Date, calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
    }

    static func previousDay(_ date: Date, calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: -1, to: start) ?? start.addingTimeInterval(-86_400)
    }
}

// MARK: - 文案（纯函数）

/// "未知"歌曲的一行：哪首歌、哪些条件无法判定。
nonisolated struct SmartRuleUnknownEntry: Identifiable, Sendable {
    let track: RuleTrack
    let item: TrackItem?
    let reasons: [String]
    var id: TrackRef { track.ref }
    var reasonText: String { reasons.joined(separator: "、") }
}

/// 某个条件在"未知"歌曲里判为未知的次数，如"播放次数 > 5：12 首播放次数未知"。
nonisolated struct SmartRuleUnknownBreakdown: Identifiable, Sendable, Hashable {
    let predicateIndex: Int
    let condition: String
    let reason: String
    let count: Int
    var id: Int { predicateIndex }
}

nonisolated enum SmartRuleText {
    static func fieldName(_ field: SmartRuleCondition.Field) -> String {
        switch field {
        case .genre: String(localized: "流派")
        case .artist: String(localized: "艺人")
        case .addedDate: String(localized: "加入时间")
        case .lastPlayed: String(localized: "最近播放")
        case .playCount: String(localized: "播放次数")
        case .unsupported: String(localized: "无法识别的条件")
        }
    }

    static func operatorName(_ op: RuleTextOperator) -> String {
        switch op {
        case .equals: String(localized: "是")
        case .notEquals: String(localized: "不是")
        case .contains: String(localized: "包含")
        }
    }

    static func operatorName(_ op: SmartRuleCondition.DateOperator) -> String {
        switch op {
        case .withinLastDays: String(localized: "最近 N 天内")
        case .notWithinLastDays: String(localized: "不在最近 N 天内")
        case .before: String(localized: "早于某日")
        case .after: String(localized: "晚于某日")
        }
    }

    static func operatorName(_ op: SmartRuleCondition.PlayedOperator) -> String {
        switch op {
        case .withinLastDays: String(localized: "最近 N 天内播放过")
        case .notWithinLastDays: String(localized: "最近 N 天未播放")
        }
    }

    static func day(_ date: Date, calendar: Calendar) -> String {
        var style = Date.FormatStyle(date: .long, time: .omitted)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    /// 一个条件的描述，如"播放次数 > 5"、"最近 90 天未播放"。
    static func describe(_ predicate: RulePredicate, calendar: Calendar = .current) -> String {
        switch predicate {
        case let .genre(op, text): String(localized: "流派\(operatorName(op))“\(text)”")
        case let .artist(op, text): String(localized: "艺人\(operatorName(op))“\(text)”")
        case let .addedWithinLastDays(days): String(localized: "最近 \(days) 天内加入")
        case let .addedNotWithinLastDays(days): String(localized: "不是最近 \(days) 天内加入")
        case let .addedBefore(date): String(localized: "早于 \(day(date, calendar: calendar)) 加入")
        case let .addedAfter(date):
            String(localized: "晚于 \(day(SmartRuleCondition.previousDay(date, calendar: calendar), calendar: calendar)) 加入")
        case let .playedWithinLastDays(days): String(localized: "最近 \(days) 天内播放过")
        case let .notPlayedWithinLastDays(days): String(localized: "最近 \(days) 天未播放")
        case let .playCount(comparison, threshold): String(localized: "播放次数 \(comparison.symbol) \(threshold)")
        case .unsupported: String(localized: "无法识别的条件")
        }
    }

    /// 条件摘要（列表行），条件之间用"且"连接。
    static func summary(of predicates: [RulePredicate], calendar: Calendar = .current) -> String {
        guard !predicates.isEmpty else { return String(localized: "没有条件") }
        return predicates.map { describe($0, calendar: calendar) }.joined(separator: String(localized: " 且 "))
    }

    /// 条件对一首歌无法判定的原因，如"播放次数未知"。
    static func unknownReason(for predicate: RulePredicate) -> String {
        if case .unsupported = predicate { return String(localized: "条件无法识别") }
        if !predicate.isValid { return String(localized: "条件不完整") }
        switch predicate.field {
        case .genre: return String(localized: "流派未知")
        case .artist: return String(localized: "艺人未知")
        case .addedDate: return String(localized: "加入时间未知")
        case .lastPlayed: return String(localized: "上次播放时间未知")
        case .playCount: return String(localized: "播放次数未知")
        case .unsupported: return String(localized: "条件无法识别")
        }
    }

    /// 一首"未知"歌曲的原因（按条件顺序去重）。
    static func unknownReasons(_ indices: [Int], predicates: [RulePredicate]) -> [String] {
        var reasons: [String] = []
        for index in indices where predicates.indices.contains(index) {
            let reason = unknownReason(for: predicates[index])
            if !reasons.contains(reason) { reasons.append(reason) }
        }
        return reasons
    }

    /// 前 `limit` 首"未知"歌曲及原因。
    static func unknownEntries(
        _ evaluation: RuleEvaluation,
        predicates: [RulePredicate],
        library: LibrarySnapshot?,
        limit: Int
    ) -> [SmartRuleUnknownEntry] {
        evaluation.unknown.prefix(max(0, limit)).map { unknown in
            SmartRuleUnknownEntry(
                track: unknown.track,
                item: library?.item(for: unknown.track.ref),
                reasons: unknownReasons(unknown.unknownPredicateIndices, predicates: predicates)
            )
        }
    }

    /// 各条件判为未知的次数（只列大于 0 的）。
    static func unknownBreakdown(
        _ evaluation: RuleEvaluation,
        predicates: [RulePredicate],
        calendar: Calendar = .current
    ) -> [SmartRuleUnknownBreakdown] {
        evaluation.unknownCountsByPredicate.enumerated().compactMap { index, count in
            guard count > 0, predicates.indices.contains(index) else { return nil }
            return SmartRuleUnknownBreakdown(
                predicateIndex: index,
                condition: describe(predicates[index], calendar: calendar),
                reason: unknownReason(for: predicates[index]),
                count: count
            )
        }
    }

    /// "命中 N 首 · 未知 M 首 · 不匹配 K 首"。
    static func counts(_ evaluation: RuleEvaluation) -> String {
        String(localized: "命中 \(evaluation.matchedCount) 首 · 未知 \(evaluation.unknownCount) 首 · 不匹配 \(evaluation.notMatchedCount) 首")
    }

    /// 条件不完整时的提示。
    static func invalidHint(for predicate: RulePredicate) -> String {
        switch predicate.field {
        case .genre: String(localized: "请填写流派")
        case .artist: String(localized: "请填写艺人")
        case .addedDate, .lastPlayed: String(localized: "天数至少为 1")
        case .playCount: String(localized: "次数不能小于 0")
        case .unsupported: String(localized: "当前版本无法识别，请删除")
        }
    }

    static func warning(_ warning: RuleWarning, predicates: [RulePredicate]) -> String {
        switch warning {
        case .noPredicates:
            return String(localized: "还没有条件：请至少添加一个条件（没有条件会命中整个资料库）。")
        case let .invalidPredicate(index):
            let hint = predicates.indices.contains(index) ? invalidHint(for: predicates[index]) : ""
            return String(localized: "第 \(index + 1) 个条件不完整：\(hint)。")
        case let .unsupportedPredicate(index):
            return String(localized: "第 \(index + 1) 个条件来自更新版本的 MusicMate，当前版本无法识别，请删除它或更新 App。")
        case .lastPlayedMayReflectThisDeviceOnly:
            return String(localized: "“最近播放”的数据由系统提供，可能只反映本设备上的播放；没有播放记录的歌曲列入“未知”，不当作“从未播放”。")
        case .playCountMayBeMissing:
            return String(localized: "部分歌曲没有播放次数数据：这些歌曲列入“未知”，不会当作 0 次。")
        }
    }

    static func storeError(_ error: any Error) -> String {
        switch error as? RuleStoreError {
        case .unreadable?: String(localized: "暂时无法读取规则文件（设备可能尚未解锁），没有保存，请稍后重试。")
        case .notFound?: String(localized: "这条规则已被删除。")
        case .duplicateID?: String(localized: "这条规则已存在。")
        case nil: String(localized: "保存失败，请稍后重试。")
        }
    }
}

/// 主线程外求值（最多 20 000 首 × 若干条件）。
nonisolated enum SmartRuleComputation {
    @concurrent
    static func evaluate(_ predicates: [RulePredicate], tracks: [RuleTrack], now: Date) async -> RuleEvaluation {
        RuleEvaluator.evaluate(predicates: predicates, tracks: tracks, now: now)
    }
}

// MARK: - 编辑器

/// 规则编辑（新建 / 修改）：标题、AND 条件的增删改、即时预览（命中 / 未知 / 不匹配）、警告；阻断性警告时不能保存。
@Observable
final class SmartRuleEditorModel {
    var title: String
    /// 视图直接绑定编辑；改动后由视图调用 `schedulePreview()`。
    var conditions: [SmartRuleCondition]
    /// 预览用的资料库快照；nil 表示尚未读取。
    private(set) var library: LibrarySnapshot?
    /// 最近一次预览的结果，下标对应 `previewPredicates`。
    private(set) var evaluation: RuleEvaluation?
    private(set) var previewPredicates: [RulePredicate] = []
    private(set) var isEvaluating = false
    private(set) var saveError: String?

    @ObservationIgnored let calendar: Calendar
    @ObservationIgnored private let original: SmartRule?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let previewDelay: Duration
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    /// - Parameters:
    ///   - rule: 要修改的已保存规则；nil 为新建。
    ///   - template: 新建时预填的名称与条件（点"保存"前不写入）。
    init(
        rule: SmartRule? = nil,
        template: SmartRule? = nil,
        calendar: Calendar = .current,
        previewDelay: Duration = .milliseconds(250),
        now: @escaping () -> Date = { .now }
    ) {
        let source = rule ?? template
        self.title = source?.title ?? ""
        self.conditions = (source?.predicates ?? []).map { SmartRuleCondition($0, calendar: calendar) }
        self.calendar = calendar
        self.original = rule
        self.now = now
        self.previewDelay = previewDelay
    }

    var isNew: Bool { original == nil }
    var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    var predicates: [RulePredicate] { conditions.map { $0.predicate(calendar: calendar) } }
    var warnings: [RuleWarning] { RuleWarning.warnings(for: predicates) }
    var hasBlockingWarnings: Bool { warnings.contains(where: \.isBlocking) }
    var canSave: Bool { !trimmedTitle.isEmpty && !hasBlockingWarnings }

    /// 不能保存的原因。
    var saveBlockReason: String? {
        if hasBlockingWarnings { return String(localized: "请先修改标出的条件，再保存。") }
        if trimmedTitle.isEmpty { return String(localized: "请填写规则名称。") }
        return nil
    }

    /// 预览是否对应当前条件（刚改完、还没算完时为 false）。
    var isPreviewCurrent: Bool { evaluation != nil && previewPredicates == predicates }
    var genreSuggestions: [String] { library?.genres ?? [] }

    func addCondition(_ field: SmartRuleCondition.Field) {
        conditions.append(SmartRuleCondition(field: field, day: calendar.startOfDay(for: now())))
    }

    func removeCondition(id: UUID) {
        conditions.removeAll { $0.id == id }
    }

    func removeConditions(atOffsets offsets: IndexSet) {
        for index in offsets.sorted(by: >) where conditions.indices.contains(index) {
            conditions.remove(at: index)
        }
    }

    /// 资料库快照就绪（或刷新）后：立即重算预览。
    func setLibrary(_ snapshot: LibrarySnapshot) async {
        library = snapshot
        await refreshPreview()
    }

    /// 条件变化后调用：稍等片刻再算（连续输入只算最后一次）。
    func schedulePreview() {
        previewTask?.cancel()
        let delay = previewDelay
        previewTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.evaluateNow()
        }
    }

    /// 立即按当前条件重算预览。
    func refreshPreview() async {
        previewTask?.cancel()
        previewTask = nil
        await evaluateNow()
    }

    private func evaluateNow() async {
        guard let library else { return }
        generation += 1
        let current = generation
        let predicates = self.predicates
        isEvaluating = true
        let result = await SmartRuleComputation.evaluate(predicates, tracks: library.ruleTracks, now: now())
        guard current == generation else { return }
        evaluation = result
        previewPredicates = predicates
        isEvaluating = false
    }

    /// 前 `limit` 首命中歌曲。
    func sampleItems(limit: Int) -> [TrackItem] {
        guard let evaluation, let library else { return [] }
        return library.items(for: evaluation.sample(limit: limit))
    }

    func unknownEntries(limit: Int) -> [SmartRuleUnknownEntry] {
        guard let evaluation else { return [] }
        return SmartRuleText.unknownEntries(evaluation, predicates: previewPredicates, library: library, limit: limit)
    }

    func unknownBreakdown() -> [SmartRuleUnknownBreakdown] {
        guard let evaluation else { return [] }
        return SmartRuleText.unknownBreakdown(evaluation, predicates: previewPredicates, calendar: calendar)
    }

    /// 保存（新建或整体替换）；有阻断性警告或没有名称时不保存，失败原因见 `saveError`。
    @discardableResult
    func save(to store: SmartRuleStore) -> SmartRule? {
        guard canSave else { return nil }
        let predicates = self.predicates
        var rule = original ?? SmartRule(title: trimmedTitle, predicates: predicates, createdAt: now())
        rule.title = trimmedTitle
        rule.predicates = predicates
        if let evaluation, previewPredicates == predicates {
            rule.lastEvaluatedAt = evaluation.evaluatedAt
        }
        do {
            if original == nil {
                try store.add(rule)
            } else {
                try store.update(rule)
            }
            saveError = nil
            return rule
        } catch {
            saveError = SmartRuleText.storeError(error)
            return nil
        }
    }
}

// MARK: - 规则列表

@Observable
final class SmartRuleListModel {
    nonisolated struct SyncStatus: Hashable, Sendable {
        let playlistName: String
        let lastSyncAt: Date
        /// 上次同步没写完（可再次同步补写）。
        let isPartial: Bool
    }

    private(set) var rules: [SmartRule] = []
    private(set) var statuses: [UUID: SyncStatus] = [:]
    var errorMessage: String?

    @ObservationIgnored private let store: SmartRuleStore
    @ObservationIgnored private let sync: SmartPlaylistSyncService

    init(store: SmartRuleStore, sync: SmartPlaylistSyncService) {
        self.store = store
        self.sync = sync
    }

    func reload() {
        rules = store.all()
        var statuses: [UUID: SyncStatus] = [:]
        for rule in rules {
            guard let record = sync.currentRecord(forRule: rule.id) else { continue }
            statuses[rule.id] = SyncStatus(
                playlistName: sync.destinationPlaylist(forRule: rule.id)?.name ?? String(localized: "已同步的歌单"),
                lastSyncAt: record.lastSyncAt,
                isPartial: record.snapshotHash.hasPrefix(SmartPlaylistSyncService.partialSnapshotPrefix)
            )
        }
        self.statuses = statuses
    }

    /// 删除规则并清除它的同步记录（已同步的歌单留在资料库，App 无法删除）。
    @discardableResult
    func delete(_ rule: SmartRule) -> Bool {
        do {
            _ = try store.delete(id: rule.id)
        } catch {
            errorMessage = SmartRuleText.storeError(error)
            return false
        }
        sync.removeSyncRecords(forRule: rule.id)
        reload()
        return true
    }
}

// MARK: - 动态规则视图

/// 动态规则视图：每次打开按当前资料库重新计算（主线程外），写回上次计算时间；同步经 `syncFlow`。
@Observable
final class SmartRuleDetailModel {
    private(set) var rule: SmartRule
    private(set) var library: LibrarySnapshot?
    private(set) var evaluation: RuleEvaluation?
    private(set) var matchedItems: [TrackItem] = []
    private(set) var isEvaluating = false
    /// 规则已被删除（例如在别处删除）。
    private(set) var isMissing = false
    let syncFlow: SmartRuleSyncFlow

    @ObservationIgnored private let store: SmartRuleStore
    @ObservationIgnored private let sync: SmartPlaylistSyncService
    @ObservationIgnored private let now: () -> Date

    init(rule: SmartRule, store: SmartRuleStore, sync: SmartPlaylistSyncService, now: @escaping () -> Date = { .now }) {
        self.rule = rule
        self.store = store
        self.sync = sync
        self.now = now
        self.syncFlow = SmartRuleSyncFlow(service: sync)
    }

    func evaluate(with snapshot: LibrarySnapshot) async {
        library = snapshot
        isEvaluating = true
        let predicates = rule.predicates
        let result = await SmartRuleComputation.evaluate(predicates, tracks: snapshot.ruleTracks, now: now())
        guard predicates == rule.predicates else { return }
        evaluation = result
        matchedItems = snapshot.items(for: result.matched)
        isEvaluating = false
        rule.lastEvaluatedAt = result.evaluatedAt
        try? store.update(rule)
    }

    /// 编辑保存后重新读取规则。
    func reloadRule() {
        guard let fresh = store.rule(id: rule.id) else {
            isMissing = true
            return
        }
        rule = fresh
    }

    func unknownEntries(limit: Int) -> [SmartRuleUnknownEntry] {
        guard let evaluation else { return [] }
        return SmartRuleText.unknownEntries(evaluation, predicates: rule.predicates, library: library, limit: limit)
    }

    /// 当前同步状态（目标歌单与上次同步时间）。
    var syncStatus: SmartRuleListModel.SyncStatus? {
        _ = sync.lastResults[rule.id]
        guard let record = sync.currentRecord(forRule: rule.id) else { return nil }
        return SmartRuleListModel.SyncStatus(
            playlistName: sync.destinationPlaylist(forRule: rule.id)?.name ?? String(localized: "已同步的歌单"),
            lastSyncAt: record.lastSyncAt,
            isPartial: record.snapshotHash.hasPrefix(SmartPlaylistSyncService.partialSnapshotPrefix)
        )
    }

    func beginSync() {
        guard let evaluation else { return }
        syncFlow.begin(rule: rule, evaluation: evaluation)
    }
}

#if DEBUG_PANEL
extension SmartRule {
    /// 截图钩子 `-MMDemoScreen smartRuleEditor` 的示例规则："最近 90 天没听且播放次数超过 5 次"（不保存）。
    static var demoSample: SmartRule {
        SmartRule(title: String(localized: "久未听的常听歌"), predicates: [.notPlayedWithinLastDays(90), .playCount(.greaterThan, 5)])
    }
}
#endif
