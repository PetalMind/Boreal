import Foundation

extension BorealStore {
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
                    title: String(localized: "\(wrapper.displayName) couldn’t be installed", table: "Errors"),
                    stage: String(localized: "Validating and adding the legacy graphics wrapper component", table: "Errors")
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
                    title: String(localized: "\(wrapper.displayName) couldn’t be installed", table: "Errors"),
                    stage: String(localized: "Finding and installing the official legacy graphics wrapper", table: "Errors")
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
            present(error, title: String(localized: "\(component.displayName) couldn’t be imported", table: "Errors"), stage: String(localized: "Validating and storing the immutable temporal component", table: "Errors"))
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
            present(error, title: String(localized: "DLSS runtime couldn’t be installed", table: "Errors"), stage: String(localized: "Backing up the original DLL and applying the validated managed runtime", table: "Errors"))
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
            present(error, title: String(localized: "Original DLSS runtime couldn’t be restored", table: "Errors"), stage: String(localized: "Validating the managed file and restoring the protected backup", table: "Errors"))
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
            present(error, title: String(localized: "OptiScaler couldn’t be injected", table: "Errors"), stage: String(localized: "Backing up game files and applying the managed DLL transaction", table: "Errors"))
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
            present(error, title: String(localized: "OptiScaler couldn’t be removed", table: "Errors"), stage: String(localized: "Restoring the protected original game files", table: "Errors"))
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
                title: String(localized: "DLSSTweaks couldn’t be injected", table: "Errors"),
                stage: String(localized: "A native DLSS interface was not detected in the game files", table: "Errors")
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
            present(error, title: String(localized: "DLSSTweaks couldn’t be injected", table: "Errors"), stage: String(localized: "Backing up game files and applying the declared DLL transaction", table: "Errors"))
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
            present(error, title: String(localized: "NGX debug indicator couldn’t be changed", table: "Errors"), stage: String(localized: "Updating the selected Wine prefix registry", table: "Errors"))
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
            present(error, title: String(localized: "NGX debug indicator couldn’t be restored", table: "Errors"), stage: String(localized: "Restoring the previous Wine prefix registry value", table: "Errors"))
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
}
