import Foundation

extension BorealStore {
    func installEpicGame(_ game: StoreLibraryGame) {
        installStoreGame(game)
    }

    func installStoreGame(_ game: StoreLibraryGame, destinationRoot: URL? = nil) {
        guard game.resolvedEntitlementState.isUsable else {
            presentedIssue = BorealIssue(
                title: String(localized: "Store account is disconnected", table: "Errors"),
                stage: String(localized: "The entitlement for \(game.name) is not available.", table: "Errors"),
                recovery: String(localized: "Reconnect \(game.provider.rawValue) before installing this game. Existing local files were kept.", table: "Errors"),
                technicalDetails: "\(game.provider.rawValue):\(game.externalID)"
            )
            return
        }
        let platform = preferredStoreInstallationPlatform(for: game)
        startStoreGameInstallation(
            game,
            destinationRoot: destinationRoot ?? defaultGameInstallationRoot(for: game.provider),
            platform: platform
        )
    }

    /// Epic's catalog can advertise a macOS build, but Boreal's Epic launch
    /// contract is the managed Windows path returned by Legendary. Keep the
    /// catalog badge independent from the platform used for installation and
    /// launch preparation.
    func preferredStoreInstallationPlatform(for game: StoreLibraryGame) -> StoreGameInstallationPlatform {
        if game.provider == .epic { return .windows }
        return game.supportsNativeMacOS == true ? .nativeMacOS : .windows
    }

    func usesManagedRuntime(for game: StoreLibraryGame) -> Bool {
        preferredStoreInstallationPlatform(for: game) == .windows && game.provider != .steam
    }

    private func startStoreGameInstallation(
        _ game: StoreLibraryGame,
        destinationRoot: URL,
        platform: StoreGameInstallationPlatform
    ) {
        let key = storeOperationKey(for: game)
        guard [.epic, .gog].contains(game.provider), storeGameOperations[key] == nil else { return }
        guard Self.gameInstallationDestinationIsAvailable(destinationRoot) else {
            presentedIssue = BorealIssue(
                title: String(localized: "The game location is unavailable", table: "Errors"),
                stage: String(localized: "Preparing the installation destination.", table: "Errors"),
                recovery: String(localized: "Connect the selected disk or choose another game installation location in Settings → Storage.", table: "Errors"),
                technicalDetails: destinationRoot.path
            )
            return
        }
        let token = UUID()
        let previousRecord = storeDownloadRecords[key]
        var initialProgress = initialDownloadProgress(
            message: "Preparing \(game.provider.rawValue) download…",
            game: game
        )
        if let startedAt = previousRecord?.lastProgress?.startedAt {
            initialProgress.startedAt = startedAt
        }
        storeOperationTokens[key] = token
        SoundService.shared.play(.installationStarted)
        storeGameOperations[key] = .installing(initialProgress)
        let operationID = previousRecord?.operationID ?? UUID()
        storeDownloadRecords[key] = StoreDownloadRecord(
            provider: game.provider,
            externalID: game.externalID,
            destinationRootPath: destinationRoot.path,
            platform: platform,
            status: .downloading,
            lastProgress: initialProgress,
            samples: previousRecord?.samples,
            operationID: operationID,
            kind: .install,
            providerBuildID: game.sizeEstimate?.buildID,
            helperVersionUsed: helperVersion(for: game.provider),
            startedAt: previousRecord?.startedAt ?? .now
        )
        markInstallationInstalling(for: game, destinationRoot: destinationRoot, platform: platform)
        save()
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let update: @Sendable (StoreGameOperationProgress) async -> Void = { [weak self] progress in
                    await self?.updateStoreDownload(progress, key: key, token: token)
                }
                let root = destinationRoot
                let installationURL = try await services.installationService.install(
                    game,
                    destinationRoot: root,
                    platform: platform,
                    providerRegistry: services.storeProviders,
                    progress: update
                )
                try Task.checkCancellation()
                guard storeOperationTokens[key] == token else { return }
                guard let installationURL else {
                    throw GameStoreProviderError.installationMissing(game.provider)
                }
                guard let index = storeGames.firstIndex(where: { $0.id == game.id }) else {
                    throw GameStoreProviderError.installationMissing(game.provider)
                }
                storeGames[index].isInstalled = true
                storeGames[index].installPath = installationURL.path
                storeGames[index].installedPlatform = platform
                storeGames[index].storageBytes = GameStorage.allocatedSize(of: installationURL)
                recordInstallation(for: game, location: installationURL, platform: platform)
                save()
                storeGameOperations[key] = nil
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                storeDownloadRecords[key] = nil
                lastDownloadRecordSave[key] = nil
                save()
                SoundService.shared.play(.downloadCompleted)
                syncLibrary(game.provider)
            } catch is CancellationError {
                markInstallationFailed(for: game)
                finishCancelledStoreOperation(key: key, token: token)
            } catch {
                guard storeOperationTokens[key] == token else { return }
                markInstallationFailed(for: game)
                storeGameOperations[key] = .failed(SecretRedactor.redact(error.localizedDescription))
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                if var record = storeDownloadRecords[key] {
                    record.status = .failed
                    record.lastError = SecretRedactor.redact(error.localizedDescription)
                    record.updatedAt = .now
                    storeDownloadRecords[key] = record
                    save()
                }
                present(error, title: String(localized: "\(game.name) couldn’t be installed", table: "Errors"), stage: platform == .nativeMacOS
                    ? String(localized: "Downloading the native macOS build from \(game.provider.rawValue)", table: "Errors")
                    : String(localized: "Downloading the Windows build from \(game.provider.rawValue)", table: "Errors"))
            }
        }
        storeOperationTasks[key] = task
    }

    func storeGameOperation(for game: StoreLibraryGame) -> StoreGameOperationState? {
        storeGameOperations[storeOperationKey(for: game)]
    }

    func canResumeStoreGameOperation(_ game: StoreLibraryGame) -> Bool {
        storeDownloadRecords[storeOperationKey(for: game)] != nil
            && storeOperationTasks[storeOperationKey(for: game)] == nil
    }

    func storeDownloadRecord(for game: StoreLibraryGame) -> StoreDownloadRecord? {
        storeDownloadRecords[storeOperationKey(for: game)]
    }

    func storeOperation(for game: StoreLibraryGame) -> StoreOperation? {
        storeDownloadRecords[storeOperationKey(for: game)]?.operation
    }

    func resumeStoreGameOperation(_ game: StoreLibraryGame) {
        let key = storeOperationKey(for: game)
        guard let record = storeDownloadRecords[key], storeOperationTasks[key] == nil else { return }
        storeGameOperations[key] = nil
        startStoreGameInstallation(
            game,
            destinationRoot: URL(fileURLWithPath: record.destinationRootPath, isDirectory: true),
            platform: record.platform
        )
    }

    func loadCommunityCompatibility(for gameID: UUID) async {
        guard let game = storeGame(id: gameID), game.compatibility == nil else { return }
        guard game.supportsNativeMacOS != true,
              let profile = await services.communityCompatibility.profile(for: game),
              let index = storeGames.firstIndex(where: { $0.id == gameID }),
              storeGames[index].compatibility == nil else { return }
        storeGames[index].compatibility = profile
        if let appIndex = applications.firstIndex(where: {
            $0.storeProvider == game.provider && $0.storeExternalID == game.externalID && $0.compatibility == .unknown
        }) {
            applications[appIndex].compatibility = profile.tier.rating
            applications[appIndex].communityCompatibility = profile
        }
        save()
    }

    func enrichCompatibility(in games: [StoreLibraryGame]) async -> [StoreLibraryGame] {
        var result = games
        let candidates = games.indices.filter {
            games[$0].compatibility == nil && games[$0].supportsNativeMacOS != true
        }
        for start in stride(from: 0, to: candidates.count, by: 3) {
            let indices = Array(candidates[start..<min(start + 3, candidates.count)])
            let loaded = await withTaskGroup(of: (Int, CommunityCompatibility?).self) { group in
                for index in indices {
                    let game = games[index]
                    group.addTask { [services] in
                        (index, await services.communityCompatibility.profile(for: game))
                    }
                }
                var values: [(Int, CommunityCompatibility?)] = []
                for await value in group { values.append(value) }
                return values
            }
            for (index, profile) in loaded where profile != nil { result[index].compatibility = profile }
        }
        return result
    }

    var activeStoreGameOperations: [(game: StoreLibraryGame, state: StoreGameOperationState)] {
        storeGames.compactMap { game in
            storeGameOperation(for: game).map { (game, $0) }
        }
    }

    var hasResumableStoreGameOperations: Bool {
        activeStoreGameOperations.contains { $0.state.isResumable || canResumeStoreGameOperation($0.game) }
    }

    var hasPausableStoreGameOperations: Bool {
        activeStoreGameOperations.contains { $0.state.isCancellable }
    }

    func resumeAllStoreGameOperations() {
        for operation in activeStoreGameOperations where operation.state.isResumable || canResumeStoreGameOperation(operation.game) {
            resumeStoreGameOperation(operation.game)
        }
    }

    func pauseAllStoreGameOperations() {
        for operation in activeStoreGameOperations where operation.state.isCancellable {
            cancelStoreGameOperation(operation.game)
        }
    }

    func clearStoreGameOperation(for game: StoreLibraryGame) {
        let key = storeOperationKey(for: game)
        storeGameOperations[key] = nil
        storeOperationTokens[key] = nil
        storeDownloadRecords[key] = nil
        lastDownloadRecordSave[key] = nil
        save()
    }

    func cancelStoreGameOperation(_ game: StoreLibraryGame) {
        let key = storeOperationKey(for: game)
        let progress = storeGameOperations[key]?.progress ?? storeDownloadRecords[key]?.lastProgress
            ?? StoreGameOperationProgress(message: "Download paused", fractionCompleted: nil)
        storeOperationTasks[key]?.cancel()
        storeOperationTasks[key] = nil
        storeOperationTokens[key] = nil
        if var record = storeDownloadRecords[key] {
            record.status = .paused
            record.lastProgress = progress
            record.lastError = nil
            record.updatedAt = .now
            storeDownloadRecords[key] = record
            storeGameOperations[key] = .paused(progress, reason: "Paused. Downloaded files were kept and can be resumed.")
            save()
        } else {
            storeGameOperations[key] = nil
        }
    }

    func prepareEpicGame(_ game: StoreLibraryGame) {
        prepareStoreGame(game)
    }

    func supportsStoreGameUpdate(_ game: StoreLibraryGame) -> Bool {
        services.storeProviders.capabilities(for: game.provider).contains(.update)
    }

    func supportsStoreGameVerification(_ game: StoreLibraryGame) -> Bool {
        services.storeProviders.capabilities(for: game.provider).contains(.verify)
    }

    func updateStoreGame(_ game: StoreLibraryGame) {
        startStoreGameMaintenance(game, action: .update)
    }

    func verifyStoreGame(_ game: StoreLibraryGame) {
        startStoreGameMaintenance(game, action: .verify)
    }

    private enum StoreGameMaintenanceAction: Equatable {
        case update
        case verify

        var capability: GameStoreProviderCapabilities { self == .update ? .update : .verify }
        var initialMessage: String {
            self == .update
                ? String(localized: "Checking for updates…", table: "Errors")
                : String(localized: "Preparing file verification…", table: "Errors")
        }
        func failureTitle(for name: String) -> String {
            self == .update
                ? String(localized: "\(name) couldn’t be updated", table: "Errors")
                : String(localized: "\(name) couldn’t be verified", table: "Errors")
        }
        var phase: StoreGameOperationPhase { self == .update ? .preparing : .verifying }
    }

    private func startStoreGameMaintenance(_ game: StoreLibraryGame, action: StoreGameMaintenanceAction) {
        let key = storeOperationKey(for: game)
        let capabilities = services.storeProviders.capabilities(for: game.provider)
        guard isInstalled(game),
              game.resolvedEntitlementState.isUsable,
              capabilities.contains(action.capability),
              storeGameOperations[key] == nil else { return }
        let providerGame = canonicalStoreGame(game)
        let token = UUID()
        storeOperationTokens[key] = token
        storeGameOperations[key] = .installing(StoreGameOperationProgress(
            message: action.initialMessage,
            fractionCompleted: nil,
            phase: action.phase
        ))
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let update: @Sendable (StoreGameOperationProgress) async -> Void = { [weak self] progress in
                    await self?.updateMaintenanceProgress(progress, key: key, token: token)
                }
                switch action {
                case .update:
                    try await services.installationService.update(
                        providerGame,
                        providerRegistry: services.storeProviders,
                        progress: update
                    )
                case .verify:
                    try await services.installationService.verify(
                        providerGame,
                        providerRegistry: services.storeProviders,
                        progress: update
                    )
                }
                try Task.checkCancellation()
                guard storeOperationTokens[key] == token else { return }
                if let installationIndex = installations.firstIndex(where: {
                    $0.gameID == game.id || $0.storeReference == game.storeReference
                }) {
                    installations[installationIndex].lastSeenAt = .now
                    if action == .verify { installations[installationIndex].lastVerifiedAt = .now }
                    installations[installationIndex].updatedAt = .now
                }
                storeGameOperations[key] = nil
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                save()
                syncLibrary(game.provider)
            } catch is CancellationError {
                finishCancelledStoreOperation(key: key, token: token)
            } catch {
                guard storeOperationTokens[key] == token else { return }
                storeGameOperations[key] = .failed(SecretRedactor.redact(error.localizedDescription))
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                present(error, title: action.failureTitle(for: game.name), stage: action.initialMessage)
            }
        }
        storeOperationTasks[key] = task
    }

    func updateMaintenanceProgress(_ progress: StoreGameOperationProgress, key: String, token: UUID) {
        guard storeOperationTokens[key] == token else { return }
        storeGameOperations[key] = .installing(progress)
    }

    func uninstallStoreGame(_ game: StoreLibraryGame) {
        let key = storeOperationKey(for: game)
        guard [.epic, .gog].contains(game.provider),
              hasInstallation(game),
              storeGameOperations[key] == nil else { return }
        let providerGame = canonicalStoreGame(game)
        let token = UUID()
        storeOperationTokens[key] = token
        storeGameOperations[key] = .preparingEnvironment(StoreGameOperationProgress(
            message: "Uninstalling \(game.name)…",
            fractionCompleted: nil
        ))
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                if let app = linkedApplication(for: game) {
                    await removeApplicationAndEnvironment(app.id)
                    guard application(id: app.id) == nil else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                }
                try Task.checkCancellation()
                try await services.installationService.uninstall(
                    providerGame,
                    providerRegistry: services.storeProviders
                )
                guard storeOperationTokens[key] == token else { return }
                if let index = storeGames.firstIndex(where: { $0.id == game.id }) {
                    storeGames[index].isInstalled = false
                    storeGames[index].installPath = nil
                    storeGames[index].installedPlatform = nil
                    storeGames[index].storageBytes = nil
                }
                markInstallationUninstalled(for: game)
                storeGameOperations[key] = nil
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                save()
                syncLibrary(game.provider)
            } catch is CancellationError {
                finishCancelledStoreOperation(key: key, token: token)
            } catch {
                guard storeOperationTokens[key] == token else { return }
                storeGameOperations[key] = .failed(SecretRedactor.redact(error.localizedDescription))
                storeOperationTasks[key] = nil
                storeOperationTokens[key] = nil
                present(error, title: String(localized: "\(game.name) couldn’t be uninstalled", table: "Errors"), stage: String(localized: "Removing the installed game and its Boreal environment", table: "Errors"))
            }
        }
        storeOperationTasks[key] = task
    }
}
