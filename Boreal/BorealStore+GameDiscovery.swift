import Foundation

extension BorealStore {
    func updateGameDiscoveryConfiguration(_ configuration: GameDiscoveryConfiguration) {
        configuration.save()
        scanForInstalledGames(force: true)
    }

    func addGameDiscoveryRoot(_ url: URL) {
        var configuration = gameDiscoveryConfiguration
        let selected = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: selected.path),
              !configuration.customRoots.contains(where: { $0.standardizedFileURL.path.caseInsensitiveCompare(selected.path) == .orderedSame }) else { return }
        configuration.customRoots.append(selected)
        configuration.save()
        scanForInstalledGames(force: true)
    }

    func removeGameDiscoveryRoot(_ url: URL) {
        var configuration = gameDiscoveryConfiguration
        configuration.customRoots.removeAll { $0.standardizedFileURL.path.caseInsensitiveCompare(url.standardizedFileURL.path) == .orderedSame }
        configuration.save()
        scanForInstalledGames(force: true)
    }

    func scanForInstalledGames(force: Bool = true) {
        guard gameDiscoveryTask == nil else { return }
        let configuration = gameDiscoveryConfiguration
        let context = makeGameDiscoveryContext(configuration: configuration)
        let cache = gameDiscoveryCache
        let cacheURL = storageLayout.rootURL.appending(path: "Discovery/game-discovery.json")
        gameDiscoveryState = .scanning
        let task = Task { [weak self] in
            let outcome = await Task.detached(priority: .utility) {
                GameDiscoveryService.scan(context: context, configuration: configuration, cache: cache, force: force)
            }.value
            guard !Task.isCancelled else {
                self?.gameDiscoveryTask = nil
                return
            }
            guard let self else { return }
            self.gameDiscoveryCache = outcome.cache
            self.gameDiscoveryLastScannedAt = outcome.result.scannedAt
            self.gameDiscoveryCandidates = outcome.result.candidates
            self.gameDiscoveryState = .loaded(
                candidateCount: outcome.result.candidates.count,
                changedRootCount: outcome.result.changedRootCount
            )
            GameDiscoveryCacheStore.save(outcome.cache, at: cacheURL)
            self.gameDiscoveryTask = nil
            self.automaticallyImportDiscoveredGames(outcome.result.candidates, configuration: configuration)
        }
        gameDiscoveryTask = task
    }

    func runAutomaticGameDiscovery() async {
        scanForInstalledGames(force: false)
        while gameDiscoveryTask != nil {
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func importDiscoveredGame(_ candidate: GameDiscoveryCandidate) {
        gameDiscoveryCandidates.removeAll { $0.id == candidate.id }

        // Windows Steam is an authoritative client/runtime. A discovery hit
        // refreshes Steam's canonical library instead of registering the game
        // as a direct EXE application and bypassing Steamworks/DRM.
        if candidate.storeReference?.provider == .steam {
            syncSteamLibrary()
            return
        }

        if let environmentID = candidate.environmentID {
            importDiscoveredGameIntoExistingEnvironment(candidate, environmentID: environmentID)
            return
        }

        if let reference = candidate.storeReference {
            let game: StoreLibraryGame
            if let existing = storeGames.first(where: { $0.storeReference == reference }) {
                game = existing
            } else {
                game = StoreLibraryGame(provider: reference.provider, externalID: reference.externalID, name: candidate.name)
                storeGames.append(game)
                storeGames.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                save()
            }
            registerExistingGame(game, at: candidate.executablePath)
            return
        }

        addExistingWindowsApp(at: candidate.executablePath)
    }

    private func makeGameDiscoveryContext(configuration: GameDiscoveryConfiguration) -> GameDiscoveryContext {
        let homeURL = FileManager.default.homeDirectoryForCurrentUser
        let environments = environments.compactMap { environment -> GameDiscoveryEnvironment? in
            guard let prefixPath = environment.prefixPath else { return nil }
            let prefixURL = URL(fileURLWithPath: prefixPath, isDirectory: true).standardizedFileURL
            let rootURL = environment.rootPath.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
                ?? prefixURL.deletingLastPathComponent()
            return GameDiscoveryEnvironment(id: environment.id, rootURL: rootURL, prefixURL: prefixURL)
        }
        let existingExecutablePaths = Set(applications.map { normalizedDiscoveryPath(URL(fileURLWithPath: $0.executablePath)) })
        let existingInstallPaths = Set(
            installations.compactMap { installation -> String? in
                guard installation.state.representsAnInstallation else { return nil }
                return normalizedDiscoveryPath(InstallationStateResolver.resolvedLocation(for: installation, layout: storageLayout))
            }
            + storeGames.compactMap { game -> String? in
                guard game.isInstalled, let installPath = game.installPath else { return nil }
                return normalizedDiscoveryPath(URL(fileURLWithPath: installPath, isDirectory: true))
            }
        )
        let existingStoreReferences = Set(
            applications.compactMap(\.storeReference)
                + installations.compactMap(\.storeReference)
                + storeGames.filter(\.isInstalled).map(\.storeReference)
        )
        return GameDiscoveryContext(
            homeURL: homeURL,
            applicationSupportURL: storageLayout.rootURL,
            borealGamesRoot: storageLayout.gamesURL,
            environments: environments,
            customRoots: configuration.customRoots,
            existingExecutablePaths: existingExecutablePaths,
            existingInstallPaths: existingInstallPaths,
            existingStoreReferences: existingStoreReferences
        )
    }

    private func automaticallyImportDiscoveredGames(
        _ candidates: [GameDiscoveryCandidate],
        configuration: GameDiscoveryConfiguration
    ) {
        guard configuration.automaticImportMode != .never else { return }
        let eligible = candidates.filter {
            configuration.automaticImportMode == .all || $0.isAutomaticallyImportable
        }
        var importedUnlinkedExecutable = false
        for candidate in eligible {
            if candidate.storeReference != nil || candidate.environmentID != nil {
                importDiscoveredGame(candidate)
            } else if !importedUnlinkedExecutable {
                // `addExistingWindowsApp` owns one global preparation task. Do
                // not silently discard the remaining candidates by starting
                // several imports against that same task.
                importedUnlinkedExecutable = true
                importDiscoveredGame(candidate)
            }
        }
    }

    private func importDiscoveredGameIntoExistingEnvironment(
        _ candidate: GameDiscoveryCandidate,
        environmentID: UUID
    ) {
        guard let environmentRecord = environment(id: environmentID),
              let prefixPath = environmentRecord.prefixPath,
              FileManager.default.fileExists(atPath: candidate.executablePath.path),
              isWithin(candidate.executablePath, root: URL(fileURLWithPath: prefixPath, isDirectory: true)),
              !applications.contains(where: {
                  $0.executablePath.caseInsensitiveCompare(candidate.executablePath.path) == .orderedSame
                      || (candidate.storeReference != nil && $0.storeReference == candidate.storeReference)
              }) else { return }

        let game: StoreLibraryGame?
        if let reference = candidate.storeReference {
            if let existing = storeGames.first(where: { $0.storeReference == reference }) {
                game = existing
            } else {
                let created = StoreLibraryGame(provider: reference.provider, externalID: reference.externalID, name: candidate.name)
                storeGames.append(created)
                game = created
            }
        } else {
            game = nil
        }
        let application = WindowsApplication(
            name: candidate.name,
            publisher: candidate.storeReference?.provider.rawValue ?? "Windows application",
            executablePath: candidate.executablePath.path,
            installerPath: "existing-installation",
            environmentID: environmentID,
            status: .ready,
            compatibility: game?.compatibility?.tier.rating ?? .unknown,
            windowsVersion: environmentRecord.windowsVersion,
            graphics: environmentRecord.graphics,
            storageBytes: GameStorage.allocatedSize(of: candidate.installPath) ?? 0,
            iconSymbol: candidate.storeReference?.provider.symbol ?? "gamecontroller.fill",
            lastResult: "Imported by Game Discovery",
            storeProvider: candidate.storeReference?.provider,
            storeExternalID: candidate.storeReference?.externalID,
            compatibilityProfile: .default
        )
        applications.append(application)
        if let game {
            guard let gameIndex = storeGames.firstIndex(where: { $0.id == game.id }) else { return }
            storeGames[gameIndex].isInstalled = true
            storeGames[gameIndex].installPath = candidate.installPath.path
            storeGames[gameIndex].installedPlatform = .windows
            storeGames[gameIndex].storageBytes = application.storageBytes
            recordInstallation(
                for: game,
                location: candidate.installPath,
                platform: .windows,
                environmentID: environmentID,
                executable: candidate.executablePath
            )
        }
        save()
        Task { [weak self, applicationID = application.id] in
            guard let self else { return }
            await refreshAuxiliaryExecutables(for: applicationID)
            save()
        }
    }

    private func normalizedDiscoveryPath(_ url: URL) -> String {
        url.standardizedFileURL.path.lowercased()
    }
}
