import Foundation

extension BorealStore {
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
                let automaticProfile = WineCompatibilityProfile.default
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
                    title: String(localized: "\(game.name) couldn’t be prepared", table: "Errors"),
                    stage: String(localized: "Creating its isolated Windows environment", table: "Errors"),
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
                    present(error, title: String(localized: "The previous environment couldn’t be removed", table: "Errors"), stage: String(localized: "Cleaning up after the successful runtime migration", table: "Errors"))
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
                    applications[currentIndex].lastResult = String(localized: "Environment migration failed", table: "Errors")
                    applications[currentIndex].lastFailureStage = "Recreating environment"
                    applications[currentIndex].lastErrorDetail = SecretRedactor.redact(error.localizedDescription)
                }
                storeGameOperations[key] = .failed(SecretRedactor.redact(error.localizedDescription))
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                save()
                present(
                    error,
                    title: String(localized: "\(game.name) couldn’t switch runtime", table: "Errors"),
                    stage: String(localized: "Creating and validating a new \(engine.displayName) environment", table: "Errors"),
                    diagnostics: diagnostics
                )
            }
        }
        storeOperationTasks[key] = task
    }

    func prepareRuntime(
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
            throw RuntimeManagerError.noCompatibleRuntime(String(localized: "The selected runtime is not installed or does not satisfy this game's architecture and graphics requirements.", table: "Errors"))
        }
        return try await services.runtimeManager.prepareReadyRuntime(
            preferredEngine: preferredEngine,
            executableArchitecture: executableArchitecture
        )
    }

    func validatePrefixSelection(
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

    func steamWindowsApplication(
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
            } catch { present(error, title: String(localized: "Environment couldn’t be created", table: "Errors"), stage: String(localized: "Preparing the Windows environment", table: "Errors")) }
        }
    }

    func removeEnvironment(_ id: UUID) {
        Task {
            guard applications(in: id).isEmpty else {
                presentedIssue = BorealIssue(title: String(localized: "Environment couldn’t be removed", table: "Errors"), stage: String(localized: "It still contains applications.", table: "Errors"), recovery: String(localized: "Remove those applications first, then try again.", table: "Errors"), technicalDetails: "Environment ID: \(id.uuidString)")
                return
            }
            guard !environmentHoldsInstalledFiles(id) else {
                presentedIssue = BorealIssue(title: String(localized: "Environment couldn’t be removed", table: "Errors"), stage: String(localized: "A game is installed inside this environment.", table: "Errors"), recovery: String(localized: "Remove that game first, then try again.", table: "Errors"), technicalDetails: "Environment ID: \(id.uuidString)")
                return
            }
            do {
                if let record = environment(id: id), let managed = managedEnvironment(from: record) { try await services.environmentManager.remove(managed) }
                environments.removeAll { $0.id == id }
                save()
            } catch { present(error, title: String(localized: "Environment couldn’t be removed", table: "Errors"), stage: String(localized: "Removing environment data", table: "Errors")) }
        }
    }

    func formattedBytes(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    func symbol(for name: String) -> String {
        let value = name.lowercased()
        if value.contains("game") || value.contains("steam") { return "gamecontroller.fill" }
        if value.contains("photo") || value.contains("paint") { return "paintbrush.pointed.fill" }
        if value.contains("note") || value.contains("text") { return "doc.text.fill" }
        return "shippingbox.fill"
    }
}
