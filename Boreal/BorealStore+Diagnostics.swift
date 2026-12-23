import AppKit
import Foundation

extension BorealStore {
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

    func awaitRuntime(id: String) async throws -> InstalledRuntime? {
        try await services.runtimeManager.installedRuntimes().first { $0.id == id }
    }

    func recentLaunchLogs(in directory: URL?) async -> (stdout: String, stderr: String) {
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
}
