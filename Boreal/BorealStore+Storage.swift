import Foundation

extension BorealStore {
    func environment(id: UUID) -> WindowsEnvironment? { environments.first { $0.id == id } }

    func installation(for game: StoreLibraryGame) -> GameInstallation? {
        let usesImportedExecutable = linkedApplication(for: game)?.installerPath == "existing-installation"
        if game.provider == .steam, usesSteamOnM1Wine, !usesImportedExecutable {
            // This client owns its installations. Project its current manifest
            // instead of a stale record from a previous managed Steam bottle.
            // An explicitly imported executable is its own installation and
            // must use the path recorded when it was linked to this game.
            let directory = steamGameDirectories.value(for: game.externalID) {
                SteamOnM1Wine.installedGameDirectory(appID: game.externalID)
            }
            guard let location = directory else { return nil }
            return GameInstallation(
                id: game.id, gameID: game.id, storeReference: game.storeReference,
                displayName: game.name,
                location: StoragePathResolver.location(for: location, layout: storageLayout),
                platform: .windows, preparationState: .ready
            )
        }
        return installations.first {
            $0.gameID == game.id || $0.storeReference == game.storeReference
        }
    }

    func installedLocation(for game: StoreLibraryGame) -> URL? {
        guard let installation = installation(for: game), installation.state.representsAnInstallation else { return nil }
        // Finding a game on another disk resolves its volume and bookmark.
        guard case .external = installation.location, installation.volumeIdentity != nil else {
            return InstallationStateResolver.resolvedLocation(for: installation, layout: storageLayout)
        }
        return externalGameLocations.value(for: installation) {
            InstallationStateResolver.resolvedLocation(for: installation, layout: storageLayout)
        }
    }

    func installedPlatform(for game: StoreLibraryGame) -> StoreGameInstallationPlatform? {
        installation(for: game)?.platform
    }

    func installedSize(for game: StoreLibraryGame) -> Int64? {
        installation(for: game)?.installedSize
    }

    func isInstalled(_ game: StoreLibraryGame) -> Bool {
        installation(for: game)?.state == .installed
    }

    /// Builds the provider payload from the canonical installation record.
    /// Provider adapters still accept `StoreLibraryGame` for API compatibility,
    /// but they never need to read a stale legacy install path.
    func canonicalStoreGame(_ game: StoreLibraryGame) -> StoreLibraryGame {
        guard let installation = installation(for: game) else { return game }
        var value = game
        value.isInstalled = installation.state.representsAnInstallation
        value.installPath = InstallationStateResolver.resolvedLocation(for: installation, layout: storageLayout).path
        value.installedPlatform = installation.platform
        value.storageBytes = installation.installedSize
        return value
    }

    func hasInstallation(_ game: StoreLibraryGame) -> Bool {
        installation(for: game)?.state.representsAnInstallation == true
    }

    var managedStorageLayout: BorealStorageLayout { storageLayout }

    func refreshGameDiskStorage(for game: StoreLibraryGame) {
        let gameID = game.id
        let installation = installations.first(where: {
            $0.gameID == game.id || $0.storeReference == game.storeReference
        })
        let gamePath = installation.map { InstallationStateResolver.resolvedLocation(for: $0, layout: storageLayout) }
        let linked = linkedApplication(for: game)
        let environmentID = linked?.environmentID ?? installation?.environmentID
        let prefixPath = environmentID.flatMap { environment(id: $0)?.prefixPath }.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let supportPath = storageURL.deletingLastPathComponent()
        Task.detached(priority: .utility) { [weak self] in
            let report = GameDiskStorage.report(
                gameURL: gamePath,
                prefixURL: prefixPath,
                applicationSupportURL: supportPath,
                environmentID: environmentID
            )
            await MainActor.run { [weak self] in self?.gameDiskReports[gameID] = report }
        }
    }

    func gameDiskReport(for game: StoreLibraryGame) -> GameDiskStorageReport? { gameDiskReports[game.id] }

    func performAutomaticStorageMaintenance(now: Date = .now) async {
        guard usesLayeredStorage, libraryLoadedCompletely else { return }

        let fileManager = FileManager.default
        var removedEnvironmentCount = 0
        var removedRuntimeCount = 0
        var removedModPreviewCount = 0
        var freedBytes: Int64 = 0
        var skippedRuntimeCleanup = false
        let incompleteAge: TimeInterval = 24 * 60 * 60
        let duplicateAge: TimeInterval = 7 * 24 * 60 * 60

        let installationEnvironmentIDs = Set(installations.compactMap(\.environmentID))
        let applicationEnvironmentIDs = Set(applications.map(\.environmentID))
        let inMemoryActiveEnvironmentIDs = Set(activeEnvironments.values.map(\.id))
            .union(activeSessions.values.map(\.environmentID))
        let linkedEnvironmentIDs = applicationEnvironmentIDs
            .union(installationEnvironmentIDs)
            .union(inMemoryActiveEnvironmentIDs)
        let linkedNames = Set(environments
            .filter { linkedEnvironmentIDs.contains($0.id) }
            .flatMap { record in
                [record.name, managedEnvironment(from: record)?.configuration.name]
                    .compactMap { $0 }
                    .map { automaticCleanupName($0) }
            }
            .filter { !$0.isEmpty })
        let installedRuntimeLookup = try? await services.runtimeManager.installedRuntimes()
        let installedRuntimes = installedRuntimeLookup ?? []
        let runtimesByID = Dictionary(installedRuntimes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        skippedRuntimeCleanup = installedRuntimeLookup == nil

        for record in environments {
            guard !linkedEnvironmentIDs.contains(record.id),
                  !environmentHoldsInstalledFiles(record.id),
                  let managed = managedEnvironment(from: record),
                  managed.rootURL.deletingLastPathComponent().standardizedFileURL == storageLayout.environmentsURL.standardizedFileURL,
                  (try? managed.rootURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
                  let modifiedAt = automaticCleanupDate(for: managed.rootURL.appending(path: "environment.json")),
                  fileManager.fileExists(atPath: managed.rootURL.path) else { continue }

            let isTemporary = managed.purpose == .temporary
            let isIncomplete = ![.sharedStore, .launcher].contains(managed.purpose)
                && [.created, .initializing, .invalid].contains(managed.state)
            let isStaleDuplicate = managed.purpose == .game
                && managed.state == .ready
                && linkedNames.contains(automaticCleanupName(managed.configuration.name))
            let requiredAge = isStaleDuplicate ? duplicateAge : incompleteAge
            guard (isTemporary || isIncomplete || isStaleDuplicate),
                  now.timeIntervalSince(modifiedAt) >= requiredAge else { continue }

            guard let runtime = runtimesByID[managed.runtimeID] else { continue }
            var probeEnvironment = managed
            if managed.state == .initializing {
                let stagingPrefix = managed.rootURL.appending(path: ".prefix-installing", directoryHint: .isDirectory)
                guard fileManager.fileExists(atPath: stagingPrefix.path) else { continue }
                probeEnvironment = ManagedBorealEnvironment(
                    schemaVersion: managed.schemaVersion,
                    id: managed.id,
                    configuration: managed.configuration,
                    runtimeID: managed.runtimeID,
                    rootURL: managed.rootURL,
                    prefixURL: stagingPrefix,
                    logsURL: managed.logsURL,
                    state: managed.state,
                    purpose: managed.purpose
                )
            }
            guard await services.processRunner.environmentSessionState(
                environment: probeEnvironment,
                runtime: runtime
            ) == .inactive else { continue }
            guard !isEnvironmentReferenced(managed.id) else { continue }

            let environmentBytes = await automaticStorageSize(at: managed.rootURL)
            guard !isEnvironmentReferenced(managed.id) else { continue }
            do {
                try await services.environmentManager.remove(managed)
                environments.removeAll { $0.id == managed.id }
                removedEnvironmentCount += 1
                freedBytes += environmentBytes
            } catch {
                // Keep the record and retry on the next launch if filesystem or prefix coordination blocks removal.
            }
        }

        if removedEnvironmentCount > 0 { save() }

        let retainedEnvironmentIDs = Set(environments.map(\.id))
        let snapshotResult = await services.environmentSnapshotManager.pruneSnapshots(
            retainingEnvironmentIDs: retainedEnvironmentIDs,
            maximumSnapshotsPerEnvironment: 2,
            maximumTotalBytes: 8 * 1_024 * 1_024 * 1_024,
            orphanGracePeriod: duplicateAge,
            now: now
        )
        freedBytes += snapshotResult.freedBytes

        let modPreviewResult = await pruneAbandonedModPreviews(olderThan: duplicateAge, now: now)
        removedModPreviewCount = modPreviewResult.count
        freedBytes += modPreviewResult.bytes

        if let latestIDs = newestRuntimeIDsByEngine(in: installedRuntimes),
           let onDiskEnvironmentRuntimeIDs = environmentRuntimeReferencesOnDisk() {
            let referencedRuntimeIDs = Set(environments.compactMap(\.runtimeID))
                .union(onDiskEnvironmentRuntimeIDs)
                .union(applications.compactMap { $0.compatibilityProfile?.runtimeIDOverride })
                .union(activeRuntimes.values.map(\.id))
            let runtimeCutoff = now.addingTimeInterval(-30 * 24 * 60 * 60)
            for runtime in installedRuntimes where !latestIDs.contains(runtime.id)
                && !referencedRuntimeIDs.contains(runtime.id) {
                guard runtime.origin == .catalog,
                      let installedAt = automaticCleanupDate(for: runtime.rootURL),
                      installedAt < runtimeCutoff,
                      (try? runtime.rootURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
                      !applications.contains(where: { $0.compatibilityProfile?.runtimeIDOverride == runtime.id }),
                      !activeRuntimes.values.contains(where: { $0.id == runtime.id }),
                      !environments.contains(where: { $0.runtimeID == runtime.id }) else { continue }
                let runtimeBytes = await automaticStorageSize(at: runtime.rootURL)
                guard !applications.contains(where: { $0.compatibilityProfile?.runtimeIDOverride == runtime.id }),
                      !activeRuntimes.values.contains(where: { $0.id == runtime.id }),
                      !environments.contains(where: { $0.runtimeID == runtime.id }) else { continue }
                do {
                    try await services.runtimeManager.remove(runtime)
                    runtimeDisplayNameOverrides.removeValue(forKey: runtime.id)
                    removedRuntimeCount += 1
                    freedBytes += runtimeBytes
                } catch {
                    // Immutable or busy runtimes remain available and are retried on a later launch.
                }
            }
            if removedRuntimeCount > 0 {
                save()
                await refreshRuntimeStatuses()
            }
        } else {
            skippedRuntimeCleanup = true
        }

        var cleanupActions: [String] = []
        let snapshotLabel = snapshotResult.removedCount == 1 ? "snapshot" : "snapshots"
        if snapshotResult.removedCount > 0 { cleanupActions.append("\(snapshotResult.removedCount) old \(snapshotLabel)") }
        if removedEnvironmentCount > 0 {
            cleanupActions.append("\(removedEnvironmentCount) stale environment\(removedEnvironmentCount == 1 ? "" : "s")")
        }
        if removedRuntimeCount > 0 { cleanupActions.append("\(removedRuntimeCount) unused old runtime\(removedRuntimeCount == 1 ? "" : "s")") }
        if removedModPreviewCount > 0 { cleanupActions.append("\(removedModPreviewCount) abandoned mod preview\(removedModPreviewCount == 1 ? "" : "s")") }

        if cleanupActions.isEmpty {
            automaticStorageMaintenanceSummary = skippedRuntimeCleanup
                ? "No stale data was removed. Runtime cleanup was skipped because installed versions couldn’t be compared safely."
                : "No stale data was removed. Boreal kept recent restore points and data within the inactivity checks."
        } else {
            let freed = freedBytes > 0 ? " Freed about \(formattedBytes(freedBytes))." : ""
            let skipped = skippedRuntimeCleanup
                ? " Runtime cleanup was skipped because installed versions or environment references couldn’t be checked safely."
                : ""
            automaticStorageMaintenanceSummary = "Removed \(cleanupActions.joined(separator: ", ")).\(freed)\(skipped)"
        }
    }

    private func pruneAbandonedModPreviews(olderThan age: TimeInterval, now: Date) async -> (count: Int, bytes: Int64) {
        let fileManager = FileManager.default
        guard let gameDirectories = try? fileManager.contentsOfDirectory(
            at: modManager.rootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return (0, 0) }

        var removedCount = 0
        var freedBytes: Int64 = 0
        for gameDirectory in gameDirectories {
            guard let gameID = UUID(uuidString: gameDirectory.lastPathComponent),
                  let gameValues = try? gameDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  gameValues.isDirectory == true,
                  gameValues.isSymbolicLink != true else { continue }
            let pendingDirectory = modManager.rootURL
                .appending(path: gameID.uuidString, directoryHint: .isDirectory)
                .appending(path: "Archives/.pending", directoryHint: .isDirectory)
            guard pendingDirectory.standardizedFileURL.path.hasPrefix(modManager.rootURL.standardizedFileURL.path + "/"),
                  let pendingValues = try? pendingDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  pendingValues.isDirectory == true,
                  pendingValues.isSymbolicLink != true,
                  let previews = try? fileManager.contentsOfDirectory(
                    at: pendingDirectory,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                  ) else { continue }

            for preview in previews {
                guard let values = try? preview.resourceValues(forKeys: [.isSymbolicLinkKey, .contentModificationDateKey]),
                      values.isSymbolicLink != true,
                      let modifiedAt = values.contentModificationDate,
                      !modOperationGameIDs.contains(gameID),
                      now.timeIntervalSince(modifiedAt) >= age else { continue }
                let previewBytes = await automaticStorageSize(at: preview)
                guard !modOperationGameIDs.contains(gameID) else { continue }
                do {
                    try fileManager.removeItem(at: preview)
                    removedCount += 1
                    freedBytes += previewBytes
                } catch {
                    continue
                }
            }
        }
        return (removedCount, freedBytes)
    }

    private func automaticCleanupDate(for url: URL) -> Date? {
        guard let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]) else { return nil }
        return values.contentModificationDate ?? values.creationDate
    }

    private func isEnvironmentReferenced(_ id: UUID) -> Bool {
        applications.contains { $0.environmentID == id }
            || installations.contains { $0.environmentID == id }
            || activeEnvironments.values.contains { $0.id == id }
            || activeSessions.values.contains { $0.environmentID == id }
            || environmentHoldsInstalledFiles(id)
    }

    private func automaticCleanupName(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private func environmentRuntimeReferencesOnDisk() -> Set<String>? {
        let root = storageLayout.environmentsURL.standardizedFileURL
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: root.path) else { return [] }
        guard let children = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        var runtimeIDs = Set<String>()
        for child in children {
            guard (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            guard let expectedID = UUID(uuidString: child.lastPathComponent),
                  let data = try? Data(contentsOf: child.appending(path: "environment.json")),
                  let managed = try? JSONDecoder().decode(ManagedBorealEnvironment.self, from: data),
                  managed.id == expectedID,
                  managed.rootURL.standardizedFileURL == child.standardizedFileURL else { return nil }
            runtimeIDs.insert(managed.runtimeID)
        }
        return runtimeIDs
    }

    private func newestRuntimeIDsByEngine(in runtimes: [InstalledRuntime]) -> Set<String>? {
        var newestIDs = Set<String>()
        for engine in RuntimeEngine.allCases {
            let group = runtimes.filter { $0.resolvedEngine == engine }
            guard !group.isEmpty else { continue }
            let versions = group.compactMap { numericRuntimeVersion($0.wineVersion) }
            guard versions.count == group.count, let firstVersion = versions.first else { return nil }
            var newestVersion = firstVersion
            for version in versions.dropFirst() where compareRuntimeVersions(version, newestVersion) == .orderedDescending {
                newestVersion = version
            }
            newestIDs.formUnion(group.filter {
                guard let version = numericRuntimeVersion($0.wineVersion) else { return false }
                return compareRuntimeVersions(version, newestVersion) == .orderedSame
            }.map(\.id))
        }
        return newestIDs
    }

    private func compareRuntimeVersions(_ lhs: [Int], _ rhs: [Int]) -> ComparisonResult {
        for index in 0..<max(lhs.count, rhs.count) {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left < right { return .orderedAscending }
            if left > right { return .orderedDescending }
        }
        return .orderedSame
    }

    private func automaticStorageSize(at url: URL) async -> Int64 {
        await Task.detached(priority: .utility) { () -> Int64 in
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]) else { return 0 }
            if values.isRegularFile == true {
                return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
            }
            return GameStorage.allocatedSize(of: url) ?? 0
        }.value
    }

    private func numericRuntimeVersion(_ value: String) -> [Int]? {
        guard let range = value.range(of: #"\d+(?:\.\d+){1,3}"#, options: .regularExpression) else { return nil }
        let components = value[range].split(separator: ".")
        let parsed = components.compactMap { Int($0) }
        return parsed.count == components.count ? parsed : nil
    }

    func clearGameDiskStorage(_ category: GameDiskStorageCategory, for game: StoreLibraryGame) {
        guard category != .gameFiles, category != .prefix,
              let report = gameDiskReports[game.id], diskStorageOperationIDs.insert(game.id).inserted else { return }
        Task { [weak self] in
            guard let self else { return }
            defer { diskStorageOperationIDs.remove(game.id) }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try GameDiskStorage.remove(category, from: report)
                }.value
                refreshGameDiskStorage(for: game)
            } catch {
                present(error, title: String(localized: "\(category.title) couldn’t be cleared", table: "Errors"), stage: String(localized: "Removing selected game storage", table: "Errors"))
            }
        }
    }

    func rebuildShaderCache(for game: StoreLibraryGame) { clearGameDiskStorage(.shaders, for: game) }
}
