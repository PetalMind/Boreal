import Foundation

extension BorealStore {
    func load() {
        var layeredState: BorealStorageLoadedState?
        if usesLayeredStorage {
            let result = BorealStorageLoader.loadLayered(from: storageLayout)
            layeredState = result.state
            presentLoadReport(result.report)
            // The old single-file library is not a substitute for newer data.
            if result.report.isFromNewerVersion, result.state == nil { return }
        }
        if let layered = layeredState {
            applications = layered.applications
            environments = layered.environments
            installations = layered.installations
            let persistedGames = layered.storeGames
            storeGames = persistedGames.filter { $0.provider != .gog }
                + GOGReleaseNormalizer.deduplicate(persistedGames.filter { $0.provider == .gog })
            storeDownloadRecords = layered.storeDownloads
            favoriteKeys = layered.favoriteKeys
            hiddenLibraryKeys = layered.hiddenLibraryKeys
            lastAutomaticLibraryRefreshAt = layered.lastAutomaticLibraryRefreshAt
            runtimeDisplayNameOverrides = layered.runtimeDisplayNameOverrides
            recoverInterruptedDownloads()
            storeGames.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            migrateStoreOperationMetadata()
            synchronizeInstallationCompatibilityBridge()
            reconcileInstallationState()
            if !storeDownloadRecords.isEmpty { save() }
            return
        }

        let sourceURL = usesLayeredStorage ? storageLayout.legacyLibraryURL : storageURL
        guard FileManager.default.fileExists(atPath: sourceURL.path) else { return }
        guard let originalData = try? Data(contentsOf: sourceURL),
              let data = Self.removingNonProtonCompatibility(from: originalData),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            var report = BorealStorageLoadReport(unreadableFiles: [sourceURL.lastPathComponent])
            if let copy = DocumentQuarantine.preserve(sourceURL) { report.preservedCopies = [copy] } else { report.mustNotOverwrite = true }
            presentLoadReport(report)
            return
        }
        applications = state.applications
        environments = state.environments
        if usesLayeredStorage {
            BorealStorageLoader.migrateLegacyEnvironments(state.environments, to: storageLayout)
        }
        let persistedGames = (state.storeGames ?? []).map { $0.normalizedActivity() }
        installations = InstallationMigration.fromLegacy(
            applications: applications,
            storeGames: persistedGames,
            layout: storageLayout
        ).map { InstallationStateResolver.resolve($0, layout: storageLayout) }
        storeGames = persistedGames.filter { $0.provider != .gog }
            + GOGReleaseNormalizer.deduplicate(persistedGames.filter { $0.provider == .gog })
        storeDownloadRecords = state.storeDownloads ?? [:]
        favoriteKeys = Set(state.favoriteKeys ?? [])
        hiddenLibraryKeys = Set(state.hiddenLibraryKeys ?? [])
        lastAutomaticLibraryRefreshAt = state.lastAutomaticLibraryRefreshAt
        runtimeDisplayNameOverrides = state.runtimeDisplayNameOverrides ?? [:]
        migrateStoreOperationMetadata()
        recoverInterruptedDownloads()
        storeGames.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        synchronizeInstallationCompatibilityBridge()
        reconcileInstallationState()
        if usesLayeredStorage || !storeDownloadRecords.isEmpty { save() }
    }

    private func presentLoadReport(_ report: BorealStorageLoadReport) {
        guard !report.isComplete else { return }
        libraryLoadedCompletely = false
        if report.mustNotOverwrite { canPersistLibrary = false }
        var details: [String] = []
        if !report.unreadableFiles.isEmpty { details.append("Unreadable: " + report.unreadableFiles.joined(separator: ", ")) }
        if report.droppedRecordCount > 0 { details.append("Skipped records: \(report.droppedRecordCount)") }
        details += report.preservedCopies.map { "Copy: \($0.path)" }
        let recovery = if report.isFromNewerVersion {
            String(localized: "This library was saved by a newer version of Boreal. Update Boreal to use it. Changes made now won’t be saved.", table: "Errors")
        } else if report.mustNotOverwrite {
            String(localized: "Boreal couldn’t set the damaged file aside, so changes made now won’t be saved. Check the free space and permissions of the Boreal folder, then reopen Boreal.", table: "Errors")
        } else if report.usedPreviousLibrary {
            String(localized: "Boreal restored the library from its last launch and kept a copy of the damaged file. Installed games were not touched.", table: "Errors")
        } else {
            String(localized: "Boreal kept a copy of the original file and loaded everything it could read. Installed games were not touched.", table: "Errors")
        }
        presentedIssue = BorealIssue(
            title: String(localized: "Part of your Library couldn’t be read", table: "Errors"),
            stage: String(localized: "Reading your library", table: "Errors"),
            recovery: recovery,
            technicalDetails: details.joined(separator: "\n")
        )
    }

    /// Reconciles only the persisted installation projection. Filesystem
    /// presence changes the installation state to `.missing`; the record and
    /// its provider link are intentionally retained.
    private func reconcileInstallationState() {
        installations = installations.map { installation in
            guard installation.state != .installing else { return installation }
            var value = InstallationStateResolver.resolve(installation, layout: storageLayout)
            let hasPreparedApplication = applications.contains { application in
                guard !application.isSteamRuntimeHost, !application.isInstallerOnly else { return false }
                if application.id == value.gameID { return true }
                return application.storeReference == value.storeReference
            }
            // Older canonical records predate PreparationState. A linked
            // application proves that Boreal already created its environment;
            // preserve that established lifecycle instead of forcing a second
            // preparation after migration.
            if hasPreparedApplication, value.preparationState == .notPrepared {
                value.preparationState = .ready
            }
            return value
        }
        for installation in installations where installation.state.representsAnInstallation {
            guard let index = storeGames.firstIndex(where: { $0.id == installation.gameID }) else { continue }
            storeGames[index].isInstalled = true
            storeGames[index].installPath = StoragePathResolver.resolve(installation.location, layout: storageLayout).path
            storeGames[index].installedPlatform = installation.platform
            storeGames[index].storageBytes = installation.installedSize
        }
        for index in applications.indices {
            let application = applications[index]
            guard !application.isInstallerOnly, !application.isSteamRuntimeHost,
                  [.gog, .epic].contains(application.storeProvider),
                  !FileManager.default.fileExists(atPath: application.executablePath),
                  let installation = installations.first(where: { $0.storeReference == application.storeReference }),
                  installation.state == .installed else { continue }
            let root = InstallationStateResolver.resolvedLocation(for: installation, layout: storageLayout)
            // Preserve the chosen game/launcher/custom executable. Recover
            // only a path already recorded for this installation.
            guard let executable = installation.executables.first(where: {
                application.executablePath.hasSuffix("/" + $0.relativePath)
            }) else { continue }
            let candidate = root.appending(path: executable.relativePath).standardizedFileURL
            guard candidate.path.hasPrefix(root.standardizedFileURL.path + "/"),
                  FileManager.default.fileExists(atPath: candidate.path) else { continue }
            applications[index].executablePath = candidate.path
            applications[index].auxiliaryExecutables = nil
        }
    }

    private func synchronizeInstallationCompatibilityBridge() {
        let migrated = InstallationMigration.fromLegacy(
            applications: applications,
            storeGames: storeGames,
            layout: storageLayout
        )
        var byGameID = Dictionary(installations.map { ($0.gameID, $0) }, uniquingKeysWith: { first, _ in first })
        for legacy in migrated {
            guard let game = storeGames.first(where: { $0.id == legacy.gameID }), game.isInstalled else {
                let hasLinkedApplication = applications.contains { application in
                    guard !application.isSteamRuntimeHost, !application.isInstallerOnly else { return false }
                    return application.id == legacy.gameID
                        || (legacy.storeReference != nil && application.storeReference == legacy.storeReference)
                }
                if byGameID[legacy.gameID] == nil, hasLinkedApplication {
                    byGameID[legacy.gameID] = legacy
                }
                continue
            }
            if var current = byGameID[legacy.gameID], current.state != .uninstalled {
                current.storeReference = legacy.storeReference ?? current.storeReference
                current.displayName = legacy.displayName ?? current.displayName
                // An active provider operation owns its destination and
                // lifecycle state. Do not let the legacy compatibility fields
                // turn `.installing` into `.installed` during an intermediate
                // save.
                if current.state != .installing && current.state != .broken {
                    current = InstallationStateResolver.resolve(current, layout: storageLayout)
                    let currentURL = StoragePathResolver.resolve(current.location, layout: storageLayout)
                    let legacyURL = StoragePathResolver.resolve(legacy.location, layout: storageLayout)
                    // A legacy application may still contain the path from
                    // before a move. Keep a recovered canonical location.
                    if current.state != .volumeUnavailable,
                       !FileManager.default.fileExists(atPath: currentURL.path),
                       FileManager.default.fileExists(atPath: legacyURL.path) {
                        current.location = legacy.location
                        current.platform = legacy.platform
                        current.volumeIdentity = InstallationVolumeIdentity.capture(at: legacyURL, location: legacy.location)
                        current.state = .installed
                    }
                    current.installedSize = legacy.installedSize
                    if current.executables.isEmpty {
                        current.executables = legacy.executables
                    }
                }
                current.updatedAt = .now
                byGameID[legacy.gameID] = current
            } else if byGameID[legacy.gameID] == nil {
                byGameID[legacy.gameID] = legacy
            }
        }
        installations = byGameID.values.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    func recordInstallation(
        for game: StoreLibraryGame,
        location: URL,
        platform: StoreGameInstallationPlatform,
        environmentID: UUID? = nil,
        executable: URL? = nil
    ) {
        let normalizedLocation = location.standardizedFileURL
        let resolvedLocation = StoragePathResolver.location(for: normalizedLocation, layout: storageLayout)
        var current = installations.first {
            $0.gameID == game.id || $0.storeReference == game.storeReference
        } ?? GameInstallation(
            id: game.id,
            gameID: game.id,
            storeReference: game.storeReference,
            displayName: game.name,
            location: resolvedLocation,
            platform: platform
        )
        current.storeReference = game.storeReference
        current.displayName = game.name
        current.location = resolvedLocation
        current.platform = platform
        current.environmentID = environmentID ?? current.environmentID
        current.installedSize = GameStorage.allocatedSize(of: normalizedLocation) ?? game.displayedStorageBytes
        current.state = .installed
        if platform == .nativeMacOS || game.provider == .steam {
            current.preparationState = .ready
        }
        current.volumeIdentity = InstallationVolumeIdentity.capture(at: normalizedLocation, location: resolvedLocation)
        current.providerBuildID = game.sizeEstimate?.buildID ?? current.providerBuildID
        current.helperVersionUsed = helperVersion(for: game.provider)
        current.installedAt = current.installedAt ?? .now
        current.lastSeenAt = .now
        current.updatedAt = .now
        if let executable {
            let executablePath = executable.standardizedFileURL.path
            let rootPath = normalizedLocation.path.hasSuffix("/") ? normalizedLocation.path : normalizedLocation.path + "/"
            let relativePath = executablePath.hasPrefix(rootPath)
                ? String(executablePath.dropFirst(rootPath.count))
                : executable.lastPathComponent
            let architecture: ExecutableArchitecture? = switch WindowsExecutableArchitecture.inspect(executable) {
            case .x86: .x86
            case .x86_64: .x86_64
            case .unknown: nil
            }
            let value = GameExecutable(relativePath: relativePath, role: .game, architecture: architecture)
            current.executables = current.executables.filter { $0.relativePath != relativePath } + [value]
            current.selectedExecutableID = value.id
        }
        if let index = installations.firstIndex(where: { $0.gameID == current.gameID }) {
            installations[index] = current
        } else {
            installations.append(current)
        }
    }

    func markInstallationUninstalled(for game: StoreLibraryGame) {
        guard let index = installations.firstIndex(where: {
            $0.gameID == game.id || $0.storeReference == game.storeReference
        }) else { return }
        installations[index].state = .uninstalled
        installations[index].updatedAt = .now
    }

    func markInstallationInstalling(
        for game: StoreLibraryGame,
        destinationRoot: URL,
        platform: StoreGameInstallationPlatform
    ) {
        var current = installation(for: game) ?? GameInstallation(
            id: game.id,
            gameID: game.id,
            storeReference: game.storeReference,
            displayName: game.name,
            location: StoragePathResolver.location(for: destinationRoot, layout: storageLayout),
            platform: platform,
            state: .installing
        )
        let location = StoragePathResolver.location(for: destinationRoot, layout: storageLayout)
        current.location = location
        current.platform = platform
        current.storeReference = game.storeReference
        current.displayName = game.name
        current.state = .installing
        current.preparationState = platform == .nativeMacOS ? .ready : .notPrepared
        current.volumeIdentity = InstallationVolumeIdentity.capture(at: destinationRoot, location: location)
        current.updatedAt = .now
        if let index = installations.firstIndex(where: { $0.gameID == current.gameID }) {
            installations[index] = current
        } else {
            installations.append(current)
        }
    }

    func markInstallationFailed(for game: StoreLibraryGame) {
        guard let index = installations.firstIndex(where: {
            $0.gameID == game.id || $0.storeReference == game.storeReference
        }), installations[index].state == .installing else { return }
        installations[index].state = .broken
        installations[index].updatedAt = .now
    }

    func setPreparationState(
        for game: StoreLibraryGame,
        to state: GamePreparationState,
        runtime: InstalledRuntime? = nil
    ) {
        guard let index = installations.firstIndex(where: {
            $0.gameID == game.id || $0.storeReference == game.storeReference
        }) else { return }
        installations[index].preparationState = state
        if let runtime { installations[index].runtimeUsed = runtime.id }
        installations[index].updatedAt = .now
    }

    func helperVersion(for provider: GameLibraryProvider) -> String? {
        switch provider {
        case .steam: nil
        case .epic: "Legendary 0.21.1"
        case .gog: "heroic-gogdl 1.3.0"
        }
    }

    private func recoverInterruptedDownloads() {
        for (key, record) in Array(storeDownloadRecords) {
            var recovered = record
            if recovered.status == .downloading { recovered.status = .paused }
            recovered.updatedAt = .now
            storeDownloadRecords[key] = recovered
            let progress = recovered.lastProgress
                ?? StoreGameOperationProgress(message: "Download ready to resume", fractionCompleted: nil)
            storeGameOperations[key] = .paused(
                progress,
                reason: record.status == .downloading
                    ? String(localized: "Boreal closed during this download. Resume it when you are ready.", table: "Errors")
                    : (record.lastError ?? String(localized: "Paused. Downloaded files were kept.", table: "Errors"))
                )
        }
    }

    /// Assigns stable identities to records written by versions that only had
    /// the provider/externalID resource key. This is deliberately a migration
    /// of persisted download records; the resource key remains the lock, while
    /// the UUID becomes the operation identity exposed to diagnostics/UI.
    private func migrateStoreOperationMetadata() {
        for key in Array(storeDownloadRecords.keys) {
            guard var record = storeDownloadRecords[key] else { continue }
            if record.operationID == nil {
                record.operationID = UUID()
            }
            if record.kind == nil {
                record.kind = .install
            }
            if record.startedAt == nil {
                record.startedAt = record.lastProgress?.startedAt ?? record.updatedAt
            }
            if record.helperVersionUsed == nil {
                record.helperVersionUsed = helperVersion(for: record.provider)
            }
            storeDownloadRecords[key] = record
        }
    }

    private nonisolated static func removingNonProtonCompatibility(from data: Data) -> Data? {
        guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return data }
        if var games = root["storeGames"] as? [[String: Any]] {
            for index in games.indices {
                if let profile = games[index]["compatibility"] as? [String: Any],
                   profile["source"] as? String != CompatibilitySource.protonDB.rawValue {
                    games[index].removeValue(forKey: "compatibility")
                }
            }
            root["storeGames"] = games
        }
        if var apps = root["applications"] as? [[String: Any]] {
            for index in apps.indices {
                if let profile = apps[index]["communityCompatibility"] as? [String: Any],
                   profile["source"] as? String != CompatibilitySource.protonDB.rawValue {
                    apps[index].removeValue(forKey: "communityCompatibility")
                    apps[index]["compatibility"] = CompatibilityRating.unknown.rawValue
                }
            }
            root["applications"] = apps
        }
        return try? JSONSerialization.data(withJSONObject: root)
    }

    private func makePersistenceSnapshot() -> (BorealStorageSnapshot, Int) {
        persistenceRevision += 1
        return (BorealStorageSnapshot(
            applications: applications,
            storeGames: storeGames.map { $0.normalizedActivity() },
            favoriteKeys: favoriteKeys,
            storeDownloads: storeDownloadRecords,
            lastAutomaticLibraryRefreshAt: lastAutomaticLibraryRefreshAt,
            layout: storageLayout,
            runtimeDisplayNameOverrides: runtimeDisplayNameOverrides,
            hiddenLibraryKeys: hiddenLibraryKeys,
            installations: installations
        ), persistenceRevision)
    }

    /// Call while the app quits: pending tasks don't get to run any more.
    func prepareForTermination() {
        pauseAllStoreGameOperations()
        save()
        guard usesLayeredStorage, canPersistLibrary else { return }
        let (snapshot, revision) = makePersistenceSnapshot()
        _ = try? libraryRepository.save(snapshot, revision: revision)
    }

    func save() {
        synchronizeInstallationCompatibilityBridge()
        reconcileInstallationState()
        guard canPersistLibrary else { return }
        if usesLayeredStorage {
            // Several mutations in a row end up in a single write.
            guard persistenceTask == nil else { return }
            persistenceTask = Task { [weak self] in
                await Task.yield()
                guard let self else { return }
                persistenceTask = nil
                let (snapshot, revision) = makePersistenceSnapshot()
                do {
                    _ = try await Task.detached(priority: .userInitiated) { [libraryRepository] in
                        try libraryRepository.save(snapshot, revision: revision)
                    }.value
                } catch {
                    present(error, title: String(localized: "Boreal couldn’t save your Library", table: "Errors"), stage: String(localized: "Saving layered application state", table: "Errors"))
                }
            }
            return
        }
        do {
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(PersistedState(
                applications: applications,
                environments: environments,
                storeGames: storeGames,
                storeDownloads: storeDownloadRecords,
                favoriteKeys: Array(favoriteKeys).sorted(),
                lastAutomaticLibraryRefreshAt: lastAutomaticLibraryRefreshAt,
                runtimeDisplayNameOverrides: runtimeDisplayNameOverrides.isEmpty ? nil : runtimeDisplayNameOverrides,
                hiddenLibraryKeys: hiddenLibraryKeys.isEmpty ? nil : Array(hiddenLibraryKeys).sorted()
            ))
            try data.write(to: storageURL, options: .atomic)
        } catch {
            present(error, title: String(localized: "Boreal couldn’t save your Library", table: "Errors"), stage: String(localized: "Saving application state", table: "Errors"))
        }
    }
}
