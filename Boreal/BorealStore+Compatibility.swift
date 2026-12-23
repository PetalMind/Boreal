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
            return (analysis, architecture)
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
            runtimeLogs: CompatibilityFileInventory.logFiles(
                in: environmentRecord?.logsPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ),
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

        let analyzed = await analyzeDependencies(for: applicationID)
        let analyzedMissing = analyzed.filter { !$0.isInstalled && $0.confidence == .high }.map(\.dependency)
        let statuses = dependencyStatuses(for: application.environmentID, application: application)
        let statusRequired = statuses
            .filter { !$0.state.satisfiesDependency && $0.state != .installing && $0.recommendation == .required }
            .map(\.dependency)
        let installed = Set(statuses.filter { $0.state.satisfiesDependency }.map(\.dependency))
        let profileRequired = compatibilityProfile(for: application).dependencyOverrides.filter { !installed.contains($0) }
        let dependencies = Set(analyzedMissing + statusRequired + profileRequired).sorted { $0.rawValue < $1.rawValue }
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
