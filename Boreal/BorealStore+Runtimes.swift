import Foundation

extension BorealStore {
    func refreshRuntimeStatuses() async {
        runtimeDiscoveryState = .loading
        do {
            let installed = try await services.runtimeManager.installedRuntimes()
            let installedByID = Dictionary(installed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for index in environments.indices {
                guard let runtimeID = environments[index].runtimeID,
                      let runtime = installedByID[runtimeID] else { continue }
                environments[index].runtime = runtimeDescription(for: runtime)
            }
            var values: [RuntimeStatus] = []
            for runtime in installed {
                let validation = try await services.runtimeManager.validate(runtime)
                values.append(RuntimeStatus(
                    id: runtime.id,
                    name: runtimeDisplayNameOverrides[runtime.id] ?? runtime.inventoryName,
                    wineVersion: runtime.wineVersion,
                    architecture: runtime.architecture,
                    state: validation.isReady ? .installed : .needsAttention,
                    isVerified: validation.isReady,
                    detail: validation.isReady
                        ? (runtime.origin == .localImport ? "Validated local snapshot" : nil)
                        : String(localized: "Runtime verification failed", table: "Errors"),
                    source: .installed,
                    origin: runtime.origin,
                    engine: runtime.resolvedEngine,
                    features: runtime.features,
                    baseIdentity: runtime.baseIdentity,
                    graphicsComponents: runtime.graphicsComponents ?? []
                ))
            }
            let installedIDs = Set(installed.map(\.id))
            localRuntimeCandidates = await services.runtimeManager.localRuntimeCandidates()
                .filter { !installedIDs.contains($0.id) }
            let available: [BorealRuntime]
            do {
                available = try await services.runtimeManager.availableRuntimes()
            } catch {
                runtimeStatuses = values
                runtimeDiscoveryState = localRuntimeCandidates.isEmpty
                    ? .failed(runtimeCatalogDetails(error: error))
                    : .loaded
                await refreshRuntimeComponentUpdates()
                return
            }
            for runtime in available where !installedIDs.contains(runtime.id) {
                values.append(RuntimeStatus(
                    id: runtime.id,
                    name: runtimeDisplayNameOverrides[runtime.id] ?? runtime.displayName,
                    wineVersion: runtime.wineVersion,
                    architecture: runtime.architecture,
                    compressedSize: runtime.artifact.compressedSize,
                    state: .available,
                    isVerified: false,
                    source: .catalog,
                    engine: runtime.engine,
                    features: runtime.features
                ))
            }
            runtimeStatuses = values
            runtimeDiscoveryState = .loaded
            await refreshRuntimeComponentUpdates()
        } catch {
            runtimeStatuses = []
            localRuntimeCandidates = await services.runtimeManager.localRuntimeCandidates()
            runtimeDiscoveryState = .failed(runtimeCatalogDetails(error: error))
        }
    }

    func runtimeDescription(for runtime: InstalledRuntime) -> String {
        runtimeDescription(
            name: runtimeDisplayNameOverrides[runtime.id] ?? runtime.inventoryName,
            engine: runtime.resolvedEngine,
            wineVersion: runtime.wineVersion
        )
    }

    func runtimeDescription(
        name: String,
        engine: RuntimeEngine,
        wineVersion: String
    ) -> String {
        "\(name) · \(engine.displayName) \(wineVersion)"
    }

    func refreshRuntimeComponentUpdates() async {
        do {
            runtimeComponentUpdates = try await services.runtimeManager.componentUpdates()
            runtimeComponentUpdateError = nil
        } catch {
            runtimeComponentUpdateError = error.localizedDescription
        }
    }

    func updateRuntimeComponent(_ update: RuntimeComponentUpdate) {
        guard runtimeOperationDetail == nil else { return }
        guard !activeRuntimes.values.contains(where: { $0.id == update.runtimeID }) else {
            runtimeComponentUpdateError = String(localized: "Quit games using \(update.runtimeName) before updating its compatibility components.", table: "Errors")
            return
        }
        runtimeOperationDetail = "Downloading, verifying, and installing \(update.component.displayName) \(update.latestVersion)…"
        Task {
            do {
                _ = try await services.runtimeManager.downloadAndInstallComponent(update.component, into: update.runtimeID)
                runtimeOperationDetail = nil
                await refreshRuntimeStatuses()
            } catch {
                runtimeOperationDetail = nil
                present(
                    error,
                    title: String(localized: "\(update.component.displayName) couldn’t be updated", table: "Errors"),
                    stage: String(localized: "Checking and installing the independent compatibility component update", table: "Errors")
                )
            }
        }
    }

    func runAutomaticCompatibilityUpdateCheck() async {
        let defaults = UserDefaults.standard
        let lastCheck = defaults.object(forKey: "lastCompatibilityUpdateCheck") as? Date
        guard lastCheck == nil || Date.now.timeIntervalSince(lastCheck!) >= 24 * 60 * 60 else { return }
        defaults.set(Date.now, forKey: "lastCompatibilityUpdateCheck")
        await refreshRuntimeStatuses()
        if defaults.object(forKey: "automaticRuntimeUpdates") == nil || defaults.bool(forKey: "automaticRuntimeUpdates") {
            await installAvailableRuntimeRevisionsIfSafe()
        }
        for update in runtimeComponentUpdates where update.state == .available {
            guard !activeRuntimes.values.contains(where: { $0.id == update.runtimeID }) else { continue }
            let key: String?
            switch update.component {
            case .dxvk: key = "automaticDXVKUpdates"
            case .vkd3d: key = "automaticVKD3DUpdates"
            case .dxmt: key = nil
            }
            guard let key else { continue }
            guard defaults.object(forKey: key) == nil || defaults.bool(forKey: key) else { continue }
            do {
                _ = try await services.runtimeManager.downloadAndInstallComponent(update.component, into: update.runtimeID)
            } catch {
                runtimeComponentUpdateError = error.localizedDescription
            }
        }
        await refreshRuntimeStatuses()
    }

    private func installAvailableRuntimeRevisionsIfSafe() async {
        guard activeSessions.isEmpty,
              !applications.contains(where: { $0.status == .running || $0.status.isBusy }) else { return }
        let installed = runtimeStatuses.filter { $0.source == .installed }
        let candidates = runtimeStatuses.filter { candidate in
            guard candidate.source == .catalog, candidate.state == .available else { return false }
            return installed.contains {
                $0.name == candidate.name && $0.architecture == candidate.architecture
                    && $0.engine == candidate.engine
            }
        }
        for candidate in candidates {
            do {
                guard let manifest = try await services.runtimeManager.availableRuntimes().first(where: { $0.id == candidate.id }) else { continue }
                let replacement = try await services.runtimeManager.install(manifest)
                let replacedIDs = Set(installed.filter {
                    $0.name == candidate.name && $0.architecture == candidate.architecture && $0.engine == candidate.engine
                }.map(\.id))
                for index in environments.indices where environments[index].runtimeID.map(replacedIDs.contains) == true {
                    environments[index].runtimeID = replacement.id
                    environments[index].runtime = runtimeDescription(for: replacement)
                }
                save()
            } catch {
                runtimeComponentUpdateError = error.localizedDescription
            }
        }
    }

    private func runtimeCatalogDetails(error: Error? = nil) -> String {
        let architecture: String
        #if arch(arm64)
        architecture = "arm64"
        #elseif arch(x86_64)
        architecture = "x86_64"
        #else
        architecture = "unknown"
        #endif
        var lines = [
            "Runtime catalog",
            error?.localizedDescription ?? "No compatible runtime returned.",
            "",
            "Architecture: \(architecture)",
            "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Channel: stable"
        ]
        if error == nil { lines[1] = "No compatible runtime returned." }
        return lines.joined(separator: "\n")
    }

    func prepareRuntime(id: String) {
        Task {
            guard let index = runtimeStatuses.firstIndex(where: { $0.id == id }) else { return }
            runtimeStatuses[index].state = .preparing
            runtimeOperationDetail = "Downloading and verifying Windows compatibility runtime…"
            do {
                guard let runtime = try await services.runtimeManager.availableRuntimes().first(where: { $0.id == id }) else {
                    throw InstallerServiceError.noRuntimeAvailable
                }
                _ = try await services.runtimeManager.install(runtime)
                runtimeOperationDetail = nil
                await refreshRuntimeStatuses()
            } catch {
                // The list may have been refreshed in the meantime.
                if let current = runtimeStatuses.firstIndex(where: { $0.id == id }) {
                    runtimeStatuses[current].state = .needsAttention
                    runtimeStatuses[current].detail = error.localizedDescription
                }
                runtimeOperationDetail = nil
                runtimeDiscoveryState = .failed(runtimeCatalogDetails(error: error))
                present(error, title: String(localized: "Boreal Runtime couldn’t be installed", table: "Errors"), stage: String(localized: "Downloading, verifying, or preparing the runtime", table: "Errors"))
            }
        }
    }

    func buildMSyncRuntime(dependencyPrefix: URL?) {
        guard runtimeOperationDetail == nil else { return }
        runtimeOperationDetail = String(localized: "Preparing Wine with MSync…")
        Task {
            let scoped = dependencyPrefix?.startAccessingSecurityScopedResource() ?? false
            defer { if scoped { dependencyPrefix?.stopAccessingSecurityScopedResource() } }
            do {
                _ = try await services.runtimeManager.buildMSyncRuntime(dependencyPrefix: dependencyPrefix) { [self] detail in
                    await updateMSyncBuildDetail(detail)
                }
                runtimeOperationDetail = nil
                await refreshRuntimeStatuses()
                NotificationCenter.default.post(name: .borealRuntimeImportCompleted, object: nil)
            } catch {
                runtimeOperationDetail = nil
                present(error, title: String(localized: "Wine MSync couldn’t be prepared"), stage: String(localized: "Building and validating Wine with MSync"))
            }
        }
    }

    private func updateMSyncBuildDetail(_ detail: String) {
        runtimeOperationDetail = detail
    }

    func importLocalRuntime(id: String) {
        guard let candidate = localRuntimeCandidates.first(where: { $0.id == id }), runtimeOperationDetail == nil else { return }
        runtimeOperationDetail = "Copying and validating \(candidate.displayName) as an isolated Boreal runtime…"
        Task {
            do {
                if candidate.engine == .gamePortingToolkit {
                    _ = try await services.runtimeManager.importSelectedGPTKRuntime(from: candidate.appURL)
                } else {
                    _ = try await services.runtimeManager.importLocalRuntime(candidate)
                }
                runtimeOperationDetail = nil
                await refreshRuntimeStatuses()
                NotificationCenter.default.post(name: .borealRuntimeImportCompleted, object: nil)
            } catch {
                runtimeOperationDetail = nil
                runtimeDiscoveryState = .failed(runtimeCatalogDetails(error: error))
                present(
                    error,
                    title: candidate.engine == .gamePortingToolkit
                        ? String(localized: "Game Porting Toolkit couldn’t be imported")
                        : String(localized: "Installed Wine couldn’t be imported", table: "Errors"),
                    stage: String(localized: "Copying, validating, and smoke-testing the local runtime", table: "Errors")
                )
            }
        }
    }

    /// Imports a user-selected Game Porting Toolkit app or Apple evaluation
    /// environment without coupling the runtime to a particular game. The
    /// compatibility modal only configures a game; runtime lifecycle belongs
    /// in Settings → Runtime.
    func importGPTKRuntime(from source: URL) {
        guard runtimeOperationDetail == nil else { return }
        runtimeOperationDetail = String(localized: "Validating and importing the selected Game Porting Toolkit runtime…")
        Task {
            let hasSecurityScope = source.startAccessingSecurityScopedResource()
            defer { if hasSecurityScope { source.stopAccessingSecurityScopedResource() } }
            do {
                _ = try await services.runtimeManager.importSelectedGPTKRuntime(from: source)
                runtimeOperationDetail = nil
                await refreshRuntimeStatuses()
                NotificationCenter.default.post(name: .borealRuntimeImportCompleted, object: nil)
            } catch {
                runtimeOperationDetail = nil
                runtimeDiscoveryState = .failed(runtimeCatalogDetails(error: error))
                present(
                    error,
                    title: String(localized: "Game Porting Toolkit couldn’t be imported"),
                    stage: String(localized: "Validating D3DMetal and preparing the isolated runtime")
                )
            }
        }
    }

    func importGPTKRuntime(from source: URL, for applicationID: UUID) {
        guard runtimeOperationDetail == nil,
              let index = applications.firstIndex(where: { $0.id == applicationID }),
              !applications[index].usesSharedSteamEnvironment,
              applications[index].status != .running,
              !applications[index].status.isBusy else { return }
        runtimeOperationDetail = String(localized: "Validating and importing the selected Game Porting Toolkit runtime…")
        Task {
            let hasSecurityScope = source.startAccessingSecurityScopedResource()
            defer { if hasSecurityScope { source.stopAccessingSecurityScopedResource() } }
            do {
                let runtime = try await services.runtimeManager.importSelectedGPTKRuntime(from: source)
                await refreshRuntimeStatuses()
                guard let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) else {
                    throw CancellationError()
                }
                let previousProfile = applications[currentIndex].resolvedCompatibilityProfile
                var profile = GameGraphicsProfiles.effectiveCompatibilityProfile(previousProfile, for: applications[currentIndex])
                profile.graphicsBackend = .d3dMetal
                profile.graphicsAPI = .directX12
                profile.runtimeIDOverride = runtime.id
                applications[currentIndex].compatibilityProfile = profile
                applications[currentIndex].lastResult = String(localized: "Imported GPTK runtime; rebuilding the game environment")
                runtimeOperationDetail = nil
                save()
                recreateStandaloneEnvironment(
                    applicationID,
                    profile: profile,
                    previousProfile: previousProfile,
                    engine: .gamePortingToolkit,
                    launchWhenReady: true
                )
            } catch {
                runtimeOperationDetail = nil
                present(
                    error,
                    title: String(localized: "Game Porting Toolkit couldn’t be imported"),
                    stage: String(localized: "Validating D3DMetal and preparing Dawnwalker's runtime")
                )
            }
        }
    }

    func renameRuntime(id: String, to requestedName: String) {
        guard let statusIndex = runtimeStatuses.firstIndex(where: {
            $0.id == id && $0.source == .installed
        }) else { return }
        let name = requestedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              name.count <= 80,
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            present(
                RuntimeManagerError.invalidRuntimeDisplayName,
                title: String(localized: "Runtime couldn’t be renamed", table: "Errors"),
                stage: String(localized: "Validating the custom runtime name", table: "Errors")
            )
            return
        }

        runtimeDisplayNameOverrides[id] = name
        runtimeStatuses[statusIndex].name = name
        let status = runtimeStatuses[statusIndex]
        for index in environments.indices where environments[index].runtimeID == id {
            environments[index].runtime = runtimeDescription(
                name: name,
                engine: status.engine,
                wineVersion: status.wineVersion
            )
        }
        save()
    }

    func removeRuntime(id: String) {
        guard runtimeOperationDetail == nil else { return }
        guard let status = runtimeStatuses.first(where: {
            $0.id == id && $0.source == .installed
        }) else { return }

        let referencingEnvironments = environments.filter { $0.runtimeID == id }
        if !referencingEnvironments.isEmpty {
            present(
                RuntimeManagerError.runtimeInUse(
                    referencingEnvironments.count == 1
                        ? String(localized: "Remove the environment using it first.", table: "Errors")
                        : String(localized: "Remove the environments using it first.", table: "Errors")
                ),
                title: String(localized: "Runtime couldn’t be removed", table: "Errors"),
                stage: String(localized: "Checking runtime dependencies", table: "Errors")
            )
            return
        }
        let hasActiveSession = activeRuntimes.values.contains { $0.id == id }
            || applications.contains { application in
                activeSessions[application.id] != nil
                    && environments.first(where: { $0.id == application.environmentID })?.runtimeID == id
            }
        guard !hasActiveSession else {
            present(
                RuntimeManagerError.runtimeInUse(String(localized: "Stop the running game before removing it.", table: "Errors")),
                title: String(localized: "Runtime couldn’t be removed", table: "Errors"),
                stage: String(localized: "Checking active game sessions", table: "Errors")
            )
            return
        }

        runtimeOperationDetail = "Removing \(status.name)…"
        Task {
            do {
                let installed = try await services.runtimeManager.installedRuntimes()
                guard let runtime = installed.first(where: { $0.id == id }) else {
                    throw RuntimeManagerError.runtimeLayoutNotFound
                }
                guard !environments.contains(where: { $0.runtimeID == id }) else {
                    throw RuntimeManagerError.runtimeInUse(String(localized: "Remove the environments using it first.", table: "Errors"))
                }
                guard !activeRuntimes.values.contains(where: { $0.id == id }) else {
                    throw RuntimeManagerError.runtimeInUse(String(localized: "Stop the running game before removing it.", table: "Errors"))
                }
                try await services.runtimeManager.remove(runtime)
                runtimeDisplayNameOverrides.removeValue(forKey: id)
                for index in applications.indices {
                    guard applications[index].compatibilityProfile?.runtimeIDOverride == id else { continue }
                    applications[index].compatibilityProfile?.runtimeIDOverride = nil
                    applications[index].lastResult = "Selected runtime removed; Boreal will choose a compatible runtime automatically"
                }
                runtimeOperationDetail = nil
                save()
                await refreshRuntimeStatuses()
            } catch {
                runtimeOperationDetail = nil
                present(
                    error,
                    title: String(localized: "Runtime couldn’t be removed", table: "Errors"),
                    stage: String(localized: "Removing the immutable runtime snapshot", table: "Errors")
                )
            }
        }
    }

    func installGraphicsComponent(
        _ backend: WineGraphicsBackend,
        from source: URL,
        into runtimeID: String
    ) {
        guard runtimeOperationDetail == nil else { return }
        runtimeOperationDetail = "Validating and installing \(backend.displayName)…"
        Task {
            let hasSecurityScope = source.startAccessingSecurityScopedResource()
            defer { if hasSecurityScope { source.stopAccessingSecurityScopedResource() } }
            do {
                _ = try await services.runtimeManager.installGraphicsComponent(
                    backend, from: source, into: runtimeID
                )
                runtimeOperationDetail = nil
                await refreshRuntimeStatuses()
            } catch {
                runtimeOperationDetail = nil
                present(
                    error,
                    title: String(localized: "\(backend.displayName) couldn’t be installed", table: "Errors"),
                    stage: String(localized: "Validating and adding the graphics component to the selected runtime", table: "Errors")
                )
            }
        }
    }

    func downloadGraphicsComponent(
        _ backend: WineGraphicsBackend,
        into runtimeID: String
    ) {
        guard runtimeOperationDetail == nil else { return }
        runtimeOperationDetail = "Finding the latest official \(backend.displayName) release…"
        Task {
            do {
                runtimeOperationDetail = "Downloading, verifying, and installing \(backend.displayName)…"
                _ = try await services.runtimeManager.downloadAndInstallGraphicsComponent(
                    backend, into: runtimeID
                )
                runtimeOperationDetail = nil
                await refreshRuntimeStatuses()
            } catch {
                runtimeOperationDetail = nil
                present(
                    error,
                    title: String(localized: "\(backend.displayName) couldn’t be installed", table: "Errors"),
                    stage: String(localized: "Finding and installing the latest official graphics component", table: "Errors")
                )
            }
        }
    }
}
