import Foundation

extension BorealStore {
    /// Avoids downloading compatibility data again for games that have it.
    private func keepingKnownCompatibility(in imported: [StoreLibraryGame]) -> [StoreLibraryGame] {
        imported.map { game in
            var value = game
            value.compatibility = value.compatibility ?? storeGames.first {
                $0.provider == game.provider && $0.externalID == game.externalID
            }?.compatibility
            return value
        }
    }

    /// Merges an import with the library as it is now. This must stay free of
    /// suspension points: an import takes long enough for the user to install,
    /// play or edit a game, and none of that may be replaced by older data.
    private func replaceStoreGames(for provider: GameLibraryProvider, with imported: [StoreLibraryGame]) -> Int {
        let existingGames = Dictionary(
            storeGames.filter { $0.provider == provider }.map { ($0.externalID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var seen: Set<String> = []
        let normalized = imported.filter { seen.insert($0.externalID).inserted }.map { game in
            var value = game
            value.entitlementState = .available
            if let existing = existingGames[game.externalID] {
                value.id = existing.id
                if value.hasPlaceholderName { value.name = existing.name }
                value.preserveMeasuredActivity(from: existing)
                value.preservePresentationMetadata(from: existing)
                // Uninstalled while the import was running.
                if value.isInstalled, !existing.isInstalled,
                   value.installPath.map({ FileManager.default.fileExists(atPath: $0) }) != true {
                    value.isInstalled = false
                    value.installPath = nil
                    value.installedPlatform = nil
                    value.storageBytes = nil
                }
            }
            return value
        }
        let importedIDs = Set(normalized.map(\.externalID))
        adoptProviderInstallations(normalized)
        storeGames.removeAll { $0.provider == provider }
        storeGames.append(contentsOf: normalized)
        if provider != .steam {
            preserveLocalInstalledEntitlements(for: provider, excluding: importedIDs, from: existingGames)
        }
        preserveCustomInstalledMetadata(for: provider, excluding: importedIDs, from: existingGames)
        storeGames.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return normalized.count
    }

    private func beginLibrarySync(_ provider: GameLibraryProvider) {
        activeLibrarySyncs.insert(provider)
        librarySyncStates[provider] = .syncing(provider)
        librarySyncState = .syncing(provider)
    }

    private func finishLibrarySync(_ provider: GameLibraryProvider) {
        activeLibrarySyncs.remove(provider)
        if let next = GameLibraryProvider.allCases.first(where: { activeLibrarySyncs.contains($0) }) {
            librarySyncState = .syncing(next)
        } else {
            librarySyncState = librarySyncStates[provider] ?? .idle
        }
    }

    func isLibrarySyncing(_ provider: GameLibraryProvider) -> Bool {
        activeLibrarySyncs.contains(provider)
    }

    /// A background refresh reports a failure through its sync state only.
    func syncSteamLibrary(isAutomatic: Bool = false) {
        guard !activeLibrarySyncs.contains(.steam) else { return }
        beginLibrarySync(.steam)
        Task {
            do {
                let imported = try await services.steamLibrary.loadLibrary()
                let count = replaceStoreGames(for: .steam, with: imported)
                librarySyncStates[.steam] = .succeeded(.steam, count: count)
                save()
            } catch {
                librarySyncStates[.steam] = .failed(.steam, message: SecretRedactor.redact(error.localizedDescription))
                if !isAutomatic {
                    present(error, title: String(localized: "Steam Library couldn’t be imported", table: "Errors"), stage: String(localized: "Reading the signed-in Steam library", table: "Errors"))
                }
            }
            finishLibrarySync(.steam)
        }
    }

    var usesSteamOnM1Wine: Bool {
        steamClientPresence.value(for: true) { SteamOnM1Wine.appURL != nil }
    }

    func refreshEpicConnection() {
        Task { epicConnectionState = await services.epicLibrary.connectionState() }
    }

    func prepareEpicSupport() {
        guard !epicConnectionState.isBusy else { return }
        epicConnectionState = .preparingSupport
        Task {
            do {
                try await services.epicLibrary.prepareSupport()
                epicConnectionState = await services.epicLibrary.connectionState()
            } catch {
                epicConnectionState = .failed(SecretRedactor.redact(error.localizedDescription))
                present(error, title: String(localized: "Epic support couldn’t be installed", table: "Errors"), stage: String(localized: "Downloading and verifying Legendary", table: "Errors"))
            }
        }
    }

    func connectEpic(authorizationCode: String) {
        guard !epicConnectionState.isBusy else { return }
        epicConnectionState = .authenticating
        Task {
            do {
                let displayName = try await services.epicLibrary.authenticate(authorizationCode: authorizationCode)
                epicConnectionState = .connected(displayName: displayName)
                SoundService.shared.play(.confirmation)
                syncEpicLibrary()
            } catch {
                epicConnectionState = .failed(SecretRedactor.redact(error.localizedDescription))
                present(error, title: String(localized: "Epic account couldn’t be connected", table: "Errors"), stage: String(localized: "Exchanging the one-time authorization code", table: "Errors"))
            }
        }
    }

    func disconnectEpic() {
        guard !epicConnectionState.isBusy else { return }
        Task {
            do {
                try await services.epicLibrary.disconnect()
                removeStoreGamesExceptCustomInstalledMetadata(for: .epic)
                epicConnectionState = .disconnected
                save()
            } catch {
                epicConnectionState = .failed(SecretRedactor.redact(error.localizedDescription))
                present(error, title: String(localized: "Epic account couldn’t be disconnected", table: "Errors"), stage: String(localized: "Deleting Legendary account credentials", table: "Errors"))
            }
        }
    }

    /// A background refresh reports a failure through its sync state only.
    func syncEpicLibrary(isAutomatic: Bool = false) {
        guard !activeLibrarySyncs.contains(.epic) else { return }
        beginLibrarySync(.epic)
        Task {
            do {
                let imported = await enrichCompatibility(in: keepingKnownCompatibility(in: try await services.epicLibrary.loadLibrary()))
                let count = replaceStoreGames(for: .epic, with: imported)
                librarySyncStates[.epic] = .succeeded(.epic, count: count)
                epicConnectionState = await services.epicLibrary.connectionState()
                save()
            } catch {
                librarySyncStates[.epic] = .failed(.epic, message: SecretRedactor.redact(error.localizedDescription))
                epicConnectionState = await services.epicLibrary.connectionState()
                if !isAutomatic {
                    present(error, title: String(localized: "Epic Library couldn’t be imported", table: "Errors"), stage: String(localized: "Reading the connected Epic account", table: "Errors"))
                }
            }
            finishLibrarySync(.epic)
        }
    }

    func refreshGOGConnection() {
        Task { gogConnectionState = await services.gogLibrary.connectionState() }
    }

    func prepareGOGSupport() {
        guard !gogConnectionState.isBusy else { return }
        gogConnectionState = .preparingSupport
        Task {
            do {
                try await services.gogLibrary.prepareSupport()
                gogConnectionState = await services.gogLibrary.connectionState()
            } catch {
                gogConnectionState = .failed(SecretRedactor.redact(error.localizedDescription))
                present(error, title: String(localized: "GOG support couldn’t be installed", table: "Errors"), stage: String(localized: "Downloading and verifying heroic-gogdl", table: "Errors"))
            }
        }
    }

    func connectGOG(authorizationCode: String) {
        guard !gogConnectionState.isBusy else { return }
        gogConnectionState = .authenticating
        Task {
            do {
                let displayName = try await services.gogLibrary.authenticate(authorizationCode: authorizationCode)
                gogConnectionState = .connected(displayName: displayName)
                SoundService.shared.play(.confirmation)
                syncGOGLibrary()
            } catch {
                gogConnectionState = .failed(SecretRedactor.redact(error.localizedDescription))
                present(error, title: String(localized: "GOG account couldn’t be connected", table: "Errors"), stage: String(localized: "Exchanging the one-time authorization code", table: "Errors"))
            }
        }
    }

    func disconnectGOG() {
        guard !gogConnectionState.isBusy else { return }
        Task {
            do {
                try await services.gogLibrary.disconnect()
                removeStoreGamesExceptCustomInstalledMetadata(for: .gog)
                gogConnectionState = .disconnected
                save()
            } catch {
                gogConnectionState = .failed(SecretRedactor.redact(error.localizedDescription))
                present(error, title: String(localized: "GOG account couldn’t be disconnected", table: "Errors"), stage: String(localized: "Deleting local GOG credentials", table: "Errors"))
            }
        }
    }

    /// A background refresh reports a failure through its sync state only.
    func syncGOGLibrary(isAutomatic: Bool = false) {
        guard !activeLibrarySyncs.contains(.gog) else { return }
        beginLibrarySync(.gog)
        Task {
            do {
                let imported = await enrichCompatibility(in: keepingKnownCompatibility(in: try await services.gogLibrary.loadLibrary()))
                let count = replaceStoreGames(for: .gog, with: imported)
                librarySyncStates[.gog] = .succeeded(.gog, count: count)
                gogConnectionState = await services.gogLibrary.connectionState()
                save()
            } catch {
                librarySyncStates[.gog] = .failed(.gog, message: SecretRedactor.redact(error.localizedDescription))
                gogConnectionState = await services.gogLibrary.connectionState()
                if !isAutomatic {
                    present(error, title: String(localized: "GOG Library couldn’t be imported", table: "Errors"), stage: String(localized: "Reading the connected GOG account", table: "Errors"))
                }
            }
            finishLibrarySync(.gog)
        }
    }

    func importGOGPlaytime(for game: StoreLibraryGame) async throws -> Int {
        guard game.provider == .gog else { throw CocoaError(.featureUnsupported) }
        let importedMinutes = try await services.gogLibrary.importPlaytimeMinutes(appID: game.externalID)
        guard let index = storeGames.firstIndex(where: {
            $0.provider == .gog && $0.externalID == game.externalID
        }) else { throw GOGServiceError.invalidResponse }
        storeGames[index].playtimeMinutes = max(storeGames[index].playtimeMinutes, importedMinutes)
        save()
        return importedMinutes
    }

    func syncLibrary(_ provider: GameLibraryProvider, isAutomatic: Bool = false) {
        switch provider {
        case .steam: syncSteamLibrary(isAutomatic: isAutomatic)
        case .epic: syncEpicLibrary(isAutomatic: isAutomatic)
        case .gog: syncGOGLibrary(isAutomatic: isAutomatic)
        }
    }

    // MARK: - Installed game discovery

    var gameDiscoveryConfiguration: GameDiscoveryConfiguration {
        GameDiscoveryConfiguration.load()
    }

    private func preserveCustomInstalledMetadata(
        for provider: GameLibraryProvider,
        excluding importedExternalIDs: Set<String>,
        from existingGames: [String: StoreLibraryGame]
    ) {
        let retainedExternalIDs = Set(applications.compactMap { application -> String? in
            guard application.usesStoreMetadataOnly,
                  application.storeProvider == provider,
                  let externalID = application.storeExternalID,
                  !importedExternalIDs.contains(externalID) else { return nil }
            return externalID
        })
        let alreadyRetainedExternalIDs = Set(storeGames
            .filter { $0.provider == provider }
            .map(\.externalID))
        storeGames.append(contentsOf: retainedExternalIDs
            .subtracting(alreadyRetainedExternalIDs)
            .compactMap { existingGames[$0] })
    }

    private func removeStoreGamesExceptCustomInstalledMetadata(for provider: GameLibraryProvider) {
        // Disconnecting credentials must not erase local installations from
        // the library. Their entitlement is unavailable, but the canonical
        // GameInstallation and linked application remain intact and can still
        // be opened or repaired when the account is connected again.
        for index in storeGames.indices where storeGames[index].provider == provider {
            storeGames[index].entitlementState = .accountDisconnected
        }
    }

    private func preserveLocalInstalledEntitlements(
        for provider: GameLibraryProvider,
        excluding importedExternalIDs: Set<String>,
        from existingGames: [String: StoreLibraryGame]
    ) {
        for existing in existingGames.values
        where existing.provider == provider
            && !importedExternalIDs.contains(existing.externalID)
            && isInstalled(existing) {
            var orphan = existing
            orphan.entitlementState = .accountDisconnected
            storeGames.append(orphan)
        }
    }

    /// Provider imports can discover an installation that did not exist in
    /// Boreal's canonical database yet. Ingest that filesystem fact before
    /// replacing the provider projection; thereafter all launch/UI decisions
    /// read `GameInstallation`, not the provider payload's legacy flags.
    private func adoptProviderInstallations(_ games: [StoreLibraryGame]) {
        for game in games where game.isInstalled {
            guard let path = game.installPath else { continue }
            let location = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            guard FileManager.default.fileExists(atPath: location.path) else { continue }
            recordInstallation(
                for: game,
                location: location,
                platform: game.installedPlatform ?? preferredStoreInstallationPlatform(for: game)
            )
        }
    }

    /// Keeps connected libraries current three times per day while Boreal is running.
    /// The persisted deadline also makes an overdue refresh run after the next launch.
    func runAutomaticLibraryRefreshLoop() async {
        guard !isRunningAutomaticLibraryRefresh else { return }
        isRunningAutomaticLibraryRefresh = true
        defer { isRunningAutomaticLibraryRefresh = false }

        while !Task.isCancelled {
            let now = Date.now
            if Self.automaticLibraryRefreshIsDue(lastRefresh: lastAutomaticLibraryRefreshAt, now: now) {
                lastAutomaticLibraryRefreshAt = now
                save()
                await refreshConnectedLibrariesInBackground()
            }

            let elapsed = Date.now.timeIntervalSince(lastAutomaticLibraryRefreshAt ?? .distantPast)
            let remaining = max(1, Self.automaticLibraryRefreshInterval - elapsed)
            do {
                try await Task.sleep(for: .seconds(remaining))
            } catch {
                return
            }
        }
    }

    nonisolated static func automaticLibraryRefreshIsDue(lastRefresh: Date?, now: Date) -> Bool {
        guard let lastRefresh else { return true }
        return now.timeIntervalSince(lastRefresh) >= automaticLibraryRefreshInterval
    }

    private func refreshConnectedLibrariesInBackground() async {
        var providers: [GameLibraryProvider] = []
        if storeGames.contains(where: { $0.provider == .steam }) {
            providers.append(.steam)
        }

        epicConnectionState = await services.epicLibrary.connectionState()
        if case .connected = epicConnectionState { providers.append(.epic) }

        gogConnectionState = await services.gogLibrary.connectionState()
        if case .connected = gogConnectionState { providers.append(.gog) }

        for provider in providers {
            guard UserDefaults.standard.object(forKey: "automaticLibrarySync." + provider.rawValue) as? Bool != false else { continue }
            guard !Task.isCancelled else { return }
            syncLibrary(provider, isAutomatic: true)
        }
        await waitForLibrarySyncToFinish()
    }

    private func waitForLibrarySyncToFinish() async {
        while !activeLibrarySyncs.isEmpty {
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}
