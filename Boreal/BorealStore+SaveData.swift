import AppKit
import Foundation

extension BorealStore {
    func createEnvironmentSnapshot(
        for environmentID: UUID,
        reason: SnapshotReason,
        traceID: OperationTraceID = OperationTraceID()
    ) async throws -> EnvironmentSnapshot {
        guard let record = environment(id: environmentID), let managed = managedEnvironment(from: record) else { throw SnapshotError.sourceMissing }
        operationStates[traceID] = BorealOperationState(id: traceID, kind: .creatingSnapshot, progress: 0, phase: "Creating environment snapshot")
        do {
            let snapshot = try await services.environmentSnapshotManager.createSnapshot(for: managed, reason: reason, traceID: traceID)
            if usesLayeredStorage {
                let result = await services.environmentSnapshotManager.pruneSnapshots(
                    retainingEnvironmentIDs: Set(environments.map(\.id)),
                    maximumSnapshotsPerEnvironment: 2,
                    maximumTotalBytes: 8 * 1_024 * 1_024 * 1_024,
                    orphanGracePeriod: 7 * 24 * 60 * 60
                )
                if result.removedCount > 0 {
                    let freed = result.freedBytes > 0 ? " Freed about \(formattedBytes(result.freedBytes))." : ""
                    automaticStorageMaintenanceSummary = "Removed \(result.removedCount) older snapshot\(result.removedCount == 1 ? "" : "s").\(freed)"
                }
            }
            operationStates[traceID] = BorealOperationState(id: traceID, kind: .creatingSnapshot, progress: 1, phase: "Snapshot published")
            return snapshot
        } catch {
            operationStates[traceID] = BorealOperationState(id: traceID, kind: .creatingSnapshot, progress: nil, phase: error.localizedDescription, canCancel: false)
            throw error
        }
    }

    func restoreEnvironmentSnapshot(
        _ snapshot: EnvironmentSnapshot,
        environmentID: UUID,
        preserveCurrent: Bool = true,
        traceID: OperationTraceID = OperationTraceID()
    ) async throws {
        guard let record = environment(id: environmentID), let managed = managedEnvironment(from: record) else { throw SnapshotError.sourceMissing }
        let active = activeEnvironments.values.contains { $0.id == environmentID } || activeSessions.values.contains { $0.environmentID == environmentID }
        operationStates[traceID] = BorealOperationState(id: traceID, kind: .restoringSnapshot, progress: 0, phase: "Checking active game sessions")
        guard !active else {
            operationStates[traceID] = BorealOperationState(id: traceID, kind: .restoringSnapshot, progress: nil, phase: SnapshotError.activeSession.localizedDescription, canCancel: false)
            throw SnapshotError.activeSession
        }
        do {
            for application in applications where application.environmentID == environmentID && !application.isInstallerOnly {
                try await backUpSavesBeforeRemovingPrefix(for: application.id, trigger: .beforeSnapshotRestore)
            }
            let restored = try await services.environmentSnapshotManager.restore(snapshot, to: managed, activeSession: active, preserveCurrent: preserveCurrent, traceID: traceID)
            if let index = environments.firstIndex(where: { $0.id == environmentID }) {
                environments[index].windowsVersion = restored.configuration.windowsVersion
                environments[index].architecture = restored.configuration.architecture == "win32" ? "32-bit" : "64-bit"
                environments[index].graphics = restored.configuration.graphicsBackend.displayName
                environments[index].components = restored.configuration.requiredDependencies.map(\.displayName).sorted()
            }
            operationStates[traceID] = BorealOperationState(id: traceID, kind: .restoringSnapshot, progress: 1, phase: "Snapshot restored and environment validated", canCancel: false)
            save()
        } catch {
            operationStates[traceID] = BorealOperationState(id: traceID, kind: .restoringSnapshot, progress: nil, phase: error.localizedDescription, canCancel: false)
            throw error
        }
    }

    func environmentSnapshots(for environmentID: UUID) async -> [EnvironmentSnapshot] {
        await services.environmentSnapshotManager.snapshots(for: environmentID)
    }

    func deleteEnvironmentSnapshot(_ snapshot: EnvironmentSnapshot) async throws {
        try await services.environmentSnapshotManager.delete(snapshot)
    }

    func storageReport() async -> BorealStorageReport {
        let trace = OperationTraceID()
        operationStates[trace] = BorealOperationState(id: trace, kind: .calculatingStorage, progress: 0, phase: "Calculating Boreal storage usage")
        let report = await services.storageAnalyzer.scan(
            layout: storageLayout,
            applications: applications,
            storeGames: storeGames,
            environments: environments,
            installations: installations
        )
        operationStates[trace] = BorealOperationState(id: trace, kind: .calculatingStorage, progress: 1, phase: "Storage calculation complete", canCancel: false)
        return report
    }

    func clearShaderCache(for applicationID: UUID) async throws -> Int {
        guard let application = application(id: applicationID) else { return 0 }
        let gameURL = URL(fileURLWithPath: application.executablePath).deletingLastPathComponent()
        let prefixURL = environment(id: application.environmentID)?.prefixPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let backend = compatibilityProfile(for: application).graphicsBackend
        let manager = services.shaderCacheManager
        return try await Task.detached(priority: .utility) {
            let locations = manager.locations(gameURL: gameURL, prefixURL: prefixURL, backend: backend)
            try manager.clear(locations)
            return locations.filter(\.safeToDelete).count
        }.value
    }

    func advancedConfiguration(for applicationID: UUID) async -> GameAdvancedConfiguration {
        await services.advancedConfigurationStore.configuration(for: applicationID)
    }

    func updateAdvancedConfiguration(_ configuration: GameAdvancedConfiguration) async throws {
        try await services.advancedConfigurationStore.save(configuration)
        advancedConfigurations[configuration.applicationID] = configuration
    }

    func cloudSaveStatus(for game: StoreLibraryGame) -> CloudSaveStatus {
        cloudSaveStatuses[game.storeReference] ?? .unknown
    }

    func cloudSaveStatus(for application: WindowsApplication) -> CloudSaveStatus {
        guard let provider = application.storeProvider,
              let externalID = application.storeExternalID,
              let game = storeGames.first(where: { $0.provider == provider && $0.externalID == externalID }) else {
            return .unknown
        }
        return cloudSaveStatus(for: game)
    }

    func refreshCloudSaveStatus(for game: StoreLibraryGame) {
        guard game.provider == .gog else { return }
        let key = game.storeReference
        guard cloudSaveTasks[key] == nil else { return }
        var status = cloudSaveStatuses[key] ?? .unknown
        status.state = .checking
        cloudSaveStatuses[key] = status
        cloudSaveTasks[key] = Task { [weak self] in
            guard let self else { return }
            defer { cloudSaveTasks[key] = nil }
            do {
                guard let request = await makeCloudSaveRequest(for: game, requireLocalDirectory: false) else {
                    var value = CloudSaveStatus.unknown
                    value.state = .needsConfiguration
                    cloudSaveStatuses[key] = value
                    return
                }
                let value = try await services.cloudSaveCoordinator.inspect(request)
                cloudSaveStatuses[key] = value
            } catch {
                cloudSaveStatuses[key] = cloudSaveFailureStatus(
                    error: error,
                    existing: cloudSaveStatuses[key]
                )
            }
        }
    }

    func updateCloudSavePath(for applicationID: UUID, windowsPath: String?) async throws {
        guard let application = application(id: applicationID),
              let environmentRecord = environment(id: application.environmentID),
              let prefixPath = environmentRecord.prefixPath else {
            throw CloudSaveError.invalidConfiguration
        }
        let value = windowsPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value, !value.isEmpty {
            guard CloudSavePathResolver.resolveWindowsPath(
                value,
                prefixURL: URL(fileURLWithPath: prefixPath, isDirectory: true)
            ) != nil else {
                throw CloudSaveError.invalidConfiguration
            }
        }
        var configuration = await services.advancedConfigurationStore.configuration(for: applicationID)
        configuration.cloudSaveWindowsPath = value?.isEmpty == false ? CloudSavePathResolver.normalizedWindowsPath(value!) : nil
        configuration.updatedAt = .now
        try await updateAdvancedConfiguration(configuration)
        if let game = application.storeReference.flatMap({ reference in
            storeGames.first { $0.storeReference == reference }
        }) {
            cloudSaveStatuses[game.storeReference] = .unknown
            refreshCloudSaveStatus(for: game)
        }
    }

    func setAutomaticCloudSaveSync(_ enabled: Bool, for applicationID: UUID) async throws {
        var configuration = await services.advancedConfigurationStore.configuration(for: applicationID)
        configuration.automaticCloudSaveSync = enabled
        configuration.updatedAt = .now
        try await updateAdvancedConfiguration(configuration)
    }

    func syncCloudSaves(for game: StoreLibraryGame, direction: CloudSaveSyncDirection = .automatic) {
        guard game.provider == .gog,
              let application = linkedApplication(for: game),
              application.status != .running,
              !application.status.isBusy else { return }
        let key = game.storeReference
        guard cloudSaveTasks[key] == nil else { return }
        var status = cloudSaveStatuses[key] ?? .unknown
        status.state = .syncing
        cloudSaveStatuses[key] = status
        cloudSaveTasks[key] = Task { [weak self] in
            guard let self else { return }
            defer { cloudSaveTasks[key] = nil }
            do {
                guard let request = await makeCloudSaveRequest(for: game, requireLocalDirectory: true),
                      let localDirectory = request.localDirectory else {
                    var value = cloudSaveStatuses[key] ?? .unknown
                    value.state = .needsConfiguration
                    cloudSaveStatuses[key] = value
                    return
                }
                try await backupBeforeCloudSaveSync(applicationID: request.applicationID, localDirectory: localDirectory)
                let result = try await services.cloudSaveCoordinator.sync(request, direction: direction)
                cloudSaveStatuses[key] = result.status
            } catch {
                cloudSaveStatuses[key] = cloudSaveFailureStatus(
                    error: error,
                    existing: cloudSaveStatuses[key]
                )
            }
        }
    }

    func openCloudSaveFolder(for game: StoreLibraryGame) {
        guard let url = cloudSaveStatuses[game.storeReference]?.resolvedURL else { return }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    private func makeCloudSaveRequest(
        for game: StoreLibraryGame,
        requireLocalDirectory: Bool
    ) async -> CloudSaveRequest? {
        guard game.provider == .gog,
              let application = linkedApplication(for: game),
              let environmentRecord = environment(id: application.environmentID),
              let prefixPath = environmentRecord.prefixPath,
              let installation = installation(for: game),
              installation.platform == .windows,
              installation.state == .installed else { return nil }
        let configuration = await services.advancedConfigurationStore.configuration(for: application.id)
        let prefixURL = URL(fileURLWithPath: prefixPath, isDirectory: true)
        let resolution = await Task.detached(priority: .utility) {
            CloudSavePathResolver.resolve(
                configuredWindowsPath: configuration.cloudSaveWindowsPath,
                previouslyDetectedWindowsPath: configuration.detectedCloudSaveWindowsPath,
                gameName: game.name,
                prefixURL: prefixURL
            )
        }.value
        guard !requireLocalDirectory || resolution != nil else { return nil }
        if let resolution,
           resolution.source == .detected,
           configuration.detectedCloudSaveWindowsPath != resolution.windowsPath {
            var updatedConfiguration = configuration
            updatedConfiguration.detectedCloudSaveWindowsPath = resolution.windowsPath
            updatedConfiguration.updatedAt = .now
            try? await updateAdvancedConfiguration(updatedConfiguration)
        }
        return CloudSaveRequest(
            applicationID: application.id,
            game: game,
            localDirectory: resolution?.resolvedURL,
            path: resolution,
            location: resolution.map { CloudSaveLocationIdentity(windowsPath: $0.windowsPath, prefixURL: prefixURL) },
            namespace: CloudSaveDefaults.namespace
        )
    }

    private func backupBeforeCloudSaveSync(applicationID: UUID, localDirectory: URL) async throws {
        do {
            _ = try await createSaveBackup(
                for: applicationID,
                trigger: .beforeCloudSaveSync,
                additionalLocations: [localDirectory]
            )
        } catch let error as SaveManagerError {
            if case .noSaveData = error { return }
            throw error
        }
    }

    /// Downloads newer cloud saves before a launch. The cloud is optional for
    /// playing, so being offline, signed out or without cloud support never
    /// keeps the game from starting. Only a conflict does: the player has to
    /// choose a copy before the game writes to one of them.
    func syncCloudSavesBeforeLaunch(for game: StoreLibraryGame) async throws {
        let application = linkedApplication(for: game)
        guard let application else { return }
        if let pendingTask = cloudSaveTasks[game.storeReference] {
            await pendingTask.value
        }
        let configuration = await services.advancedConfigurationStore.configuration(for: application.id)
        guard configuration.automaticCloudSaveSync else { return }
        guard let request = await makeCloudSaveRequest(for: game, requireLocalDirectory: false),
              let localDirectory = request.localDirectory else { return }
        let key = game.storeReference
        var status = cloudSaveStatuses[key] ?? .unknown
        status.state = .syncing
        cloudSaveStatuses[key] = status
        do {
            try await backupBeforeCloudSaveSync(applicationID: application.id, localDirectory: localDirectory)
            let result = try await services.cloudSaveCoordinator.sync(request, direction: .automatic)
            cloudSaveStatuses[key] = result.status
        } catch {
            cloudSaveStatuses[key] = cloudSaveFailureStatus(error: error, existing: cloudSaveStatuses[key])
            try Task.checkCancellation()
            if case CloudSaveError.conflict = error { throw error }
        }
    }

    private func cloudSaveFailureStatus(
        error: Error,
        existing: CloudSaveStatus?
    ) -> CloudSaveStatus {
        var value = existing ?? .unknown
        if case let CloudSaveError.conflict(local, cloud) = error {
            value.state = .conflict
            value.local = local
            value.cloud = cloud
        } else if (error as? CloudSaveError)?.requiresReauthentication == true
                    || (error as? GOGServiceError)?.requiresReauthentication == true {
            value.state = .reauthenticationRequired(SecretRedactor.redact(error.localizedDescription))
        } else if case CloudSaveError.invalidConfiguration = error {
            value.state = .needsConfiguration
        } else {
            value.state = .failed(SecretRedactor.redact(error.localizedDescription))
        }
        if value.windowsPath == nil {
            value.windowsPath = existing?.windowsPath
        }
        return value
    }

    func detectedSaveLocations(for applicationID: UUID) async -> [GameSaveLocation] {
        guard let application = application(id: applicationID) else { return [] }
        let executableURL = URL(fileURLWithPath: application.executablePath).standardizedFileURL
        let installationURL = storeGames.first(where: { $0.storeReference == application.storeReference })
            .flatMap { installedLocation(for: $0) }
            ?? executableURL.deletingLastPathComponent()
        let environmentURL = environment(id: application.environmentID)?.prefixPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let advanced = await services.advancedConfigurationStore.configuration(for: applicationID)
        let trace = OperationTraceID()
        operationStates[trace] = BorealOperationState(id: trace, kind: .scanningSaves, progress: 0, phase: "Scanning known save locations")
        let locations = await services.gameSaveManager.detect(
            applicationID: applicationID,
            installationURL: installationURL,
            prefixURL: environmentURL,
            manualRelativePaths: advanced.manualSavePaths
        )
        operationStates[trace] = BorealOperationState(id: trace, kind: .scanningSaves, progress: 1, phase: "Save location scan complete", canCancel: false)
        return locations
    }

    func saveBackups(for applicationID: UUID) async -> [GameSaveBackup] {
        await services.gameSaveManager.backups(for: applicationID, gameKey: application(id: applicationID).flatMap(saveBackupGameKey))
    }

    private func saveBackupGameKey(for application: WindowsApplication) -> String? {
        guard let provider = application.storeProvider, let externalID = application.storeExternalID else { return nil }
        return "\(provider.rawValue)::\(externalID)"
    }

    /// Call before removing a prefix. Having nothing to back up is fine; a
    /// backup that failed is not, because the prefix holds the only copy.
    func backUpSavesBeforeRemovingPrefix(for applicationID: UUID, trigger: SaveBackupTrigger) async throws {
        do {
            _ = try await createSaveBackup(for: applicationID, trigger: trigger)
        } catch SaveManagerError.noSaveData {
        } catch {
            throw SaveManagerError.backupRequired(error.localizedDescription)
        }
    }

    /// Copies the player's files into a replacement prefix before the game is
    /// switched over. Throws while the old prefix is still intact and in use.
    func migrateSaves(for applicationID: UUID, from environmentID: UUID, to replacement: ManagedBorealEnvironment) async throws {
        guard let oldPrefixPath = environment(id: environmentID)?.prefixPath else { return }
        let configuration = await services.advancedConfigurationStore.configuration(for: applicationID)
        let cloudPaths = [configuration.cloudSaveWindowsPath, configuration.detectedCloudSaveWindowsPath]
            .compactMap { $0 }
            .map(CloudSavePathResolver.normalizedWindowsPath)
            .filter { $0.lowercased().hasPrefix("c:\\") }
            .map { "drive_c/" + $0.dropFirst(3).replacingOccurrences(of: "\\", with: "/") }
        let additional = configuration.manualSavePaths.map { $0.replacingOccurrences(of: "\\", with: "/") } + cloudPaths
        let newPrefix = replacement.prefixURL
        try await Task.detached(priority: .userInitiated) {
            _ = try PrefixSaveMigrator.migrate(
                from: URL(fileURLWithPath: oldPrefixPath, isDirectory: true),
                to: newPrefix,
                additionalRelativePaths: additional
            )
        }.value
    }

    /// Whether a game or its files live inside this environment. After a
    /// rebuild a game can use another prefix and still be installed in the
    /// `drive_c` of this one.
    func environmentHoldsInstalledFiles(_ environmentID: UUID) -> Bool {
        guard let rootPath = environment(id: environmentID)?.rootPath else { return false }
        let root = URL(fileURLWithPath: rootPath).standardizedFileURL.path + "/"
        var paths: [String] = applications.map(\.executablePath)
        for application in applications { paths += (application.auxiliaryExecutables ?? []).map(\.executablePath) }
        for installation in installations where installation.state.representsAnInstallation {
            paths.append(StoragePathResolver.resolve(installation.location, layout: storageLayout).path)
        }
        return paths.contains { URL(fileURLWithPath: $0).standardizedFileURL.path.hasPrefix(root) }
    }

    /// Removes an environment nothing uses any more.
    func removeReplacedEnvironment(_ environmentID: UUID) async throws {
        guard applications.allSatisfy({ $0.environmentID != environmentID }),
              !environmentHoldsInstalledFiles(environmentID),
              let record = environment(id: environmentID),
              let managed = managedEnvironment(from: record) else { return }
        try await services.environmentManager.remove(managed)
        environments.removeAll { $0.id == environmentID }
        save()
    }

    func pruneSaveBackups(for applicationID: UUID, policy: SaveBackupRetentionPolicy = .default) async throws {
        _ = try await services.gameSaveManager.prune(applicationID: applicationID, policy: policy)
    }

    func createSaveBackup(
        for applicationID: UUID,
        trigger: SaveBackupTrigger = .manual,
        additionalLocations: [URL] = []
    ) async throws -> GameSaveBackup {
        guard let application = application(id: applicationID) else { throw SaveManagerError.noSaveData }
        let executableURL = URL(fileURLWithPath: application.executablePath).standardizedFileURL
        let installationURL = storeGames.first(where: { $0.storeReference == application.storeReference })
            .flatMap { installedLocation(for: $0) }
            ?? executableURL.deletingLastPathComponent()
        let environmentURL = environment(id: application.environmentID)?.prefixPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let locations = await detectedSaveLocations(for: applicationID)
        let detectedAbsoluteLocations = locations.compactMap { location -> URL? in
            if let environmentURL, location.relativePath.lowercased().hasPrefix("drive_c/") {
                return environmentURL.appending(path: location.relativePath, directoryHint: .isDirectory)
            }
            return installationURL.appending(path: location.relativePath, directoryHint: .isDirectory)
        }
        var seenLocations = Set<String>()
        let absoluteLocations = (detectedAbsoluteLocations + additionalLocations).filter {
            seenLocations.insert($0.standardizedFileURL.path).inserted
        }
        let trace = OperationTraceID()
        operationStates[trace] = BorealOperationState(id: trace, kind: .creatingSaveBackup, progress: 0, phase: "Backing up detected save locations")
        do {
            let backup = try await services.gameSaveManager.backup(
                applicationID: applicationID,
                locations: absoluteLocations,
                trigger: trigger,
                traceID: trace,
                gameKey: saveBackupGameKey(for: application),
                installationURL: installationURL
            )
            try? await pruneSaveBackups(for: applicationID)
            operationStates[trace] = BorealOperationState(id: trace, kind: .creatingSaveBackup, progress: 1, phase: "Save backup created", canCancel: false)
            return backup
        } catch {
            operationStates[trace] = BorealOperationState(id: trace, kind: .creatingSaveBackup, progress: nil, phase: error.localizedDescription, canCancel: false)
            throw error
        }
    }

    /// The backup may come from an earlier installation of the same game.
    func restoreSaveBackup(_ backup: GameSaveBackup, for applicationID: UUID) async throws {
        guard let application = application(id: applicationID) else { throw SaveManagerError.invalidBackup }
        guard application.status != .running, activeSessions[applicationID] == nil else { throw SaveManagerError.gameIsRunning }
        let executableURL = URL(fileURLWithPath: application.executablePath).standardizedFileURL
        let installationURL = storeGames.first(where: { $0.storeReference == application.storeReference })
            .flatMap { installedLocation(for: $0) }
            ?? executableURL.deletingLastPathComponent()
        let prefixURL = environment(id: application.environmentID)?.prefixPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let trace = backup.traceID
        operationStates[trace] = BorealOperationState(id: trace, kind: .creatingSaveBackup, progress: 0, phase: "Restoring save backup")
        do {
            try await services.gameSaveManager.restore(backup, prefixURL: prefixURL, installationURL: installationURL)
            operationStates[trace] = BorealOperationState(id: trace, kind: .creatingSaveBackup, progress: 1, phase: "Save backup restored", canCancel: false)
        } catch {
            operationStates[trace] = BorealOperationState(id: trace, kind: .creatingSaveBackup, progress: nil, phase: error.localizedDescription, canCancel: false)
            throw error
        }
    }
}
