import MusicMateCore
import SwiftUI

/// 设置 > 收听日志与隐私 > 收听日志（PRD FR-REC-01）：一次性邀请卡（`ListeningLogInviteCard`）、“记录收听日志”开关、
/// 记录内容与保存方式的说明、记录条数、“查看记录”、“清除全部收听记录”（二次确认）。
/// 末尾是“搜索与识曲记录”（`RecommendationSignalsSettingsSections`）：开关、说明、两种记录的条数与清除。
/// 不带 NavigationStack，由设置页推入。状态在 `ListeningLogSettingsModel`；收听日志只经 `env.listening` 读写。
struct ListeningLogSettingsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme

    @State private var model: ListeningLogSettingsModel?
    @State private var isConfirmingClear = false
    #if DEBUG_PANEL
    @State private var isShowingDemoRecords = false
    @State private var didApplyDemoScreen = false
    #endif

    var body: some View {
        List {
            if let model {
                content(model)
            }
        }
        .scrollContentBackground(.hidden)
        .themedBackground()
        .navigationTitle(Text("收听日志"))
        .task {
            if model == nil {
                model = ListeningLogSettingsModel(
                    recorder: environment.listening, store: environment.store, log: environment.log
                )
            }
            await model?.refreshCount()
            #if DEBUG_PANEL
            applyDemoScreen()
            #endif
        }
        #if DEBUG_PANEL
        .navigationDestination(isPresented: $isShowingDemoRecords) {
            ListeningLogListView()
                .extendsToDockedPlayer()
        }
        #endif
    }

    @ViewBuilder
    private func content(_ model: ListeningLogSettingsModel) -> some View {
        if model.showsInvite {
            Section {
                ListeningLogInviteCard(
                    onEnable: { withAnimation(theme.motion.animation) { model.acceptInvite() } },
                    onDecline: { withAnimation(theme.motion.animation) { model.declineInvite() } }
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
        switchSection(model)
        // 记录（查看 / 清除）放在说明前面：说明很长，放后面要滚动才看得到入口。
        recordsSection(model)
        factsSection
        RecommendationSignalsSettingsSections()
    }

    // MARK: 开关

    private func switchSection(_ model: ListeningLogSettingsModel) -> some View {
        Section {
            Toggle(isOn: Binding(get: { model.isEnabled }, set: { model.setEnabled($0) }).animation(theme.motion.animation)) {
                Label("记录收听日志", systemImage: "record.circle")
                    .foregroundStyle(theme.colors.textPrimary)
            }
            .themedFont(.body)
            .disabled(!model.isAvailable)
            .themedListRowBackground()
        } footer: {
            if model.isAvailable {
                footer("默认关闭。开启后只记录在本 App 内播放的歌曲，记录保存在本机（开启 iCloud 同步时存到你自己的 iCloud），不会上传给开发者。")
            } else {
                footer("收听日志暂不可用：无法在本机创建日志存储，请稍后再试或重新打开 App。")
            }
        }
    }

    // MARK: 说明

    private var factsSection: some View {
        Section {
            ForEach(ListeningLogText.facts) { fact in
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(fact.title)
                            .themedFont(.headline)
                            .foregroundStyle(theme.colors.textPrimary)
                        Text(fact.detail)
                            .themedFont(.subheadline)
                            .foregroundStyle(theme.colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } icon: {
                    Image(systemName: fact.systemImage)
                        .foregroundStyle(theme.colors.accent)
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
                .themedListRowBackground()
            }
        } header: {
            Text("关于收听日志")
        }
    }

    // MARK: 记录

    private func recordsSection(_ model: ListeningLogSettingsModel) -> some View {
        let canClear = model.hasRecords && !model.isClearing
        return Section {
            Label(model.countText, systemImage: "tray.full")
                .themedFont(.body)
                .foregroundStyle(theme.colors.textPrimary)
                .themedListRowBackground()
            NavigationLink {
                ListeningLogListView()
                    .extendsToDockedPlayer()
            } label: {
                SettingsNavigationLabel("查看记录", systemImage: "list.bullet.rectangle")
            }
            .disabled(!model.hasRecords)
            .themedListRowBackground()
            Button(role: .destructive) {
                isConfirmingClear = true
            } label: {
                HStack {
                    Label("清除全部收听记录", systemImage: "trash")
                    Spacer(minLength: 8)
                    if model.isClearing {
                        ProgressView()
                    }
                }
                .themedFont(.body)
                .foregroundStyle(canClear ? theme.colors.danger : theme.colors.textSecondary)
                .contentShape(Rectangle())
            }
            .disabled(!canClear)
            .themedListRowBackground()
            .confirmationDialog(Text("清除全部收听记录？"), isPresented: $isConfirmingClear, titleVisibility: .visible) {
                Button("清除全部收听记录", role: .destructive) {
                    Task { await clear(model) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除这台设备上的全部收听记录，无法恢复。“记录收听日志”开关保持不变。")
            }
            if let code = model.clearFailureCode {
                Label(ListeningLogText.clearFailure(code: code), systemImage: "exclamationmark.triangle")
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.danger)
                    .themedListRowBackground()
            }
        } header: {
            Text("已保存的记录")
        } footer: {
            footer("关闭“记录收听日志”不会删除已有记录；清除后无法恢复。")
        }
    }

    private func clear(_ model: ListeningLogSettingsModel) async {
        if await model.clearAll() {
            router.showNotice(String(localized: "已清除全部收听记录"), systemImage: "checkmark.circle")
        }
    }

    private func footer(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .themedFont(.footnote)
            .foregroundStyle(theme.colors.textSecondary)
    }

    #if DEBUG_PANEL
    /// `-MMDemoScreen listeningLogList[:weather]`：本页第一次出现时再推入记录列表。
    private func applyDemoScreen() {
        guard !didApplyDemoScreen else { return }
        didApplyDemoScreen = true
        if let screen = AppDemoScreen.fromLaunchArguments(), [AppDemoScreen.listeningLogList, .listeningLogListWeather].contains(screen) {
            isShowingDemoRecords = true
        }
    }
    #endif
}

/// 收听日志页末尾的“搜索与识曲记录”（“猜你喜欢 / 每日推荐”的本机偏好信号）：开关（`env.personalization`）、
/// 说明、两种记录的条数与清除（`env.searchHistory` / `env.recognitionHistory`，各自二次确认）。
/// 关闭开关只停止记录，已有记录保留到用户清除。
private struct RecommendationSignalsSettingsSections: View {
    private enum HistoryKind {
        case search, recognition
    }

    @Environment(AppEnvironment.self) private var environment
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme

    @State private var isConfirmingSearchClear = false
    @State private var isConfirmingRecognitionClear = false
    @State private var clearFailure: HistoryKind?

    var body: some View {
        let personalization = environment.personalization
        Section {
            Toggle(
                isOn: Binding(
                    get: { personalization.recommendationSignalsEnabled },
                    set: { personalization.setRecommendationSignalsEnabled($0) }
                ).animation(theme.motion.animation)
            ) {
                Label("记录搜索与识曲记录", systemImage: "sparkle.magnifyingglass")
                    .foregroundStyle(theme.colors.textPrimary)
            }
            .themedFont(.body)
            .themedListRowBackground()
        } header: {
            Text("搜索与识曲记录")
        } footer: {
            Text("开启后，MusicMate 会在本机记录你的搜索词、从搜索结果打开的内容和听歌识曲的结果，用于“猜你喜欢”和“每日推荐”。这些记录保存在这台设备上（开启 iCloud 同步时存到你自己的 iCloud），不会上传给开发者。关闭只停止记录，已保存的记录可以在下面清除。")
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
        }
        Section {
            countRow(Text("搜索记录 \(environment.searchHistory.count) 条"), systemImage: "magnifyingglass")
            countRow(Text("识曲记录 \(environment.recognitionHistory.count) 条"), systemImage: "shazam.logo")
            clearButton(String(localized: "清除搜索记录"), count: environment.searchHistory.count, isConfirming: $isConfirmingSearchClear)
                .confirmationDialog(Text("清除全部搜索记录？"), isPresented: $isConfirmingSearchClear, titleVisibility: .visible) {
                    Button("清除搜索记录", role: .destructive) { clear(.search) }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("将删除这台设备上的全部搜索记录，无法恢复。“记录搜索与识曲记录”开关保持不变。")
                }
            clearButton(String(localized: "清除识曲记录"), count: environment.recognitionHistory.count, isConfirming: $isConfirmingRecognitionClear)
                .confirmationDialog(Text("清除全部识曲记录？"), isPresented: $isConfirmingRecognitionClear, titleVisibility: .visible) {
                    Button("清除识曲记录", role: .destructive) { clear(.recognition) }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("将删除这台设备上的全部识曲记录，无法恢复。“记录搜索与识曲记录”开关保持不变。")
                }
            if let clearFailure {
                Label(
                    clearFailure == .search ? String(localized: "清除搜索记录失败，请稍后再试。") : String(localized: "清除识曲记录失败，请稍后再试。"),
                    systemImage: "exclamationmark.triangle"
                )
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.danger)
                .themedListRowBackground()
            }
        }
    }

    private func countRow(_ text: Text, systemImage: String) -> some View {
        Label { text } icon: { Image(systemName: systemImage) }
            .themedFont(.body)
            .foregroundStyle(theme.colors.textPrimary)
            .themedListRowBackground()
    }

    private func clearButton(_ title: String, count: Int, isConfirming: Binding<Bool>) -> some View {
        Button(role: .destructive) {
            isConfirming.wrappedValue = true
        } label: {
            Label(title, systemImage: "trash")
                .themedFont(.body)
                .foregroundStyle(count > 0 ? theme.colors.danger : theme.colors.textSecondary)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .disabled(count == 0)
        .themedListRowBackground()
    }

    private func clear(_ kind: HistoryKind) {
        do {
            switch kind {
            case .search: try environment.searchHistory.clearAll()
            case .recognition: try environment.recognitionHistory.clearAll()
            }
        } catch {
            clearFailure = kind
            return
        }
        if clearFailure == kind { clearFailure = nil }
        router.showNotice(
            kind == .search ? String(localized: "已清除搜索记录") : String(localized: "已清除识曲记录"),
            systemImage: "checkmark.circle"
        )
    }
}
