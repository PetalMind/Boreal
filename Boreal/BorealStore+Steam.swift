import AppKit
import Foundation

extension BorealStore {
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
                        throw DrakensangLaunchError.unavailable(String(localized: "Drakensang requires the installed Game Porting Toolkit 3.0-2 runtime for its sound and DirectX 9 compatibility.", table: "Errors"))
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
                        throw ProcessRunnerError.launchFailed(String(localized: "\(d3dMetalSteamAppID == SteamD3DMetalCompatibility.neverwinterAppID ? "Neverwinter" : "Sacred 2 Remaster") requires an installed, verified D3DMetal runtime.", table: "Errors"))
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
                present(error, title: "Steam on M1 Wine", stage: String(localized: "Opening the default Windows Steam client", table: "Errors"))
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
                present(error, title: String(localized: "\(game.name) couldn’t be prepared", table: "Errors"), stage: String(localized: "Installing Valve’s Windows Steam client in Boreal", table: "Errors"))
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
}
