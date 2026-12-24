import Foundation

extension BorealStore {
    /// The last known statuses. Views call this while they draw, so it must not
    /// read the disk: `refreshDependencyStatuses` searches the executable, which
    /// can be hundreds of megabytes, and stores what it finds.
    func dependencyStatuses(for environmentID: UUID, application: WindowsApplication? = nil) -> [RuntimeDependencyStatus] {
        let resolvedApplication = application ?? applications.first {
            $0.environmentID == environmentID && !$0.usesStoreMetadataOnly
        }
        let statuses = environmentDependencyStatuses[environmentID] ?? Self.unknownDependencyStatuses
        guard let resolvedApplication,
              let resolution = lastCompatibilityResolutions[resolvedApplication.id] else { return statuses }
        let analyzed = Dictionary(resolution.requiredDependencies.map { ($0.dependency, $0) }, uniquingKeysWith: { first, _ in first })
        return statuses.map { status in
            guard let recommendation = analyzed[status.dependency] else { return status }
            var resolved = status
            resolved.recommendation = recommendation.recommendation
            resolved.detail = [status.detail, recommendation.reason].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            return resolved
        }
    }

    func isCheckingComponents(of application: WindowsApplication) -> Bool {
        environmentDependencyStatuses[application.environmentID] == nil
            && lastCompatibilityResolutions[application.id] == nil
    }

    private static let unknownDependencyStatuses: [RuntimeDependencyStatus] = {
        let recommendations = RuntimeDependencyResolver.resolve(executableURL: nil)
        return RuntimeDependency.allCases.map {
            let resolution = recommendations[$0] ?? (.optional, "Install only when needed")
            return RuntimeDependencyStatus(dependency: $0, state: .missing, detail: resolution.1, recommendation: resolution.0)
        }
    }()

    /// The dependencies an environment should keep when its configuration is
    /// rebuilt for the next launch.
    func retainedDependencies(
        in environment: ManagedBorealEnvironment,
        runtime: InstalledRuntime,
        detected: Set<RuntimeDependency>,
        selected: Set<RuntimeDependency>
    ) async -> Set<RuntimeDependency> {
        let recorded = environment.configuration.requiredDependencies
        guard !recorded.isDisjoint(with: AutomaticRuntimeDependencyDetection.hostFrameworks) else { return recorded }
        let installed = await services.environmentManager.dependencyStatuses(environment, runtime: runtime)
            .filter { $0.state == .installed || $0.state == .externallyInstalled }
            .map(\.dependency)
        return AutomaticRuntimeDependencyDetection.retained(
            recorded, detected: detected, selected: selected, installed: Set(installed)
        )
    }

    func refreshDependencies(for environmentID: UUID, application: WindowsApplication? = nil) {
        Task { [weak self] in
            guard let self else { return }
            await self.refreshDependencyStatuses(for: environmentID, application: application)
        }
    }

    func refreshDependencyStatuses(for environmentID: UUID, application: WindowsApplication? = nil) async {
        guard let record = environment(id: environmentID), let managed = managedEnvironment(from: record) else {
            environmentDependencyStatuses[environmentID] = nil
            return
        }
        let resolvedApplication = application ?? applications.first {
            $0.environmentID == environmentID && !$0.usesStoreMetadataOnly
        }
        let executableURL = resolvedApplication.map { URL(fileURLWithPath: $0.executablePath) }
        var recommendations = await Task.detached(priority: .utility) {
            RuntimeDependencyResolver.resolve(executableURL: executableURL)
        }.value
        if let resolvedApplication {
            for dependency in compatibilityProfile(for: resolvedApplication).dependencyOverrides {
                recommendations[dependency] = (.required, "Explicitly required by this game's compatibility settings")
            }
        }
        guard let runtime = try? await services.runtimeManager.installedRuntimes().first(where: { $0.id == managed.runtimeID }) else {
            environmentDependencyStatuses[environmentID] = nil
            return
        }
        let statuses = await services.environmentManager.dependencyStatuses(managed, runtime: runtime).map { status in
            var resolved = status
            let resolution = recommendations[status.dependency] ?? (.optional, "Install only when needed")
            resolved.recommendation = resolution.0
            resolved.detail = [status.detail, resolution.1].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            return resolved
        }
        environmentDependencyStatuses[environmentID] = statuses
    }

    func mediaCompatibilityCapabilities(
        for dependency: RuntimeDependency,
        environmentID: UUID,
        application: WindowsApplication? = nil,
        environment: ManagedBorealEnvironment? = nil
    ) -> Set<MediaCompatibilityCapability> {
        guard dependency == .windowsMediaCompatibility else { return [] }
        let resolvedApplication = application ?? applications.first {
            $0.environmentID == environmentID && !$0.usesStoreMetadataOnly
        }
        guard let resolvedApplication,
              let resolution = lastCompatibilityResolutions[resolvedApplication.id],
              let recommendation = resolution.requiredDependencies.first(where: { $0.dependency == dependency }) else {
            return environment?.configuration.requiredMediaCapabilities ?? []
        }
        return recommendation.mediaCapabilities
    }

    func installDependency(_ dependency: RuntimeDependency, for environmentID: UUID) {
        guard let record = environment(id: environmentID), let managed = managedEnvironment(from: record) else { return }
        guard let current = environmentDependencyStatuses[environmentID],
              let index = current.firstIndex(where: { $0.dependency == dependency }),
              !current[index].state.satisfiesDependency,
              current[index].state != .installing else { return }
        let mediaCapabilities = mediaCompatibilityCapabilities(for: dependency, environmentID: environmentID, environment: managed)
        environmentDependencyStatuses[environmentID]?[index].state = .installing
        Task { [weak self] in
            guard let self else { return }
            var recoverySnapshot: EnvironmentSnapshot?
            var installedRuntime: InstalledRuntime?
            do {
                guard let runtime = try await services.runtimeManager.installedRuntimes().first(where: { $0.id == managed.runtimeID }) else { throw InstallerServiceError.noRuntimeAvailable }
                installedRuntime = runtime
                // Dependency installation mutates the prefix. Keep a restore
                // point before invoking the existing installer so a failed
                // winetricks/configuration operation does not leave the user
                // with an untracked partial environment.
                if FileManager.default.fileExists(atPath: managed.rootURL.appending(path: "environment.json").path) {
                    recoverySnapshot = try await createEnvironmentSnapshot(for: environmentID, reason: .dependencyInstallation)
                }
                try await services.environmentManager.install(
                    dependency,
                    in: managed,
                    runtime: runtime,
                    mediaCapabilities: mediaCapabilities
                )
                refreshDependencies(for: environmentID)
            } catch {
                let diagnostics = await services.environmentManager.preserveFailureDiagnostics(managed)
                let didRestore = await restoreDependencyRecoverySnapshot(recoverySnapshot, to: managed)

                // Winetricks can fail transiently while downloading or running
                // Microsoft's redistributable. Retry only from the clean
                // recovery snapshot, never against a partially-mutated prefix.
                if didRestore, isDependencyInstallerFailure(error), let runtime = installedRuntime {
                    do {
                        try await services.environmentManager.install(
                            dependency,
                            in: managed,
                            runtime: runtime,
                            mediaCapabilities: mediaCapabilities
                        )
                        refreshDependencies(for: environmentID)
                        return
                    } catch {
                        let retryDiagnostics = await services.environmentManager.preserveFailureDiagnostics(managed)
                        _ = await restoreDependencyRecoverySnapshot(recoverySnapshot, to: managed)
                        if let index = environmentDependencyStatuses[environmentID]?.firstIndex(where: { $0.dependency == dependency }) {
                            environmentDependencyStatuses[environmentID]?[index].state = .failed
                            environmentDependencyStatuses[environmentID]?[index].detail = error.localizedDescription
                        }
                        present(
                            error,
                            title: String(localized: "\(dependency.displayName) couldn’t be installed", table: "Errors"),
                            stage: String(localized: "Installing the dependency into the selected Windows environment", table: "Errors"),
                            diagnostics: retryDiagnostics
                        )
                        return
                    }
                }
                if let index = environmentDependencyStatuses[environmentID]?.firstIndex(where: { $0.dependency == dependency }) {
                    environmentDependencyStatuses[environmentID]?[index].state = .failed
                    environmentDependencyStatuses[environmentID]?[index].detail = error.localizedDescription
                }
                present(
                    error,
                    title: String(localized: "\(dependency.displayName) couldn’t be installed", table: "Errors"),
                    stage: String(localized: "Installing the dependency into the selected Windows environment", table: "Errors"),
                    diagnostics: diagnostics
                )
            }
        }
    }

    func installRequiredDependencies(for environmentID: UUID) {
        guard let record = environment(id: environmentID), let managed = managedEnvironment(from: record) else { return }
        let dependencies = dependencyStatuses(for: environmentID)
            .filter { !$0.state.satisfiesDependency && $0.state != .installing && $0.recommendation == .required }
            .map(\.dependency)
        guard !dependencies.isEmpty else { return }
        for dependency in dependencies {
            if let index = environmentDependencyStatuses[environmentID]?.firstIndex(where: { $0.dependency == dependency }) {
                environmentDependencyStatuses[environmentID]?[index].state = .installing
            }
        }
        Task { [weak self] in
            guard let self else { return }
            var recoverySnapshot: EnvironmentSnapshot?
            var installedRuntime: InstalledRuntime?
            do {
                guard let runtime = try await services.runtimeManager.installedRuntimes().first(where: { $0.id == managed.runtimeID }) else { throw InstallerServiceError.noRuntimeAvailable }
                installedRuntime = runtime
                // The actor executes each command serially so winetricks never
                // changes the same prefix concurrently.
                if FileManager.default.fileExists(atPath: managed.rootURL.appending(path: "environment.json").path) {
                    recoverySnapshot = try await createEnvironmentSnapshot(for: environmentID, reason: .dependencyInstallation)
                }
                for dependency in dependencies {
                    try await services.environmentManager.install(
                        dependency,
                        in: managed,
                        runtime: runtime,
                        mediaCapabilities: mediaCompatibilityCapabilities(for: dependency, environmentID: environmentID, environment: managed)
                    )
                }
                refreshDependencies(for: environmentID)
            } catch {
                let diagnostics = await services.environmentManager.preserveFailureDiagnostics(managed)
                let didRestore = await restoreDependencyRecoverySnapshot(recoverySnapshot, to: managed)

                if didRestore, isDependencyInstallerFailure(error), let runtime = installedRuntime {
                    do {
                        for dependency in dependencies {
                            try await services.environmentManager.install(
                                dependency,
                                in: managed,
                                runtime: runtime,
                                mediaCapabilities: mediaCompatibilityCapabilities(for: dependency, environmentID: environmentID, environment: managed)
                            )
                        }
                        refreshDependencies(for: environmentID)
                        return
                    } catch {
                        let retryDiagnostics = await services.environmentManager.preserveFailureDiagnostics(managed)
                        _ = await restoreDependencyRecoverySnapshot(recoverySnapshot, to: managed)
                        refreshDependencies(for: environmentID)
                        present(
                            error,
                            title: String(localized: "Dependencies couldn’t be installed", table: "Errors"),
                            stage: String(localized: "Installing Windows libraries into the selected environment", table: "Errors"),
                            diagnostics: retryDiagnostics
                        )
                        return
                    }
                }
                refreshDependencies(for: environmentID)
                present(
                    error,
                    title: String(localized: "Dependencies couldn’t be installed", table: "Errors"),
                    stage: String(localized: "Installing Windows libraries into the selected environment", table: "Errors"),
                    diagnostics: diagnostics
                )
            }
        }
    }

    private func restoreDependencyRecoverySnapshot(
        _ snapshot: EnvironmentSnapshot?,
        to environment: ManagedBorealEnvironment
    ) async -> Bool {
        guard let snapshot else { return false }
        do {
            _ = try await services.environmentSnapshotManager.restore(
                snapshot,
                to: environment,
                activeSession: false,
                preserveCurrent: false,
                traceID: snapshot.traceID
            )
            return true
        } catch {
            return false
        }
    }

    private func isDependencyInstallerFailure(_ error: Error) -> Bool {
        guard let error = error as? EnvironmentManagerError else { return false }
        if case .dependencyInstallationFailed = error { return true }
        return false
    }
}
