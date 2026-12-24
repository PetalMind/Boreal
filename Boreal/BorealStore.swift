import AppKit
import Foundation
import Observation
import os

@MainActor
@Observable
final class BorealStore {
    struct GOGAdditionalContentInstallTarget: Sendable {
        let appID: String
        let gameName: String
        let installationRoot: URL
    }

    struct ActivePlaySession {
        var sessionID: UUID
        var checkpointInstant: ContinuousClock.Instant
    }
    struct PersistedState: Codable {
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
    var installations: [GameInstallation] = []
    /// Runtime/process state is separate from installation state. It is
    /// derived from the launch coordinator and environment monitor rather
    /// than persisted as part of catalog metadata.
    var executionStates: [UUID: ExecutionState] = [:]
    var favoriteKeys: Set<String> = []
    var hiddenLibraryKeys: Set<String> = []
    var librarySyncState: LibrarySyncState = .idle
    /// Each provider owns its own synchronization lifecycle. The legacy
    /// `librarySyncState` remains as an aggregate for existing UI callers.
    var librarySyncStates: [GameLibraryProvider: LibrarySyncState] = [:]
    var epicConnectionState: EpicConnectionState = .checking
    var gogConnectionState: GOGConnectionState = .checking
    var storeGameOperations: [String: StoreGameOperationState] = [:]
    var gogAdditionalContentDownloads: [String: GOGAdditionalContentDownloadState] = [:]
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
    var discoverySearchState: AppleGamingWikiDiscoveryState = .idle
    var discoverySearchResults: [AppleGamingWikiGame] = []
    var discoverySearchQuery = ""
    var discoveryProducerResults: [AppleGamingWikiGame] = []
    var discoveryProducerSearchState: AppleGamingWikiDiscoveryState = .idle
    var discoveryProducerQuery = ""
    var savedDiscoveryGames: [AppleGamingWikiGame] = []
    let discoveryMetadataGate = StoreSizeEstimateGate(limit: 4)
    let discoveryPriceGate = StoreSizeEstimateGate(limit: 4)
    var discoveryCatalog: AppleGamingWikiCatalog?
    var discoveryCatalogRevision = 0
    var discoveryState: AppleGamingWikiDiscoveryState = .idle
    var discoveryPaginationState: AppleGamingWikiDiscoveryState = .idle
    var discoveryMetadata: [String: DiscoveryGameMetadata] = [:]
    var discoveryPriceSummaries: [String: DiscoveryPriceSummary] = [:]
    var discoveryPriceIssues: [String: DiscoveryPriceIssue] = [:]
    var discoveryReviews: [String: [ITADReview]] = [:]
    var discoveryGOGRevivedAvailability: [String: GOGRevivedAvailability] = [:]
    var environmentDependencyStatuses: [UUID: [RuntimeDependencyStatus]] = [:]
    var gameDiskReports: [UUID: GameDiskStorageReport] = [:]
    var diskStorageOperationIDs: Set<UUID> = []
    var gameRelocationProgress: String?
    var automaticStorageMaintenanceSummary = "Automatic cleanup has not run yet."
    /// Per-game mod profiles are stored outside the Library database because
    /// they own staged files and deployment receipts, not library metadata.
    var modStates: [UUID: ModGameState] = [:]
    var modHealth: [UUID: ModDeploymentHealth] = [:]
    var modOperationGameIDs: Set<UUID> = []
    var modOperationMessages: [UUID: String] = [:]
    var modLibraryLoadingGameIDs: Set<UUID> = []
    var gtaIVXLiveLessStatuses: [UUID: GTAIVXLiveLessStatus] = [:]
    let storageURL: URL
    let storageLayout: BorealStorageLayout
    let libraryRepository: LibraryRepository
    let usesLayeredStorage: Bool
    /// Cleared when saving would replace library data this build can't read.
    var canPersistLibrary = true
    /// Cleanup trusts the library to know what is in use, so it only runs
    /// after everything in it could be read.
    var libraryLoadedCompletely = true
    @ObservationIgnored var persistenceTask: Task<Void, Never>?
    @ObservationIgnored var persistenceRevision = 0
    @ObservationIgnored private var storeGameIndexes: [String: Int] = [:]
    // Views ask for these facts dozens of times in one update.
    @ObservationIgnored let steamClientPresence = ExpiringCache<Bool, Bool>(lifetime: 3)
    @ObservationIgnored let steamGameDirectories = ExpiringCache<String, URL?>(lifetime: 3)
    @ObservationIgnored let externalGameLocations = ExpiringCache<GameInstallation, URL>(lifetime: 3)
    @ObservationIgnored let modSupport = ExpiringCache<String, Bool>(lifetime: 3)
    let services: BorealServices
    let modManager: ModManager
    let gtaModManager: GTASAModManager
    let gtaIVXLiveLessInstaller: GTAIVXLiveLessInstaller
    let gtaDefinitiveEditionModManager: GTASADefinitiveEditionModManager
    let dragonAgeOriginsModManager: DragonAgeOriginsModManager
    let witcher2ModManager: Witcher2ModManager
    let witcher3ModManager: WitcherModManager
    let graphicsCompatibilityManager = GraphicsCompatibilityManager()
    let frameGenerationLogger = Logger(subsystem: "STDMSolution.Boreal", category: "FrameGenerationLaunch")
    var activeSessions: [UUID: WindowsProcessSession] = [:]
    /// Developer-mode diagnostics: the last immutable plan prepared for each
    /// application. It is not used as a mutable process command afterward.
    var lastLaunchPlans: [UUID: LaunchPlan] = [:]
    var performanceLogURLs: [UUID: URL] = [:]
    var performanceProcessIDs: [UUID: [Int32]] = [:]
    var performanceProcessTasks: [UUID: Task<Void, Never>] = [:]
    var observedGameProcesses: Set<UUID> = []
    var activeEnvironments: [UUID: ManagedBorealEnvironment] = [:]
    var activeRuntimes: [UUID: InstalledRuntime] = [:]
    var requestedStops: Set<UUID> = []
    var unexpectedLauncherFailures: Set<UUID> = []
    var automaticRendererFallbacksPending: Set<UUID> = []
    var graphicsAttempts: [UUID: Set<GraphicsBackend>] = [:]
    var automaticRendererFallbackLogURLs: Set<URL> = []
    var environmentSessionStates: [UUID: EnvironmentSessionState] = [:]
    var environmentMonitorIDs: [UUID: UUID] = [:]
    var activePlaySessions: [UUID: ActivePlaySession] = [:]
    @ObservationIgnored let displaySleepGuard = DisplaySleepGuard()
    var advancedConfigurations: [UUID: GameAdvancedConfiguration] = [:]
    var cloudSaveStatuses: [StoreReference: CloudSaveStatus] = [:]
    var cloudSaveTasks: [StoreReference: Task<Void, Never>] = [:]
    /// Long-running reliability operations are keyed by their trace instead
    /// of sharing the older global loading flags used by store downloads.
    var operationStates: [OperationTraceID: BorealOperationState] = [:]
    var lastCompatibilityResolutions: [UUID: CompatibilityResolution] = [:]
    var lastLaunchDiagnoses: [UUID: LaunchFailureDiagnosis] = [:]
    /// Games with a repair in progress.
    var launchRepairs: Set<UUID> = []
    var playSessionCheckpointTasks: [UUID: Task<Void, Never>] = [:]
    var storeOperationTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var gogAdditionalContentDownloadTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var gogAdditionalContentDownloadTokens: [String: UUID] = [:]
    var storeOperationTokens: [String: UUID] = [:]
    var storeDownloadRecords: [String: StoreDownloadRecord] = [:]
    var lastDownloadRecordSave: [String: Date] = [:]
    var steamMetadataRefreshes: Set<String> = []
    var steamPresentationFallbacks: Set<String> = []
    var storeSizeEstimateLoads: Set<String> = []
    let storeSizeEstimateGate = StoreSizeEstimateGate(limit: 3)
    var installationTask: Task<UUID?, Never>?
    var installationToken: UUID?
    var lastAutomaticLibraryRefreshAt: Date?
    var isRunningAutomaticLibraryRefresh = false
    var gameDiscoveryCandidates: [GameDiscoveryCandidate] = []
    var gameDiscoveryState: GameDiscoveryState = .idle
    var gameDiscoveryLastScannedAt: Date?
    var gameDiscoveryTask: Task<Void, Never>?
    var gameDiscoveryCache = GameDiscoveryCache()
    var activeLibrarySyncs: Set<GameLibraryProvider> = []
    var isEnrichingInstalledApplicationMetadata = false
    var discoveryLoadTask: Task<Void, Never>?
    var discoveryPaginationTask: Task<Void, Never>?
    var discoveryEnrichmentTask: Task<Void, Never>?
    var discoverySourceCatalog: AppleGamingWikiCatalog?
    var discoveryMetadataLoads: Set<String> = []
    var discoveryMetadataAccessOrder: [String] = []
    var unavailableDiscoveryMetadata: Set<String> = []
    var discoveryPriceLoads: Set<String> = []
    var discoveryPriceAccessOrder: [String] = []
    var discoveryOffersLoads: Set<String> = []
    var loadedDiscoveryOffers: Set<String> = []
    var discoveryGOGRevivedLoads: Set<String> = []

    static let discoveryMetadataMemoryLimit = 128
    static let discoveryPriceMemoryLimit = 128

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
                present(error, title: String(localized: "Couldn’t read saved Discovery games", table: "Errors"), stage: String(localized: "Reading your library", table: "Errors"))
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
            applications[index].lastResult = String(localized: "Executable unavailable", table: "Errors")
            applications[index].lastFailureStage = "Checking application files"
            applications[index].lastErrorDetail = String(localized: "The configured executable no longer exists at \(applications[index].executablePath).", table: "Errors")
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

    /// Remembers the position, because a game page looks its game up for
    /// almost every value it shows.
    func storeGame(provider: GameLibraryProvider, externalID: String) -> StoreLibraryGame? {
        let games = storeGames
        let key = "\(provider.rawValue)|\(externalID)"
        if let index = storeGameIndexes[key], games.indices.contains(index),
           games[index].provider == provider, games[index].externalID == externalID {
            return games[index]
        }
        let index = games.firstIndex { $0.provider == provider && $0.externalID == externalID }
        storeGameIndexes[key] = index
        return index.map { games[$0] }
    }
}
