import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

@MainActor
private struct InviteHarness {
    let store: JSONFileStore
    let recorder: ListeningRecorder
    let personalization: PersonalizationSettings

    init(logAvailable: Bool = true, preferences: AppPreferences? = nil) {
        let root = URL.temporaryDirectory
            .appending(path: "PersonalizationInviteTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = JSONFileStore(directory: root.appending(path: "Store", directoryHint: .isDirectory))
        if let preferences { try? store.save(preferences, forKey: .preferences) }
        self.store = store
        recorder = ListeningRecorder(
            logStore: logAvailable ? ListeningLogStore(directory: root.appending(path: "ListeningLog", directoryHint: .isDirectory)) : nil,
            store: store,
            log: AppLog()
        )
        personalization = PersonalizationSettings(store: store, log: AppLog())
    }

    /// 老用户：已完成引导、还没询问过。
    static var onboarded: AppPreferences {
        var preferences = AppPreferences.default
        preferences.hasCompletedOnboarding = true
        return preferences
    }

    func makeInvite(ignoresStoredFlag: Bool = false) -> PersonalizationInvite {
        PersonalizationInvite(
            recorder: recorder,
            personalization: personalization,
            store: store,
            log: AppLog(),
            ignoresStoredFlag: ignoresStoredFlag
        )
    }

    var stored: AppPreferences? { store.load(AppPreferences.self, forKey: .preferences) }
}

private func shouldPresent(
    onboarded: Bool = true,
    shown: Bool = false,
    unitTests: Bool = false,
    override: PersonalizationInvitePolicy.LaunchOverride = .none
) -> Bool {
    PersonalizationInvitePolicy.shouldPresent(
        hasCompletedOnboarding: onboarded,
        hasShownInvite: shown,
        isRunningUnitTests: unitTests,
        launchOverride: override
    )
}

@MainActor
struct PersonalizationInvitePolicyTests {
    @Test func presentsAfterOnboardingUntilShownOutsideUnitTests() {
        #expect(shouldPresent())
        #expect(!shouldPresent(onboarded: false))
        #expect(!shouldPresent(shown: true))
        #expect(!shouldPresent(unitTests: true))
    }

    @Test func demoScreenArgumentsSuppressOrForce() {
        typealias Override = PersonalizationInvitePolicy.LaunchOverride
        #expect(Override(arguments: ["MusicMate"]) == .none)
        #expect(Override(arguments: ["MusicMate", "-MMDemoScreen"]) == .none)
        #expect(Override(arguments: ["MusicMate", "-MMDemoScreen", "main"]) == .suppressed)
        #expect(Override(arguments: ["MusicMate", "-MMDemoScreen", "personalizationInvite"]) == .forced)
        // 其他钩子：条件都满足也不弹。
        #expect(!shouldPresent(override: .suppressed))
        // 强制：不看引导与测试宿主；本次运行选过就不再弹。
        #expect(shouldPresent(onboarded: false, unitTests: true, override: .forced))
        #expect(!shouldPresent(shown: true, override: .forced))
    }

    #if DEBUG_PANEL
    @Test func demoScreenHookUsesSameArgumentAndValue() {
        #expect(PersonalizationInvitePolicy.LaunchOverride.demoScreenArgument == ThemeDemoScreen.argument)
        #expect(AppDemoScreen.parse(PersonalizationInvitePolicy.LaunchOverride.demoScreenValue) == .personalizationInvite)
    }
    #endif

    @Test func waitsWhileAnotherPresentationIsShown() {
        #expect(PersonalizationInvitePolicy.canPresentNow(isNowPlayingPresented: false, isSubscriptionOfferPresented: false, isThemeImportActive: false))
        #expect(!PersonalizationInvitePolicy.canPresentNow(isNowPlayingPresented: true, isSubscriptionOfferPresented: false, isThemeImportActive: false))
        #expect(!PersonalizationInvitePolicy.canPresentNow(isNowPlayingPresented: false, isSubscriptionOfferPresented: true, isThemeImportActive: false))
        #expect(!PersonalizationInvitePolicy.canPresentNow(isNowPlayingPresented: false, isSubscriptionOfferPresented: false, isThemeImportActive: true))
    }
}

@MainActor
struct PersonalizationInviteTests {
    @Test func acceptTurnsOnBothAndMarksShown() throws {
        let harness = InviteHarness(preferences: InviteHarness.onboarded)
        let invite = harness.makeInvite()
        #expect(!invite.hasShown)
        #expect(invite.canEnableListeningLog)

        invite.accept()

        #expect(invite.hasShown)
        #expect(harness.recorder.isEnabled)
        #expect(harness.personalization.recommendationSignalsEnabled)
        let stored = try #require(harness.stored)
        #expect(stored.listeningLogEnabled)
        #expect(stored.recommendationSignalsEnabled)
        #expect(stored.hasShownPersonalizationInvite)
        #expect(!stored.showsListeningLogInvite)
        // 只改各自那一项，不覆盖别处写的偏好。
        #expect(stored.hasCompletedOnboarding)
    }

    @Test func declineKeepsBothOffAndRetiresListeningLogInvite() throws {
        let harness = InviteHarness(preferences: InviteHarness.onboarded)
        #expect(ListeningLogInvite(recorder: harness.recorder, store: harness.store, log: AppLog()).isVisible)

        harness.makeInvite().decline()

        #expect(!harness.recorder.isEnabled)
        #expect(!harness.personalization.recommendationSignalsEnabled)
        let stored = try #require(harness.stored)
        #expect(!stored.listeningLogEnabled)
        #expect(!stored.recommendationSignalsEnabled)
        #expect(stored.hasShownPersonalizationInvite)
        #expect(!stored.showsListeningLogInvite)
        #expect(stored.hasCompletedOnboarding)
        // 设置页 / “为你推荐”之后新建的邀请卡状态读到已邀请，不再显示。
        #expect(!ListeningLogInvite(recorder: harness.recorder, store: harness.store, log: AppLog()).isVisible)
    }

    @Test func acceptWithoutLogDirectoryOnlyTurnsOnSignals() throws {
        let harness = InviteHarness(logAvailable: false, preferences: InviteHarness.onboarded)
        let invite = harness.makeInvite()
        #expect(!invite.canEnableListeningLog)

        invite.accept()

        #expect(!harness.recorder.isEnabled)
        #expect(harness.personalization.recommendationSignalsEnabled)
        let stored = try #require(harness.stored)
        #expect(!stored.listeningLogEnabled)
        #expect(stored.recommendationSignalsEnabled)
        #expect(stored.hasShownPersonalizationInvite)
    }

    @Test func persistedFlagStopsLaterLaunches() {
        let harness = InviteHarness(preferences: InviteHarness.onboarded)
        let firstLaunch = harness.makeInvite()
        #expect(shouldPresent(onboarded: AppRouter(store: harness.store, log: AppLog()).hasCompletedOnboarding, shown: firstLaunch.hasShown))

        firstLaunch.decline()
        #expect(!shouldPresent(shown: firstLaunch.hasShown))

        let nextLaunch = harness.makeInvite()
        #expect(nextLaunch.hasShown)
        #expect(!shouldPresent(onboarded: AppRouter(store: harness.store, log: AppLog()).hasCompletedOnboarding, shown: nextLaunch.hasShown))
    }

    @Test func freshInstallPresentsInSameRunOnceOnboardingCompletes() throws {
        let harness = InviteHarness()
        let router = AppRouter(store: harness.store, log: AppLog())
        let invite = harness.makeInvite()
        #expect(!shouldPresent(onboarded: router.hasCompletedOnboarding, shown: invite.hasShown))

        router.completeOnboarding()
        #expect(shouldPresent(onboarded: router.hasCompletedOnboarding, shown: invite.hasShown))

        invite.accept()
        let stored = try #require(harness.stored)
        #expect(stored.hasCompletedOnboarding && stored.hasShownPersonalizationInvite && stored.listeningLogEnabled)
    }

    @Test func screenshotHookIgnoresStoredFlagWithoutWriting() {
        var preferences = InviteHarness.onboarded
        preferences.hasShownPersonalizationInvite = true
        let harness = InviteHarness(preferences: preferences)

        let invite = harness.makeInvite(ignoresStoredFlag: true)

        #expect(!invite.hasShown)
        #expect(shouldPresent(shown: invite.hasShown, override: .forced))
        #expect(harness.stored?.hasShownPersonalizationInvite == true)
    }
}
