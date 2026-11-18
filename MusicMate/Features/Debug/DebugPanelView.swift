#if DEBUG_PANEL
import MusicKit
import MusicMateCore
import SwiftUI

/// 隐藏调试面板（PRD 12.4）：设置 > 关于 > 版本号行 3 秒内连点 7 次进入，或启动参数 `-MMDemoScreen debugPanel`。
/// 状态查看、开关（Mock / 模拟 Pro / 模拟授权 / 折痕叠加 / 强制默认主题）、工具（API 能力矩阵、重置与清理）、日志。
/// 整个文件只在 DEBUG_PANEL 构建里编译（E2E-18：Release 里没有调试符号）。
struct DebugPanelView: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        DebugPanelContent(model: DebugPanelModel(environment: environment))
    }
}

private struct DebugPanelContent: View {
    @State private var model: DebugPanelModel
    @Environment(\.theme) private var theme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var layout = DebugLayoutInfo()
    @State private var hingeText = ""
    @State private var regionText = "正在读取…"
    @State private var cacheBytes: Int64?
    @State private var isConfirmingOnboardingReset = false
    @State private var isConfirmingStorageReset = false
    @State private var resetOutcome: DebugStorageResetOutcome?
    @State private var isShowingResetOutcome = false

    init(model: DebugPanelModel) {
        _model = State(initialValue: model)
    }

    private var environment: AppEnvironment { model.environment }

    var body: some View {
        List {
            statusSection
            DebugPlayerSection(player: environment.player, store: environment.store)
            layoutSection
            switchesSection
            toolsSection
            logSection
        }
        .scrollContentBackground(.hidden)
        .themedBackground()
        .navigationTitle(Text("调试面板"))
        .background { layoutReader }
        .modifier(DebugHingeReader(text: $hingeText))
        .task(id: regionKey) {
            regionText = await DebugStorefront.describe(
                usesMockData: model.useMockData,
                isSimulatingAuth: environment.auth.simulatedState != nil,
                isAuthorized: environment.auth.isAuthorized
            )
        }
        .onAppear { cacheBytes = CacheMaintenance().usage() }
        .confirmationDialog("重置首启引导？", isPresented: $isConfirmingOnboardingReset, titleVisibility: .visible) {
            Button("重置并回到引导页", role: .destructive) { model.resetOnboarding() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("写回“未完成首启”并立即显示引导页，其他偏好保留。")
        }
        .confirmationDialog("清空本地存储？", isPresented: $isConfirmingStorageReset, titleVisibility: .visible) {
            Button("清空本地存储", role: .destructive) { resetStorage(deleteImportedThemes: false) }
            Button("清空并删除已导入主题", role: .destructive) { resetStorage(deleteImportedThemes: true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除 JSONFileStore 里的全部数据（偏好、外观、队列快照、Pro 缓存、能力矩阵报告），无法撤销。")
        }
        .alert("本地存储已清空", isPresented: $isShowingResetOutcome, presenting: resetOutcome) { _ in
            Button("好", role: .cancel) {}
        } message: { outcome in
            Text(verbatim: DebugFormat.resetMessage(outcome))
        }
    }

    // MARK: 状态

    private var statusSection: some View {
        let auth = environment.auth
        let entitlements = environment.entitlements
        let themes = environment.themes
        return Section {
            SettingsValueRow("构建配置", value: BuildFlavor.configurationName)
            SettingsValueRow("数据来源", value: model.useMockData ? "假数据（Mock）" : "真实（MusicKit）")
            SettingsValueRow(
                "授权",
                value: MusicAccessText.authorization(auth.authorization) + (auth.simulatedState == nil ? "" : "（模拟）")
            )
            SettingsValueRow("订阅", value: MusicAccessText.subscription(auth.subscription, authorization: auth.authorization))
            SettingsValueRow("Pro", value: DebugFormat.pro(isPro: entitlements.isPro, simulated: entitlements.simulatedPro))
            SettingsValueRow("地区", value: regionText)
            SettingsValueRow("端上模型", value: environment.liveNaturalSelectionAvailability.explanation)
            NavigationLink {
                DebugThemeReportView()
                    .extendsToDockedPlayer()
            } label: {
                SettingsValueRow("当前主题", value: "\(themes.activeTheme.displayName)（\(themes.activeThemeID)）")
            }
            .themedListRowBackground()
        } header: {
            Text("状态")
        } footer: {
            footer("当前主题进入后可看全部颜色 Token（hex）与 ThemeValidator 可读性报告。")
        }
    }

    private var layoutSection: some View {
        Section {
            SettingsValueRow(
                "Size class",
                value: "横 \(DebugFormat.sizeClass(horizontalSizeClass)) · 竖 \(DebugFormat.sizeClass(verticalSizeClass))"
            )
            SettingsValueRow("窗口尺寸", value: DebugFormat.size(layout.windowSize))
            SettingsValueRow("安全区", value: DebugFormat.insets(layout.safeArea))
            SettingsValueRow("保留区域", value: DebugFormat.regions(layout))
            SettingsValueRow("铰链", value: hingeText)
        } header: {
            Text("布局")
        } footer: {
            footer("窗口尺寸与安全区取自本页（安全区含导航栏与标签栏）；保留区域含未激活的，括号里是第一个激活区域的位置与大小。")
        }
    }

    // MARK: 开关

    private var switchesSection: some View {
        Section {
            Toggle(isOn: $model.useMockData) {
                Text("使用假数据（Mock）").themedFont(.body)
            }
            .themedListRowBackground()
            Toggle(isOn: $model.useMockNaturalSelection) {
                Text("自然语言选曲使用模拟模型").themedFont(.body)
            }
            .themedListRowBackground()
            if model.useMockNaturalSelection {
                Picker(selection: $model.mockNaturalSelectionAvailability) {
                    ForEach(NaturalSelectionAvailability.allCases, id: \.self) { option in
                        Text(verbatim: option.explanation).tag(option)
                    }
                } label: {
                    Text("模拟模型状态").themedFont(.body)
                }
                .themedListRowBackground()
            }
            Picker(selection: $model.proSimulation) {
                ForEach(DebugProSimulation.allCases, id: \.self) { option in
                    Text(verbatim: option.title).tag(option)
                }
            } label: {
                Text("模拟 Pro").themedFont(.body)
            }
            .themedListRowBackground()
            Picker(selection: $model.authSimulation) {
                Text("未模拟").tag(MusicAuthService.SimulatedState?.none)
                ForEach(MusicAuthService.SimulatedState.allCases, id: \.self) { state in
                    Text(verbatim: DebugFormat.title(of: state)).tag(Optional(state))
                }
            } label: {
                Text("模拟授权").themedFont(.body)
            }
            .themedListRowBackground()
            Picker(selection: $model.syncBranchOverride) {
                Text("自动").tag(PlaylistSyncMode?.none)
                Text(verbatim: "A · \(PlaylistSyncMode.replace.branchTitle)").tag(Optional(PlaylistSyncMode.replace))
                Text(verbatim: "B · \(PlaylistSyncMode.append.branchTitle)").tag(Optional(PlaylistSyncMode.append))
            } label: {
                Text("同步分支").themedFont(.body)
            }
            .themedListRowBackground()
            if model.canSimulateSyncAccount {
                Picker(selection: $model.syncAccountSimulation) {
                    ForEach(DebugSyncAccountSimulation.allCases, id: \.self) { option in
                        Text(verbatim: option.title).tag(option)
                    }
                } label: {
                    Text("模拟 iCloud 账户").themedFont(.body)
                }
                .themedListRowBackground()
            }
            Toggle(isOn: $model.showsCreaseOverlay) {
                Text("折痕与安全区叠加层").themedFont(.body)
            }
            .themedListRowBackground()
            Button {
                model.forceDefaultTheme()
            } label: {
                Text("强制回退默认主题").themedFont(.body)
            }
            .themedListRowBackground()
        } header: {
            Text("开关")
        } footer: {
            footer("Mock 切换经 AppEnvironment 换数据仓库与播放引擎（player.replaceEngine，PlayerCoordinator 实例不变，队列清空）；打开 Mock 时同时模拟“已授权 · 已订阅”。同步分支覆盖智能歌单的同步方式，保存在本地、优先于能力探测报告；“自动”= 报告判定 edit 为替换时走 A，否则发布默认 B。自然语言选曲的模拟模型按关键词给确定的草稿（模拟器默认打开）；状态里的“端上模型”始终是真实模型的可用性。模拟 iCloud 账户只在模拟器调试包有，改的是内存里的假同步传输的账户状态（未登录、空间不足时 iCloud 同步页的开关禁用）。")
        }
    }

    // MARK: 工具

    private var toolsSection: some View {
        Section {
            NavigationLink {
                DebugWeatherView(model: model)
                    .extendsToDockedPlayer()
            } label: {
                Label("天气覆盖", systemImage: "cloud.sun")
                    .themedFont(.body)
            }
            .themedListRowBackground()
            NavigationLink {
                PlaylistCapabilityView(model: model)
                    .extendsToDockedPlayer()
            } label: {
                Label("API 能力矩阵（歌单写入）", systemImage: "checklist")
                    .themedFont(.body)
            }
            .themedListRowBackground()
            Button {
                isConfirmingOnboardingReset = true
            } label: {
                Label("重置首启引导", systemImage: "arrow.counterclockwise")
                    .themedFont(.body)
            }
            .themedListRowBackground()
            Button {
                Task { await model.writeSampleListeningLog() }
            } label: {
                HStack {
                    Label("写入示例收听日志", systemImage: "text.badge.plus")
                        .themedFont(.body)
                    Spacer(minLength: 8)
                    if model.isWritingSampleListeningLog {
                        ProgressView()
                    }
                }
                .contentShape(Rectangle())
            }
            .disabled(model.isWritingSampleListeningLog)
            .themedListRowBackground()
            Button {
                Task { await model.regenerateDailyRecommendations() }
            } label: {
                HStack {
                    Label("重新生成今天的每日推荐", systemImage: "calendar.badge.clock")
                        .themedFont(.body)
                    Spacer(minLength: 8)
                    if model.isRegeneratingDailyRecommendations {
                        ProgressView()
                    }
                }
                .contentShape(Rectangle())
            }
            .disabled(model.isRegeneratingDailyRecommendations)
            .themedListRowBackground()
            Button(action: clearCache) {
                Label("清除缓存（\(cacheBytes.map { $0.formatted(.byteCount(style: .file)) } ?? "…")）", systemImage: "trash")
                    .themedFont(.body)
            }
            .themedListRowBackground()
            Button(role: .destructive) {
                isConfirmingStorageReset = true
            } label: {
                Label("清空本地存储…", systemImage: "externaldrive.badge.xmark")
                    .themedFont(.body)
            }
            .themedListRowBackground()
        } header: {
            Text("工具")
        } footer: {
            footer("写入示例收听日志：取当前数据来源资料库前 100 首，写入 40 条最近 30 天的记录（未开启记录时一并开启），足够生成本地推荐。重新生成今天的每日推荐：忽略缓存按当前数据来源重新生成、替换今天的那份（前一天的不变），每日推荐页下次出现时显示新的。清空本地存储会删除 JSONFileStore 的全部键（可选同时删除已导入主题）；内存里的状态不变，完成后请重启 App。")
        }
    }

    private var logSection: some View {
        Section {
            NavigationLink {
                DebugLogView(log: environment.log)
                    .extendsToDockedPlayer()
            } label: {
                Label("最近日志（筛选与导出）", systemImage: "doc.text.magnifyingglass")
                    .themedFont(.body)
            }
            .themedListRowBackground()
        } header: {
            Text("日志")
        }
    }

    // MARK: 内部

    private var regionKey: String {
        "\(model.useMockData)|\(environment.auth.authorization.rawValue)|\(environment.auth.simulatedState?.rawValue ?? "-")"
    }

    private func footer(_ text: String) -> some View {
        Text(verbatim: text)
            .themedFont(.footnote)
            .foregroundStyle(theme.colors.textSecondary)
    }

    private func clearCache() {
        let cache = CacheMaintenance()
        cache.clear()
        cacheBytes = cache.usage()
        environment.router.showNotice("缓存已清除", systemImage: "checkmark.circle")
    }

    private func resetStorage(deleteImportedThemes: Bool) {
        resetOutcome = model.resetLocalStorage(deleteImportedThemes: deleteImportedThemes)
        isShowingResetOutcome = true
    }

    private var layoutReader: some View {
        GeometryReader { proxy in
            let info = Self.readLayout(proxy)
            Color.clear
                .onAppear { layout = info }
                .onChange(of: info) { _, newValue in layout = newValue }
        }
        .ignoresSafeArea()
    }

    private static func readLayout(_ proxy: GeometryProxy) -> DebugLayoutInfo {
        var info = DebugLayoutInfo(windowSize: proxy.size, safeArea: proxy.safeAreaInsets)
        if #available(iOS 27.1, *) {
            info.divisions = ReservedRegionReader.snapshots(in: proxy, kind: .division, includeInactive: true)
            info.occlusions = ReservedRegionReader.snapshots(in: proxy, kind: .occlusion, includeInactive: true)
        }
        return info
    }
}

// MARK: - 播放器

private struct DebugPlayerSection: View {
    let player: PlayerCoordinator
    let store: JSONFileStore
    @Environment(\.theme) private var theme
    @State private var snapshotText = "—"

    var body: some View {
        Section {
            SettingsValueRow("状态", value: DebugFormat.status(player.status))
            SettingsValueRow("当前下标", value: player.currentIndex.map { "\($0)" } ?? "无")
            SettingsValueRow("队列条数", value: "\(player.queue.count)")
            SettingsValueRow("进度", value: DebugFormat.progress(position: player.position, duration: player.duration))
            SettingsValueRow("循环 / 随机", value: "\(player.repeatMode) / \(player.shuffle ? "开" : "关")")
            SettingsValueRow("恢复自快照", value: player.isRestoredSnapshot ? "是" : "否")
            SettingsValueRow("最近错误", value: player.lastError.map { "\($0)" } ?? "无")
            SettingsValueRow("QueueSnapshot", value: snapshotText)
                .contentShape(Rectangle())
                .onTapGesture(perform: loadSnapshot)
        } header: {
            Text("播放器")
        } footer: {
            Text("QueueSnapshot 是存在本地的队列快照（保存有防抖，点按该行刷新）。")
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
        }
        .onAppear(perform: loadSnapshot)
        .onChange(of: player.queue.count) { loadSnapshot() }
        .onChange(of: player.currentIndex) { loadSnapshot() }
    }

    private func loadSnapshot() {
        snapshotText = DebugFormat.snapshot(store.load(QueueSnapshot.self, forKey: .queueSnapshot))
    }
}

// MARK: - 布局与铰链

nonisolated struct DebugLayoutInfo: Equatable, Sendable {
    var windowSize: CGSize = .zero
    var safeArea = EdgeInsets()
    /// nil = 系统不支持（iOS 27.1 以下）。
    var divisions: [ReservedRegionSnapshot]?
    var occlusions: [ReservedRegionSnapshot]?
}

/// 铰链状态：iOS 27.1+ 用 `onHingeChange`（只在变化时回调），更早的系统显示“不可用”。
private struct DebugHingeReader: ViewModifier {
    @Binding var text: String

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content
                .onAppear {
                    if text.isEmpty { text = "未收到铰链事件（没有铰链的设备不会触发）" }
                }
                .onHingeChange { _, newContext in
                    text = DebugFormat.hinge(newContext)
                }
        } else {
            content
                .onAppear { text = "不可用（需 iOS 27.1+）" }
        }
    }
}

/// 地区：已授权且没有模拟时取 Apple Music 店面国家码，否则用系统地区并注明原因。
nonisolated enum DebugStorefront {
    static func describe(usesMockData: Bool, isSimulatingAuth: Bool, isAuthorized: Bool) async -> String {
        let system = Locale.current.region?.identifier ?? "未知"
        let skipReason: String? = if usesMockData {
            "使用假数据"
        } else if isSimulatingAuth {
            "正在模拟授权"
        } else if !isAuthorized {
            "未授权 Apple Music"
        } else {
            nil
        }
        if let skipReason {
            return "\(system) · 系统地区（\(skipReason)）"
        }
        do {
            let code = try await MusicDataRequest.currentCountryCode
            return "\(code.uppercased()) · Apple Music 店面"
        } catch {
            return "\(system) · 系统地区（店面读取失败 \(AppLog.code(of: error))）"
        }
    }
}

// MARK: - 文本格式

nonisolated enum DebugFormat {
    static func pro(isPro: Bool, simulated: Bool?) -> String {
        (isPro ? "Pro" : "非 Pro") + (simulated == nil ? "" : "（模拟）")
    }

    static func title(of state: MusicAuthService.SimulatedState) -> String {
        switch state {
        case .authorizedSubscribed: "已授权 · 已订阅"
        case .authorizedNotSubscribed: "已授权 · 未订阅"
        case .authorizedSubscriptionUnavailable: "已授权 · 订阅读取失败（离线）"
        case .denied: "已拒绝"
        case .notDetermined: "未决定"
        }
    }

    static func status(_ status: PlayerStatus) -> String {
        switch status {
        case .idle: "空闲"
        case .loading: "加载中"
        case .playing: "播放中"
        case .paused: "已暂停"
        case .interrupted: "被打断"
        case let .failed(error): "失败（\(error)）"
        }
    }

    static func progress(position: TimeInterval, duration: TimeInterval?) -> String {
        let format: (TimeInterval) -> String = { Duration.seconds($0).formatted(.time(pattern: .minuteSecond)) }
        return "\(format(position)) / \(duration.map(format) ?? "—")"
    }

    static func snapshot(_ snapshot: QueueSnapshot?) -> String {
        guard let snapshot else { return "无" }
        let index = snapshot.currentIndex.map { "\($0)" } ?? "无"
        let saved = snapshot.savedAt.formatted(date: .omitted, time: .standard)
        return "v\(snapshot.version) · \(snapshot.entries.count) 条 · 当前 \(index) · \(Int(snapshot.positionSeconds)) 秒 · \(saved) 保存"
    }

    static func sizeClass(_ value: UserInterfaceSizeClass?) -> String {
        guard let value else { return "未知" }
        return value == .compact ? "compact" : "regular"
    }

    static func size(_ size: CGSize) -> String {
        "\(Int(size.width.rounded()))×\(Int(size.height.rounded())) pt"
    }

    static func insets(_ insets: EdgeInsets) -> String {
        func n(_ value: CGFloat) -> String { String(Int(value.rounded())) }
        return "上 \(n(insets.top)) · 左 \(n(insets.leading)) · 下 \(n(insets.bottom)) · 右 \(n(insets.trailing))"
    }

    static func regions(_ info: DebugLayoutInfo) -> String {
        guard let divisions = info.divisions, let occlusions = info.occlusions else { return "不可用（需 iOS 27.1+）" }
        func describe(_ name: String, _ list: [ReservedRegionSnapshot]) -> String {
            let active = list.filter(\.isActive)
            var text = "\(name) \(list.count)（激活 \(active.count)）"
            if let first = active.first {
                let frame = first.frame
                text += " (\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))×\(Int(frame.height)))"
            }
            return text
        }
        return describe("division", divisions) + " · " + describe("occlusion", occlusions)
    }

    @available(iOS 27.1, *)
    static func hinge(_ context: DeviceHingeContext) -> String {
        guard let hinge = context.hinge else { return "无铰链或不可用" }
        let status: String
        switch hinge.status {
        case .closed: status = "合上"
        case .partiallyOpen: status = "半开"
        case .fullyOpen: status = "完全打开"
        default: status = "其他"
        }
        return "\(status) · \(Int(hinge.angle.degrees.rounded()))°"
    }

    static func fallback(_ fallback: ContrastFallback) -> String {
        func ratio(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(2))) }
        let unresolved = fallback.resolved ? "" : "，仍未达标"
        return "\(fallback.mode.rawValue) · \(fallback.role.rawValue)：\(fallback.originalColor.hexString) → \(fallback.newColor.hexString)"
            + "（\(fallback.method.rawValue)，最低对比度 \(ratio(fallback.minRatioBefore)) → \(ratio(fallback.minRatioAfter))\(unresolved)）"
    }

    /// `#RRGGBB` / `#RRGGBBAA` → 颜色（色块用；认不出时为 nil）。
    static func color(hex: String) -> Color? {
        var digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        if digits.count == 6 { digits += "FF" }
        guard digits.count == 8, let value = UInt64(digits, radix: 16) else { return nil }
        return Color(
            .sRGB,
            red: Double((value >> 24) & 0xFF) / 255,
            green: Double((value >> 16) & 0xFF) / 255,
            blue: Double((value >> 8) & 0xFF) / 255,
            opacity: Double(value & 0xFF) / 255
        )
    }

    static func symbol(for outcome: PlaylistCapabilityOutcome) -> String {
        switch outcome {
        case .supported: "checkmark.circle.fill"
        case .unsupported: "xmark.circle"
        case .failed: "exclamationmark.triangle.fill"
        case .skipped: "minus.circle"
        }
    }

    static func tint(for outcome: PlaylistCapabilityOutcome) -> Color {
        switch outcome {
        case .supported: .green
        case .unsupported: .orange
        case .failed: .red
        case .skipped: .secondary
        }
    }

    static func resetMessage(_ outcome: DebugStorageResetOutcome) -> String {
        var lines: [String] = []
        if !outcome.deletedThemeIDs.isEmpty {
            lines.append("已删除 \(outcome.deletedThemeIDs.count) 个已导入主题。")
        }
        lines += outcome.failures
        lines.append("内存里的状态没有变化：请从多任务界面关掉 MusicMate 再重新打开。")
        return lines.joined(separator: "\n")
    }
}
#endif
