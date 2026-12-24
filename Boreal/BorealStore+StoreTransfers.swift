import Foundation

extension BorealStore {
    func retry(_ id: UUID) {
        guard let index = applications.firstIndex(where: { $0.id == id }) else { return }
        applications[index].status = .ready
        toggleRunning(id)
    }

    func updateInstallation(_ stage: InstallationStage) {
        if let previous = installation.stage { installation.completedStages.insert(previous) }
        installation.stage = stage
    }

    func storeOperationKey(for game: StoreLibraryGame) -> String {
        "\(game.provider.rawValue)::\(game.externalID)"
    }

    func defaultGameInstallationRoot(for provider: GameLibraryProvider) -> URL {
        gameInstallationBaseRoot
            .appending(path: provider == .epic ? "Epic" : provider.rawValue, directoryHint: .isDirectory)
    }

    var gameInstallationBaseRoot: URL {
        if let path = UserDefaults.standard.string(forKey: Self.gameInstallationRootDefaultsKey),
           !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        return storageURL.deletingLastPathComponent()
            .appending(path: "Games", directoryHint: .isDirectory)
    }

    nonisolated static func gameInstallationDestinationIsAvailable(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        let components = standardized.pathComponents
        if components.count >= 3, components[1] == "Volumes" {
            let volumeRoot = URL(fileURLWithPath: "/Volumes", isDirectory: true)
                .appending(path: components[2], directoryHint: .isDirectory)
            guard FileManager.default.fileExists(atPath: volumeRoot.path) else { return false }
        }

        var candidate = standardized
        while !FileManager.default.fileExists(atPath: candidate.path), candidate.path != "/" {
            candidate.deleteLastPathComponent()
        }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
            && FileManager.default.isWritableFile(atPath: candidate.path)
    }

    var gamesNeedingRelocation: [StoreLibraryGame] {
        storeGames.filter { game in
            guard installation(for: game)?.state == .installed,
                  [.epic, .gog].contains(game.provider),
                  let path = installedLocation(for: game)?.path else { return false }
            let destination = defaultGameInstallationRoot(for: game.provider).standardizedFileURL.path
            let installed = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
            return installed != destination && !installed.hasPrefix(destination + "/")
        }
    }

    func moveInstalledGamesToPreferredLocation() {
        guard gameRelocationProgress == nil else { return }
        let games = gamesNeedingRelocation
        guard !games.isEmpty else { return }
        let references = Set(games.map(\.storeReference))
        let busyApplication = applications.contains {
            guard let provider = $0.storeProvider, let externalID = $0.storeExternalID else { return false }
            return references.contains(StoreReference(provider: provider, externalID: externalID))
                && ($0.status == .running || $0.status.isBusy)
        }
        let busyDownload = games.contains { storeGameOperations[storeOperationKey(for: $0)] != nil }
        guard !busyApplication, !busyDownload else {
            presentedIssue = BorealIssue(
                title: String(localized: "Games are currently in use", table: "Errors"),
                stage: String(localized: "Preparing to move installed games.", table: "Errors"),
                recovery: String(localized: "Close the affected games and wait for their downloads or updates to finish, then try again.", table: "Errors"),
                technicalDetails: "Affected games: \(games.map(\.name).joined(separator: ", "))"
            )
            return
        }
        let roots = Set(games.map { defaultGameInstallationRoot(for: $0.provider) })
        guard roots.allSatisfy(Self.gameInstallationDestinationIsAvailable) else {
            presentedIssue = BorealIssue(
                title: String(localized: "The new game location is unavailable", table: "Errors"),
                stage: String(localized: "Preparing to move installed games.", table: "Errors"),
                recovery: String(localized: "Connect the selected disk or choose another location.", table: "Errors"),
                technicalDetails: gameInstallationBaseRoot.path
            )
            return
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                for (offset, game) in games.enumerated() {
                    gameRelocationProgress = "Moving \(game.name) (\(offset + 1) of \(games.count))…"
                    try await moveInstalledGame(game)
                }
                gameRelocationProgress = nil
                SoundService.shared.play(.confirmation)
            } catch {
                gameRelocationProgress = nil
                present(error, title: String(localized: "Games couldn’t be moved", table: "Errors"), stage: String(localized: "Moving installed games to the new location", table: "Errors"))
            }
        }
    }

    private func moveInstalledGame(_ game: StoreLibraryGame) async throws {
        guard storeGames.contains(where: { $0.id == game.id }),
              installation(for: game)?.state == .installed,
              let oldPath = installedLocation(for: game)?.path else { return }
        let oldURL = URL(fileURLWithPath: oldPath, isDirectory: true).standardizedFileURL
        let newURL: URL
        switch game.provider {
        case .epic:
            newURL = try await services.epicLibrary.moveInstallation(
                appID: game.externalID,
                destinationRoot: defaultGameInstallationRoot(for: .epic)
            )
        case .gog:
            let root = defaultGameInstallationRoot(for: .gog)
            newURL = try await Task.detached(priority: .utility) {
                try Self.moveGOGInstallation(game, from: oldURL, destinationRoot: root)
            }.value
        default:
            return
        }
        guard let index = storeGames.firstIndex(where: { $0.id == game.id }) else { return }
        replaceInstallationPath(from: oldURL, to: newURL, gameIndex: index)
        save()
        refreshGameDiskStorage(for: storeGames[index])
    }

    nonisolated private static func moveGOGInstallation(
        _ game: StoreLibraryGame,
        from installationURL: URL,
        destinationRoot root: URL
    ) throws -> URL {
        var container = installationURL
        while container.path != "/", container.lastPathComponent != game.externalID {
            container.deleteLastPathComponent()
        }
        if container.lastPathComponent != game.externalID { container = installationURL }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let destination = root.appending(path: game.externalID, directoryHint: .isDirectory)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        let staging = root.appending(path: ".moving-\(game.id.uuidString)", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: container, to: staging)
        do {
            try FileManager.default.moveItem(at: staging, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        // The complete copy is already published. If deleting the source fails,
        // keep both copies rather than risking the only valid installation.
        try? FileManager.default.removeItem(at: container)
        let relativeSuffix = installationURL.path.dropFirst(container.path.count)
        return URL(fileURLWithPath: destination.path + relativeSuffix, isDirectory: true)
    }

    private func replaceInstallationPath(from oldURL: URL, to newURL: URL, gameIndex: Int) {
        let oldPath = oldURL.path
        let newPath = newURL.path
        storeGames[gameIndex].installPath = newPath
        storeGames[gameIndex].storageBytes = GameStorage.allocatedSize(of: newURL)
        recordInstallation(
            for: storeGames[gameIndex],
            location: newURL,
            platform: installedPlatform(for: storeGames[gameIndex]) ?? .windows
        )
        for index in applications.indices {
            guard applications[index].storeProvider == storeGames[gameIndex].provider,
                  applications[index].storeExternalID == storeGames[gameIndex].externalID else { continue }
            if applications[index].executablePath == oldPath || applications[index].executablePath.hasPrefix(oldPath + "/") {
                applications[index].executablePath = newPath + applications[index].executablePath.dropFirst(oldPath.count)
            }
        }
    }

    func updateStoreDownload(_ progress: StoreGameOperationProgress, key: String, token: UUID) {
        guard storeOperationTokens[key] == token else { return }
        var progress = progress
        let previousProgress = storeGameOperations[key]?.progress ?? storeDownloadRecords[key]?.lastProgress
        let knownTotal = storeGames.first(where: { storeOperationKey(for: $0) == key })?.sizeEstimate?.downloadBytes
        if progress.totalBytes == nil {
            progress.totalBytes = previousProgress?.totalBytes ?? knownTotal
        }
        if progress.total == nil, let totalBytes = progress.totalBytes {
            progress.total = StoreGameOperationProgress.byteCountString(totalBytes)
        }
        if progress.fractionCompleted == nil {
            progress.fractionCompleted = previousProgress?.fractionCompleted
        }
        if progress.estimatedTimeRemaining == nil,
           progress.phase == previousProgress?.phase {
            progress.estimatedTimeRemaining = previousProgress?.estimatedTimeRemaining
        }
        if progress.networkBytesPerSecond == nil,
           progress.phase == previousProgress?.phase {
            progress.networkBytesPerSecond = previousProgress?.networkBytesPerSecond
        }
        if progress.diskBytesPerSecond == nil,
           progress.phase == previousProgress?.phase {
            progress.diskBytesPerSecond = previousProgress?.diskBytesPerSecond
        }
        if progress.transferredBytes == nil,
           let fraction = progress.fractionCompleted,
           let totalBytes = progress.totalBytes {
            progress.transferredBytes = Int64((Double(totalBytes) * min(max(fraction, 0), 1)).rounded())
        }
        if progress.transferredBytes == nil {
            progress.transferredBytes = previousProgress?.transferredBytes
        }
        if progress.transferred == nil, let transferredBytes = progress.transferredBytes {
            progress.transferred = StoreGameOperationProgress.byteCountString(transferredBytes)
        }
        if var record = storeDownloadRecords[key] {
            if let startedAt = record.lastProgress?.startedAt { progress.startedAt = startedAt }
            record.status = .downloading
            record.lastProgress = progress
            record.lastError = nil
            record.updatedAt = .now
            var samples = record.samples ?? []
            if progress.networkBytesPerSecond != nil || progress.diskBytesPerSecond != nil,
               samples.last.map({ Date.now.timeIntervalSince($0.timestamp) >= 1 }) != false {
                samples.append(StoreDownloadSample(
                    timestamp: .now,
                    networkBytesPerSecond: progress.networkBytesPerSecond,
                    diskBytesPerSecond: progress.diskBytesPerSecond
                ))
                if samples.count > 120 {
                    samples.removeFirst(samples.count - 120)
                }
                record.samples = samples
            }
            storeDownloadRecords[key] = record
            let now = Date()
            if lastDownloadRecordSave[key].map({ now.timeIntervalSince($0) >= 2 }) != false {
                lastDownloadRecordSave[key] = now
                save()
            }
        }
        storeGameOperations[key] = .installing(progress)
    }

    func initialDownloadProgress(message: String, game: StoreLibraryGame) -> StoreGameOperationProgress {
        var progress = StoreGameOperationProgress(message: message, fractionCompleted: nil)
        if let totalBytes = game.sizeEstimate?.downloadBytes {
            progress.totalBytes = totalBytes
            progress.total = StoreGameOperationProgress.byteCountString(totalBytes)
        }
        return progress
    }

    func updateSteamPreparation(_ stage: InstallationStage, key: String, token: UUID) {
        guard storeOperationTokens[key] == token else { return }
        let stages = InstallationStage.allCases
        let index = stages.firstIndex(of: stage) ?? 0
        let fraction = Double(index) / Double(max(stages.count, 1))
        updateStoreDownload(StoreGameOperationProgress(
            message: stage.userMessage,
            fractionCompleted: fraction,
            phase: .installing
        ), key: key, token: token)
    }

    func updateEnvironmentPreparation(_ message: String, fraction: Double, key: String, token: UUID) {
        guard storeOperationTokens[key] == token else { return }
        storeGameOperations[key] = .preparingEnvironment(StoreGameOperationProgress(
            message: message,
            fractionCompleted: fraction
        ))
    }

    func finishCancelledStoreOperation(key: String, token: UUID) {
        guard storeOperationTokens[key] == token else { return }
        storeOperationTasks[key] = nil
        storeOperationTokens[key] = nil
        storeGameOperations[key] = nil
    }

    func preserveDiagnosticsAndRemoveFailedEnvironment(
        _ environment: ManagedBorealEnvironment?
    ) async -> EnvironmentFailureDiagnostics? {
        guard let environment else { return nil }
        let diagnostics = await services.environmentManager.preserveFailureDiagnostics(environment)
        try? await services.environmentManager.remove(environment)
        return diagnostics
    }

    func present(
        _ error: Error,
        title: String,
        stage: String,
        retryApplicationID: UUID? = nil,
        diagnostics: EnvironmentFailureDiagnostics? = nil
    ) {
        SoundService.shared.play(.error)
        presentedIssue = BorealIssue(
            title: title,
            stage: stage,
            recovery: String(localized: .Errors.tryAgainRecovery),
            technicalDetails: SecretRedactor.redact(diagnostics?.technicalDetails(for: error) ?? error.localizedDescription),
            retryApplicationID: retryApplicationID
        )
    }
}
