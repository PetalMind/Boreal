import Foundation
import Testing
@testable import Boreal

struct LibraryPersistenceTests {
    @Test func unreadableRecordIsSkippedAndTheOriginalFileKept() throws {
        let layout = try makeLayout()
        defer { try? FileManager.default.removeItem(at: layout.rootURL) }
        try LibraryRepository(layout: layout).save(snapshot(["Good", "Bad"], layout: layout), revision: 1)
        var root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: layout.libraryURL)) as? [String: Any])
        var games = try #require(root["games"] as? [[String: Any]])
        let bad = try #require(games.firstIndex { "\($0)".contains("Bad") })
        games[bad] = ["id": "not a game"]
        root["games"] = games
        let damaged = try JSONSerialization.data(withJSONObject: root)
        try damaged.write(to: layout.libraryURL)

        let (state, report) = BorealStorageLoader.loadLayered(from: layout)

        #expect(state?.storeGames.map(\.name) == ["Good"])
        #expect(report.droppedRecordCount == 1)
        #expect(!report.isComplete && !report.mustNotOverwrite)
        let copy = try #require(report.preservedCopies.first)
        #expect(try Data(contentsOf: copy) == damaged)
    }

    @Test func damagedLibraryFallsBackToTheLastGoodOne() throws {
        let layout = try makeLayout()
        defer { try? FileManager.default.removeItem(at: layout.rootURL) }
        #expect(BorealStorageLoader.loadLayered(from: layout).state == nil)
        #expect(BorealStorageLoader.loadLayered(from: layout).report.isComplete)
        try LibraryRepository(layout: layout).save(snapshot(["Game"], layout: layout), revision: 1)
        #expect(BorealStorageLoader.loadLayered(from: layout).report.isComplete)
        try Data("{\"schemaVersion\":".utf8).write(to: layout.libraryURL)

        let (state, report) = BorealStorageLoader.loadLayered(from: layout)

        #expect(state?.storeGames.map(\.name) == ["Game"])
        #expect(report.usedPreviousLibrary)
        #expect(report.unreadableFiles == ["library.json"])
    }

    @Test func libraryOfANewerVersionIsNeverOverwritten() throws {
        let layout = try makeLayout()
        defer { try? FileManager.default.removeItem(at: layout.rootURL) }
        try FileManager.default.createDirectory(at: layout.libraryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"schemaVersion":9999,"games":"new format"}"#.utf8).write(to: layout.libraryURL)
        let (state, report) = BorealStorageLoader.loadLayered(from: layout)
        #expect(state == nil)
        #expect(report.isFromNewerVersion && report.mustNotOverwrite)
    }

    @Test func lateSnapshotDoesNotReplaceANewerOne() throws {
        let layout = try makeLayout()
        defer { try? FileManager.default.removeItem(at: layout.rootURL) }
        let repository = LibraryRepository(layout: layout)
        #expect(try repository.save(snapshot(["New"], layout: layout), revision: 2))
        #expect(try !repository.save(snapshot(["Old"], layout: layout), revision: 1))
        #expect(BorealStorageLoader.loadLayered(from: layout).state?.storeGames.map(\.name) == ["New"])
    }

    @Test func damagedGameSettingsKeepTheReadableOnes() async throws {
        let layout = try makeLayout()
        defer { try? FileManager.default.removeItem(at: layout.rootURL) }
        let id = UUID()
        var configuration = GameAdvancedConfiguration(applicationID: id)
        configuration.manualSavePaths = ["drive_c/Saves"]
        try await GameAdvancedConfigurationStore(applicationSupportURL: layout.rootURL).save(configuration)
        let url = layout.rootURL.appending(path: "Library/game-configurations.json")
        var values = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [Any])
        values.insert("damaged", at: 0)
        try JSONSerialization.data(withJSONObject: values).write(to: url)

        let store = GameAdvancedConfigurationStore(applicationSupportURL: layout.rootURL)
        #expect(await store.configuration(for: id).manualSavePaths == ["drive_c/Saves"])
        let files = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        #expect(files.contains { $0.hasPrefix("game-configurations.unreadable-") })
    }

    @MainActor
    @Test func unreadableStoreFileIsPreservedAndReported() throws {
        let layout = try makeLayout()
        defer { try? FileManager.default.removeItem(at: layout.rootURL) }
        let url = layout.rootURL.appending(path: "library.json")
        try Data("not json".utf8).write(to: url)
        let store = BorealStore(storageURL: url, services: services(layout))
        #expect(store.presentedIssue?.title == String(localized: "Part of your Library couldn’t be read", table: "Errors"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: layout.rootURL.path).contains { $0.hasPrefix("library.unreadable-") })
    }

    @MainActor
    @Test func changesMadeDuringALibraryImportSurvive() async throws {
        let layout = try makeLayout()
        defer { try? FileManager.default.removeItem(at: layout.rootURL) }
        let game = StoreLibraryGame(provider: .epic, externalID: "app", name: "Game", supportsWindows: true)
        let url = layout.rootURL.appending(path: "library.json")
        try JSONEncoder().encode(TestPersistedState(applications: [], environments: [], storeGames: [game])).write(to: url)
        let gate = ImportGate()
        let store = BorealStore(storageURL: url, services: services(layout, compatibility: gate))

        store.syncEpicLibrary()
        await gate.waitUntilRequested()
        store.storeGames[0].playtimeMinutes = 90
        await gate.open()
        for _ in 0..<200 where store.isLibrarySyncing(.epic) { try await Task.sleep(for: .milliseconds(10)) }

        #expect(store.storeGames.count == 1)
        #expect(store.storeGames.first?.id == game.id)
        #expect(store.storeGames.first?.playtimeMinutes == 90)
    }

    private func makeLayout() throws -> BorealStorageLayout {
        let root = FileManager.default.temporaryDirectory.appending(path: "boreal-library-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return BorealStorageLayout(applicationSupportURL: root)
    }

    private func snapshot(_ names: [String], layout: BorealStorageLayout) -> BorealStorageSnapshot {
        BorealStorageSnapshot(
            applications: [],
            storeGames: names.map { StoreLibraryGame(provider: .steam, externalID: $0, name: $0) },
            favoriteKeys: [], storeDownloads: [:], lastAutomaticLibraryRefreshAt: nil, layout: layout
        )
    }

    @MainActor
    private func services(
        _ layout: BorealStorageLayout, compatibility: any CommunityCompatibilityLoading = ImportGate()
    ) -> BorealServices {
        BorealServices(
            runtimeManager: TestRuntimeManager(runtime: TestRuntime.make(root: layout.rootURL)),
            environmentManager: UnusedEnvironmentManager(),
            processRunner: RecoveryProcessRunner(),
            installer: UnusedInstaller(),
            steamLibrary: SteamLibraryService(),
            steamWindows: UnusedSteamWindows(),
            epicLibrary: OneGameEpicLibrary(),
            gogLibrary: UnusedGOGLibrary(),
            communityCompatibility: compatibility,
            applicationSupportURL: layout.rootURL
        )
    }
}

/// Holds an import at the point where it waits for compatibility data.
private actor ImportGate: CommunityCompatibilityLoading {
    private var isOpen = false
    private var isRequested = false

    func profile(for game: StoreLibraryGame) async -> CommunityCompatibility? {
        isRequested = true
        while !isOpen { try? await Task.sleep(for: .milliseconds(5)) }
        return nil
    }
    func waitUntilRequested() async { while !isRequested { try? await Task.sleep(for: .milliseconds(5)) } }
    func open() { isOpen = true }
}

private struct OneGameEpicLibrary: EpicLibraryProviding {
    func connectionState() async -> EpicConnectionState { .connected(displayName: nil) }
    func prepareSupport() async throws {}
    func authenticate(authorizationCode: String) async throws -> String? { nil }
    func loadLibrary() async throws -> [StoreLibraryGame] {
        [StoreLibraryGame(provider: .epic, externalID: "app", name: "Game", supportsWindows: true)]
    }
    func install(appID: String, progress: @escaping @Sendable (StoreGameOperationProgress) async -> Void) async throws {}
    func launchPlan(appID: String, runtime: InstalledRuntime, environment: ManagedBorealEnvironment) async throws -> WindowsLaunchPlan { throw CocoaError(.featureUnsupported) }
    func disconnect() async throws {}
}
