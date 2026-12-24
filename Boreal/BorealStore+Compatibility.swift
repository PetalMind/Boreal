import Foundation

extension BorealStore {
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
        let logsURL = environmentRecord?.logsPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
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
            return (analysis, architecture, CompatibilityFileInventory.logFiles(in: logsURL))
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
            runtimeLogs: inventory.2,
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
        if environmentDependencyStatuses[application.environmentID] == nil {
            await refreshDependencyStatuses(for: application.environmentID, application: application)
        }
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

    /// The one change most likely to help after a failed launch.
    func suggestedLaunchRepair(for applicationID: UUID) async -> LaunchRepair? {
        guard let application = application(id: applicationID),
              let diagnosis = lastLaunchDiagnoses[applicationID] else { return nil }
        let report = application.lastGraphicsResolution
        let environmentID = application.environmentID
        var failed = Set((application.compatibilityFallbackEvents ?? [])
            .filter { $0.environmentID == environmentID }
            .map(\.failedBackend))
        if let backend = lastLaunchPlans[applicationID]?.graphicsStack?.backend ?? report?.selected.stack.backend { failed.insert(backend) }
        return LaunchRepair.suggestion(for: LaunchRepair.Context(
            diagnosis: diagnosis,
            profile: compatibilityProfile(for: application),
            usesSharedSteamEnvironment: application.usesSharedSteamGameSession,
            hasFixedBackend: GameGraphicsProfiles.profile(for: application)?.enforcedBackend != nil,
            availableBackends: report?.rankedCandidates.filter(\.isAvailable).map(\.stack.backend) ?? [],
            failedBackends: failed,
            missingDependencies: diagnosis.category == .missingDependency
                ? await missingDependencies(for: application, diagnosis: diagnosis) : []
        ))
    }

    /// Applies a repair the player confirmed, then starts the game again.
    func performLaunchRepair(_ repair: LaunchRepair, for applicationID: UUID) async throws {
        guard let application = application(id: applicationID), launchRepairs.insert(applicationID).inserted else { return }
        defer { launchRepairs.remove(applicationID) }
        switch repair {
        case .installDependencies:
            try await repairLastLaunchFailure(for: applicationID)
        case .enableAVX, .changeGraphicsBackend:
            var profile = compatibilityProfile(for: application)
            if case .changeGraphicsBackend(let backend) = repair { profile.graphicsBackend = backend } else { profile.advertisesAVX = true }
            updateCompatibilityProfile(for: applicationID, profile: profile)
            try await waitUntilIdle(applicationID)
            // A renderer that cannot be prepared puts the old profile back and
            // explains itself in an alert; starting the game would only repeat the crash.
            guard let updated = self.application(id: applicationID).map(compatibilityProfile(for:)),
                  updated.graphicsBackend == profile.graphicsBackend,
                  updated.advertisesAVX == profile.advertisesAVX else { return }
        case .rebuildEnvironment:
            guard let record = environment(id: application.environmentID),
                  let managed = managedEnvironment(from: record),
                  let runtime = try await awaitRuntime(id: managed.runtimeID) else {
                throw InstallerServiceError.noRuntimeAvailable
            }
            lastLaunchDiagnoses[applicationID] = nil
            let engine = runtime.engine ?? .wine
            if let provider = application.storeProvider, [.epic, .gog].contains(provider) {
                recreateEnvironment(applicationID, with: engine, launchWhenReady: true)
            } else {
                recreateStandaloneEnvironment(
                    applicationID,
                    profile: compatibilityProfile(for: application),
                    previousProfile: application.compatibilityProfile,
                    engine: engine,
                    launchWhenReady: true
                )
            }
            return
        }
        // The player may have started the game while a component was installing.
        guard let current = self.application(id: applicationID)?.status, current != .running, !current.isBusy else { return }
        retry(applicationID)
    }

    private func waitUntilIdle(_ applicationID: UUID) async throws {
        while application(id: applicationID)?.status.isBusy == true {
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    private func missingDependencies(for application: WindowsApplication, diagnosis: LaunchFailureDiagnosis) async -> [RuntimeDependency] {
        let analyzed = await analyzeDependencies(for: application.id)
        if environmentDependencyStatuses[application.environmentID] == nil {
            await refreshDependencyStatuses(for: application.environmentID, application: application)
        }
        let analyzedMissing = analyzed.filter { !$0.isInstalled && $0.confidence == .high }.map(\.dependency)
        let statuses = dependencyStatuses(for: application.environmentID, application: application)
        let statusRequired = statuses
            .filter { !$0.state.satisfiesDependency && $0.state != .installing && $0.recommendation == .required }
            .map(\.dependency)
        let installed = Set(statuses.filter { $0.state.satisfiesDependency }.map(\.dependency))
        let profileRequired = compatibilityProfile(for: application).dependencyOverrides.filter { !installed.contains($0) }
        // Wine's own copy counts as present, yet the log shows that it was not enough.
        let named = diagnosis.dependency.map { [$0] } ?? []
        return Set(named + analyzedMissing + statusRequired + profileRequired).sorted { $0.rawValue < $1.rawValue }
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

        let dependencies = await missingDependencies(for: application, diagnosis: diagnosis)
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
}
