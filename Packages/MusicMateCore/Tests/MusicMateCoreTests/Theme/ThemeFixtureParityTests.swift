import Foundation
import Testing
@testable import MusicMateCore

private typealias S = ThemeTestSupport

/// 与 Python 参考实现（tools/themekit.py）对齐：ThemeSpec/fixtures/expected.json 里 manifest 层面的夹具。
struct ThemeFixtureParityTests {
    struct Expected: Decodable {
        struct Fixture: Decodable {
            let file: String
            let result: String
            let errorCodes: [String]
            let warningCodes: [String]
            let committed: Bool
        }

        let appVersion: String
        let manifestSchemaVersion: Int
        let fixtures: [Fixture]
    }

    /// 只看 manifest.json 就能得出结果的夹具（本任务）。
    static let manifestLevel = [
        "valid-noir.mtheme",
        "valid-wrapped-folder.mtheme",
        "warn-low-contrast.mtheme",
        "warn-unknown-icon-id.mtheme",
        "warn-unknown-layout.mtheme",
        "err-schema-v2.mtheme",
        "err-min-app-version.mtheme",
        "err-embedded-url.mtheme",
        "err-reserved-id.mtheme",
        "err-manifest-invalid.mtheme",
        "err-missing-required-token.mtheme",
        "err-invalid-token.mtheme",
    ]

    static let fixturesDirectory = ThemeTestSupport.repoRoot.appending(path: "ThemeSpec/fixtures")

    static func expected() throws -> Expected {
        let data = try Data(contentsOf: fixturesDirectory.appending(path: "expected.json"))
        return try JSONDecoder().decode(Expected.self, from: data)
    }

    /// 全部 25 个夹具（含包级的）由 ThemePackageFixtureTests 走完整的包级检查；这里只核对 manifest 层面。
    @Test func manifestLevelListIsSubsetOfFixtures() throws {
        let expected = try Self.expected()
        #expect(expected.manifestSchemaVersion == ThemeManifest.supportedSchemaVersion)
        let all = Set(expected.fixtures.map(\.file))
        #expect(all.count == expected.fixtures.count)
        #expect(Set(Self.manifestLevel).isSubset(of: all))
        #expect(Set(ThemePackageFixtureTests.fixtures) == all)
    }

    @Test(arguments: manifestLevel)
    func manifestLevelFixtureMatchesPython(_ file: String) throws {
        let expected = try Self.expected()
        let fixture = try #require(expected.fixtures.first { $0.file == file })
        let appVersion = try #require(SemanticVersion(expected.appVersion))
        let data = try S.manifestData(inArchive: Self.fixturesDirectory.appending(path: file))

        // 完整诊断（含可读性）：错误码集合、App 会报的警告码集合与 Python 相同
        let diagnosis = ThemeManifestParser.diagnose(data, appVersion: appVersion)
        #expect(Set(diagnosis.errors.map(\.code.rawValue)) == Set(fixture.errorCodes))
        let appWarnings = diagnosis.warnings.map(\.code).filter { !$0.isToolOnly }
        #expect(Set(appWarnings.map(\.rawValue)) == Set(fixture.warningCodes))
        #expect(diagnosis.warnings.allSatisfy { !$0.code.isToolOnly })

        // 公开 API：parse 抛出第一个错误；成功时 parse + checkReadability 的警告与 Python 相同
        do throws(ThemeImportError) {
            let parsed = try ThemeManifestParser.parse(data, appVersion: appVersion)
            #expect(fixture.errorCodes.isEmpty)
            let report = ThemeValidator.checkReadability(parsed.manifest)
            let codes = Set((parsed.warnings + report.warnings).map(\.code.rawValue))
            #expect(codes == Set(fixture.warningCodes))
            #expect(report.isFullyReadable == !fixture.warningCodes.contains("contrastFallback"))
        } catch {
            #expect([error.code.rawValue] == fixture.errorCodes)
        }
    }

    /// README 第 5.3 节的示例表就是这个夹具的回退结果。
    @Test func lowContrastFixtureMatchesReadmeExample() throws {
        let data = try S.manifestData(inArchive: Self.fixturesDirectory.appending(path: "warn-low-contrast.mtheme"))
        let diagnosis = ThemeManifestParser.diagnose(data, appVersion: S.appVersion)
        #expect(diagnosis.errors.isEmpty)

        struct Row: Equatable {
            let mode: ThemeColorMode
            let role: ThemeColorRole
            let from: String
            let before: [String]
            let to: String
            let after: String
        }
        func format(_ value: Double) -> String { String(format: "%.2f", value) }
        let rows = diagnosis.fallbacks.map { fallback in
            Row(
                mode: fallback.mode,
                role: fallback.role,
                from: fallback.originalColor.hexString,
                before: fallback.failedPairs.map { format($0.ratio) },
                to: fallback.newColor.hexString,
                after: format(fallback.minRatioAfter)
            )
        }
        #expect(rows == [
            Row(mode: .light, role: .textPrimary, from: "#C8C8C8", before: ["1.52", "1.67"], to: "#000000", after: "19.09"),
            Row(mode: .light, role: .textSecondary, from: "#D0D0D0", before: ["1.40", "1.54"], to: "#6C6C70", after: "4.75"),
            Row(mode: .light, role: .accent, from: "#FFD84D", before: ["1.26"], to: "#5856D6", after: "5.14"),
            Row(mode: .dark, role: .textPrimary, from: "#3A3A3A", before: ["1.62", "1.47"], to: "#FFFFFF", after: "16.67"),
            Row(mode: .dark, role: .textSecondary, from: "#333333", before: ["1.46", "1.32"], to: "#AEAEB2", after: "7.54"),
            Row(mode: .dark, role: .accent, from: "#2B2B6B", before: ["1.46"], to: "#7D7AFF", after: "5.35"),
        ])
        #expect(diagnosis.fallbacks.allSatisfy { $0.method == .defaultTheme && $0.resolved })

        // 警告文案与 themekit 逐字一致（深色值来自 darkTokens）
        let contrast = diagnosis.warnings.filter { $0.code == .contrastFallback }
        #expect(contrast.count == 6)
        #expect(contrast.first == ThemeWarning(
            code: .contrastFallback,
            path: "tokens.textPrimary",
            detail: "浅色模式 textPrimary #C8C8C8 与 background 1.52:1（要求 ≥ 4.5），与 surface 1.67:1（要求 ≥ 4.5），App 会回退为 #000000（默认主题同模式的值），回退后最低对比度 19.09:1。"
        ))
        #expect(contrast.last == ThemeWarning(
            code: .contrastFallback,
            path: "darkTokens.accent",
            detail: "深色模式 accent #2B2B6B（darkTokens） 与 background 1.46:1（要求 ≥ 3.0），App 会回退为 #7D7AFF（默认主题同模式的值），回退后最低对比度 5.35:1。"
        ))

        // 公开的 checkReadability 得到同样的回退与警告
        let parsed = try ThemeManifestParser.parse(data, appVersion: S.appVersion)
        let report = ThemeValidator.checkReadability(parsed.manifest)
        #expect(report.fallbacks == diagnosis.fallbacks)
        #expect(report.warnings == contrast)
    }
}

/// 规范文档里的示例 manifest。
struct ThemeSpecExampleTests {
    @Test(arguments: [
        "ThemeSpec/examples/Noir/manifest.json",
        "ThemeSpec/examples/Vinyl/manifest.json",
        "ThemeSpec/templates/manifest.template.json",
    ])
    func examplesHaveNoErrorsOrWarnings(_ path: String) throws {
        let data = try S.readRepoFile(path)
        let diagnosis = ThemeManifestParser.diagnose(data, appVersion: S.appVersion)
        #expect(diagnosis.errors.isEmpty)
        #expect(diagnosis.warnings.isEmpty)
        #expect(diagnosis.fallbacks.isEmpty)
        let parsed = try ThemeManifestParser.parse(data, appVersion: S.appVersion)
        #expect(parsed.warnings.isEmpty)
        #expect(ThemeValidator.checkReadability(parsed.manifest).isFullyReadable)
    }

    /// PRD 6.1 节的示例：扁平 tokens + appearance dark。
    @Test func parsesPRDExample() throws {
        let prd = try String(
            contentsOf: S.repoRoot.appending(path: "Apple Music 自定义播放器｜PRD v1.1.md"),
            encoding: .utf8
        )
        let marker = try #require(prd.range(of: "\"com.example.theme.noir\""))
        let start = try #require(prd.range(of: "```json", options: .backwards, range: prd.startIndex..<marker.lowerBound))
        let end = try #require(prd.range(of: "```", range: marker.upperBound..<prd.endIndex))
        let json = String(prd[start.upperBound..<end.lowerBound])

        let diagnosis = S.diagnose(json)
        #expect(diagnosis.errors.isEmpty)
        #expect(diagnosis.warnings.isEmpty)

        let manifest = try ThemeManifestParser.parse(Data(json.utf8), appVersion: S.appVersion).manifest
        #expect(manifest.id == "com.example.theme.noir")
        #expect(manifest.name == "Noir")
        #expect(manifest.version == SemanticVersion(major: 1, minor: 0, patch: 0))
        #expect(manifest.minAppVersion == SemanticVersion(major: 1, minor: 0, patch: 0))
        #expect(manifest.layoutId == .classic)
        #expect(manifest.appearance == .dark)
        #expect(manifest.lightColors == nil)
        #expect(manifest.declaredColors(for: .light) == nil)
        #expect(manifest.darkColors == S.colors([
            .background: "#0E1016",
            .surface: "#1C202B",
            .textPrimary: "#FFFFFF",
            .textSecondary: "#A7AFC1",
            .accent: "#C7A56C",
        ]))
        #expect(manifest.shape == ShapeTokens(cornerRadius: 18, artworkRadius: 14))
        #expect(manifest.typography == .default)
        #expect(manifest.motion == MotionTokens(preset: .subtle))
        #expect(manifest.assets == ThemeAssets(
            background: ThemeImageRef(source: .packageFile("assets/background.webp"), focus: ThemeFocusPoint(x: 0.5, y: 0.4)),
            preview: .packageFile("assets/preview.webp")
        ))
        #expect(manifest.suggestedAppIconId == "noir")
        #expect(manifest.presetAppIconId == "noir")
        #expect(!manifest.dynamicArtworkColors)
    }
}

/// 代码里的文案、默认颜色与 ThemeSpec/README.md 保持一致。
struct ThemeSpecReadmeConsistencyTests {
    static func readme() throws -> String {
        try String(contentsOf: S.repoRoot.appending(path: "ThemeSpec/README.md"), encoding: .utf8)
    }

    /// 某一节（到下一个二级标题为止）里的表格行，拆成单元格。
    static func tableRows(_ text: String, section heading: String) -> [[String]] {
        let lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.hasPrefix(heading) }) else { return [] }
        var rows: [[String]] = []
        for line in lines[(start + 1)...] {
            if line.hasPrefix("## ") {
                break
            }
            guard line.hasPrefix("|") else { continue }
            let cells = line.split(separator: "|", omittingEmptySubsequences: false)
                .dropFirst()
                .dropLast()
                .map { $0.trimmingCharacters(in: .whitespaces) }
            rows.append(Array(cells))
        }
        return rows
    }

    static func unquote(_ cell: String) -> String {
        cell.trimmingCharacters(in: CharacterSet(charactersIn: "`"))
    }

    @Test func errorMessagesMatchSection14() throws {
        let rows = Self.tableRows(try Self.readme(), section: "## 14.").filter { $0.first?.hasPrefix("`") == true }
        #expect(rows.count == ThemeErrorCode.allCases.count)
        for row in rows {
            let code = try #require(ThemeErrorCode(rawValue: Self.unquote(row[0])), "未知错误码 \(row[0])")
            #expect(code.message == row[2], "\(code.rawValue)")
        }
        #expect(Set(rows.map { Self.unquote($0[0]) }) == Set(ThemeErrorCode.allCases.map(\.rawValue)))
    }

    @Test func warningMessagesMatchSection15() throws {
        let rows = Self.tableRows(try Self.readme(), section: "## 15.").filter { $0.first?.hasPrefix("`") == true }
        #expect(rows.count == ThemeWarningCode.allCases.count)
        for row in rows {
            let code = try #require(ThemeWarningCode(rawValue: Self.unquote(row[0])), "未知警告码 \(row[0])")
            #expect(code.message == row[1], "\(code.rawValue)")
            #expect(code.isToolOnly == (row[2] == "仅工具"), "\(code.rawValue)")
        }
    }

    @Test func defaultThemeMatchesAppendixA() throws {
        let rows = Self.tableRows(try Self.readme(), section: "## 附录 A")
            .filter { $0.count == 3 && ThemeColorRole(rawValue: $0[0]) != nil }
        #expect(rows.count == ThemeColorRole.allCases.count)
        for row in rows {
            let role = try #require(ThemeColorRole(rawValue: row[0]))
            #expect(DefaultTheme.lightColors[role].hexString == Self.unquote(row[1]), "light \(role.rawValue)")
            #expect(DefaultTheme.darkColors[role].hexString == Self.unquote(row[2]), "dark \(role.rawValue)")
        }
    }
}
