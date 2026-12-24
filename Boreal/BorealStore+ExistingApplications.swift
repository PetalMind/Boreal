import Foundation

extension BorealStore {
    func addExistingWindowsApp(at selectedURL: URL, runtimeEngine: RuntimeEngine? = nil) {
        let selected = selectedURL.standardizedFileURL
        guard installationTask == nil else { return }
        guard selected.pathExtension.caseInsensitiveCompare("exe") == .orderedSame,
              FileManager.default.fileExists(atPath: selected.path),
              ExecutableDiscovery.isEligibleExecutablePath(selected.lastPathComponent) else {
            presentedIssue = BorealIssue(
                title: String(localized: "This game couldn’t be added", table: "Errors"),
                stage: String(localized: "Validating the selected Windows executable.", table: "Errors"),
                recovery: String(localized: "Choose the game’s main .exe file, not an installer, updater, helper, or uninstaller.", table: "Errors"),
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
                let automaticProfile = WineCompatibilityProfile.default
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
                updateInstallation(.creatingEnvironment)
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
                updateInstallation(.committing)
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
                    title: String(localized: "This installation couldn’t be added", table: "Errors"),
                    stage: String(localized: "Validating the selected native macOS game.", table: "Errors"),
                    recovery: game.provider == .epic
                        ? String(localized: "Epic games are prepared through Boreal’s managed Windows environment. Choose the game’s main Windows .exe file.", table: "Errors")
                        : String(localized: "Choose the installed game’s .app bundle.", table: "Errors"),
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
                title: String(localized: "This installation couldn’t be added", table: "Errors"),
                stage: String(localized: "Validating the selected Windows game executable.", table: "Errors"),
                recovery: String(localized: "Choose the game’s main .exe file, not an installer, updater, helper, or uninstaller.", table: "Errors"),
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
                let automaticProfile = WineCompatibilityProfile.default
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
                    title: String(localized: "\(game.name) couldn’t be added", table: "Errors"),
                    stage: String(localized: "Preparing the existing Windows installation", table: "Errors"),
                    diagnostics: diagnostics
                )
            }
        }
        storeOperationTasks[key] = task
    }
}
