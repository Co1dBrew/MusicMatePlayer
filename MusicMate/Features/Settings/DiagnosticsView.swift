import SwiftUI

/// 设置 > 帮助 > 诊断信息（所有构建都有，公开、只读）：版本与构建号、构建配置、设备型号、系统版本、授权与订阅、
/// 当前主题 ID、Pro 状态，以及“导出诊断日志”。导出内容在用户点选分享目标时才生成（`DiagnosticsExport`）。
/// 不带 NavigationStack，由设置页推入。
struct DiagnosticsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(MusicAuthService.self) private var auth
    @Environment(EntitlementStore.self) private var entitlements
    @Environment(ThemeStore.self) private var themes
    @Environment(\.theme) private var theme

    var body: some View {
        let report = makeReport()
        List {
            Section {
                ForEach(report.fields) { field in
                    SettingsValueRow(verbatim: field.title, value: field.value)
                        .textSelection(.enabled)
                }
            }
            Section {
                ShareLink(
                    item: DiagnosticsExport(report: report, log: environment.log),
                    preview: SharePreview("MusicMate 诊断日志")
                ) {
                    Label("导出诊断日志", systemImage: "square.and.arrow.up")
                        .themedFont(.body)
                        .frame(maxWidth: .infinity, minHeight: ThemeMetrics.minimumHitSize, alignment: .leading)
                }
                .themedListRowBackground()
            } footer: {
                Text("诊断日志只记录 App 的运行情况（事件类型、状态与错误码），日志不含资料库内容和听歌记录。导出后由你决定发给谁。")
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textSecondary)
            }
        }
        .scrollContentBackground(.hidden)
        .themedBackground()
        .navigationTitle(Text("诊断信息"))
    }

    private func makeReport() -> DiagnosticsReport {
        DiagnosticsReport(
            version: .current,
            configuration: BuildFlavor.configurationName,
            device: .current,
            authorization: auth.authorization,
            subscription: auth.subscription,
            themeID: themes.activeThemeID,
            isPro: entitlements.isPro,
            isProDetermined: entitlements.isDetermined
        )
    }
}
