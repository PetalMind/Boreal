import Foundation
import os

extension BorealStore {
    func makeLaunchPlan(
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
        if let profile {
            // Before the custom variables, so that a value typed there wins.
            launchWindowsPlan.environment = LaunchTuning.applying(profile, to: launchWindowsPlan.environment)
        }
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
}
