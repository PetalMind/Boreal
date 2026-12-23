import AppKit
import Foundation
import Observation
import os

private actor StoreSizeEstimateGate {
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = limit }

    func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty {
            active = max(0, active - 1)
        } else {
            waiters.removeFirst().resume()
        }
    }
}

@MainActor
@Observable
final class BorealStore {
    private struct GOGAdditionalContentInstallTarget: Sendable {
        let appID: String
        let gameName: String
        let installationRoot: URL
    }

    private struct ActivePlaySession {
        var sessionID: UUID
        var checkpointInstant: ContinuousClock.Instant
    }
    private struct PersistedState: Codable {
        var applications: [WindowsApplication]
        var environments: [WindowsEnvironment]
        var storeGames: [StoreLibraryGame]?
        var storeDownloads: [String: StoreDownloadRecord]?
        var favoriteKeys: [String]?
        var lastAutomaticLibraryRefreshAt: Date?
        var runtimeDisplayNameOverrides: [String: String]?
        var hiddenLibraryKeys: [String]?
    }

    var applications: [WindowsApplication] = []
    var environments: [WindowsEnvironment] = []
    var storeGames: [StoreLibraryGame] = []
    /// Canonical installation records. `StoreLibraryGame` installation fields
    /// remain only as a compatibility bridge for provider payloads and old
    /// persisted files.
    private(set) var installations: [GameInstallation] = []
    /// Runtime/process state is separate from installation state. It is
    /// derived from the launch coordinator and environment monitor rather
    /// than persisted as part of catalog metadata.
    private(set) var executionStates: [UUID: ExecutionState] = [:]
    private(set) var favoriteKeys: Set<String> = []
    private(set) var hiddenLibraryKeys: Set<String> = []
    var librarySyncState: LibrarySyncState = .idle
    /// Each provider owns its own synchronization lifecycle. The legacy
    /// `librarySyncState` remains as an aggregate for existing UI callers.
    private(set) var librarySyncStates: [GameLibraryProvider: LibrarySyncState] = [:]
    var epicConnectionState: EpicConnectionState = .checking
    var gogConnectionState: GOGConnectionState = .checking
    var storeGameOperations: [String: StoreGameOperationState] = [:]
    private(set) var gogAdditionalContentDownloads: [String: GOGAdditionalContentDownloadState] = [:]
    var installation = InstallationProgress()
    var presentedIssue: BorealIssue?
    var runtimeStatuses: [RuntimeStatus] = []
    /// User-facing labels are kept outside immutable runtime snapshots.
    var runtimeDisplayNameOverrides: [String: String] = [:]
    var localRuntimeCandidates: [LocalRuntimeCandidate] = []
    var runtimeDiscoveryState: RuntimeDiscoveryState = .loading
    var runtimeOperationDetail: String?
    var runtimeComponentUpdates: [RuntimeComponentUpdate] = []
    var runtimeComponentUpdateError: String?
    var discoverySearchMessage: String?
    private(set) var discoverySearchState: AppleGamingWikiDiscoveryState = .idle
    private var discoverySearchResults: [AppleGamingWikiGame] = []
    private var discoverySearchQuery = ""
    var discoveryProducerResults: [AppleGamingWikiGame] = []
    var discoveryProducerSearchState: AppleGamingWikiDiscoveryState = .idle
    private var discoveryProducerQuery = ""
    var savedDiscoveryGames: [AppleGamingWikiGame] = []
    private let discoveryMetadataGate = StoreSizeEstimateGate(limit: 4)
    private let discoveryPriceGate = StoreSizeEstimateGate(limit: 4)
    var discoveryCatalog: AppleGamingWikiCatalog?
    private(set) var discoveryCatalogRevision = 0
    var discoveryState: AppleGamingWikiDiscoveryState = .idle
    var discoveryPaginationState: AppleGamingWikiDiscoveryState = .idle
    var discoveryMetadata: [String: DiscoveryGameMetadata] = [:]
    var discoveryPriceSummaries: [String: DiscoveryPriceSummary] = [:]
    var discoveryGOGRevivedAvailability: [String: GOGRevivedAvailability] = [:]
    var environmentDependencyStatuses: [UUID: [RuntimeDependencyStatus]] = [:]
    var gameDiskReports: [UUID: GameDiskStorageReport] = [:]
    var diskStorageOperationIDs: Set<UUID> = []
    var gameRelocationProgress: String?
    private(set) var automaticStorageMaintenanceSummary = "Automatic cleanup has not run yet."
    /// Per-game mod profiles are stored outside the Library database because
    /// they own staged files and deployment receipts, not library metadata.
    private(set) var modStates: [UUID: ModGameState] = [:]
    private(set) var modHealth: [UUID: ModDeploymentHealth] = [:]
    private(set) var modOperationGameIDs: Set<UUID> = []
    private(set) var modOperationMessages: [UUID: String] = [:]
    private(set) var modLibraryLoadingGameIDs: Set<UUID> = []
    private(set) var gtaIVXLiveLessStatuses: [UUID: GTAIVXLiveLessStatus] = [:]
    private let storageURL: URL
    private let storageLayout: BorealStorageLayout
    private let libraryRepository: LibraryRepository
    private let usesLayeredStorage: Bool
    /// Cleared when saving would replace library data this build can't read.
    private var canPersistLibrary = true
    /// Cleanup trusts the library to know what is in use, so it only runs
    /// after everything in it could be read.
    private var libraryLoadedCompletely = true
    @ObservationIgnored private var persistenceTask: Task<Void, Never>?
    @ObservationIgnored private var persistenceRevision = 0
    private let services: BorealServices
    private let modManager: ModManager
    private let gtaModManager: GTASAModManager
    private let gtaIVXLiveLessInstaller: GTAIVXLiveLessInstaller
    private let gtaDefinitiveEditionModManager: GTASADefinitiveEditionModManager
    private let dragonAgeOriginsModManager: DragonAgeOriginsModManager
    private let witcher2ModManager: Witcher2ModManager
    private let witcher3ModManager: WitcherModManager
    private let graphicsCompatibilityManager = GraphicsCompatibilityManager()
    private let frameGenerationLogger = Logger(subsystem: "STDMSolution.Boreal", category: "FrameGenerationLaunch")
    private var activeSessions: [UUID: WindowsProcessSession] = [:]
    /// Developer-mode diagnostics: the last immutable plan prepared for each
    /// application. It is not used as a mutable process command afterward.
    private(set) var lastLaunchPlans: [UUID: LaunchPlan] = [:]
    private var performanceLogURLs: [UUID: URL] = [:]
    private var performanceProcessIDs: [UUID: [Int32]] = [:]
    private var performanceProcessTasks: [UUID: Task<Void, Never>] = [:]
    private var observedGameProcesses: Set<UUID> = []
    private var activeEnvironments: [UUID: ManagedBorealEnvironment] = [:]
    private var activeRuntimes: [UUID: InstalledRuntime] = [:]
    private var requestedStops: Set<UUID> = []
    private var unexpectedLauncherFailures: Set<UUID> = []
    private var automaticRendererFallbacksPending: Set<UUID> = []
    private var graphicsAttempts: [UUID: Set<GraphicsBackend>] = [:]
    private var automaticRendererFallbackLogURLs: Set<URL> = []
    private var environmentSessionStates: [UUID: EnvironmentSessionState] = [:]
    private var environmentMonitorIDs: [UUID: UUID] = [:]
    private var activePlaySessions: [UUID: ActivePlaySession] = [:]
    private var advancedConfigurations: [UUID: GameAdvancedConfiguration] = [:]
    private(set) var cloudSaveStatuses: [StoreReference: CloudSaveStatus] = [:]
    private var cloudSaveTasks: [StoreReference: Task<Void, Never>] = [:]
    /// Long-running reliability operations are keyed by their trace instead
    /// of sharing the older global loading flags used by store downloads.
    private(set) var operationStates: [OperationTraceID: BorealOperationState] = [:]
    private(set) var lastCompatibilityResolutions: [UUID: CompatibilityResolution] = [:]
    private(set) var lastLaunchDiagnoses: [UUID: LaunchFailureDiagnosis] = [:]
    private var playSessionCheckpointTasks: [UUID: Task<Void, Never>] = [:]
    private var storeOperationTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var gogAdditionalContentDownloadTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var gogAdditionalContentDownloadTokens: [String: UUID] = [:]
    private var storeOperationTokens: [String: UUID] = [:]
    private var storeDownloadRecords: [String: StoreDownloadRecord] = [:]
    private var lastDownloadRecordSave: [String: Date] = [:]
    private var steamMetadataRefreshes: Set<String> = []
    private var steamPresentationFallbacks: Set<String> = []
    private var storeSizeEstimateLoads: Set<String> = []
    private let storeSizeEstimateGate = StoreSizeEstimateGate(limit: 3)
    private var installationTask: Task<UUID?, Never>?
    private var installationToken: UUID?
    private var lastAutomaticLibraryRefreshAt: Date?
    private var isRunningAutomaticLibraryRefresh = false
    var gameDiscoveryCandidates: [GameDiscoveryCandidate] = []
    var gameDiscoveryState: GameDiscoveryState = .idle
    var gameDiscoveryLastScannedAt: Date?
    private var gameDiscoveryTask: Task<Void, Never>?
    private var gameDiscoveryCache = GameDiscoveryCache()
    private var activeLibrarySyncs: Set<GameLibraryProvider> = []
    private var isEnrichingInstalledApplicationMetadata = false
    private var discoveryLoadTask: Task<Void, Never>?
    private var discoveryPaginationTask: Task<Void, Never>?
    private var discoveryEnrichmentTask: Task<Void, Never>?
    private var discoverySourceCatalog: AppleGamingWikiCatalog?
    private var discoveryMetadataLoads: Set<String> = []
    private var discoveryMetadataAccessOrder: [String] = []
    private var unavailableDiscoveryMetadata: Set<String> = []
    private var discoveryPriceLoads: Set<String> = []
    private var discoveryPriceAccessOrder: [String] = []
    private var discoveryOffersLoads: Set<String> = []
    private var loadedDiscoveryOffers: Set<String> = []
    private var discoveryGOGRevivedLoads: Set<String> = []

    private static let discoveryMetadataMemoryLimit = 128
    private static let discoveryPriceMemoryLimit = 128

    nonisolated static let automaticLibraryRefreshInterval: TimeInterval = 8 * 60 * 60
    nonisolated static let gameInstallationRootDefaultsKey = "gameInstallationRootPath"

    init(storageURL: URL? = nil, services: BorealServices? = nil) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let supportRoot = storageURL?.deletingLastPathComponent() ?? base.appending(path: "Boreal", directoryHint: .isDirectory)
        let layout = BorealStorageLayout(applicationSupportURL: supportRoot)
        self.storageLayout = layout
        self.storageURL = storageURL ?? layout.libraryURL
        self.libraryRepository = LibraryRepository(layout: layout)
        self.usesLayeredStorage = storageURL == nil
        self.services = services ?? .live(applicationSupportURL: (storageURL?.deletingLastPathComponent() ?? base.appending(path: "Boreal")))
        self.modManager = ModManager(applicationSupportURL: supportRoot)
        self.gtaModManager = GTASAModManager(applicationSupportURL: supportRoot)
        self.gtaIVXLiveLessInstaller = GTAIVXLiveLessInstaller(applicationSupportURL: supportRoot)
        self.gtaDefinitiveEditionModManager = GTASADefinitiveEditionModManager(applicationSupportURL: supportRoot)
        self.dragonAgeOriginsModManager = DragonAgeOriginsModManager(applicationSupportURL: supportRoot)
        self.witcher2ModManager = Witcher2ModManager(applicationSupportURL: supportRoot)
        self.witcher3ModManager = WitcherModManager(applicationSupportURL: supportRoot, contract: .witcher3)
        self.gameDiscoveryCache = GameDiscoveryCacheStore.load(
            at: supportRoot.appending(path: "Discovery/game-discovery.json")
        )
        load()
        let savedDiscoveryURL = supportRoot.appending(path: "Discovery/saved-games.json")
        if FileManager.default.fileExists(atPath: savedDiscoveryURL.path) {
            do {
                savedDiscoveryGames = try JSONDecoder().decode([AppleGamingWikiGame].self, from: Data(contentsOf: savedDiscoveryURL))
            } catch {
                present(error, title: "Couldn’t read saved Discovery games", stage: "Reading your library")
            }
        }
        var didNormalizeApplicationState = false
        for index in applications.indices {
            var application = applications[index]
            if let gogIdentity = GOGInstalledGameDetector.detect(
                executable: URL(fileURLWithPath: application.executablePath)
            ), application.storeProvider != .gog || application.storeExternalID != gogIdentity.externalID {
                adoptGOGInstallationIdentity(gogIdentity, forApplicationAt: index)
                application = applications[index]
                didNormalizeApplicationState = true
            }
            if application.isSteamRuntimeHost, application.storeProvider == .steam {
                // Older builds used the host record as a fake game record. Keep
                // the installed bottle, but detach the host from any AppID so it
                // cannot make a game look installed or become its launch target.
                applications[index].name = "Steam for Windows"
                applications[index].publisher = "Valve"
                applications[index].storeProvider = nil
                applications[index].storeExternalID = nil
                applications[index].lastResult = "Steam for Windows manages downloads and launch"
                didNormalizeApplicationState = true
            }
            if application.storeProvider == .steam,
               application.installerPath == "steamcmd-windows-game",
               let environmentRecord = environments.first(where: { $0.id == application.environmentID }),
               let managed = managedEnvironment(from: environmentRecord),
               let steamExecutable = SteamWindowsService.steamExecutable(
                   in: managed,
                   discovered: URL(fileURLWithPath: application.executablePath)
               ) {
                applications[index].executablePath = steamExecutable.path
                applications[index].installerPath = "steam-windows-game"
                applications[index].lastResult = "Ready to launch through Windows Steam"
                didNormalizeApplicationState = true
            }
            let hasExecutable = FileManager.default.fileExists(atPath: application.executablePath)
            let hasRefreshableStoreInstallation: Bool = {
                guard let provider = application.storeProvider,
                      [.epic, .gog].contains(provider),
                      let externalID = application.storeExternalID else { return false }
                return storeGames.contains {
                    $0.provider == provider
                        && $0.externalID == externalID
                        && hasInstallation($0)
                }
            }()
            guard !hasExecutable && !hasRefreshableStoreInstallation else { continue }
            didNormalizeApplicationState = true
            applications[index].status = .unavailable
            applications[index].lastResult = "Executable unavailable"
            applications[index].lastFailureStage = "Checking application files"
            applications[index].lastErrorDetail = "The configured executable no longer exists at \(applications[index].executablePath)."
        }
        if didNormalizeApplicationState { save() }
        let recoveryAppIDs = applications.filter { $0.status == .running }.map(\.id)
        for index in applications.indices where [.running, .starting, .preparing].contains(applications[index].status) {
            applications[index].status = applications[index].status == .running ? .needsAttention : .ready
            if applications[index].status == .needsAttention {
                environmentSessionStates[applications[index].environmentID] = .unknown
            }
        }
        Task { [weak self] in
            guard let self else { return }
            await normalizeLauncherRedirectors()
            await refreshRuntimeStatuses()
            if !recoveryAppIDs.isEmpty { await recoverPersistedSessions(appIDs: recoveryAppIDs) }
            await performAutomaticStorageMaintenance()
            await refreshMissingAuxiliaryExecutables()
            await enrichInstalledApplicationMetadata()
        }
    }

    func application(id: UUID) -> WindowsApplication? { applications.first { $0.id == id } }
    func storeGame(id: UUID) -> StoreLibraryGame? { storeGames.first { $0.id == id } }

    func launchPlanDiagnostics(for applicationID: UUID) -> String? {
        guard let plan = lastLaunchPlans[applicationID] else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? String(data: encoder.encode(plan), encoding: .utf8)
    }

    /// Resolves the actual executable and installed runtime at the orchestration
    /// boundary. The resolver owns heuristics; BorealStore only projects the
    /// result into observable state for SwiftUI.
    func resolveCompatibility(for applicationID: UUID) async -> CompatibilityResolution? {
        guard let application = application(id: applicationID) else { return nil }
        let executableURL = URL(fileURLWithPath: application.executablePath).standardizedFileURL
        let root = auxiliarySearchRoot(for: application)
        let environmentRecord = environment(id: application.environmentID)
        let inventory = await Task.detached(priority: .utility) {
            let analysis = ExecutableCompatibilityAnalyzer.analyze(
                root: root,
                applicationName: application.name,
                knownPrimary: executableURL
            )
            let architecture: ExecutableArchitecture? = switch WindowsExecutableArchitecture.inspect(executableURL) {
            case .x86: .x86
            case .x86_64: .x86_64
            case .unknown: nil
            }
            return (analysis, architecture)
        }.value
        let executable = GameExecutable(
            relativePath: executableURL.lastPathComponent,
            role: .game,
            architecture: inventory.1
        )
        let runtimes = (try? await services.runtimeManager.installedRuntimes()) ?? []
        let request = CompatibilityResolutionRequest(
            applicationID: applicationID,
            installation: storeGames.first(where: { $0.storeReference == application.storeReference }).flatMap { installation(for: $0) },
            executable: executable,
            executableAnalysis: inventory.0,
            storeReference: application.storeReference,
            gameProfile: application.storeProvider.flatMap { provider in
                application.storeExternalID.flatMap { GameGraphicsProfiles.profile(provider: provider, externalID: $0) }
            },
            userProfile: compatibilityProfile(for: application),
            installedRuntimes: runtimes,
            executableURL: executableURL,
            relatedFiles: inventory.0.relatedFiles,
            runtimeLogs: CompatibilityFileInventory.logFiles(
                in: environmentRecord?.logsPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ),
            prefixURL: environmentRecord?.prefixPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        )
        let trace = OperationTraceID()
        operationStates[trace] = BorealOperationState(id: trace, kind: .analyzingCompatibility, progress: nil, phase: "Analyzing executable and runtime capabilities", canCancel: false)
        let resolution = await services.compatibilityResolver.resolve(request)
        operationStates[trace] = BorealOperationState(id: trace, kind: .analyzingCompatibility, progress: 1, phase: "Compatibility analysis complete", canCancel: false)
        lastCompatibilityResolutions[applicationID] = resolution
        return resolution
    }

    /// Re-reads the environment after a prefix mutation instead of leaving the
    /// compatibility tab backed by the previous environment's cached result.
    /// Dependency statuses are awaited so the UI only reports installed
    /// components after the prefix has been inspected again.
    func refreshCompatibility(for applicationID: UUID) async {
        guard let application = application(id: applicationID) else { return }
        lastCompatibilityResolutions[applicationID] = nil
        await refreshDependencyStatuses(for: application.environmentID, application: application)
        _ = await resolveCompatibility(for: applicationID)
    }

    func analyzeDependencies(for applicationID: UUID) async -> [DependencyRequirement] {
        guard let application = application(id: applicationID) else { return [] }
        let executable = URL(fileURLWithPath: application.executablePath).standardizedFileURL
        let root = auxiliarySearchRoot(for: application)
        let relatedFiles = await Task.detached(priority: .utility) {
            CompatibilityFileInventory.relatedFiles(in: root, excluding: executable)
        }.value
        let prefix = environment(id: application.environmentID)?.prefixPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        return await services.dependencyAnalyzer.analyze(
            executable: executable,
            relatedFiles: relatedFiles,
            prefixURL: prefix,
            userDependencies: compatibilityProfile(for: application).dependencyOverrides
        )
    }

    func diagnoseLaunchFailure(
        for applicationID: UUID,
        stdout: String = "",
        stderr: String = "",
        wineLogs: [String] = [],
        rendererLogs: [String] = []
    ) async -> LaunchFailureDiagnosis? {
        guard let application = application(id: applicationID) else { return nil }
        let environmentRecord = environment(id: application.environmentID)
        let plan = lastLaunchPlans[applicationID]
        let managed = environmentRecord.flatMap(managedEnvironment(from:))
        let recentLogs = await recentLaunchLogs(in: managed?.logsURL)
        let runtime: InstalledRuntime?
        if let managed {
            runtime = try? await awaitRuntime(id: managed.runtimeID)
        } else {
            runtime = nil
        }
        let combinedStdout = [stdout, recentLogs.stdout].filter { !$0.isEmpty }.joined(separator: "\n")
        let combinedStderr = [stderr, recentLogs.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
        let input = LaunchFailureInput(
            exitCode: application.lastExitCode,
            stdout: combinedStdout,
            stderr: combinedStderr.isEmpty ? (application.lastErrorDetail ?? "") : combinedStderr,
            wineLogs: wineLogs + [recentLogs.stdout, recentLogs.stderr].filter { !$0.isEmpty },
            rendererLogs: rendererLogs + [recentLogs.stderr].filter { !$0.isEmpty },
            launchPlan: plan,
            runtime: runtime,
            environment: managed,
            dependencyStatuses: application.environmentID == environmentRecord?.id ? dependencyStatuses(for: application.environmentID, application: application) : []
        )
        let diagnosis = await services.launchFailureAnalyzer.analyze(input)
        lastLaunchDiagnoses[applicationID] = diagnosis
        return diagnosis
    }

    /// Runs only the confirmed, prefix-mutating repair currently supported by
    /// the diagnostic model. The caller owns the confirmation step; this
    /// method always snapshots the environment before installing anything.
    func repairLastLaunchFailure(for applicationID: UUID) async throws {
        let diagnosis: LaunchFailureDiagnosis?
        if let cachedDiagnosis = lastLaunchDiagnoses[applicationID] {
            diagnosis = cachedDiagnosis
        } else {
            diagnosis = await diagnoseLaunchFailure(for: applicationID)
        }
        guard let diagnosis else { throw LaunchRepairError.unsupported(.unknown) }
        guard diagnosis.category == .missingDependency else {
            throw LaunchRepairError.unsupported(diagnosis.category)
        }
        guard let application = application(id: applicationID),
              let record = environment(id: application.environmentID),
              let managed = managedEnvironment(from: record),
              let runtime = try await awaitRuntime(id: managed.runtimeID) else {
            throw InstallerServiceError.noRuntimeAvailable
        }

        let analyzed = await analyzeDependencies(for: applicationID)
        let analyzedMissing = analyzed.filter { !$0.isInstalled && $0.confidence == .high }.map(\.dependency)
        let statuses = dependencyStatuses(for: application.environmentID, application: application)
        let statusRequired = statuses
            .filter { !$0.state.satisfiesDependency && $0.state != .installing && $0.recommendation == .required }
            .map(\.dependency)
        let installed = Set(statuses.filter { $0.state.satisfiesDependency }.map(\.dependency))
        let profileRequired = compatibilityProfile(for: application).dependencyOverrides.filter { !installed.contains($0) }
        let dependencies = Set(analyzedMissing + statusRequired + profileRequired).sorted { $0.rawValue < $1.rawValue }
        guard !dependencies.isEmpty else { throw LaunchRepairError.noActionableDependency }

        let trace = OperationTraceID()
        operationStates[trace] = BorealOperationState(id: trace, kind: .repairingEnvironment, progress: 0, phase: "Preparing dependency repair")
        do {
            if FileManager.default.fileExists(atPath: managed.rootURL.appending(path: "environment.json").path) {
                _ = try await createEnvironmentSnapshot(for: application.environmentID, reason: .environmentRepair, traceID: trace)
            }
            for (index, dependency) in dependencies.enumerated() {
                operationStates[trace] = BorealOperationState(
                    id: trace,
                    kind: .repairingEnvironment,
                    progress: Double(index) / Double(max(dependencies.count, 1)),
                    phase: "Installing \(dependency.displayName)",
                    canCancel: false
                )
                try await services.environmentManager.install(
                    dependency,
                    in: managed,
                    runtime: runtime,
                    mediaCapabilities: mediaCompatibilityCapabilities(for: dependency, environmentID: application.environmentID, application: application, environment: managed)
                )
            }
            refreshDependencies(for: application.environmentID, application: application)
            operationStates[trace] = BorealOperationState(id: trace, kind: .repairingEnvironment, progress: 1, phase: "Dependency repair complete", canCancel: false)
        } catch {
            operationStates[trace] = BorealOperationState(id: trace, kind: .repairingEnvironment, progress: nil, phase: error.localizedDescription, canCancel: false)
            throw error
        }
    }

    func createEnvironmentSnapshot(
        for environmentID: UUID,
        reason: SnapshotReason,
        traceID: OperationTraceID = OperationTraceID()
    ) async throws -> EnvironmentSnapshot {
        guard let record = environment(id: environmentID), let managed = managedEnvironment(from: record) else { throw SnapshotError.sourceMissing }
        operationStates[traceID] = BorealOperationState(id: traceID, kind: .creatingSnapshot, progress: 0, phase: "Creating environment snapshot")
        do {
            let snapshot = try await services.environmentSnapshotManager.createSnapshot(for: managed, reason: reason, traceID: traceID)
            if usesLayeredStorage {
                let result = await services.environmentSnapshotManager.pruneSnapshots(
                    retainingEnvironmentIDs: Set(environments.map(\.id)),
                    maximumSnapshotsPerEnvironment: 2,
                    maximumTotalBytes: 8 * 1_024 * 1_024 * 1_024,
                    orphanGracePeriod: 7 * 24 * 60 * 60
                )
                if result.removedCount > 0 {
                    let freed = result.freedBytes > 0 ? " Freed about \(formattedBytes(result.freedBytes))." : ""
                    automaticStorageMaintenanceSummary = "Removed \(result.removedCount) older snapshot\(result.removedCount == 1 ? "" : "s").\(freed)"
                }
            }
            operationStates[traceID] = BorealOperationState(id: traceID, kind: .creatingSnapshot, progress: 1, phase: "Snapshot published")
            return snapshot
        } catch {
            operationStates[traceID] = BorealOperationState(id: traceID, kind: .creatingSnapshot, progress: nil, phase: error.localizedDescription, canCancel: false)
            throw error
        }
    }

    func restoreEnvironmentSnapshot(
        _ snapshot: EnvironmentSnapshot,
        environmentID: UUID,
        preserveCurrent: Bool = true,
        traceID: OperationTraceID = OperationTraceID()
    ) async throws {
        guard let record = environment(id: environmentID), let managed = managedEnvironment(from: record) else { throw SnapshotError.sourceMissing }
        let active = activeEnvironments.values.contains { $0.id == environmentID } || activeSessions.values.contains { $0.environmentID == environmentID }
        operationStates[traceID] = BorealOperationState(id: traceID, kind: .restoringSnapshot, progress: 0, phase: "Checking active game sessions")
        guard !active else {
            operationStates[traceID] = BorealOperationState(id: traceID, kind: .restoringSnapshot, progress: nil, phase: SnapshotError.activeSession.localizedDescription, canCancel: false)
            throw SnapshotError.activeSession
        }
        do {
            for application in applications where application.environmentID == environmentID && !application.isInstallerOnly {
                try await backUpSavesBeforeRemovingPrefix(for: application.id, trigger: .beforeSnapshotRestore)
            }
            let restored = try await services.environmentSnapshotManager.restore(snapshot, to: managed, activeSession: active, preserveCurrent: preserveCurrent, traceID: traceID)
            if let index = environments.firstIndex(where: { $0.id == environmentID }) {
                environments[index].windowsVersion = restored.configuration.windowsVersion
                environments[index].architecture = restored.configuration.architecture == "win32" ? "32-bit" : "64-bit"
                environments[index].graphics = restored.configuration.graphicsBackend.displayName
                environments[index].components = restored.configuration.requiredDependencies.map(\.displayName).sorted()
            }
            operationStates[traceID] = BorealOperationState(id: traceID, kind: .restoringSnapshot, progress: 1, phase: "Snapshot restored and environment validated", canCancel: false)
            save()
        } catch {
            operationStates[traceID] = BorealOperationState(id: traceID, kind: .restoringSnapshot, progress: nil, phase: error.localizedDescription, canCancel: false)
            throw error
        }
    }

    func environmentSnapshots(for environmentID: UUID) async -> [EnvironmentSnapshot] {
        await services.environmentSnapshotManager.snapshots(for: environmentID)
    }

    func deleteEnvironmentSnapshot(_ snapshot: EnvironmentSnapshot) async throws {
        try await services.environmentSnapshotManager.delete(snapshot)
    }

    func storageReport() async -> BorealStorageReport {
        let trace = OperationTraceID()
        operationStates[trace] = BorealOperationState(id: trace, kind: .calculatingStorage, progress: 0, phase: "Calculating Boreal storage usage")
        let report = await services.storageAnalyzer.scan(
            layout: storageLayout,
            applications: applications,
            storeGames: storeGames,
            environments: environments,
            installations: installations
        )
        operationStates[trace] = BorealOperationState(id: trace, kind: .calculatingStorage, progress: 1, phase: "Storage calculation complete", canCancel: false)
        return report
    }

    func clearShaderCache(for applicationID: UUID) async throws -> Int {
        guard let application = application(id: applicationID) else { return 0 }
        let gameURL = URL(fileURLWithPath: application.executablePath).deletingLastPathComponent()
        let prefixURL = environment(id: application.environmentID)?.prefixPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let backend = compatibilityProfile(for: application).graphicsBackend
        let manager = services.shaderCacheManager
        return try await Task.detached(priority: .utility) {
            let locations = manager.locations(gameURL: gameURL, prefixURL: prefixURL, backend: backend)
            try manager.clear(locations)
            return locations.filter(\.safeToDelete).count
        }.value
    }

    func advancedConfiguration(for applicationID: UUID) async -> GameAdvancedConfiguration {
        await services.advancedConfigurationStore.configuration(for: applicationID)
    }

    func updateAdvancedConfiguration(_ configuration: GameAdvancedConfiguration) async throws {
        try await services.advancedConfigurationStore.save(configuration)
        advancedConfigurations[configuration.applicationID] = configuration
    }

    func cloudSaveStatus(for game: StoreLibraryGame) -> CloudSaveStatus {
        cloudSaveStatuses[game.storeReference] ?? .unknown
    }

    func cloudSaveStatus(for application: WindowsApplication) -> CloudSaveStatus {
        guard let provider = application.storeProvider,
              let externalID = application.storeExternalID,
              let game = storeGames.first(where: { $0.provider == provider && $0.externalID == externalID }) else {
            return .unknown
        }
        return cloudSaveStatus(for: game)
    }

    func refreshCloudSaveStatus(for game: StoreLibraryGame) {
        guard game.provider == .gog else { return }
        let key = game.storeReference
        guard cloudSaveTasks[key] == nil else { return }
        var status = cloudSaveStatuses[key] ?? .unknown
        status.state = .checking
        cloudSaveStatuses[key] = status
        cloudSaveTasks[key] = Task { [weak self] in
            guard let self else { return }
            defer { cloudSaveTasks[key] = nil }
            do {
                guard let request = await makeCloudSaveRequest(for: game, requireLocalDirectory: false) else {
                    var value = CloudSaveStatus.unknown
                    value.state = .needsConfiguration
                    cloudSaveStatuses[key] = value
                    return
                }
                let value = try await services.cloudSaveCoordinator.inspect(request)
                cloudSaveStatuses[key] = value
            } catch {
                cloudSaveStatuses[key] = cloudSaveFailureStatus(
                    error: error,
                    existing: cloudSaveStatuses[key]
                )
            }
        }
    }

    func updateCloudSavePath(for applicationID: UUID, windowsPath: String?) async throws {
        guard let application = application(id: applicationID),
              let environmentRecord = environment(id: application.environmentID),
              let prefixPath = environmentRecord.prefixPath else {
            throw CloudSaveError.invalidConfiguration
        }
        let value = windowsPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value, !value.isEmpty {
            guard CloudSavePathResolver.resolveWindowsPath(
                value,
                prefixURL: URL(fileURLWithPath: prefixPath, isDirectory: true)
            ) != nil else {
                throw CloudSaveError.invalidConfiguration
            }
        }
        var configuration = await services.advancedConfigurationStore.configuration(for: applicationID)
        configuration.cloudSaveWindowsPath = value?.isEmpty == false ? CloudSavePathResolver.normalizedWindowsPath(value!) : nil
        configuration.updatedAt = .now
        try await updateAdvancedConfiguration(configuration)
        if let game = application.storeReference.flatMap({ reference in
            storeGames.first { $0.storeReference == reference }
        }) {
            cloudSaveStatuses[game.storeReference] = .unknown
            refreshCloudSaveStatus(for: game)
        }
    }

    func setAutomaticCloudSaveSync(_ enabled: Bool, for applicationID: UUID) async throws {
        var configuration = await services.advancedConfigurationStore.configuration(for: applicationID)
        configuration.automaticCloudSaveSync = enabled
        configuration.updatedAt = .now
        try await updateAdvancedConfiguration(configuration)
    }

    func syncCloudSaves(for game: StoreLibraryGame, direction: CloudSaveSyncDirection = .automatic) {
        guard game.provider == .gog,
              let application = linkedApplication(for: game),
              application.status != .running,
              !application.status.isBusy else { return }
        let key = game.storeReference
        guard cloudSaveTasks[key] == nil else { return }
        var status = cloudSaveStatuses[key] ?? .unknown
        status.state = .syncing
        cloudSaveStatuses[key] = status
        cloudSaveTasks[key] = Task { [weak self] in
            guard let self else { return }
            defer { cloudSaveTasks[key] = nil }
            do {
                guard let request = await makeCloudSaveRequest(for: game, requireLocalDirectory: true),
                      let localDirectory = request.localDirectory else {
                    var value = cloudSaveStatuses[key] ?? .unknown
                    value.state = .needsConfiguration
                    cloudSaveStatuses[key] = value
                    return
                }
                try await backupBeforeCloudSaveSync(applicationID: request.applicationID, localDirectory: localDirectory)
                let result = try await services.cloudSaveCoordinator.sync(request, direction: direction)
                cloudSaveStatuses[key] = result.status
            } catch {
                cloudSaveStatuses[key] = cloudSaveFailureStatus(
                    error: error,
                    existing: cloudSaveStatuses[key]
                )
            }
        }
    }

    func openCloudSaveFolder(for game: StoreLibraryGame) {
        guard let url = cloudSaveStatuses[game.storeReference]?.resolvedURL else { return }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    private func makeCloudSaveRequest(
        for game: StoreLibraryGame,
        requireLocalDirectory: Bool
    ) async -> CloudSaveRequest? {
        guard game.provider == .gog,
              let application = linkedApplication(for: game),
              let environmentRecord = environment(id: application.environmentID),
              let prefixPath = environmentRecord.prefixPath,
              let installation = installation(for: game),
              installation.platform == .windows,
              installation.state == .installed else { return nil }
        let configuration = await services.advancedConfigurationStore.configuration(for: application.id)
        let prefixURL = URL(fileURLWithPath: prefixPath, isDirectory: true)
        let resolution = await Task.detached(priority: .utility) {
            CloudSavePathResolver.resolve(
                configuredWindowsPath: configuration.cloudSaveWindowsPath,
                previouslyDetectedWindowsPath: configuration.detectedCloudSaveWindowsPath,
                gameName: game.name,
                prefixURL: prefixURL
            )
        }.value
        guard !requireLocalDirectory || resolution != nil else { return nil }
        if let resolution,
           resolution.source == .detected,
           configuration.detectedCloudSaveWindowsPath != resolution.windowsPath {
            var updatedConfiguration = configuration
            updatedConfiguration.detectedCloudSaveWindowsPath = resolution.windowsPath
            updatedConfiguration.updatedAt = .now
            try? await updateAdvancedConfiguration(updatedConfiguration)
        }
        return CloudSaveRequest(
            applicationID: application.id,
            game: game,
            localDirectory: resolution?.resolvedURL,
            path: resolution,
            location: resolution.map { CloudSaveLocationIdentity(windowsPath: $0.windowsPath, prefixURL: prefixURL) },
            namespace: CloudSaveDefaults.namespace
        )
    }

    private func backupBeforeCloudSaveSync(applicationID: UUID, localDirectory: URL) async throws {
        do {
            _ = try await createSaveBackup(
                for: applicationID,
                trigger: .beforeCloudSaveSync,
                additionalLocations: [localDirectory]
            )
        } catch let error as SaveManagerError {
            if case .noSaveData = error { return }
            throw error
        }
    }

    /// Downloads newer cloud saves before a launch. The cloud is optional for
    /// playing, so being offline, signed out or without cloud support never
    /// keeps the game from starting. Only a conflict does: the player has to
    /// choose a copy before the game writes to one of them.
    private func syncCloudSavesBeforeLaunch(for game: StoreLibraryGame) async throws {
        let application = linkedApplication(for: game)
        guard let application else { return }
        if let pendingTask = cloudSaveTasks[game.storeReference] {
            await pendingTask.value
        }
        let configuration = await services.advancedConfigurationStore.configuration(for: application.id)
        guard configuration.automaticCloudSaveSync else { return }
        guard let request = await makeCloudSaveRequest(for: game, requireLocalDirectory: false),
              let localDirectory = request.localDirectory else { return }
        let key = game.storeReference
        var status = cloudSaveStatuses[key] ?? .unknown
        status.state = .syncing
        cloudSaveStatuses[key] = status
        do {
            try await backupBeforeCloudSaveSync(applicationID: application.id, localDirectory: localDirectory)
            let result = try await services.cloudSaveCoordinator.sync(request, direction: .automatic)
            cloudSaveStatuses[key] = result.status
        } catch {
            cloudSaveStatuses[key] = cloudSaveFailureStatus(error: error, existing: cloudSaveStatuses[key])
            try Task.checkCancellation()
            if case CloudSaveError.conflict = error { throw error }
        }
    }

    private func cloudSaveFailureStatus(
        error: Error,
        existing: CloudSaveStatus?
    ) -> CloudSaveStatus {
        var value = existing ?? .unknown
        if case let CloudSaveError.conflict(local, cloud) = error {
            value.state = .conflict
            value.local = local
            value.cloud = cloud
        } else if (error as? CloudSaveError)?.requiresReauthentication == true
                    || (error as? GOGServiceError)?.requiresReauthentication == true {
            value.state = .reauthenticationRequired(SecretRedactor.redact(error.localizedDescription))
        } else if case CloudSaveError.invalidConfiguration = error {
            value.state = .needsConfiguration
        } else {
            value.state = .failed(SecretRedactor.redact(error.localizedDescription))
        }
        if value.windowsPath == nil {
            value.windowsPath = existing?.windowsPath
        }
        return value
    }

    func detectedSaveLocations(for applicationID: UUID) async -> [GameSaveLocation] {
        guard let application = application(id: applicationID) else { return [] }
        let executableURL = URL(fileURLWithPath: application.executablePath).standardizedFileURL
        let installationURL = storeGames.first(where: { $0.storeReference == application.storeReference })
            .flatMap { installedLocation(for: $0) }
            ?? executableURL.deletingLastPathComponent()
        let environmentURL = environment(id: application.environmentID)?.prefixPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let advanced = await services.advancedConfigurationStore.configuration(for: applicationID)
        let trace = OperationTraceID()
        operationStates[trace] = BorealOperationState(id: trace, kind: .scanningSaves, progress: 0, phase: "Scanning known save locations")
        let locations = await services.gameSaveManager.detect(
            applicationID: applicationID,
            installationURL: installationURL,
            prefixURL: environmentURL,
            manualRelativePaths: advanced.manualSavePaths
        )
        operationStates[trace] = BorealOperationState(id: trace, kind: .scanningSaves, progress: 1, phase: "Save location scan complete", canCancel: false)
        return locations
    }

    func saveBackups(for applicationID: UUID) async -> [GameSaveBackup] {
        await services.gameSaveManager.backups(for: applicationID, gameKey: application(id: applicationID).flatMap(saveBackupGameKey))
    }

    private func saveBackupGameKey(for application: WindowsApplication) -> String? {
        guard let provider = application.storeProvider, let externalID = application.storeExternalID else { return nil }
        return "\(provider.rawValue)::\(externalID)"
    }

    /// Call before removing a prefix. Having nothing to back up is fine; a
    /// backup that failed is not, because the prefix holds the only copy.
    private func backUpSavesBeforeRemovingPrefix(for applicationID: UUID, trigger: SaveBackupTrigger) async throws {
        do {
            _ = try await createSaveBackup(for: applicationID, trigger: trigger)
        } catch SaveManagerError.noSaveData {
        } catch {
            throw SaveManagerError.backupRequired(error.localizedDescription)
        }
    }

    /// Copies the player's files into a replacement prefix before the game is
    /// switched over. Throws while the old prefix is still intact and in use.
    private func migrateSaves(for applicationID: UUID, from environmentID: UUID, to replacement: ManagedBorealEnvironment) async throws {
        guard let oldPrefixPath = environment(id: environmentID)?.prefixPath else { return }
        let configuration = await services.advancedConfigurationStore.configuration(for: applicationID)
        let cloudPaths = [configuration.cloudSaveWindowsPath, configuration.detectedCloudSaveWindowsPath]
            .compactMap { $0 }
            .map(CloudSavePathResolver.normalizedWindowsPath)
            .filter { $0.lowercased().hasPrefix("c:\\") }
            .map { "drive_c/" + $0.dropFirst(3).replacingOccurrences(of: "\\", with: "/") }
        let additional = configuration.manualSavePaths.map { $0.replacingOccurrences(of: "\\", with: "/") } + cloudPaths
        let newPrefix = replacement.prefixURL
        try await Task.detached(priority: .userInitiated) {
            _ = try PrefixSaveMigrator.migrate(
                from: URL(fileURLWithPath: oldPrefixPath, isDirectory: true),
                to: newPrefix,
                additionalRelativePaths: additional
            )
        }.value
    }

    /// Whether a game or its files live inside this environment. After a
    /// rebuild a game can use another prefix and still be installed in the
    /// `drive_c` of this one.
    private func environmentHoldsInstalledFiles(_ environmentID: UUID) -> Bool {
        guard let rootPath = environment(id: environmentID)?.rootPath else { return false }
        let root = URL(fileURLWithPath: rootPath).standardizedFileURL.path + "/"
        var paths: [String] = applications.map(\.executablePath)
        for application in applications { paths += (application.auxiliaryExecutables ?? []).map(\.executablePath) }
        for installation in installations where installation.state.representsAnInstallation {
            paths.append(StoragePathResolver.resolve(installation.location, layout: storageLayout).path)
        }
        return paths.contains { URL(fileURLWithPath: $0).standardizedFileURL.path.hasPrefix(root) }
    }

    /// Removes an environment nothing uses any more.
    private func removeReplacedEnvironment(_ environmentID: UUID) async throws {
        guard applications.allSatisfy({ $0.environmentID != environmentID }),
              !environmentHoldsInstalledFiles(environmentID),
              let record = environment(id: environmentID),
              let managed = managedEnvironment(from: record) else { return }
        try await services.environmentManager.remove(managed)
        environments.removeAll { $0.id == environmentID }
        save()
    }

    func pruneSaveBackups(for applicationID: UUID, policy: SaveBackupRetentionPolicy = .default) async throws {
        _ = try await services.gameSaveManager.prune(applicationID: applicationID, policy: policy)
    }

    func createSaveBackup(
        for applicationID: UUID,
        trigger: SaveBackupTrigger = .manual,
        additionalLocations: [URL] = []
    ) async throws -> GameSaveBackup {
        guard let application = application(id: applicationID) else { throw SaveManagerError.noSaveData }
        let executableURL = URL(fileURLWithPath: application.executablePath).standardizedFileURL
        let installationURL = storeGames.first(where: { $0.storeReference == application.storeReference })
            .flatMap { installedLocation(for: $0) }
            ?? executableURL.deletingLastPathComponent()
        let environmentURL = environment(id: application.environmentID)?.prefixPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let locations = await detectedSaveLocations(for: applicationID)
        let detectedAbsoluteLocations = locations.compactMap { location -> URL? in
            if let environmentURL, location.relativePath.lowercased().hasPrefix("drive_c/") {
                return environmentURL.appending(path: location.relativePath, directoryHint: .isDirectory)
            }
            return installationURL.appending(path: location.relativePath, directoryHint: .isDirectory)
        }
        var seenLocations = Set<String>()
        let absoluteLocations = (detectedAbsoluteLocations + additionalLocations).filter {
            seenLocations.insert($0.standardizedFileURL.path).inserted
        }
        let trace = OperationTraceID()
        operationStates[trace] = BorealOperationState(id: trace, kind: .creatingSaveBackup, progress: 0, phase: "Backing up detected save locations")
        do {
            let backup = try await services.gameSaveManager.backup(
                applicationID: applicationID,
                locations: absoluteLocations,
                trigger: trigger,
                traceID: trace,
                gameKey: saveBackupGameKey(for: application),
                installationURL: installationURL
            )
            try? await pruneSaveBackups(for: applicationID)
            operationStates[trace] = BorealOperationState(id: trace, kind: .creatingSaveBackup, progress: 1, phase: "Save backup created", canCancel: false)
            return backup
        } catch {
            operationStates[trace] = BorealOperationState(id: trace, kind: .creatingSaveBackup, progress: nil, phase: error.localizedDescription, canCancel: false)
            throw error
        }
    }

    /// The backup may come from an earlier installation of the same game.
    func restoreSaveBackup(_ backup: GameSaveBackup, for applicationID: UUID) async throws {
        guard let application = application(id: applicationID) else { throw SaveManagerError.invalidBackup }
        guard application.status != .running, activeSessions[applicationID] == nil else { throw SaveManagerError.gameIsRunning }
        let executableURL = URL(fileURLWithPath: application.executablePath).standardizedFileURL
        let installationURL = storeGames.first(where: { $0.storeReference == application.storeReference })
            .flatMap { installedLocation(for: $0) }
            ?? executableURL.deletingLastPathComponent()
        let prefixURL = environment(id: application.environmentID)?.prefixPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let trace = backup.traceID
        operationStates[trace] = BorealOperationState(id: trace, kind: .creatingSaveBackup, progress: 0, phase: "Restoring save backup")
        do {
            try await services.gameSaveManager.restore(backup, prefixURL: prefixURL, installationURL: installationURL)
            operationStates[trace] = BorealOperationState(id: trace, kind: .creatingSaveBackup, progress: 1, phase: "Save backup restored", canCancel: false)
        } catch {
            operationStates[trace] = BorealOperationState(id: trace, kind: .creatingSaveBackup, progress: nil, phase: error.localizedDescription, canCancel: false)
            throw error
        }
    }

    func copyDiagnostics(for applicationID: UUID) async -> String? {
        guard let application = application(id: applicationID) else { return nil }
        let plan = lastLaunchPlans[applicationID]
        let diagnosis = lastLaunchDiagnoses[applicationID]
        let configuration = await services.advancedConfigurationStore.configuration(for: applicationID)
        let temporalInspector = await temporalUpscalingInspector(for: applicationID)
        let frameGenerationRuntimeEvidence: Any = FrameGenerationCoordinator.shared.runtimeEvidence(for: applicationID).map {
            [
                "installation": $0.installation.rawValue,
                "process": $0.process.rawValue,
                "log": $0.log.rawValue,
                "detail": $0.detail ?? NSNull()
            ] as [String: Any]
        } ?? NSNull()
        let optiScalerConfiguration: Any
        if let temporalInspector {
            let value = temporalInspector.temporalPlan.requested.optiScaler
            optiScalerConfiguration = [
                "enabled": value.enabled,
                "componentVersion": value.componentVersion ?? NSNull(),
                "inputAPI": value.inputAPI?.rawValue ?? NSNull(),
                "upscalerInput": value.upscalerInput.rawValue,
                "outputUpscaler": value.outputUpscaler?.rawValue ?? NSNull(),
                "frameGeneration": value.frameGeneration.mode.rawValue,
                "frameGenerationInput": value.frameGeneration.input.rawValue,
                "frameGenerationOutput": value.frameGeneration.output.rawValue,
                "hudHandling": value.frameGeneration.hudHandling.rawValue,
                "debugView": value.frameGeneration.debugView,
                "loggingEnabled": value.frameGeneration.loggingEnabled,
                "proxyStrategy": value.proxyStrategy.displayName
            ] as [String: Any]
        } else {
            optiScalerConfiguration = NSNull()
        }
        let dlsstweaksConfiguration: Any
        if let temporalInspector {
            let value = temporalInspector.temporalPlan.requested.dlsstweaks
            dlsstweaksConfiguration = [
                "enabled": value.enabled,
                "forceDLAA": value.forceDLAA,
                "scalingRatio": value.scalingRatio ?? NSNull(),
                "presetOverride": value.presetOverride ?? NSNull(),
                "sharpening": value.sharpening ?? NSNull(),
                "autoExposureOverride": value.autoExposureOverride,
                "debugIndicatorEnabled": value.debugIndicatorEnabled
            ] as [String: Any]
        } else {
            dlsstweaksConfiguration = NSNull()
        }
        let temporalInterfaces: [[String: Any]] = temporalInspector?.game.detectedTemporalInterfaces.map { interface -> [String: Any] in
            [
                "kind": interface.kind.rawValue,
                "detected": interface.detected,
                "version": interface.version ?? NSNull(),
                "confidence": interface.confidence.rawValue,
                "sources": interface.sources.map(\.rawValue),
                "files": interface.fileURLs.map { redactedPath($0.path) }
            ]
        } ?? []
        func inspectorDictionary(_ make: (TemporalUpscalingInspectorSnapshot) -> [String: Any]) -> Any {
            guard let temporalInspector else { return NSNull() }
            return make(temporalInspector)
        }
        let managedDLSSRuntime = inspectorDictionary { inspector in
            [
                "installed": inspector.managedDLSSRuntime.installed,
                "version": inspector.managedDLSSRuntime.version ?? NSNull(),
                "sha256": inspector.managedDLSSRuntime.sha256 ?? NSNull()
            ]
        }
        let dlsstweaks = inspectorDictionary { inspector in
            [
                "installed": inspector.dlsstweaks.installed,
                "version": inspector.dlsstweaks.version ?? NSNull(),
                "sha256": inspector.dlsstweaks.sha256 ?? NSNull(),
                "supportedControls": inspector.dlsstweaksCapabilities?.supportedControls.map(\.rawValue).sorted() ?? []
            ]
        }
        let optiScaler = inspectorDictionary { inspector in
            [
                "installed": inspector.optiScaler.installed,
                "version": inspector.optiScaler.version ?? NSNull(),
                "sha256": inspector.optiScaler.sha256 ?? NSNull()
            ]
        }
        let metalFXCapability = inspectorDictionary { inspector in
            [
                "available": inspector.metalFX.available,
                "installed": inspector.metalFX.installed,
                "source": inspector.metalFX.source.rawValue,
                "supportsSpatial": inspector.metalFX.supportsSpatial,
                "supportsTemporal": inspector.metalFX.supportsTemporal,
                "requiredEnvironmentVariables": inspector.metalFX.requiredEnvironmentVariables,
                "requiredDLLs": inspector.metalFX.requiredDLLs
            ]
        }
        let optiScalerLog = inspectorDictionary { inspector in
            guard let logURL = OptiScalerLogLocator.existingLog(gameRoot: inspector.game.gameRoot),
                  let data = try? Data(contentsOf: logURL) else {
                return [
                    "available": false,
                    "state": "missing"
                ]
            }
            let state: String = switch OptiScalerLogParser.state(for: data) {
            case .noLog: "unclassified"
            case .waitingForUpscaler: "waitingForUpscaler"
            case .available: "available"
            case .initialized: "initialized"
            case .active: "active"
            case .degraded: "degraded"
            }
            return [
                "available": true,
                "path": redactedPath(logURL.path),
                "state": state,
                "tail": String(data: Data(data.suffix(8 * 1024)), encoding: .utf8) ?? ""
            ]
        }
        let ngxDebugIndicator = inspectorDictionary { inspector in
            [
                "available": inspector.ngxDebugIndicator.available,
                "enabled": inspector.ngxDebugIndicator.enabled ?? NSNull(),
                "detail": inspector.ngxDebugIndicator.detail
            ]
        }
        let launchPlan: Any
        if let plan {
            launchPlan = [
                "executable": redactedPath(plan.executable.path),
                "workingDirectory": redactedPath(plan.workingDirectory.path),
                "argumentCount": plan.arguments.count,
                "graphicsBackend": plan.graphicsBackend.rawValue,
                "prefixMode": plan.prefixMode.rawValue,
                "directXAPI": plan.directXAPI.rawValue,
                "environmentKeys": plan.environmentVariables.keys.sorted()
            ] as [String: Any]
        } else {
            launchPlan = NSNull()
        }
        var payload: [String: Any] = [
            "borealVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            "macOS": ProcessInfo.processInfo.operatingSystemVersionString,
            "game": application.name,
            "storeProvider": application.storeProvider?.rawValue ?? NSNull(),
            "storeExternalID": application.storeExternalID ?? NSNull(),
            "runtime": environment(id: application.environmentID)?.runtime ?? NSNull(),
            "environment": environment(id: application.environmentID)?.id.uuidString ?? NSNull(),
            "graphics": application.graphics,
            "lastExitCode": application.lastExitCode ?? NSNull(),
            "lastDiagnosticCategory": diagnosis?.category.rawValue ?? NSNull(),
            "lastDiagnosticSummary": diagnosis?.summary ?? NSNull()
        ]
        payload["detectedTemporalAPIs"] = temporalInspector?.game.detectedTemporalInterfaces.map { $0.kind.rawValue } ?? []
        payload["temporalInterfaces"] = temporalInterfaces
        payload["dlssDLLVersions"] = temporalInspector?.game.dlss?.version ?? NSNull()
        payload["dlssActiveFile"] = temporalInspector?.dlssRuntime.map { redactedPath($0.activeFileURL.path) } ?? NSNull()
        payload["dlssDLLFingerprints"] = temporalInspector?.dlssRuntime?.activeSHA256 ?? NSNull()
        payload["dlssRuntimeSource"] = temporalInspector?.dlssRuntime?.source.rawValue ?? NSNull()
        payload["managedDLSSRuntime"] = managedDLSSRuntime
        payload["dlsstweaks"] = dlsstweaks
        payload["dlsstweaksConfiguration"] = dlsstweaksConfiguration
        payload["optiScaler"] = optiScaler
        payload["optiScalerLog"] = optiScalerLog
        payload["frameGenerationRuntimeEvidence"] = frameGenerationRuntimeEvidence
        payload["optiScalerConfiguration"] = optiScalerConfiguration
        payload["temporalComponentVersions"] = temporalInspector?.temporalPlan.componentVersions ?? [:]
        payload["metalFXCapability"] = metalFXCapability
        payload["effectiveTemporalPath"] = temporalInspector?.temporalPlan.effective.rawValue ?? NSNull()
        payload["temporalCompatibility"] = temporalInspector?.temporalPlan.compatibility.label ?? NSNull()
        payload["temporalCompatibilityReason"] = temporalInspector?.temporalPlan.reason ?? NSNull()
        payload["temporalInjectionSafety"] = temporalInspector?.temporalPlan.injectionSafety.rawValue ?? NSNull()
        payload["temporalProxyStrategy"] = temporalInspector?.temporalPlan.proxyStrategy.displayName ?? NSNull()
        payload["optiScalerProxy"] = temporalInspector.map { proxy in
            [
                "selected": proxy.optiScalerProxy.selectedName ?? NSNull(),
                "candidates": proxy.optiScalerProxy.candidates.map {
                    [
                        "name": $0.name,
                        "classification": $0.classification?.rawValue ?? NSNull(),
                        "available": $0.isAvailable,
                        "detail": $0.detail
                    ] as [String: Any]
                }
            ] as [String: Any]
        } ?? NSNull()
        payload["frameGeneration"] = temporalInspector?.game.frameGeneration.support.rawValue ?? NSNull()
        payload["optiScalerFrameGenerationConfiguration"] = [
            "enabled": temporalInspector?.temporalPlan.requested.optiScaler.frameGenerationEnabled ?? false,
            "input": temporalInspector?.temporalPlan.requested.optiScaler.frameGeneration.input.rawValue ?? NSNull(),
            "output": temporalInspector?.temporalPlan.requested.optiScaler.frameGeneration.output.rawValue ?? NSNull(),
            "hudHandling": temporalInspector?.temporalPlan.requested.optiScaler.frameGeneration.hudHandling.rawValue ?? NSNull(),
            "debugView": temporalInspector?.temporalPlan.requested.optiScaler.frameGeneration.debugView ?? false,
            "loggingEnabled": temporalInspector?.temporalPlan.requested.optiScaler.frameGeneration.loggingEnabled ?? false
        ] as [String: Any]
        payload["ngxDebugIndicator"] = ngxDebugIndicator
        payload["temporalConfigurationFingerprint"] = plan?.configurationFingerprint ?? NSNull()
        payload["traceID"] = plan?.traceID.description ?? NSNull()
        payload["launchPlan"] = launchPlan
        payload["dllOverrides"] = configuration.dllOverrides.map { ["library": $0.library, "mode": $0.mode.rawValue] }
        payload["environmentVariables"] = configuration.environmentVariables.filter(\.enabled).map(\.key)
        guard JSONSerialization.isValidJSONObject(payload), let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func saveCompatibilityReport(for applicationID: UUID) async throws -> LocalCompatibilityReport {
        guard let application = application(id: applicationID) else { throw CompatibilityReportError.noInstalledRuntime }
        let resolution: CompatibilityResolution?
        if let cachedResolution = lastCompatibilityResolutions[applicationID] {
            resolution = cachedResolution
        } else {
            resolution = await resolveCompatibility(for: applicationID)
        }
        guard let resolution,
              let runtimeID = resolution.runtimeRecommendation.runtimeID,
              let runtime = try await services.runtimeManager.installedRuntimes().first(where: { $0.id == runtimeID }) else {
            throw CompatibilityReportError.noInstalledRuntime
        }
        guard let graphicsStack = GraphicsStackCatalog.stack(for: resolution.recommendedGraphicsStack.backend) else {
            throw CompatibilityReportError.noGraphicsStack
        }
        let profile = compatibilityProfile(for: application)
        let configuration = await services.advancedConfigurationStore.configuration(for: applicationID)
        let notes = resolution.warnings.map(\.detail).joined(separator: " ")
        let runtimeFingerprint = [runtime.id, runtime.wineVersion, runtime.resolvedEngine.rawValue]
            .joined(separator: "|")
        var temporalConfigurationFingerprint = profile.upscalingBridge.rawValue
        if let temporalPlan = lastLaunchPlans[applicationID]?.temporalUpscalingPlan {
            temporalConfigurationFingerprint = temporalPlan.fingerprintSegment
        } else {
            var temporalConfiguration = profile.temporalUpscaling
            if temporalConfiguration.mode == .automatic, profile.upscalingBridge == .ngxToMetalFX {
                temporalConfiguration.mode = .metalFXBridge
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            if let data = try? encoder.encode(temporalConfiguration),
               let value = String(data: data, encoding: .utf8) {
                temporalConfigurationFingerprint = value
            }
        }
        let fingerprint = ConfigurationFingerprint.make(
            runtimeFingerprint: runtimeFingerprint,
            graphicsStack: graphicsStack,
            componentVersions: runtime.features.map { ["runtime-features": String(describing: $0)] } ?? [:],
            prefixMode: resolution.recommendedPrefixMode,
            windowsVersion: resolution.recommendedWindowsVersion,
            dependencies: lastLaunchPlans[applicationID]?.dependencies
                ?? profile.dependencyOverrides.sorted { $0.rawValue < $1.rawValue },
            dllOverrides: configuration.dllOverrides,
            environmentVariables: configuration.environmentVariables,
            upscalingConfiguration: temporalConfigurationFingerprint
        )
        let report = LocalCompatibilityReport(
            id: UUID(),
            applicationID: applicationID,
            gameVersion: nil,
            runtimeID: runtime.id,
            runtimeFingerprint: runtimeFingerprint,
            configurationFingerprint: fingerprint,
            graphicsStack: graphicsStack,
            windowsVersion: resolution.recommendedWindowsVersion,
            result: application.compatibility,
            notes: notes.isEmpty ? nil : notes,
            createdAt: .now,
            traceID: OperationTraceID()
        )
        try await services.compatibilityReports.save(report)
        return report
    }

    private func awaitRuntime(id: String) async throws -> InstalledRuntime? {
        try await services.runtimeManager.installedRuntimes().first { $0.id == id }
    }

    private func recentLaunchLogs(in directory: URL?) async -> (stdout: String, stderr: String) {
        guard let directory else { return ("", "") }
        return await Task.detached(priority: .utility) {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            let launchLogs = files.filter {
                guard (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return false }
                let name = $0.lastPathComponent.lowercased()
                return name.hasPrefix("launch-") && (name.hasSuffix(".stdout.log") || name.hasSuffix(".stderr.log"))
            }.sorted {
                let left = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let right = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return left > right
            }

            func read(_ url: URL) -> String {
                guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
                defer { try? handle.close() }
                return String(decoding: (try? handle.read(upToCount: 512 * 1_024)) ?? Data(), as: UTF8.self)
            }

            let stdoutURL = launchLogs.first { $0.lastPathComponent.lowercased().hasSuffix(".stdout.log") }
            let stderrURL = launchLogs.first { $0.lastPathComponent.lowercased().hasSuffix(".stderr.log") }
            return (stdoutURL.map(read) ?? "", stderrURL.map(read) ?? "")
        }.value
    }

    private func redactedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard path.hasPrefix(home) else { return "<user-path>" }
        return "<user>" + String(path.dropFirst(home.count))
    }

    func renameCustomApplication(_ applicationID: UUID, to requestedName: String) {
        let name = requestedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              let index = applications.firstIndex(where: { $0.id == applicationID }),
              !applications[index].isSteamRuntimeHost,
              (applications[index].storeProvider == nil || applications[index].usesStoreMetadataOnly) else { return }

        if applications[index].isInstallerOnly {
            applications[index].name = name
            applications[index].publisher = "Game installer"
            applications[index].lastResult = "Installer renamed"
            if let environmentIndex = environments.firstIndex(where: { $0.id == applications[index].environmentID }) {
                environments[environmentIndex].name = name
            }
            save()
            return
        }

        applications[index].name = name
        applications[index].publisher = "Windows application"
        applications[index].storeProvider = nil
        applications[index].storeExternalID = nil
        applications[index].storeMetadataOnly = true
        applications[index].lastResult = "Searching Steam, Epic Games and GOG for game metadata…"
        if let environmentIndex = environments.firstIndex(where: { $0.id == applications[index].environmentID }) {
            environments[environmentIndex].name = name
        }
        save()

        Task { [weak self] in
            guard let self else { return }
            let metadata = await matchStoreMetadata(for: [name])
            applyRenamedApplicationMetadata(metadata, to: applicationID, requestedName: name)
        }
    }

    func loadDiscoveryCatalog() {
        guard discoveryState != .loading else { return }
        discoveryPaginationTask?.cancel()
        discoveryPaginationState = .idle
        discoveryState = .loading
        discoveryLoadTask?.cancel()
        discoveryLoadTask = Task { [weak self] in
            guard let self else { return }
            do {
                if discoveryCatalog == nil, var saved = await services.discoveryCatalog.savedCatalog() {
                    guard !Task.isCancelled else { return }
                    saved.isStale = true
                    saved.sourceNotice = "Showing the last saved catalog."
                    applyDiscoveryCatalog(saved)
                }
                let catalog = try await services.discoveryCatalog.loadCatalog(forceRefresh: false)
                guard !Task.isCancelled else { return }
                applyDiscoveryCatalog(catalog)
                discoveryState = .loaded
            } catch {
                guard !Task.isCancelled else { return }
                discoveryState = .failed(SecretRedactor.redact(error.localizedDescription))
            }
        }
    }

    func refreshDiscoveryCatalog() {
        guard discoveryState != .loading else { return }
        unavailableDiscoveryMetadata.removeAll()
        discoveryPaginationTask?.cancel()
        discoveryPaginationState = .idle
        discoveryState = .loading
        discoveryLoadTask?.cancel()
        discoveryLoadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let catalog = try await services.discoveryCatalog.loadCatalog(forceRefresh: true)
                guard !Task.isCancelled else { return }
                applyDiscoveryCatalog(catalog)
                discoveryState = .loaded
            } catch {
                guard !Task.isCancelled else { return }
                discoveryState = .failed(SecretRedactor.redact(error.localizedDescription))
            }
        }
    }

    func gogRevivedAvailability(for game: AppleGamingWikiGame) -> GOGRevivedAvailability {
        discoveryGOGRevivedAvailability[game.id] ?? .unknown
    }

    func ensureGOGRevivedAvailability(for game: AppleGamingWikiGame) async {
        guard discoveryGOGRevivedAvailability[game.id] == nil,
              discoveryGOGRevivedLoads.insert(game.id).inserted else { return }
        discoveryGOGRevivedAvailability[game.id] = .checking
        defer {
            discoveryGOGRevivedLoads.remove(game.id)
            if Task.isCancelled, discoveryGOGRevivedAvailability[game.id] == .checking {
                discoveryGOGRevivedAvailability.removeValue(forKey: game.id)
            }
        }

        do {
            let entry = try await services.gogRevivedCatalog.lookup(named: game.title)
            guard !Task.isCancelled else { return }
            discoveryGOGRevivedAvailability[game.id] = entry.map(GOGRevivedAvailability.available) ?? .notFound
        } catch {
            guard !Task.isCancelled else { return }
            discoveryGOGRevivedAvailability[game.id] = .unavailable
        }
    }

    func loadDiscoveryMetadata(for game: AppleGamingWikiGame) {
        Task { await ensureDiscoveryMetadata(for: game) }
    }

    func ensureDiscoveryMetadata(for game: AppleGamingWikiGame) async {
        guard discoveryMetadata[game.id] == nil else { return }
        guard discoveryMetadataLoads.insert(game.id).inserted else {
            await waitForDiscoveryMetadataLoadToFinish(for: game.id)
            guard !Task.isCancelled else { return }
            await ensureDiscoveryMetadata(for: game)
            return
        }
        await discoveryMetadataGate.acquire()
        guard !Task.isCancelled else {
            discoveryMetadataLoads.remove(game.id)
            await discoveryMetadataGate.release()
            return
        }
        let metadata = await services.discoveryCatalog.metadata(for: game, forceRefresh: false)
        guard !Task.isCancelled else {
            discoveryMetadataLoads.remove(game.id)
            await discoveryMetadataGate.release()
            return
        }
        if let metadata {
            unavailableDiscoveryMetadata.remove(game.id)
            cacheDiscoveryMetadata(metadata, for: game.id)
            scheduleDiscoveryCatalogEnrichment()
        } else {
            unavailableDiscoveryMetadata.insert(game.id)
        }
        discoveryMetadataLoads.remove(game.id)
        await discoveryMetadataGate.release()
    }

    func loadMoreDiscoveryGames() {
        guard discoveryState != .loading,
              discoveryPaginationState != .loading,
              let catalog = discoverySourceCatalog ?? discoveryCatalog,
              (catalog.steamOffset ?? 0) < (catalog.steamTotal ?? .max) else { return }
        discoveryPaginationState = .loading
        discoveryPaginationTask?.cancel()
        discoveryPaginationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let loaded = try await services.discoveryCatalog.loadMoreSteam(in: catalog)
                guard !Task.isCancelled else { return }
                applyDiscoveryCatalog(loaded)
                discoveryPaginationState = .loaded
            } catch {
                guard !Task.isCancelled else { return }
                discoveryPaginationState = .failed("Steam catalog could not be loaded: \(error.localizedDescription). Try again.")
            }
        }
    }

    func prepareDiscoverySearch(_ query: String) {
        let hadSearchResults = !discoverySearchResults.isEmpty
        discoverySearchQuery = query
        discoverySearchResults = []
        discoverySearchState = .loading
        discoverySearchMessage = String(localized: "Searching the live Steam macOS catalog…")
        if hadSearchResults { rebuildDiscoveryCatalog() }
    }

    func searchDiscoveryGames(_ query: String) async {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            clearDiscoverySearch()
            return
        }
        prepareDiscoverySearch(query)
        do {
            let games = try await services.discoveryCatalog.searchMacGames(named: query)
            guard !Task.isCancelled, discoverySearchQuery == query else { return }
            discoverySearchResults = games
            discoverySearchState = .loaded
            if !games.isEmpty { rebuildDiscoveryCatalog() }
            discoverySearchMessage = games.count.formatted() + " " + String(localized: "macOS results from Steam; combined with local compatibility records.")
        } catch {
            guard !Task.isCancelled, discoverySearchQuery == query else { return }
            discoverySearchResults = []
            discoverySearchState = .failed(String(localized: "Live Steam search is unavailable."))
            discoverySearchMessage = String(localized: "Live Steam search is unavailable. Showing matches in the saved catalog.")
        }
    }

    func clearDiscoverySearch() {
        let hadSearchResults = !discoverySearchResults.isEmpty
        discoverySearchQuery = ""
        discoverySearchResults = []
        discoverySearchState = .idle
        discoverySearchMessage = nil
        if hadSearchResults { rebuildDiscoveryCatalog() }
    }

    func searchDiscoveryGames(developer: String) async {
        let developer = developer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !developer.isEmpty else {
            discoveryProducerQuery = ""
            discoveryProducerResults = []
            discoveryProducerSearchState = .idle
            return
        }
        discoveryProducerQuery = developer
        discoveryProducerSearchState = .loading
        do {
            let games = try await services.discoveryCatalog.searchMacGames(developer: developer)
            guard !Task.isCancelled, discoveryProducerQuery == developer else { return }
            discoveryProducerResults = games
            discoveryProducerSearchState = .loaded
        } catch {
            guard !Task.isCancelled, discoveryProducerQuery == developer else { return }
            discoveryProducerResults = []
            discoveryProducerSearchState = .failed("Discovery games by this developer could not be loaded.")
        }
    }

    func discoveryGames(developer: String) -> [AppleGamingWikiGame] {
        discoveryProducerQuery == developer.trimmingCharacters(in: .whitespacesAndNewlines)
            ? discoveryProducerResults
            : []
    }

    private func applyDiscoveryCatalog(_ catalog: AppleGamingWikiCatalog) {
        discoverySourceCatalog = catalog
        rebuildDiscoveryCatalog()
    }

    private func rebuildDiscoveryCatalog() {
        guard var value = discoverySourceCatalog else { return }
        var enrichmentChanged = false
        value.games = value.games.map { game in
            let enriched = enrichedDiscoveryGame(game)
            if enriched != game { enrichmentChanged = true }
            return enriched
        }
        // Preserve lightweight fields after the full metadata leaves the bounded cache.
        // Otherwise eviction changes filters and causes cards to jump while browsing.
        if enrichmentChanged { discoverySourceCatalog = value }
        if !discoverySearchResults.isEmpty {
            value.games = AppleGamingWikiDiscoveryService.merge(value.games, discoverySearchResults.map(enrichedDiscoveryGame))
        }
        guard discoveryCatalog != value else { return }
        discoveryCatalog = value
        discoveryCatalogRevision &+= 1
    }

    private func enrichedDiscoveryGame(_ game: AppleGamingWikiGame) -> AppleGamingWikiGame {
        guard let metadata = discoveryMetadata[game.id] else { return game }
        var enriched = game
        enriched.steamAppID = metadata.steamAppID ?? game.steamAppID
        enriched.coverURL = metadata.coverImageURL ?? game.coverURL
        enriched.genres = game.genres?.isEmpty == false ? game.genres : metadata.genres
        return enriched
    }

    private func scheduleDiscoveryCatalogEnrichment() {
        guard discoveryEnrichmentTask == nil else { return }
        discoveryEnrichmentTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            discoveryEnrichmentTask = nil
            rebuildDiscoveryCatalog()
        }
    }

    func isDiscoveryGameSaved(_ game: AppleGamingWikiGame) -> Bool {
        savedDiscoveryGames.contains { $0.id == game.id || (game.steamAppID != nil && $0.steamAppID == game.steamAppID) }
    }

    func toggleDiscoveryGame(_ game: AppleGamingWikiGame) {
        var saved = savedDiscoveryGames
        if isDiscoveryGameSaved(game) {
            saved.removeAll { $0.id == game.id || (game.steamAppID != nil && $0.steamAppID == game.steamAppID) }
        } else {
            var value = game
            if let metadata = discoveryMetadata[game.id] {
                value.steamAppID = metadata.steamAppID ?? value.steamAppID
                value.coverURL = metadata.coverImageURL ?? value.coverURL
                value.genres = metadata.genres ?? value.genres
            }
            saved.append(value)
        }
        do {
            let url = storageLayout.rootURL.appending(path: "Discovery/saved-games.json")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: url, options: .atomic)
            savedDiscoveryGames = saved
        } catch {
            present(error, title: "Couldn’t save Discovery games", stage: "Saving your library")
        }
    }

    func isDiscoveryMetadataLoading(for game: AppleGamingWikiGame) -> Bool {
        discoveryMetadataLoads.contains(game.id)
    }

    func discoveryMetadata(for game: AppleGamingWikiGame) -> DiscoveryGameMetadata? {
        discoveryMetadata[game.id]
    }

    func isDiscoveryMetadataUnavailable(for game: AppleGamingWikiGame) -> Bool {
        unavailableDiscoveryMetadata.contains(game.id)
    }

    func discoveryPriceSummary(for game: AppleGamingWikiGame) -> DiscoveryPriceSummary? {
        discoveryPriceSummaries[game.id]
    }

    func isDiscoveryPriceLoading(for game: AppleGamingWikiGame) -> Bool {
        discoveryPriceLoads.contains(game.id) || discoveryOffersLoads.contains(game.id)
    }

    func invalidateDiscoveryPrices() {
        discoveryPriceSummaries.removeAll()
        discoveryPriceAccessOrder.removeAll()
        discoveryPriceLoads.removeAll()
        discoveryOffersLoads.removeAll()
        loadedDiscoveryOffers.removeAll()
    }

    func ensureDiscoveryPrice(for game: AppleGamingWikiGame) async {
        guard discoveryPriceSummaries[game.id] == nil else { return }
        guard discoveryPriceLoads.insert(game.id).inserted else {
            await waitForDiscoveryPriceLoadToFinish(for: game.id)
            guard !Task.isCancelled else { return }
            await ensureDiscoveryPrice(for: game)
            return
        }
        await discoveryPriceGate.acquire()
        guard !Task.isCancelled else {
            discoveryPriceLoads.remove(game.id)
            await discoveryPriceGate.release()
            return
        }
        var resolvedGame = game
        if let metadata = discoveryMetadata[game.id] {
            resolvedGame.steamAppID = metadata.steamAppID ?? game.steamAppID
        }
        let summary = await services.discoveryPricing.loadOverview(for: resolvedGame)
        discoveryPriceLoads.remove(game.id)
        if !Task.isCancelled, let summary {
            cacheDiscoveryPriceSummary(summary, for: game.id)
        }
        await discoveryPriceGate.release()
    }

    func ensureDiscoveryOffers(for game: AppleGamingWikiGame) async {
        await ensureDiscoveryPrice(for: game)
        guard !Task.isCancelled else { return }
        guard var summary = discoveryPriceSummaries[game.id],
              !loadedDiscoveryOffers.contains(game.id),
              discoveryOffersLoads.insert(game.id).inserted else { return }
        guard !Task.isCancelled else {
            discoveryOffersLoads.remove(game.id)
            return
        }
        let offers = await services.discoveryPricing.loadOffers(for: summary.itadGameID)
        discoveryOffersLoads.remove(game.id)
        guard !Task.isCancelled, let offers else { return }
        summary.offers = offers
        cacheDiscoveryPriceSummary(summary, for: game.id)
        loadedDiscoveryOffers.insert(game.id)
    }

    func loadDiscoveryPriceHistory(for game: AppleGamingWikiGame, since: Date?) async -> [ITADPriceHistoryPoint]? {
        await ensureDiscoveryPrice(for: game)
        guard !Task.isCancelled,
              let itadGameID = discoveryPriceSummaries[game.id]?.itadGameID else { return nil }
        return await services.discoveryPricing.loadHistory(for: itadGameID, since: since)
    }

    func discoveryStoreDetails(for game: AppleGamingWikiGame) async -> StoreLibraryGame? {
        guard !Task.isCancelled else { return nil }
        let details: StoreLibraryGame?
        if let appID = game.steamAppID ?? discoveryMetadata[game.id]?.steamAppID {
            details = await services.steamLibrary.loadDetails(
                for: StoreLibraryGame(provider: .steam, externalID: appID, name: game.title)
            )
        } else {
            details = await services.steamLibrary.searchStoreGame(named: game.title)
        }
        guard var details else { return nil }
        guard !Task.isCancelled else { return nil }
        details.currentPlayerCount = await services.steamLibrary.loadCurrentPlayerCount(appID: details.externalID)
        guard !Task.isCancelled else { return nil }
        return details
    }

    private func cacheDiscoveryMetadata(_ metadata: DiscoveryGameMetadata, for id: String) {
        discoveryMetadata[id] = metadata
        discoveryMetadataAccessOrder.removeAll { $0 == id }
        discoveryMetadataAccessOrder.append(id)
        while discoveryMetadataAccessOrder.count > Self.discoveryMetadataMemoryLimit {
            let evictedID = discoveryMetadataAccessOrder.removeFirst()
            discoveryMetadata.removeValue(forKey: evictedID)
        }
    }

    private func waitForDiscoveryMetadataLoadToFinish(for id: String) async {
        while discoveryMetadataLoads.contains(id) {
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                return
            }
        }
    }

    private func waitForDiscoveryPriceLoadToFinish(for id: String) async {
        while discoveryPriceLoads.contains(id) {
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                return
            }
        }
    }

    private func cacheDiscoveryPriceSummary(_ summary: DiscoveryPriceSummary, for id: String) {
        discoveryPriceSummaries[id] = summary
        discoveryPriceAccessOrder.removeAll { $0 == id }
        discoveryPriceAccessOrder.append(id)
        while discoveryPriceAccessOrder.count > Self.discoveryPriceMemoryLimit {
            let evictedID = discoveryPriceAccessOrder.removeFirst()
            discoveryPriceSummaries.removeValue(forKey: evictedID)
            loadedDiscoveryOffers.remove(evictedID)
        }
    }

    func addDiscoveryGameToLibrary(_ game: AppleGamingWikiGame, details: StoreLibraryGame) {
        guard !storeGames.contains(where: {
            $0.provider == details.provider && $0.externalID == details.externalID
        }) else { return }
        storeGames.append(details)
        storeGames.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if !isDiscoveryGameSaved(game) { toggleDiscoveryGame(game) }
        save()
        SoundService.shared.play(.confirmation)
    }
    func activePlaySessionStart(for game: StoreLibraryGame) -> Date? {
        guard let application = linkedApplication(for: game), activePlaySessions[application.id] != nil else { return nil }
        return storeGames.first(where: {
            $0.provider == game.provider && $0.externalID == game.externalID
        })?.activePlaySession?.startedAt
    }
    func activePlaySessionElapsed(for game: StoreLibraryGame) -> TimeInterval? {
        guard let application = linkedApplication(for: game),
              let active = activePlaySessions[application.id],
              let session = storeGames.first(where: {
                  $0.provider == game.provider && $0.externalID == game.externalID
              })?.playSessions?.first(where: { $0.id == active.sessionID }) else { return nil }
        let components = active.checkpointInstant.duration(to: ContinuousClock().now).components
        return session.duration
            + max(0, Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000)
    }
    func isFavorite(key: String) -> Bool { favoriteKeys.contains(key) }

    func auxiliaryExecutables(for application: WindowsApplication) -> [AuxiliaryExecutable] {
        application.resolvedAuxiliaryExecutables.filter {
            FileManager.default.fileExists(atPath: $0.executablePath)
        }
    }

    /// Changes the executable used by the main Play action while keeping the
    /// other discovered executables as auxiliary game actions. Provider launch
    /// plans must not replace an explicit user choice on the next launch.
    func setPrimaryExecutable(_ requestedURL: URL, for applicationID: UUID) {
        let selected = requestedURL.standardizedFileURL
        guard let index = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        let application = applications[index]
        guard !application.isSteamRuntimeHost,
              !application.isInstallerOnly,
              application.status != .running,
              !application.status.isBusy,
              selected.pathExtension.caseInsensitiveCompare("exe") == .orderedSame,
              FileManager.default.fileExists(atPath: selected.path),
              ExecutableDiscovery.isEligibleExecutablePath(selected.lastPathComponent) else {
            presentedIssue = BorealIssue(
                title: String(localized: "This executable couldn’t be selected"),
                stage: String(localized: "Validating the Windows executable for the main Play action."),
                recovery: String(localized: "Choose an existing Windows .exe file, not an installer, updater, helper, or uninstaller."),
                technicalDetails: selected.path
            )
            return
        }

        let previousRoot = auxiliarySearchRoot(for: application)
        let searchRoot = isWithin(selected, root: previousRoot)
            ? previousRoot
            : selected.deletingLastPathComponent().standardizedFileURL
        applications[index].executablePath = selected.path
        applications[index].usesCustomLaunchExecutable = true
        applications[index].auxiliaryExecutables = nil
        applications[index].status = .ready
        applications[index].lastResult = String(
            format: String(localized: "Main executable changed to %@"),
            selected.lastPathComponent
        )
        applications[index].lastExitCode = nil
        applications[index].lastFailureStage = nil
        applications[index].lastErrorDetail = nil
        executionStates[applicationID] = .idle
        lastLaunchDiagnoses[applicationID] = nil
        lastLaunchPlans[applicationID] = nil

        if let provider = application.storeProvider,
           let externalID = application.storeExternalID,
           let game = storeGames.first(where: { $0.provider == provider && $0.externalID == externalID }),
           let installation = installation(for: game),
           isWithin(selected, root: InstallationStateResolver.resolvedLocation(for: installation, layout: storageLayout)) {
            let platform = installation.platform
            recordInstallation(
                for: game,
                location: InstallationStateResolver.resolvedLocation(for: installation, layout: storageLayout),
                platform: platform,
                environmentID: application.environmentID,
                executable: selected
            )
        }
        save()

        Task { [weak self] in
            guard let self else { return }
            await refreshAuxiliaryExecutables(for: applicationID, searchRoot: searchRoot)
            save()
        }
    }

    func runAuxiliaryExecutable(_ action: AuxiliaryExecutable, for applicationID: UUID) {
        Task { await runAuxiliaryExecutableAsync(action, for: applicationID) }
    }

    private func isWithin(_ child: URL, root: URL) -> Bool {
        let childPath = child.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        return childPath == rootPath || childPath.hasPrefix(rootPath + "/")
    }

    func runWindowsInstaller(_ installer: URL, for applicationID: UUID) {
        Task { await runWindowsInstallerAsync(installer, for: applicationID) }
    }

    func dlssUnlockerInstalled(for application: WindowsApplication) -> Bool {
        guard GameLaunchCompatibility.supportsDLSSUnlocker(for: application),
              let environmentRecord = environment(id: application.environmentID),
              let managed = managedEnvironment(from: environmentRecord),
              let executable = dlssUnlockerExecutable(for: application, in: managed) else { return false }
        return GameLaunchCompatibility.isDLSSUnlockerInstalled(nextTo: executable)
    }

    func installDLSSUnlocker(_ archive: URL, for applicationID: UUID) {
        Task { await installDLSSUnlockerAsync(archive, for: applicationID) }
    }

    func uninstallDLSSUnlocker(for applicationID: UUID) {
        Task { await uninstallDLSSUnlockerAsync(for: applicationID) }
    }

    func toggleFavorite(key: String) {
        if favoriteKeys.contains(key) { favoriteKeys.remove(key) }
        else { favoriteKeys.insert(key) }
        save()
    }

    func removeFromLibrary(key: String) {
        hiddenLibraryKeys.insert(key)
        favoriteKeys.remove(key)
        save()
    }

    func setCustomArtwork(from sourceURL: URL, for applicationID: UUID) {
        do {
            let data = try Data(contentsOf: sourceURL)
            saveCustomArtwork(originalData: data, renderedData: data, crop: .centered, for: applicationID)
        } catch {
            present(error, title: "Boreal couldn’t set the custom cover", stage: "Reading custom artwork")
        }
    }

    func setCustomArtwork(from sourceURL: URL, forStoreGameID gameID: UUID) {
        do {
            let data = try Data(contentsOf: sourceURL)
            saveCustomArtwork(originalData: data, renderedData: data, crop: .centered, forStoreGameID: gameID)
        } catch {
            present(error, title: "Boreal couldn’t set the custom cover", stage: "Reading custom artwork")
        }
    }

    func saveCustomArtwork(
        originalData: Data,
        renderedData: Data,
        crop: ArtworkCrop,
        for applicationID: UUID
    ) {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        do {
            let paths = try persistCustomArtwork(originalData: originalData, renderedData: renderedData, for: applicationID)
            applications[index].customArtworkPath = paths.processed
            applications[index].customArtworkOriginalPath = paths.original
            applications[index].customArtworkCrop = crop
            if let reference = applications[index].storeReference,
               let gameIndex = storeGames.firstIndex(where: { $0.storeReference == reference }) {
                storeGames[gameIndex].customArtworkPath = paths.processed
                storeGames[gameIndex].customArtworkOriginalPath = paths.original
                storeGames[gameIndex].customArtworkCrop = crop
            }
            save()
        } catch {
            present(error, title: "Boreal couldn’t save the custom cover", stage: "Writing custom artwork")
        }
    }

    func saveCustomArtwork(
        originalData: Data,
        renderedData: Data,
        crop: ArtworkCrop,
        forStoreGameID gameID: UUID
    ) {
        guard let index = storeGames.firstIndex(where: { $0.id == gameID }) else { return }
        do {
            let paths = try persistCustomArtwork(originalData: originalData, renderedData: renderedData, for: gameID)
            storeGames[index].customArtworkPath = paths.processed
            storeGames[index].customArtworkOriginalPath = paths.original
            storeGames[index].customArtworkCrop = crop
            if let applicationIndex = applications.firstIndex(where: { $0.storeReference == storeGames[index].storeReference }) {
                applications[applicationIndex].customArtworkPath = paths.processed
                applications[applicationIndex].customArtworkOriginalPath = paths.original
                applications[applicationIndex].customArtworkCrop = crop
            }
            save()
        } catch {
            present(error, title: "Boreal couldn’t save the custom cover", stage: "Writing custom artwork")
        }
    }

    func resetCustomArtwork(for applicationID: UUID) {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        let oldPaths = [applications[index].customArtworkPath, applications[index].customArtworkOriginalPath].compactMap { $0 }
        applications[index].customArtworkPath = nil
        applications[index].customArtworkOriginalPath = nil
        applications[index].customArtworkCrop = nil
        if let reference = applications[index].storeReference,
           let gameIndex = storeGames.firstIndex(where: { $0.storeReference == reference }) {
            storeGames[gameIndex].customArtworkPath = nil
            storeGames[gameIndex].customArtworkOriginalPath = nil
            storeGames[gameIndex].customArtworkCrop = nil
        }
        removeCustomArtworkFiles(oldPaths, for: applicationID)
        save()
    }

    func resetCustomArtwork(forStoreGameID gameID: UUID) {
        guard let index = storeGames.firstIndex(where: { $0.id == gameID }) else { return }
        let oldPaths = [storeGames[index].customArtworkPath, storeGames[index].customArtworkOriginalPath].compactMap { $0 }
        storeGames[index].customArtworkPath = nil
        storeGames[index].customArtworkOriginalPath = nil
        storeGames[index].customArtworkCrop = nil
        if let applicationIndex = applications.firstIndex(where: { $0.storeReference == storeGames[index].storeReference }) {
            applications[applicationIndex].customArtworkPath = nil
            applications[applicationIndex].customArtworkOriginalPath = nil
            applications[applicationIndex].customArtworkCrop = nil
        }
        removeCustomArtworkFiles(oldPaths, for: gameID)
        save()
    }

    private func persistCustomArtwork(originalData: Data, renderedData: Data, for targetID: UUID) throws -> (original: String, processed: String) {
        let directory = storageLayout.rootURL.appending(path: "Artwork/Custom/\(targetID.uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let originalURL = directory.appending(path: "cover-original", directoryHint: .notDirectory)
        let processedURL = directory.appending(path: "cover.png", directoryHint: .notDirectory)
        try originalData.write(to: originalURL, options: .atomic)
        try renderedData.write(to: processedURL, options: .atomic)
        return (originalURL.path, processedURL.path)
    }

    private func removeCustomArtworkFiles(_ paths: [String], for targetID: UUID) {
        for path in paths { try? FileManager.default.removeItem(at: URL(fileURLWithPath: path)) }
        let directory = storageLayout.rootURL.appending(path: "Artwork/Custom/\(targetID.uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: directory)
    }

    func performanceLogURL(for applicationID: UUID) -> URL? {
        if let url = performanceLogURLs[applicationID] ?? activeSessions[applicationID]?.stderrLog { return url }
        guard let app = application(id: applicationID),
              let logsPath = environment(id: app.environmentID)?.logsPath else { return nil }
        let logsURL = URL(fileURLWithPath: logsPath, isDirectory: true)
        return (try? FileManager.default.contentsOfDirectory(
            at: logsURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ))?
        .filter { $0.lastPathComponent.hasPrefix("launch-") && $0.lastPathComponent.hasSuffix(".stderr.log") }
        .max { lhs, rhs in
            let left = try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let right = try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return (left ?? .distantPast) < (right ?? .distantPast)
        }
    }

    func performanceProcessIDs(for applicationID: UUID) -> [Int32] {
        performanceProcessIDs[applicationID] ?? []
    }

    func overlayGraphics(for applicationID: UUID) -> OverlayGraphicsDescriptor {
        guard let application = application(id: applicationID) else { return .unavailable }
        let plan = lastLaunchPlans[applicationID]
        let environmentName = environment(id: application.environmentID)?.runtime
        let gameAPI = plan?.directXAPI.displayName ?? "—"
        let translator = plan?.graphicsStack?.backend.displayName
            ?? plan?.graphicsBackend.displayName
            ?? application.graphics
        let hostAPI = plan?.graphicsStack?.hostAPI.displayName ?? "—"
        let runtime = environmentName ?? plan?.runtimeID ?? "—"
        return OverlayGraphicsDescriptor(gameAPI: gameAPI, translator: translator, hostAPI: hostAPI, runtime: runtime)
    }

    /// Process discovery is intentionally independent of overlay rendering.
    /// Wine/Steam can take several seconds to hand the launch request to the
    /// actual game, so refresh the exact executable match while it is running.
    private func startPerformanceProcessTracking(
        session: WindowsProcessSession,
        environment: ManagedBorealEnvironment,
        runtime: InstalledRuntime,
        appID: UUID
    ) {
        performanceProcessTasks[appID]?.cancel()
        performanceProcessIDs[appID] = []
        observedGameProcesses.remove(appID)
        performanceProcessTasks[appID] = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let ids = await self.services.processRunner.gameProcessIDs(
                    session: session, environment: environment, runtime: runtime
                )
                guard !Task.isCancelled else { return }
                self.performanceProcessIDs[appID] = ids
                FrameGenerationCoordinator.shared.updateGamePIDs(
                    applicationID: appID,
                    gamePIDs: ids
                )
                if !ids.isEmpty,
                   let processName = session.processExecutableName,
                   self.observedGameProcesses.insert(appID).inserted,
                   let index = self.applications.firstIndex(where: { $0.id == appID }) {
                    if let report = self.applications[index].lastGraphicsResolution,
                       let key = report.key(for: report.selected.stack.backend) {
                        self.recordGraphicsResult(appID: appID, key: key, outcome: .processObserved, logURL: self.performanceLogURLs[appID])
                    }
                    self.applications[index].lastResult = "Running \(processName)"
                    self.applications[index].lastErrorDetail = nil
                    self.save()
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func stopPerformanceProcessTracking(for appID: UUID) {
        performanceProcessTasks[appID]?.cancel()
        performanceProcessTasks[appID] = nil
        performanceProcessIDs[appID] = nil
        observedGameProcesses.remove(appID)
    }

    func refreshSteamMetadataIfNeeded(for game: StoreLibraryGame) {
        guard game.provider == .steam,
              (game.screenshotURLs?.isEmpty != false || game.videos?.isEmpty != false),
              steamMetadataRefreshes.insert(game.externalID).inserted else { return }
        Task {
            let refreshed = await services.steamLibrary.loadDetails(for: game)
            guard let index = storeGames.firstIndex(where: {
                $0.provider == .steam && $0.externalID == game.externalID
            }) else { return }
            var value = refreshed
            value.id = storeGames[index].id
            value.preserveMeasuredActivity(from: storeGames[index])
            value.customArtworkPath = storeGames[index].customArtworkPath
            value.customArtworkOriginalPath = storeGames[index].customArtworkOriginalPath
            value.customArtworkCrop = storeGames[index].customArtworkCrop
            storeGames[index] = value
            save()
        }
    }

    /// GOG and Epic catalog responses can omit the presentation fields used by
    /// the product card. Steam is used only as a field-level fallback; the
    /// game's provider and identity remain GOG/Epic.
    func refreshSteamPresentationFallbackIfNeeded(for game: StoreLibraryGame) {
        let reference = game.storeReference
        guard [.epic, .gog].contains(reference.provider),
              let currentGame = storeGames.first(where: { $0.storeReference == reference }),
              Self.needsSteamPresentationFallback(currentGame),
              steamPresentationFallbacks.insert(storePresentationKey(for: currentGame)).inserted else { return }
        let linkedTitle = linkedApplication(for: currentGame)?.name
        let searchTitles = [currentGame.name, linkedTitle]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .reduce(into: [String]()) { result, title in
                if !result.contains(title) { result.append(title) }
            }

        Task { [weak self] in
            guard let self else { return }
            var fallback: StoreLibraryGame?
            for title in searchTitles {
                if let match = await self.services.steamLibrary.searchStoreGame(named: title) {
                    fallback = match
                    break
                }
            }
            guard let fallback,
                  let index = self.storeGames.firstIndex(where: { $0.storeReference == reference }) else { return }
            var value = self.storeGames[index]
            guard Self.mergeSteamPresentationFallback(from: fallback, into: &value) else { return }
            self.storeGames[index] = value
            self.save()
        }
    }

    private func storePresentationKey(for game: StoreLibraryGame) -> String {
        "\(game.provider.rawValue)::\(game.externalID)"
    }

    private static func needsSteamPresentationFallback(_ game: StoreLibraryGame) -> Bool {
        guard [.epic, .gog].contains(game.provider) else { return false }
        return isMissingPresentationText(game.summary)
            || isMissingPresentationURL(game.portraitImageURL)
            || isMissingPresentationURL(game.headerImageURL)
            || isMissingPresentationURL(game.backgroundImageURL)
            || !hasUsableMedia(game.screenshotURLs)
            || !hasUsableVideos(game.videos)
    }

    private static func mergeSteamPresentationFallback(
        from fallback: StoreLibraryGame,
        into game: inout StoreLibraryGame
    ) -> Bool {
        let original = game
        if isMissingPresentationText(game.developer) { game.developer = fallback.developer }
        if isMissingPresentationText(game.summary) { game.summary = fallback.summary }
        if isMissingPresentationText(game.artworkPath) { game.artworkPath = fallback.artworkPath }
        if isMissingPresentationURL(game.portraitImageURL) { game.portraitImageURL = fallback.portraitImageURL }
        if isMissingPresentationURL(game.headerImageURL) { game.headerImageURL = fallback.headerImageURL }
        if isMissingPresentationURL(game.backgroundImageURL) { game.backgroundImageURL = fallback.backgroundImageURL }
        if !hasUsableMedia(game.screenshotURLs) { game.screenshotURLs = fallback.screenshotURLs }
        if !hasUsableVideos(game.videos) { game.videos = fallback.videos }
        return game != original
    }

    private static func isMissingPresentationText(_ value: String?) -> Bool {
        value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
    }

    private static func isMissingPresentationURL(_ value: String?) -> Bool {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty,
              let url = URL(string: value) else { return true }
        return url.scheme == nil
    }

    private static func hasUsableMedia(_ values: [String]?) -> Bool {
        values?.contains { !isMissingPresentationURL($0) } == true
    }

    private static func hasUsableVideos(_ values: [StoreVideo]?) -> Bool {
        values?.contains {
            !isMissingPresentationURL($0.videoURL) || !isMissingPresentationURL($0.thumbnailURL)
        } == true
    }

    func loadSteamCurrentPlayerCountIfNeeded(for gameID: UUID) async {
        guard let game = storeGame(id: gameID),
              game.provider == .steam else { return }
        let count = await services.steamLibrary.loadCurrentPlayerCount(appID: game.externalID)
        guard let index = storeGames.firstIndex(where: { $0.id == gameID }) else { return }
        storeGames[index].currentPlayerCount = count
        save()
    }

    func loadStoreGameSizeIfNeeded(for gameID: UUID) async {
        guard let game = storeGame(id: gameID) else { return }
        let platform = preferredStoreInstallationPlatform(for: game)
        if let cached = game.sizeEstimate,
           cached.platform == platform,
           Date.now.timeIntervalSince(cached.fetchedAt) < 86_400 {
            return
        }
        let key = "\(storeOperationKey(for: game))::\(platform.rawValue)"
        guard storeSizeEstimateLoads.insert(key).inserted else { return }
        defer { storeSizeEstimateLoads.remove(key) }
        await storeSizeEstimateGate.acquire()

        let estimate: StoreGameSizeEstimate?
        do {
            let provider = try services.storeProviders.provider(for: game.provider)
            estimate = try await provider.sizeEstimate(for: game, platform: platform)
        } catch {
            await storeSizeEstimateGate.release()
            return
        }
        await storeSizeEstimateGate.release()
        guard let estimate,
              let index = storeGames.firstIndex(where: { $0.id == gameID }) else { return }
        storeGames[index].sizeEstimate = estimate
        save()
    }

    func loadGOGContentSystemBuild(for game: StoreLibraryGame) async throws -> GOGContentSystemBuild {
        guard game.provider == .gog else { throw GameStoreProviderError.unsupported(game.provider, "GOG Content System builds") }
        let platform = installedPlatform(for: game) ?? preferredStoreInstallationPlatform(for: game)
        return try await services.gogLibrary.contentSystemBuild(
            appID: game.externalID,
            platform: platform,
            installationURL: installedLocation(for: game)
        )
    }

    func loadGOGContentSystemFiles(for game: StoreLibraryGame, buildID: String) async throws -> [GOGContentSystemFile] {
        guard game.provider == .gog else { throw GameStoreProviderError.unsupported(game.provider, "GOG Content System manifests") }
        let platform = installedPlatform(for: game) ?? preferredStoreInstallationPlatform(for: game)
        return try await services.gogLibrary.contentSystemFiles(
            appID: game.externalID,
            platform: platform,
            buildID: buildID,
            installationURL: installedLocation(for: game)
        )
    }
    func linkedApplication(for game: StoreLibraryGame) -> WindowsApplication? {
        applications.first {
            $0.status != .unavailable
                && $0.installerPath != "steam-windows-client"
                && $0.storeProvider == game.provider
                && $0.storeExternalID == game.externalID
        }
    }

    func isWitcher3GraphicsFixReady(for game: StoreLibraryGame) -> Bool {
        guard Witcher3Adapter.supports(game: game),
              let application = linkedApplication(for: game),
              let environment = environment(id: application.environmentID) else { return false }
        let profile = compatibilityProfile(for: application)
        let runtimeID = profile.runtimeIDOverride ?? environment.runtimeID
        guard let runtimeID,
              let runtime = runtimeStatuses.first(where: {
                  $0.id == runtimeID
                      && $0.source == .installed
                      && $0.state == .installed
                      && $0.isVerified
              }),
              runtime.engine == .gamePortingToolkit,
              runtime.features?.hasVerifiedD3DMetal == true else { return false }

        let gameProfile = GameGraphicsProfiles.profile(for: application)
        let backend = GameGraphicsProfiles.requestedBackend(profile.graphicsBackend, for: gameProfile)
        if backend == .automatic {
            // Automatic chooses verified D3DMetal first for a GPTK runtime.
            return true
        }
        return backend == .d3dMetal
    }

    // MARK: - Mods

    func supportsMods(for game: StoreLibraryGame) -> Bool {
        modGameContext(for: game) != nil
    }

    /// Keeps the Mods entry point visible when Boreal can identify the game,
    /// even if its verified mod runtime is not available for that edition.
    func shouldShowModsTab(for game: StoreLibraryGame) -> Bool {
        supportsMods(for: game)
            || GTAIVModAdapter.supports(game: game)
            || Witcher2Adapter.supports(game: game)
            || Witcher3Adapter.supports(game: game)
            || GTASAModLoaderAdapter.isDefinitiveEdition(game: game)
    }

    func supportsGOGAudioLanguages(for game: StoreLibraryGame) -> Bool {
        game.provider == .gog
            && Witcher3Adapter.supports(game: game)
            && isInstalled(game)
            && installedPlatform(for: game) == .windows
            && installedLocation(for: game) != nil
    }

    func additionalGOGContent(for game: StoreLibraryGame) async throws -> [GOGAdditionalContentGroup] {
        guard game.provider == .gog else { throw CocoaError(.featureUnsupported) }
        return try await services.gogLibrary.additionalContent(appID: game.externalID)
    }

    func downloadedGOGAdditionalContentFiles(
        for game: StoreLibraryGame,
        groupID: String,
        item: GOGAdditionalContentItem
    ) -> [URL] {
        let directory = gogAdditionalContentDirectory(for: game, groupID: groupID, item: item)
        guard FileManager.default.fileExists(atPath: directory.path),
              let enumerator = FileManager.default.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
              ) else { return [] }
        return enumerator.compactMap { value in
            guard let url = value as? URL,
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            return url
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func gogAdditionalContentDownloadState(
        for game: StoreLibraryGame,
        groupID: String,
        item: GOGAdditionalContentItem
    ) -> GOGAdditionalContentDownloadState? {
        gogAdditionalContentDownloads[gogAdditionalContentDownloadKey(for: game, groupID: groupID, item: item)]
    }

    func isGOGAdditionalContentDownloaded(
        for game: StoreLibraryGame,
        groupID: String,
        item: GOGAdditionalContentItem
    ) -> Bool {
        let directory = gogAdditionalContentDirectory(for: game, groupID: groupID, item: item)
        let marker = directory.appending(path: ".boreal-gog-content-complete")
        guard let data = try? Data(contentsOf: marker),
              let relativePaths = try? JSONDecoder().decode([String].self, from: data),
              !relativePaths.isEmpty else { return false }
        return relativePaths.allSatisfy { relativePath in
            let fileURL = directory.appending(path: relativePath).standardizedFileURL
            guard fileURL.path.hasPrefix(directory.standardizedFileURL.path + "/"),
                  let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) else { return false }
            return values.isRegularFile == true && (values.fileSize ?? 0) > 0
        }
    }

    func downloadGOGAdditionalContent(
        _ item: GOGAdditionalContentItem,
        groupID: String,
        for game: StoreLibraryGame
    ) {
        guard game.provider == .gog else { return }
        let key = gogAdditionalContentDownloadKey(for: game, groupID: groupID, item: item)
        guard gogAdditionalContentDownloadTasks[key] == nil else { return }
        let totalBytes = !item.files.isEmpty && item.files.allSatisfy { $0.sizeBytes != nil }
            ? item.files.compactMap(\.sizeBytes).reduce(Int64(0), +)
            : nil
        let token = UUID()
        gogAdditionalContentDownloadTokens[key] = token
        gogAdditionalContentDownloads[key] = GOGAdditionalContentDownloadState(
            phase: .downloading,
            totalBytes: totalBytes
        )

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.services.gogLibrary.downloadAdditionalContent(
                    appID: game.externalID,
                    groupID: groupID,
                    item: item,
                    destinationRoot: self.gogAdditionalContentDirectory(for: game, groupID: groupID, item: item),
                    progress: { transferredBytes, totalBytes, networkBytesPerSecond in
                        await self.updateGOGAdditionalContentDownloadProgress(
                            key: key,
                            token: token,
                            transferredBytes: transferredBytes,
                            totalBytes: totalBytes,
                            networkBytesPerSecond: networkBytesPerSecond
                        )
                    }
                )
                guard self.gogAdditionalContentDownloadTokens[key] == token else { return }
                var state = self.gogAdditionalContentDownloads[key]
                    ?? GOGAdditionalContentDownloadState(phase: .downloaded)
                state.phase = .downloaded
                if let totalBytes = state.totalBytes { state.transferredBytes = totalBytes }
                state.error = nil
                self.gogAdditionalContentDownloads[key] = state
            } catch {
                guard self.gogAdditionalContentDownloadTokens[key] == token else { return }
                var state = self.gogAdditionalContentDownloads[key]
                    ?? GOGAdditionalContentDownloadState(phase: .failed)
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    state.phase = .cancelled
                    state.error = nil
                } else {
                    state.phase = .failed
                    state.error = error.localizedDescription
                }
                self.gogAdditionalContentDownloads[key] = state
            }
            self.gogAdditionalContentDownloadTasks[key] = nil
            self.gogAdditionalContentDownloadTokens[key] = nil
        }
        gogAdditionalContentDownloadTasks[key] = task
    }

    func cancelGOGAdditionalContentDownload(
        for game: StoreLibraryGame,
        groupID: String,
        item: GOGAdditionalContentItem
    ) {
        let key = gogAdditionalContentDownloadKey(for: game, groupID: groupID, item: item)
        guard gogAdditionalContentDownloadTasks[key] != nil else { return }
        gogAdditionalContentDownloadTokens[key] = nil
        gogAdditionalContentDownloadTasks[key]?.cancel()
        gogAdditionalContentDownloadTasks[key] = nil
        var state = gogAdditionalContentDownloads[key]
            ?? GOGAdditionalContentDownloadState(phase: .cancelled)
        state.phase = .cancelled
        state.error = nil
        gogAdditionalContentDownloads[key] = state
    }

    private func updateGOGAdditionalContentDownloadProgress(
        key: String,
        token: UUID,
        transferredBytes: Int64,
        totalBytes: Int64?,
        networkBytesPerSecond: Double?
    ) {
        guard gogAdditionalContentDownloadTokens[key] == token,
              var state = gogAdditionalContentDownloads[key],
              state.phase == .downloading else { return }
        let isCurrentProgress = transferredBytes >= state.transferredBytes
        state.transferredBytes = max(state.transferredBytes, transferredBytes)
        if let totalBytes, totalBytes > 0 { state.totalBytes = totalBytes }
        if isCurrentProgress, let networkBytesPerSecond, networkBytesPerSecond > 0 {
            state.networkBytesPerSecond = networkBytesPerSecond
        }
        gogAdditionalContentDownloads[key] = state
    }

    private func gogAdditionalContentDownloadKey(
        for game: StoreLibraryGame,
        groupID: String,
        item: GOGAdditionalContentItem
    ) -> String {
        "\(game.externalID):\(groupID):\(item.id)"
    }

    func installGOGAdditionalContent(_ installer: URL, for game: StoreLibraryGame) {
        guard game.provider == .gog,
              isInstalled(game),
              installedPlatform(for: game) == .windows else { return }
        let installationRoot = installedLocation(for: game)
        guard let installationRoot, isDirectory(installationRoot) else {
            presentedIssue = BorealIssue(
                title: "\(game.name) installation couldn’t be found",
                stage: "Preparing the GOG patch or DLC installer.",
                recovery: "Verify or repair the GOG game installation, then try again.",
                technicalDetails: "GOG app ID: \(game.externalID)\nExpected path: \(installationRoot?.path ?? "unavailable")"
            )
            return
        }
        guard let application = linkedApplication(for: game),
              !application.isInstallerOnly,
              !application.isSteamRuntimeHost,
              application.status != .running,
              !application.status.isBusy else { return }
        let target = GOGAdditionalContentInstallTarget(
            appID: game.externalID,
            gameName: game.name,
            installationRoot: installationRoot
        )
        Task { await runWindowsInstallerAsync(installer, for: application.id, gogTarget: target) }
    }

    private func gogAdditionalContentDirectory(
        for game: StoreLibraryGame,
        groupID: String,
        item: GOGAdditionalContentItem
    ) -> URL {
        storageLayout.rootURL
            .appending(path: "Downloads/GOG/Additional Content", directoryHint: .isDirectory)
            .appending(path: Self.gogAdditionalContentPathComponent(game.externalID), directoryHint: .isDirectory)
            .appending(path: Self.gogAdditionalContentPathComponent(groupID), directoryHint: .isDirectory)
            .appending(path: Self.gogAdditionalContentPathComponent(item.id), directoryHint: .isDirectory)
            .standardizedFileURL
    }

    private nonisolated static func gogAdditionalContentPathComponent(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        let result = value.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }.joined()
        return result.isEmpty || result == "." || result == ".." ? "content" : result
    }

    func availableGOGAudioLanguages(for game: StoreLibraryGame) async throws -> [String] {
        guard supportsGOGAudioLanguages(for: game) else {
            throw CocoaError(.featureUnsupported)
        }
        return try await services.gogLibrary.availableLanguages(appID: game.externalID)
    }

    func installGOGAudioLanguage(_ languageCode: String, for game: StoreLibraryGame) {
        let key = storeOperationKey(for: game)
        guard supportsGOGAudioLanguages(for: game),
              game.resolvedEntitlementState.isUsable,
              storeGameOperations[key] == nil,
              linkedApplication(for: game)?.status.isBusy != true,
              let installationURL = installedLocation(for: game) else { return }

        let token = UUID()
        storeOperationTokens[key] = token
        storeGameOperations[key] = .installing(StoreGameOperationProgress(
            message: "Preparing GOG audio language…",
            fractionCompleted: nil,
            phase: .preparing
        ))
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let update: @Sendable (StoreGameOperationProgress) async -> Void = { [weak self] progress in
                    await self?.updateMaintenanceProgress(progress, key: key, token: token)
                }
                try await services.gogLibrary.installLanguage(
                    appID: game.externalID,
                    installationURL: installationURL,
                    platform: .windows,
                    languageCode: languageCode,
                    progress: update
                )
                try Task.checkCancellation()
                guard storeOperationTokens[key] == token else { return }
                if let index = installations.firstIndex(where: {
                    $0.gameID == game.id || $0.storeReference == game.storeReference
                }) {
                    installations[index].language = languageCode
                    installations[index].installedSize = GameStorage.allocatedSize(of: installationURL)
                    installations[index].lastSeenAt = .now
                    installations[index].updatedAt = .now
                }
                storeGameOperations[key] = nil
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                save()
                syncLibrary(game.provider)
            } catch is CancellationError {
                finishCancelledStoreOperation(key: key, token: token)
            } catch {
                guard storeOperationTokens[key] == token else { return }
                storeGameOperations[key] = .failed(SecretRedactor.redact(error.localizedDescription))
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                present(
                    error,
                    title: "The GOG audio language couldn’t be installed",
                    stage: "Updating the existing Witcher 3 installation"
                )
            }
        }
        storeOperationTasks[key] = task
    }

    func modGameRoot(for game: StoreLibraryGame) -> URL? {
        modGameContext(for: game)?.gameRoot
    }

    func modState(for game: StoreLibraryGame) -> ModGameState? {
        modStates[game.id]
    }

    func modProfiles(for game: StoreLibraryGame) -> [ModProfileDescriptor] {
        modManager(for: game).profiles(for: game.id)
    }

    func modDeploymentHealth(for game: StoreLibraryGame) -> ModDeploymentHealth? {
        modHealth[game.id]
    }

    func isModOperationActive(for game: StoreLibraryGame) -> Bool {
        modOperationGameIDs.contains(game.id) || modLibraryLoadingGameIDs.contains(game.id)
    }

    func modOperationMessage(for game: StoreLibraryGame) -> String? {
        if let message = modOperationMessages[game.id] {
            return message
        }
        if modLibraryLoadingGameIDs.contains(game.id) {
            return "Loading mods…"
        }
        if modOperationGameIDs.contains(game.id) {
            return "Updating mods…"
        }
        return nil
    }

    func refreshMods(for game: StoreLibraryGame) {
        guard !isModOperationActive(for: game) else { return }
        guard let context = modGameContext(for: game) else {
            modStates[game.id] = nil
            modHealth[game.id] = nil
            return
        }
        let gameID = game.id
        let manager = modManager(for: game)
        guard modLibraryLoadingGameIDs.insert(gameID).inserted else { return }
        Task { @MainActor [weak self] in
            defer { self?.modLibraryLoadingGameIDs.remove(gameID) }
            do {
                let state = try await Task.detached(priority: .utility) {
                    try manager.load(
                        gameID: gameID,
                        gameRoot: context.gameRoot,
                        pluginsFile: context.pluginsFile,
                        profileID: nil,
                        auxiliaryRoot: context.auxiliaryRoot
                    )
                }.value
                var contextualState = state
                contextualState.auxiliaryRoot = context.auxiliaryRoot
                self?.modStates[gameID] = contextualState
                self?.refreshModHealth(for: game, state: contextualState, context: context)
            } catch {
                self?.present(error, title: "Mods couldn’t be loaded", stage: "Reading the mod profile")
            }
        }
    }

    func gtaIVXLiveLessStatus(for game: StoreLibraryGame) -> GTAIVXLiveLessStatus {
        guard GTAIVModAdapter.supports(game: game) else { return .unavailable }
        return gtaIVXLiveLessStatuses[game.id] ?? .checking
    }

    func refreshGTAIVXLiveLess(for game: StoreLibraryGame) {
        guard GTAIVModAdapter.supports(game: game),
              let gameRoot = gtaIVGameRoot(for: game) else {
            gtaIVXLiveLessStatuses[game.id] = .unavailable
            return
        }
        let installer = gtaIVXLiveLessInstaller
        let gameID = game.id
        gtaIVXLiveLessStatuses[gameID] = .checking
        Task { @MainActor [weak self] in
            let status = await Task.detached(priority: .utility) {
                installer.status(gameID: gameID, gameRoot: gameRoot)
            }.value
            self?.gtaIVXLiveLessStatuses[gameID] = status
        }
    }

    func installGTAIVXLiveLess(for game: StoreLibraryGame) {
        guard GTAIVModAdapter.supports(game: game) else { return }
        guard !isGameActive(for: game) else {
            present(GTAIVXLiveLessError.gameActive, title: "XLiveLess couldn’t be installed", stage: "Close GTA IV before changing its game files")
            return
        }
        guard let gameRoot = gtaIVGameRoot(for: game),
              !isModOperationActive(for: game),
              modOperationGameIDs.insert(game.id).inserted else { return }
        let gameID = game.id
        let installer = gtaIVXLiveLessInstaller
        Task { @MainActor [weak self] in
            defer {
                self?.modOperationGameIDs.remove(gameID)
                self?.refreshGTAIVXLiveLess(for: game)
            }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try await installer.install(gameID: gameID, gameRoot: gameRoot)
                }.value
            } catch {
                self?.present(error, title: "XLiveLess couldn’t be installed", stage: "Downloading, validating, and installing xlive.dll")
            }
        }
    }

    func restoreOriginalGTAIVXLiveLess(for game: StoreLibraryGame) {
        guard GTAIVModAdapter.supports(game: game) else { return }
        guard !isGameActive(for: game) else {
            present(GTAIVXLiveLessError.gameActive, title: "XLiveLess couldn’t be removed", stage: "Close GTA IV before changing its game files")
            return
        }
        guard let gameRoot = gtaIVGameRoot(for: game),
              !isModOperationActive(for: game),
              modOperationGameIDs.insert(game.id).inserted else { return }
        let gameID = game.id
        let installer = gtaIVXLiveLessInstaller
        Task { @MainActor [weak self] in
            defer {
                self?.modOperationGameIDs.remove(gameID)
                self?.refreshGTAIVXLiveLess(for: game)
            }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try installer.restoreOriginal(gameID: gameID, gameRoot: gameRoot)
                }.value
            } catch {
                self?.present(error, title: "XLiveLess couldn’t be removed", stage: "Restoring the original xlive.dll")
            }
        }
    }

    private func gtaIVGameRoot(for game: StoreLibraryGame) -> URL? {
        GTAIVModAdapter.gameRoot(
            installationRoot: installedLocation(for: game),
            executable: linkedApplication(for: game).map { URL(fileURLWithPath: $0.executablePath) }
        )
    }

    private func isGameActive(for game: StoreLibraryGame) -> Bool {
        linkedApplication(for: game).map { $0.status == .running || $0.status.isBusy } ?? false
    }

    func inspectModArchive(_ archive: URL, for game: StoreLibraryGame) async -> ModInstallPreview? {
        guard let manager = modManagerIfSupported(for: game) else {
            present(ModManagerError.unsupportedGame(game.name), title: "Mod manager unavailable", stage: "Checking the selected game")
            return nil
        }
        guard !isModOperationActive(for: game), modOperationGameIDs.insert(game.id).inserted else { return nil }
        modOperationMessages[game.id] = "Inspecting \(archive.lastPathComponent)…"
        defer {
            modOperationMessages.removeValue(forKey: game.id)
            modOperationGameIDs.remove(game.id)
        }
        let context = modGameContext(for: game)
        do {
            return try await Task.detached(priority: .userInitiated) {
                try manager.inspect(
                    archive: archive,
                    gameID: game.id,
                    gameRoot: context?.gameRoot,
                    pluginsFile: context?.pluginsFile
                )
            }.value
        } catch {
            present(error, title: "Mod archive couldn’t be read", stage: "Inspecting the archive")
            return nil
        }
    }

    func discardModInstallPreview(_ preview: ModInstallPreview) {
        modManager(for: preview.adapter).discardPreview(preview)
    }

    func installMod(_ preview: ModInstallPreview, for game: StoreLibraryGame) {
        guard preview.gameID == game.id,
              let context = modGameContext(for: game),
              let profileID = modStates[game.id]?.profileID,
              !isModOperationActive(for: game),
              modOperationGameIDs.insert(game.id).inserted else { return }
        let gameID = game.id
        modOperationMessages[gameID] = "Adding \(preview.archiveName)…"
        let manager = modManager(for: game)
        Task { @MainActor [weak self] in
            defer {
                self?.modOperationMessages.removeValue(forKey: gameID)
                self?.modOperationGameIDs.remove(gameID)
            }
            do {
                let state = try await Task.detached(priority: .userInitiated) {
                    var installed = try manager.install(
                        preview: preview,
                        gameRoot: context.gameRoot,
                        pluginsFile: context.pluginsFile,
                        profileID: profileID,
                        auxiliaryRoot: context.auxiliaryRoot
                    )
                    installed.auxiliaryRoot = context.auxiliaryRoot
                    // GTA SA:DE and Skyrim archives are immediately deployed
                    // after every install, including a first install. Skyrim
                    // must publish its enabled plugin list to plugins.txt as
                    // soon as the profile receives a new plugin.
                    if preview.adapter == .gtaSanAndreasDefinitiveEdition
                        || preview.adapter == .skyrimSpecialEdition
                        || preview.isUpdate {
                        return try manager.deploy(
                            state: installed,
                            gameRoot: context.gameRoot,
                            pluginsFile: context.pluginsFile
                        )
                    }
                    return installed
                }.value
                var contextualState = state
                contextualState.auxiliaryRoot = context.auxiliaryRoot
                self?.modStates[gameID] = contextualState
                self?.refreshModHealth(for: game, state: contextualState, context: context)
            } catch {
                self?.present(
                    error,
                    title: preview.isUpdate ? "Mod couldn’t be updated" : "Mod couldn’t be installed",
                    stage: preview.adapter == .gtaSanAndreasDefinitiveEdition
                        || preview.adapter == .skyrimSpecialEdition
                        || preview.isUpdate
                        ? "Installing and verifying the deployed mod archive"
                        : "Staging the mod archive"
                )
                self?.modOperationGameIDs.remove(gameID)
                self?.refreshMods(for: game)
            }
        }
    }

    func setModEnabled(_ enabled: Bool, modID: UUID, for game: StoreLibraryGame) {
        guard var state = modStates[game.id], let index = state.mods.firstIndex(where: { $0.id == modID }) else { return }
        guard !state.mods[index].isExternallyDetected || state.adapter == .witcher3 else { return }
        state.mods[index].enabled = enabled
        persistModState(state, for: game)
    }

    func setModVersion(_ version: String?, modID: UUID, for game: StoreLibraryGame) {
        guard var state = modStates[game.id], let index = state.mods.firstIndex(where: { $0.id == modID }) else { return }
        guard !state.mods[index].isExternallyDetected else { return }

        let normalizedVersion = version?.trimmingCharacters(in: .whitespacesAndNewlines)
        state.mods[index].version = normalizedVersion?.isEmpty == true ? nil : normalizedVersion
        persistModState(state, for: game)
    }

    func removeMod(_ modID: UUID, for game: StoreLibraryGame) {
        guard let state = modStates[game.id],
              state.mods.first(where: { $0.id == modID })?.isExternallyDetected != true,
              let context = modGameContext(for: game),
              !isModOperationActive(for: game),
              modOperationGameIDs.insert(game.id).inserted else { return }
        let manager = modManager(for: game)
        let gameID = game.id
        Task { @MainActor [weak self] in
            defer { self?.modOperationGameIDs.remove(gameID) }
            do {
                let next = try await Task.detached(priority: .userInitiated) {
                    try manager.removeMod(modID, from: state)
                }.value
                var contextualState = next
                contextualState.auxiliaryRoot = context.auxiliaryRoot
                self?.modStates[gameID] = contextualState
                self?.refreshModHealth(for: game, state: contextualState, context: context)
            } catch {
                self?.present(error, title: "Mod couldn’t be removed", stage: "Removing the staged mod package")
                self?.modOperationGameIDs.remove(gameID)
                self?.refreshMods(for: game)
            }
        }
    }

    func openModFiles(_ modID: UUID, for game: StoreLibraryGame) {
        guard let manager = modManagerIfSupported(for: game),
              let url = manager.stagedModURL(gameID: game.id, modID: modID) else { return }
        NSWorkspace.shared.open(url)
    }

    func moveMod(from offsets: IndexSet, to destination: Int, for game: StoreLibraryGame) {
        guard !isModOperationActive(for: game), var state = modStates[game.id] else { return }
        var mods = state.mods.sorted { $0.priority < $1.priority }
        let previousOrder = mods.map(\.id)
        guard state.adapter == .witcher3
            || !offsets.contains(where: { mods.indices.contains($0) && mods[$0].isExternallyDetected }) else { return }
        mods = reordered(mods, from: offsets, to: destination)
        guard mods.map(\.id) != previousOrder else { return }
        for index in mods.indices { mods[index].priority = index }
        state.mods = mods
        persistModState(state, for: game)
        if modStates[game.id]?.mods.map(\.id) == mods.map(\.id) {
            deployMods(for: game)
        }
    }

    func setPluginEnabled(_ enabled: Bool, pluginID: String, for game: StoreLibraryGame) {
        guard var state = modStates[game.id], let index = state.plugins.firstIndex(where: { $0.id == pluginID }) else { return }
        state.plugins[index].enabled = enabled
        persistModState(state, for: game)
    }

    func movePlugin(from offsets: IndexSet, to destination: Int, for game: StoreLibraryGame) {
        guard var state = modStates[game.id] else { return }
        var plugins = state.plugins.sorted { $0.loadOrder < $1.loadOrder }
        plugins = reordered(plugins, from: offsets, to: destination)
        for index in plugins.indices { plugins[index].loadOrder = index }
        state.plugins = plugins
        persistModState(state, for: game)
    }

    func deployMods(for game: StoreLibraryGame) {
        guard !isModOperationActive(for: game) else { return }
        guard let state = modStates[game.id] else {
            present(
                ModManagerError.deploymentFailed("The active mod profile is not loaded yet. Refresh the mod list and try again."),
                title: "Mods couldn’t be deployed",
                stage: "Loading the active mod profile"
            )
            refreshMods(for: game)
            return
        }
        guard let context = modGameContext(for: game) else {
            present(
                ModManagerError.gameRootUnavailable,
                title: "Mods couldn’t be deployed",
                stage: "Locating the game installation"
            )
            return
        }
        guard !isModOperationActive(for: game), modOperationGameIDs.insert(game.id).inserted else { return }
        let gameID = game.id
        let manager = modManager(for: game)
        Task { @MainActor [weak self] in
            defer { self?.modOperationGameIDs.remove(gameID) }
            do {
                let deployed = try await Task.detached(priority: .userInitiated) {
                    try manager.deploy(state: state, gameRoot: context.gameRoot, pluginsFile: context.pluginsFile)
                }.value
                var contextualState = deployed
                contextualState.auxiliaryRoot = context.auxiliaryRoot
                self?.modStates[gameID] = contextualState
                self?.refreshModHealth(for: game, state: contextualState, context: context)
            } catch {
                self?.present(error, title: "Mods couldn’t be deployed", stage: "Applying the selected mod profile")
            }
        }
    }

    func switchModProfile(to profileID: String, for game: StoreLibraryGame) {
        guard let context = modGameContext(for: game),
              !isModOperationActive(for: game),
              modOperationGameIDs.insert(game.id).inserted else { return }
        let gameID = game.id
        let manager = modManager(for: game)
        Task { @MainActor [weak self] in
            defer { self?.modOperationGameIDs.remove(gameID) }
            do {
                let state = try await Task.detached(priority: .userInitiated) {
                    try manager.load(
                        gameID: gameID,
                        gameRoot: context.gameRoot,
                        pluginsFile: context.pluginsFile,
                        profileID: profileID,
                        auxiliaryRoot: context.auxiliaryRoot
                    )
                }.value
                try manager.activateProfile(profileID, for: gameID)
                var contextualState = state
                contextualState.auxiliaryRoot = context.auxiliaryRoot
                self?.modStates[gameID] = contextualState
                self?.refreshModHealth(for: game, state: contextualState, context: context)
            } catch {
                self?.present(error, title: "Mod profile couldn’t be loaded", stage: "Switching the active profile")
            }
        }
    }

    func createModProfile(named name: String, for game: StoreLibraryGame) {
        guard let state = modStates[game.id],
              let context = modGameContext(for: game),
              !isModOperationActive(for: game),
              modOperationGameIDs.insert(game.id).inserted else { return }
        let gameID = game.id
        let manager = modManager(for: game)
        Task { @MainActor [weak self] in
            defer { self?.modOperationGameIDs.remove(gameID) }
            do {
                let created = try await Task.detached(priority: .userInitiated) {
                    try manager.createProfile(name: name, from: state)
                }.value
                var contextualState = created
                contextualState.auxiliaryRoot = context.auxiliaryRoot
                self?.modStates[gameID] = contextualState
                self?.refreshModHealth(for: game, state: contextualState, context: context)
            } catch {
                self?.present(error, title: "Mod profile couldn’t be created", stage: "Saving the new profile")
            }
        }
    }

    private func persistModState(_ state: ModGameState, for game: StoreLibraryGame) {
        guard !isModOperationActive(for: game) else { return }
        var normalized = state
        normalized.mods = normalized.mods.enumerated().map { index, mod in
            var value = mod
            value.priority = index
            return value
        }
        normalized.plugins = normalized.plugins.enumerated().map { index, plugin in
            var value = plugin
            value.loadOrder = index
            return value
        }
        do {
            try modManager(for: game).saveProfile(
                gameID: game.id,
                profileID: normalized.profileID,
                profileName: normalized.profileName,
                mods: normalized.mods,
                plugins: normalized.plugins
            )
            modStates[game.id] = normalized
            if let context = modGameContext(for: game) {
                refreshModHealth(for: game, state: normalized, context: context)
            }
        } catch {
            present(error, title: "Mod profile couldn’t be saved", stage: "Saving mod changes")
        }
    }

    private func refreshModHealth(for game: StoreLibraryGame, state: ModGameState, context: ModGameContext) {
        let manager = modManager(for: context.adapter)
        let gameID = game.id
        let fingerprint = ModProfileFingerprint.make(
            mods: state.mods,
            plugins: state.plugins,
            includeExternallyDetected: context.adapter == .witcher3
        )
        Task { @MainActor [weak self] in
            let health = await Task.detached(priority: .utility) {
                manager.deploymentHealth(
                    for: state,
                    gameRoot: context.gameRoot,
                    pluginsFile: context.pluginsFile,
                    auxiliaryRoot: context.auxiliaryRoot
                )
            }.value
            guard let self,
                  let current = self.modStates[gameID],
                  current.profileID == state.profileID,
                  ModProfileFingerprint.make(
                      mods: current.mods,
                      plugins: current.plugins,
                      includeExternallyDetected: context.adapter == .witcher3
                  ) == fingerprint else { return }
            self.modHealth[gameID] = health
        }
    }

    /// Foundation's IndexSet does not provide the SwiftUI Array.move helper.
    /// Keep the reorder operation in the store independent from the view layer.
    private func reordered<Element>(_ values: [Element], from offsets: IndexSet, to destination: Int) -> [Element] {
        let validOffsets = offsets.sorted().filter { values.indices.contains($0) }
        guard !validOffsets.isEmpty else { return values }

        let moving = validOffsets.map { values[$0] }
        var remaining = values.enumerated()
            .filter { !offsets.contains($0.offset) }
            .map(\.element)
        let removedBeforeDestination = validOffsets.filter { $0 < destination }.count
        let insertionIndex = min(
            max(destination - removedBeforeDestination, 0),
            remaining.count
        )
        remaining.insert(contentsOf: moving, at: insertionIndex)
        return remaining
    }

    func repairModdingRuntime(for game: StoreLibraryGame) {
        guard let context = modGameContext(for: game),
              context.adapter == .gtaSanAndreas,
              !isModOperationActive(for: game),
              modOperationGameIDs.insert(game.id).inserted else { return }
        let manager = modManager(for: context.adapter)
        let gameID = game.id
        Task { @MainActor [weak self] in
            defer { self?.modOperationGameIDs.remove(gameID) }
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try manager.repairRuntime(gameRoot: context.gameRoot)
                }.value
                self?.modOperationGameIDs.remove(gameID)
                self?.refreshMods(for: game)
            } catch {
                self?.present(error, title: "Modding runtime couldn’t be repaired", stage: "Preparing GTA San Andreas modding folders")
            }
        }
    }

    private struct ModGameContext: Sendable {
        let gameRoot: URL
        let pluginsFile: URL?
        let adapter: ModGameAdapter
        let auxiliaryRoot: URL?
    }

    private func modGameContext(for game: StoreLibraryGame) -> ModGameContext? {
        let installationRoot = installedLocation(for: game)
        let executable = linkedApplication(for: game).map { URL(fileURLWithPath: $0.executablePath) }
        if SkyrimModAdapter.supports(game: game),
           let gameRoot = SkyrimModAdapter.gameRoot(installationRoot: installationRoot, executable: executable) {
            let pluginsFile = linkedApplication(for: game)
                .flatMap { environment(id: $0.environmentID)?.prefixPath }
                .flatMap { SkyrimModAdapter.pluginsFile(in: URL(fileURLWithPath: $0, isDirectory: true)) }
            return ModGameContext(gameRoot: gameRoot, pluginsFile: pluginsFile, adapter: .skyrimSpecialEdition, auxiliaryRoot: nil)
        }
        if DragonAgeOriginsAdapter.supports(game: game),
           let gameRoot = DragonAgeOriginsAdapter.gameRoot(installationRoot: installationRoot, executable: executable) {
            let managedPrefixAddIns = linkedApplication(for: game)
                .flatMap { environment(id: $0.environmentID)?.prefixPath }
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
                .flatMap { DragonAgeOriginsAdapter.addInsFile(inPrefix: $0) }
            return ModGameContext(
                gameRoot: gameRoot,
                pluginsFile: managedPrefixAddIns ?? DragonAgeOriginsAdapter.addInsFile(in: gameRoot),
                adapter: .dragonAgeOrigins,
                auxiliaryRoot: nil
            )
        }
        if Witcher2Adapter.supports(game: game),
           let gameRoot = Witcher2Adapter.gameRoot(installationRoot: installationRoot, executable: executable) {
            let auxiliaryRoot = linkedApplication(for: game)
                .flatMap { environment(id: $0.environmentID)?.prefixPath }
                .flatMap { Witcher2Adapter.userDataRoot(inPrefix: URL(fileURLWithPath: $0, isDirectory: true)) }
                ?? Witcher2Adapter.userDataRoot(forGameRoot: gameRoot)
            return ModGameContext(gameRoot: gameRoot, pluginsFile: nil, adapter: .witcher2, auxiliaryRoot: auxiliaryRoot)
        }
        if Witcher3Adapter.supports(game: game),
           let gameRoot = Witcher3Adapter.gameRoot(installationRoot: installationRoot, executable: executable) {
            let prefixURL = linkedApplication(for: game)
                .flatMap { environment(id: $0.environmentID)?.prefixPath }
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
            let auxiliaryRoot = prefixURL.flatMap { Witcher3Adapter.documentsRoot(inPrefix: $0) }
                ?? Witcher3Adapter.documentsRoot(forGameRoot: gameRoot)
            return ModGameContext(gameRoot: gameRoot, pluginsFile: nil, adapter: .witcher3, auxiliaryRoot: auxiliaryRoot)
        }
        if GTASADefinitiveEditionAdapter.supports(game: game),
           let gameRoot = GTASADefinitiveEditionAdapter.gameRoot(installationRoot: installationRoot, executable: executable) {
            return ModGameContext(gameRoot: gameRoot, pluginsFile: nil, adapter: .gtaSanAndreasDefinitiveEdition, auxiliaryRoot: nil)
        }
        if GTASAModLoaderAdapter.supports(game: game),
           let gameRoot = GTASAModLoaderAdapter.gameRoot(installationRoot: installationRoot, executable: executable) {
            return ModGameContext(gameRoot: gameRoot, pluginsFile: nil, adapter: .gtaSanAndreas, auxiliaryRoot: nil)
        }
        return nil
    }

    private func modManagerIfSupported(for game: StoreLibraryGame) -> (any GameModManaging)? {
        guard modGameContext(for: game) != nil else { return nil }
        return modManager(for: game)
    }

    private func modManager(for game: StoreLibraryGame) -> any GameModManaging {
        if GTASADefinitiveEditionAdapter.supports(game: game) { return gtaDefinitiveEditionModManager }
        if DragonAgeOriginsAdapter.supports(game: game) { return dragonAgeOriginsModManager }
        if Witcher2Adapter.supports(game: game) { return witcher2ModManager }
        if Witcher3Adapter.supports(game: game) { return witcher3ModManager }
        return GTASAModLoaderAdapter.supports(game: game) ? gtaModManager : modManager
    }

    private func modManager(for adapter: ModGameAdapter) -> any GameModManaging {
        switch adapter {
        case .gtaSanAndreas: gtaModManager
        case .gtaSanAndreasDefinitiveEdition: gtaDefinitiveEditionModManager
        case .skyrimSpecialEdition: modManager
        case .dragonAgeOrigins: dragonAgeOriginsModManager
        case .witcher2: witcher2ModManager
        case .witcher3: witcher3ModManager
        }
    }

    private func modLoaderLaunchArguments(for application: WindowsApplication, gameRoot: URL?) -> [String] {
        let candidate = storeGames.first { game in
            game.provider == application.storeProvider
                && game.externalID == application.storeExternalID
        } ?? {
            guard let provider = application.storeProvider,
                  let externalID = application.storeExternalID else { return nil }
            return StoreLibraryGame(provider: provider, externalID: externalID, name: application.name)
        }()
        guard let candidate, GTASAModLoaderAdapter.supports(game: candidate) else { return [] }
        return gtaModManager.launchArguments(for: gameRoot)
    }

    func environment(id: UUID) -> WindowsEnvironment? { environments.first { $0.id == id } }

    func installation(for game: StoreLibraryGame) -> GameInstallation? {
        let usesImportedExecutable = linkedApplication(for: game)?.installerPath == "existing-installation"
        if game.provider == .steam, usesSteamOnM1Wine, !usesImportedExecutable {
            // This client owns its installations. Project its current manifest
            // instead of a stale record from a previous managed Steam bottle.
            // An explicitly imported executable is its own installation and
            // must use the path recorded when it was linked to this game.
            guard let location = SteamOnM1Wine.installedGameDirectory(appID: game.externalID) else { return nil }
            return GameInstallation(
                id: game.id, gameID: game.id, storeReference: game.storeReference,
                displayName: game.name,
                location: StoragePathResolver.location(for: location, layout: storageLayout),
                platform: .windows, preparationState: .ready
            )
        }
        return installations.first {
            $0.gameID == game.id || $0.storeReference == game.storeReference
        }
    }

    func installedLocation(for game: StoreLibraryGame) -> URL? {
        guard let installation = installation(for: game), installation.state.representsAnInstallation else { return nil }
        return InstallationStateResolver.resolvedLocation(for: installation, layout: storageLayout)
    }

    func installedPlatform(for game: StoreLibraryGame) -> StoreGameInstallationPlatform? {
        installation(for: game)?.platform
    }

    func installedSize(for game: StoreLibraryGame) -> Int64? {
        installation(for: game)?.installedSize
    }

    func isInstalled(_ game: StoreLibraryGame) -> Bool {
        installation(for: game)?.state == .installed
    }

    /// Builds the provider payload from the canonical installation record.
    /// Provider adapters still accept `StoreLibraryGame` for API compatibility,
    /// but they never need to read a stale legacy install path.
    private func canonicalStoreGame(_ game: StoreLibraryGame) -> StoreLibraryGame {
        guard let installation = installation(for: game) else { return game }
        var value = game
        value.isInstalled = installation.state.representsAnInstallation
        value.installPath = InstallationStateResolver.resolvedLocation(for: installation, layout: storageLayout).path
        value.installedPlatform = installation.platform
        value.storageBytes = installation.installedSize
        return value
    }

    private func hasInstallation(_ game: StoreLibraryGame) -> Bool {
        installation(for: game)?.state.representsAnInstallation == true
    }

    var managedStorageLayout: BorealStorageLayout { storageLayout }

    func refreshGameDiskStorage(for game: StoreLibraryGame) {
        let gameID = game.id
        let installation = installations.first(where: {
            $0.gameID == game.id || $0.storeReference == game.storeReference
        })
        let gamePath = installation.map { InstallationStateResolver.resolvedLocation(for: $0, layout: storageLayout) }
        let linked = linkedApplication(for: game)
        let environmentID = linked?.environmentID ?? installation?.environmentID
        let prefixPath = environmentID.flatMap { environment(id: $0)?.prefixPath }.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let supportPath = storageURL.deletingLastPathComponent()
        Task.detached(priority: .utility) { [weak self] in
            let report = GameDiskStorage.report(
                gameURL: gamePath,
                prefixURL: prefixPath,
                applicationSupportURL: supportPath,
                environmentID: environmentID
            )
            await MainActor.run { self?.gameDiskReports[gameID] = report }
        }
    }

    func gameDiskReport(for game: StoreLibraryGame) -> GameDiskStorageReport? { gameDiskReports[game.id] }

    private func performAutomaticStorageMaintenance(now: Date = .now) async {
        guard usesLayeredStorage, libraryLoadedCompletely else { return }

        let fileManager = FileManager.default
        var removedEnvironmentCount = 0
        var removedRuntimeCount = 0
        var removedModPreviewCount = 0
        var freedBytes: Int64 = 0
        var skippedRuntimeCleanup = false
        let incompleteAge: TimeInterval = 24 * 60 * 60
        let duplicateAge: TimeInterval = 7 * 24 * 60 * 60

        let installationEnvironmentIDs = Set(installations.compactMap(\.environmentID))
        let applicationEnvironmentIDs = Set(applications.map(\.environmentID))
        let inMemoryActiveEnvironmentIDs = Set(activeEnvironments.values.map(\.id))
            .union(activeSessions.values.map(\.environmentID))
        let linkedEnvironmentIDs = applicationEnvironmentIDs
            .union(installationEnvironmentIDs)
            .union(inMemoryActiveEnvironmentIDs)
        let linkedNames = Set(environments
            .filter { linkedEnvironmentIDs.contains($0.id) }
            .flatMap { record in
                [record.name, managedEnvironment(from: record)?.configuration.name]
                    .compactMap { $0 }
                    .map { automaticCleanupName($0) }
            }
            .filter { !$0.isEmpty })
        let installedRuntimeLookup = try? await services.runtimeManager.installedRuntimes()
        let installedRuntimes = installedRuntimeLookup ?? []
        let runtimesByID = Dictionary(installedRuntimes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        skippedRuntimeCleanup = installedRuntimeLookup == nil

        for record in environments {
            guard !linkedEnvironmentIDs.contains(record.id),
                  !environmentHoldsInstalledFiles(record.id),
                  let managed = managedEnvironment(from: record),
                  managed.rootURL.deletingLastPathComponent().standardizedFileURL == storageLayout.environmentsURL.standardizedFileURL,
                  (try? managed.rootURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
                  let modifiedAt = automaticCleanupDate(for: managed.rootURL.appending(path: "environment.json")),
                  fileManager.fileExists(atPath: managed.rootURL.path) else { continue }

            let isTemporary = managed.purpose == .temporary
            let isIncomplete = ![.sharedStore, .launcher].contains(managed.purpose)
                && [.created, .initializing, .invalid].contains(managed.state)
            let isStaleDuplicate = managed.purpose == .game
                && managed.state == .ready
                && linkedNames.contains(automaticCleanupName(managed.configuration.name))
            let requiredAge = isStaleDuplicate ? duplicateAge : incompleteAge
            guard (isTemporary || isIncomplete || isStaleDuplicate),
                  now.timeIntervalSince(modifiedAt) >= requiredAge else { continue }

            guard let runtime = runtimesByID[managed.runtimeID] else { continue }
            var probeEnvironment = managed
            if managed.state == .initializing {
                let stagingPrefix = managed.rootURL.appending(path: ".prefix-installing", directoryHint: .isDirectory)
                guard fileManager.fileExists(atPath: stagingPrefix.path) else { continue }
                probeEnvironment = ManagedBorealEnvironment(
                    schemaVersion: managed.schemaVersion,
                    id: managed.id,
                    configuration: managed.configuration,
                    runtimeID: managed.runtimeID,
                    rootURL: managed.rootURL,
                    prefixURL: stagingPrefix,
                    logsURL: managed.logsURL,
                    state: managed.state,
                    purpose: managed.purpose
                )
            }
            guard await services.processRunner.environmentSessionState(
                environment: probeEnvironment,
                runtime: runtime
            ) == .inactive else { continue }
            guard !isEnvironmentReferenced(managed.id) else { continue }

            let environmentBytes = await automaticStorageSize(at: managed.rootURL)
            guard !isEnvironmentReferenced(managed.id) else { continue }
            do {
                try await services.environmentManager.remove(managed)
                environments.removeAll { $0.id == managed.id }
                removedEnvironmentCount += 1
                freedBytes += environmentBytes
            } catch {
                // Keep the record and retry on the next launch if filesystem or prefix coordination blocks removal.
            }
        }

        if removedEnvironmentCount > 0 { save() }

        let retainedEnvironmentIDs = Set(environments.map(\.id))
        let snapshotResult = await services.environmentSnapshotManager.pruneSnapshots(
            retainingEnvironmentIDs: retainedEnvironmentIDs,
            maximumSnapshotsPerEnvironment: 2,
            maximumTotalBytes: 8 * 1_024 * 1_024 * 1_024,
            orphanGracePeriod: duplicateAge,
            now: now
        )
        freedBytes += snapshotResult.freedBytes

        let modPreviewResult = await pruneAbandonedModPreviews(olderThan: duplicateAge, now: now)
        removedModPreviewCount = modPreviewResult.count
        freedBytes += modPreviewResult.bytes

        if let latestIDs = newestRuntimeIDsByEngine(in: installedRuntimes),
           let onDiskEnvironmentRuntimeIDs = environmentRuntimeReferencesOnDisk() {
            let referencedRuntimeIDs = Set(environments.compactMap(\.runtimeID))
                .union(onDiskEnvironmentRuntimeIDs)
                .union(applications.compactMap { $0.compatibilityProfile?.runtimeIDOverride })
                .union(activeRuntimes.values.map(\.id))
            let runtimeCutoff = now.addingTimeInterval(-30 * 24 * 60 * 60)
            for runtime in installedRuntimes where !latestIDs.contains(runtime.id)
                && !referencedRuntimeIDs.contains(runtime.id) {
                guard runtime.origin == .catalog,
                      let installedAt = automaticCleanupDate(for: runtime.rootURL),
                      installedAt < runtimeCutoff,
                      (try? runtime.rootURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
                      !applications.contains(where: { $0.compatibilityProfile?.runtimeIDOverride == runtime.id }),
                      !activeRuntimes.values.contains(where: { $0.id == runtime.id }),
                      !environments.contains(where: { $0.runtimeID == runtime.id }) else { continue }
                let runtimeBytes = await automaticStorageSize(at: runtime.rootURL)
                guard !applications.contains(where: { $0.compatibilityProfile?.runtimeIDOverride == runtime.id }),
                      !activeRuntimes.values.contains(where: { $0.id == runtime.id }),
                      !environments.contains(where: { $0.runtimeID == runtime.id }) else { continue }
                do {
                    try await services.runtimeManager.remove(runtime)
                    runtimeDisplayNameOverrides.removeValue(forKey: runtime.id)
                    removedRuntimeCount += 1
                    freedBytes += runtimeBytes
                } catch {
                    // Immutable or busy runtimes remain available and are retried on a later launch.
                }
            }
            if removedRuntimeCount > 0 {
                save()
                await refreshRuntimeStatuses()
            }
        } else {
            skippedRuntimeCleanup = true
        }

        var cleanupActions: [String] = []
        let snapshotLabel = snapshotResult.removedCount == 1 ? "snapshot" : "snapshots"
        if snapshotResult.removedCount > 0 { cleanupActions.append("\(snapshotResult.removedCount) old \(snapshotLabel)") }
        if removedEnvironmentCount > 0 {
            cleanupActions.append("\(removedEnvironmentCount) stale environment\(removedEnvironmentCount == 1 ? "" : "s")")
        }
        if removedRuntimeCount > 0 { cleanupActions.append("\(removedRuntimeCount) unused old runtime\(removedRuntimeCount == 1 ? "" : "s")") }
        if removedModPreviewCount > 0 { cleanupActions.append("\(removedModPreviewCount) abandoned mod preview\(removedModPreviewCount == 1 ? "" : "s")") }

        if cleanupActions.isEmpty {
            automaticStorageMaintenanceSummary = skippedRuntimeCleanup
                ? "No stale data was removed. Runtime cleanup was skipped because installed versions couldn’t be compared safely."
                : "No stale data was removed. Boreal kept recent restore points and data within the inactivity checks."
        } else {
            let freed = freedBytes > 0 ? " Freed about \(formattedBytes(freedBytes))." : ""
            let skipped = skippedRuntimeCleanup
                ? " Runtime cleanup was skipped because installed versions or environment references couldn’t be checked safely."
                : ""
            automaticStorageMaintenanceSummary = "Removed \(cleanupActions.joined(separator: ", ")).\(freed)\(skipped)"
        }
    }

    private func pruneAbandonedModPreviews(olderThan age: TimeInterval, now: Date) async -> (count: Int, bytes: Int64) {
        let fileManager = FileManager.default
        guard let gameDirectories = try? fileManager.contentsOfDirectory(
            at: modManager.rootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return (0, 0) }

        var removedCount = 0
        var freedBytes: Int64 = 0
        for gameDirectory in gameDirectories {
            guard let gameID = UUID(uuidString: gameDirectory.lastPathComponent),
                  let gameValues = try? gameDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  gameValues.isDirectory == true,
                  gameValues.isSymbolicLink != true else { continue }
            let pendingDirectory = modManager.rootURL
                .appending(path: gameID.uuidString, directoryHint: .isDirectory)
                .appending(path: "Archives/.pending", directoryHint: .isDirectory)
            guard pendingDirectory.standardizedFileURL.path.hasPrefix(modManager.rootURL.standardizedFileURL.path + "/"),
                  let pendingValues = try? pendingDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  pendingValues.isDirectory == true,
                  pendingValues.isSymbolicLink != true,
                  let previews = try? fileManager.contentsOfDirectory(
                    at: pendingDirectory,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                  ) else { continue }

            for preview in previews {
                guard let values = try? preview.resourceValues(forKeys: [.isSymbolicLinkKey, .contentModificationDateKey]),
                      values.isSymbolicLink != true,
                      let modifiedAt = values.contentModificationDate,
                      !modOperationGameIDs.contains(gameID),
                      now.timeIntervalSince(modifiedAt) >= age else { continue }
                let previewBytes = await automaticStorageSize(at: preview)
                guard !modOperationGameIDs.contains(gameID) else { continue }
                do {
                    try fileManager.removeItem(at: preview)
                    removedCount += 1
                    freedBytes += previewBytes
                } catch {
                    continue
                }
            }
        }
        return (removedCount, freedBytes)
    }

    private func automaticCleanupDate(for url: URL) -> Date? {
        guard let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]) else { return nil }
        return values.contentModificationDate ?? values.creationDate
    }

    private func isEnvironmentReferenced(_ id: UUID) -> Bool {
        applications.contains { $0.environmentID == id }
            || installations.contains { $0.environmentID == id }
            || activeEnvironments.values.contains { $0.id == id }
            || activeSessions.values.contains { $0.environmentID == id }
            || environmentHoldsInstalledFiles(id)
    }

    private func automaticCleanupName(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private func environmentRuntimeReferencesOnDisk() -> Set<String>? {
        let root = storageLayout.environmentsURL.standardizedFileURL
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: root.path) else { return [] }
        guard let children = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        var runtimeIDs = Set<String>()
        for child in children {
            guard (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            guard let expectedID = UUID(uuidString: child.lastPathComponent),
                  let data = try? Data(contentsOf: child.appending(path: "environment.json")),
                  let managed = try? JSONDecoder().decode(ManagedBorealEnvironment.self, from: data),
                  managed.id == expectedID,
                  managed.rootURL.standardizedFileURL == child.standardizedFileURL else { return nil }
            runtimeIDs.insert(managed.runtimeID)
        }
        return runtimeIDs
    }

    private func newestRuntimeIDsByEngine(in runtimes: [InstalledRuntime]) -> Set<String>? {
        var newestIDs = Set<String>()
        for engine in RuntimeEngine.allCases {
            let group = runtimes.filter { $0.resolvedEngine == engine }
            guard !group.isEmpty else { continue }
            let versions = group.compactMap { numericRuntimeVersion($0.wineVersion) }
            guard versions.count == group.count, let firstVersion = versions.first else { return nil }
            var newestVersion = firstVersion
            for version in versions.dropFirst() where compareRuntimeVersions(version, newestVersion) == .orderedDescending {
                newestVersion = version
            }
            newestIDs.formUnion(group.filter {
                guard let version = numericRuntimeVersion($0.wineVersion) else { return false }
                return compareRuntimeVersions(version, newestVersion) == .orderedSame
            }.map(\.id))
        }
        return newestIDs
    }

    private func compareRuntimeVersions(_ lhs: [Int], _ rhs: [Int]) -> ComparisonResult {
        for index in 0..<max(lhs.count, rhs.count) {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left < right { return .orderedAscending }
            if left > right { return .orderedDescending }
        }
        return .orderedSame
    }

    private func automaticStorageSize(at url: URL) async -> Int64 {
        await Task.detached(priority: .utility) { () -> Int64 in
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]) else { return 0 }
            if values.isRegularFile == true {
                return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
            }
            return GameStorage.allocatedSize(of: url) ?? 0
        }.value
    }

    private func numericRuntimeVersion(_ value: String) -> [Int]? {
        guard let range = value.range(of: #"\d+(?:\.\d+){1,3}"#, options: .regularExpression) else { return nil }
        let components = value[range].split(separator: ".")
        let parsed = components.compactMap { Int($0) }
        return parsed.count == components.count ? parsed : nil
    }

    func clearGameDiskStorage(_ category: GameDiskStorageCategory, for game: StoreLibraryGame) {
        guard category != .gameFiles, category != .prefix,
              let report = gameDiskReports[game.id], diskStorageOperationIDs.insert(game.id).inserted else { return }
        Task { [weak self] in
            defer { self?.diskStorageOperationIDs.remove(game.id) }
            do {
                try GameDiskStorage.remove(category, from: report)
                refreshGameDiskStorage(for: game)
            } catch {
                present(error, title: category.title + " couldn’t be cleared", stage: "Removing selected game storage")
            }
        }
    }

    func rebuildShaderCache(for game: StoreLibraryGame) { clearGameDiskStorage(.shaders, for: game) }

    func dependencyStatuses(for environmentID: UUID, application: WindowsApplication? = nil) -> [RuntimeDependencyStatus] {
        let resolvedApplication = application ?? applications.first {
            $0.environmentID == environmentID && !$0.usesStoreMetadataOnly
        }
        let recommendations = RuntimeDependencyResolver.resolve(
            executableURL: resolvedApplication.map { URL(fileURLWithPath: $0.executablePath) }
        )
        let statuses = environmentDependencyStatuses[environmentID] ?? RuntimeDependency.allCases.map {
            let resolution = recommendations[$0] ?? (.optional, "Install only when needed")
            return RuntimeDependencyStatus(dependency: $0, state: .missing, detail: resolution.1, recommendation: resolution.0)
        }
        guard let resolvedApplication,
              let resolution = lastCompatibilityResolutions[resolvedApplication.id] else { return statuses }
        let analyzed = Dictionary(resolution.requiredDependencies.map { ($0.dependency, $0) }, uniquingKeysWith: { first, _ in first })
        return statuses.map { status in
            guard let recommendation = analyzed[status.dependency] else { return status }
            var resolved = status
            resolved.recommendation = recommendation.recommendation
            resolved.detail = [status.detail, recommendation.reason].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            return resolved
        }
    }

    func refreshDependencies(for environmentID: UUID, application: WindowsApplication? = nil) {
        Task { [weak self] in
            guard let self else { return }
            await self.refreshDependencyStatuses(for: environmentID, application: application)
        }
    }

    private func refreshDependencyStatuses(for environmentID: UUID, application: WindowsApplication? = nil) async {
        guard let record = environment(id: environmentID), let managed = managedEnvironment(from: record) else {
            environmentDependencyStatuses[environmentID] = nil
            return
        }
        let resolvedApplication = application ?? applications.first {
            $0.environmentID == environmentID && !$0.usesStoreMetadataOnly
        }
        var recommendations = RuntimeDependencyResolver.resolve(
            executableURL: resolvedApplication.map { URL(fileURLWithPath: $0.executablePath) }
        )
        if let resolvedApplication {
            for dependency in compatibilityProfile(for: resolvedApplication).dependencyOverrides {
                recommendations[dependency] = (.required, "Explicitly required by this game's compatibility settings")
            }
        }
        guard let runtime = try? await services.runtimeManager.installedRuntimes().first(where: { $0.id == managed.runtimeID }) else {
            environmentDependencyStatuses[environmentID] = nil
            return
        }
        let statuses = await services.environmentManager.dependencyStatuses(managed, runtime: runtime).map { status in
            var resolved = status
            let resolution = recommendations[status.dependency] ?? (.optional, "Install only when needed")
            resolved.recommendation = resolution.0
            resolved.detail = [status.detail, resolution.1].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            return resolved
        }
        environmentDependencyStatuses[environmentID] = statuses
    }

    private func mediaCompatibilityCapabilities(
        for dependency: RuntimeDependency,
        environmentID: UUID,
        application: WindowsApplication? = nil,
        environment: ManagedBorealEnvironment? = nil
    ) -> Set<MediaCompatibilityCapability> {
        guard dependency == .windowsMediaCompatibility else { return [] }
        let resolvedApplication = application ?? applications.first {
            $0.environmentID == environmentID && !$0.usesStoreMetadataOnly
        }
        guard let resolvedApplication,
              let resolution = lastCompatibilityResolutions[resolvedApplication.id],
              let recommendation = resolution.requiredDependencies.first(where: { $0.dependency == dependency }) else {
            return environment?.configuration.requiredMediaCapabilities ?? []
        }
        return recommendation.mediaCapabilities
    }

    func installDependency(_ dependency: RuntimeDependency, for environmentID: UUID) {
        guard let record = environment(id: environmentID), let managed = managedEnvironment(from: record) else { return }
        guard let current = environmentDependencyStatuses[environmentID],
              let index = current.firstIndex(where: { $0.dependency == dependency }),
              !current[index].state.satisfiesDependency,
              current[index].state != .installing else { return }
        let mediaCapabilities = mediaCompatibilityCapabilities(for: dependency, environmentID: environmentID, environment: managed)
        environmentDependencyStatuses[environmentID]?[index].state = .installing
        Task { [weak self] in
            guard let self else { return }
            var recoverySnapshot: EnvironmentSnapshot?
            var installedRuntime: InstalledRuntime?
            do {
                guard let runtime = try await services.runtimeManager.installedRuntimes().first(where: { $0.id == managed.runtimeID }) else { throw InstallerServiceError.noRuntimeAvailable }
                installedRuntime = runtime
                // Dependency installation mutates the prefix. Keep a restore
                // point before invoking the existing installer so a failed
                // winetricks/configuration operation does not leave the user
                // with an untracked partial environment.
                if FileManager.default.fileExists(atPath: managed.rootURL.appending(path: "environment.json").path) {
                    recoverySnapshot = try await createEnvironmentSnapshot(for: environmentID, reason: .dependencyInstallation)
                }
                try await services.environmentManager.install(
                    dependency,
                    in: managed,
                    runtime: runtime,
                    mediaCapabilities: mediaCapabilities
                )
                refreshDependencies(for: environmentID)
            } catch {
                let diagnostics = await services.environmentManager.preserveFailureDiagnostics(managed)
                let didRestore = await restoreDependencyRecoverySnapshot(recoverySnapshot, to: managed)

                // Winetricks can fail transiently while downloading or running
                // Microsoft's redistributable. Retry only from the clean
                // recovery snapshot, never against a partially-mutated prefix.
                if didRestore, isDependencyInstallerFailure(error), let runtime = installedRuntime {
                    do {
                        try await services.environmentManager.install(
                            dependency,
                            in: managed,
                            runtime: runtime,
                            mediaCapabilities: mediaCapabilities
                        )
                        refreshDependencies(for: environmentID)
                        return
                    } catch {
                        let retryDiagnostics = await services.environmentManager.preserveFailureDiagnostics(managed)
                        _ = await restoreDependencyRecoverySnapshot(recoverySnapshot, to: managed)
                        if let index = environmentDependencyStatuses[environmentID]?.firstIndex(where: { $0.dependency == dependency }) {
                            environmentDependencyStatuses[environmentID]?[index].state = .failed
                            environmentDependencyStatuses[environmentID]?[index].detail = error.localizedDescription
                        }
                        present(
                            error,
                            title: "\(dependency.displayName) couldn’t be installed",
                            stage: "Installing the dependency into the selected Windows environment",
                            diagnostics: retryDiagnostics
                        )
                        return
                    }
                }
                if let index = environmentDependencyStatuses[environmentID]?.firstIndex(where: { $0.dependency == dependency }) {
                    environmentDependencyStatuses[environmentID]?[index].state = .failed
                    environmentDependencyStatuses[environmentID]?[index].detail = error.localizedDescription
                }
                present(
                    error,
                    title: "\(dependency.displayName) couldn’t be installed",
                    stage: "Installing the dependency into the selected Windows environment",
                    diagnostics: diagnostics
                )
            }
        }
    }

    func installRequiredDependencies(for environmentID: UUID) {
        guard let record = environment(id: environmentID), let managed = managedEnvironment(from: record) else { return }
        let dependencies = dependencyStatuses(for: environmentID)
            .filter { !$0.state.satisfiesDependency && $0.state != .installing && $0.recommendation == .required }
            .map(\.dependency)
        guard !dependencies.isEmpty else { return }
        for dependency in dependencies {
            if let index = environmentDependencyStatuses[environmentID]?.firstIndex(where: { $0.dependency == dependency }) {
                environmentDependencyStatuses[environmentID]?[index].state = .installing
            }
        }
        Task { [weak self] in
            guard let self else { return }
            var recoverySnapshot: EnvironmentSnapshot?
            var installedRuntime: InstalledRuntime?
            do {
                guard let runtime = try await services.runtimeManager.installedRuntimes().first(where: { $0.id == managed.runtimeID }) else { throw InstallerServiceError.noRuntimeAvailable }
                installedRuntime = runtime
                // The actor executes each command serially so winetricks never
                // changes the same prefix concurrently.
                if FileManager.default.fileExists(atPath: managed.rootURL.appending(path: "environment.json").path) {
                    recoverySnapshot = try await createEnvironmentSnapshot(for: environmentID, reason: .dependencyInstallation)
                }
                for dependency in dependencies {
                    try await services.environmentManager.install(
                        dependency,
                        in: managed,
                        runtime: runtime,
                        mediaCapabilities: mediaCompatibilityCapabilities(for: dependency, environmentID: environmentID, environment: managed)
                    )
                }
                refreshDependencies(for: environmentID)
            } catch {
                let diagnostics = await services.environmentManager.preserveFailureDiagnostics(managed)
                let didRestore = await restoreDependencyRecoverySnapshot(recoverySnapshot, to: managed)

                if didRestore, isDependencyInstallerFailure(error), let runtime = installedRuntime {
                    do {
                        for dependency in dependencies {
                            try await services.environmentManager.install(
                                dependency,
                                in: managed,
                                runtime: runtime,
                                mediaCapabilities: mediaCompatibilityCapabilities(for: dependency, environmentID: environmentID, environment: managed)
                            )
                        }
                        refreshDependencies(for: environmentID)
                        return
                    } catch {
                        let retryDiagnostics = await services.environmentManager.preserveFailureDiagnostics(managed)
                        _ = await restoreDependencyRecoverySnapshot(recoverySnapshot, to: managed)
                        refreshDependencies(for: environmentID)
                        present(
                            error,
                            title: "Dependencies couldn’t be installed",
                            stage: "Installing Windows libraries into the selected environment",
                            diagnostics: retryDiagnostics
                        )
                        return
                    }
                }
                refreshDependencies(for: environmentID)
                present(
                    error,
                    title: "Dependencies couldn’t be installed",
                    stage: "Installing Windows libraries into the selected environment",
                    diagnostics: diagnostics
                )
            }
        }
    }

    private func restoreDependencyRecoverySnapshot(
        _ snapshot: EnvironmentSnapshot?,
        to environment: ManagedBorealEnvironment
    ) async -> Bool {
        guard let snapshot else { return false }
        do {
            _ = try await services.environmentSnapshotManager.restore(
                snapshot,
                to: environment,
                activeSession: false,
                preserveCurrent: false,
                traceID: snapshot.traceID
            )
            return true
        } catch {
            return false
        }
    }

    private func isDependencyInstallerFailure(_ error: Error) -> Bool {
        guard let error = error as? EnvironmentManagerError else { return false }
        if case .dependencyInstallationFailed = error { return true }
        return false
    }

    func applications(in environmentID: UUID) -> [WindowsApplication] { applications.filter { $0.environmentID == environmentID } }

    func recommendedRuntimeEngine(for game: StoreLibraryGame) -> RuntimeEngine {
        if let required = GameRuntimeProfiles.requiredEngine(for: game) {
            return required
        }
        return game.provider == .gog && game.externalID == "2022341186" ? .gamePortingToolkit : .wine
    }

    func hasInstalledRuntime(engine: RuntimeEngine) -> Bool {
        runtimeStatuses.contains { $0.source == .installed && $0.state == .installed && $0.engine == engine }
    }

    func runtimeCompatibilityIssue(for application: WindowsApplication, engine: RuntimeEngine) -> String? {
        if let required = GameRuntimeProfiles.requiredEngine(for: application), engine != required {
            switch required {
            case .gamePortingToolkit:
                return "This game requires GPTK with D3DMetal for Direct3D 11. Boreal prepares its Unity IL2CPP compatibility files automatically."
            case .wine:
                return "This game requires the Wine runtime with the WineD3D/OpenGL compatibility path."
            }
        }
        guard engine == .gamePortingToolkit,
              WindowsExecutableArchitecture.inspect(URL(fileURLWithPath: application.executablePath)) == .x86 else { return nil }
        let supportsWoW64 = runtimeStatuses.contains {
            $0.source == .installed
                && $0.state == .installed
                && $0.engine == engine
                && $0.features?.supportsWoW64 == true
        }
        return supportsWoW64 ? nil : "This game is 32-bit. The installed GPTK runtime does not support WoW64, so use Wine instead."
    }

    func compatibilityProfile(for application: WindowsApplication) -> WineCompatibilityProfile {
        if let userIntent = application.compatibilityProfile {
            return userIntent
        }
        var profile = application.resolvedCompatibilityProfile
        if environment(id: application.environmentID)?.architecture == "32-bit" {
            profile.architecture = .win32
        }
        if let record = environment(id: application.environmentID),
           let managed = managedEnvironment(from: record),
           let runtime = runtimeStatuses.first(where: {
               $0.id == managed.runtimeID && $0.source == .installed && $0.state == .installed
           }) {
            profile.prefixMode = managed.configuration.resolvedPrefixMode(runtimeSupportsWoW64: runtime.features?.supportsWoW64 == true)
        }
        return profile
    }

    func configuredPrefixMode(for application: WindowsApplication) -> WinePrefixMode? {
        guard let record = environment(id: application.environmentID),
              let managed = managedEnvironment(from: record) else { return nil }
        guard let runtime = runtimeStatuses.first(where: {
            $0.id == managed.runtimeID && $0.source == .installed && $0.state == .installed
        }) else { return managed.configuration.prefixMode }
        return managed.configuration.resolvedPrefixMode(
            runtimeSupportsWoW64: runtime.features?.supportsWoW64 == true
        )
    }

    func runtimeEngine(for application: WindowsApplication) -> RuntimeEngine? {
        guard let runtimeID = environment(id: application.environmentID)?.runtimeID else { return nil }
        return runtimeStatuses.first(where: {
            $0.id == runtimeID && $0.source == .installed
        })?.engine
    }

    func installedRuntimeStatusesForGameConfiguration() -> [RuntimeStatus] {
        runtimeStatuses
            .filter { $0.source == .installed && $0.state == .installed && $0.isVerified }
            .sorted {
                if $0.engine != $1.engine { return $0.engine.displayName < $1.engine.displayName }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
    }

    func installedRuntimesForGraphicsConfiguration() async throws -> [InstalledRuntime] {
        let readyIDs = Set(installedRuntimeStatusesForGameConfiguration().map(\.id))
        return try await services.runtimeManager.installedRuntimes().filter { readyIDs.contains($0.id) }
    }

    func runtimeSelectionIssue(
        _ runtimeID: String,
        profile: WineCompatibilityProfile,
        for application: WindowsApplication? = nil
    ) -> String? {
        guard let runtime = runtimeStatuses.first(where: {
            $0.id == runtimeID && $0.source == .installed && $0.state == .installed && $0.isVerified
        }) else {
            return "This runtime is not installed and ready."
        }
        let gameProfile = application.flatMap { GameGraphicsProfiles.profile(for: $0) }
        let effectiveBackend = GameGraphicsProfiles.requestedBackend(profile.graphicsBackend, for: gameProfile)
        let requiredEngine = application.flatMap { GameRuntimeProfiles.requiredEngine(for: $0) }
            ?? effectiveBackend.requiredEngine
        if let requiredEngine, runtime.engine != requiredEngine {
            return "The selected graphics renderer requires \(requiredEngine.displayName)."
        }
        let capabilities = runtime.features?.resolvedArchitectureCapabilities ?? .unknown
        let requestedArchitecture: String = {
            guard let application else { return profile.architecture.rawValue }
            return WindowsExecutableArchitecture.inspect(URL(fileURLWithPath: application.executablePath)) == .x86
                ? WinePrefixArchitecture.win32.rawValue
                : profile.architecture.rawValue
        }()
        if requestedArchitecture == WinePrefixArchitecture.win32.rawValue, !capabilities.canRunX86 {
            return "This runtime cannot run 32-bit Windows executables."
        }
        let selectedPrefixMode = WinePrefixMode.resolve(
            requestedMode: profile.prefixMode,
            requestedArchitecture: requestedArchitecture,
            runtimeSupportsWoW64: runtime.features?.supportsWoW64 == true
        )
        switch selectedPrefixMode {
        case .wow64 where !capabilities.usesNewWoW64:
            return "This runtime does not provide modern WoW64 prefixes."
        case .legacyWin32 where !capabilities.supportsLegacyWin32Prefix:
            return "This runtime does not provide legacy Win32 prefixes."
        case .legacyWin64 where !capabilities.canRunX86_64 || capabilities.usesNewWoW64:
            return "This runtime does not provide legacy Win64 prefixes."
        default:
            break
        }
        switch effectiveBackend {
        case .d3dMetal where runtime.features?.hasVerifiedD3DMetal != true:
            return "This runtime does not contain a verified D3DMetal graphics stack."
        case .dxmt where runtime.features?.dxmt != true:
            return "This runtime does not contain the DXMT component package."
        case .dxmt where runtime.features?.d3d11Verified != true:
            return "DXMT is installed but its D3D11 device/swapchain self-test has not passed. Run the D3D11 self-test in Developer Mode."
        case .dxvk where runtime.features?.dxvk != true:
            return "This runtime does not contain the DXVK component package."
        case .vkd3d where runtime.features?.vkd3d != true:
            return "This runtime does not contain the VKD3D-Proton component package."
        default:
            return nil
        }
    }

    /// Shared Windows Steam has one prefix, so prefix-level settings come from
    /// the host environment. Per-game launch arguments, overlay preferences,
    /// controller keyboard mapping, and process-scoped diagnostics remain on
    /// the game profile.
    private func sharedSteamEnvironmentProfile(
        from gameProfile: WineCompatibilityProfile,
        environment: ManagedBorealEnvironment,
        runtime: InstalledRuntime
    ) -> WineCompatibilityProfile {
        var profile = gameProfile
        let configuration = environment.configuration
        profile.windowsVersion = WineWindowsVersion(rawValue: configuration.windowsVersion) ?? gameProfile.windowsVersion
        profile.architecture = WinePrefixArchitecture(rawValue: configuration.architecture) ?? .win64
        profile.prefixMode = configuration.prefixMode
        profile.graphicsBackend = gameProfile.graphicsBackend
        profile.graphicsAPI = gameProfile.graphicsAPI
        profile.graphicsFallback = gameProfile.graphicsFallback
        profile.retinaModeEnabled = configuration.retinaModeEnabled
        profile.forceXInput = configuration.forceXInput

        return profile
    }

    func graphicsBackendIssue(_ backend: WineGraphicsBackend, for application: WindowsApplication) -> String? {
        guard backend != .automatic, backend != .wineD3D else { return nil }
        if backend == .d3dMetal, compatibilityProfile(for: application).architecture == .win32 {
            return "D3DMetal currently supports only 64-bit Windows games. Choose Win64 or another renderer."
        }
        let requiredEngine = backend.requiredEngine ?? .wine
        let compatibleRuntimes = runtimeStatuses.filter {
            $0.source == .installed && $0.state == .installed && $0.engine == requiredEngine
        }
        guard !compatibleRuntimes.isEmpty else {
            return backend == .d3dMetal
                ? "Install or import a Game Porting Toolkit runtime to use D3DMetal."
                : "Install or import a Wine runtime that supplies \(backend.displayName)."
        }
        switch backend {
        case .d3dMetal:
            return compatibleRuntimes.contains { $0.features?.hasVerifiedD3DMetal == true } ? nil : "The installed GPTK runtime does not contain a verified D3DMetal graphics stack."
        case .dxmt:
            if compatibleRuntimes.contains(where: { $0.features?.dxmt == true && $0.features?.d3d11Verified == true }) {
                return nil
            }
            return compatibleRuntimes.contains(where: { $0.features?.dxmt == true })
                ? "DXMT is installed, but no runtime has passed the D3D11 device/swapchain self-test. Run the D3D11 self-test in Developer Mode."
                : "No installed Wine runtime contains the DXMT component package."
        case .dxvk:
            return compatibleRuntimes.contains { $0.features?.dxvk == true } ? nil : "No installed Wine runtime contains the DXVK component package."
        case .vkd3d:
            return compatibleRuntimes.contains { $0.features?.vkd3d == true } ? nil : "No installed Wine runtime contains the VKD3D-Proton component package."
        case .automatic, .wineD3D:
            return nil
        }
    }

    func graphicsConfigurationIssue(
        profile: WineCompatibilityProfile,
        for application: WindowsApplication
    ) -> String? {
        let gameProfile = GameGraphicsProfiles.profile(for: application)
        let requestedBackend = GameGraphicsProfiles.requestedBackend(profile.graphicsBackend, for: gameProfile)
        let targetRuntimes: [RuntimeStatus]
        if let runtimeID = profile.runtimeIDOverride {
            targetRuntimes = runtimeStatuses.filter {
                $0.id == runtimeID && $0.source == .installed && $0.state == .installed
            }
        } else {
            let engine = GameRuntimeProfiles.requiredEngine(for: application)
                ?? requestedBackend.requiredEngine
                ?? runtimeEngine(for: application)
            targetRuntimes = runtimeStatuses.filter {
                $0.source == .installed
                    && $0.state == .installed
                    && (engine == nil || $0.engine == engine)
            }
            if targetRuntimes.isEmpty, engine != nil {
                return "No installed runtime matches the selected renderer."
            }
        }
        guard !targetRuntimes.isEmpty else { return nil }
        let hasAvailableConfiguration = targetRuntimes.contains { runtime in
            runtimeSelectionIssue(runtime.id, profile: profile, for: application) == nil
        }
        return hasAvailableConfiguration ? nil : "The selected renderer is unavailable for this DirectX version and runtime."
    }

    func prefixModeIssue(_ mode: WinePrefixMode, for application: WindowsApplication) -> String? {
        guard let environment = environment(id: application.environmentID),
              let runtime = runtimeStatuses.first(where: {
                  $0.id == environment.runtimeID && $0.source == .installed && $0.state == .installed
              }) else { return nil }
        let capabilities = runtime.features?.resolvedArchitectureCapabilities ?? .unknown
        switch mode {
        case .wow64 where !capabilities.usesNewWoW64:
            return "The selected runtime does not provide modern WoW64 prefixes."
        case .legacyWin32 where !capabilities.supportsLegacyWin32Prefix:
            return "The selected runtime does not provide a legacy Win32 prefix."
        case .legacyWin64 where !capabilities.canRunX86_64 || capabilities.usesNewWoW64:
            return "The selected runtime does not provide a legacy Win64 prefix."
        default:
            break
        }
        return nil
    }

    func compatibilityRuntimeFeatures(
        for application: WindowsApplication,
        backend: WineGraphicsBackend
    ) -> RuntimeFeatures? {
        let currentRuntimeID = environment(id: application.environmentID)?.runtimeID
        let requiredEngine = backend.requiredEngine
        let installed = runtimeStatuses.filter { status in
            status.source == .installed && status.state == .installed
                && (requiredEngine == nil || status.engine == requiredEngine)
        }
        let supportsBackend: (RuntimeStatus) -> Bool = { status in
            switch backend {
            case .d3dMetal: status.features?.hasVerifiedD3DMetal == true
            case .dxmt: status.features?.dxmt == true && status.features?.d3d11Verified == true
            case .dxvk: status.features?.dxvk == true
            case .vkd3d: status.features?.vkd3d == true
            case .automatic, .wineD3D: true
            }
        }
        if let current = installed.first(where: { $0.id == currentRuntimeID && supportsBackend($0) }) {
            return current.features
        }
        return installed.first(where: supportsBackend)?.features
    }

    func updateCompatibilityProfile(for applicationID: UUID, profile requestedProfile: WineCompatibilityProfile) {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }),
              applications[index].status != .running,
              !applications[index].status.isBusy else { return }
        var profile = requestedProfile
        let gameProfile = GameGraphicsProfiles.profile(for: applications[index])
        let requestedBackend = GameGraphicsProfiles.requestedBackend(profile.graphicsBackend, for: gameProfile)
        let selectedRuntimeIssue = profile.runtimeIDOverride.flatMap {
            runtimeSelectionIssue($0, profile: profile, for: applications[index])
        }
        var requestedApplication = applications[index]
        requestedApplication.compatibilityProfile = profile
        let selectedBackendIssue = graphicsBackendIssue(requestedBackend, for: requestedApplication)
        let selectedGraphicsIssue = graphicsConfigurationIssue(profile: profile, for: applications[index])
        if selectedRuntimeIssue != nil || selectedBackendIssue != nil || selectedGraphicsIssue != nil {
            applications[index].compatibilityProfile = profile
            applications[index].windowsVersion = profile.windowsVersion.displayName
            applications[index].lastResult = "Compatibility preferences saved; the selected graphics configuration is unavailable."
            applications[index].lastErrorDetail = nil
            save()
            return
        }
        if let features = compatibilityRuntimeFeatures(for: applications[index], backend: requestedBackend) {
            // Keep synchronization preferences when switching runtimes.
            // Unsupported modes are filtered when building the Wine environment.
            if !features.wineBusControllerMapping { profile.forceXInput = false }
            if !features.dd7to9, profile.legacyWrapper == .dd7to9,
               GameGraphicsProfiles.profile(for: applications[index])?.enforcedLegacyWrapper != .some(.dd7to9) {
                profile.legacyWrapper = .none
            }
            if !features.dgVoodoo2, profile.legacyWrapper == .dgVoodoo2 {
                profile.legacyWrapper = .none
            }
            if !features.borealLegacyGraphics, profile.legacyWrapper == .borealLegacyGraphics {
                profile.legacyWrapper = .none
            }
        }
        if profile.temporalUpscaling.mode == .metalFXBridge {
            profile.upscalingBridge = .ngxToMetalFX
        } else if profile.temporalUpscaling.mode != .automatic {
            profile.upscalingBridge = .none
        }
        let previousProfile = compatibilityProfile(for: applications[index])
        let previousWindowsVersion = applications[index].windowsVersion
        let previousGraphics = applications[index].graphics
        let currentRuntimeID = environment(id: applications[index].environmentID)?.runtimeID
        let currentEngine = runtimeStatuses.first(where: {
            $0.id == currentRuntimeID && $0.source == .installed
        })?.engine ?? .wine
        applications[index].compatibilityProfile = profile
        applications[index].windowsVersion = profile.windowsVersion.displayName
        let selectedRuntime = profile.runtimeIDOverride.flatMap { selectedID in
            runtimeStatuses.first { $0.id == selectedID && $0.source == .installed && $0.state == .installed }
        }
        let requestedEngine = selectedRuntime?.engine
            ?? GameRuntimeProfiles.requiredEngine(for: applications[index])
            ?? requestedBackend.requiredEngine
            ?? currentEngine
        let currentRuntimeFeatures = runtimeStatuses.first { $0.id == currentRuntimeID }?.features
        let currentGraphicsAPI = CompatibilityPreparationResolver.directXAPI(
            executable: URL(fileURLWithPath: applications[index].executablePath),
            userProfile: profile,
            gameProfile: gameProfile
        )
        let currentRuntimeSupportsBackend: Bool
        switch requestedBackend {
        case .d3dMetal: currentRuntimeSupportsBackend = currentRuntimeFeatures?.hasVerifiedD3DMetal == true
        case .dxmt: currentRuntimeSupportsBackend = currentRuntimeFeatures?.dxmt == true && currentRuntimeFeatures?.d3d11Verified == true
        case .dxvk:
            // RuntimeStatus carries capability metadata but not the runtime
            // root needed to inspect API-specific DLLs. Force a D3D9 DXVK
            // profile through the API-aware recreation path below; it will
            // reject D3D10/11-only packages and select D9VK when available.
            currentRuntimeSupportsBackend = currentGraphicsAPI != .directX9 && currentRuntimeFeatures?.dxvk == true
        case .vkd3d: currentRuntimeSupportsBackend = currentRuntimeFeatures?.vkd3d == true
        case .automatic, .wineD3D: currentRuntimeSupportsBackend = true
        }
        let requiresRecreation = previousProfile.architecture != profile.architecture
            || previousProfile.prefixMode != profile.prefixMode
            || previousProfile.runtimeIDOverride != profile.runtimeIDOverride
            || (profile.runtimeIDOverride != nil && profile.runtimeIDOverride != currentRuntimeID)
            || requestedEngine != currentEngine
            || !currentRuntimeSupportsBackend
        let requiresEnvironmentConfiguration = previousProfile.windowsVersion != profile.windowsVersion
            || previousProfile.graphicsBackend != profile.graphicsBackend
            || previousProfile.graphicsAPI != profile.graphicsAPI
            || previousProfile.graphicsFallback != profile.graphicsFallback
            || previousProfile.esyncEnabled != profile.esyncEnabled
            || previousProfile.msyncEnabled != profile.msyncEnabled
            || previousProfile.retinaModeEnabled != profile.retinaModeEnabled
            || previousProfile.fullscreenFSREnabled != profile.fullscreenFSREnabled
            || previousProfile.fullscreenFSRMode != profile.fullscreenFSRMode
            || previousProfile.fullscreenFSRStrength != profile.fullscreenFSRStrength
            || previousProfile.fullscreenFSRCustomMode != profile.fullscreenFSRCustomMode
            || previousProfile.upscalingBridge != profile.upscalingBridge
            || previousProfile.temporalUpscaling != profile.temporalUpscaling
            || previousProfile.forceXInput != profile.forceXInput
            || previousProfile.dependencyOverrides != profile.dependencyOverrides
            || previousProfile.legacyWrapper != profile.legacyWrapper
            || previousProfile.legacyGraphicsAPI != profile.legacyGraphicsAPI
        let usesSharedSteamEnvironment = applications[index].usesSharedSteamEnvironment
        applications[index].lastResult = requiresRecreation
            ? "Rebuilding environment for compatibility changes"
            : (usesSharedSteamEnvironment ? "Compatibility profile saved for the next launch" : "Applying compatibility profile")
        save()
        guard requiresRecreation else {
            guard !usesSharedSteamEnvironment else { return }
            guard requiresEnvironmentConfiguration else {
                if let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) {
                    applications[currentIndex].status = .ready
                    applications[currentIndex].lastResult = "Compatibility preferences saved for the next launch"
                    save()
                }
                return
            }
            applyCompatibilityProfileToExistingEnvironment(
                applicationID,
                profile: profile,
                gameProfile: gameProfile,
                previousProfile: previousProfile,
                previousWindowsVersion: previousWindowsVersion,
                previousGraphics: previousGraphics
            )
            return
        }
        if let provider = applications[index].storeProvider, [.epic, .gog].contains(provider) {
            recreateEnvironment(applicationID, with: requestedEngine, rollbackProfile: previousProfile)
        } else if usesSharedSteamEnvironment {
            applications[index].compatibilityProfile?.architecture = previousProfile.architecture
            applications[index].compatibilityProfile?.prefixMode = previousProfile.prefixMode
            applications[index].compatibilityProfile?.graphicsBackend = previousProfile.graphicsBackend
            applications[index].lastResult = "Steam keeps architecture and renderer in its shared environment"
            save()
        } else {
            recreateStandaloneEnvironment(applicationID, profile: profile, previousProfile: previousProfile, engine: requestedEngine)
        }
    }

    private func applyCompatibilityProfileToExistingEnvironment(
        _ applicationID: UUID,
        profile: WineCompatibilityProfile,
        gameProfile: GameGraphicsProfile?,
        previousProfile: WineCompatibilityProfile,
        previousWindowsVersion: String,
        previousGraphics: String
    ) {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        applications[index].status = .preparing
        save()
        Task { [weak self] in
            guard let self else { return }
            do {
                guard let environmentID = application(id: applicationID)?.environmentID,
                      let environmentRecord = environment(id: environmentID),
                      var managed = managedEnvironment(from: environmentRecord),
                      let runtime = try await services.runtimeManager.installedRuntimes().first(where: { $0.id == environmentRecord.runtimeID }) else {
                    throw InstallerServiceError.noRuntimeAvailable
                }
                guard let applicationSnapshot = application(id: applicationID) else { throw CancellationError() }
                let analysisRoot = auxiliarySearchRoot(for: applicationSnapshot)
                let analysis = await Task.detached(priority: .utility) {
                    ExecutableCompatibilityAnalyzer.analyze(
                        root: analysisRoot,
                        applicationName: applicationSnapshot.name,
                        knownPrimary: URL(fileURLWithPath: applicationSnapshot.executablePath)
                    )
                }.value
                let resolved = try CompatibilityPreparationResolver.resolve(
                    analysis: analysis,
                    userProfile: profile,
                    gameProfile: gameProfile,
                    runtime: runtime,
                    environmentName: environmentRecord.name
                )
                _ = try? await createSaveBackup(for: applicationID, trigger: .beforeEnvironmentRebuild)
                if FileManager.default.fileExists(atPath: managed.rootURL.appending(path: "environment.json").path) {
                    _ = try await createEnvironmentSnapshot(for: managed.id, reason: .manualCompatibilityChange)
                }
                let existingComponentReferences = managed.configuration.graphicsComponentReferences
                let existingDependencies = managed.configuration.requiredDependencies
                managed.configuration = resolved.environmentSpecification
                managed.configuration.graphicsComponentReferences = existingComponentReferences
                managed.configuration.requiredDependencies.formUnion(existingDependencies)
                managed = try await services.environmentManager.configure(managed, runtime: runtime)
                guard let updatedIndex = applications.firstIndex(where: { $0.id == applicationID }) else { return }
                if let environmentIndex = environments.firstIndex(where: { $0.id == managed.id }) {
                    environments[environmentIndex].windowsVersion = resolved.windowsVersion.displayName
                    environments[environmentIndex].graphics = resolved.graphicsStack.backend.displayName
                }
                applications[updatedIndex].graphics = resolved.graphicsStack.backend.displayName
                applications[updatedIndex].status = .ready
                applications[updatedIndex].lastResult = "Compatibility profile applied"
                applications[updatedIndex].lastErrorDetail = nil
                save()
                await refreshCompatibility(for: applicationID)
            } catch {
                if let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) {
                    applications[currentIndex].compatibilityProfile = previousProfile
                    applications[currentIndex].windowsVersion = previousWindowsVersion
                    applications[currentIndex].graphics = previousGraphics
                    applications[currentIndex].status = .ready
                    applications[currentIndex].lastResult = "Compatibility profile couldn’t be applied"
                    applications[currentIndex].lastFailureStage = "Configuring the Wine environment"
                    applications[currentIndex].lastErrorDetail = SecretRedactor.redact(error.localizedDescription)
                    save()
                    present(error, title: "\(applications[currentIndex].name) couldn’t be configured", stage: "Applying the Wine compatibility profile")
                }
            }
        }
    }

    private func recreateStandaloneEnvironment(
        _ applicationID: UUID,
        profile: WineCompatibilityProfile,
        previousProfile: WineCompatibilityProfile?,
        engine: RuntimeEngine,
        launchWhenReady: Bool = false
    ) {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        let oldEnvironmentID = applications[index].environmentID
        let executable = URL(fileURLWithPath: applications[index].executablePath)
        let applicationName = applications[index].name
        applications[index].status = .preparing
        save()
        Task { [weak self] in
            guard let self else { return }
            var replacement: ManagedBorealEnvironment?
            do {
                try await backUpSavesBeforeRemovingPrefix(for: applicationID, trigger: .beforeEnvironmentRebuild)
                if let oldRecord = environment(id: oldEnvironmentID),
                   let oldManaged = managedEnvironment(from: oldRecord),
                   FileManager.default.fileExists(atPath: oldManaged.rootURL.appending(path: "environment.json").path) {
                    _ = try await createEnvironmentSnapshot(for: oldEnvironmentID, reason: .manualCompatibilityChange)
                }
                guard let applicationSnapshot = applications.first(where: { $0.id == applicationID }) else {
                    throw CocoaError(.fileNoSuchFile)
                }
                let gameProfile = GameGraphicsProfiles.profile(for: applicationSnapshot)
                let analysisRoot = auxiliarySearchRoot(for: applicationSnapshot)
                let analysis = await Task.detached(priority: .utility) {
                    let discovered = ExecutableCompatibilityAnalyzer.analyze(
                        root: analysisRoot,
                        applicationName: applicationName,
                        knownPrimary: executable
                    )
                    return CounterStrike16Compatibility.launchAnalysis(discovered, arguments: profile.parsedLaunchArguments)
                }.value
                guard let primary = analysis.gameExecutable else {
                    throw CompatibilityPreparationError.noGameExecutable(analysisRoot)
                }
                let requestedBackend = GameGraphicsProfiles.requestedBackend(profile.graphicsBackend, for: gameProfile)
                let directXAPI = CompatibilityPreparationResolver.directXAPI(
                    executable: primary.url,
                    userProfile: profile,
                    gameProfile: gameProfile
                )
                let executableArchitecture = WindowsExecutableArchitecture.inspect(executable)
                let runtime = try await prepareRuntime(
                    supporting: requestedBackend,
                    preferredEngine: engine,
                    executableArchitecture: executableArchitecture,
                    prefixMode: profile.prefixMode,
                    graphicsAPI: directXAPI,
                    runtimeIDOverride: profile.runtimeIDOverride
                )
                try validatePrefixSelection(profile, executableArchitecture: executableArchitecture, runtime: runtime)
                let resolved = try CompatibilityPreparationResolver.resolve(
                    analysis: analysis,
                    userProfile: profile,
                    gameProfile: gameProfile,
                    runtime: runtime,
                    environmentName: applicationName
                )
                var managed = try await services.environmentManager.create(
                    configuration: resolved.environmentSpecification,
                    runtime: runtime
                )
                replacement = managed
                try await services.environmentManager.initialize(managed, runtime: runtime)
                managed.state = .ready
                try await migrateSaves(for: applicationID, from: oldEnvironmentID, to: managed)
                guard let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) else { throw CancellationError() }
                environments.append(WindowsEnvironment(
                    id: managed.id,
                    name: applications[currentIndex].name,
                    windowsVersion: resolved.windowsVersion.displayName,
                    architecture: managed.configuration.architecture == WinePrefixArchitecture.win64.rawValue ? "64-bit" : "32-bit",
                    runtime: runtimeDescription(for: runtime),
                    graphics: resolved.graphicsStack.backend.displayName,
                    runtimeID: runtime.id,
                    rootPath: managed.rootURL.path,
                    prefixPath: managed.prefixURL.path,
                    logsPath: managed.logsURL.path
                ))
                applications[currentIndex].environmentID = managed.id
                applications[currentIndex].graphics = resolved.graphicsStack.backend.displayName
                applications[currentIndex].status = .ready
                applications[currentIndex].lastResult = "Compatibility environment rebuilt"
                applications[currentIndex].lastErrorDetail = nil
                save()
                await refreshCompatibility(for: applicationID)
                try? await removeReplacedEnvironment(oldEnvironmentID)
                if launchWhenReady {
                    await toggleRunningAsync(applicationID)
                }
            } catch {
                let diagnostics = await preserveDiagnosticsAndRemoveFailedEnvironment(replacement)
                if let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) {
                    if let previousProfile {
                        applications[currentIndex].compatibilityProfile = previousProfile
                        applications[currentIndex].windowsVersion = previousProfile.windowsVersion.displayName
                        applications[currentIndex].graphics = previousProfile.graphicsBackend.displayName
                    }
                    applications[currentIndex].status = .ready
                    applications[currentIndex].lastResult = "Environment rebuild failed"
                    applications[currentIndex].lastErrorDetail = SecretRedactor.redact(error.localizedDescription)
                    save()
                }
                present(
                    error,
                    title: "The compatibility environment couldn’t be rebuilt",
                    stage: "Applying architecture and renderer settings",
                    diagnostics: diagnostics
                )
            }
        }
    }

    func install(_ candidate: InstallCandidate, runtimeEngine: RuntimeEngine? = nil) async -> UUID? {
        SoundService.shared.play(.installationStarted)
        installation = InstallationProgress(state: .installing, stage: .preparingRuntime)
        do {
            let commit = try await services.installer.install(candidate.url, name: candidate.name, preferredEngine: runtimeEngine) { [weak self] stage in
                await self?.updateInstallation(stage)
            }
            let communityProfile: CommunityCompatibility? = nil
            let managed = commit.environment
            let environment = WindowsEnvironment(
                id: managed.id,
                name: managed.configuration.name,
                windowsVersion: (WineWindowsVersion(rawValue: managed.configuration.windowsVersion) ?? .windows11).displayName,
                architecture: managed.configuration.architecture == "win64" ? "64-bit" : "32-bit",
                runtime: runtimeDescription(for: commit.runtime),
                graphics: managed.configuration.graphicsBackend.displayName,
                runtimeID: commit.runtime.id,
                rootPath: managed.rootURL.path,
                prefixPath: managed.prefixURL.path,
                logsPath: managed.logsURL.path
            )
            let metadata = await matchStoreMetadata(for: [
                candidate.name,
                commit.executable.deletingPathExtension().lastPathComponent,
                commit.executable.deletingLastPathComponent().lastPathComponent,
            ])
            let gogIdentity = GOGInstalledGameDetector.detect(executable: commit.executable)
            let app = WindowsApplication(
                name: metadata?.name ?? candidate.name,
                publisher: metadata?.developer ?? "Windows application",
                executablePath: commit.executable.path,
                installerPath: candidate.url.path,
                environmentID: environment.id,
                status: commit.firstLaunch == nil ? .ready : .running,
                compatibility: communityProfile?.tier.rating ?? .unknown,
                graphics: managed.configuration.graphicsBackend.displayName,
                lastOpened: .now,
                iconSymbol: symbol(for: candidate.name),
                lastResult: commit.firstLaunch == nil ? "Compatibility prepared; ready to play" : "First launch verified",
                storeProvider: gogIdentity == nil ? metadata?.provider : .gog,
                storeExternalID: gogIdentity?.externalID ?? metadata?.externalID,
                storeMetadataOnly: metadata == nil && gogIdentity == nil ? nil : true,
                communityCompatibility: communityProfile,
                compatibilityProfile: .default
            )
            environments.append(environment)
            applications.append(app)
            if var metadata {
                metadata.isInstalled = false
                metadata.installPath = nil
                metadata.installedPlatform = nil
                if !storeGames.contains(where: { $0.provider == metadata.provider && $0.externalID == metadata.externalID }) {
                    storeGames.append(metadata)
                }
            }
            if let gogIdentity, let appIndex = applications.indices.last {
                adoptGOGInstallationIdentity(gogIdentity, forApplicationAt: appIndex)
            }
            await refreshAuxiliaryExecutables(for: app.id)
            if let firstLaunch = commit.firstLaunch {
                activeSessions[app.id] = firstLaunch
                beginPlaySession(appID: app.id)
                performanceLogURLs[app.id] = firstLaunch.stderrLog
                activeEnvironments[app.id] = managed
                activeRuntimes[app.id] = commit.runtime
            }
            save()
            installation.completedStages = Set(InstallationStage.allCases)
            installation.state = .succeeded(app.id)
            SoundService.shared.play(.installationCompleted)
            if let firstLaunch = commit.firstLaunch {
                startPerformanceProcessTracking(session: firstLaunch, environment: managed, runtime: commit.runtime, appID: app.id)
                monitorLauncher(session: firstLaunch, appID: app.id)
                monitorEnvironmentSession(environment: managed, runtime: commit.runtime, appID: app.id)
            }
            await refreshRuntimeStatuses()
            return app.id
        } catch is CancellationError {
            installation = InstallationProgress(state: .cancelled)
            return nil
        } catch {
            installation.state = .failed
            installation.failureMessage = error.localizedDescription
            installation.rollbackCompleted = installation.stage != .preparingRuntime
            SoundService.shared.play(.error)
            return nil
        }
    }

    /// Registers a selected installer as an installer-only Library entry and
    /// launches it directly. No game executable discovery or first-launch
    /// verification is performed in this path.
    func runInstallerOnly(_ candidate: InstallCandidate, runtimeEngine: RuntimeEngine) async -> UUID? {
        SoundService.shared.play(.installationStarted)
        installation = InstallationProgress(state: .installing, stage: .preparingRuntime)
        do {
            let commit = try await services.installer.launchInstaller(
                candidate.url,
                name: candidate.name,
                preferredEngine: runtimeEngine
            ) { [weak self] stage in
                await self?.updateInstallation(stage)
            }
            let managed = commit.environment
            let environment = WindowsEnvironment(
                id: managed.id,
                name: managed.configuration.name,
                windowsVersion: WineWindowsVersion(rawValue: managed.configuration.windowsVersion)?.displayName ?? "Windows 11",
                architecture: managed.configuration.architecture == "win64" ? "64-bit" : "32-bit",
                runtime: runtimeDescription(for: commit.runtime),
                graphics: commit.runtime.graphicsName,
                runtimeID: commit.runtime.id,
                rootPath: managed.rootURL.path,
                prefixPath: managed.prefixURL.path,
                logsPath: managed.logsURL.path
            )
            let app = WindowsApplication(
                name: candidate.name,
                publisher: "Game installer",
                executablePath: candidate.url.path,
                installerPath: candidate.url.path,
                environmentID: environment.id,
                status: .running,
                graphics: commit.runtime.graphicsName,
                lastOpened: .now,
                iconSymbol: "shippingbox.fill",
                lastResult: "Installer launched with \(commit.runtime.resolvedEngine.displayName)",
                applicationRole: .installer
            )
            environments.append(environment)
            applications.append(app)
            activeSessions[app.id] = commit.installerSession
            performanceLogURLs[app.id] = commit.installerSession.stderrLog
            activeEnvironments[app.id] = managed
            activeRuntimes[app.id] = commit.runtime
            installation.completedStages = [.preparingRuntime, .creatingEnvironment, .startingInstaller]
            installation.stage = .startingInstaller
            installation.state = .succeeded(app.id)
            save()
            SoundService.shared.play(.installationCompleted)
            monitorLauncher(session: commit.installerSession, appID: app.id)
            monitorEnvironmentSession(environment: managed, runtime: commit.runtime, appID: app.id)
            await refreshRuntimeStatuses()
            return app.id
        } catch is CancellationError {
            installation = InstallationProgress(state: .cancelled)
            return nil
        } catch {
            installation.state = .failed
            installation.failureMessage = error.localizedDescription
            installation.rollbackCompleted = installation.stage != .preparingRuntime
            SoundService.shared.play(.error)
            return nil
        }
    }

    private func matchStoreMetadata(for rawNames: [String]) async -> StoreLibraryGame? {
        let names = rawNames.map(Self.storeSearchTitle).filter { !$0.isEmpty }
        for name in names {
            let normalized = SteamLibraryService.normalizedStoreTitle(name)
            let localMatches = storeGames.filter {
                SteamLibraryService.normalizedStoreTitle($0.name) == normalized
                    && hasCatalogPresentationMetadata($0)
            }
            if localMatches.count == 1 { return localMatches[0] }
            if localMatches.count > 1 { continue }
            if let match = await services.steamLibrary.searchStoreGame(named: name) { return match }
        }

        // Epic and GOG expose the signed-in library, not a public title search.
        // That library is still the real provider source for matching custom installs.
        async let epicGames = try? await services.epicLibrary.loadLibrary()
        async let gogGames = try? await services.gogLibrary.loadLibrary()
        let (epic, gog) = await (epicGames ?? [], gogGames ?? [])
        for name in names {
            if let match = matchingStoreGame(named: name, in: epic) { return match }
            if let match = matchingStoreGame(named: name, in: gog) { return match }
        }
        return nil
    }

    private func hasCatalogPresentationMetadata(_ game: StoreLibraryGame) -> Bool {
        game.summary != nil
            || game.artworkPath != nil
            || game.portraitImageURL != nil
            || game.headerImageURL != nil
            || game.backgroundImageURL != nil
            || game.screenshotURLs?.isEmpty == false
            || game.videos?.isEmpty == false
            || game.storeRating != nil
    }

    private func matchingStoreGame(named name: String, in games: [StoreLibraryGame]) -> StoreLibraryGame? {
        let normalized = SteamLibraryService.normalizedStoreTitle(name)
        let exact = games.filter { SteamLibraryService.normalizedStoreTitle($0.name) == normalized }
        if exact.count == 1 { return exact[0] }
        let queryTokens = Set(normalized.split(separator: " "))
        let candidates = games.filter { game in
            let tokens = Set(SteamLibraryService.normalizedStoreTitle(game.name).split(separator: " "))
            return !queryTokens.isEmpty && queryTokens.isSubset(of: tokens)
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    private func importedGameMetadata(
        executable: URL,
        name: String,
        gogIdentity: GOGInstalledGameIdentity?
    ) async -> StoreLibraryGame? {
        if let gogIdentity,
           let games = try? await services.gogLibrary.loadLibrary(),
           let game = games.first(where: { $0.externalID == gogIdentity.externalID }),
           hasCatalogPresentationMetadata(game) {
            return game
        }
        guard var metadata = await matchStoreMetadata(for: [
            gogIdentity?.name,
            name,
            executable.deletingPathExtension().lastPathComponent,
            executable.deletingLastPathComponent().lastPathComponent,
        ].compactMap { $0 }) else { return nil }
        if let gogIdentity {
            metadata.id = UUID()
            metadata.provider = .gog
            metadata.externalID = gogIdentity.externalID
            metadata.name = gogIdentity.name ?? metadata.name
        }
        return metadata
    }

    private func upsertImportedPresentationMetadata(_ metadata: StoreLibraryGame) {
        if let index = storeGames.firstIndex(where: { $0.storeReference == metadata.storeReference }) {
            var value = metadata
            value.id = storeGames[index].id
            value.preserveMeasuredActivity(from: storeGames[index])
            value.customArtworkPath = storeGames[index].customArtworkPath
            value.customArtworkOriginalPath = storeGames[index].customArtworkOriginalPath
            value.customArtworkCrop = storeGames[index].customArtworkCrop
            if let installation = installation(for: storeGames[index]) {
                value.isInstalled = installation.state.representsAnInstallation
                value.installPath = StoragePathResolver.resolve(installation.location, layout: storageLayout).path
                value.installedPlatform = installation.platform
                value.storageBytes = installation.installedSize
            } else {
                value.isInstalled = false
                value.installPath = nil
                value.installedPlatform = nil
                value.storageBytes = nil
            }
            storeGames[index] = value
        } else {
            storeGames.append(metadata)
        }
    }

    private func applyRenamedApplicationMetadata(_ metadata: StoreLibraryGame?, to applicationID: UUID, requestedName: String) {
        guard let applicationIndex = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        guard applications[applicationIndex].name == requestedName else { return }
        guard let metadata else {
            applications[applicationIndex].lastResult = "Renamed; no matching metadata found in Steam, Epic Games or GOG."
            save()
            return
        }

        // Keep the user's library name; the store record supplies artwork and
        // description, while the linked application remains the display-name source.
        applications[applicationIndex].name = requestedName
        applications[applicationIndex].publisher = metadata.developer ?? applications[applicationIndex].publisher
        applications[applicationIndex].storeProvider = metadata.provider
        applications[applicationIndex].storeExternalID = metadata.externalID
        applications[applicationIndex].storeMetadataOnly = true
        applications[applicationIndex].lastResult = "Matched metadata from \(metadata.provider.rawValue)"
        if let environmentIndex = environments.firstIndex(where: { $0.id == applications[applicationIndex].environmentID }) {
            environments[environmentIndex].name = requestedName
        }

        if let existingIndex = storeGames.firstIndex(where: {
            $0.provider == metadata.provider && $0.externalID == metadata.externalID
        }) {
            var value = metadata
            value.id = storeGames[existingIndex].id
            value.preserveMeasuredActivity(from: storeGames[existingIndex])
            value.customArtworkPath = storeGames[existingIndex].customArtworkPath
            value.customArtworkOriginalPath = storeGames[existingIndex].customArtworkOriginalPath
            value.customArtworkCrop = storeGames[existingIndex].customArtworkCrop
            // The rename resolved a new presentation identity. Do not merge
            // the old artwork back into the fresh metadata: artworkPath is
            // preferred by GameArtworkView and could otherwise keep showing
            // the provider cover belonging to the previous title. The user's
            // explicitly selected custom cover is independent and preserved.
            if let installation = installation(for: storeGames[existingIndex]) {
                value.isInstalled = installation.state.representsAnInstallation
                value.installPath = StoragePathResolver.resolve(installation.location, layout: storageLayout).path
                value.installedPlatform = installation.platform
                value.storageBytes = installation.installedSize
            } else {
                value.isInstalled = false
                value.installPath = nil
                value.installedPlatform = nil
                value.storageBytes = nil
            }
            storeGames[existingIndex] = value
        } else {
            storeGames.append(metadata)
        }
        save()
    }

    private func enrichInstalledApplicationMetadata() async {
        guard !isEnrichingInstalledApplicationMetadata else { return }
        isEnrichingInstalledApplicationMetadata = true
        defer { isEnrichingInstalledApplicationMetadata = false }
        let candidates = applications.filter {
            guard !$0.isSteamRuntimeHost else { return false }
            guard !$0.isInstallerOnly else { return false }
            if $0.storeProvider == nil && $0.storeExternalID == nil { return true }
            guard $0.usesStoreMetadataOnly,
                  let reference = $0.storeReference else { return false }
            guard let game = storeGames.first(where: { $0.storeReference == reference }) else { return true }
            return game.artworkPath == nil
                && game.portraitImageURL == nil
                && game.headerImageURL == nil
                && game.backgroundImageURL == nil
                && game.screenshotURLs?.isEmpty != false
        }
        var changed = false
        for candidate in candidates {
            let executable = URL(fileURLWithPath: candidate.executablePath)
            var metadata: StoreLibraryGame?
            if candidate.usesStoreMetadataOnly,
               let provider = candidate.storeProvider,
               let externalID = candidate.storeExternalID {
                switch provider {
                case .steam:
                    let seed = StoreLibraryGame(provider: .steam, externalID: externalID, name: candidate.name)
                    let refreshed = await services.steamLibrary.loadDetails(for: seed)
                    metadata = refreshed.hasPresentationMetadata ? refreshed : nil
                case .epic:
                    metadata = try? await services.epicLibrary.loadLibrary().first { $0.externalID == externalID }
                case .gog:
                    metadata = try? await services.gogLibrary.loadLibrary().first { $0.externalID == externalID }
                    if metadata.map(hasCatalogPresentationMetadata) != true {
                        metadata = await matchStoreMetadata(for: [
                            candidate.name,
                            executable.deletingPathExtension().lastPathComponent,
                            executable.deletingLastPathComponent().lastPathComponent,
                        ])
                        metadata?.id = UUID()
                        metadata?.provider = .gog
                        metadata?.externalID = externalID
                        metadata?.name = candidate.name
                    }
                }
            } else if candidate.storeProvider == nil && candidate.storeExternalID == nil {
                metadata = await matchStoreMetadata(for: [
                    candidate.name,
                    executable.deletingPathExtension().lastPathComponent,
                    executable.deletingLastPathComponent().lastPathComponent,
                ])
            } else {
                metadata = nil
            }
            guard let metadata,
            let index = applications.firstIndex(where: { $0.id == candidate.id }) else { continue }
            applications[index].publisher = metadata.developer ?? applications[index].publisher
            applications[index].storeProvider = metadata.provider
            applications[index].storeExternalID = metadata.externalID
            applications[index].storeMetadataOnly = true
            upsertImportedPresentationMetadata(metadata)
            changed = true
        }
        if changed { save() }
    }

    private func adoptGOGInstallationIdentity(
        _ identity: GOGInstalledGameIdentity,
        forApplicationAt applicationIndex: Int
    ) {
        guard applications.indices.contains(applicationIndex) else { return }
        let previousReference = applications[applicationIndex].storeReference
        applications[applicationIndex].storeProvider = .gog
        applications[applicationIndex].storeExternalID = identity.externalID
        applications[applicationIndex].storeMetadataOnly = true
        applications[applicationIndex].lastResult = "Recognized installed GOG game"

        if let existingIndex = storeGames.firstIndex(where: {
            $0.provider == .gog && $0.externalID == identity.externalID
        }) {
            let game = storeGames[existingIndex]
            recordInstallation(
                for: game,
                location: identity.installationURL,
                platform: .windows,
                environmentID: applications[applicationIndex].environmentID,
                executable: URL(fileURLWithPath: applications[applicationIndex].executablePath)
            )
            return
        }

        let presentation = previousReference.flatMap { reference in
            storeGames.first { $0.storeReference == reference }
        }
        let game = StoreLibraryGame(
            provider: .gog,
            externalID: identity.externalID,
            name: identity.name ?? applications[applicationIndex].name,
            developer: presentation?.developer ?? applications[applicationIndex].publisher,
            summary: presentation?.summary,
            artworkPath: presentation?.artworkPath,
            customArtworkPath: applications[applicationIndex].customArtworkPath,
            customArtworkOriginalPath: applications[applicationIndex].customArtworkOriginalPath,
            customArtworkCrop: applications[applicationIndex].customArtworkCrop,
            portraitImageURL: presentation?.portraitImageURL,
            headerImageURL: presentation?.headerImageURL,
            backgroundImageURL: presentation?.backgroundImageURL,
            screenshotURLs: presentation?.screenshotURLs,
            videos: presentation?.videos,
            storeRating: presentation?.storeRating,
            supportsWindows: true,
            supportsNativeMacOS: false,
            isInstalled: true,
            installPath: identity.installationURL.path,
            installedPlatform: .windows,
            storageBytes: applications[applicationIndex].storageBytes,
            compatibility: presentation?.compatibility
        )
        storeGames.append(game)
        recordInstallation(
            for: game,
            location: identity.installationURL,
            platform: .windows,
            environmentID: applications[applicationIndex].environmentID,
            executable: URL(fileURLWithPath: applications[applicationIndex].executablePath)
        )
    }

    nonisolated static func storeSearchTitle(from installerName: String) -> String {
        var value = installerName.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: " ")
        if value.lowercased().hasPrefix("setup ") { value.removeFirst("setup ".count) }
        for suffix in [" setup", " installer", " install"] where value.lowercased().hasSuffix(suffix) {
            value.removeLast(suffix.count)
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func beginInstallation(_ candidate: InstallCandidate, runtimeEngine: RuntimeEngine? = nil) {
        guard installationTask == nil else { return }
        let token = UUID()
        installationToken = token
        installationTask = Task { [weak self] in
            guard let self else { return nil }
            let result = await self.install(candidate, runtimeEngine: runtimeEngine)
            if self.installationToken == token {
                self.installationTask = nil
                self.installationToken = nil
            }
            return result
        }
    }

    func beginInstallerLaunch(_ candidate: InstallCandidate, runtimeEngine: RuntimeEngine) {
        guard installationTask == nil else { return }
        let token = UUID()
        installationToken = token
        installationTask = Task { [weak self] in
            guard let self else { return nil }
            let result = await self.runInstallerOnly(candidate, runtimeEngine: runtimeEngine)
            if self.installationToken == token {
                self.installationTask = nil
                self.installationToken = nil
            }
            return result
        }
    }

    func cancelInstallation() {
        installationTask?.cancel()
        installationTask = nil
        installationToken = nil
        installation = InstallationProgress(state: .cancelled)
    }

    func resetInstallation() {
        installationTask?.cancel()
        installationTask = nil
        installationToken = nil
        installation = InstallationProgress()
    }

    /// Avoids downloading compatibility data again for games that have it.
    private func keepingKnownCompatibility(in imported: [StoreLibraryGame]) -> [StoreLibraryGame] {
        imported.map { game in
            var value = game
            value.compatibility = value.compatibility ?? storeGames.first {
                $0.provider == game.provider && $0.externalID == game.externalID
            }?.compatibility
            return value
        }
    }

    /// Merges an import with the library as it is now. This must stay free of
    /// suspension points: an import takes long enough for the user to install,
    /// play or edit a game, and none of that may be replaced by older data.
    private func replaceStoreGames(for provider: GameLibraryProvider, with imported: [StoreLibraryGame]) -> Int {
        let existingGames = Dictionary(
            storeGames.filter { $0.provider == provider }.map { ($0.externalID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var seen: Set<String> = []
        let normalized = imported.filter { seen.insert($0.externalID).inserted }.map { game in
            var value = game
            value.entitlementState = .available
            if let existing = existingGames[game.externalID] {
                value.id = existing.id
                if value.hasPlaceholderName { value.name = existing.name }
                value.preserveMeasuredActivity(from: existing)
                value.preservePresentationMetadata(from: existing)
                // Uninstalled while the import was running.
                if value.isInstalled, !existing.isInstalled,
                   value.installPath.map({ FileManager.default.fileExists(atPath: $0) }) != true {
                    value.isInstalled = false
                    value.installPath = nil
                    value.installedPlatform = nil
                    value.storageBytes = nil
                }
            }
            return value
        }
        let importedIDs = Set(normalized.map(\.externalID))
        adoptProviderInstallations(normalized)
        storeGames.removeAll { $0.provider == provider }
        storeGames.append(contentsOf: normalized)
        if provider != .steam {
            preserveLocalInstalledEntitlements(for: provider, excluding: importedIDs, from: existingGames)
        }
        preserveCustomInstalledMetadata(for: provider, excluding: importedIDs, from: existingGames)
        storeGames.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return normalized.count
    }

    private func beginLibrarySync(_ provider: GameLibraryProvider) {
        activeLibrarySyncs.insert(provider)
        librarySyncStates[provider] = .syncing(provider)
        librarySyncState = .syncing(provider)
    }

    private func finishLibrarySync(_ provider: GameLibraryProvider) {
        activeLibrarySyncs.remove(provider)
        if let next = GameLibraryProvider.allCases.first(where: { activeLibrarySyncs.contains($0) }) {
            librarySyncState = .syncing(next)
        } else {
            librarySyncState = librarySyncStates[provider] ?? .idle
        }
    }

    func isLibrarySyncing(_ provider: GameLibraryProvider) -> Bool {
        activeLibrarySyncs.contains(provider)
    }

    /// A background refresh reports a failure through its sync state only.
    func syncSteamLibrary(isAutomatic: Bool = false) {
        guard !activeLibrarySyncs.contains(.steam) else { return }
        beginLibrarySync(.steam)
        Task {
            do {
                let imported = try await services.steamLibrary.loadLibrary()
                let count = replaceStoreGames(for: .steam, with: imported)
                librarySyncStates[.steam] = .succeeded(.steam, count: count)
                save()
            } catch {
                librarySyncStates[.steam] = .failed(.steam, message: SecretRedactor.redact(error.localizedDescription))
                if !isAutomatic {
                    present(error, title: "Steam Library couldn’t be imported", stage: "Reading the signed-in Steam library")
                }
            }
            finishLibrarySync(.steam)
        }
    }

    var usesSteamOnM1Wine: Bool { SteamOnM1Wine.appURL != nil }

    @discardableResult
    func openSteam(_ url: URL, launchArguments: [String] = []) -> Bool {
        guard usesSteamOnM1Wine else { return NSWorkspace.shared.open(url) }
        Task {
            do {
                if DrakensangSteamLauncher.applies(to: url) {
                    let operationKey = storeGames.first(where: {
                        $0.provider == .steam && $0.externalID == DrakensangSteamLauncher.appID
                    }).map { storeOperationKey(for: $0) }
                    let preparationMessage = "Starting Drakensang through Steam…"
                    if let operationKey { storeGameOperations[operationKey] = .awaitingProvider(preparationMessage) }
                    defer {
                        if let operationKey, storeGameOperations[operationKey] == .awaitingProvider(preparationMessage) {
                            storeGameOperations.removeValue(forKey: operationKey)
                        }
                    }
                    guard let runtime = DrakensangSteamLauncher.preferredRuntime(
                        in: try await services.runtimeManager.installedRuntimes()
                    ) else {
                        throw DrakensangLaunchError.unavailable("Drakensang requires the installed Game Porting Toolkit 3.0-2 runtime for its sound and DirectX 9 compatibility.")
                    }
                    try await DrakensangSteamLauncher.shared.open(
                        installation: SteamOnM1Wine.installation(), runtime: runtime,
                        root: storageLayout.rootURL.appending(path: "ExternalSteam/\(DrakensangSteamLauncher.appID)")
                    )
                } else if let d3dMetalSteamAppID = SteamD3DMetalCompatibility.appID(for: url) {
                    let d3dMetalRoot = storageLayout.rootURL.appending(path: "ExternalSteam/\(d3dMetalSteamAppID)")
                    guard let runtime = SteamD3DMetalCompatibility.preferredRuntime(
                        in: try await services.runtimeManager.installedRuntimes(), prefixRoot: d3dMetalRoot
                    ) else {
                        throw ProcessRunnerError.launchFailed("\(d3dMetalSteamAppID == SteamD3DMetalCompatibility.neverwinterAppID ? "Neverwinter" : "Sacred 2 Remaster") requires an installed, verified D3DMetal runtime.")
                    }
                    let needsSignIn = try await SteamD3DMetalCompatibility.shared.open(
                        installation: SteamOnM1Wine.installation(), runtime: runtime,
                        root: d3dMetalRoot,
                        appID: d3dMetalSteamAppID,
                        launchArguments: launchArguments
                    )
                    if needsSignIn, let game = storeGames.first(where: { $0.provider == .steam && $0.externalID == d3dMetalSteamAppID }) {
                        storeGameOperations[storeOperationKey(for: game)] = .awaitingProvider("Sign in to the separate Steam window for \(game.name), then launch the game there. This client uses D3DMetal.")
                    }
                } else {
                    try await SteamOnM1Wine.open(url, launchArguments: launchArguments)
                }
            } catch {
                present(error, title: "Steam on M1 Wine", stage: "Opening the default Windows Steam client")
            }
        }
        return true
    }

    func installSteamWindowsGame(_ game: StoreLibraryGame) {
        let key = storeOperationKey(for: game)
        guard game.provider == .steam,
              game.supportsWindows != false,
              game.resolvedEntitlementState.isUsable,
              linkedApplication(for: game) == nil,
              storeGameOperations[key] == nil else { return }
        if usesSteamOnM1Wine, let url = URL(string: "steam://install/\(game.externalID)") {
            openSteam(url)
            return
        }
        let poolKey = steamPoolKey(for: game)
        let token = UUID()
        storeOperationTokens[key] = token
        storeGameOperations[key] = .installing(StoreGameOperationProgress(
            message: "Preparing Steam for Windows…",
            fractionCompleted: nil
        ))
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                if let host = steamRuntimeHost(poolKey: poolKey) {
                    try await launchSteamInstall(game, using: host)
                } else {
                    let prepared = try await services.steamWindows.prepareClient(poolKey: poolKey) { [weak self] stage in
                        await self?.updateSteamPreparation(stage, key: key, token: token)
                    }
                    try await registerSteamRuntimeHost(prepared)
                    try await launchSteamInstall(game, applicationID: game.id, steamExecutable: prepared.steamExecutable, environment: prepared.installation.environment, runtime: prepared.installation.runtime)
                }
                try Task.checkCancellation()
                guard storeOperationTokens[key] == token else { return }
                storeGameOperations[key] = .awaitingProvider("Steam for Windows is open. Sign in and install the game there, then refresh this status.")
                storeOperationTasks[key] = nil
                save()
            } catch is CancellationError {
                finishCancelledStoreOperation(key: key, token: token)
            } catch {
                guard storeOperationTokens[key] == token else { return }
                storeGameOperations[key] = .failed(SecretRedactor.redact(error.localizedDescription))
                storeOperationTasks[key] = nil
                present(error, title: "\(game.name) couldn’t be prepared", stage: "Installing Valve’s Windows Steam client in Boreal")
            }
        }
        storeOperationTasks[key] = task
    }

    func refreshSteamWindowsGame(_ game: StoreLibraryGame) {
        if usesSteamOnM1Wine {
            syncSteamLibrary()
            return
        }
        let key = storeOperationKey(for: game)
        guard game.provider == .steam,
              let host = steamRuntimeHost(poolKey: steamPoolKey(for: game)),
              let environmentRecord = environment(id: host.environmentID),
              let managed = managedEnvironment(from: environmentRecord),
              let appIndex = applications.firstIndex(where: {
                  $0.storeProvider == .steam && $0.storeExternalID == game.externalID && !$0.isSteamRuntimeHost
              }) else {
            refreshSteamWindowsGameWithoutApplication(game, key: key)
            return
        }
        guard let installation = SteamWindowsService.installedGameDirectory(appID: game.externalID, in: managed) else {
            storeGameOperations[key] = .awaitingProvider("Steam has not finished installing this game in the Windows Steam bottle yet.")
            return
        }
        applications[appIndex].executablePath = host.executablePath
        applications[appIndex].installerPath = "steam-windows-game"
        applications[appIndex].status = .ready
        if applications[appIndex].compatibilityProfile == nil {
            applications[appIndex].compatibilityProfile = .default
        }
        applications[appIndex].storageBytes = GameStorage.allocatedSize(of: installation) ?? 0
        markSteamGameInstalled(game, installationPath: installation.path, environmentID: host.environmentID)
        storeGameOperations[key] = nil
        storeOperationTasks[key] = nil
        storeOperationTokens[key] = nil
        save()
    }

    private func refreshSteamWindowsGameWithoutApplication(_ game: StoreLibraryGame, key: String) {
        guard game.provider == .steam, let host = steamRuntimeHost(poolKey: steamPoolKey(for: game)),
              let environmentRecord = environment(id: host.environmentID),
              let managed = managedEnvironment(from: environmentRecord),
              let installation = SteamWindowsService.installedGameDirectory(appID: game.externalID, in: managed) else {
            storeGameOperations[key] = .awaitingProvider("Steam has not finished installing this game in the Windows Steam bottle yet.")
            return
        }
        let app = steamWindowsApplication(
            game: game,
            executable: URL(fileURLWithPath: host.executablePath),
            environmentID: host.environmentID,
            status: .ready,
            graphics: environmentRecord.graphics,
            poolKey: steamPoolKey(for: game)
        )
        applications.append(app)
        Task {
            await refreshAuxiliaryExecutables(for: app.id, searchRoot: installation)
            save()
        }
        if let index = applications.firstIndex(where: { $0.id == app.id }) {
            applications[index].storageBytes = GameStorage.allocatedSize(of: installation) ?? 0
        }
        markSteamGameInstalled(game, installationPath: installation.path, environmentID: host.environmentID)
        storeGameOperations[key] = nil
        storeOperationTasks[key] = nil
        storeOperationTokens[key] = nil
        save()
    }

    private func markSteamGameInstalled(_ game: StoreLibraryGame, installationPath: String, environmentID: UUID? = nil) {
        guard let index = storeGames.firstIndex(where: { $0.id == game.id }) else { return }
        storeGames[index].isInstalled = true
        storeGames[index].installPath = installationPath
        storeGames[index].installedPlatform = .windows
        storeGames[index].storageBytes = GameStorage.allocatedSize(of: URL(fileURLWithPath: installationPath))
        recordInstallation(
            for: game,
            location: URL(fileURLWithPath: installationPath, isDirectory: true),
            platform: .windows,
            environmentID: environmentID
        )
        SoundService.shared.play(.downloadCompleted)
    }

    private func steamRuntimeHost(poolKey: String = "shared") -> WindowsApplication? {
        applications.first {
            $0.isSteamRuntimeHost
                && ($0.steamPoolKey ?? "shared") == poolKey
                && FileManager.default.fileExists(atPath: $0.executablePath)
        }
    }

    private func steamPoolKey(for game: StoreLibraryGame) -> String {
        if let application = applications.first(where: {
            !$0.isSteamRuntimeHost
                && $0.storeProvider == game.provider
                && $0.storeExternalID == game.externalID
        }), let persistedPoolKey = application.steamPoolKey {
            return persistedPoolKey
        }
        let hasDedicatedCompatibility = GameGraphicsProfiles.profile(
            provider: game.provider,
            externalID: game.externalID
        )?.enforcedBackend != nil
            || GameRuntimeProfiles.requiredEngine(
                provider: game.provider,
                externalID: game.externalID
            ) != nil
        return hasDedicatedCompatibility ? "dedicated:\(game.externalID)" : "shared"
    }

    private func registerSteamRuntimeHost(_ prepared: SteamWindowsClientCommit) async throws {
        let managed = prepared.installation.environment
        guard let firstLaunch = prepared.installation.firstLaunch else {
            throw SteamWindowsError.clientExecutableMissing
        }
        let environment = WindowsEnvironment(
            id: managed.id,
            name: prepared.poolKey == "shared" ? "Steam for Windows" : "Steam for Windows · \(prepared.poolKey)",
            runtime: runtimeDescription(for: prepared.installation.runtime),
            graphics: prepared.installation.runtime.graphicsName,
            runtimeID: prepared.installation.runtime.id,
            rootPath: managed.rootURL.path,
            prefixPath: managed.prefixURL.path,
            logsPath: managed.logsURL.path
        )
        let host = WindowsApplication(
            name: "Steam for Windows",
            publisher: "Valve",
            executablePath: prepared.steamExecutable.path,
            installerPath: "steam-windows-client",
            environmentID: managed.id,
            status: .running,
            graphics: prepared.installation.runtime.graphicsName,
            lastOpened: .now,
            iconSymbol: "gamecontroller.fill",
            lastResult: "Steam for Windows manages downloads and launch",
            steamPoolKey: prepared.poolKey
        )
        environments.append(environment)
        applications.append(host)
        activeSessions[host.id] = firstLaunch
        activeEnvironments[host.id] = managed
        activeRuntimes[host.id] = prepared.installation.runtime
        save()
        monitorLauncher(session: firstLaunch, appID: host.id)
        monitorEnvironmentSession(environment: managed, runtime: prepared.installation.runtime, appID: host.id)
    }

    private func launchSteamInstall(_ game: StoreLibraryGame, using host: WindowsApplication) async throws {
        guard let environmentRecord = environment(id: host.environmentID),
              let managed = managedEnvironment(from: environmentRecord),
              let runtime = try await runtime(for: environmentRecord) else {
            throw InstallerServiceError.noRuntimeAvailable
        }
        try await launchSteamInstall(
            game,
            applicationID: host.id,
            steamExecutable: URL(fileURLWithPath: host.executablePath),
            environment: managed,
            runtime: runtime
        )
    }

    private func launchSteamInstall(
        _ game: StoreLibraryGame,
        applicationID: UUID,
        steamExecutable: URL,
        environment: ManagedBorealEnvironment,
        runtime: InstalledRuntime
    ) async throws {
        let bootstrapWindowsPlan = SteamWindowsService.bootstrapPlan(steamExecutable: steamExecutable)
        let bootstrap = try await services.launchCoordinator.start(
            plan: await makeLaunchPlan(
                bootstrapWindowsPlan,
                applicationID: applicationID,
                provider: .steam,
                externalID: game.externalID,
                environment: environment,
                runtime: runtime,
                profile: nil
            ),
            environment: environment,
            runtime: runtime
        ).processSession
        Task { _ = try? await services.processRunner.waitForExit(bootstrap) }
        try await Task.sleep(for: .milliseconds(400))
        let windowsPlan = SteamWindowsService.protocolPlan("steam://install/\(game.externalID)", steamExecutable: steamExecutable)
        let session = try await services.launchCoordinator.start(
            plan: await makeLaunchPlan(
                windowsPlan,
                applicationID: applicationID,
                provider: .steam,
                externalID: game.externalID,
                environment: environment,
                runtime: runtime,
                profile: nil
            ),
            environment: environment,
            runtime: runtime
        ).processSession
        Task { _ = try? await services.processRunner.waitForExit(session) }
    }

    private func makeLaunchPlan(
        _ windowsPlan: WindowsLaunchPlan,
        applicationID: UUID,
        provider: GameLibraryProvider?,
        externalID: String?,
        environment: ManagedBorealEnvironment,
        runtime: InstalledRuntime,
        profile: WineCompatibilityProfile?,
        directXAPIOverride: GraphicsAPI? = nil,
        gameRoot: URL? = nil
    ) async -> LaunchPlan {
        let storeReference = provider.flatMap { provider in
            externalID.map { externalID in StoreReference(provider: provider, externalID: externalID) }
        }
        var launchWindowsPlan = windowsPlan
        let advancedConfiguration = advancedConfigurations[applicationID]
        if let advancedConfiguration {
            launchWindowsPlan = applying(advancedConfiguration, to: launchWindowsPlan)
        }
        let installationID = installations.first {
            $0.gameID == applicationID || $0.storeReference == storeReference
        }?.id
        let requestedBackend = profile?.graphicsBackend ?? .automatic
        let selectedAPI = directXAPIOverride ?? profile?.graphicsAPI ?? environment.configuration.graphicsAPI
        let gameProfile = provider.flatMap { provider in
            externalID.flatMap { externalID in GameGraphicsProfiles.profile(provider: provider, externalID: externalID) }
        }
        let apiIntent = profile ?? WineCompatibilityProfile(
            graphicsAPI: environment.configuration.graphicsAPI == .automatic ? nil : environment.configuration.graphicsAPI
        )
        let resolvedAPI = selectedAPI == .automatic
            ? CompatibilityPreparationResolver.directXAPI(
                executable: windowsPlan.executable,
                userProfile: apiIntent,
                gameProfile: gameProfile
            )
            : selectedAPI
        let architecture = environment.configuration.resolvedPrefixArchitecture(runtimeSupportsWoW64: runtime.features?.supportsWoW64 == true)
        let graphicsResolution = CompatibilityPreparationResolver.graphicsResolution(
            api: resolvedAPI,
            requestedBackend: requestedBackend,
            gameProfile: environment.purpose == .sharedStore ? nil : gameProfile,
            runtime: runtime,
            architecture: architecture,
            fallback: profile?.graphicsFallback ?? .none
        )
        var temporalWindowsPlan = launchWindowsPlan
        var temporalConfiguration = profile?.temporalUpscaling ?? environment.configuration.temporalUpscaling
        if temporalConfiguration.mode == .automatic,
           profile?.upscalingBridge == .ngxToMetalFX || environment.configuration.upscalingBridge == .ngxToMetalFX {
            // Preserve older persisted profiles while exposing the explicit
            // requested/effective temporal path in the new launch plan.
            temporalConfiguration.mode = .metalFXBridge
        }
        if temporalConfiguration.mode == .optiScaler,
           temporalConfiguration.optiScaler.proxyStrategy == .automatic,
           let preferredProxy = GameGraphicsProfiles.preferredOptiScalerProxy(
               provider: provider,
               externalID: externalID
           ) {
            temporalConfiguration.optiScaler.proxyStrategy = .named(preferredProxy)
        }
        if temporalConfiguration.mode == .optiScaler,
           temporalConfiguration.optiScaler.frameGeneration.hudHandling == .automatic,
           let preferredHUDHandling = GameGraphicsProfiles.preferredOptiScalerHUDHandling(
               provider: provider,
               externalID: externalID
           ) {
            temporalConfiguration.optiScaler.frameGeneration.hudHandling = preferredHUDHandling
        }
        if temporalConfiguration.mode == .optiScaler,
           temporalConfiguration.optiScaler.upscalerInput == .automatic,
           let preferredUpscalerInput = GameGraphicsProfiles.preferredOptiScalerUpscalerInput(
              provider: provider,
              externalID: externalID
           ) {
            temporalConfiguration.optiScaler.upscalerInput = preferredUpscalerInput
        }
        if temporalConfiguration.mode == .optiScaler,
           temporalConfiguration.optiScaler.preserveSwapChain == nil,
           let preferredPreserveSwapChain = GameGraphicsProfiles.preferredOptiScalerPreserveSwapChain(
               provider: provider,
               externalID: externalID
           ) {
            temporalConfiguration.optiScaler.preserveSwapChain = preferredPreserveSwapChain
        }
        if temporalConfiguration.mode == .optiScaler,
           temporalConfiguration.optiScaler.skipResizeBuffers == nil,
           let preferredSkipResizeBuffers = GameGraphicsProfiles.preferredOptiScalerSkipResizeBuffers(
               provider: provider,
               externalID: externalID
           ) {
            temporalConfiguration.optiScaler.skipResizeBuffers = preferredSkipResizeBuffers
        }
        let temporalRoot = (gameRoot ?? launchWindowsPlan.executable.deletingLastPathComponent()).standardizedFileURL
        let temporalComponentStore = ManagedTemporalComponentStore(
            rootURL: runtime.rootURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appending(path: "Components", directoryHint: .isDirectory)
        )
        let temporalGame = await services.gameUpscalerAnalyzer.analyze(
            gameRoot: temporalRoot,
            executable: launchWindowsPlan.processExecutablePath.map { URL(fileURLWithPath: $0) } ?? launchWindowsPlan.executable
        )
        let metalFX = await Task.detached(priority: .utility) {
            MetalFXBridgeAnalyzer.inspect(runtime: runtime)
        }.value
        let componentReferences = await Task.detached(priority: .utility) {
            (
                temporalComponentStore.reference(for: .dlsstweaks),
                temporalComponentStore.reference(for: .optiScaler, version: temporalConfiguration.optiScaler.componentVersion)
            )
        }.value
        let supportsOptiPatcher = applications.first(where: { $0.id == applicationID })
            .map { GameLaunchCompatibility.supportsDLSSUnlocker(for: $0) }
            ?? (provider == .steam && externalID == GameLaunchCompatibility.gtaSanAndreasDefinitiveEditionSteamAppID)
        let optiPatcherAvailable = supportsOptiPatcher
            && componentReferences.1?.requiredFiles.contains {
                $0.caseInsensitiveCompare("plugins/OptiPatcher.asi") == .orderedSame
            } == true
        let temporalPlan = TemporalUpscalingResolutionEngine.resolve(
            game: temporalGame,
            runtime: runtime,
            graphicsStack: graphicsResolution.stack,
            configuration: temporalConfiguration,
            metalFX: metalFX,
            dlsstweaks: componentReferences.0,
            optiScaler: componentReferences.1,
            applicationID: applicationID,
            graphicsAPI: resolvedAPI,
            executableArchitecture: WindowsExecutableArchitecture.inspect(
                launchWindowsPlan.processExecutablePath.map { URL(fileURLWithPath: $0) } ?? launchWindowsPlan.executable
            ),
            optiPatcherAvailable: optiPatcherAvailable
        )
        if temporalPlan.effective == .optiScaler {
            let executable = launchWindowsPlan.processExecutablePath.map { URL(fileURLWithPath: $0) }
                ?? launchWindowsPlan.executable
            let gameRoot = executable.deletingLastPathComponent().standardizedFileURL
            let configuration = temporalPlan.requested.optiScaler
            let installation = OptiScalerRecoveryManager.installationState(gameRoot: gameRoot)
            // The explicit process path identifies the game binary. Do not
            // deploy beside Steam bootstrap or auxiliary executables.
            if configuration.frameGenerationEnabled,
               launchWindowsPlan.processExecutablePath != nil,
               installation == .notManaged,
               let reference = componentReferences.1 {
                do {
                    let receipt = try await services.optiScalerManager.inject(
                        reference: reference,
                        configuration: configuration,
                        gameRoot: gameRoot,
                        gameExecutable: executable,
                        applicationID: applicationID,
                        targetArchitecture: WindowsExecutableArchitecture.inspect(executable),
                        antiCheat: temporalGame.antiCheat,
                        confirmUnknownInjectionPolicy: true
                    )
                    frameGenerationLogger.info(
                        "OptiScaler was deployed for enabled in-process Frame Generation; appID=\(applicationID.uuidString, privacy: .public), gameRoot=\(gameRoot.path, privacy: .public), receipt=\(receipt.id.uuidString, privacy: .public)"
                    )
                } catch {
                    frameGenerationLogger.error(
                        "OptiScaler could not be deployed for enabled in-process Frame Generation; appID=\(applicationID.uuidString, privacy: .public), error=\(error.localizedDescription, privacy: .public)"
                    )
                }
            } else {
                do {
                    _ = try await services.optiScalerManager.reconfigure(
                        gameRoot: gameRoot,
                        configuration: configuration
                    )
                } catch {
                    frameGenerationLogger.error(
                        "OptiScaler settings could not be applied before launch; appID=\(applicationID.uuidString, privacy: .public), gameRoot=\(gameRoot.path, privacy: .public), error=\(error.localizedDescription, privacy: .public)"
                    )
                }
            }
        }
        temporalWindowsPlan.temporalUpscalingPlan = temporalPlan
        temporalWindowsPlan = CounterStrike16Compatibility.applying(to: temporalWindowsPlan, runtime: runtime)
        temporalWindowsPlan.configurationFingerprint = ConfigurationFingerprint.make(
            runtimeFingerprint: "\(runtime.id):\(runtime.wineVersion)",
            graphicsStack: graphicsResolution.stack,
            componentVersions: temporalPlan.componentVersions,
            prefixMode: environment.configuration.resolvedPrefixMode(runtimeSupportsWoW64: runtime.features?.supportsWoW64 == true),
            windowsVersion: WineWindowsVersion(rawValue: environment.configuration.windowsVersion) ?? .windows11,
            dependencies: environment.configuration.requiredDependencies.sorted { $0.rawValue < $1.rawValue },
            dllOverrides: advancedConfiguration?.dllOverrides ?? [],
            environmentVariables: advancedConfiguration?.environmentVariables ?? [],
            upscalingConfiguration: temporalPlan.fingerprintSegment
        )
        return LaunchPlan(
            traceID: OperationTraceID(),
            applicationID: applicationID,
            installationID: installationID,
            environmentID: environment.id,
            runtimeID: runtime.id,
            provider: provider,
            externalID: externalID,
            windowsPlan: temporalWindowsPlan,
            graphicsBackend: graphicsResolution.stack.backend,
            compatibilityProfile: profile,
            graphicsStack: graphicsResolution.stack,
            prefixMode: environment.configuration.resolvedPrefixMode(runtimeSupportsWoW64: runtime.features?.supportsWoW64 == true),
            windowsVersion: WineWindowsVersion(rawValue: environment.configuration.windowsVersion) ?? .windows11,
            directXAPI: resolvedAPI,
            dependencies: environment.configuration.requiredDependencies.sorted { $0.rawValue < $1.rawValue },
            environmentPurpose: environment.purpose,
            executableArchitecture: WindowsExecutableArchitecture.inspect(windowsPlan.executable),
            temporalUpscalingPlan: temporalPlan,
            configurationFingerprint: temporalWindowsPlan.configurationFingerprint
        )
    }

    private func applying(
        _ configuration: GameAdvancedConfiguration,
        to windowsPlan: WindowsLaunchPlan
    ) -> WindowsLaunchPlan {
        var result = windowsPlan
        let owned = result.environment.filter { EnvironmentVariableSanitizer.borealOwnedKeys.contains($0.key.uppercased()) }
        let sanitized = EnvironmentVariableSanitizer.merge(
            base: result.environment,
            custom: configuration.environmentVariables,
            borealOwned: owned,
            developerMode: UserDefaults.standard.bool(forKey: "developerMode")
        )
        result.environment = sanitized.values

        let managedOverrides = result.environment["WINEDLLOVERRIDES"].map(parseDLLOverrides) ?? []
        let mergedOverrides = DLLOverrideMerger.merge(managed: managedOverrides, manual: configuration.dllOverrides)
        result.environment.removeValue(forKey: "WINEDLLOVERRIDES")
        if !mergedOverrides.overrides.isEmpty {
            result.environment["WINEDLLOVERRIDES"] = mergedOverrides.overrides.map {
                "\($0.library)=\($0.mode.wineValue)"
            }.joined(separator: ";")
        }
        return result
    }

    private func parseDLLOverrides(_ value: String) -> [DLLOverride] {
        value.split(separator: ";").compactMap { entry in
            let parts = entry.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            let mode: DLLOverrideMode
            switch String(parts[1]) {
            case "n": mode = .native
            case "b": mode = .builtin
            case "n,b": mode = .nativeThenBuiltin
            case "b,n": mode = .builtinThenNative
            case "": mode = .disabled
            default: return nil
            }
            return DLLOverride(library: String(parts[0]), mode: mode)
        }
    }

    func refreshEpicConnection() {
        Task { epicConnectionState = await services.epicLibrary.connectionState() }
    }

    func prepareEpicSupport() {
        guard !epicConnectionState.isBusy else { return }
        epicConnectionState = .preparingSupport
        Task {
            do {
                try await services.epicLibrary.prepareSupport()
                epicConnectionState = await services.epicLibrary.connectionState()
            } catch {
                epicConnectionState = .failed(SecretRedactor.redact(error.localizedDescription))
                present(error, title: "Epic support couldn’t be installed", stage: "Downloading and verifying Legendary")
            }
        }
    }

    func connectEpic(authorizationCode: String) {
        guard !epicConnectionState.isBusy else { return }
        epicConnectionState = .authenticating
        Task {
            do {
                let displayName = try await services.epicLibrary.authenticate(authorizationCode: authorizationCode)
                epicConnectionState = .connected(displayName: displayName)
                SoundService.shared.play(.confirmation)
                syncEpicLibrary()
            } catch {
                epicConnectionState = .failed(SecretRedactor.redact(error.localizedDescription))
                present(error, title: "Epic account couldn’t be connected", stage: "Exchanging the one-time authorization code")
            }
        }
    }

    func disconnectEpic() {
        guard !epicConnectionState.isBusy else { return }
        Task {
            do {
                try await services.epicLibrary.disconnect()
                removeStoreGamesExceptCustomInstalledMetadata(for: .epic)
                epicConnectionState = .disconnected
                save()
            } catch {
                epicConnectionState = .failed(SecretRedactor.redact(error.localizedDescription))
                present(error, title: "Epic account couldn’t be disconnected", stage: "Deleting Legendary account credentials")
            }
        }
    }

    /// A background refresh reports a failure through its sync state only.
    func syncEpicLibrary(isAutomatic: Bool = false) {
        guard !activeLibrarySyncs.contains(.epic) else { return }
        beginLibrarySync(.epic)
        Task {
            do {
                let imported = await enrichCompatibility(in: keepingKnownCompatibility(in: try await services.epicLibrary.loadLibrary()))
                let count = replaceStoreGames(for: .epic, with: imported)
                librarySyncStates[.epic] = .succeeded(.epic, count: count)
                epicConnectionState = await services.epicLibrary.connectionState()
                save()
            } catch {
                librarySyncStates[.epic] = .failed(.epic, message: SecretRedactor.redact(error.localizedDescription))
                epicConnectionState = await services.epicLibrary.connectionState()
                if !isAutomatic {
                    present(error, title: "Epic Library couldn’t be imported", stage: "Reading the connected Epic account")
                }
            }
            finishLibrarySync(.epic)
        }
    }

    func refreshGOGConnection() {
        Task { gogConnectionState = await services.gogLibrary.connectionState() }
    }

    func prepareGOGSupport() {
        guard !gogConnectionState.isBusy else { return }
        gogConnectionState = .preparingSupport
        Task {
            do {
                try await services.gogLibrary.prepareSupport()
                gogConnectionState = await services.gogLibrary.connectionState()
            } catch {
                gogConnectionState = .failed(SecretRedactor.redact(error.localizedDescription))
                present(error, title: "GOG support couldn’t be installed", stage: "Downloading and verifying heroic-gogdl")
            }
        }
    }

    func connectGOG(authorizationCode: String) {
        guard !gogConnectionState.isBusy else { return }
        gogConnectionState = .authenticating
        Task {
            do {
                let displayName = try await services.gogLibrary.authenticate(authorizationCode: authorizationCode)
                gogConnectionState = .connected(displayName: displayName)
                SoundService.shared.play(.confirmation)
                syncGOGLibrary()
            } catch {
                gogConnectionState = .failed(SecretRedactor.redact(error.localizedDescription))
                present(error, title: "GOG account couldn’t be connected", stage: "Exchanging the one-time authorization code")
            }
        }
    }

    func disconnectGOG() {
        guard !gogConnectionState.isBusy else { return }
        Task {
            do {
                try await services.gogLibrary.disconnect()
                removeStoreGamesExceptCustomInstalledMetadata(for: .gog)
                gogConnectionState = .disconnected
                save()
            } catch {
                gogConnectionState = .failed(SecretRedactor.redact(error.localizedDescription))
                present(error, title: "GOG account couldn’t be disconnected", stage: "Deleting local GOG credentials")
            }
        }
    }

    /// A background refresh reports a failure through its sync state only.
    func syncGOGLibrary(isAutomatic: Bool = false) {
        guard !activeLibrarySyncs.contains(.gog) else { return }
        beginLibrarySync(.gog)
        Task {
            do {
                let imported = await enrichCompatibility(in: keepingKnownCompatibility(in: try await services.gogLibrary.loadLibrary()))
                let count = replaceStoreGames(for: .gog, with: imported)
                librarySyncStates[.gog] = .succeeded(.gog, count: count)
                gogConnectionState = await services.gogLibrary.connectionState()
                save()
            } catch {
                librarySyncStates[.gog] = .failed(.gog, message: SecretRedactor.redact(error.localizedDescription))
                gogConnectionState = await services.gogLibrary.connectionState()
                if !isAutomatic {
                    present(error, title: "GOG Library couldn’t be imported", stage: "Reading the connected GOG account")
                }
            }
            finishLibrarySync(.gog)
        }
    }

    func importGOGPlaytime(for game: StoreLibraryGame) async throws -> Int {
        guard game.provider == .gog else { throw CocoaError(.featureUnsupported) }
        let importedMinutes = try await services.gogLibrary.importPlaytimeMinutes(appID: game.externalID)
        guard let index = storeGames.firstIndex(where: {
            $0.provider == .gog && $0.externalID == game.externalID
        }) else { throw GOGServiceError.invalidResponse }
        storeGames[index].playtimeMinutes = max(storeGames[index].playtimeMinutes, importedMinutes)
        save()
        return importedMinutes
    }

    func syncLibrary(_ provider: GameLibraryProvider, isAutomatic: Bool = false) {
        switch provider {
        case .steam: syncSteamLibrary(isAutomatic: isAutomatic)
        case .epic: syncEpicLibrary(isAutomatic: isAutomatic)
        case .gog: syncGOGLibrary(isAutomatic: isAutomatic)
        }
    }

    // MARK: - Installed game discovery

    var gameDiscoveryConfiguration: GameDiscoveryConfiguration {
        GameDiscoveryConfiguration.load()
    }

    func updateGameDiscoveryConfiguration(_ configuration: GameDiscoveryConfiguration) {
        configuration.save()
        scanForInstalledGames(force: true)
    }

    func addGameDiscoveryRoot(_ url: URL) {
        var configuration = gameDiscoveryConfiguration
        let selected = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: selected.path),
              !configuration.customRoots.contains(where: { $0.standardizedFileURL.path.caseInsensitiveCompare(selected.path) == .orderedSame }) else { return }
        configuration.customRoots.append(selected)
        configuration.save()
        scanForInstalledGames(force: true)
    }

    func removeGameDiscoveryRoot(_ url: URL) {
        var configuration = gameDiscoveryConfiguration
        configuration.customRoots.removeAll { $0.standardizedFileURL.path.caseInsensitiveCompare(url.standardizedFileURL.path) == .orderedSame }
        configuration.save()
        scanForInstalledGames(force: true)
    }

    func scanForInstalledGames(force: Bool = true) {
        guard gameDiscoveryTask == nil else { return }
        let configuration = gameDiscoveryConfiguration
        let context = makeGameDiscoveryContext(configuration: configuration)
        let cache = gameDiscoveryCache
        let cacheURL = storageLayout.rootURL.appending(path: "Discovery/game-discovery.json")
        gameDiscoveryState = .scanning
        let task = Task { [weak self] in
            let outcome = await Task.detached(priority: .utility) {
                GameDiscoveryService.scan(context: context, configuration: configuration, cache: cache, force: force)
            }.value
            guard !Task.isCancelled else {
                self?.gameDiscoveryTask = nil
                return
            }
            guard let self else { return }
            self.gameDiscoveryCache = outcome.cache
            self.gameDiscoveryLastScannedAt = outcome.result.scannedAt
            self.gameDiscoveryCandidates = outcome.result.candidates
            self.gameDiscoveryState = .loaded(
                candidateCount: outcome.result.candidates.count,
                changedRootCount: outcome.result.changedRootCount
            )
            GameDiscoveryCacheStore.save(outcome.cache, at: cacheURL)
            self.gameDiscoveryTask = nil
            self.automaticallyImportDiscoveredGames(outcome.result.candidates, configuration: configuration)
        }
        gameDiscoveryTask = task
    }

    func runAutomaticGameDiscovery() async {
        scanForInstalledGames(force: false)
        while gameDiscoveryTask != nil {
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func importDiscoveredGame(_ candidate: GameDiscoveryCandidate) {
        gameDiscoveryCandidates.removeAll { $0.id == candidate.id }

        // Windows Steam is an authoritative client/runtime. A discovery hit
        // refreshes Steam's canonical library instead of registering the game
        // as a direct EXE application and bypassing Steamworks/DRM.
        if candidate.storeReference?.provider == .steam {
            syncSteamLibrary()
            return
        }

        if let environmentID = candidate.environmentID {
            importDiscoveredGameIntoExistingEnvironment(candidate, environmentID: environmentID)
            return
        }

        if let reference = candidate.storeReference {
            let game: StoreLibraryGame
            if let existing = storeGames.first(where: { $0.storeReference == reference }) {
                game = existing
            } else {
                game = StoreLibraryGame(provider: reference.provider, externalID: reference.externalID, name: candidate.name)
                storeGames.append(game)
                storeGames.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                save()
            }
            registerExistingGame(game, at: candidate.executablePath)
            return
        }

        addExistingWindowsApp(at: candidate.executablePath)
    }

    private func makeGameDiscoveryContext(configuration: GameDiscoveryConfiguration) -> GameDiscoveryContext {
        let homeURL = FileManager.default.homeDirectoryForCurrentUser
        let environments = environments.compactMap { environment -> GameDiscoveryEnvironment? in
            guard let prefixPath = environment.prefixPath else { return nil }
            let prefixURL = URL(fileURLWithPath: prefixPath, isDirectory: true).standardizedFileURL
            let rootURL = environment.rootPath.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
                ?? prefixURL.deletingLastPathComponent()
            return GameDiscoveryEnvironment(id: environment.id, rootURL: rootURL, prefixURL: prefixURL)
        }
        let existingExecutablePaths = Set(applications.map { normalizedDiscoveryPath(URL(fileURLWithPath: $0.executablePath)) })
        let existingInstallPaths = Set(
            installations.compactMap { installation -> String? in
                guard installation.state.representsAnInstallation else { return nil }
                return normalizedDiscoveryPath(InstallationStateResolver.resolvedLocation(for: installation, layout: storageLayout))
            }
            + storeGames.compactMap { game -> String? in
                guard game.isInstalled, let installPath = game.installPath else { return nil }
                return normalizedDiscoveryPath(URL(fileURLWithPath: installPath, isDirectory: true))
            }
        )
        let existingStoreReferences = Set(
            applications.compactMap(\.storeReference)
                + installations.compactMap(\.storeReference)
                + storeGames.filter(\.isInstalled).map(\.storeReference)
        )
        return GameDiscoveryContext(
            homeURL: homeURL,
            applicationSupportURL: storageLayout.rootURL,
            borealGamesRoot: storageLayout.gamesURL,
            environments: environments,
            customRoots: configuration.customRoots,
            existingExecutablePaths: existingExecutablePaths,
            existingInstallPaths: existingInstallPaths,
            existingStoreReferences: existingStoreReferences
        )
    }

    private func automaticallyImportDiscoveredGames(
        _ candidates: [GameDiscoveryCandidate],
        configuration: GameDiscoveryConfiguration
    ) {
        guard configuration.automaticImportMode != .never else { return }
        let eligible = candidates.filter {
            configuration.automaticImportMode == .all || $0.isAutomaticallyImportable
        }
        var importedUnlinkedExecutable = false
        for candidate in eligible {
            if candidate.storeReference != nil || candidate.environmentID != nil {
                importDiscoveredGame(candidate)
            } else if !importedUnlinkedExecutable {
                // `addExistingWindowsApp` owns one global preparation task. Do
                // not silently discard the remaining candidates by starting
                // several imports against that same task.
                importedUnlinkedExecutable = true
                importDiscoveredGame(candidate)
            }
        }
    }

    private func importDiscoveredGameIntoExistingEnvironment(
        _ candidate: GameDiscoveryCandidate,
        environmentID: UUID
    ) {
        guard let environmentRecord = environment(id: environmentID),
              let prefixPath = environmentRecord.prefixPath,
              FileManager.default.fileExists(atPath: candidate.executablePath.path),
              isWithin(candidate.executablePath, root: URL(fileURLWithPath: prefixPath, isDirectory: true)),
              !applications.contains(where: {
                  $0.executablePath.caseInsensitiveCompare(candidate.executablePath.path) == .orderedSame
                      || (candidate.storeReference != nil && $0.storeReference == candidate.storeReference)
              }) else { return }

        let game: StoreLibraryGame?
        if let reference = candidate.storeReference {
            if let existing = storeGames.first(where: { $0.storeReference == reference }) {
                game = existing
            } else {
                let created = StoreLibraryGame(provider: reference.provider, externalID: reference.externalID, name: candidate.name)
                storeGames.append(created)
                game = created
            }
        } else {
            game = nil
        }
        let application = WindowsApplication(
            name: candidate.name,
            publisher: candidate.storeReference?.provider.rawValue ?? "Windows application",
            executablePath: candidate.executablePath.path,
            installerPath: "existing-installation",
            environmentID: environmentID,
            status: .ready,
            compatibility: game?.compatibility?.tier.rating ?? .unknown,
            windowsVersion: environmentRecord.windowsVersion,
            graphics: environmentRecord.graphics,
            storageBytes: GameStorage.allocatedSize(of: candidate.installPath) ?? 0,
            iconSymbol: candidate.storeReference?.provider.symbol ?? "gamecontroller.fill",
            lastResult: "Imported by Game Discovery",
            storeProvider: candidate.storeReference?.provider,
            storeExternalID: candidate.storeReference?.externalID,
            compatibilityProfile: .default
        )
        applications.append(application)
        if let game {
            guard let gameIndex = storeGames.firstIndex(where: { $0.id == game.id }) else { return }
            storeGames[gameIndex].isInstalled = true
            storeGames[gameIndex].installPath = candidate.installPath.path
            storeGames[gameIndex].installedPlatform = .windows
            storeGames[gameIndex].storageBytes = application.storageBytes
            recordInstallation(
                for: game,
                location: candidate.installPath,
                platform: .windows,
                environmentID: environmentID,
                executable: candidate.executablePath
            )
        }
        save()
        Task { [weak self, applicationID = application.id] in
            guard let self else { return }
            await refreshAuxiliaryExecutables(for: applicationID)
            save()
        }
    }

    private func normalizedDiscoveryPath(_ url: URL) -> String {
        url.standardizedFileURL.path.lowercased()
    }

    private func preserveCustomInstalledMetadata(
        for provider: GameLibraryProvider,
        excluding importedExternalIDs: Set<String>,
        from existingGames: [String: StoreLibraryGame]
    ) {
        let retainedExternalIDs = Set(applications.compactMap { application -> String? in
            guard application.usesStoreMetadataOnly,
                  application.storeProvider == provider,
                  let externalID = application.storeExternalID,
                  !importedExternalIDs.contains(externalID) else { return nil }
            return externalID
        })
        let alreadyRetainedExternalIDs = Set(storeGames
            .filter { $0.provider == provider }
            .map(\.externalID))
        storeGames.append(contentsOf: retainedExternalIDs
            .subtracting(alreadyRetainedExternalIDs)
            .compactMap { existingGames[$0] })
    }

    private func removeStoreGamesExceptCustomInstalledMetadata(for provider: GameLibraryProvider) {
        // Disconnecting credentials must not erase local installations from
        // the library. Their entitlement is unavailable, but the canonical
        // GameInstallation and linked application remain intact and can still
        // be opened or repaired when the account is connected again.
        for index in storeGames.indices where storeGames[index].provider == provider {
            storeGames[index].entitlementState = .accountDisconnected
        }
    }

    private func preserveLocalInstalledEntitlements(
        for provider: GameLibraryProvider,
        excluding importedExternalIDs: Set<String>,
        from existingGames: [String: StoreLibraryGame]
    ) {
        for existing in existingGames.values
        where existing.provider == provider
            && !importedExternalIDs.contains(existing.externalID)
            && isInstalled(existing) {
            var orphan = existing
            orphan.entitlementState = .accountDisconnected
            storeGames.append(orphan)
        }
    }

    /// Provider imports can discover an installation that did not exist in
    /// Boreal's canonical database yet. Ingest that filesystem fact before
    /// replacing the provider projection; thereafter all launch/UI decisions
    /// read `GameInstallation`, not the provider payload's legacy flags.
    private func adoptProviderInstallations(_ games: [StoreLibraryGame]) {
        for game in games where game.isInstalled {
            guard let path = game.installPath else { continue }
            let location = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            guard FileManager.default.fileExists(atPath: location.path) else { continue }
            recordInstallation(
                for: game,
                location: location,
                platform: game.installedPlatform ?? preferredStoreInstallationPlatform(for: game)
            )
        }
    }

    /// Keeps connected libraries current three times per day while Boreal is running.
    /// The persisted deadline also makes an overdue refresh run after the next launch.
    func runAutomaticLibraryRefreshLoop() async {
        guard !isRunningAutomaticLibraryRefresh else { return }
        isRunningAutomaticLibraryRefresh = true
        defer { isRunningAutomaticLibraryRefresh = false }

        while !Task.isCancelled {
            let now = Date.now
            if Self.automaticLibraryRefreshIsDue(lastRefresh: lastAutomaticLibraryRefreshAt, now: now) {
                lastAutomaticLibraryRefreshAt = now
                save()
                await refreshConnectedLibrariesInBackground()
            }

            let elapsed = Date.now.timeIntervalSince(lastAutomaticLibraryRefreshAt ?? .distantPast)
            let remaining = max(1, Self.automaticLibraryRefreshInterval - elapsed)
            do {
                try await Task.sleep(for: .seconds(remaining))
            } catch {
                return
            }
        }
    }

    nonisolated static func automaticLibraryRefreshIsDue(lastRefresh: Date?, now: Date) -> Bool {
        guard let lastRefresh else { return true }
        return now.timeIntervalSince(lastRefresh) >= automaticLibraryRefreshInterval
    }

    private func refreshConnectedLibrariesInBackground() async {
        var providers: [GameLibraryProvider] = []
        if storeGames.contains(where: { $0.provider == .steam }) {
            providers.append(.steam)
        }

        epicConnectionState = await services.epicLibrary.connectionState()
        if case .connected = epicConnectionState { providers.append(.epic) }

        gogConnectionState = await services.gogLibrary.connectionState()
        if case .connected = gogConnectionState { providers.append(.gog) }

        for provider in providers {
            guard UserDefaults.standard.object(forKey: "automaticLibrarySync." + provider.rawValue) as? Bool != false else { continue }
            guard !Task.isCancelled else { return }
            syncLibrary(provider, isAutomatic: true)
        }
        await waitForLibrarySyncToFinish()
    }

    private func waitForLibrarySyncToFinish() async {
        while !activeLibrarySyncs.isEmpty {
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    func installEpicGame(_ game: StoreLibraryGame) {
        installStoreGame(game)
    }

    func installStoreGame(_ game: StoreLibraryGame, destinationRoot: URL? = nil) {
        guard game.resolvedEntitlementState.isUsable else {
            presentedIssue = BorealIssue(
                title: "Store account is disconnected",
                stage: "The entitlement for \(game.name) is not available.",
                recovery: "Reconnect \(game.provider.rawValue) before installing this game. Existing local files were kept.",
                technicalDetails: "\(game.provider.rawValue):\(game.externalID)"
            )
            return
        }
        let platform = preferredStoreInstallationPlatform(for: game)
        startStoreGameInstallation(
            game,
            destinationRoot: destinationRoot ?? defaultGameInstallationRoot(for: game.provider),
            platform: platform
        )
    }

    /// Epic's catalog can advertise a macOS build, but Boreal's Epic launch
    /// contract is the managed Windows path returned by Legendary. Keep the
    /// catalog badge independent from the platform used for installation and
    /// launch preparation.
    func preferredStoreInstallationPlatform(for game: StoreLibraryGame) -> StoreGameInstallationPlatform {
        if game.provider == .epic { return .windows }
        return game.supportsNativeMacOS == true ? .nativeMacOS : .windows
    }

    func usesManagedRuntime(for game: StoreLibraryGame) -> Bool {
        preferredStoreInstallationPlatform(for: game) == .windows && game.provider != .steam
    }

    func addExistingWindowsApp(at selectedURL: URL, runtimeEngine: RuntimeEngine? = nil) {
        let selected = selectedURL.standardizedFileURL
        guard installationTask == nil else { return }
        guard selected.pathExtension.caseInsensitiveCompare("exe") == .orderedSame,
              FileManager.default.fileExists(atPath: selected.path),
              ExecutableDiscovery.isEligibleExecutablePath(selected.lastPathComponent) else {
            presentedIssue = BorealIssue(
                title: "This game couldn’t be added",
                stage: "Validating the selected Windows executable.",
                recovery: "Choose the game’s main .exe file, not an installer, updater, helper, or uninstaller.",
                technicalDetails: selected.path
            )
            return
        }

        let name = selected.deletingPathExtension().lastPathComponent
        let gogIdentity = GOGInstalledGameDetector.detect(executable: selected)
        let architecture = WindowsExecutableArchitecture.inspect(selected)
        let engine = runtimeEngine
            ?? (UnityIL2CPPRuntimeCompatibility.requiresModernWine(at: selected) ? .wine : nil)
        let environmentArchitecture = architecture == .x86 ? "win32" : "win64"
        SoundService.shared.play(.installationStarted)
        installation = InstallationProgress(state: .installing, stage: .preparingRuntime)
        let task = Task<UUID?, Never> { [weak self] in
            guard let self else { return nil }
            var createdEnvironment: ManagedBorealEnvironment?
            do {
                let metadata = await importedGameMetadata(
                    executable: selected,
                    name: name,
                    gogIdentity: gogIdentity
                )
                let gameProfile = metadata.flatMap {
                    GameGraphicsProfiles.profile(provider: $0.provider, externalID: $0.externalID)
                }
                var automaticProfile = WineCompatibilityProfile.default
                let analysis = ExecutableCompatibilityAnalyzer.analyze(
                    root: selected.deletingLastPathComponent(),
                    applicationName: name,
                    knownPrimary: selected
                )
                guard let primary = analysis.gameExecutable else {
                    throw CompatibilityPreparationError.noGameExecutable(selected.deletingLastPathComponent())
                }
                let directXAPI = CompatibilityPreparationResolver.directXAPI(
                    executable: primary.url,
                    userProfile: automaticProfile,
                    gameProfile: gameProfile
                )
                let runtime = try await services.runtimeManager.prepareReadyRuntime(for: RuntimeSelectionRequest(
                    architectures: analysis.requiredArchitectures.isEmpty ? [architecture] : analysis.requiredArchitectures,
                    requestedBackend: automaticProfile.graphicsBackend,
                    directXAPI: directXAPI,
                    gameProfile: gameProfile,
                    requiredEngine: metadata.flatMap {
                        GameRuntimeProfiles.requiredEngine(provider: $0.provider, externalID: $0.externalID)
                    } ?? engine,
                    runtimeIDOverride: automaticProfile.runtimeIDOverride
                ))
                let resolved = try CompatibilityPreparationResolver.resolve(
                    analysis: analysis,
                    userProfile: automaticProfile,
                    gameProfile: gameProfile,
                    runtime: runtime,
                    environmentName: name
                )
                await updateInstallation(.creatingEnvironment)
                let environmentConfiguration = resolved.environmentSpecification
                let managed = try await services.environmentManager.create(
                    configuration: environmentConfiguration,
                    runtime: runtime
                )
                createdEnvironment = managed
                // Adding an already installed game must only prepare the
                // environment. Its executable is registered below and is
                // launched only through the Library Play action.
                try await services.environmentManager.initialize(managed, runtime: runtime)
                try Task.checkCancellation()
                let communityProfile: CommunityCompatibility? = nil
                let environment = WindowsEnvironment(
                    id: managed.id,
                    name: name,
                    architecture: environmentArchitecture == "win64" ? "64-bit" : "32-bit",
                    runtime: runtimeDescription(for: runtime),
                    graphics: resolved.graphicsStack.backend.displayName,
                    runtimeID: runtime.id,
                    rootPath: managed.rootURL.path,
                    prefixPath: managed.prefixURL.path,
                    logsPath: managed.logsURL.path
                )
                let applicationName = metadata?.name ?? gogIdentity?.name ?? name
                let applicationPublisher = metadata?.developer ?? "Windows application"
                let applicationProvider: GameLibraryProvider? = gogIdentity == nil ? metadata?.provider : .gog
                let applicationExternalID = gogIdentity?.externalID ?? metadata?.externalID
                let applicationMetadataOnly: Bool? = metadata == nil && gogIdentity == nil ? nil : true
                let applicationStorageBytes = GameStorage.allocatedSize(of: selected.deletingLastPathComponent()) ?? 0
                let app = WindowsApplication(
                    name: applicationName,
                    publisher: applicationPublisher,
                    executablePath: primary.url.path,
                    installerPath: "existing-installation",
                    environmentID: managed.id,
                    status: .ready,
                    compatibility: communityProfile?.tier.rating ?? .unknown,
                    graphics: resolved.graphicsStack.backend.displayName,
                    storageBytes: applicationStorageBytes,
                    iconSymbol: symbol(for: name),
                    lastResult: "Existing installation added",
                    storeProvider: applicationProvider,
                    storeExternalID: applicationExternalID,
                    storeMetadataOnly: applicationMetadataOnly,
                    communityCompatibility: communityProfile,
                    compatibilityProfile: automaticProfile
                )
                environments.append(environment)
                applications.append(app)
                if var metadata {
                    metadata.isInstalled = false
                    metadata.installPath = nil
                    metadata.installedPlatform = nil
                    upsertImportedPresentationMetadata(metadata)
                }
                if let gogIdentity, let appIndex = applications.indices.last {
                    adoptGOGInstallationIdentity(gogIdentity, forApplicationAt: appIndex)
                }
                await refreshAuxiliaryExecutables(for: app.id)
                await updateInstallation(.committing)
                save()
                installation.completedStages = [.preparingRuntime, .creatingEnvironment, .committing]
                installation.state = .succeeded(app.id)
                SoundService.shared.play(.installationCompleted)
                installationTask = nil
                await refreshRuntimeStatuses()
                return app.id
            } catch is CancellationError {
                if let createdEnvironment { try? await services.environmentManager.remove(createdEnvironment) }
                installation = InstallationProgress(state: .cancelled)
                installationTask = nil
                return nil
            } catch {
                let diagnostics = await preserveDiagnosticsAndRemoveFailedEnvironment(createdEnvironment)
                installation.state = .failed
                installation.failureMessage = diagnostics?.technicalDetails(for: error) ?? error.localizedDescription
                installation.rollbackCompleted = createdEnvironment != nil
                SoundService.shared.play(.error)
                installationTask = nil
                return nil
            }
        }
        installationTask = task
    }

    func registerExistingGame(_ game: StoreLibraryGame, at selectedURL: URL) {
        let selected = selectedURL.standardizedFileURL
        let key = storeOperationKey(for: game)
        guard storeGameOperations[key] == nil else { return }

        if selected.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
            guard preferredStoreInstallationPlatform(for: game) == .nativeMacOS,
                  FileManager.default.fileExists(atPath: selected.path) else {
                presentedIssue = BorealIssue(
                    title: "This installation couldn’t be added",
                    stage: "Validating the selected native macOS game.",
                    recovery: game.provider == .epic
                        ? "Epic games are prepared through Boreal’s managed Windows environment. Choose the game’s main Windows .exe file."
                        : "Choose the installed game’s .app bundle.",
                    technicalDetails: selected.path
                )
                return
            }
            guard let index = storeGames.firstIndex(where: { $0.id == game.id }) else { return }
            storeGames[index].isInstalled = true
            storeGames[index].installPath = selected.path
            storeGames[index].installedPlatform = .nativeMacOS
            storeGames[index].storageBytes = GameStorage.allocatedSize(of: selected)
            recordInstallation(for: game, location: selected, platform: .nativeMacOS)
            save()
            SoundService.shared.play(.installationCompleted)
            return
        }

        guard selected.pathExtension.caseInsensitiveCompare("exe") == .orderedSame,
              FileManager.default.fileExists(atPath: selected.path),
              ExecutableDiscovery.isEligibleExecutablePath(selected.lastPathComponent) else {
            presentedIssue = BorealIssue(
                title: "This installation couldn’t be added",
                stage: "Validating the selected Windows game executable.",
                recovery: "Choose the game’s main .exe file, not an installer, updater, helper, or uninstaller.",
                technicalDetails: selected.path
            )
            return
        }

        let token = UUID()
        storeOperationTokens[key] = token
        SoundService.shared.play(.installationStarted)
        storeGameOperations[key] = .preparingEnvironment(StoreGameOperationProgress(
            message: "Preparing the existing installation…",
            fractionCompleted: 0
        ))
        let task = Task { [weak self] in
            guard let self else { return }
            var createdEnvironment: ManagedBorealEnvironment?
            do {
                async let communityProfile = services.communityCompatibility.profile(for: game)
                updateEnvironmentPreparation("Preparing a verified Wine runtime…", fraction: 0.15, key: key, token: token)
                let gameProfile = GameGraphicsProfiles.profile(provider: game.provider, externalID: game.externalID)
                var automaticProfile = WineCompatibilityProfile.default
                let analysis = ExecutableCompatibilityAnalyzer.analyze(
                    root: selected.deletingLastPathComponent(),
                    applicationName: game.name,
                    knownPrimary: selected
                )
                guard let primary = analysis.gameExecutable else {
                    throw CompatibilityPreparationError.noGameExecutable(selected.deletingLastPathComponent())
                }
                let directXAPI = CompatibilityPreparationResolver.directXAPI(
                    executable: primary.url,
                    userProfile: automaticProfile,
                    gameProfile: gameProfile
                )
                let runtime = try await services.runtimeManager.prepareReadyRuntime(for: RuntimeSelectionRequest(
                    architectures: analysis.requiredArchitectures.isEmpty
                        ? [WindowsExecutableArchitecture.inspect(selected)]
                        : analysis.requiredArchitectures,
                    requestedBackend: automaticProfile.graphicsBackend,
                    directXAPI: directXAPI,
                    gameProfile: gameProfile,
                    requiredEngine: GameRuntimeProfiles.requiredEngine(for: game) ?? recommendedRuntimeEngine(for: game),
                    runtimeIDOverride: automaticProfile.runtimeIDOverride
                ))
                let resolved = try CompatibilityPreparationResolver.resolve(
                    analysis: analysis,
                    userProfile: automaticProfile,
                    gameProfile: gameProfile,
                    runtime: runtime,
                    environmentName: game.name
                )
                try Task.checkCancellation()
                updateEnvironmentPreparation("Creating an isolated Windows environment…", fraction: 0.4, key: key, token: token)
                let environmentConfiguration = resolved.environmentSpecification
                var managed = try await services.environmentManager.create(
                    configuration: environmentConfiguration,
                    runtime: runtime
                )
                createdEnvironment = managed
                try await services.environmentManager.initialize(managed, runtime: runtime)
                managed.state = .ready
                try Task.checkCancellation()
                guard storeOperationTokens[key] == token else { throw CancellationError() }

                let environment = WindowsEnvironment(
                    id: managed.id,
                    name: game.name,
                    runtime: runtimeDescription(for: runtime),
                    graphics: resolved.graphicsStack.backend.displayName,
                    runtimeID: runtime.id,
                    rootPath: managed.rootURL.path,
                    prefixPath: managed.prefixURL.path,
                    logsPath: managed.logsURL.path
                )
                let loadedCompatibility = await communityProfile
                let compatibility = game.compatibility ?? loadedCompatibility
                let app = WindowsApplication(
                    name: game.name,
                    publisher: game.developer ?? game.provider.rawValue,
                    executablePath: primary.url.path,
                    installerPath: "existing-installation",
                    environmentID: managed.id,
                    compatibility: compatibility?.tier.rating ?? .unknown,
                    graphics: resolved.graphicsStack.backend.displayName,
                    storageBytes: GameStorage.allocatedSize(of: selected.deletingLastPathComponent()) ?? 0,
                    iconSymbol: "gamecontroller.fill",
                    lastResult: "Existing installation added",
                    storeProvider: game.provider,
                    storeExternalID: game.externalID,
                    communityCompatibility: compatibility,
                    compatibilityProfile: automaticProfile
                )
                environments.append(environment)
                applications.append(app)
                await refreshAuxiliaryExecutables(for: app.id)
                if let index = storeGames.firstIndex(where: { $0.id == game.id }) {
                    storeGames[index].isInstalled = true
                    storeGames[index].installPath = selected.deletingLastPathComponent().path
                    storeGames[index].installedPlatform = .windows
                    storeGames[index].storageBytes = app.storageBytes
                    recordInstallation(
                        for: game,
                        location: selected.deletingLastPathComponent(),
                        platform: .windows,
                        environmentID: managed.id,
                        executable: primary.url
                    )
                    if storeGames[index].compatibility == nil { storeGames[index].compatibility = compatibility }
                }
                storeGameOperations[key] = nil
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                save()
                SoundService.shared.play(.installationCompleted)
            } catch is CancellationError {
                if let createdEnvironment { try? await services.environmentManager.remove(createdEnvironment) }
                finishCancelledStoreOperation(key: key, token: token)
            } catch {
                let diagnostics = await preserveDiagnosticsAndRemoveFailedEnvironment(createdEnvironment)
                guard storeOperationTokens[key] == token else { return }
                storeGameOperations[key] = .failed(SecretRedactor.redact(error.localizedDescription))
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                present(
                    error,
                    title: "\(game.name) couldn’t be added",
                    stage: "Preparing the existing Windows installation",
                    diagnostics: diagnostics
                )
            }
        }
        storeOperationTasks[key] = task
    }

    private func startStoreGameInstallation(
        _ game: StoreLibraryGame,
        destinationRoot: URL,
        platform: StoreGameInstallationPlatform
    ) {
        let key = storeOperationKey(for: game)
        guard [.epic, .gog].contains(game.provider), storeGameOperations[key] == nil else { return }
        guard Self.gameInstallationDestinationIsAvailable(destinationRoot) else {
            presentedIssue = BorealIssue(
                title: "The game location is unavailable",
                stage: "Preparing the installation destination.",
                recovery: "Connect the selected disk or choose another game installation location in Settings → Storage.",
                technicalDetails: destinationRoot.path
            )
            return
        }
        let token = UUID()
        let previousRecord = storeDownloadRecords[key]
        var initialProgress = initialDownloadProgress(
            message: "Preparing \(game.provider.rawValue) download…",
            game: game
        )
        if let startedAt = previousRecord?.lastProgress?.startedAt {
            initialProgress.startedAt = startedAt
        }
        storeOperationTokens[key] = token
        SoundService.shared.play(.installationStarted)
        storeGameOperations[key] = .installing(initialProgress)
        let operationID = previousRecord?.operationID ?? UUID()
        storeDownloadRecords[key] = StoreDownloadRecord(
            provider: game.provider,
            externalID: game.externalID,
            destinationRootPath: destinationRoot.path,
            platform: platform,
            status: .downloading,
            lastProgress: initialProgress,
            samples: previousRecord?.samples,
            operationID: operationID,
            kind: .install,
            providerBuildID: game.sizeEstimate?.buildID,
            helperVersionUsed: helperVersion(for: game.provider),
            startedAt: previousRecord?.startedAt ?? .now
        )
        markInstallationInstalling(for: game, destinationRoot: destinationRoot, platform: platform)
        save()
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let update: @Sendable (StoreGameOperationProgress) async -> Void = { [weak self] progress in
                    await self?.updateStoreDownload(progress, key: key, token: token)
                }
                let root = destinationRoot
                let installationURL = try await services.installationService.install(
                    game,
                    destinationRoot: root,
                    platform: platform,
                    providerRegistry: services.storeProviders,
                    progress: update
                )
                try Task.checkCancellation()
                guard storeOperationTokens[key] == token else { return }
                guard let installationURL else {
                    throw GameStoreProviderError.installationMissing(game.provider)
                }
                guard let index = storeGames.firstIndex(where: { $0.id == game.id }) else {
                    throw GameStoreProviderError.installationMissing(game.provider)
                }
                storeGames[index].isInstalled = true
                storeGames[index].installPath = installationURL.path
                storeGames[index].installedPlatform = platform
                storeGames[index].storageBytes = GameStorage.allocatedSize(of: installationURL)
                recordInstallation(for: game, location: installationURL, platform: platform)
                save()
                storeGameOperations[key] = nil
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                storeDownloadRecords[key] = nil
                lastDownloadRecordSave[key] = nil
                save()
                SoundService.shared.play(.downloadCompleted)
                syncLibrary(game.provider)
            } catch is CancellationError {
                markInstallationFailed(for: game)
                finishCancelledStoreOperation(key: key, token: token)
            } catch {
                guard storeOperationTokens[key] == token else { return }
                markInstallationFailed(for: game)
                storeGameOperations[key] = .failed(SecretRedactor.redact(error.localizedDescription))
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                if var record = storeDownloadRecords[key] {
                    record.status = .failed
                    record.lastError = SecretRedactor.redact(error.localizedDescription)
                    record.updatedAt = .now
                    storeDownloadRecords[key] = record
                    save()
                }
                let platformName = platform == .nativeMacOS ? "native macOS" : "Windows"
                present(error, title: "\(game.name) couldn’t be installed", stage: "Downloading the \(platformName) build from \(game.provider.rawValue)")
            }
        }
        storeOperationTasks[key] = task
    }

    func storeGameOperation(for game: StoreLibraryGame) -> StoreGameOperationState? {
        storeGameOperations[storeOperationKey(for: game)]
    }

    func canResumeStoreGameOperation(_ game: StoreLibraryGame) -> Bool {
        storeDownloadRecords[storeOperationKey(for: game)] != nil
            && storeOperationTasks[storeOperationKey(for: game)] == nil
    }

    func storeDownloadRecord(for game: StoreLibraryGame) -> StoreDownloadRecord? {
        storeDownloadRecords[storeOperationKey(for: game)]
    }

    func storeOperation(for game: StoreLibraryGame) -> StoreOperation? {
        storeDownloadRecords[storeOperationKey(for: game)]?.operation
    }

    func resumeStoreGameOperation(_ game: StoreLibraryGame) {
        let key = storeOperationKey(for: game)
        guard let record = storeDownloadRecords[key], storeOperationTasks[key] == nil else { return }
        storeGameOperations[key] = nil
        startStoreGameInstallation(
            game,
            destinationRoot: URL(fileURLWithPath: record.destinationRootPath, isDirectory: true),
            platform: record.platform
        )
    }

    func loadCommunityCompatibility(for gameID: UUID) async {
        guard let game = storeGame(id: gameID), game.compatibility == nil else { return }
        guard game.supportsNativeMacOS != true,
              let profile = await services.communityCompatibility.profile(for: game),
              let index = storeGames.firstIndex(where: { $0.id == gameID }),
              storeGames[index].compatibility == nil else { return }
        storeGames[index].compatibility = profile
        if let appIndex = applications.firstIndex(where: {
            $0.storeProvider == game.provider && $0.storeExternalID == game.externalID && $0.compatibility == .unknown
        }) {
            applications[appIndex].compatibility = profile.tier.rating
            applications[appIndex].communityCompatibility = profile
        }
        save()
    }

    private func enrichCompatibility(in games: [StoreLibraryGame]) async -> [StoreLibraryGame] {
        var result = games
        let candidates = games.indices.filter {
            games[$0].compatibility == nil && games[$0].supportsNativeMacOS != true
        }
        for start in stride(from: 0, to: candidates.count, by: 3) {
            let indices = Array(candidates[start..<min(start + 3, candidates.count)])
            let loaded = await withTaskGroup(of: (Int, CommunityCompatibility?).self) { group in
                for index in indices {
                    let game = games[index]
                    group.addTask { [services] in
                        (index, await services.communityCompatibility.profile(for: game))
                    }
                }
                var values: [(Int, CommunityCompatibility?)] = []
                for await value in group { values.append(value) }
                return values
            }
            for (index, profile) in loaded where profile != nil { result[index].compatibility = profile }
        }
        return result
    }

    var activeStoreGameOperations: [(game: StoreLibraryGame, state: StoreGameOperationState)] {
        storeGames.compactMap { game in
            storeGameOperation(for: game).map { (game, $0) }
        }
    }

    var hasResumableStoreGameOperations: Bool {
        activeStoreGameOperations.contains { $0.state.isResumable || canResumeStoreGameOperation($0.game) }
    }

    var hasPausableStoreGameOperations: Bool {
        activeStoreGameOperations.contains { $0.state.isCancellable }
    }

    func resumeAllStoreGameOperations() {
        for operation in activeStoreGameOperations where operation.state.isResumable || canResumeStoreGameOperation(operation.game) {
            resumeStoreGameOperation(operation.game)
        }
    }

    func pauseAllStoreGameOperations() {
        for operation in activeStoreGameOperations where operation.state.isCancellable {
            cancelStoreGameOperation(operation.game)
        }
    }

    func clearStoreGameOperation(for game: StoreLibraryGame) {
        let key = storeOperationKey(for: game)
        storeGameOperations[key] = nil
        storeOperationTokens[key] = nil
        storeDownloadRecords[key] = nil
        lastDownloadRecordSave[key] = nil
        save()
    }

    func cancelStoreGameOperation(_ game: StoreLibraryGame) {
        let key = storeOperationKey(for: game)
        let progress = storeGameOperations[key]?.progress ?? storeDownloadRecords[key]?.lastProgress
            ?? StoreGameOperationProgress(message: "Download paused", fractionCompleted: nil)
        storeOperationTasks[key]?.cancel()
        storeOperationTasks[key] = nil
        storeOperationTokens[key] = nil
        if var record = storeDownloadRecords[key] {
            record.status = .paused
            record.lastProgress = progress
            record.lastError = nil
            record.updatedAt = .now
            storeDownloadRecords[key] = record
            storeGameOperations[key] = .paused(progress, reason: "Paused. Downloaded files were kept and can be resumed.")
            save()
        } else {
            storeGameOperations[key] = nil
        }
    }

    func prepareEpicGame(_ game: StoreLibraryGame) {
        prepareStoreGame(game)
    }

    func supportsStoreGameUpdate(_ game: StoreLibraryGame) -> Bool {
        services.storeProviders.capabilities(for: game.provider).contains(.update)
    }

    func supportsStoreGameVerification(_ game: StoreLibraryGame) -> Bool {
        services.storeProviders.capabilities(for: game.provider).contains(.verify)
    }

    func updateStoreGame(_ game: StoreLibraryGame) {
        startStoreGameMaintenance(game, action: .update)
    }

    func verifyStoreGame(_ game: StoreLibraryGame) {
        startStoreGameMaintenance(game, action: .verify)
    }

    private enum StoreGameMaintenanceAction: Equatable {
        case update
        case verify

        var capability: GameStoreProviderCapabilities { self == .update ? .update : .verify }
        var initialMessage: String { self == .update ? "Checking for updates…" : "Preparing file verification…" }
        var title: String { self == .update ? "updated" : "verified" }
        var phase: StoreGameOperationPhase { self == .update ? .preparing : .verifying }
    }

    private func startStoreGameMaintenance(_ game: StoreLibraryGame, action: StoreGameMaintenanceAction) {
        let key = storeOperationKey(for: game)
        let capabilities = services.storeProviders.capabilities(for: game.provider)
        guard isInstalled(game),
              game.resolvedEntitlementState.isUsable,
              capabilities.contains(action.capability),
              storeGameOperations[key] == nil else { return }
        let providerGame = canonicalStoreGame(game)
        let token = UUID()
        storeOperationTokens[key] = token
        storeGameOperations[key] = .installing(StoreGameOperationProgress(
            message: action.initialMessage,
            fractionCompleted: nil,
            phase: action.phase
        ))
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let update: @Sendable (StoreGameOperationProgress) async -> Void = { [weak self] progress in
                    await self?.updateMaintenanceProgress(progress, key: key, token: token)
                }
                switch action {
                case .update:
                    try await services.installationService.update(
                        providerGame,
                        providerRegistry: services.storeProviders,
                        progress: update
                    )
                case .verify:
                    try await services.installationService.verify(
                        providerGame,
                        providerRegistry: services.storeProviders,
                        progress: update
                    )
                }
                try Task.checkCancellation()
                guard storeOperationTokens[key] == token else { return }
                if let installationIndex = installations.firstIndex(where: {
                    $0.gameID == game.id || $0.storeReference == game.storeReference
                }) {
                    installations[installationIndex].lastSeenAt = .now
                    if action == .verify { installations[installationIndex].lastVerifiedAt = .now }
                    installations[installationIndex].updatedAt = .now
                }
                storeGameOperations[key] = nil
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                save()
                syncLibrary(game.provider)
            } catch is CancellationError {
                finishCancelledStoreOperation(key: key, token: token)
            } catch {
                guard storeOperationTokens[key] == token else { return }
                storeGameOperations[key] = .failed(SecretRedactor.redact(error.localizedDescription))
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                present(error, title: "\(game.name) couldn’t be \(action.title)", stage: action.initialMessage)
            }
        }
        storeOperationTasks[key] = task
    }

    private func updateMaintenanceProgress(_ progress: StoreGameOperationProgress, key: String, token: UUID) {
        guard storeOperationTokens[key] == token else { return }
        storeGameOperations[key] = .installing(progress)
    }

    func uninstallStoreGame(_ game: StoreLibraryGame) {
        let key = storeOperationKey(for: game)
        guard [.epic, .gog].contains(game.provider),
              hasInstallation(game),
              storeGameOperations[key] == nil else { return }
        let providerGame = canonicalStoreGame(game)
        let token = UUID()
        storeOperationTokens[key] = token
        storeGameOperations[key] = .preparingEnvironment(StoreGameOperationProgress(
            message: "Uninstalling \(game.name)…",
            fractionCompleted: nil
        ))
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                if let app = linkedApplication(for: game) {
                    await removeApplicationAndEnvironment(app.id)
                    guard application(id: app.id) == nil else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                }
                try Task.checkCancellation()
                try await services.installationService.uninstall(
                    providerGame,
                    providerRegistry: services.storeProviders
                )
                guard storeOperationTokens[key] == token else { return }
                if let index = storeGames.firstIndex(where: { $0.id == game.id }) {
                    storeGames[index].isInstalled = false
                    storeGames[index].installPath = nil
                    storeGames[index].installedPlatform = nil
                    storeGames[index].storageBytes = nil
                }
                markInstallationUninstalled(for: game)
                storeGameOperations[key] = nil
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                save()
                syncLibrary(game.provider)
            } catch is CancellationError {
                finishCancelledStoreOperation(key: key, token: token)
            } catch {
                guard storeOperationTokens[key] == token else { return }
                storeGameOperations[key] = .failed(SecretRedactor.redact(error.localizedDescription))
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                present(error, title: "\(game.name) couldn’t be uninstalled", stage: "Removing the installed game and its Boreal environment")
            }
        }
        storeOperationTasks[key] = task
    }

    func prepareStoreGame(_ game: StoreLibraryGame, runtimeEngine: RuntimeEngine? = nil) {
        let key = storeOperationKey(for: game)
        guard [.epic, .gog].contains(game.provider),
              game.resolvedEntitlementState.isUsable,
              usesManagedRuntime(for: game),
              isInstalled(game),
              linkedApplication(for: game) == nil,
              storeGameOperations[key] == nil else { return }
        let providerGame = canonicalStoreGame(game)
        let token = UUID()
        let selectedEngine = runtimeEngine ?? recommendedRuntimeEngine(for: game)
        storeOperationTokens[key] = token
        setPreparationState(for: game, to: .preparing)
        storeGameOperations[key] = .preparingEnvironment(StoreGameOperationProgress(
            message: "Finding a compatible \(selectedEngine.displayName) runtime…",
            fractionCompleted: 0
        ))
        let task = Task { [weak self] in
            guard let self else { return }
            var createdEnvironment: ManagedBorealEnvironment?
            do {
                async let communityProfile = services.communityCompatibility.profile(for: game)
                updateEnvironmentPreparation("Preparing a verified \(selectedEngine.displayName) runtime…", fraction: 0.1, key: key, token: token)
                updateEnvironmentPreparation("Analyzing game executables…", fraction: 0.08, key: key, token: token)
                guard let installationRoot = installedLocation(for: game) else {
                    throw CompatibilityPreparationError.noGameExecutable(installedLocation(for: game) ?? URL(fileURLWithPath: "."))
                }
                let gameProfile = GameGraphicsProfiles.profile(provider: game.provider, externalID: game.externalID)
                var automaticProfile = WineCompatibilityProfile.default
                let analysis = ExecutableCompatibilityAnalyzer.analyze(
                    root: installationRoot,
                    applicationName: game.name
                )
                guard let primary = analysis.gameExecutable else {
                    throw CompatibilityPreparationError.noGameExecutable(installationRoot)
                }
                let directXAPI = CompatibilityPreparationResolver.directXAPI(
                    executable: primary.url,
                    userProfile: automaticProfile,
                    gameProfile: gameProfile
                )
                let request = RuntimeSelectionRequest(
                    architectures: analysis.requiredArchitectures.isEmpty ? [.unknown] : analysis.requiredArchitectures,
                    prefixMode: automaticProfile.prefixMode,
                    requestedBackend: automaticProfile.graphicsBackend,
                    directXAPI: directXAPI,
                    gameProfile: gameProfile,
                    requiredEngine: GameRuntimeProfiles.requiredEngine(provider: game.provider, externalID: game.externalID) ?? selectedEngine,
                    runtimeIDOverride: automaticProfile.runtimeIDOverride
                )
                let runtime = try await services.runtimeManager.prepareReadyRuntime(for: request)
                try Task.checkCancellation()
                updateEnvironmentPreparation("Creating an isolated Windows environment…", fraction: 0.25, key: key, token: token)
                let resolved = try CompatibilityPreparationResolver.resolve(
                    analysis: analysis,
                    userProfile: automaticProfile,
                    gameProfile: gameProfile,
                    runtime: runtime,
                    environmentName: game.name
                )
                let configuration = resolved.environmentSpecification
                var managed = try await services.environmentManager.create(configuration: configuration, runtime: runtime)
                createdEnvironment = managed
                try Task.checkCancellation()
                updateEnvironmentPreparation("Preparing compatibility…", fraction: 0.5, key: key, token: token)
                try await services.environmentManager.initialize(managed, runtime: runtime)
                managed.state = .ready
                try Task.checkCancellation()
                updateEnvironmentPreparation("Validating compatibility…", fraction: 0.75, key: key, token: token)
                let plan = try await services.launchCoordinator.makeStoreLaunchPlan(
                    for: providerGame,
                    runtime: runtime,
                    environment: managed,
                    providerRegistry: services.storeProviders
                )
                let environment = WindowsEnvironment(
                    id: managed.id,
                    name: game.name,
                    runtime: runtimeDescription(for: runtime),
                    graphics: resolved.graphicsStack.backend.displayName,
                    runtimeID: runtime.id,
                    rootPath: managed.rootURL.path,
                    prefixPath: managed.prefixURL.path,
                    logsPath: managed.logsURL.path
                )
                let loadedCommunityProfile = await communityProfile
                let resolvedCompatibility = game.compatibility ?? loadedCommunityProfile
                let app = WindowsApplication(
                    name: game.name,
                    publisher: game.developer ?? game.provider.rawValue,
                    executablePath: plan.executable.path,
                    installerPath: installedLocation(for: game)?.path ?? "",
                    environmentID: managed.id,
                    status: .ready,
                    compatibility: resolvedCompatibility?.tier.rating ?? .unknown,
                    graphics: resolved.graphicsStack.backend.displayName,
                    iconSymbol: "gamecontroller.fill",
                    lastResult: "Compatibility prepared; ready to play through \(game.provider.rawValue)",
                    storeProvider: game.provider,
                    storeExternalID: game.externalID,
                    communityCompatibility: resolvedCompatibility,
                    compatibilityProfile: automaticProfile
                )
                environments.append(environment)
                applications.append(app)
                lastLaunchPlans[app.id] = await makeLaunchPlan(
                    plan,
                    applicationID: app.id,
                    provider: game.provider,
                    externalID: game.externalID,
                    environment: managed,
                    runtime: runtime,
                    profile: automaticProfile
                )
                await refreshAuxiliaryExecutables(for: app.id)
                if let resolvedCompatibility,
                   let gameIndex = storeGames.firstIndex(where: { $0.id == game.id }),
                    storeGames[gameIndex].compatibility == nil {
                    storeGames[gameIndex].compatibility = resolvedCompatibility
                }
                setPreparationState(for: game, to: .ready, runtime: runtime)
                guard storeOperationTokens[key] == token else { return }
                storeGameOperations[key] = nil
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                save()
                SoundService.shared.play(.installationCompleted)
            } catch is CancellationError {
                if let createdEnvironment { try? await services.environmentManager.remove(createdEnvironment) }
                setPreparationState(for: game, to: .notPrepared)
                finishCancelledStoreOperation(key: key, token: token)
            } catch {
                let diagnostics = await preserveDiagnosticsAndRemoveFailedEnvironment(createdEnvironment)
                guard storeOperationTokens[key] == token else { return }
                setPreparationState(for: game, to: .needsRepair)
                storeGameOperations[key] = .failed(SecretRedactor.redact(error.localizedDescription))
                storeOperationTasks[key] = nil
                present(
                    error,
                    title: "\(game.name) couldn’t be prepared",
                    stage: "Creating its isolated Windows environment",
                    diagnostics: diagnostics
                )
            }
        }
        storeOperationTasks[key] = task
    }

    func recreateEnvironment(
        _ applicationID: UUID,
        with engine: RuntimeEngine,
        launchWhenReady: Bool = false,
        rollbackProfile: WineCompatibilityProfile? = nil,
        resolvedProfileOverride: WineCompatibilityProfile? = nil
    ) {
        guard let appIndex = applications.firstIndex(where: { $0.id == applicationID }),
              !applications[appIndex].status.isBusy,
              applications[appIndex].status != .running,
              let provider = applications[appIndex].storeProvider,
              let externalID = applications[appIndex].storeExternalID,
              [.epic, .gog].contains(provider),
              let game = storeGames.first(where: { $0.provider == provider && $0.externalID == externalID }) else { return }

        let providerGame = canonicalStoreGame(game)
        let key = storeOperationKey(for: game)
        guard storeGameOperations[key] == nil else { return }
        let token = UUID()
        let oldEnvironmentID = applications[appIndex].environmentID
        let currentExecutable = URL(fileURLWithPath: applications[appIndex].executablePath)
        let previousStatus = applications[appIndex].status
        let previousWindowsVersion = applications[appIndex].windowsVersion
        let previousGraphics = applications[appIndex].graphics
        storeOperationTokens[key] = token
        applications[appIndex].status = .preparing
        applications[appIndex].lastResult = "Recreating environment with \(engine.displayName)"
        applications[appIndex].lastErrorDetail = nil
        storeGameOperations[key] = .preparingEnvironment(StoreGameOperationProgress(
            message: "Preparing \(engine.displayName)…",
            fractionCompleted: 0
        ))
        save()

        let task = Task { [weak self] in
            guard let self else { return }
            var replacement: ManagedBorealEnvironment?
            do {
                updateEnvironmentPreparation("Backing up save data…", fraction: 0.05, key: key, token: token)
                try await backUpSavesBeforeRemovingPrefix(for: applicationID, trigger: .beforeEnvironmentRebuild)
                updateEnvironmentPreparation("Validating \(engine.displayName)…", fraction: 0.1, key: key, token: token)
                guard let applicationSnapshot = application(id: applicationID) else { throw CancellationError() }
                let compatibilityIntent = resolvedProfileOverride ?? compatibilityProfile(for: applicationSnapshot)
                let gameProfile = GameGraphicsProfiles.profile(provider: provider, externalID: externalID)
                let currentArchitecture = WindowsExecutableArchitecture.inspect(currentExecutable)
                let analysisRoot = installedLocation(for: game) ?? currentExecutable.deletingLastPathComponent()
                let analysis = await Task.detached(priority: .utility) {
                    ExecutableCompatibilityAnalyzer.analyze(
                        root: analysisRoot,
                        applicationName: game.name,
                        knownPrimary: currentExecutable
                    )
                }.value
                guard let primary = analysis.gameExecutable else {
                    throw CompatibilityPreparationError.noGameExecutable(analysisRoot)
                }
                let requestedBackend = GameGraphicsProfiles.requestedBackend(compatibilityIntent.graphicsBackend, for: gameProfile)
                let directXAPI = CompatibilityPreparationResolver.directXAPI(
                    executable: primary.url,
                    userProfile: compatibilityIntent,
                    gameProfile: gameProfile
                )
                let runtime = try await prepareRuntime(
                    supporting: requestedBackend,
                    preferredEngine: engine,
                    executableArchitecture: currentArchitecture,
                    prefixMode: compatibilityIntent.prefixMode,
                    graphicsAPI: directXAPI,
                    runtimeIDOverride: compatibilityIntent.runtimeIDOverride
                )
                try validatePrefixSelection(compatibilityIntent, executableArchitecture: currentArchitecture, runtime: runtime)
                let resolved = try CompatibilityPreparationResolver.resolve(
                    analysis: analysis,
                    userProfile: compatibilityIntent,
                    gameProfile: gameProfile,
                    runtime: runtime,
                    environmentName: game.name
                )
                try Task.checkCancellation()
                updateEnvironmentPreparation("Creating a new isolated prefix…", fraction: 0.3, key: key, token: token)
                var managed = try await services.environmentManager.create(
                    configuration: resolved.environmentSpecification,
                    runtime: runtime
                )
                replacement = managed
                try await services.environmentManager.initialize(managed, runtime: runtime)
                managed.state = .ready
                try Task.checkCancellation()
                updateEnvironmentPreparation("Validating the game launch plan…", fraction: 0.75, key: key, token: token)

                let plan = try await services.launchCoordinator.makeStoreLaunchPlan(
                    for: providerGame,
                    runtime: runtime,
                    environment: managed,
                    providerRegistry: services.storeProviders
                )
                guard FileManager.default.fileExists(atPath: plan.executable.path) else {
                    throw CocoaError(.fileNoSuchFile)
                }
                let launchArchitecture = WindowsExecutableArchitecture.inspect(plan.executable)
                try validatePrefixSelection(compatibilityIntent, executableArchitecture: launchArchitecture, runtime: runtime)
                let validation = try await services.environmentManager.validate(managed)
                guard validation.isReady else { throw EnvironmentManagerError.validationFailed(validation) }
                updateEnvironmentPreparation("Moving save data…", fraction: 0.9, key: key, token: token)
                try await migrateSaves(for: applicationID, from: oldEnvironmentID, to: managed)
                guard storeOperationTokens[key] == token,
                      let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) else {
                    throw CancellationError()
                }

                environments.append(WindowsEnvironment(
                    id: managed.id,
                    name: game.name,
                    windowsVersion: resolved.windowsVersion.displayName,
                    architecture: managed.configuration.architecture == WinePrefixArchitecture.win64.rawValue ? "64-bit" : "32-bit",
                    runtime: runtimeDescription(for: runtime),
                    graphics: resolved.graphicsStack.backend.displayName,
                    runtimeID: runtime.id,
                    rootPath: managed.rootURL.path,
                    prefixPath: managed.prefixURL.path,
                    logsPath: managed.logsURL.path
                ))
                applications[currentIndex].environmentID = managed.id
                applications[currentIndex].executablePath = plan.executable.path
                applications[currentIndex].graphics = resolved.graphicsStack.backend.displayName
                applications[currentIndex].status = .ready
                applications[currentIndex].lastResult = "Environment recreated with \(engine.displayName)"
                applications[currentIndex].lastExitCode = nil
                applications[currentIndex].lastFailureStage = nil
                applications[currentIndex].lastErrorDetail = nil
                storeGameOperations[key] = nil
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                save()
                await refreshCompatibility(for: applicationID)

                if launchWhenReady {
                    await toggleRunningAsync(applicationID)
                }

                do {
                    try await removeReplacedEnvironment(oldEnvironmentID)
                } catch {
                    present(error, title: "The previous environment couldn’t be removed", stage: "Cleaning up after the successful runtime migration")
                }
            } catch is CancellationError {
                if let replacement { try? await services.environmentManager.remove(replacement) }
                if let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) {
                    if let rollbackProfile {
                        applications[currentIndex].compatibilityProfile = rollbackProfile
                        applications[currentIndex].windowsVersion = previousWindowsVersion
                        applications[currentIndex].graphics = previousGraphics
                    }
                    applications[currentIndex].status = previousStatus
                    applications[currentIndex].lastResult = "Environment migration cancelled"
                }
                finishCancelledStoreOperation(key: key, token: token)
            } catch {
                let diagnostics = await preserveDiagnosticsAndRemoveFailedEnvironment(replacement)
                guard storeOperationTokens[key] == token else { return }
                if let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) {
                    if let rollbackProfile {
                        applications[currentIndex].compatibilityProfile = rollbackProfile
                        applications[currentIndex].windowsVersion = previousWindowsVersion
                        applications[currentIndex].graphics = previousGraphics
                    }
                    applications[currentIndex].status = previousStatus
                    applications[currentIndex].lastResult = "Environment migration failed"
                    applications[currentIndex].lastFailureStage = "Recreating environment"
                    applications[currentIndex].lastErrorDetail = SecretRedactor.redact(error.localizedDescription)
                }
                storeGameOperations[key] = .failed(SecretRedactor.redact(error.localizedDescription))
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                save()
                present(
                    error,
                    title: "\(game.name) couldn’t switch runtime",
                    stage: "Creating and validating a new \(engine.displayName) environment",
                    diagnostics: diagnostics
                )
            }
        }
        storeOperationTasks[key] = task
    }

    private func prepareRuntime(
        supporting backend: WineGraphicsBackend,
        preferredEngine: RuntimeEngine,
        executableArchitecture: WindowsExecutableArchitecture? = nil,
        prefixMode: WinePrefixMode? = nil,
        graphicsAPI: GraphicsAPI = .automatic,
        runtimeIDOverride: String? = nil
    ) async throws -> InstalledRuntime {
        let installed = try await services.runtimeManager.installedRuntimes()
        if let runtime = installed.first(where: {
            if let runtimeIDOverride, $0.id != runtimeIDOverride { return false }
            guard $0.resolvedEngine == preferredEngine else { return false }
            let capabilities = $0.features?.resolvedArchitectureCapabilities ?? .unknown
            if prefixMode == nil, executableArchitecture == .x86, !capabilities.canRunX86 { return false }
            if let prefixMode {
                let unsupported: Bool = switch prefixMode {
                case .wow64:
                    !capabilities.usesNewWoW64
                case .legacyWin32:
                    !capabilities.supportsLegacyWin32Prefix
                case .legacyWin64:
                    !capabilities.canRunX86_64 || capabilities.usesNewWoW64
                }
                if unsupported { return false }
            }
            let prefixArchitecture: WinePrefixArchitecture = prefixMode == .legacyWin32 ? .win32 : .win64
            return GraphicsBackendResolver.resolve(
                api: graphicsAPI,
                requestedBackend: backend,
                runtime: $0,
                architecture: prefixArchitecture
            ).isAvailable
        }) {
            return runtime
        }
        guard backend == .automatic || backend == .wineD3D else {
            throw InstallerServiceError.noRuntimeAvailable
        }
        if prefixMode != nil, prefixMode != .wow64 {
            throw InstallerServiceError.noRuntimeAvailable
        }
        if runtimeIDOverride != nil {
            throw RuntimeManagerError.noCompatibleRuntime("The selected runtime is not installed or does not satisfy this game's architecture and graphics requirements.")
        }
        return try await services.runtimeManager.prepareReadyRuntime(
            preferredEngine: preferredEngine,
            executableArchitecture: executableArchitecture
        )
    }

    private func validatePrefixSelection(
        _ profile: WineCompatibilityProfile,
        executableArchitecture: WindowsExecutableArchitecture,
        runtime: InstalledRuntime
    ) throws {
        if executableArchitecture == .x86_64, profile.architecture == .win32 {
            throw RuntimeManagerError.incompatible64BitExecutable
        }
        let capabilities = runtime.features?.resolvedArchitectureCapabilities ?? .unknown
        if executableArchitecture == .x86,
           profile.architecture == .win64,
           !capabilities.usesNewWoW64 {
            throw RuntimeManagerError.incompatible32BitExecutable(runtime: runtime.displayName)
        }
        let mode = WinePrefixMode.resolve(
            requestedMode: profile.prefixMode,
            requestedArchitecture: profile.architecture.rawValue,
            runtimeSupportsWoW64: capabilities.usesNewWoW64
        )
        if executableArchitecture == .x86_64, mode == .legacyWin32 {
            throw RuntimeManagerError.incompatible64BitExecutable
        }
        let supportsMode: Bool = switch mode {
        case .wow64:
            capabilities.usesNewWoW64
        case .legacyWin32:
            capabilities.supportsLegacyWin32Prefix
        case .legacyWin64:
            capabilities.canRunX86_64 && !capabilities.usesNewWoW64
        }
        if !supportsMode {
            throw EnvironmentManagerError.unsupportedPrefixMode(mode: mode, runtime: runtime.displayName)
        }
    }

    private func steamWindowsApplication(
        game: StoreLibraryGame,
        executable: URL,
        environmentID: UUID,
        status: ApplicationStatus,
        graphics: String,
        poolKey: String = "shared"
    ) -> WindowsApplication {
        WindowsApplication(
            name: game.name,
            publisher: game.developer ?? "Steam",
            executablePath: executable.path,
            installerPath: "steam-windows-game",
            environmentID: environmentID,
            status: status,
            compatibility: game.compatibility?.tier.rating ?? .unknown,
            graphics: graphics,
            lastOpened: status == .running ? .now : nil,
            iconSymbol: "gamecontroller.fill",
            lastResult: "Installed by Windows Steam; launched through steam.exe -applaunch",
            storeProvider: .steam,
            storeExternalID: game.externalID,
            communityCompatibility: game.compatibility,
            compatibilityProfile: .default,
            steamPoolKey: poolKey
        )
    }

    func toggleRunning(_ id: UUID) {
        Task { await toggleRunningAsync(id) }
    }

    func removeApplication(_ id: UUID) {
        Task { await removeApplicationAndEnvironment(id) }
    }

    func createEnvironment(named name: String = "New Environment") {
        Task {
            do {
                guard let runtime = try await services.runtimeManager.installedRuntimes().first,
                      try await services.runtimeManager.validate(runtime).isReady else { throw InstallerServiceError.noRuntimeAvailable }
                var managed = try await services.environmentManager.create(configuration: EnvironmentConfiguration(name: name), runtime: runtime)
                managed.purpose = .manual
                try await services.environmentManager.initialize(managed, runtime: runtime)
                environments.append(WindowsEnvironment(id: managed.id, name: name, runtime: runtimeDescription(for: runtime), graphics: runtime.graphicsName, runtimeID: runtime.id, rootPath: managed.rootURL.path, prefixPath: managed.prefixURL.path, logsPath: managed.logsURL.path))
                save()
            } catch { present(error, title: "Environment couldn’t be created", stage: "Preparing the Windows environment") }
        }
    }

    func removeEnvironment(_ id: UUID) {
        Task {
            guard applications(in: id).isEmpty else {
                presentedIssue = BorealIssue(title: "Environment couldn’t be removed", stage: "It still contains applications.", recovery: "Remove those applications first, then try again.", technicalDetails: "Environment ID: \(id.uuidString)")
                return
            }
            guard !environmentHoldsInstalledFiles(id) else {
                presentedIssue = BorealIssue(title: "Environment couldn’t be removed", stage: "A game is installed inside this environment.", recovery: "Remove that game first, then try again.", technicalDetails: "Environment ID: \(id.uuidString)")
                return
            }
            do {
                if let record = environment(id: id), let managed = managedEnvironment(from: record) { try await services.environmentManager.remove(managed) }
                environments.removeAll { $0.id == id }
                save()
            } catch { present(error, title: "Environment couldn’t be removed", stage: "Removing environment data") }
        }
    }

    func formattedBytes(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    private func symbol(for name: String) -> String {
        let value = name.lowercased()
        if value.contains("game") || value.contains("steam") { return "gamecontroller.fill" }
        if value.contains("photo") || value.contains("paint") { return "paintbrush.pointed.fill" }
        if value.contains("note") || value.contains("text") { return "doc.text.fill" }
        return "shippingbox.fill"
    }

    private func load() {
        var layeredState: BorealStorageLoadedState?
        if usesLayeredStorage {
            let result = BorealStorageLoader.loadLayered(from: storageLayout)
            layeredState = result.state
            presentLoadReport(result.report)
            // The old single-file library is not a substitute for newer data.
            if result.report.isFromNewerVersion, result.state == nil { return }
        }
        if let layered = layeredState {
            applications = layered.applications
            environments = layered.environments
            installations = layered.installations
            let persistedGames = layered.storeGames
            storeGames = persistedGames.filter { $0.provider != .gog }
                + GOGReleaseNormalizer.deduplicate(persistedGames.filter { $0.provider == .gog })
            storeDownloadRecords = layered.storeDownloads
            favoriteKeys = layered.favoriteKeys
            hiddenLibraryKeys = layered.hiddenLibraryKeys
            lastAutomaticLibraryRefreshAt = layered.lastAutomaticLibraryRefreshAt
            runtimeDisplayNameOverrides = layered.runtimeDisplayNameOverrides
            recoverInterruptedDownloads()
            storeGames.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            migrateStoreOperationMetadata()
            synchronizeInstallationCompatibilityBridge()
            reconcileInstallationState()
            if !storeDownloadRecords.isEmpty { save() }
            return
        }

        let sourceURL = usesLayeredStorage ? storageLayout.legacyLibraryURL : storageURL
        guard FileManager.default.fileExists(atPath: sourceURL.path) else { return }
        guard let originalData = try? Data(contentsOf: sourceURL),
              let data = Self.removingNonProtonCompatibility(from: originalData),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            var report = BorealStorageLoadReport(unreadableFiles: [sourceURL.lastPathComponent])
            if let copy = DocumentQuarantine.preserve(sourceURL) { report.preservedCopies = [copy] } else { report.mustNotOverwrite = true }
            presentLoadReport(report)
            return
        }
        applications = state.applications
        environments = state.environments
        if usesLayeredStorage {
            BorealStorageLoader.migrateLegacyEnvironments(state.environments, to: storageLayout)
        }
        let persistedGames = (state.storeGames ?? []).map { $0.normalizedActivity() }
        installations = InstallationMigration.fromLegacy(
            applications: applications,
            storeGames: persistedGames,
            layout: storageLayout
        ).map { InstallationStateResolver.resolve($0, layout: storageLayout) }
        storeGames = persistedGames.filter { $0.provider != .gog }
            + GOGReleaseNormalizer.deduplicate(persistedGames.filter { $0.provider == .gog })
        storeDownloadRecords = state.storeDownloads ?? [:]
        favoriteKeys = Set(state.favoriteKeys ?? [])
        hiddenLibraryKeys = Set(state.hiddenLibraryKeys ?? [])
        lastAutomaticLibraryRefreshAt = state.lastAutomaticLibraryRefreshAt
        runtimeDisplayNameOverrides = state.runtimeDisplayNameOverrides ?? [:]
        migrateStoreOperationMetadata()
        recoverInterruptedDownloads()
        storeGames.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        synchronizeInstallationCompatibilityBridge()
        reconcileInstallationState()
        if usesLayeredStorage || !storeDownloadRecords.isEmpty { save() }
    }

    private func presentLoadReport(_ report: BorealStorageLoadReport) {
        guard !report.isComplete else { return }
        libraryLoadedCompletely = false
        if report.mustNotOverwrite { canPersistLibrary = false }
        var details: [String] = []
        if !report.unreadableFiles.isEmpty { details.append("Unreadable: " + report.unreadableFiles.joined(separator: ", ")) }
        if report.droppedRecordCount > 0 { details.append("Skipped records: \(report.droppedRecordCount)") }
        details += report.preservedCopies.map { "Copy: \($0.path)" }
        let recovery = if report.isFromNewerVersion {
            "This library was saved by a newer version of Boreal. Update Boreal to use it. Changes made now won’t be saved."
        } else if report.mustNotOverwrite {
            "Boreal couldn’t set the damaged file aside, so changes made now won’t be saved. Check the free space and permissions of the Boreal folder, then reopen Boreal."
        } else if report.usedPreviousLibrary {
            "Boreal restored the library from its last launch and kept a copy of the damaged file. Installed games were not touched."
        } else {
            "Boreal kept a copy of the original file and loaded everything it could read. Installed games were not touched."
        }
        presentedIssue = BorealIssue(
            title: "Part of your Library couldn’t be read",
            stage: "Reading your library",
            recovery: recovery,
            technicalDetails: details.joined(separator: "\n")
        )
    }

    /// Reconciles only the persisted installation projection. Filesystem
    /// presence changes the installation state to `.missing`; the record and
    /// its provider link are intentionally retained.
    private func reconcileInstallationState() {
        installations = installations.map { installation in
            guard installation.state != .installing else { return installation }
            var value = InstallationStateResolver.resolve(installation, layout: storageLayout)
            let hasPreparedApplication = applications.contains { application in
                guard !application.isSteamRuntimeHost, !application.isInstallerOnly else { return false }
                if application.id == value.gameID { return true }
                return application.storeReference == value.storeReference
            }
            // Older canonical records predate PreparationState. A linked
            // application proves that Boreal already created its environment;
            // preserve that established lifecycle instead of forcing a second
            // preparation after migration.
            if hasPreparedApplication, value.preparationState == .notPrepared {
                value.preparationState = .ready
            }
            return value
        }
        for installation in installations where installation.state.representsAnInstallation {
            guard let index = storeGames.firstIndex(where: { $0.id == installation.gameID }) else { continue }
            storeGames[index].isInstalled = true
            storeGames[index].installPath = StoragePathResolver.resolve(installation.location, layout: storageLayout).path
            storeGames[index].installedPlatform = installation.platform
            storeGames[index].storageBytes = installation.installedSize
        }
        for index in applications.indices {
            let application = applications[index]
            guard !application.isInstallerOnly, !application.isSteamRuntimeHost,
                  [.gog, .epic].contains(application.storeProvider),
                  !FileManager.default.fileExists(atPath: application.executablePath),
                  let installation = installations.first(where: { $0.storeReference == application.storeReference }),
                  installation.state == .installed else { continue }
            let root = InstallationStateResolver.resolvedLocation(for: installation, layout: storageLayout)
            // Preserve the chosen game/launcher/custom executable. Recover
            // only a path already recorded for this installation.
            guard let executable = installation.executables.first(where: {
                application.executablePath.hasSuffix("/" + $0.relativePath)
            }) else { continue }
            let candidate = root.appending(path: executable.relativePath).standardizedFileURL
            guard candidate.path.hasPrefix(root.standardizedFileURL.path + "/"),
                  FileManager.default.fileExists(atPath: candidate.path) else { continue }
            applications[index].executablePath = candidate.path
            applications[index].auxiliaryExecutables = nil
        }
    }

    private func synchronizeInstallationCompatibilityBridge() {
        let migrated = InstallationMigration.fromLegacy(
            applications: applications,
            storeGames: storeGames,
            layout: storageLayout
        )
        var byGameID = Dictionary(installations.map { ($0.gameID, $0) }, uniquingKeysWith: { first, _ in first })
        for legacy in migrated {
            guard let game = storeGames.first(where: { $0.id == legacy.gameID }), game.isInstalled else {
                let hasLinkedApplication = applications.contains { application in
                    guard !application.isSteamRuntimeHost, !application.isInstallerOnly else { return false }
                    return application.id == legacy.gameID
                        || (legacy.storeReference != nil && application.storeReference == legacy.storeReference)
                }
                if byGameID[legacy.gameID] == nil, hasLinkedApplication {
                    byGameID[legacy.gameID] = legacy
                }
                continue
            }
            if var current = byGameID[legacy.gameID], current.state != .uninstalled {
                current.storeReference = legacy.storeReference ?? current.storeReference
                current.displayName = legacy.displayName ?? current.displayName
                // An active provider operation owns its destination and
                // lifecycle state. Do not let the legacy compatibility fields
                // turn `.installing` into `.installed` during an intermediate
                // save.
                if current.state != .installing && current.state != .broken {
                    current = InstallationStateResolver.resolve(current, layout: storageLayout)
                    let currentURL = StoragePathResolver.resolve(current.location, layout: storageLayout)
                    let legacyURL = StoragePathResolver.resolve(legacy.location, layout: storageLayout)
                    // A legacy application may still contain the path from
                    // before a move. Keep a recovered canonical location.
                    if current.state != .volumeUnavailable,
                       !FileManager.default.fileExists(atPath: currentURL.path),
                       FileManager.default.fileExists(atPath: legacyURL.path) {
                        current.location = legacy.location
                        current.platform = legacy.platform
                        current.volumeIdentity = InstallationVolumeIdentity.capture(at: legacyURL, location: legacy.location)
                        current.state = .installed
                    }
                    current.installedSize = legacy.installedSize
                    if current.executables.isEmpty {
                        current.executables = legacy.executables
                    }
                }
                current.updatedAt = .now
                byGameID[legacy.gameID] = current
            } else if byGameID[legacy.gameID] == nil {
                byGameID[legacy.gameID] = legacy
            }
        }
        installations = byGameID.values.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    private func recordInstallation(
        for game: StoreLibraryGame,
        location: URL,
        platform: StoreGameInstallationPlatform,
        environmentID: UUID? = nil,
        executable: URL? = nil
    ) {
        let normalizedLocation = location.standardizedFileURL
        let resolvedLocation = StoragePathResolver.location(for: normalizedLocation, layout: storageLayout)
        var current = installations.first {
            $0.gameID == game.id || $0.storeReference == game.storeReference
        } ?? GameInstallation(
            id: game.id,
            gameID: game.id,
            storeReference: game.storeReference,
            displayName: game.name,
            location: resolvedLocation,
            platform: platform
        )
        current.storeReference = game.storeReference
        current.displayName = game.name
        current.location = resolvedLocation
        current.platform = platform
        current.environmentID = environmentID ?? current.environmentID
        current.installedSize = GameStorage.allocatedSize(of: normalizedLocation) ?? game.displayedStorageBytes
        current.state = .installed
        if platform == .nativeMacOS || game.provider == .steam {
            current.preparationState = .ready
        }
        current.volumeIdentity = InstallationVolumeIdentity.capture(at: normalizedLocation, location: resolvedLocation)
        current.providerBuildID = game.sizeEstimate?.buildID ?? current.providerBuildID
        current.helperVersionUsed = helperVersion(for: game.provider)
        current.installedAt = current.installedAt ?? .now
        current.lastSeenAt = .now
        current.updatedAt = .now
        if let executable {
            let executablePath = executable.standardizedFileURL.path
            let rootPath = normalizedLocation.path.hasSuffix("/") ? normalizedLocation.path : normalizedLocation.path + "/"
            let relativePath = executablePath.hasPrefix(rootPath)
                ? String(executablePath.dropFirst(rootPath.count))
                : executable.lastPathComponent
            let architecture: ExecutableArchitecture? = switch WindowsExecutableArchitecture.inspect(executable) {
            case .x86: .x86
            case .x86_64: .x86_64
            case .unknown: nil
            }
            let value = GameExecutable(relativePath: relativePath, role: .game, architecture: architecture)
            current.executables = current.executables.filter { $0.relativePath != relativePath } + [value]
            current.selectedExecutableID = value.id
        }
        if let index = installations.firstIndex(where: { $0.gameID == current.gameID }) {
            installations[index] = current
        } else {
            installations.append(current)
        }
    }

    private func markInstallationUninstalled(for game: StoreLibraryGame) {
        guard let index = installations.firstIndex(where: {
            $0.gameID == game.id || $0.storeReference == game.storeReference
        }) else { return }
        installations[index].state = .uninstalled
        installations[index].updatedAt = .now
    }

    private func markInstallationInstalling(
        for game: StoreLibraryGame,
        destinationRoot: URL,
        platform: StoreGameInstallationPlatform
    ) {
        var current = installation(for: game) ?? GameInstallation(
            id: game.id,
            gameID: game.id,
            storeReference: game.storeReference,
            displayName: game.name,
            location: StoragePathResolver.location(for: destinationRoot, layout: storageLayout),
            platform: platform,
            state: .installing
        )
        let location = StoragePathResolver.location(for: destinationRoot, layout: storageLayout)
        current.location = location
        current.platform = platform
        current.storeReference = game.storeReference
        current.displayName = game.name
        current.state = .installing
        current.preparationState = platform == .nativeMacOS ? .ready : .notPrepared
        current.volumeIdentity = InstallationVolumeIdentity.capture(at: destinationRoot, location: location)
        current.updatedAt = .now
        if let index = installations.firstIndex(where: { $0.gameID == current.gameID }) {
            installations[index] = current
        } else {
            installations.append(current)
        }
    }

    private func markInstallationFailed(for game: StoreLibraryGame) {
        guard let index = installations.firstIndex(where: {
            $0.gameID == game.id || $0.storeReference == game.storeReference
        }), installations[index].state == .installing else { return }
        installations[index].state = .broken
        installations[index].updatedAt = .now
    }

    private func setPreparationState(
        for game: StoreLibraryGame,
        to state: GamePreparationState,
        runtime: InstalledRuntime? = nil
    ) {
        guard let index = installations.firstIndex(where: {
            $0.gameID == game.id || $0.storeReference == game.storeReference
        }) else { return }
        installations[index].preparationState = state
        if let runtime { installations[index].runtimeUsed = runtime.id }
        installations[index].updatedAt = .now
    }

    private func helperVersion(for provider: GameLibraryProvider) -> String? {
        switch provider {
        case .steam: nil
        case .epic: "Legendary 0.21.1"
        case .gog: "heroic-gogdl 1.3.0"
        }
    }

    private func recoverInterruptedDownloads() {
        for (key, record) in Array(storeDownloadRecords) {
            var recovered = record
            if recovered.status == .downloading { recovered.status = .paused }
            recovered.updatedAt = .now
            storeDownloadRecords[key] = recovered
            let progress = recovered.lastProgress
                ?? StoreGameOperationProgress(message: "Download ready to resume", fractionCompleted: nil)
            storeGameOperations[key] = .paused(
                progress,
                reason: record.status == .downloading
                    ? "Boreal closed during this download. Resume it when you are ready."
                    : (record.lastError ?? "Paused. Downloaded files were kept.")
                )
        }
    }

    /// Assigns stable identities to records written by versions that only had
    /// the provider/externalID resource key. This is deliberately a migration
    /// of persisted download records; the resource key remains the lock, while
    /// the UUID becomes the operation identity exposed to diagnostics/UI.
    private func migrateStoreOperationMetadata() {
        for key in Array(storeDownloadRecords.keys) {
            guard var record = storeDownloadRecords[key] else { continue }
            if record.operationID == nil {
                record.operationID = UUID()
            }
            if record.kind == nil {
                record.kind = .install
            }
            if record.startedAt == nil {
                record.startedAt = record.lastProgress?.startedAt ?? record.updatedAt
            }
            if record.helperVersionUsed == nil {
                record.helperVersionUsed = helperVersion(for: record.provider)
            }
            storeDownloadRecords[key] = record
        }
    }

    private nonisolated static func removingNonProtonCompatibility(from data: Data) -> Data? {
        guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return data }
        if var games = root["storeGames"] as? [[String: Any]] {
            for index in games.indices {
                if let profile = games[index]["compatibility"] as? [String: Any],
                   profile["source"] as? String != CompatibilitySource.protonDB.rawValue {
                    games[index].removeValue(forKey: "compatibility")
                }
            }
            root["storeGames"] = games
        }
        if var apps = root["applications"] as? [[String: Any]] {
            for index in apps.indices {
                if let profile = apps[index]["communityCompatibility"] as? [String: Any],
                   profile["source"] as? String != CompatibilitySource.protonDB.rawValue {
                    apps[index].removeValue(forKey: "communityCompatibility")
                    apps[index]["compatibility"] = CompatibilityRating.unknown.rawValue
                }
            }
            root["applications"] = apps
        }
        return try? JSONSerialization.data(withJSONObject: root)
    }

    func forceQuit(_ id: UUID) {
        Task {
            do {
                guard let app = application(id: id),
                      let environmentRecord = environment(id: app.environmentID),
                      let managed = activeEnvironments[id] ?? managedEnvironment(from: environmentRecord),
                      let runtime = try await runtime(for: environmentRecord) else {
                    throw InstallerServiceError.noRuntimeAvailable
                }
                // Mark the stop as requested before the session can end, so it
                // is not reported as a failed launch or retried with another
                // graphics backend.
                requestedStops.insert(id)
                if app.usesSharedSteamGameSession {
                    guard let session = activeSessions[id]
                        ?? recoveredSessionForSharedSteam(application: app, environment: managed) else {
                        throw ProcessRunnerError.sessionNotFound(id)
                    }
                    try await services.processRunner.forceQuitProcessGroup(
                        session: session,
                        environment: managed,
                        runtime: runtime
                    )
                } else {
                    try await services.processRunner.forceQuitEnvironment(environment: managed, runtime: runtime)
                }
                unexpectedLauncherFailures.remove(id)
                // The session monitor may have finished the session already.
                if requestedStops.contains(id) {
                    markEnvironmentEnded(appID: id, environmentSessionEnded: !app.usesSharedSteamGameSession)
                }
            }
            catch {
                requestedStops.remove(id)
                present(error, title: "The application couldn’t be force quit", stage: "Stopping the Windows environment")
            }
        }
    }

    private func auxiliarySearchRoot(for application: WindowsApplication) -> URL {
        if let provider = application.storeProvider,
           let externalID = application.storeExternalID,
           let game = storeGames.first(where: {
               $0.provider == provider && $0.externalID == externalID
           }),
           let path = installedLocation(for: game)?.path {
            let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return url
            }
        }
        let installerURL = URL(fileURLWithPath: application.installerPath, isDirectory: true).standardizedFileURL
        var installerIsDirectory: ObjCBool = false
        if application.installerPath.hasPrefix("/"),
           FileManager.default.fileExists(atPath: installerURL.path, isDirectory: &installerIsDirectory),
           installerIsDirectory.boolValue {
            return installerURL
        }
        return URL(fileURLWithPath: application.executablePath).deletingLastPathComponent()
    }

    /// For existing GOG installations, hand off to the provider's declared
    /// play task only when it is paired with the selected executable. This
    /// preserves intentional custom choices such as SKSE while allowing
    /// manifest-specific direct game tasks such as Witcher 3's.
    private func gogLauncherHandoffPlan(
        for application: WindowsApplication,
        environment: ManagedBorealEnvironment,
        runtime: InstalledRuntime
    ) async -> WindowsLaunchPlan? {
        guard application.storeProvider == .gog,
              let externalID = application.storeExternalID,
              let storedGame = storeGames.first(where: {
                  $0.provider == .gog && $0.externalID == externalID
              }) else { return nil }

        let game = canonicalStoreGame(storedGame)
        guard let candidate = try? await services.launchCoordinator.makeStoreLaunchPlan(
            for: game,
            runtime: runtime,
            environment: environment,
            providerRegistry: services.storeProviders
        ),
        let expectedGamePath = candidate.processExecutablePath,
        !expectedGamePath.isEmpty else { return nil }

        let normalizedPath: (URL) -> String = { $0.standardizedFileURL.path.lowercased() }
        let selectedExecutable = URL(fileURLWithPath: application.executablePath).standardizedFileURL
        let expectedExecutable = URL(fileURLWithPath: expectedGamePath).standardizedFileURL
        let selectedPath = normalizedPath(selectedExecutable)
        let expectedPath = normalizedPath(expectedExecutable)
        let launcherPath = normalizedPath(candidate.executable)
        let expectedWitcherRoot = expectedExecutable
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let isWitcher3REDprelauncher = externalID == "1207664643"
            && selectedExecutable.lastPathComponent.caseInsensitiveCompare("REDprelauncher.exe") == .orderedSame
            && expectedExecutable.lastPathComponent.caseInsensitiveCompare("witcher3.exe") == .orderedSame
            && normalizedPath(selectedExecutable.deletingLastPathComponent()) == normalizedPath(expectedWitcherRoot)
        guard selectedPath == expectedPath || selectedPath == launcherPath || isWitcher3REDprelauncher else { return nil }
        return candidate
    }

    private func refreshAuxiliaryExecutables(for applicationID: UUID, searchRoot: URL? = nil) async {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }),
              !applications[index].isSteamRuntimeHost,
              !applications[index].isInstallerOnly else { return }
        let primary = URL(fileURLWithPath: applications[index].executablePath)
        let root = searchRoot ?? auxiliarySearchRoot(for: applications[index])
        let actions = await Task.detached {
            ExecutableDiscovery.auxiliaryExecutables(for: primary, searchRoot: root)
        }.value
        guard let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        applications[currentIndex].auxiliaryExecutables = actions
    }

    private func refreshMissingAuxiliaryExecutables() async {
        let applicationIDs = applications.filter {
            $0.auxiliaryExecutables == nil && !$0.isSteamRuntimeHost && !$0.isInstallerOnly
        }.map(\.id)
        guard !applicationIDs.isEmpty else { return }
        for applicationID in applicationIDs {
            await refreshAuxiliaryExecutables(for: applicationID)
        }
        save()
    }

    private func normalizeLauncherRedirectors() async {
        let candidates = applications.compactMap { application -> (UUID, URL, URL)? in
            guard !application.isSteamRuntimeHost,
                  !application.isInstallerOnly,
                  (!application.hasCustomLaunchExecutable
                      || isKnownGTASanAndreasDefinitiveEdition(application)) else { return nil }
            let primary = URL(fileURLWithPath: application.executablePath).standardizedFileURL
            return (application.id, primary, auxiliarySearchRoot(for: application))
        }
        let replacements = await Task.detached(priority: .utility) {
            candidates.compactMap { applicationID, primary, searchRoot -> (UUID, URL)? in
                let preferred = ExecutableDiscovery.preferredLaunchExecutable(
                    for: primary,
                    searchRoot: searchRoot
                )
                return preferred == primary ? nil : (applicationID, preferred)
            }
        }.value
        guard !replacements.isEmpty else { return }

        for (applicationID, executable) in replacements {
            guard let index = applications.firstIndex(where: { $0.id == applicationID }) else { continue }
            applications[index].executablePath = executable.path
            applications[index].usesCustomLaunchExecutable = false
            applications[index].auxiliaryExecutables = nil
            applications[index].lastResult = "Direct game executable selected: \(executable.lastPathComponent)"
        }
        save()
    }

    private func isKnownGTASanAndreasDefinitiveEdition(_ application: WindowsApplication) -> Bool {
        if application.storeProvider == .steam,
           application.storeExternalID == GameLaunchCompatibility.gtaSanAndreasDefinitiveEditionSteamAppID {
            return true
        }
        let normalizedName = application.name.lowercased()
        return normalizedName.contains("grand theft auto")
            && normalizedName.contains("san andreas")
            && normalizedName.contains("definitive")
    }

    private func runAuxiliaryExecutableAsync(_ requestedAction: AuxiliaryExecutable, for applicationID: UUID) async {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        let application = applications[index]
        guard application.status != .running, !application.status.isBusy else { return }
        guard let action = auxiliaryExecutables(for: application).first(where: { $0.id == requestedAction.id }) else {
            presentedIssue = BorealIssue(
                title: "This game action is no longer available",
                stage: "Validating the selected auxiliary executable.",
                recovery: "Reopen the game details so Boreal can scan the installation again.",
                technicalDetails: requestedAction.executablePath
            )
            return
        }
        let executable = URL(fileURLWithPath: action.executablePath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: executable.path) else {
            presentedIssue = BorealIssue(
                title: "\(action.displayName) couldn’t open",
                stage: "Finding the selected executable.",
                recovery: "Verify or reinstall the game files, then try again.",
                technicalDetails: executable.path
            )
            return
        }

        advancedConfigurations[applicationID] = await services.advancedConfigurationStore.configuration(for: applicationID)
        do {
            guard let environmentRecord = environment(id: application.environmentID),
                  var managed = managedEnvironment(from: environmentRecord),
                  let runtime = try await runtime(for: environmentRecord) else {
                throw InstallerServiceError.noRuntimeAvailable
            }
            let launchProfile = GameGraphicsProfiles.effectiveCompatibilityProfile(
                application.resolvedCompatibilityProfile,
                for: application
            )
            let existingComponentReferences = managed.configuration.graphicsComponentReferences
            managed.configuration = EnvironmentConfiguration(
                name: environmentRecord.name,
                profile: launchProfile
            )
            managed.configuration.graphicsComponentReferences = existingComponentReferences
            try GameLaunchCompatibility.prepare(
                application: application,
                environment: managed,
                runtime: runtime
            )
            managed = try await services.environmentManager.configure(managed, runtime: runtime)
            let windowsPlan = WindowsLaunchPlan(
                executable: executable,
                arguments: [],
                environment: [:],
                workingDirectory: executable.deletingLastPathComponent()
            )
            let launchPlan = await makeLaunchPlan(
                windowsPlan,
                applicationID: application.id,
                provider: application.storeProvider,
                externalID: application.storeExternalID,
                environment: managed,
                runtime: runtime,
                profile: launchProfile
            )
            lastLaunchPlans[application.id] = launchPlan
            if let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) {
                applications[currentIndex].graphics = launchPlan.graphicsStack?.backend.displayName ?? launchPlan.graphicsBackend.displayName
            }
            let session = try await services.launchCoordinator.start(
                plan: launchPlan,
                environment: managed,
                runtime: runtime
            ).processSession
            if let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) {
                applications[currentIndex].lastResult = "Opened \(action.displayName)"
                applications[currentIndex].lastErrorDetail = nil
                save()
            }
            Task { [weak self] in
                guard let self else { return }
                do {
                    let result = try await services.processRunner.waitForExit(session)
                    guard let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) else { return }
                    applications[currentIndex].lastResult = result.exitCode == 0
                        ? "\(action.displayName) closed"
                        : "\(action.displayName) exited with code \(result.exitCode)"
                    save()
                } catch {
                    // Losing the bookkeeping receipt does not make the game
                    // installation unavailable, so keep this out of app status.
                }
            }
        } catch {
            present(
                error,
                title: "\(action.displayName) couldn’t open",
                stage: "Starting the tool in \(application.name)’s Windows environment"
            )
        }
    }

    private func dlssUnlockerExecutable(
        for application: WindowsApplication,
        in environment: ManagedBorealEnvironment
    ) -> URL? {
        if application.storeProvider == .steam,
           application.storeExternalID == GameLaunchCompatibility.gtaSanAndreasDefinitiveEditionSteamAppID,
           let gameRoot = SteamWindowsService.installedGameDirectory(
               appID: GameLaunchCompatibility.gtaSanAndreasDefinitiveEditionSteamAppID,
               in: environment
           ) {
            return GameLaunchCompatibility.gtaSanAndreasExecutable(in: gameRoot)
                ?? SteamWindowsService.primaryExecutable(in: gameRoot, applicationName: application.name)
        }
        let executable = URL(fileURLWithPath: application.executablePath).standardizedFileURL
        if let gameExecutable = GameLaunchCompatibility.gtaSanAndreasExecutable(
            in: executable.deletingLastPathComponent()
        ) {
            return gameExecutable
        }
        return FileManager.default.isReadableFile(atPath: executable.path) ? executable : nil
    }

    private func installDLSSUnlockerAsync(_ requestedArchive: URL, for applicationID: UUID) async {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        let application = applications[index]
        guard GameLaunchCompatibility.supportsDLSSUnlocker(for: application),
              application.status != .running,
              !application.status.isBusy,
              runtimeOperationDetail == nil else { return }

        let archive = requestedArchive.standardizedFileURL
        let hasSecurityScope = archive.startAccessingSecurityScopedResource()
        defer { if hasSecurityScope { archive.stopAccessingSecurityScopedResource() } }
        do {
            guard let environmentRecord = environment(id: application.environmentID),
                  let managed = managedEnvironment(from: environmentRecord),
                  let runtime = try await runtime(for: environmentRecord),
                  let gameExecutable = dlssUnlockerExecutable(for: application, in: managed) else {
                throw GameLaunchCompatibilityError.dlssUnlockerTargetUnavailable(
                    URL(fileURLWithPath: application.executablePath)
                )
            }
            let environmentManager = services.environmentManager
            try await GameLaunchCompatibility.installDLSSUnlocker(
                from: archive,
                nextTo: gameExecutable,
                importRegistry: { registryFile in
                    try await environmentManager.importRegistry(
                        registryFile,
                        in: managed,
                        runtime: runtime
                    )
                }
            )
            if let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) {
                applications[currentIndex].lastResult = "GTA SA DLSS Unlocker installed"
                applications[currentIndex].lastErrorDetail = "FSR 2.1 replacement is enabled for the next DX12 launch."
                save()
            }
            SoundService.shared.play(.confirmation)
        } catch {
            present(
                error,
                title: "GTA SA DLSS Unlocker couldn’t be installed",
                stage: "Validating the archive, backing up game DLLs, and importing the Wine signature override"
            )
        }
    }

    private func uninstallDLSSUnlockerAsync(for applicationID: UUID) async {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        let application = applications[index]
        guard GameLaunchCompatibility.supportsDLSSUnlocker(for: application),
              application.status != .running,
              !application.status.isBusy,
              runtimeOperationDetail == nil else { return }

        do {
            guard let environmentRecord = environment(id: application.environmentID),
                  let managed = managedEnvironment(from: environmentRecord),
                  let runtime = try await runtime(for: environmentRecord),
                  let gameExecutable = dlssUnlockerExecutable(for: application, in: managed) else {
                throw GameLaunchCompatibilityError.dlssUnlockerTargetUnavailable(
                    URL(fileURLWithPath: application.executablePath)
                )
            }
            let environmentManager = services.environmentManager
            try await GameLaunchCompatibility.uninstallDLSSUnlocker(
                nextTo: gameExecutable,
                importRegistry: { registryFile in
                    try await environmentManager.importRegistry(
                        registryFile,
                        in: managed,
                        runtime: runtime
                    )
                }
            )
            if let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) {
                applications[currentIndex].lastResult = "GTA SA DLSS Unlocker removed"
                applications[currentIndex].lastErrorDetail = nil
                save()
            }
            SoundService.shared.play(.confirmation)
        } catch {
            present(
                error,
                title: "GTA SA DLSS Unlocker couldn’t be removed",
                stage: "Restoring the original GTA San Andreas DLLs and disabling the Wine signature override"
            )
        }
    }

    private func runWindowsInstallerAsync(
        _ requestedInstaller: URL,
        for applicationID: UUID,
        gogTarget: GOGAdditionalContentInstallTarget? = nil
    ) async {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        let application = applications[index]
        guard !application.isInstallerOnly,
              !application.isSteamRuntimeHost,
              application.status != .running,
              !application.status.isBusy else { return }

        let installer = requestedInstaller.standardizedFileURL
        let supportedExtensions = ["exe", "msi"]
        guard supportedExtensions.contains(installer.pathExtension.lowercased()),
              (try? installer.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            presentedIssue = BorealIssue(
                title: "This Windows installer can’t be opened",
                stage: "Validating the selected patch or DLC installer.",
                recovery: "Choose a Windows installer in .exe or .msi format.",
                technicalDetails: installer.path
            )
            return
        }

        do {
            guard let environmentRecord = environment(id: application.environmentID),
                  var managed = managedEnvironment(from: environmentRecord),
                  let runtime = try await runtime(for: environmentRecord) else {
                throw InstallerServiceError.noRuntimeAvailable
            }
            if let gogTarget,
               (application.storeProvider != .gog
                || application.storeExternalID != gogTarget.appID
                || !isDirectory(gogTarget.installationRoot)) {
                presentedIssue = BorealIssue(
                    title: "\(gogTarget.gameName) installation couldn’t be found",
                    stage: "Preparing the GOG patch or DLC installer.",
                    recovery: "Verify or repair the GOG game installation, then try again.",
                    technicalDetails: "GOG app ID: \(gogTarget.appID)\nExpected path: \(gogTarget.installationRoot.path)"
                )
                return
            }
            let launchProfile = GameGraphicsProfiles.effectiveCompatibilityProfile(
                application.resolvedCompatibilityProfile,
                for: application
            )
            let existingComponentReferences = managed.configuration.graphicsComponentReferences
            managed.configuration = EnvironmentConfiguration(
                name: environmentRecord.name,
                profile: launchProfile
            )
            managed.configuration.graphicsComponentReferences = existingComponentReferences
            managed = try await services.environmentManager.configure(managed, runtime: runtime)
            if let gogTarget {
                try await registerGOGGameLocation(
                    gogTarget,
                    in: managed,
                    runtime: runtime
                )
            }
            let session = try await services.processRunner.run(
                plan: WindowsLaunchPlan(
                    executable: installer,
                    arguments: [],
                    environment: [:],
                    workingDirectory: gogTarget?.installationRoot ?? installer.deletingLastPathComponent()
                ),
                environment: managed,
                runtime: runtime
            )
            if let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) {
                applications[currentIndex].lastResult = "Running \(installer.lastPathComponent)"
                applications[currentIndex].lastErrorDetail = nil
                save()
            }
            Task { [weak self] in
                guard let self else { return }
                do {
                    let result = try await services.processRunner.waitForExit(session)
                    guard let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) else { return }
                    applications[currentIndex].lastResult = result.exitCode == 0
                        ? "\(installer.lastPathComponent) completed"
                        : "\(installer.lastPathComponent) exited with code \(result.exitCode)"
                    save()
                } catch {
                    // The external installer does not own the game lifecycle.
                }
            }
        } catch {
            present(
                error,
                title: "\(installer.lastPathComponent) couldn’t open",
                stage: gogTarget == nil
                    ? "Starting the installer in \(application.name)’s Windows environment"
                    : "Registering the GOG game location and starting the patch or DLC installer"
            )
        }
    }

    private func registerGOGGameLocation(
        _ target: GOGAdditionalContentInstallTarget,
        in environment: ManagedBorealEnvironment,
        runtime: InstalledRuntime
    ) async throws {
        guard !target.appID.isEmpty, target.appID.allSatisfy(\.isNumber) else {
            throw CocoaError(.fileReadInvalidFileName)
        }

        let windowsPath = WineLaunchArguments.windowsPath(
            for: target.installationRoot,
            prefixURL: environment.prefixURL
        )
        guard !windowsPath.contains("\n"),
              !windowsPath.contains("\r"),
              !windowsPath.contains("\0"),
              !target.gameName.contains("\n"),
              !target.gameName.contains("\r"),
              !target.gameName.contains("\0") else {
            throw CocoaError(.fileReadInvalidFileName)
        }

        func registryString(_ value: String) -> String {
            value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
        }

        let appID = target.appID
        let registryKeys = [
            "HKEY_LOCAL_MACHINE\\Software\\GOG.com\\Games\\\(appID)",
            "HKEY_LOCAL_MACHINE\\Software\\Wow6432Node\\GOG.com\\Games\\\(appID)",
        ]
        let values = "\"PATH\"=\"\(registryString(windowsPath))\"\r\n\"GAMENAME\"=\"\(registryString(target.gameName))\""
        let registryText = "Windows Registry Editor Version 5.00\r\n\r\n"
            + registryKeys.map { "[\($0)]\r\n\(values)" }.joined(separator: "\r\n\r\n")
            + "\r\n"
        guard let encodedRegistry = registryText.data(using: .utf16LittleEndian) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        var registryData = Data([0xFF, 0xFE])
        registryData.append(encodedRegistry)

        let registryFile = FileManager.default.temporaryDirectory
            .appending(path: "boreal-gog-install-location-\(UUID().uuidString).reg")
        defer { try? FileManager.default.removeItem(at: registryFile) }
        try registryData.write(to: registryFile, options: .atomic)
        try await services.environmentManager.importRegistry(
            registryFile,
            in: environment,
            runtime: runtime
        )
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDirectory = ObjCBool(false)
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    private func toggleRunningAsync(_ id: UUID) async {
        guard let application = application(id: id) else { return }
        let usesSelectedExistingExecutable = application.installerPath == "existing-installation"
            || application.hasCustomLaunchExecutable
        if usesSteamOnM1Wine, application.storeProvider == .steam,
           !usesSelectedExistingExecutable,
           !application.usesStoreMetadataOnly, !application.isSteamRuntimeHost,
           application.status != .running, !application.status.isBusy,
           let appID = application.storeExternalID,
           let url = URL(string: "steam://rungameid/\(appID)") {
            openSteam(url, launchArguments: application.resolvedCompatibilityProfile.parsedLaunchArguments)
            return
        }
        if application.status == .running || application.status.isBusy {
            await toggleRunningWithGraphicsReservation(id)
            return
        }
        guard let record = environment(id: application.environmentID),
              let managed = managedEnvironment(from: record) else {
            await toggleRunningWithGraphicsReservation(id)
            return
        }
        let owner = UUID()
        do {
            try await PrefixUsageCoordinator.shared.reserveGraphicsPreparation(for: managed.prefixURL, owner: owner)
        } catch {
            presentedIssue = BorealIssue(
                title: String(localized: "Graphics environment is in use"),
                stage: String(localized: "Another game or operation is using this Windows environment."),
                recovery: String(localized: "Close the other game before changing this environment's graphics configuration."),
                technicalDetails: error.localizedDescription
            )
            return
        }
        await GraphicsPreparationContext.$owner.withValue(owner) {
            await toggleRunningWithGraphicsReservation(id)
        }
        await PrefixUsageCoordinator.shared.releaseGraphicsPreparation(for: managed.prefixURL, owner: owner)
    }

    private func toggleRunningWithGraphicsReservation(_ id: UUID) async {
        guard let initialApplication = application(id: id) else { return }
        // Other work changes `applications` while this method waits, so an index
        // taken here could soon point at a different game.
        var target: WindowsApplication {
            get { application(id: id) ?? initialApplication }
            set {
                guard let index = applications.firstIndex(where: { $0.id == id }) else { return }
                applications[index] = newValue
            }
        }
        if target.status == .running {
            requestedStops.insert(id)
            await FrameGenerationCoordinator.shared.stop(applicationID: id)
            var stopError: Error?
            if target.usesSharedSteamGameSession {
                if let environment = activeEnvironments[id],
                   let runtime = activeRuntimes[id],
                   let session = activeSessions[id]
                    ?? recoveredSessionForSharedSteam(application: target, environment: environment) {
                    do {
                        try await services.processRunner.stopProcessGroup(
                            session: session,
                            environment: environment,
                            runtime: runtime
                        )
                    } catch {
                        stopError = error
                    }
                } else {
                    stopError = ProcessRunnerError.sessionNotFound(id)
                }
                // Steam's client and wineserver belong to the shared host,
                // not to this game's session.
                if stopError == nil {
                    // The monitor may have noticed the exit first and cleaned up.
                    guard requestedStops.contains(id) else { return }
                    markEnvironmentEnded(appID: id, environmentSessionEnded: false)
                    return
                }
            } else {
                do {
                    if let session = activeSessions[id] {
                        try await services.processRunner.stopApplication(session)
                    }
                }
                catch {
                    stopError = error
                }
                // Stopping the Wine launcher does not necessarily stop child
                // processes or the environment's wineserver. Close both layers so
                // the environment monitor can reach the terminal Ready state.
                if let environment = activeEnvironments[id], let runtime = activeRuntimes[id] {
                    do {
                        try await services.processRunner.terminateEnvironmentSession(environment: environment, runtime: runtime)
                        // The environment is the authoritative lifecycle owner;
                        // a stale launcher session error is no longer actionable
                        // once the Wine session was closed successfully.
                        stopError = nil
                    }
                    catch {
                        stopError = stopError ?? error
                    }
                }
            }
            if activeSessions[id] == nil && activeEnvironments[id] == nil {
                guard requestedStops.contains(id) else { return }
                markEnvironmentEnded(appID: id, environmentSessionEnded: !target.usesSharedSteamGameSession)
            } else if let stopError {
                requestedStops.remove(id)
                present(stopError, title: "\(target.name) couldn’t stop", stage: "Requesting a normal application exit")
            }
            return
        }
        guard !target.status.isBusy else { return }
        if let provider = target.storeProvider,
           let externalID = target.storeExternalID,
           let game = storeGames.first(where: { $0.provider == provider && $0.externalID == externalID }) {
            let currentInstallation = installation(for: game)
            guard let installation = currentInstallation, installation.state.isLaunchable else {
                let detail = currentInstallation?.state == .volumeUnavailable
                    ? "Connect the volume containing this installation, then try again."
                    : "Boreal could not confirm the installed game files. Reconnect the volume or repair the installation first."
                presentedIssue = BorealIssue(
                    title: "\(game.name) is not ready to play",
                    stage: "Checking the canonical game installation.",
                    recovery: detail,
                    technicalDetails: "\(game.provider.rawValue):\(game.externalID)"
                )
                target.status = .needsAttention
                save()
                return
            }
            guard !installation.preparationState.blocksLaunch else {
                presentedIssue = BorealIssue(
                    title: "\(game.name) needs preparation",
                    stage: "Checking the game’s compatibility environment.",
                    recovery: installation.preparationState == .incompatible
                        ? "Choose a compatible runtime or repair the environment before launching."
                        : "Prepare the game environment before launching it.",
                    technicalDetails: "Preparation state: \(installation.preparationState.rawValue)"
                )
                return
            }
        }
        advancedConfigurations[id] = await services.advancedConfigurationStore.configuration(for: id)
        if !target.usesSharedSteamEnvironment,
           let environmentRecord = environment(id: target.environmentID),
           let installed = try? await services.runtimeManager.installedRuntimes(),
           let currentRuntime = installed.first(where: { $0.id == environmentRecord.runtimeID }),
           (CounterStrike16Compatibility.needsLegacyHost(
               executable: URL(fileURLWithPath: target.executablePath),
               arguments: target.resolvedCompatibilityProfile.parsedLaunchArguments,
               runtime: currentRuntime
           ) || (CounterStrike16Compatibility.needsAudioRuntime(
               executable: URL(fileURLWithPath: target.executablePath),
               arguments: target.resolvedCompatibilityProfile.parsedLaunchArguments,
               runtime: currentRuntime
           ) && CounterStrike16Compatibility.audioRuntime(in: installed) != nil)) {
            let audioRuntime = CounterStrike16Compatibility.audioRuntime(in: installed)
            guard let compatibleRuntime = audioRuntime ?? CounterStrike16Compatibility.legacyRuntime(in: installed) else {
                presentedIssue = BorealIssue(
                    title: "Counter-Strike 1.6 needs a compatible Wine host",
                    stage: "Loading the GoldSrc engine",
                    recovery: "This patched hw.dll fails with Wine 11.16 and 11.17. Choose Sikarugir 10.0 revision 8 for audio, or GPTK 1.1 for silent playback.",
                    technicalDetails: currentRuntime.runtimeDescription
                )
                return
            }
            let previousProfile = target.compatibilityProfile
            var profile = target.resolvedCompatibilityProfile
            profile.runtimeIDOverride = compatibleRuntime.id
            profile.architecture = .win32
            profile.prefixMode = .wow64
            profile.graphicsBackend = .wineD3D
            profile.graphicsAPI = .automatic
            profile.graphicsFallback = .none
            profile.overlayCompatibleFullscreen = false
            target.compatibilityProfile = profile
            target.lastResult = audioRuntime == nil
                ? "Preparing Counter-Strike 1.6 compatibility (sound temporarily disabled)"
                : "Preparing Counter-Strike 1.6 compatibility with audio"
            target.lastErrorDetail = nil
            save()
            recreateStandaloneEnvironment(
                id,
                profile: profile,
                previousProfile: previousProfile,
                engine: compatibleRuntime.resolvedEngine,
                launchWhenReady: true
            )
            return
        }
        let effectiveApplicationProfile = GameGraphicsProfiles.effectiveCompatibilityProfile(
            target.resolvedCompatibilityProfile,
            for: target
        )
        if let requiredEngine = GameRuntimeProfiles.requiredEngine(for: target),
           let environmentRecord = environment(id: target.environmentID),
           let runtime = try? await services.runtimeManager.installedRuntimes().first(where: { $0.id == environmentRecord.runtimeID }),
           runtime.resolvedEngine != requiredEngine
                || (effectiveApplicationProfile.prefixMode == .wow64 && runtime.features?.supportsWoW64 != true) {
            target.graphics = requiredEngine.graphicsName
            target.lastResult = "Preparing the compatible \(requiredEngine.displayName) runtime"
            save()
            recreateEnvironment(
                id,
                with: requiredEngine,
                launchWhenReady: true,
                resolvedProfileOverride: effectiveApplicationProfile
            )
            return
        }
        if let environmentRecord = environment(id: target.environmentID),
           let runtime = try? await services.runtimeManager.installedRuntimes().first(where: { $0.id == environmentRecord.runtimeID }),
           GameGraphicsProfiles.requiresRuntimeMigration(
               for: target,
               profile: effectiveApplicationProfile,
               runtime: runtime
           ) {
            var compatibleProfile = effectiveApplicationProfile
            compatibleProfile.runtimeIDOverride = nil
            target.graphics = compatibleProfile.graphicsBackend.displayName
            target.lastResult = "Preparing the D3D9-compatible graphics runtime"
            target.lastErrorDetail = nil
            save()
            recreateEnvironment(
                id,
                with: compatibleProfile.graphicsBackend.requiredEngine ?? .wine,
                launchWhenReady: true,
                resolvedProfileOverride: compatibleProfile
            )
            return
        }
        var usesExistingExecutable = target.installerPath == "existing-installation"
            || target.usesStoreMetadataOnly
            || target.hasCustomLaunchExecutable
        let refreshesExecutableAtLaunch = !usesExistingExecutable && [.epic, .gog].contains(target.storeProvider) && target.storeExternalID != nil
        guard refreshesExecutableAtLaunch || FileManager.default.fileExists(atPath: target.executablePath) else {
            let itemType = target.isInstallerOnly ? "installer" : "application executable"
            target.status = .unavailable
            target.lastResult = "Executable unavailable"
            target.lastFailureStage = "Checking application files"
            target.lastErrorDetail = "The configured \(itemType) no longer exists at \(target.executablePath)."
            save()
            presentedIssue = BorealIssue(
                title: "\(target.name) is unavailable",
                stage: "Boreal couldn’t find the configured \(itemType).",
                recovery: target.isInstallerOnly
                    ? "Choose the installer again if you want to create a new installer environment."
                    : "Reinstall the application to create a complete environment.",
                technicalDetails: target.executablePath
            )
            return
        }
        target.status = .preparing
        executionStates[id] = .preparing
        target.lastErrorDetail = nil
        target.lastFailureStage = nil
        do {
            guard let environmentRecord = environment(id: target.environmentID),
                  var managed = managedEnvironment(from: environmentRecord),
                  let runtime = try await services.runtimeManager.installedRuntimes().first(where: { $0.id == environmentRecord.runtimeID }) else {
                throw InstallerServiceError.noRuntimeAvailable
            }
            let persistedCompatibilityIntent = target.compatibilityProfile
            var profile = compatibilityProfile(for: target)
            if target.compatibilityProfile == nil {
                // The persisted environment is the resolved automatic choice.
                // Reuse it for this launch instead of re-running an older
                // default profile and accidentally discarding the prepared
                // backend/prefix decision.
                profile.windowsVersion = WineWindowsVersion(rawValue: managed.configuration.windowsVersion) ?? profile.windowsVersion
                profile.graphicsBackend = .automatic
                profile.graphicsAPI = managed.configuration.graphicsAPI == .automatic ? nil : managed.configuration.graphicsAPI
                profile.graphicsFallback = managed.configuration.graphicsFallback
                profile.prefixMode = managed.configuration.prefixMode
            }
            // A built-in profile may intentionally replace a renderer that was
            // persisted by an older Boreal version. Apply it again after the
            // environment merge above, otherwise a stale DXVK/dgVoodoo2
            // selection can win on the first launch after a compatibility fix.
            profile = GameGraphicsProfiles.effectiveCompatibilityProfile(
                profile,
                for: target
            )
            let configuredExecutable = URL(fileURLWithPath: target.executablePath)
            let shouldPreferDirectExecutable = !target.hasCustomLaunchExecutable
                || isKnownGTASanAndreasDefinitiveEdition(target)
            let executable = shouldPreferDirectExecutable
                ? ExecutableDiscovery.preferredLaunchExecutable(
                    for: configuredExecutable,
                    searchRoot: auxiliarySearchRoot(for: target)
                )
                : configuredExecutable
            if executable != configuredExecutable {
                target.executablePath = executable.path
                target.usesCustomLaunchExecutable = false
                target.auxiliaryExecutables = nil
                target.lastResult = "Using direct game executable \(executable.lastPathComponent)"
                save()
            }
            let applicationRoot = auxiliarySearchRoot(for: target)
            let applicationName = target.name
            let launchArguments = profile.parsedLaunchArguments
            let automaticallyRequiredDependencies = await Task.detached(priority: .utility) {
                let discovered = ExecutableCompatibilityAnalyzer.analyze(
                    root: applicationRoot,
                    applicationName: applicationName,
                    knownPrimary: executable
                )
                let analysis = CounterStrike16Compatibility.launchAnalysis(discovered, arguments: launchArguments)
                return AutomaticRuntimeDependencyDetection.requiredDependencies(in: analysis)
            }.value
            let isUnityIL2CPP = UnityIL2CPPRuntimeCompatibility.requiresModernWine(at: executable)
            if runtime.resolvedEngine == .gamePortingToolkit, isUnityIL2CPP {
                profile.graphicsBackend = .automatic
                if let recommendedGraphicsAPI = UnityIL2CPPRuntimeCompatibility.recommendedGraphicsAPI(for: executable) {
                    profile.graphicsAPI = recommendedGraphicsAPI
                }
                target.lastResult = "Rebuilding the Unity IL2CPP environment with Wine"
                target.lastErrorDetail = nil
                save()
                recreateStandaloneEnvironment(
                    target.id,
                    profile: profile,
                    previousProfile: persistedCompatibilityIntent,
                    engine: .wine,
                    launchWhenReady: true
                )
                return
            }
            if isUnityIL2CPP,
               let recommendedGraphicsAPI = UnityIL2CPPRuntimeCompatibility.recommendedGraphicsAPI(for: executable),
               profile.graphicsBackend != .automatic || profile.graphicsAPI != recommendedGraphicsAPI {
                profile.graphicsBackend = .automatic
                profile.graphicsAPI = recommendedGraphicsAPI
                target.lastResult = "Using DirectX 11 with the compatible Wine graphics backend"
                target.lastErrorDetail = nil
                save()
            }
            if Heroes3DirectDrawCompatibility.usesWineBuiltinDirectDraw(for: executable) {
                // Heroes 3 Complete ships DDrawCompat as xdd.dll. It crashes
                // under this Wine WoW64 runtime, while Wine's builtin
                // DirectDraw path is stable for the game's PE32 executable.
                profile.graphicsBackend = .wineD3D
                profile.graphicsAPI = .automatic
            }
            let graphicsProfile = GameGraphicsProfiles.profile(for: target)
            let selectedGraphicsAPI = CompatibilityPreparationResolver.directXAPI(
                executable: URL(fileURLWithPath: target.executablePath),
                userProfile: profile,
                gameProfile: graphicsProfile
            )
            let prefixArchitecture = managed.configuration.resolvedPrefixArchitecture(
                runtimeSupportsWoW64: runtime.features?.supportsWoW64 == true
            )
            let digest = await Task.detached(priority: .utility) {
                GraphicsResolutionReport.executableDigest(executable)
            }.value
            // Use persisted user intent for the report. Automatic game preferences
            // influence ranking, but must not become a silent manual selection.
            var graphicsIntent = profile
            graphicsIntent.graphicsBackend = persistedCompatibilityIntent?.graphicsBackend ?? .automatic
            if graphicsProfile?.enforcedBackend == nil,
               persistedCompatibilityIntent?.graphicsBackend == .automatic || persistedCompatibilityIntent == nil {
                graphicsIntent.graphicsFallback = .none
            }
            let report = GraphicsResolutionReport.make(
                executable: executable, profile: graphicsIntent, gameProfile: graphicsProfile,
                runtime: runtime, architecture: prefixArchitecture,
                componentReferences: managed.configuration.graphicsComponentReferences,
                learnedResults: target.graphicsCompatibilityResults ?? [],
                attemptedBackends: graphicsAttempts[id] ?? [], executableSHA256: digest
            )
            target.lastGraphicsResolution = report
            guard report.selected.isAvailable else {
                throw GraphicsBackendManagerError.backendUnavailable(graphicsIntent.graphicsBackend, report.effectiveAPI)
            }
            profile.graphicsBackend = report.selected.stack.backend
            profile.graphicsFallback = graphicsIntent.graphicsFallback
            profile.graphicsAPI = report.effectiveAPI
            let graphicsLaunchOption = graphicsProfile?.selectableLaunchOptions.first {
                $0.api == selectedGraphicsAPI
            }
            let environmentProfile = target.usesSharedSteamGameSession
                ? sharedSteamEnvironmentProfile(from: profile, environment: managed, runtime: runtime)
                : profile
            let existingComponentReferences = managed.configuration.graphicsComponentReferences
            let existingDependencies = managed.configuration.requiredDependencies
            managed.configuration = EnvironmentConfiguration(name: environmentRecord.name, profile: environmentProfile)
            managed.configuration.graphicsComponentReferences = existingComponentReferences
            managed.configuration.requiredDependencies.formUnion(existingDependencies)
            managed.configuration.requiredDependencies.formUnion(automaticallyRequiredDependencies)
            try GameLaunchCompatibility.prepare(
                application: target,
                environment: managed,
                runtime: runtime
            )
            managed = try await services.environmentManager.configure(managed, runtime: runtime)
            var providerLaunchPlanOverride: WindowsLaunchPlan?
            if usesExistingExecutable,
               target.storeProvider == .gog {
                providerLaunchPlanOverride = await gogLauncherHandoffPlan(
                    for: target,
                    environment: managed,
                    runtime: runtime
                )
                if providerLaunchPlanOverride != nil {
                    usesExistingExecutable = false
                    target.usesCustomLaunchExecutable = false
                    target.lastResult = "Using the GOG play task and tracking the game process"
                    save()
                }
            }
            guard application(id: id) != nil else { throw CancellationError() }
            target.status = .starting
            save()
            if target.storeProvider == .gog,
               let appID = target.storeExternalID,
               let storedGame = storeGames.first(where: { $0.provider == .gog && $0.externalID == appID }) {
                try await syncCloudSavesBeforeLaunch(for: canonicalStoreGame(storedGame))
            }
            let session: WindowsProcessSession
            if !usesExistingExecutable,
               let provider = target.storeProvider,
               [.steam, .epic, .gog].contains(provider),
               let appID = target.storeExternalID {
                let plan: WindowsLaunchPlan
                var gameDirectory: URL?
                switch provider {
                case .steam:
                    let executable = URL(fileURLWithPath: target.executablePath)
                    guard let installedDirectory = SteamWindowsService.installedGameDirectory(appID: appID, in: managed) else {
                        throw SteamWindowsError.gameNotInstalled(appID)
                    }
                    gameDirectory = installedDirectory
                    var bootstrapPlan = SteamWindowsService.bootstrapPlan(steamExecutable: executable)
                    bootstrapPlan.overlayCompatibleFullscreen = profile.overlayCompatibleFullscreen
                    bootstrapPlan.overlayDisplayID = profile.overlayDisplayID
                    let bootstrap = try await services.launchCoordinator.start(
                        plan: await makeLaunchPlan(
                            bootstrapPlan,
                            applicationID: target.id,
                            provider: provider,
                            externalID: appID,
                            environment: managed,
                            runtime: runtime,
                            profile: profile
                        ),
                        environment: managed,
                        runtime: runtime
                    ).processSession
                    Task { _ = try? await services.processRunner.waitForExit(bootstrap) }
                    try await Task.sleep(for: .milliseconds(400))
                    let gameExecutable = SteamWindowsService.primaryExecutable(
                        in: installedDirectory,
                        applicationName: target.name
                    )
                    let skyrimExecutable = installedDirectory.appending(path: "SkyrimSE.exe")
                    let sessionScope: SessionScope = target.usesSharedSteamGameSession
                        ? .processGroup
                        : .exclusiveEnvironment
                    if appID == "489830",
                       FileManager.default.isReadableFile(atPath: skyrimExecutable.path),
                       let loader = SkyrimScriptExtenderArchive.matchingLoader(
                           in: installedDirectory,
                           gameVersion: FomodInstaller.gameVersion(executableAt: skyrimExecutable)
                       ) {
                        plan = WindowsLaunchPlan(
                            executable: loader,
                            arguments: [],
                            environment: [:],
                            workingDirectory: installedDirectory,
                            sessionScope: sessionScope,
                            processExecutableName: skyrimExecutable.lastPathComponent,
                            processExecutablePath: skyrimExecutable.path
                        )
                    } else {
                        plan = SteamWindowsService.playPlan(
                            appID: appID,
                            steamExecutable: executable,
                            gameExecutableName: gameExecutable?.lastPathComponent,
                            gameExecutablePath: gameExecutable?.path,
                            sessionScope: sessionScope
                        )
                    }
                case .epic, .gog:
                    guard let storedGame = storeGames.first(where: { $0.provider == provider && $0.externalID == appID }) else {
                        throw GameStoreProviderError.installationMissing(provider)
                    }
                    let game = canonicalStoreGame(storedGame)
                    if let installPath = installedLocation(for: storedGame) {
                        gameDirectory = installPath
                    }
                    if let providerLaunchPlanOverride {
                        plan = providerLaunchPlanOverride
                    } else {
                        plan = try await services.launchCoordinator.makeStoreLaunchPlan(
                            for: game,
                            runtime: runtime,
                            environment: managed,
                            providerRegistry: services.storeProviders
                        )
                    }
                }
                if provider != .steam || plan.executable.lastPathComponent.caseInsensitiveCompare("steam.exe") == .orderedSame {
                    target.executablePath = plan.executable.path
                }
                var configuredPlan = try GameGraphicsProfiles.applying(
                    graphicsLaunchOption,
                    to: plan,
                    gameDirectory: gameDirectory
                )
                configuredPlan.arguments.append(contentsOf: profile.parsedLaunchArguments)
                configuredPlan.arguments.append(contentsOf: modLoaderLaunchArguments(for: target, gameRoot: gameDirectory))
                configuredPlan.overlayCompatibleFullscreen = profile.overlayCompatibleFullscreen
                configuredPlan.overlayDisplayID = profile.overlayDisplayID
                configuredPlan = GameGraphicsProfiles.applying(
                    graphicsProfile,
                    backend: environmentProfile.graphicsBackend,
                    to: configuredPlan
                )
                configuredPlan = GameGraphicsProfiles.applying(
                    wineD3DRenderer: profile.wineD3DRenderer,
                    backend: environmentProfile.graphicsBackend,
                    to: configuredPlan
                )
                if provider != .steam {
                    let graphicsPlan = try graphicsCompatibilityManager.apply(
                        configuration: profile,
                        application: target,
                        executable: configuredPlan.executable,
                        environment: managed,
                        runtime: runtime
                    )
                    configuredPlan = graphicsCompatibilityManager.applying(graphicsPlan, to: configuredPlan)
                }
                configuredPlan = GameLaunchCompatibility.applying(
                    to: configuredPlan,
                    application: target,
                    gameDirectory: gameDirectory
                )
                let launchPlan = await makeLaunchPlan(
                    configuredPlan,
                    applicationID: target.id,
                    provider: provider,
                    externalID: appID,
                    environment: managed,
                    runtime: runtime,
                    profile: environmentProfile,
                    directXAPIOverride: target.usesSharedSteamGameSession ? selectedGraphicsAPI : nil,
                    gameRoot: gameDirectory
                )
                lastLaunchPlans[target.id] = launchPlan
                target.graphics = launchPlan.graphicsStack?.backend.displayName ?? launchPlan.graphicsBackend.displayName
                if provider == .gog,
                   appID == "1949616134",
                   environmentProfile.graphicsBackend == .wineD3D,
                   profile.wineD3DRenderer != .vulkan {
                    try DragonAgeOriginsAdapter.applyOpenGLFramebufferSafety(prefixURL: managed.prefixURL)
                }
                session = try await services.launchCoordinator.start(
                    plan: launchPlan,
                    environment: managed,
                    runtime: runtime
                ).processSession
            } else {
                let executable = URL(fileURLWithPath: target.executablePath)
                var configuredPlan = try GameGraphicsProfiles.applying(
                    graphicsLaunchOption,
                    to: WindowsLaunchPlan(
                        executable: executable,
                        arguments: [],
                        environment: [:],
                        workingDirectory: executable.deletingLastPathComponent()
                    )
                )
                configuredPlan.arguments.append(contentsOf: profile.parsedLaunchArguments)
                configuredPlan.arguments.append(contentsOf: modLoaderLaunchArguments(
                    for: target,
                    gameRoot: executable.deletingLastPathComponent()
                ))
                configuredPlan.overlayCompatibleFullscreen = profile.overlayCompatibleFullscreen
                configuredPlan.overlayDisplayID = profile.overlayDisplayID
                configuredPlan = GameGraphicsProfiles.applying(
                    graphicsProfile,
                    backend: profile.graphicsBackend,
                    to: configuredPlan
                )
                configuredPlan = GameGraphicsProfiles.applying(
                    wineD3DRenderer: profile.wineD3DRenderer,
                    backend: profile.graphicsBackend,
                    to: configuredPlan
                )
                let graphicsPlan = try graphicsCompatibilityManager.apply(
                    configuration: profile,
                    application: target,
                    executable: configuredPlan.executable,
                    environment: managed,
                    runtime: runtime
                )
                configuredPlan = graphicsCompatibilityManager.applying(graphicsPlan, to: configuredPlan)
                configuredPlan = GameLaunchCompatibility.applying(
                    to: configuredPlan,
                    application: target
                )
                // The process session must identify the actual game binary,
                // not the Wine wrapper. Frame Generation and the performance
                // overlay use this expectation to reject launcher/helper
                // processes from the same Wine prefix.
                configuredPlan.processExecutableName = configuredPlan.executable.lastPathComponent
                configuredPlan.processExecutablePath = configuredPlan.executable.standardizedFileURL.path
                let launchPlan = await makeLaunchPlan(
                    configuredPlan,
                    applicationID: target.id,
                    provider: target.storeProvider,
                    externalID: target.storeExternalID,
                    environment: managed,
                    runtime: runtime,
                    profile: profile
                )
                lastLaunchPlans[target.id] = launchPlan
                target.graphics = launchPlan.graphicsStack?.backend.displayName ?? launchPlan.graphicsBackend.displayName
                if target.storeProvider == .gog,
                   target.storeExternalID == "1949616134",
                   profile.graphicsBackend == .wineD3D,
                   profile.wineD3DRenderer != .vulkan {
                    try DragonAgeOriginsAdapter.applyOpenGLFramebufferSafety(prefixURL: managed.prefixURL)
                }
                session = try await services.launchCoordinator.start(
                    plan: launchPlan,
                    environment: managed,
                    runtime: runtime
                ).processSession
            }
            target.status = .running
            executionStates[id] = .running
            target.lastOpened = .now
            SoundService.shared.play(.launch)
            activeSessions[id] = session
            beginPlaySession(appID: id)
            if !target.isInstallerOnly {
                ControllerManager.shared.activate(
                    for: id,
                    profileName: target.name,
                    keyboardMappingEnabled: !profile.disableSteamInputEquivalent
                        && (advancedConfigurations[id]?.controllerProfile.desktopNavigationEnabled ?? true),
                    controllerProfile: advancedConfigurations[id]?.controllerProfile ?? .default
                )
            }
            performanceLogURLs[id] = session.stderrLog
            activeEnvironments[id] = managed
            activeRuntimes[id] = runtime
            save()
            startPerformanceProcessTracking(session: session, environment: managed, runtime: runtime, appID: id)
            startFrameGeneration(
                appID: id,
                profile: profile
            )
            monitorLauncher(session: session, appID: id)
            monitorEnvironmentSession(environment: managed, runtime: runtime, appID: id)
        } catch {
            let diagnosis = await diagnoseLaunchFailure(for: id, stderr: SecretRedactor.redact(error.localizedDescription))
            executionStates[id] = .failed(SecretRedactor.redact(error.localizedDescription))
            target.status = .needsAttention
            target.lastResult = diagnosis?.summary ?? "Couldn’t open"
            target.lastFailureStage = diagnosis.map { "Launch diagnosis: \($0.category.rawValue)" } ?? "Starting application"
            target.lastErrorDetail = SecretRedactor.redact(error.localizedDescription)
            save()
            present(error, title: "\(target.name) couldn’t open", stage: "Boreal was preparing or starting the application.", retryApplicationID: id)
        }
    }

    private func removeApplicationAndEnvironment(_ id: UUID) async {
        guard let app = application(id: id) else { return }
        do {
            if let environment = activeEnvironments[id], let runtime = activeRuntimes[id] {
                if app.usesSharedSteamGameSession {
                    guard let session = activeSessions[id]
                        ?? recoveredSessionForSharedSteam(application: app, environment: environment) else {
                        throw ProcessRunnerError.sessionNotFound(id)
                    }
                    try await services.processRunner.forceQuitProcessGroup(
                        session: session,
                        environment: environment,
                        runtime: runtime
                    )
                } else {
                    try? await services.processRunner.forceQuitEnvironment(environment: environment, runtime: runtime)
                }
            }
            if !app.isInstallerOnly {
                try await backUpSavesBeforeRemovingPrefix(for: id, trigger: .beforeUninstall)
                if let record = environment(id: app.environmentID),
                   let managed = managedEnvironment(from: record),
                   FileManager.default.fileExists(atPath: managed.rootURL.appending(path: "environment.json").path) {
                    _ = try? await createEnvironmentSnapshot(for: app.environmentID, reason: .manualCompatibilityChange)
                }
            }
            let hasOtherApps = applications.contains { $0.id != id && $0.environmentID == app.environmentID }
            if !hasOtherApps, let record = environment(id: app.environmentID), let managed = managedEnvironment(from: record) {
                try await services.environmentManager.remove(managed)
            }
            applications.removeAll { $0.id == id }
            ControllerManager.shared.deactivate(for: id)
            if !hasOtherApps { environments.removeAll { $0.id == app.environmentID } }
            activeSessions[id] = nil
            stopPerformanceProcessTracking(for: id)
            performanceLogURLs[id] = nil
            activeEnvironments[id] = nil
            activeRuntimes[id] = nil
            automaticRendererFallbacksPending.remove(id)
            environmentSessionStates[app.environmentID] = nil
            environmentMonitorIDs[id] = nil
            save()
        } catch { present(error, title: "The application couldn’t be removed", stage: "Removing application and environment data") }
    }

    private func managedEnvironment(from record: WindowsEnvironment) -> ManagedBorealEnvironment? {
        guard let runtimeID = record.runtimeID, let root = record.rootPath, let prefix = record.prefixPath, let logs = record.logsPath else { return nil }
        let rootURL = URL(fileURLWithPath: root).standardizedFileURL
        let prefixURL = URL(fileURLWithPath: prefix).standardizedFileURL
        let logsURL = URL(fileURLWithPath: logs).standardizedFileURL
        let descriptor = rootURL.appending(path: "environment.json")
        if let data = try? Data(contentsOf: descriptor),
           let stored = try? JSONDecoder().decode(ManagedBorealEnvironment.self, from: data),
           stored.id == record.id,
           stored.runtimeID == runtimeID,
           stored.rootURL.standardizedFileURL == rootURL,
           stored.prefixURL.standardizedFileURL == prefixURL,
           stored.logsURL.standardizedFileURL == logsURL {
            return stored
        }

        // Legacy records did not persist the managed descriptor separately.
        // Reconstruct only the fields that the old UI record could represent.
        return ManagedBorealEnvironment(
            id: record.id,
            configuration: EnvironmentConfiguration(
                name: record.name,
                windowsVersion: "win11",
                architecture: record.architecture == "64-bit" ? "win64" : "win32"
            ),
            runtimeID: runtimeID,
            rootURL: rootURL,
            prefixURL: prefixURL,
            logsURL: logsURL,
            state: .ready
        )
    }

    private func monitorLauncher(session: WindowsProcessSession, appID: UUID) {
        Task { [weak self] in
            guard let self else { return }
            let result = try? await services.processRunner.waitForExit(session)
            guard let index = applications.firstIndex(where: { $0.id == appID }),
                  performanceLogURLs[appID] == session.stderrLog || activeSessions[appID]?.id == session.id else { return }

            // A store launcher can finish after handing the game process to
            // Wine. The launcher is not the user-visible session in that
            // case: keep the session, process discovery, and performance
            // tracking alive until the expected game process/environment ends.
            let launchedProcessName = lastLaunchPlans[appID]?.executable.lastPathComponent.lowercased()
            let expectedProcessName = session.processExecutableName?.lowercased()
            let hasLauncherHandoff = expectedProcessName != nil
                && launchedProcessName != expectedProcessName
            if hasLauncherHandoff {
                applications[index].lastExitCode = result?.exitCode
                applications[index].lastResult = result?.exitCode == 0
                    ? "Launcher closed; waiting for \(session.processExecutableName ?? "the game")"
                    : "Launcher exited with code \(result?.exitCode ?? -1); waiting for \(session.processExecutableName ?? "the game")"
                applications[index].lastErrorDetail = nil
                save()
                return
            }

            let wasRequested = requestedStops.contains(appID)
            let fallbackWasAlreadyPrepared = automaticRendererFallbackLogURLs.remove(session.stderrLog) != nil
            let shouldRetryWithGraphicsFallback = !wasRequested
                && !fallbackWasAlreadyPrepared
                && prepareAutomaticRendererFallback(appID: appID, logURL: session.stderrLog)
            if shouldRetryWithGraphicsFallback {
                applications[index].lastResult = "Renderer initialization failed; preparing the next compatible backend"
                applications[index].lastExitCode = result?.exitCode
            } else if !wasRequested, !fallbackWasAlreadyPrepared,
                      let backend = applications[index].lastGraphicsResolution?.selected.stack.backend,
                      (graphicsAttempts[appID] ?? []).contains(backend) {
                // Recovery classified this session and exhausted the ranking.
                // Keep that actionable diagnosis even when the launcher exits 0.
                unexpectedLauncherFailures.insert(appID)
                applications[index].lastExitCode = result?.exitCode
                applications[index].lastFailureStage = "Graphics initialization"
            } else if let result, result.exitCode != 0, !wasRequested, !fallbackWasAlreadyPrepared {
                SoundService.shared.play(.error)
                unexpectedLauncherFailures.insert(appID)
                applications[index].lastResult = "Exited unexpectedly"
                applications[index].lastExitCode = result.exitCode
                applications[index].lastFailureStage = applications[index].isInstallerOnly ? "Running installer" : "Running application"
                applications[index].lastErrorDetail = "The application process exited with code \(result.exitCode)."
                if !applications[index].isInstallerOnly {
                    _ = await diagnoseLaunchFailure(for: appID, stderr: applications[index].lastErrorDetail ?? "")
                }
            } else {
                applications[index].lastResult = applications[index].isInstallerOnly
                    ? (wasRequested ? "Installer stopped" : "Installer exited normally")
                    : (wasRequested ? "Launcher stopped" : "Launcher exited normally")
                applications[index].lastExitCode = result?.exitCode
            }
            executionStates[appID] = .terminated(exitCode: result?.exitCode)
            activeSessions[appID] = nil
            stopPerformanceProcessTracking(for: appID)
            save()
            if !wasRequested,
               let application = application(id: appID),
               !application.usesSharedSteamGameSession,
               !application.isInstallerOnly {
                schedulePrimaryProcessExit(appID: appID)
            }
        }
    }

    private func schedulePrimaryProcessExit(appID: UUID) {
        guard let expectedSessionID = activePlaySessions[appID]?.sessionID else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, activePlaySessions[appID]?.sessionID == expectedSessionID else { return }
            endPlaySession(appID: appID)
        }
    }

    private func monitorEnvironmentSession(environment: ManagedBorealEnvironment, runtime: InstalledRuntime, appID: UUID) {
        let monitorID = UUID()
        environmentMonitorIDs[appID] = monitorID
        let application = application(id: appID)
        let session = activeSessions[appID] ?? recoveredSessionForSharedSteam(
            application: application,
            environment: environment
        )
        Task { [weak self] in
            guard let self else { return }
            if let session, session.sessionScope == .processGroup {
                do {
                    try await services.gameSessionCoordinator.waitForEnd(
                        session: session,
                        environment: environment,
                        runtime: runtime
                    )
                    _ = await services.processRunner.confirmPrefixIdle(environment: environment, runtime: runtime)
                    guard environmentMonitorIDs[appID] == monitorID else { return }
                    // Steam's client and wineserver intentionally survive the
                    // game. Only the process-group session has ended here.
                    markEnvironmentEnded(appID: appID, environmentSessionEnded: false)
                } catch is CancellationError {
                    return
                } catch {
                    guard environmentMonitorIDs[appID] == monitorID else { return }
                    markEnvironmentUnknown(appID: appID, detail: error.localizedDescription)
                }
                return
            }
            for _ in 0..<40 {
                guard environmentMonitorIDs[appID] == monitorID else { return }
                switch await services.processRunner.environmentSessionState(environment: environment, runtime: runtime) {
                case .active:
                    environmentSessionStates[environment.id] = .active
                    do {
                        try await services.gameSessionCoordinator.waitForEnd(
                            session: session ?? WindowsProcessSession(
                                id: UUID(),
                                environmentID: environment.id,
                                launcherPID: 0,
                                startedAt: .now,
                                stdoutLog: environment.logsURL.appending(path: "session-monitor.stdout.log"),
                                stderrLog: environment.logsURL.appending(path: "session-monitor.stderr.log")
                            ),
                            environment: environment,
                            runtime: runtime
                        )
                        guard environmentMonitorIDs[appID] == monitorID else { return }
                        markEnvironmentEnded(appID: appID)
                    } catch {
                        guard environmentMonitorIDs[appID] == monitorID else { return }
                        markEnvironmentUnknown(appID: appID, detail: error.localizedDescription)
                    }
                    return
                case .unknown:
                    markEnvironmentUnknown(appID: appID, detail: "Boreal couldn’t determine whether the Windows environment is active.")
                    return
                case .inactive:
                    if await launcherIsRunning(appID: appID) {
                        try? await Task.sleep(for: .milliseconds(250))
                        continue
                    }
                    switch await services.processRunner.confirmPrefixIdle(environment: environment, runtime: runtime) {
                    case .inactive:
                        markEnvironmentEnded(appID: appID)
                    case .active:
                        continue
                    case .unknown:
                        markEnvironmentUnknown(appID: appID, detail: "Boreal couldn’t confirm that the Windows environment is idle.")
                    }
                    return
                }
            }
            markEnvironmentUnknown(appID: appID, detail: "The Windows environment did not reach a stable session state.")
        }
    }

    private func launcherIsRunning(appID: UUID) async -> Bool {
        guard let session = activeSessions[appID],
              let state = try? await services.processRunner.state(of: session) else { return false }
        if case .running = state { return true }
        return false
    }

    private func recoveredSessionForSharedSteam(
        application: WindowsApplication?,
        environment: ManagedBorealEnvironment
    ) -> WindowsProcessSession? {
        guard let application, application.usesSharedSteamGameSession else { return nil }
        let gameExecutable = SteamWindowsService.installedGameDirectory(
            appID: application.storeExternalID ?? "",
            in: environment
        ).flatMap {
            SteamWindowsService.primaryExecutable(in: $0, applicationName: application.name)
        }
        return WindowsProcessSession(
            id: UUID(),
            environmentID: environment.id,
            launcherPID: 0,
            startedAt: .now,
            stdoutLog: environment.logsURL.appending(path: "recovered-steam.stdout.log"),
            stderrLog: environment.logsURL.appending(path: "recovered-steam.stderr.log"),
            sessionScope: .processGroup,
            processExecutableName: gameExecutable?.lastPathComponent,
            processExecutablePath: gameExecutable?.path
        )
    }

    private func recoveredSessionForApplication(
        application: WindowsApplication,
        environment: ManagedBorealEnvironment
    ) -> WindowsProcessSession {
        let plan = lastLaunchPlans[application.id]
        return WindowsProcessSession(
            id: UUID(),
            environmentID: environment.id,
            launcherPID: 0,
            startedAt: application.lastOpened ?? .now,
            stdoutLog: environment.logsURL.appending(path: "recovered-\(application.id.uuidString).stdout.log"),
            stderrLog: performanceLogURL(for: application.id) ?? environment.logsURL.appending(path: "recovered-\(application.id.uuidString).stderr.log"),
            sessionScope: .exclusiveEnvironment,
            processExecutableName: plan?.processExecutableName ?? URL(fileURLWithPath: application.executablePath).lastPathComponent,
            processExecutablePath: plan?.processExecutablePath ?? application.executablePath
        )
    }

    private func recoverPersistedSessions(appIDs: [UUID]) async {
        for appID in appIDs {
            guard let app = application(id: appID),
                  let environmentRecord = environment(id: app.environmentID),
                  let managed = managedEnvironment(from: environmentRecord),
                  let installedRuntime = try? await runtime(for: environmentRecord) else {
                markEnvironmentUnknown(appID: appID, detail: "Boreal couldn’t reconstruct the environment runtime after restart.")
                continue
            }
            activeEnvironments[appID] = managed
            activeRuntimes[appID] = installedRuntime
            advancedConfigurations[appID] = await services.advancedConfigurationStore.configuration(for: appID)
            if app.usesSharedSteamGameSession {
                let recoveredSession = recoveredSessionForSharedSteam(
                    application: app,
                    environment: managed
                )
                if let recoveredSession {
                    do {
                        try await services.processRunner.adoptRuntimeLease(
                            for: recoveredSession,
                            environment: managed
                        )
                    } catch {
                        markEnvironmentUnknown(appID: appID, detail: error.localizedDescription)
                        continue
                    }
                    activeSessions[appID] = recoveredSession
                    performanceLogURLs[appID] = recoveredSession.stderrLog
                    startPerformanceProcessTracking(session: recoveredSession, environment: managed, runtime: installedRuntime, appID: appID)
                    startFrameGeneration(appID: appID, profile: compatibilityProfile(for: app))
                }
                if let index = applications.firstIndex(where: { $0.id == appID }) { applications[index].status = .running }
                executionStates[appID] = .running
                beginPlaySession(appID: appID)
                if !app.isInstallerOnly {
                    ControllerManager.shared.activate(
                        for: appID,
                        profileName: app.name,
                        keyboardMappingEnabled: !compatibilityProfile(for: app).disableSteamInputEquivalent
                            && (advancedConfigurations[appID]?.controllerProfile.desktopNavigationEnabled ?? true),
                        controllerProfile: advancedConfigurations[appID]?.controllerProfile ?? .default
                    )
                }
                save()
                monitorEnvironmentSession(environment: managed, runtime: installedRuntime, appID: appID)
                continue
            }
            let recoveredSession = activeSessions[appID]
                ?? recoveredSessionForApplication(application: app, environment: managed)
            do {
                try await services.processRunner.adoptRuntimeLease(
                    for: recoveredSession,
                    environment: managed
                )
            } catch {
                markEnvironmentUnknown(appID: appID, detail: error.localizedDescription)
                continue
            }
            activeSessions[appID] = recoveredSession
            switch await services.processRunner.confirmPrefixIdle(environment: managed, runtime: installedRuntime) {
            case .active:
                performanceLogURLs[appID] = recoveredSession.stderrLog
                startPerformanceProcessTracking(session: recoveredSession, environment: managed, runtime: installedRuntime, appID: appID)
                startFrameGeneration(appID: appID, profile: compatibilityProfile(for: app))
                environmentSessionStates[managed.id] = .active
                if let index = applications.firstIndex(where: { $0.id == appID }) { applications[index].status = .running }
                executionStates[appID] = .running
                beginPlaySession(appID: appID)
                if !app.isInstallerOnly {
                    ControllerManager.shared.activate(
                        for: appID,
                        profileName: app.name,
                        keyboardMappingEnabled: !compatibilityProfile(for: app).disableSteamInputEquivalent
                            && (advancedConfigurations[appID]?.controllerProfile.desktopNavigationEnabled ?? true),
                        controllerProfile: advancedConfigurations[appID]?.controllerProfile ?? .default
                    )
                }
                save()
                monitorEnvironmentSession(environment: managed, runtime: installedRuntime, appID: appID)
            case .inactive:
                markEnvironmentEnded(appID: appID)
            case .unknown:
                markEnvironmentUnknown(appID: appID, detail: "Boreal couldn’t recover the Windows environment session after restart.")
            }
        }
    }

    private func runtime(for record: WindowsEnvironment) async throws -> InstalledRuntime? {
        guard let runtimeID = record.runtimeID else { return nil }
        return try await services.runtimeManager.installedRuntimes().first { $0.id == runtimeID }
    }

    private func markEnvironmentEnded(appID: UUID, environmentSessionEnded: Bool = true) {
        guard let index = applications.firstIndex(where: { $0.id == appID }) else { return }
        FrameGenerationCoordinator.shared.requestStop(applicationID: appID)
        let shouldUploadCloudSaves = applications[index].storeProvider == .gog && !applications[index].isInstallerOnly
        let expectedProcessName = activeSessions[appID]?.processExecutableName
        let gameProcessWasObserved = observedGameProcesses.remove(appID) != nil
        stopPerformanceProcessTracking(for: appID)
        endPlaySession(appID: appID)
        let environmentID = applications[index].environmentID
        let wasRequested = requestedStops.remove(appID) != nil
        let shouldRetryWithGraphicsFallback = !wasRequested && (
            automaticRendererFallbacksPending.remove(appID) != nil
            || prepareAutomaticRendererFallback(appID: appID, logURL: nil)
        )
        if shouldRetryWithGraphicsFallback {
            automaticRendererFallbacksPending.remove(appID)
            unexpectedLauncherFailures.remove(appID)
            applications[index].status = .ready
            applications[index].lastResult = "Retrying with the next compatible graphics backend"
            applications[index].lastErrorDetail = nil
        } else if unexpectedLauncherFailures.remove(appID) != nil && !wasRequested {
            applications[index].status = .needsAttention
        } else if let expectedProcessName, !gameProcessWasObserved, !wasRequested {
            applications[index].status = .needsAttention
            applications[index].lastResult = "\(expectedProcessName) did not start"
            applications[index].lastErrorDetail = "The store launcher ended, but Boreal did not observe the expected game process in the Windows environment."
        } else {
            applications[index].status = .ready
            if wasRequested { applications[index].lastResult = "Stopped" }
        }
        executionStates[appID] = .terminated(exitCode: applications[index].lastExitCode)
        if environmentSessionEnded {
            environmentSessionStates[environmentID] = .inactive
        }
        activeSessions[appID] = nil
        performanceLogURLs[appID] = nil
        activeEnvironments[appID] = nil
        activeRuntimes[appID] = nil
        ControllerManager.shared.deactivate(for: appID)
        environmentMonitorIDs[appID] = nil
        save()
        if !shouldRetryWithGraphicsFallback { graphicsAttempts[appID] = nil }
        if shouldUploadCloudSaves { scheduleCloudSaveUpload(appID: appID) }
        if shouldRetryWithGraphicsFallback {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self,
                      self.applications.first(where: { $0.id == appID })?.status == .ready else { return }
                await self.toggleRunningAsync(appID)
            }
        }
    }

    private func startFrameGeneration(
        appID: UUID,
        profile: WineCompatibilityProfile
    ) {
        guard let application = application(id: appID) else {
            frameGenerationLogger.error("Frame Generation start skipped: application not found; appID=\(appID.uuidString, privacy: .public)")
            return
        }
        guard !application.isInstallerOnly else {
            frameGenerationLogger.info("Frame Generation start skipped for installer-only application; appID=\(appID.uuidString, privacy: .public)")
            return
        }

        let configuration = profile.temporalUpscaling.optiScaler
        frameGenerationLogger.info(
            "In-process Frame Generation launch requested; appID=\(appID.uuidString, privacy: .public), enabled=\(configuration.frameGenerationEnabled, privacy: .public), input=\(configuration.frameGeneration.input.rawValue, privacy: .public), output=\(configuration.frameGeneration.output.rawValue, privacy: .public)"
        )

        guard configuration.frameGenerationEnabled,
              let launchPlan = lastLaunchPlans[appID],
              launchPlan.temporalUpscalingPlan?.effective == .optiScaler else {
            frameGenerationLogger.info("In-process Frame Generation is disabled or no launch plan is available; appID=\(appID.uuidString, privacy: .public)")
            FrameGenerationCoordinator.shared.requestStop(applicationID: appID)
            return
        }

        let executable = launchPlan.processExecutablePath.map { URL(fileURLWithPath: $0) } ?? launchPlan.executable
        let gameRoot = executable.deletingLastPathComponent().standardizedFileURL
        guard !OptiScalerRecoveryManager.shouldDisable(gameRoot: gameRoot) else {
            frameGenerationLogger.error("OptiFG remains disabled by crash-loop protection; appID=\(appID.uuidString, privacy: .public)")
            FrameGenerationCoordinator.shared.requestStop(applicationID: appID)
            return
        }
        FrameGenerationCoordinator.shared.start(
            applicationID: appID,
            gamePID: activeSessions[appID]?.launcherPID,
            gameRoot: gameRoot,
            executable: executable,
            configuration: configuration
        )
    }

    private func scheduleCloudSaveUpload(appID: UUID) {
        guard let application = application(id: appID),
              let provider = application.storeProvider,
              provider == .gog,
              let externalID = application.storeExternalID,
              let game = storeGames.first(where: { $0.provider == provider && $0.externalID == externalID }) else { return }
        let pendingTask = cloudSaveTasks[game.storeReference]
        Task { [weak self] in
            guard let self else { return }
            if let pendingTask { await pendingTask.value }
            let configuration = await services.advancedConfigurationStore.configuration(for: appID)
            guard configuration.automaticCloudSaveSync else { return }
            syncCloudSaves(for: game, direction: .automatic)
        }
    }

    private func prepareAutomaticRendererFallback(appID: UUID, logURL: URL?) -> Bool {
        guard let index = applications.firstIndex(where: { $0.id == appID }),
              !applications[index].isInstallerOnly,
              let report = applications[index].lastGraphicsResolution,
              report.automaticFallbackAllowed,
              (applications[index].compatibilityProfile?.graphicsBackend ?? .automatic) == .automatic,
              GameGraphicsProfiles.profile(for: applications[index])?.enforcedBackend == nil,
              let resolvedLogURL = logURL ?? performanceLogURLs[appID],
              !automaticRendererFallbackLogURLs.contains(resolvedLogURL),
              let logData = try? Data(contentsOf: resolvedLogURL) else { return false }
        let stderr = String(decoding: logData, as: UTF8.self)
        let failedBackend = lastLaunchPlans[appID]?.graphicsStack?.backend ?? report.selected.stack.backend
        guard !(graphicsAttempts[appID] ?? []).contains(failedBackend),
              RendererLaunchFailureDetector.isInitializationFailure(
                stderr: stderr, resolvedBackend: failedBackend
              ) else { return false }
        automaticRendererFallbackLogURLs.insert(resolvedLogURL)
        graphicsAttempts[appID, default: []].insert(failedBackend)
        if let key = report.key(for: failedBackend) {
            recordGraphicsResult(appID: appID, key: key, outcome: .failedInitialization, logURL: resolvedLogURL)
        }
        guard let next = report.fallbackPlan.first(where: {
            !(graphicsAttempts[appID] ?? []).contains($0.stack.backend)
        }) else {
            unexpectedLauncherFailures.insert(appID)
            applications[index].lastResult = "No compatible graphics fallback remains"
            applications[index].lastErrorDetail = "Every available graphics backend in the resolver's fallback plan failed initialization."
            save()
            return false
        }
        automaticRendererFallbacksPending.insert(appID)
        var events = applications[index].compatibilityFallbackEvents ?? []
        events.append(CompatibilityFallbackEvent(
            failedBackend: failedBackend, fallbackBackend: next.stack.backend,
            reason: .graphicsDeviceInitialization, logReference: resolvedLogURL,
            environmentID: applications[index].environmentID, resolverRevision: 2
        ))
        applications[index].compatibilityFallbackEvents = Array(events.suffix(100))
        applications[index].lastResult = "Renderer initialization failed; retrying with \(next.stack.backend.displayName)"
        save()
        return true
    }

    private func recordGraphicsResult(
        appID: UUID, key: GraphicsCompatibilityKey,
        outcome: GraphicsCompatibilityResult.Outcome, logURL: URL?
    ) {
        guard let index = applications.firstIndex(where: { $0.id == appID }) else { return }
        var results = applications[index].graphicsCompatibilityResults ?? []
        results.removeAll { $0.key == key }
        results.append(GraphicsCompatibilityResult(key: key, outcome: outcome, date: .now, logReference: logURL))
        applications[index].graphicsCompatibilityResults = Array(results.suffix(100))
    }

    func clearLearnedGraphicsResults(for applicationID: UUID) {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }),
              !applications[index].status.isBusy, applications[index].status != .running else { return }
        applications[index].graphicsCompatibilityResults = nil
        graphicsAttempts[applicationID] = nil
        save()
    }

    func configuredGraphicsRuntimeID(for application: WindowsApplication) -> String? {
        environment(id: application.environmentID)?.runtimeID
    }

    func configuredGraphicsComponentReferences(for application: WindowsApplication) -> [GraphicsComponentReference] {
        guard let record = environment(id: application.environmentID),
              let managed = managedEnvironment(from: record) else { return [] }
        return managed.configuration.graphicsComponentReferences
    }

    func beginPlaySession(appID: UUID, at date: Date = .now) {
        guard activePlaySessions[appID] == nil,
              let application = application(id: appID),
              let session = services.activityService.begin(
                  application: application,
                  games: &storeGames,
                  at: date
              ) else { return }
        save()
        activePlaySessions[appID] = ActivePlaySession(
            sessionID: session.id,
            checkpointInstant: ContinuousClock().now
        )
        startPlaySessionCheckpointing(appID: appID, sessionID: session.id)
    }

    func endPlaySession(appID: UUID, at date: Date = .now) {
        playSessionCheckpointTasks[appID]?.cancel()
        playSessionCheckpointTasks[appID] = nil
        checkpointPlaySession(appID: appID, at: date)
        let active = activePlaySessions.removeValue(forKey: appID)
        guard let application = application(id: appID) else { return }
        services.activityService.finish(
            sessionID: active?.sessionID,
            application: application,
            games: &storeGames,
            at: date
        )
        save()
    }

    private func startPlaySessionCheckpointing(appID: UUID, sessionID: UUID) {
        playSessionCheckpointTasks[appID]?.cancel()
        playSessionCheckpointTasks[appID] = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self,
                      activePlaySessions[appID]?.sessionID == sessionID else { return }
                checkpointPlaySession(appID: appID)
            }
        }
    }

    private func checkpointPlaySession(appID: UUID, at date: Date = .now) {
        guard var active = activePlaySessions[appID],
              let application = application(id: appID) else { return }
        let now = ContinuousClock().now
        let elapsed = active.checkpointInstant.duration(to: now)
        let components = elapsed.components
        let elapsedSeconds = Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000
        services.activityService.checkpoint(
            sessionID: active.sessionID,
            application: application,
            games: &storeGames,
            elapsed: elapsedSeconds,
            at: date
        )
        active.checkpointInstant = now
        activePlaySessions[appID] = active
        save()
    }

    private func markEnvironmentUnknown(appID: UUID, detail: String) {
        guard let index = applications.firstIndex(where: { $0.id == appID }) else { return }
        stopPerformanceProcessTracking(for: appID)
        applications[index].status = .needsAttention
        applications[index].lastErrorDetail = detail
        environmentSessionStates[applications[index].environmentID] = .unknown
        environmentMonitorIDs[appID] = nil
        SoundService.shared.play(.warning)
        save()
    }

    private func makePersistenceSnapshot() -> (BorealStorageSnapshot, Int) {
        persistenceRevision += 1
        return (BorealStorageSnapshot(
            applications: applications,
            storeGames: storeGames.map { $0.normalizedActivity() },
            favoriteKeys: favoriteKeys,
            storeDownloads: storeDownloadRecords,
            lastAutomaticLibraryRefreshAt: lastAutomaticLibraryRefreshAt,
            layout: storageLayout,
            runtimeDisplayNameOverrides: runtimeDisplayNameOverrides,
            hiddenLibraryKeys: hiddenLibraryKeys,
            installations: installations
        ), persistenceRevision)
    }

    /// Call while the app quits: pending tasks don't get to run any more.
    func prepareForTermination() {
        pauseAllStoreGameOperations()
        save()
        guard usesLayeredStorage, canPersistLibrary else { return }
        let (snapshot, revision) = makePersistenceSnapshot()
        _ = try? libraryRepository.save(snapshot, revision: revision)
    }

    private func save() {
        synchronizeInstallationCompatibilityBridge()
        reconcileInstallationState()
        guard canPersistLibrary else { return }
        if usesLayeredStorage {
            // Several mutations in a row end up in a single write.
            guard persistenceTask == nil else { return }
            persistenceTask = Task { [weak self] in
                await Task.yield()
                guard let self else { return }
                persistenceTask = nil
                let (snapshot, revision) = makePersistenceSnapshot()
                do {
                    try await Task.detached(priority: .userInitiated) { [libraryRepository] in
                        try libraryRepository.save(snapshot, revision: revision)
                    }.value
                } catch {
                    present(error, title: "Boreal couldn’t save your Library", stage: "Saving layered application state")
                }
            }
            return
        }
        do {
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(PersistedState(
                applications: applications,
                environments: environments,
                storeGames: storeGames,
                storeDownloads: storeDownloadRecords,
                favoriteKeys: Array(favoriteKeys).sorted(),
                lastAutomaticLibraryRefreshAt: lastAutomaticLibraryRefreshAt,
                runtimeDisplayNameOverrides: runtimeDisplayNameOverrides.isEmpty ? nil : runtimeDisplayNameOverrides,
                hiddenLibraryKeys: hiddenLibraryKeys.isEmpty ? nil : Array(hiddenLibraryKeys).sorted()
            ))
            try data.write(to: storageURL, options: .atomic)
        } catch {
            present(error, title: "Boreal couldn’t save your Library", stage: "Saving application state")
        }
    }

    func refreshRuntimeStatuses() async {
        runtimeDiscoveryState = .loading
        do {
            let installed = try await services.runtimeManager.installedRuntimes()
            let installedByID = Dictionary(installed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for index in environments.indices {
                guard let runtimeID = environments[index].runtimeID,
                      let runtime = installedByID[runtimeID] else { continue }
                environments[index].runtime = runtimeDescription(for: runtime)
            }
            var values: [RuntimeStatus] = []
            for runtime in installed {
                let validation = try await services.runtimeManager.validate(runtime)
                values.append(RuntimeStatus(
                    id: runtime.id,
                    name: runtimeDisplayNameOverrides[runtime.id] ?? runtime.inventoryName,
                    wineVersion: runtime.wineVersion,
                    architecture: runtime.architecture,
                    state: validation.isReady ? .installed : .needsAttention,
                    isVerified: validation.isReady,
                    detail: validation.isReady
                        ? (runtime.origin == .localImport ? "Validated local snapshot" : nil)
                        : "Runtime verification failed",
                    source: .installed,
                    origin: runtime.origin,
                    engine: runtime.resolvedEngine,
                    features: runtime.features,
                    baseIdentity: runtime.baseIdentity,
                    graphicsComponents: runtime.graphicsComponents ?? []
                ))
            }
            let installedIDs = Set(installed.map(\.id))
            localRuntimeCandidates = await services.runtimeManager.localRuntimeCandidates()
                .filter { !installedIDs.contains($0.id) }
            let available: [BorealRuntime]
            do {
                available = try await services.runtimeManager.availableRuntimes()
            } catch {
                runtimeStatuses = values
                runtimeDiscoveryState = localRuntimeCandidates.isEmpty
                    ? .failed(runtimeCatalogDetails(error: error))
                    : .loaded
                await refreshRuntimeComponentUpdates()
                return
            }
            for runtime in available where !installedIDs.contains(runtime.id) {
                values.append(RuntimeStatus(
                    id: runtime.id,
                    name: runtimeDisplayNameOverrides[runtime.id] ?? runtime.displayName,
                    wineVersion: runtime.wineVersion,
                    architecture: runtime.architecture,
                    compressedSize: runtime.artifact.compressedSize,
                    state: .available,
                    isVerified: false,
                    source: .catalog,
                    engine: runtime.engine,
                    features: runtime.features
                ))
            }
            runtimeStatuses = values
            runtimeDiscoveryState = .loaded
            await refreshRuntimeComponentUpdates()
        } catch {
            runtimeStatuses = []
            localRuntimeCandidates = await services.runtimeManager.localRuntimeCandidates()
            runtimeDiscoveryState = .failed(runtimeCatalogDetails(error: error))
        }
    }

    private func runtimeDescription(for runtime: InstalledRuntime) -> String {
        runtimeDescription(
            name: runtimeDisplayNameOverrides[runtime.id] ?? runtime.inventoryName,
            engine: runtime.resolvedEngine,
            wineVersion: runtime.wineVersion
        )
    }

    private func runtimeDescription(
        name: String,
        engine: RuntimeEngine,
        wineVersion: String
    ) -> String {
        "\(name) · \(engine.displayName) \(wineVersion)"
    }

    func refreshRuntimeComponentUpdates() async {
        do {
            runtimeComponentUpdates = try await services.runtimeManager.componentUpdates()
            runtimeComponentUpdateError = nil
        } catch {
            runtimeComponentUpdateError = error.localizedDescription
        }
    }

    func updateRuntimeComponent(_ update: RuntimeComponentUpdate) {
        guard runtimeOperationDetail == nil else { return }
        guard !activeRuntimes.values.contains(where: { $0.id == update.runtimeID }) else {
            runtimeComponentUpdateError = "Quit games using \(update.runtimeName) before updating its compatibility components."
            return
        }
        runtimeOperationDetail = "Downloading, verifying, and installing \(update.component.displayName) \(update.latestVersion)…"
        Task {
            do {
                _ = try await services.runtimeManager.downloadAndInstallComponent(update.component, into: update.runtimeID)
                runtimeOperationDetail = nil
                await refreshRuntimeStatuses()
            } catch {
                runtimeOperationDetail = nil
                present(
                    error,
                    title: "\(update.component.displayName) couldn’t be updated",
                    stage: "Checking and installing the independent compatibility component update"
                )
            }
        }
    }

    func runAutomaticCompatibilityUpdateCheck() async {
        let defaults = UserDefaults.standard
        let lastCheck = defaults.object(forKey: "lastCompatibilityUpdateCheck") as? Date
        guard lastCheck == nil || Date.now.timeIntervalSince(lastCheck!) >= 24 * 60 * 60 else { return }
        defaults.set(Date.now, forKey: "lastCompatibilityUpdateCheck")
        await refreshRuntimeStatuses()
        if defaults.object(forKey: "automaticRuntimeUpdates") == nil || defaults.bool(forKey: "automaticRuntimeUpdates") {
            await installAvailableRuntimeRevisionsIfSafe()
        }
        for update in runtimeComponentUpdates where update.state == .available {
            guard !activeRuntimes.values.contains(where: { $0.id == update.runtimeID }) else { continue }
            let key: String?
            switch update.component {
            case .dxvk: key = "automaticDXVKUpdates"
            case .vkd3d: key = "automaticVKD3DUpdates"
            case .dxmt: key = nil
            }
            guard let key else { continue }
            guard defaults.object(forKey: key) == nil || defaults.bool(forKey: key) else { continue }
            do {
                _ = try await services.runtimeManager.downloadAndInstallComponent(update.component, into: update.runtimeID)
            } catch {
                runtimeComponentUpdateError = error.localizedDescription
            }
        }
        await refreshRuntimeStatuses()
    }

    private func installAvailableRuntimeRevisionsIfSafe() async {
        guard activeSessions.isEmpty,
              !applications.contains(where: { $0.status == .running || $0.status.isBusy }) else { return }
        let installed = runtimeStatuses.filter { $0.source == .installed }
        let candidates = runtimeStatuses.filter { candidate in
            guard candidate.source == .catalog, candidate.state == .available else { return false }
            return installed.contains {
                $0.name == candidate.name && $0.architecture == candidate.architecture
                    && $0.engine == candidate.engine
            }
        }
        for candidate in candidates {
            do {
                guard let manifest = try await services.runtimeManager.availableRuntimes().first(where: { $0.id == candidate.id }) else { continue }
                let replacement = try await services.runtimeManager.install(manifest)
                let replacedIDs = Set(installed.filter {
                    $0.name == candidate.name && $0.architecture == candidate.architecture && $0.engine == candidate.engine
                }.map(\.id))
                for index in environments.indices where environments[index].runtimeID.map(replacedIDs.contains) == true {
                    environments[index].runtimeID = replacement.id
                    environments[index].runtime = runtimeDescription(for: replacement)
                }
                save()
            } catch {
                runtimeComponentUpdateError = error.localizedDescription
            }
        }
    }

    private func runtimeCatalogDetails(error: Error? = nil) -> String {
        let architecture: String
        #if arch(arm64)
        architecture = "arm64"
        #elseif arch(x86_64)
        architecture = "x86_64"
        #else
        architecture = "unknown"
        #endif
        var lines = [
            "Runtime catalog",
            error?.localizedDescription ?? "No compatible runtime returned.",
            "",
            "Architecture: \(architecture)",
            "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Channel: stable"
        ]
        if error == nil { lines[1] = "No compatible runtime returned." }
        return lines.joined(separator: "\n")
    }

    func prepareRuntime(id: String) {
        Task {
            guard let index = runtimeStatuses.firstIndex(where: { $0.id == id }) else { return }
            runtimeStatuses[index].state = .preparing
            runtimeOperationDetail = "Downloading and verifying Windows compatibility runtime…"
            do {
                guard let runtime = try await services.runtimeManager.availableRuntimes().first(where: { $0.id == id }) else {
                    throw InstallerServiceError.noRuntimeAvailable
                }
                _ = try await services.runtimeManager.install(runtime)
                runtimeOperationDetail = nil
                await refreshRuntimeStatuses()
            } catch {
                // The list may have been refreshed in the meantime.
                if let current = runtimeStatuses.firstIndex(where: { $0.id == id }) {
                    runtimeStatuses[current].state = .needsAttention
                    runtimeStatuses[current].detail = error.localizedDescription
                }
                runtimeOperationDetail = nil
                runtimeDiscoveryState = .failed(runtimeCatalogDetails(error: error))
                present(error, title: "Boreal Runtime couldn’t be installed", stage: "Downloading, verifying, or preparing the runtime")
            }
        }
    }

    func buildMSyncRuntime(dependencyPrefix: URL?) {
        guard runtimeOperationDetail == nil else { return }
        runtimeOperationDetail = String(localized: "Preparing Wine with MSync…")
        Task {
            let scoped = dependencyPrefix?.startAccessingSecurityScopedResource() ?? false
            defer { if scoped { dependencyPrefix?.stopAccessingSecurityScopedResource() } }
            do {
                _ = try await services.runtimeManager.buildMSyncRuntime(dependencyPrefix: dependencyPrefix) { [self] detail in
                    await updateMSyncBuildDetail(detail)
                }
                runtimeOperationDetail = nil
                await refreshRuntimeStatuses()
                NotificationCenter.default.post(name: .borealRuntimeImportCompleted, object: nil)
            } catch {
                runtimeOperationDetail = nil
                present(error, title: String(localized: "Wine MSync couldn’t be prepared"), stage: String(localized: "Building and validating Wine with MSync"))
            }
        }
    }

    private func updateMSyncBuildDetail(_ detail: String) {
        runtimeOperationDetail = detail
    }

    func importLocalRuntime(id: String) {
        guard let candidate = localRuntimeCandidates.first(where: { $0.id == id }), runtimeOperationDetail == nil else { return }
        runtimeOperationDetail = "Copying and validating \(candidate.displayName) as an isolated Boreal runtime…"
        Task {
            do {
                if candidate.engine == .gamePortingToolkit {
                    _ = try await services.runtimeManager.importSelectedGPTKRuntime(from: candidate.appURL)
                } else {
                    _ = try await services.runtimeManager.importLocalRuntime(candidate)
                }
                runtimeOperationDetail = nil
                await refreshRuntimeStatuses()
                NotificationCenter.default.post(name: .borealRuntimeImportCompleted, object: nil)
            } catch {
                runtimeOperationDetail = nil
                runtimeDiscoveryState = .failed(runtimeCatalogDetails(error: error))
                present(
                    error,
                    title: candidate.engine == .gamePortingToolkit
                        ? String(localized: "Game Porting Toolkit couldn’t be imported")
                        : "Installed Wine couldn’t be imported",
                    stage: "Copying, validating, and smoke-testing the local runtime"
                )
            }
        }
    }

    /// Imports a user-selected Game Porting Toolkit app or Apple evaluation
    /// environment without coupling the runtime to a particular game. The
    /// compatibility modal only configures a game; runtime lifecycle belongs
    /// in Settings → Runtime.
    func importGPTKRuntime(from source: URL) {
        guard runtimeOperationDetail == nil else { return }
        runtimeOperationDetail = String(localized: "Validating and importing the selected Game Porting Toolkit runtime…")
        Task {
            let hasSecurityScope = source.startAccessingSecurityScopedResource()
            defer { if hasSecurityScope { source.stopAccessingSecurityScopedResource() } }
            do {
                _ = try await services.runtimeManager.importSelectedGPTKRuntime(from: source)
                runtimeOperationDetail = nil
                await refreshRuntimeStatuses()
                NotificationCenter.default.post(name: .borealRuntimeImportCompleted, object: nil)
            } catch {
                runtimeOperationDetail = nil
                runtimeDiscoveryState = .failed(runtimeCatalogDetails(error: error))
                present(
                    error,
                    title: String(localized: "Game Porting Toolkit couldn’t be imported"),
                    stage: String(localized: "Validating D3DMetal and preparing the isolated runtime")
                )
            }
        }
    }

    func importGPTKRuntime(from source: URL, for applicationID: UUID) {
        guard runtimeOperationDetail == nil,
              let index = applications.firstIndex(where: { $0.id == applicationID }),
              !applications[index].usesSharedSteamEnvironment,
              applications[index].status != .running,
              !applications[index].status.isBusy else { return }
        runtimeOperationDetail = String(localized: "Validating and importing the selected Game Porting Toolkit runtime…")
        Task {
            let hasSecurityScope = source.startAccessingSecurityScopedResource()
            defer { if hasSecurityScope { source.stopAccessingSecurityScopedResource() } }
            do {
                let runtime = try await services.runtimeManager.importSelectedGPTKRuntime(from: source)
                await refreshRuntimeStatuses()
                guard let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) else {
                    throw CancellationError()
                }
                let previousProfile = applications[currentIndex].resolvedCompatibilityProfile
                var profile = GameGraphicsProfiles.effectiveCompatibilityProfile(previousProfile, for: applications[currentIndex])
                profile.graphicsBackend = .d3dMetal
                profile.graphicsAPI = .directX12
                profile.runtimeIDOverride = runtime.id
                applications[currentIndex].compatibilityProfile = profile
                applications[currentIndex].lastResult = String(localized: "Imported GPTK runtime; rebuilding the game environment")
                runtimeOperationDetail = nil
                save()
                recreateStandaloneEnvironment(
                    applicationID,
                    profile: profile,
                    previousProfile: previousProfile,
                    engine: .gamePortingToolkit,
                    launchWhenReady: true
                )
            } catch {
                runtimeOperationDetail = nil
                present(
                    error,
                    title: String(localized: "Game Porting Toolkit couldn’t be imported"),
                    stage: String(localized: "Validating D3DMetal and preparing Dawnwalker's runtime")
                )
            }
        }
    }

    func renameRuntime(id: String, to requestedName: String) {
        guard let statusIndex = runtimeStatuses.firstIndex(where: {
            $0.id == id && $0.source == .installed
        }) else { return }
        let name = requestedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              name.count <= 80,
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            present(
                RuntimeManagerError.invalidRuntimeDisplayName,
                title: "Runtime couldn’t be renamed",
                stage: "Validating the custom runtime name"
            )
            return
        }

        runtimeDisplayNameOverrides[id] = name
        runtimeStatuses[statusIndex].name = name
        let status = runtimeStatuses[statusIndex]
        for index in environments.indices where environments[index].runtimeID == id {
            environments[index].runtime = runtimeDescription(
                name: name,
                engine: status.engine,
                wineVersion: status.wineVersion
            )
        }
        save()
    }

    func removeRuntime(id: String) {
        guard runtimeOperationDetail == nil else { return }
        guard let status = runtimeStatuses.first(where: {
            $0.id == id && $0.source == .installed
        }) else { return }

        let referencingEnvironments = environments.filter { $0.runtimeID == id }
        if !referencingEnvironments.isEmpty {
            present(
                RuntimeManagerError.runtimeInUse(
                    "Remove \(referencingEnvironments.count == 1 ? "the environment" : "the environments") using it first."
                ),
                title: "Runtime couldn’t be removed",
                stage: "Checking runtime dependencies"
            )
            return
        }
        let hasActiveSession = activeRuntimes.values.contains { $0.id == id }
            || applications.contains { application in
                activeSessions[application.id] != nil
                    && environments.first(where: { $0.id == application.environmentID })?.runtimeID == id
            }
        guard !hasActiveSession else {
            present(
                RuntimeManagerError.runtimeInUse("Stop the running game before removing it."),
                title: "Runtime couldn’t be removed",
                stage: "Checking active game sessions"
            )
            return
        }

        runtimeOperationDetail = "Removing \(status.name)…"
        Task {
            do {
                let installed = try await services.runtimeManager.installedRuntimes()
                guard let runtime = installed.first(where: { $0.id == id }) else {
                    throw RuntimeManagerError.runtimeLayoutNotFound
                }
                guard !environments.contains(where: { $0.runtimeID == id }) else {
                    throw RuntimeManagerError.runtimeInUse("Remove the environments using it first.")
                }
                guard !activeRuntimes.values.contains(where: { $0.id == id }) else {
                    throw RuntimeManagerError.runtimeInUse("Stop the running game before removing it.")
                }
                try await services.runtimeManager.remove(runtime)
                runtimeDisplayNameOverrides.removeValue(forKey: id)
                for index in applications.indices {
                    guard applications[index].compatibilityProfile?.runtimeIDOverride == id else { continue }
                    applications[index].compatibilityProfile?.runtimeIDOverride = nil
                    applications[index].lastResult = "Selected runtime removed; Boreal will choose a compatible runtime automatically"
                }
                runtimeOperationDetail = nil
                save()
                await refreshRuntimeStatuses()
            } catch {
                runtimeOperationDetail = nil
                present(
                    error,
                    title: "Runtime couldn’t be removed",
                    stage: "Removing the immutable runtime snapshot"
                )
            }
        }
    }

    func installGraphicsComponent(
        _ backend: WineGraphicsBackend,
        from source: URL,
        into runtimeID: String
    ) {
        guard runtimeOperationDetail == nil else { return }
        runtimeOperationDetail = "Validating and installing \(backend.displayName)…"
        Task {
            let hasSecurityScope = source.startAccessingSecurityScopedResource()
            defer { if hasSecurityScope { source.stopAccessingSecurityScopedResource() } }
            do {
                _ = try await services.runtimeManager.installGraphicsComponent(
                    backend, from: source, into: runtimeID
                )
                runtimeOperationDetail = nil
                await refreshRuntimeStatuses()
            } catch {
                runtimeOperationDetail = nil
                present(
                    error,
                    title: "\(backend.displayName) couldn’t be installed",
                    stage: "Validating and adding the graphics component to the selected runtime"
                )
            }
        }
    }

    func downloadGraphicsComponent(
        _ backend: WineGraphicsBackend,
        into runtimeID: String
    ) {
        guard runtimeOperationDetail == nil else { return }
        runtimeOperationDetail = "Finding the latest official \(backend.displayName) release…"
        Task {
            do {
                runtimeOperationDetail = "Downloading, verifying, and installing \(backend.displayName)…"
                _ = try await services.runtimeManager.downloadAndInstallGraphicsComponent(
                    backend, into: runtimeID
                )
                runtimeOperationDetail = nil
                await refreshRuntimeStatuses()
            } catch {
                runtimeOperationDetail = nil
                present(
                    error,
                    title: "\(backend.displayName) couldn’t be installed",
                    stage: "Finding and installing the latest official graphics component"
                )
            }
        }
    }

    func d3d11SelfTest(
        runtimeID: String,
        backend: WineGraphicsBackend,
        architecture: WindowsExecutableArchitecture
    ) async throws -> D3D11SelfTestResult {
        try await services.runtimeManager.d3d11SelfTest(
            runtimeID: runtimeID,
            backend: backend,
            architecture: architecture
        )
    }

    func installLegacyWrapper(
        _ wrapper: LegacyGraphicsWrapper,
        from source: URL,
        into runtimeID: String
    ) {
        guard runtimeOperationDetail == nil else { return }
        runtimeOperationDetail = "Validating and installing \(wrapper.displayName)…"
        Task {
            let hasSecurityScope = source.startAccessingSecurityScopedResource()
            defer { if hasSecurityScope { source.stopAccessingSecurityScopedResource() } }
            do {
                _ = try await services.runtimeManager.installLegacyWrapper(wrapper, from: source, into: runtimeID)
                runtimeOperationDetail = nil
                await refreshRuntimeStatuses()
            } catch {
                runtimeOperationDetail = nil
                present(
                    error,
                    title: "\(wrapper.displayName) couldn’t be installed",
                    stage: "Validating and adding the legacy graphics wrapper component"
                )
            }
        }
    }

    func downloadLegacyWrapper(
        _ wrapper: LegacyGraphicsWrapper,
        into runtimeID: String
    ) {
        guard runtimeOperationDetail == nil else { return }
        runtimeOperationDetail = "Finding the latest official \(wrapper.displayName) release…"
        Task {
            do {
                runtimeOperationDetail = "Downloading, verifying, and installing \(wrapper.displayName)…"
                _ = try await services.runtimeManager.downloadAndInstallLegacyWrapper(wrapper, into: runtimeID)
                runtimeOperationDetail = nil
                await refreshRuntimeStatuses()
            } catch {
                runtimeOperationDetail = nil
                present(
                    error,
                    title: "\(wrapper.displayName) couldn’t be installed",
                    stage: "Finding and installing the official legacy graphics wrapper"
                )
            }
        }
    }

    func installedUpscalingBridgeVersion(
        for application: WindowsApplication,
        bridge: TemporalUpscalingBridge
    ) async -> String? {
        guard bridge != .none,
              let environment = environment(id: application.environmentID),
              let runtime = try? await services.runtimeManager.installedRuntimes().first(where: { $0.id == environment.runtimeID }),
              let references = try? await services.runtimeManager.upscalingBridgeReferences(bridge) else {
            return nil
        }
        let version = "gptk-" + runtime.id
        return references.first(where: { $0.version == version })?.version
    }

    func temporalUpscalingInspector(for applicationID: UUID) async -> TemporalUpscalingInspectorSnapshot? {
        guard let application = applications.first(where: { $0.id == applicationID }),
              let environmentRecord = environment(id: application.environmentID),
              let managed = managedEnvironment(from: environmentRecord),
              let runtime = try? await services.runtimeManager.installedRuntimes().first(where: { $0.id == managed.runtimeID }) else {
            return nil
        }
        let gameRoot = temporalGameRoot(for: application)
        let executable = lastLaunchPlans[applicationID]?.processExecutablePath.map(URL.init(fileURLWithPath:))
            ?? URL(fileURLWithPath: application.executablePath)
        let game = await services.gameUpscalerAnalyzer.analyze(gameRoot: gameRoot, executable: executable)
        let profile = compatibilityProfile(for: application)
        let architecture = managed.configuration.resolvedPrefixArchitecture(runtimeSupportsWoW64: runtime.features?.supportsWoW64 == true)
        let gameProfile = application.storeProvider.flatMap { provider in
            application.storeExternalID.flatMap { GameGraphicsProfiles.profile(provider: provider, externalID: $0) }
        }
        let graphics = GraphicsBackendResolver.resolve(
            api: profile.graphicsAPI ?? .automatic,
            requestedBackend: profile.graphicsBackend,
            gameProfile: application.usesSharedSteamEnvironment ? nil : gameProfile,
            runtime: runtime,
            architecture: architecture,
            fallback: profile.graphicsFallback
        ).stack
        var temporalConfiguration = profile.temporalUpscaling
        if temporalConfiguration.mode == .automatic, profile.upscalingBridge == .ngxToMetalFX {
            temporalConfiguration.mode = .metalFXBridge
        }
        if temporalConfiguration.mode == .optiScaler,
           temporalConfiguration.optiScaler.proxyStrategy == .automatic,
           let preferredProxy = GameGraphicsProfiles.preferredOptiScalerProxy(
               provider: application.storeProvider,
               externalID: application.storeExternalID
           ) {
            temporalConfiguration.optiScaler.proxyStrategy = .named(preferredProxy)
        }
        if temporalConfiguration.mode == .optiScaler,
           temporalConfiguration.optiScaler.frameGeneration.hudHandling == .automatic,
           let preferredHUDHandling = GameGraphicsProfiles.preferredOptiScalerHUDHandling(
               provider: application.storeProvider,
               externalID: application.storeExternalID
           ) {
            temporalConfiguration.optiScaler.frameGeneration.hudHandling = preferredHUDHandling
        }
        if temporalConfiguration.mode == .optiScaler,
           temporalConfiguration.optiScaler.upscalerInput == .automatic,
           let preferredUpscalerInput = GameGraphicsProfiles.preferredOptiScalerUpscalerInput(
              provider: application.storeProvider,
              externalID: application.storeExternalID
           ) {
            temporalConfiguration.optiScaler.upscalerInput = preferredUpscalerInput
        }
        if temporalConfiguration.mode == .optiScaler,
           temporalConfiguration.optiScaler.preserveSwapChain == nil,
           let preferredPreserveSwapChain = GameGraphicsProfiles.preferredOptiScalerPreserveSwapChain(
               provider: application.storeProvider,
               externalID: application.storeExternalID
           ) {
            temporalConfiguration.optiScaler.preserveSwapChain = preferredPreserveSwapChain
        }
        if temporalConfiguration.mode == .optiScaler,
           temporalConfiguration.optiScaler.skipResizeBuffers == nil,
           let preferredSkipResizeBuffers = GameGraphicsProfiles.preferredOptiScalerSkipResizeBuffers(
               provider: application.storeProvider,
               externalID: application.storeExternalID
           ) {
            temporalConfiguration.optiScaler.skipResizeBuffers = preferredSkipResizeBuffers
        }
        let dlsstweaks = await services.dlsstweaksManager.installedReference()
        let optiScaler = await services.optiScalerManager.installedReference(
            version: temporalConfiguration.optiScaler.componentVersion
        )
        let optiPatcherAvailable = GameLaunchCompatibility.supportsDLSSUnlocker(for: application)
            && optiScaler?.requiredFiles.contains {
                $0.caseInsensitiveCompare("plugins/OptiPatcher.asi") == .orderedSame
            } == true
        let dlsstweaksCapabilities: DLSSTweaksCapabilities? = if let dlsstweaks {
            // The manager exposes only controls declared by this exact
            // component version; no release-wide assumptions are made here.
            await services.dlsstweaksManager.capabilities(for: dlsstweaks)
        } else {
            nil
        }
        let metalFX = await Task.detached(priority: .utility) {
            MetalFXBridgeAnalyzer.inspect(runtime: runtime)
        }.value
        let managedDLSSRuntime = await services.dlssRuntimeManager.installedReference()
        let plan = await services.temporalUpscalingResolver.resolve(
            game: game,
            runtime: runtime,
            graphicsStack: graphics,
            configuration: temporalConfiguration,
            metalFX: metalFX,
            dlsstweaks: dlsstweaks,
            optiScaler: optiScaler,
            applicationID: applicationID,
            graphicsAPI: profile.graphicsAPI ?? GraphicsAPIDetector.detect(executable: executable) ?? .automatic,
            executableArchitecture: WindowsExecutableArchitecture.inspect(executable),
            optiPatcherAvailable: optiPatcherAvailable
        )
        let graphicsExecutable = OptiScalerProxyResolver.resolveExecutable(
            gameRoot: gameRoot,
            preferred: executable
        )
        let optiScalerProxy = OptiScalerProxyResolver.inspect(
            gameExecutable: graphicsExecutable,
            strategy: temporalConfiguration.optiScaler.proxyStrategy
        )
        let dlssRuntime = await services.dlssRuntimeManager.detect(in: gameRoot)
        let ngxIndicator = await services.environmentManager.ngxDebugIndicatorState(in: managed, runtime: runtime)
        return TemporalUpscalingInspectorSnapshot(
            game: game,
            dlssRuntime: dlssRuntime,
            dlssRuntimeStatus: TemporalComponentStatus(installation: dlssRuntime),
            managedDLSSRuntime: TemporalComponentStatus(reference: managedDLSSRuntime),
            dlsstweaks: TemporalComponentStatus(reference: dlsstweaks),
            dlsstweaksCapabilities: dlsstweaksCapabilities,
            optiScaler: TemporalComponentStatus(reference: optiScaler),
            optiScalerProxy: optiScalerProxy,
            metalFX: metalFX,
            temporalPlan: plan,
            graphicsStack: graphics,
            runtimeDescription: runtimeDescription(for: runtime),
            ngxDebugIndicator: ngxIndicator
        )
    }

    private func temporalGameRoot(for application: WindowsApplication) -> URL {
        if let path = lastLaunchPlans[application.id]?.processExecutablePath {
            return URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL
        }
        if let reference = application.storeReference,
           let game = storeGames.first(where: { $0.storeReference == reference }),
           let installPath = installedLocation(for: game) {
            return installPath.standardizedFileURL
        }
        return URL(fileURLWithPath: application.executablePath).deletingLastPathComponent().standardizedFileURL
    }

    func importTemporalComponent(
        _ component: TemporalComponentID,
        from source: URL,
        version requestedVersion: String? = nil,
        for applicationID: UUID
    ) async {
        guard let application = applications.first(where: { $0.id == applicationID }),
              application.status != .running,
              !application.status.isBusy,
              runtimeOperationDetail == nil else { return }
        let version = requestedVersion ?? source.lastPathComponent
        guard !version.isEmpty else { return }
        let scope = source.startAccessingSecurityScopedResource()
        defer { if scope { source.stopAccessingSecurityScopedResource() } }
        runtimeOperationDetail = "Importing \(component.displayName)…"
        do {
            let reference: TemporalComponentReference
            switch component {
            case .dlsstweaks:
                reference = try await services.dlsstweaksManager.install(from: source, version: version, licenseMetadata: "User-imported; redistribution not assumed")
            case .optiScaler:
                reference = try await services.optiScalerManager.install(from: source, version: version, licenseMetadata: "User-imported; redistribution not assumed")
            case .dlssRuntime:
                reference = try await services.dlssRuntimeManager.install(from: source, version: version, licenseMetadata: "User-imported; redistribution not assumed")
            }
            runtimeOperationDetail = nil
            if component == .optiScaler {
                await injectOptiScaler(reference: reference, for: applicationID)
            } else if let index = applications.firstIndex(where: { $0.id == applicationID }) {
                applications[index].lastResult = "\(component.displayName) \(reference.version) imported into ComponentStore"
                applications[index].lastErrorDetail = nil
                save()
            }
        } catch {
            runtimeOperationDetail = nil
            present(error, title: "\(component.displayName) couldn’t be imported", stage: "Validating and storing the immutable temporal component")
        }
    }

    func installManagedDLSSRuntime(for applicationID: UUID) async {
        guard let application = applications.first(where: { $0.id == applicationID }),
              application.status != .running,
              !application.status.isBusy,
              let reference = await services.dlssRuntimeManager.installedReference() else { return }
        let gameRoot = temporalGameRoot(for: application)
        let executable = lastLaunchPlans[applicationID]?.processExecutablePath.map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: application.executablePath)
        do {
            let installation = try await services.dlssRuntimeManager.installManagedVersion(
                reference,
                in: gameRoot,
                applicationID: applicationID,
                targetArchitecture: WindowsExecutableArchitecture.inspect(executable)
            )
            if let index = applications.firstIndex(where: { $0.id == applicationID }) {
                applications[index].lastResult = "DLSS runtime \(reference.version) installed; original backup retained"
                applications[index].lastErrorDetail = "Active SHA-256: \(installation.activeSHA256)"
                save()
            }
        } catch {
            present(error, title: "DLSS runtime couldn’t be installed", stage: "Backing up the original DLL and applying the validated managed runtime")
        }
    }

    func restoreManagedDLSSRuntime(for applicationID: UUID) async {
        guard let application = applications.first(where: { $0.id == applicationID }),
              application.status != .running,
              !application.status.isBusy else { return }
        do {
            let installation = try await services.dlssRuntimeManager.removeManagedOverride(in: temporalGameRoot(for: application))
            if let index = applications.firstIndex(where: { $0.id == applicationID }) {
                applications[index].lastResult = "Original DLSS runtime restored"
                applications[index].lastErrorDetail = "Restored SHA-256: \(installation.activeSHA256)"
                save()
            }
        } catch {
            present(error, title: "Original DLSS runtime couldn’t be restored", stage: "Validating the managed file and restoring the protected backup")
        }
    }

    func injectOptiScaler(for applicationID: UUID, confirmUnknownPolicy: Bool = true) async {
        guard let reference = await services.optiScalerManager.installedReference() else { return }
        await injectOptiScaler(
            reference: reference,
            for: applicationID,
            confirmUnknownPolicy: confirmUnknownPolicy
        )
    }

    private func injectOptiScaler(
        reference: TemporalComponentReference,
        for applicationID: UUID,
        confirmUnknownPolicy: Bool = true
    ) async {
        guard let application = applications.first(where: { $0.id == applicationID }),
              application.status != .running,
              !application.status.isBusy else { return }
        runtimeOperationDetail = "Backing up game files and installing OptiScaler next to the game executable…"
        defer { runtimeOperationDetail = nil }
        let requestedGameRoot = temporalGameRoot(for: application)
        let requestedExecutable = lastLaunchPlans[applicationID]?.processExecutablePath.map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: application.executablePath)
        let executable = OptiScalerProxyResolver.resolveExecutable(
            gameRoot: requestedGameRoot,
            preferred: requestedExecutable
        )
        let gameRoot = executable.deletingLastPathComponent().standardizedFileURL
        // Explicit reinstall/reconfigure is the user-visible "Try again"
        // action after crash-loop protection has disabled this game.
        OptiScalerRecoveryManager.reset(gameRoot: gameRoot)
        let game = await services.gameUpscalerAnalyzer.analyze(gameRoot: gameRoot, executable: executable)
        let profile = compatibilityProfile(for: application)
        var configuration = profile.temporalUpscaling.optiScaler
        configuration.enabled = true
        configuration.componentVersion = reference.version
        if configuration.proxyStrategy == .automatic,
           let preferredProxy = GameGraphicsProfiles.preferredOptiScalerProxy(
               provider: application.storeProvider,
               externalID: application.storeExternalID
           ) {
            configuration.proxyStrategy = .named(preferredProxy)
        }
        if configuration.frameGeneration.hudHandling == .automatic,
           let preferredHUDHandling = GameGraphicsProfiles.preferredOptiScalerHUDHandling(
               provider: application.storeProvider,
               externalID: application.storeExternalID
           ) {
            configuration.frameGeneration.hudHandling = preferredHUDHandling
        }
        if configuration.upscalerInput == .automatic,
           let preferredUpscalerInput = GameGraphicsProfiles.preferredOptiScalerUpscalerInput(
               provider: application.storeProvider,
               externalID: application.storeExternalID
           ) {
            configuration.upscalerInput = preferredUpscalerInput
        }
        if configuration.preserveSwapChain == nil,
           let preferredPreserveSwapChain = GameGraphicsProfiles.preferredOptiScalerPreserveSwapChain(
               provider: application.storeProvider,
               externalID: application.storeExternalID
           ) {
            configuration.preserveSwapChain = preferredPreserveSwapChain
        }
        if configuration.skipResizeBuffers == nil,
           let preferredSkipResizeBuffers = GameGraphicsProfiles.preferredOptiScalerSkipResizeBuffers(
               provider: application.storeProvider,
               externalID: application.storeExternalID
           ) {
            configuration.skipResizeBuffers = preferredSkipResizeBuffers
        }
        do {
            let receipt = try await services.optiScalerManager.inject(
                reference: reference,
                configuration: configuration,
                gameRoot: gameRoot,
                gameExecutable: executable,
                applicationID: applicationID,
                targetArchitecture: WindowsExecutableArchitecture.inspect(executable),
                antiCheat: game.antiCheat,
                confirmUnknownInjectionPolicy: confirmUnknownPolicy
            )
            if let index = applications.firstIndex(where: { $0.id == applicationID }) {
                configuration.proxyStrategy = receipt.proxyName.map(ProxyDLLStrategy.named) ?? configuration.proxyStrategy
                applications[index].compatibilityProfile?.temporalUpscaling.mode = .optiScaler
                applications[index].compatibilityProfile?.temporalUpscaling.optiScaler = configuration
                applications[index].lastResult = "OptiScaler \(reference.version) injected with receipt \(receipt.id.uuidString.prefix(8))"
                applications[index].lastErrorDetail = nil
                save()
            }
        } catch {
            present(error, title: "OptiScaler couldn’t be injected", stage: "Backing up game files and applying the managed DLL transaction")
        }
    }

    func removeOptiScalerFromGame(for applicationID: UUID) async {
        guard let application = applications.first(where: { $0.id == applicationID }),
              application.status != .running,
              !application.status.isBusy else { return }
        let requestedGameRoot = temporalGameRoot(for: application)
        let requestedExecutable = lastLaunchPlans[applicationID]?.processExecutablePath.map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: application.executablePath)
        let executable = OptiScalerProxyResolver.resolveExecutable(
            gameRoot: requestedGameRoot,
            preferred: requestedExecutable
        )
        let gameRoot = executable.deletingLastPathComponent().standardizedFileURL
        do {
            let restored = try await services.optiScalerManager.restoreManagedInstallations(gameRoot: gameRoot)
            OptiScalerRecoveryManager.reset(gameRoot: gameRoot)
            if let index = applications.firstIndex(where: { $0.id == applicationID }) {
                applications[index].compatibilityProfile?.temporalUpscaling.optiScaler.enabled = false
                applications[index].compatibilityProfile?.temporalUpscaling.optiScaler.componentVersion = nil
                applications[index].compatibilityProfile?.temporalUpscaling.optiScaler.proxyStrategy = .automatic
                applications[index].compatibilityProfile?.temporalUpscaling.optiScaler.frameGeneration.mode = .disabled
                if applications[index].compatibilityProfile?.temporalUpscaling.mode == .optiScaler {
                    applications[index].compatibilityProfile?.temporalUpscaling.mode = .automatic
                }
                applications[index].lastResult = restored
                    ? "OptiScaler was removed from the game and the original files were restored"
                    : "OptiScaler was already absent from the game"
                applications[index].lastErrorDetail = nil
                save()
            }
        } catch {
            present(error, title: "OptiScaler couldn’t be removed", stage: "Restoring the protected original game files")
        }
    }

    func injectDLSSTweaks(for applicationID: UUID, confirmUnknownPolicy: Bool = true) async {
        guard let application = applications.first(where: { $0.id == applicationID }),
              application.status != .running,
              !application.status.isBusy,
              let reference = await services.dlsstweaksManager.installedReference() else { return }
        let gameRoot = temporalGameRoot(for: application)
        let executable = lastLaunchPlans[applicationID]?.processExecutablePath.map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: application.executablePath)
        let game = await services.gameUpscalerAnalyzer.analyze(gameRoot: gameRoot, executable: executable)
        guard game.dlss?.detected == true else {
            present(
                CocoaError(.featureUnsupported),
                title: "DLSSTweaks couldn’t be injected",
                stage: "A native DLSS interface was not detected in the game files"
            )
            return
        }
        do {
            let receipt = try await services.dlsstweaksManager.inject(
                reference: reference,
                gameRoot: gameRoot,
                applicationID: applicationID,
                targetArchitecture: WindowsExecutableArchitecture.inspect(executable),
                antiCheat: game.antiCheat,
                confirmUnknownInjectionPolicy: confirmUnknownPolicy
            )
            if let index = applications.firstIndex(where: { $0.id == applicationID }) {
                applications[index].compatibilityProfile?.temporalUpscaling.mode = .dlsstweaks
                applications[index].compatibilityProfile?.temporalUpscaling.dlsstweaks.enabled = true
                applications[index].lastResult = "DLSSTweaks \(reference.version) injected with receipt \(receipt.id.uuidString.prefix(8))"
                applications[index].lastErrorDetail = nil
                save()
            }
        } catch {
            present(error, title: "DLSSTweaks couldn’t be injected", stage: "Backing up game files and applying the declared DLL transaction")
        }
    }

    func setNGXDebugIndicator(_ enabled: Bool, for applicationID: UUID) async {
        guard let application = applications.first(where: { $0.id == applicationID }),
              let environmentRecord = environment(id: application.environmentID),
              let managed = managedEnvironment(from: environmentRecord),
              let runtime = try? await runtime(for: environmentRecord) else { return }
        do {
            let receipt = try await services.environmentManager.setNGXDebugIndicator(enabled, in: managed, runtime: runtime)
            let receiptURL = managed.rootURL.appending(path: "ngx-indicator-receipt.json")
            try TemporalComponentSecurity.makeEncoder().encode(receipt).write(to: receiptURL, options: .atomic)
        } catch {
            present(error, title: "NGX debug indicator couldn’t be changed", stage: "Updating the selected Wine prefix registry")
        }
    }

    func restoreNGXDebugIndicator(for applicationID: UUID) async {
        guard let application = applications.first(where: { $0.id == applicationID }),
              let environmentRecord = environment(id: application.environmentID),
              let managed = managedEnvironment(from: environmentRecord),
              let runtime = try? await runtime(for: environmentRecord) else { return }
        let receiptURL = managed.rootURL.appending(path: "ngx-indicator-receipt.json")
        guard let data = try? Data(contentsOf: receiptURL),
              let receipt = try? TemporalComponentSecurity.makeDecoder().decode(NGXDebugIndicatorReceipt.self, from: data) else { return }
        do {
            try await services.environmentManager.restoreNGXDebugIndicator(receipt, in: managed, runtime: runtime)
            try? FileManager.default.removeItem(at: receiptURL)
        } catch {
            present(error, title: "NGX debug indicator couldn’t be restored", stage: "Restoring the previous Wine prefix registry value")
        }
    }

    /// Copies a bridge into Boreal's immutable component store. The selected
    /// game profile is intentionally not changed here; the user chooses the
    /// bridge in the configurator and saves that choice explicitly.
    func installUpscalingBridge(
        _ bridge: TemporalUpscalingBridge,
        for applicationID: UUID
    ) async {
        guard bridge != .none,
              runtimeOperationDetail == nil,
              let application = applications.first(where: { $0.id == applicationID }),
              application.status != .running,
              !application.status.isBusy,
              let environmentRecord = environment(id: application.environmentID),
              let runtimeID = environmentRecord.runtimeID else { return }
        let bridgeName = bridge == .ngxToMetalFX ? String(localized: "NGX → MetalFX") : String(localized: "Disabled")
        runtimeOperationDetail = String(localized: "Installing \(bridgeName) from the selected Game Porting Toolkit runtime…")
        do {
            _ = try await services.runtimeManager.installUpscalingBridge(
                bridge,
                fromRuntimeID: runtimeID
            )
            runtimeOperationDetail = nil
            if let index = applications.firstIndex(where: { $0.id == applicationID }) {
                applications[index].lastResult = String(localized: "\(bridgeName) installed")
                applications[index].lastErrorDetail = nil
                save()
            }
        } catch {
            runtimeOperationDetail = nil
            present(
                error,
                title: String(localized: "\(bridgeName) couldn’t be installed"),
                stage: String(localized: "Copying and validating the immutable temporal upscaling bridge")
            )
        }
    }

    func retry(_ id: UUID) {
        guard let index = applications.firstIndex(where: { $0.id == id }) else { return }
        applications[index].status = .ready
        toggleRunning(id)
    }

    private func updateInstallation(_ stage: InstallationStage) {
        if let previous = installation.stage { installation.completedStages.insert(previous) }
        installation.stage = stage
    }

    private func storeOperationKey(for game: StoreLibraryGame) -> String {
        "\(game.provider.rawValue)::\(game.externalID)"
    }

    func defaultGameInstallationRoot(for provider: GameLibraryProvider) -> URL {
        gameInstallationBaseRoot
            .appending(path: provider == .epic ? "Epic" : provider.rawValue, directoryHint: .isDirectory)
    }

    var gameInstallationBaseRoot: URL {
        if let path = UserDefaults.standard.string(forKey: Self.gameInstallationRootDefaultsKey),
           !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        return storageURL.deletingLastPathComponent()
            .appending(path: "Games", directoryHint: .isDirectory)
    }

    nonisolated static func gameInstallationDestinationIsAvailable(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        let components = standardized.pathComponents
        if components.count >= 3, components[1] == "Volumes" {
            let volumeRoot = URL(fileURLWithPath: "/Volumes", isDirectory: true)
                .appending(path: components[2], directoryHint: .isDirectory)
            guard FileManager.default.fileExists(atPath: volumeRoot.path) else { return false }
        }

        var candidate = standardized
        while !FileManager.default.fileExists(atPath: candidate.path), candidate.path != "/" {
            candidate.deleteLastPathComponent()
        }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
            && FileManager.default.isWritableFile(atPath: candidate.path)
    }

    var gamesNeedingRelocation: [StoreLibraryGame] {
        storeGames.filter { game in
            guard installation(for: game)?.state == .installed,
                  [.epic, .gog].contains(game.provider),
                  let path = installedLocation(for: game)?.path else { return false }
            let destination = defaultGameInstallationRoot(for: game.provider).standardizedFileURL.path
            let installed = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
            return installed != destination && !installed.hasPrefix(destination + "/")
        }
    }

    func moveInstalledGamesToPreferredLocation() {
        guard gameRelocationProgress == nil else { return }
        let games = gamesNeedingRelocation
        guard !games.isEmpty else { return }
        let references = Set(games.map(\.storeReference))
        let busyApplication = applications.contains {
            guard let provider = $0.storeProvider, let externalID = $0.storeExternalID else { return false }
            return references.contains(StoreReference(provider: provider, externalID: externalID))
                && ($0.status == .running || $0.status.isBusy)
        }
        let busyDownload = games.contains { storeGameOperations[storeOperationKey(for: $0)] != nil }
        guard !busyApplication, !busyDownload else {
            presentedIssue = BorealIssue(
                title: "Games are currently in use",
                stage: "Preparing to move installed games.",
                recovery: "Close the affected games and wait for their downloads or updates to finish, then try again.",
                technicalDetails: "Affected games: \(games.map(\.name).joined(separator: ", "))"
            )
            return
        }
        let roots = Set(games.map { defaultGameInstallationRoot(for: $0.provider) })
        guard roots.allSatisfy(Self.gameInstallationDestinationIsAvailable) else {
            presentedIssue = BorealIssue(
                title: "The new game location is unavailable",
                stage: "Preparing to move installed games.",
                recovery: "Connect the selected disk or choose another location.",
                technicalDetails: gameInstallationBaseRoot.path
            )
            return
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                for (offset, game) in games.enumerated() {
                    gameRelocationProgress = "Moving \(game.name) (\(offset + 1) of \(games.count))…"
                    try await moveInstalledGame(game)
                }
                gameRelocationProgress = nil
                SoundService.shared.play(.confirmation)
            } catch {
                gameRelocationProgress = nil
                present(error, title: "Games couldn’t be moved", stage: "Moving installed games to the new location")
            }
        }
    }

    private func moveInstalledGame(_ game: StoreLibraryGame) async throws {
        guard storeGames.contains(where: { $0.id == game.id }),
              installation(for: game)?.state == .installed,
              let oldPath = installedLocation(for: game)?.path else { return }
        let oldURL = URL(fileURLWithPath: oldPath, isDirectory: true).standardizedFileURL
        let newURL: URL
        switch game.provider {
        case .epic:
            newURL = try await services.epicLibrary.moveInstallation(
                appID: game.externalID,
                destinationRoot: defaultGameInstallationRoot(for: .epic)
            )
        case .gog:
            let root = defaultGameInstallationRoot(for: .gog)
            newURL = try await Task.detached(priority: .utility) {
                try Self.moveGOGInstallation(game, from: oldURL, destinationRoot: root)
            }.value
        default:
            return
        }
        guard let index = storeGames.firstIndex(where: { $0.id == game.id }) else { return }
        replaceInstallationPath(from: oldURL, to: newURL, gameIndex: index)
        save()
        refreshGameDiskStorage(for: storeGames[index])
    }

    nonisolated private static func moveGOGInstallation(
        _ game: StoreLibraryGame,
        from installationURL: URL,
        destinationRoot root: URL
    ) throws -> URL {
        var container = installationURL
        while container.path != "/", container.lastPathComponent != game.externalID {
            container.deleteLastPathComponent()
        }
        if container.lastPathComponent != game.externalID { container = installationURL }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let destination = root.appending(path: game.externalID, directoryHint: .isDirectory)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        let staging = root.appending(path: ".moving-\(game.id.uuidString)", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: container, to: staging)
        do {
            try FileManager.default.moveItem(at: staging, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        // The complete copy is already published. If deleting the source fails,
        // keep both copies rather than risking the only valid installation.
        try? FileManager.default.removeItem(at: container)
        let relativeSuffix = installationURL.path.dropFirst(container.path.count)
        return URL(fileURLWithPath: destination.path + relativeSuffix, isDirectory: true)
    }

    private func replaceInstallationPath(from oldURL: URL, to newURL: URL, gameIndex: Int) {
        let oldPath = oldURL.path
        let newPath = newURL.path
        storeGames[gameIndex].installPath = newPath
        storeGames[gameIndex].storageBytes = GameStorage.allocatedSize(of: newURL)
        recordInstallation(
            for: storeGames[gameIndex],
            location: newURL,
            platform: installedPlatform(for: storeGames[gameIndex]) ?? .windows
        )
        for index in applications.indices {
            guard applications[index].storeProvider == storeGames[gameIndex].provider,
                  applications[index].storeExternalID == storeGames[gameIndex].externalID else { continue }
            if applications[index].executablePath == oldPath || applications[index].executablePath.hasPrefix(oldPath + "/") {
                applications[index].executablePath = newPath + applications[index].executablePath.dropFirst(oldPath.count)
            }
        }
    }

    private func updateStoreDownload(_ progress: StoreGameOperationProgress, key: String, token: UUID) {
        guard storeOperationTokens[key] == token else { return }
        var progress = progress
        let previousProgress = storeGameOperations[key]?.progress ?? storeDownloadRecords[key]?.lastProgress
        let knownTotal = storeGames.first(where: { storeOperationKey(for: $0) == key })?.sizeEstimate?.downloadBytes
        if progress.totalBytes == nil {
            progress.totalBytes = previousProgress?.totalBytes ?? knownTotal
        }
        if progress.total == nil, let totalBytes = progress.totalBytes {
            progress.total = StoreGameOperationProgress.byteCountString(totalBytes)
        }
        if progress.fractionCompleted == nil {
            progress.fractionCompleted = previousProgress?.fractionCompleted
        }
        if progress.estimatedTimeRemaining == nil,
           progress.phase == previousProgress?.phase {
            progress.estimatedTimeRemaining = previousProgress?.estimatedTimeRemaining
        }
        if progress.networkBytesPerSecond == nil,
           progress.phase == previousProgress?.phase {
            progress.networkBytesPerSecond = previousProgress?.networkBytesPerSecond
        }
        if progress.diskBytesPerSecond == nil,
           progress.phase == previousProgress?.phase {
            progress.diskBytesPerSecond = previousProgress?.diskBytesPerSecond
        }
        if progress.transferredBytes == nil,
           let fraction = progress.fractionCompleted,
           let totalBytes = progress.totalBytes {
            progress.transferredBytes = Int64((Double(totalBytes) * min(max(fraction, 0), 1)).rounded())
        }
        if progress.transferredBytes == nil {
            progress.transferredBytes = previousProgress?.transferredBytes
        }
        if progress.transferred == nil, let transferredBytes = progress.transferredBytes {
            progress.transferred = StoreGameOperationProgress.byteCountString(transferredBytes)
        }
        if var record = storeDownloadRecords[key] {
            if let startedAt = record.lastProgress?.startedAt { progress.startedAt = startedAt }
            record.status = .downloading
            record.lastProgress = progress
            record.lastError = nil
            record.updatedAt = .now
            var samples = record.samples ?? []
            if progress.networkBytesPerSecond != nil || progress.diskBytesPerSecond != nil,
               samples.last.map({ Date.now.timeIntervalSince($0.timestamp) >= 1 }) != false {
                samples.append(StoreDownloadSample(
                    timestamp: .now,
                    networkBytesPerSecond: progress.networkBytesPerSecond,
                    diskBytesPerSecond: progress.diskBytesPerSecond
                ))
                if samples.count > 120 {
                    samples.removeFirst(samples.count - 120)
                }
                record.samples = samples
            }
            storeDownloadRecords[key] = record
            let now = Date()
            if lastDownloadRecordSave[key].map({ now.timeIntervalSince($0) >= 2 }) != false {
                lastDownloadRecordSave[key] = now
                save()
            }
        }
        storeGameOperations[key] = .installing(progress)
    }

    private func initialDownloadProgress(message: String, game: StoreLibraryGame) -> StoreGameOperationProgress {
        var progress = StoreGameOperationProgress(message: message, fractionCompleted: nil)
        if let totalBytes = game.sizeEstimate?.downloadBytes {
            progress.totalBytes = totalBytes
            progress.total = StoreGameOperationProgress.byteCountString(totalBytes)
        }
        return progress
    }

    private func updateSteamPreparation(_ stage: InstallationStage, key: String, token: UUID) {
        guard storeOperationTokens[key] == token else { return }
        let stages = InstallationStage.allCases
        let index = stages.firstIndex(of: stage) ?? 0
        let fraction = Double(index) / Double(max(stages.count, 1))
        updateStoreDownload(StoreGameOperationProgress(
            message: stage.userMessage,
            fractionCompleted: fraction,
            phase: .installing
        ), key: key, token: token)
    }

    private func updateEnvironmentPreparation(_ message: String, fraction: Double, key: String, token: UUID) {
        guard storeOperationTokens[key] == token else { return }
        storeGameOperations[key] = .preparingEnvironment(StoreGameOperationProgress(
            message: message,
            fractionCompleted: fraction
        ))
    }

    private func finishCancelledStoreOperation(key: String, token: UUID) {
        guard storeOperationTokens[key] == token else { return }
        storeOperationTasks[key] = nil
        storeOperationTokens[key] = nil
        storeGameOperations[key] = nil
    }

    private func preserveDiagnosticsAndRemoveFailedEnvironment(
        _ environment: ManagedBorealEnvironment?
    ) async -> EnvironmentFailureDiagnostics? {
        guard let environment else { return nil }
        let diagnostics = await services.environmentManager.preserveFailureDiagnostics(environment)
        try? await services.environmentManager.remove(environment)
        return diagnostics
    }

    private func present(
        _ error: Error,
        title: String,
        stage: String,
        retryApplicationID: UUID? = nil,
        diagnostics: EnvironmentFailureDiagnostics? = nil
    ) {
        SoundService.shared.play(.error)
        presentedIssue = BorealIssue(
            title: title,
            stage: stage,
            recovery: "Try again. If the problem continues, open Details for technical information.",
            technicalDetails: SecretRedactor.redact(diagnostics?.technicalDetails(for: error) ?? error.localizedDescription),
            retryApplicationID: retryApplicationID
        )
    }
}
