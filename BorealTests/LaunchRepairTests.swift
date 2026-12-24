import Foundation
import Testing
@testable import Boreal

struct LaunchRepairTests {
    @Test func namesTheMissingComponentAndInstallsIt() async throws {
        let diagnosis = await LaunchFailureAnalyzer().analyze(LaunchFailureInput(
            exitCode: 53,
            stderr: "0024:err:module:import_dll Library MSVCP140.dll (which is needed by L\"C:\\\\game.exe\") not found"
        ))
        #expect(diagnosis.category == .missingDependency)
        let dependency = try #require(diagnosis.dependency)
        #expect(LaunchRepair.suggestion(for: context(diagnosis)) == .installDependencies([dependency]))
    }

    @Test func offersAVXOnlyWhileItIsOff() {
        let crash = diagnosis(.applicationCrash, actions: [.init(kind: .enableAVX, title: "AVX")])
        #expect(LaunchRepair.suggestion(for: context(crash)) == .enableAVX)
        #expect(LaunchRepair.suggestion(for: context(crash, profile: WineCompatibilityProfile(advertisesAVX: true))) == nil)
        #expect(LaunchRepair.suggestion(for: context(diagnosis(.applicationCrash))) == nil)
    }

    @Test func changesTheRendererToOneThatHasNotFailed() {
        let failure = diagnosis(.graphicsInitialization)
        let manual = WineCompatibilityProfile(graphicsBackend: .dxmt)
        #expect(LaunchRepair.suggestion(for: context(failure, profile: manual)) == .changeGraphicsBackend(.automatic))
        #expect(LaunchRepair.suggestion(for: context(failure, available: [.dxmt, .dxvk], failed: [.dxmt])) == .changeGraphicsBackend(.dxvk))
        #expect(LaunchRepair.suggestion(for: context(failure, available: [.dxmt], failed: [.dxmt])) == nil)
        #expect(LaunchRepair.suggestion(for: context(failure, fixed: true, available: [.dxvk])) == nil)
    }

    @Test func neverRebuildsTheSharedSteamEnvironment() {
        let failure = diagnosis(.corruptedPrefix)
        #expect(LaunchRepair.suggestion(for: context(failure)) == .rebuildEnvironment)
        #expect(LaunchRepair.suggestion(for: context(failure, sharedSteam: true)) == nil)
    }

    @Test(arguments: [LaunchFailureCategory.antiCheatSuspected, .missingExecutable, .providerFailure, .unknown])
    func offersNothingForCausesOutsideBoreal(category: LaunchFailureCategory) {
        #expect(LaunchRepair.suggestion(for: context(diagnosis(category))) == nil)
        #expect(!category.playerAdvice.isEmpty)
    }

    private func diagnosis(_ category: LaunchFailureCategory, actions: [DiagnosticAction] = []) -> LaunchFailureDiagnosis {
        LaunchFailureDiagnosis(category: category, confidence: .high, summary: "", evidence: [], suggestedActions: actions)
    }

    private func context(
        _ diagnosis: LaunchFailureDiagnosis,
        profile: WineCompatibilityProfile = WineCompatibilityProfile(),
        sharedSteam: Bool = false,
        fixed: Bool = false,
        available: [GraphicsBackend] = [],
        failed: Set<GraphicsBackend> = []
    ) -> LaunchRepair.Context {
        LaunchRepair.Context(
            diagnosis: diagnosis, profile: profile, usesSharedSteamEnvironment: sharedSteam, hasFixedBackend: fixed,
            availableBackends: available, failedBackends: failed, missingDependencies: []
        )
    }
}

struct WinetricksReleaseTests {
    @Test func pointsAtOneReleasedVersion() {
        #expect(WinetricksRelease.url.absoluteString.contains("/\(WinetricksRelease.version)/"))
        #expect(!WinetricksRelease.url.absoluteString.contains("master"))
        #expect(WinetricksRelease.sha256.count == 64)
    }
}
