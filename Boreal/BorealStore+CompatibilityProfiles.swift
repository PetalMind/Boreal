import Foundation

extension BorealStore {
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
    func sharedSteamEnvironmentProfile(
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
                let existingDependencies = await retainedDependencies(
                    in: managed,
                    runtime: runtime,
                    detected: resolved.environmentSpecification.requiredDependencies,
                    selected: profile.dependencyOverrides
                )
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

    func recreateStandaloneEnvironment(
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
}
