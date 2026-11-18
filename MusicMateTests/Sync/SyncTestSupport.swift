import Foundation
import MusicMateCore
@testable import MusicMate

/// 各台设备共用的测试时钟：每读一次往后走 1 秒，修改的先后确定。
@MainActor
final class SyncTestClock {
    private(set) var current = Date(timeIntervalSince1970: 1_795_000_000)

    func tick() -> Date {
        current = current.addingTimeInterval(1)
        return current
    }
}

/// 去抖用的“睡眠”：放行前一直挂着；`release()` 叫醒正在睡的，之后的不再睡。
@MainActor
final class SyncTestSleeper {
    private(set) var sleepCount = 0
    private var isReleased = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func sleep(_ duration: Duration) async {
        sleepCount += 1
        guard !isReleased else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        isReleased = true
        let continuations = waiting
        waiting.removeAll()
        for continuation in continuations {
            continuation.resume()
        }
    }
}

// MARK: - 设置（一条记录，按字段 LWW）

/// 测试用的设置 store：键值都是字符串；每次写入（含同步写回）都通知。
@MainActor
final class SyncTestSettingsStore {
    private(set) var values: [String: String]
    var onChange: (@MainActor () -> Void)?

    init(_ values: [String: String]) {
        self.values = values
    }

    func set(_ value: String, for key: String) {
        values[key] = value
        onChange?()
    }

    func replace(with values: [String: String]) {
        self.values = values
        onChange?()
    }
}

/// 设置的适配器：一条记录 `settings`（`SyncSettingsState`），已有设置用 `distantPast` 写入初始状态。
@MainActor
final class SyncTestSettingsAdapter: SyncAdapter {
    typealias State = SyncSettingsState

    static let recordID = SyncRecordID(type: .settings, name: "settings")

    let store: SyncTestSettingsStore
    var onChange: (@MainActor (_ ids: Set<SyncRecordID>?) -> Void)?
    var recordType: SyncRecordType { .settings }
    let prefersCloudOnFirstSync: Bool

    init(store: SyncTestSettingsStore, prefersCloud: Bool = false) {
        self.store = store
        prefersCloudOnFirstSync = prefersCloud
        store.onChange = { [weak self] in
            self?.onChange?([SyncTestSettingsAdapter.recordID])
        }
    }

    func currentRecordIDs() -> Set<SyncRecordID> {
        [Self.recordID]
    }

    func initialPayloads(origin: String) -> [SyncRecordID: State] {
        var state = State()
        for (key, value) in store.values {
            state.set(.string(value), for: key, at: .distantPast, origin: origin)
        }
        return [Self.recordID: state]
    }

    func updatedPayload(previous: State?, for id: SyncRecordID, now: Date, origin: String) -> State? {
        var state = previous ?? State()
        for (key, value) in store.values {
            state.set(.string(value), for: key, at: now, origin: origin)
        }
        return state
    }

    func merge(_ local: State, _ remote: State) -> State {
        local.merged(with: remote)
    }

    func apply(_ state: State, for id: SyncRecordID) {
        var values = store.values
        for (key, register) in state.fields {
            if let value = register.value.stringValue {
                values[key] = value
            }
        }
        store.replace(with: values)
    }
}

// MARK: - 规则（每条一个记录，整体 LWW + 删除）

/// 测试用的规则 store：规则 ID → 内容；每次写入（含同步写回）都通知。
@MainActor
final class SyncTestRuleStore {
    private(set) var rules: [String: String]
    /// 同步写回的次数。
    private(set) var writeCount = 0
    var onChange: (@MainActor (_ ruleIDs: [String]) -> Void)?

    init(_ rules: [String: String]) {
        self.rules = rules
    }

    func set(_ text: String, for ruleID: String) {
        rules[ruleID] = text
        onChange?([ruleID])
    }

    func remove(_ ruleID: String) {
        rules[ruleID] = nil
        onChange?([ruleID])
    }

    func write(_ text: String?, for ruleID: String) {
        writeCount += 1
        rules[ruleID] = text
        onChange?([ruleID])
    }
}

/// 规则的适配器：每条规则一个记录 `rule-<id>`（`SyncWholeValue<String>`，删除写墓碑）。
@MainActor
final class SyncTestRuleAdapter: SyncAdapter {
    typealias State = SyncWholeValue<String>

    /// 本机已有规则的“修改时间”（早于测试时钟）。
    static let initialDate = Date(timeIntervalSince1970: 1_700_000_000)

    static func recordID(_ ruleID: String) -> SyncRecordID {
        SyncRecordID(type: .smartRule, name: "rule-\(ruleID)")
    }

    static func ruleID(of id: SyncRecordID) -> String {
        String(id.name.dropFirst("rule-".count))
    }

    let store: SyncTestRuleStore
    var onChange: (@MainActor (_ ids: Set<SyncRecordID>?) -> Void)?
    var recordType: SyncRecordType { .smartRule }

    init(store: SyncTestRuleStore) {
        self.store = store
        store.onChange = { [weak self] ruleIDs in
            self?.onChange?(Set(ruleIDs.map { SyncTestRuleAdapter.recordID($0) }))
        }
    }

    func currentRecordIDs() -> Set<SyncRecordID> {
        Set(store.rules.keys.map { Self.recordID($0) })
    }

    func initialPayloads(origin: String) -> [SyncRecordID: State] {
        var states: [SyncRecordID: State] = [:]
        for (ruleID, text) in store.rules {
            states[Self.recordID(ruleID)] = State(text, modifiedAt: Self.initialDate, origin: origin)
        }
        return states
    }

    func updatedPayload(previous: State?, for id: SyncRecordID, now: Date, origin: String) -> State? {
        let text = store.rules[Self.ruleID(of: id)]
        guard var state = previous else {
            return text.map { State($0, modifiedAt: now, origin: origin) }
        }
        if let text {
            state.set(text, at: now, origin: origin)
        } else {
            state.delete(at: now, origin: origin)
        }
        return state
    }

    func merge(_ local: State, _ remote: State) -> State {
        local.merged(with: remote)
    }

    func apply(_ state: State, for id: SyncRecordID) {
        store.write(state.value, for: Self.ruleID(of: id))
    }
}

// MARK: - 一台设备

/// 一台测试设备：本机 store、文件、Mock 传输与协调器（登记了设置与规则两个适配器）。
@MainActor
final class SyncTestDevice {
    let cloud: MockCloud
    let clock: SyncTestClock
    let fileStore: JSONFileStore
    let settings: SyncTestSettingsStore
    let rules: SyncTestRuleStore
    let sleeper: SyncTestSleeper
    /// 设置适配器以云端为准（`prefersCloudOnFirstSync`）。
    let settingsPrefersCloud: Bool
    private(set) var transport: MockSyncTransport
    private(set) var coordinator: SyncCoordinator

    /// - Parameter origin: 指定设备标识（测试与标识大小无关的行为）；默认随机生成。
    init(
        cloud: MockCloud,
        clock: SyncTestClock,
        settings: [String: String] = [:],
        rules: [String: String] = [:],
        settingsPrefersCloud: Bool = false,
        origin: String? = nil
    ) {
        let fileStore = Self.temporaryStore()
        if let origin {
            try? fileStore.save(SyncLocalState(origin: origin, isEnabled: false), forKey: .syncLocalState, excludedFromBackup: true)
        }
        let settingsStore = SyncTestSettingsStore(settings)
        let ruleStore = SyncTestRuleStore(rules)
        let sleeper = SyncTestSleeper()
        let parts = Self.make(
            cloud: cloud, fileStore: fileStore, clock: clock, sleeper: sleeper,
            settings: settingsStore, rules: ruleStore, settingsPrefersCloud: settingsPrefersCloud
        )
        self.settingsPrefersCloud = settingsPrefersCloud
        self.cloud = cloud
        self.clock = clock
        self.fileStore = fileStore
        self.settings = settingsStore
        self.rules = ruleStore
        self.sleeper = sleeper
        self.transport = parts.transport
        self.coordinator = parts.coordinator
    }

    /// 模拟 App 重启：新的传输与协调器；本机 store 与文件保留。
    func relaunch() {
        let parts = Self.make(
            cloud: cloud, fileStore: fileStore, clock: clock, sleeper: sleeper,
            settings: settings, rules: rules, settingsPrefersCloud: settingsPrefersCloud
        )
        transport = parts.transport
        coordinator = parts.coordinator
    }

    /// 元数据里一条记录的状态。
    func metadataState<State: Decodable>(_ type: State.Type, for id: SyncRecordID) throws -> State? {
        try coordinator.metadata.payload(for: id).map { try SyncCoding.makeDecoder().decode(State.self, from: $0) }
    }

    static func temporaryStore() -> JSONFileStore {
        JSONFileStore(directory: URL.temporaryDirectory.appending(path: "SyncTests/\(UUID().uuidString)", directoryHint: .isDirectory))
    }

    private static func make(
        cloud: MockCloud,
        fileStore: JSONFileStore,
        clock: SyncTestClock,
        sleeper: SyncTestSleeper,
        settings: SyncTestSettingsStore,
        rules: SyncTestRuleStore,
        settingsPrefersCloud: Bool
    ) -> (transport: MockSyncTransport, coordinator: SyncCoordinator) {
        let transport = MockSyncTransport(cloud: cloud)
        let coordinator = SyncCoordinator(
            store: fileStore,
            transport: transport,
            log: AppLog(capacity: 50),
            now: { clock.tick() },
            pushDelay: .seconds(2),
            sleep: { await sleeper.sleep($0) }
        )
        coordinator.register(SyncTestSettingsAdapter(store: settings, prefersCloud: settingsPrefersCloud))
        coordinator.register(SyncTestRuleAdapter(store: rules))
        return (transport, coordinator)
    }
}

extension MockCloud {
    /// 云端一条记录的状态。
    func state<State: Decodable>(_ type: State.Type, for id: SyncRecordID) throws -> State? {
        try payload(for: id).map { try SyncCoding.makeDecoder().decode(State.self, from: $0) }
    }
}
