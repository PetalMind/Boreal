import Foundation
import Testing
@testable import Boreal

@MainActor
struct ModLibraryTests {
    @Test func filterCountsMatchTheListEachFilterLeaves() {
        let snapshot = ModLibrarySnapshot(state: state([
            mod("Alpha", 0, path: "a.esp"),
            mod("Beta", 1, path: "shared.dds"),
            mod("Gamma", 2, path: "shared.dds", type: .config),
            mod("Delta", 3, enabled: false, path: "d.esp"),
        ]))
        var query = ModLibraryQuery()

        #expect(ModLibraryFilter.allCases.map { snapshot.count(of: $0, in: query) } == [4, 3, 1, 2])
        query.filter = .conflicts
        #expect(snapshot.mods(matching: query).map(\.name) == ["Beta", "Gamma"])
        query.contentType = .config
        #expect(snapshot.mods(matching: query).map(\.name) == ["Gamma"])
        #expect(snapshot.count(of: .all, in: query) == 1)
        #expect(snapshot.contentTypes == [.config, .skyrimData])
        #expect(snapshot.conflictedModCount == 2)
    }

    @Test func searchAndSortingWorkTogether() {
        let snapshot = ModLibrarySnapshot(state: state([
            mod("Mod 10", 0, path: "1"), mod("Mod 2", 1, path: "2"), mod("Other", 2, path: "3"),
        ]))

        #expect(snapshot.mods(matching: ModLibraryQuery(text: " mod ", sort: .name)).prefix(2).map(\.name) == ["Mod 2", "Mod 10"])
        #expect(snapshot.mods(matching: ModLibraryQuery(sort: .recentlyInstalled)).map(\.name) == ["Other", "Mod 2", "Mod 10"])
    }

    @Test func droppingInAFilteredListUsesPositionsOfTheWholeProfile() {
        let mods = (0..<5).map { mod("M\($0)", $0, path: "\($0)") }
        let snapshot = ModLibrarySnapshot(state: state(mods))
        let visible = [mods[1], mods[3], mods[4]]

        let up = ModPriorityMove(moving: [mods[4].id], to: 1, among: visible, in: snapshot)
        #expect(up?.offsets == IndexSet(integer: 4))
        #expect(up?.destination == 3)
        #expect(ModPriorityMove(moving: [mods[1].id], to: 3, among: visible, in: snapshot)?.destination == 5)
        // A hidden mod, an impossible position and nothing at all.
        #expect(ModPriorityMove(moving: [mods[0].id], to: 0, among: visible, in: snapshot) == nil)
        #expect(ModPriorityMove(moving: [mods[1].id], to: 4, among: visible, in: snapshot) == nil)
        #expect(ModPriorityMove(moving: [], to: 0, among: visible, in: snapshot) == nil)
    }

    @Test func stepsStopAtTheEndsOfTheProfile() {
        let mods = (0..<3).map { mod("M\($0)", $0, path: "\($0)") }
        let snapshot = ModLibrarySnapshot(state: state(mods))

        #expect(ModPriorityMove(.up, for: mods[0], in: snapshot) == nil)
        #expect(ModPriorityMove(.first, for: mods[0], in: snapshot) == nil)
        #expect(ModPriorityMove(.down, for: mods[2], in: snapshot) == nil)
        #expect(ModPriorityMove(.down, for: mods[0], in: snapshot)?.destination == 2)
        #expect(ModPriorityMove(.up, for: mods[2], in: snapshot)?.destination == 1)
        #expect(ModPriorityMove(.last, for: mods[1], in: snapshot)?.destination == 3)
    }

    @Test func externalModsMoveOnlyInTheWitcher3() {
        let external = mod("External", 0, path: "e", source: .external)
        let mods = [external, mod("Own", 1, path: "o")]

        #expect(ModPriorityMove(.down, for: external, in: ModLibrarySnapshot(state: state(mods))) == nil)
        #expect(ModPriorityMove(.down, for: external, in: ModLibrarySnapshot(state: state(mods, adapter: .witcher3))) != nil)
    }

    @Test func deploymentStatusPutsProblemsBeforeWaitingChanges() {
        let changed = ModLibrarySnapshot(state: state([mod("Alpha", 0, path: "a")]))
        let empty = ModLibrarySnapshot(state: state([]))

        #expect(ModDeploymentStatus(snapshot: changed, health: health()) == .pending)
        #expect(ModDeploymentStatus(snapshot: changed, health: health(externalChanges: ["a"])) == .problem)
        #expect(ModDeploymentStatus(snapshot: empty, health: nil) == .checking)
        #expect(ModDeploymentStatus(snapshot: empty, health: health()) == .empty)
    }

    // MARK: Fixtures

    private func mod(
        _ name: String,
        _ priority: Int,
        enabled: Bool = true,
        path: String,
        type: ModContentType = .skyrimData,
        source: ModInstallationSource = .boreal
    ) -> InstalledMod {
        InstalledMod(
            name: name,
            enabled: enabled,
            priority: priority,
            stagingRelativePath: name,
            installedAt: Date(timeIntervalSince1970: Double(priority)),
            files: [ModFile(relativePath: path, sha256: name, size: 1)],
            plugins: [],
            contentType: type,
            installationSource: source
        )
    }

    private func state(_ mods: [InstalledMod], adapter: ModGameAdapter = .skyrimSpecialEdition) -> ModGameState {
        ModGameState(
            gameID: UUID(),
            profileID: "default",
            profileName: "Default",
            mods: mods,
            plugins: [],
            deployment: ModDeploymentManifest(gameID: UUID(), deployedAt: nil, profileFingerprint: nil, files: [:]),
            adapter: adapter
        )
    }

    private func health(externalChanges: [String] = []) -> ModDeploymentHealth {
        ModDeploymentHealth(
            deployedModCount: 0,
            managedFileCount: 0,
            pluginsSynchronized: true,
            vanillaFilesProtected: true,
            externalChanges: externalChanges,
            validation: ModValidationReport.make(mods: [], plugins: []),
            pendingChanges: false,
            lastDeployment: nil
        )
    }
}
