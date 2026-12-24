import Foundation

extension BorealStore {
    func toggleRunningAsync(_ id: UUID) async {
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
                present(stopError, title: String(localized: "\(target.name) couldn’t stop", table: "Errors"), stage: String(localized: "Requesting a normal application exit", table: "Errors"))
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
                    ? String(localized: "Connect the volume containing this installation, then try again.", table: "Errors")
                    : String(localized: "Boreal could not confirm the installed game files. Reconnect the volume or repair the installation first.", table: "Errors")
                presentedIssue = BorealIssue(
                    title: String(localized: "\(game.name) is not ready to play", table: "Errors"),
                    stage: String(localized: "Checking the canonical game installation.", table: "Errors"),
                    recovery: detail,
                    technicalDetails: "\(game.provider.rawValue):\(game.externalID)"
                )
                target.status = .needsAttention
                save()
                return
            }
            guard !installation.preparationState.blocksLaunch else {
                presentedIssue = BorealIssue(
                    title: String(localized: "\(game.name) needs preparation", table: "Errors"),
                    stage: String(localized: "Checking the game’s compatibility environment.", table: "Errors"),
                    recovery: installation.preparationState == .incompatible
                        ? String(localized: "Choose a compatible runtime or repair the environment before launching.", table: "Errors")
                        : String(localized: "Prepare the game environment before launching it.", table: "Errors"),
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
                    title: String(localized: "Counter-Strike 1.6 needs a compatible Wine host", table: "Errors"),
                    stage: String(localized: "Loading the GoldSrc engine", table: "Errors"),
                    recovery: String(localized: "This patched hw.dll fails with Wine 11.16 and 11.17. Choose Sikarugir 10.0 revision 8 for audio, or GPTK 1.1 for silent playback.", table: "Errors"),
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
            target.status = .unavailable
            target.lastResult = String(localized: "Executable unavailable", table: "Errors")
            target.lastFailureStage = "Checking application files"
            target.lastErrorDetail = target.isInstallerOnly
                ? String(localized: "The configured installer no longer exists at \(target.executablePath).", table: "Errors")
                : String(localized: "The configured executable no longer exists at \(target.executablePath).", table: "Errors")
            save()
            presentedIssue = BorealIssue(
                title: String(localized: "\(target.name) is unavailable", table: "Errors"),
                stage: target.isInstallerOnly
                    ? String(localized: "Boreal couldn’t find the configured installer.", table: "Errors")
                    : String(localized: "Boreal couldn’t find the configured application executable.", table: "Errors"),
                recovery: target.isInstallerOnly
                    ? String(localized: "Choose the installer again if you want to create a new installer environment.", table: "Errors")
                    : String(localized: "Reinstall the application to create a complete environment.", table: "Errors"),
                technicalDetails: target.executablePath
            )
            return
        }
        target.status = .preparing
        executionStates[id] = .preparing
        target.lastErrorDetail = nil
        target.lastFailureStage = nil
        // The verdict belongs to the previous launch.
        lastLaunchDiagnoses[id] = nil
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
            let existingDependencies = await retainedDependencies(
                in: managed,
                runtime: runtime,
                detected: automaticallyRequiredDependencies,
                selected: environmentProfile.dependencyOverrides
            )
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
            target.lastResult = diagnosis?.summary ?? String(localized: "Couldn’t open", table: "Errors")
            target.lastFailureStage = diagnosis.map { "Launch diagnosis: \($0.category.rawValue)" } ?? "Starting application"
            target.lastErrorDetail = SecretRedactor.redact(error.localizedDescription)
            save()
            present(error, title: String(localized: "\(target.name) couldn’t open", table: "Errors"), stage: String(localized: "Boreal was preparing or starting the application.", table: "Errors"), retryApplicationID: id)
        }
    }

    func removeApplicationAndEnvironment(_ id: UUID) async {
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
            displaySleepGuard.release(for: id)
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
        } catch { present(error, title: String(localized: "The application couldn’t be removed", table: "Errors"), stage: String(localized: "Removing application and environment data", table: "Errors")) }
    }
}
