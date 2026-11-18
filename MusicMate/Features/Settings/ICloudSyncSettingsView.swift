import SwiftUI

/// 设置 > iCloud 同步（FR-SYNC-01；`SettingsRoute.iCloudSync` 推入，推入处挂 `.extendsToDockedPlayer()`）：
/// 开关（打开前确认，关闭不确认）与状态行、会同步 / 不会同步的内容、删除 iCloud 中的数据。状态与操作见 `ICloudSyncSettingsModel`。
/// 页面出现、回到前台时关着的查一次账户（从系统设置登录 iCloud 回来，开关随之可用）。
struct ICloudSyncSettingsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.theme) private var theme

    @State private var model: ICloudSyncSettingsModel?
    @State private var isConfirmingDelete = false

    var body: some View {
        List {
            if let model {
                switchSection(model)
                itemsSection("会同步", items: ICloudSyncText.syncedItems, iconColor: theme.colors.accent)
                itemsSection("不会同步", items: ICloudSyncText.notSyncedItems, iconColor: theme.colors.textSecondary)
                deleteSection(model)
            }
        }
        .scrollContentBackground(.hidden)
        .themedBackground()
        .navigationTitle(Text("iCloud 同步"))
        .task {
            if model == nil {
                model = ICloudSyncSettingsModel(sync: environment.sync)
            }
            await model?.refreshAvailability()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await model?.refreshAvailability() }
        }
    }

    // MARK: 开关

    private func switchSection(_ model: ICloudSyncSettingsModel) -> some View {
        Section {
            Toggle(isOn: Binding(get: { model.isOn }, set: { model.setOn($0) }).animation(theme.motion.animation)) {
                Label("iCloud 同步", systemImage: "icloud")
                    .foregroundStyle(theme.colors.textPrimary)
            }
            .themedFont(.body)
            .disabled(model.isToggleDisabled)
            .themedListRowBackground()
            .alert(
                Text("打开 iCloud 同步？"),
                isPresented: Binding(
                    get: { model.isConfirmingEnable },
                    set: { if !$0 { model.dismissEnableConfirmation() } }
                )
            ) {
                Button("打开") { model.confirmEnable() }
                Button("取消", role: .cancel) { model.dismissEnableConfirmation() }
            } message: {
                Text("将同步 MusicMate 歌单、智能歌单规则、收听日志、搜索与识曲记录、设置和“猜你喜欢”的记忆。数据存在你自己的 iCloud 里，开发者无法读取。")
            }
            if let line = model.statusLine {
                statusRow(line)
            }
        } footer: {
            footer("在登录同一 Apple 账户的设备之间同步。数据存在你自己的 iCloud 私有数据库里，开发者无法读取。关闭只停止同步，本机数据和 iCloud 中已有的数据都保留。")
        }
    }

    private func statusRow(_ line: ICloudSyncStatusLine) -> some View {
        Label {
            Text(line.text())
                .foregroundStyle(theme.colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: line.systemImage)
                .foregroundStyle(statusIconColor(line))
        }
        .themedFont(.subheadline)
        .themedListRowBackground()
    }

    private func statusIconColor(_ line: ICloudSyncStatusLine) -> Color {
        switch line {
        case .lastSynced: theme.colors.accent
        case .syncing: theme.colors.textSecondary
        case .unavailable: theme.colors.danger
        }
    }

    // MARK: 会同步 / 不会同步

    private func itemsSection(_ title: LocalizedStringKey, items: [ICloudSyncItem], iconColor: Color) -> some View {
        Section {
            ForEach(items) { item in
                Label {
                    Text(item.title)
                        .foregroundStyle(theme.colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: item.systemImage)
                        .foregroundStyle(iconColor)
                }
                .themedFont(.body)
                .themedListRowBackground()
            }
        } header: {
            Text(title)
        }
    }

    // MARK: 删除

    private func deleteSection(_ model: ICloudSyncSettingsModel) -> some View {
        Section {
            Button(role: .destructive) {
                isConfirmingDelete = true
            } label: {
                HStack {
                    Label("删除 iCloud 中的数据", systemImage: "trash")
                    Spacer(minLength: 8)
                    if model.isDeleting {
                        ProgressView()
                    }
                }
                .themedFont(.body)
                .foregroundStyle(model.canDelete ? theme.colors.danger : theme.colors.textSecondary)
                .contentShape(Rectangle())
            }
            .disabled(!model.canDelete)
            .themedListRowBackground()
            .confirmationDialog(Text("删除 iCloud 中的 MusicMate 数据？"), isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) { delete(model) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除 MusicMate 存在你 iCloud 里的全部数据，并在所有设备上关闭同步。各设备上的本机数据不受影响。")
            }
            if let failure = model.deleteFailureText {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.danger)
                    .themedListRowBackground()
            }
        }
    }

    private func delete(_ model: ICloudSyncSettingsModel) {
        // 当场标记删除中（按钮禁用），完成后成功才提示。
        let deletion = model.confirmDelete()
        Task {
            if await deletion.value {
                router.showNotice(String(localized: "已删除 iCloud 中的数据"), systemImage: "checkmark.circle")
            }
        }
    }

    private func footer(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .themedFont(.footnote)
            .foregroundStyle(theme.colors.textSecondary)
    }
}
