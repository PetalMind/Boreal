import Foundation

extension BorealStore {
    func performanceLogURL(for applicationID: UUID) -> URL? {
        if let url = performanceLogURLs[applicationID] ?? activeSessions[applicationID]?.stderrLog { return url }
        guard let app = application(id: applicationID),
              let logsPath = environment(id: app.environmentID)?.logsPath else { return nil }
        let logsURL = URL(fileURLWithPath: logsPath, isDirectory: true)
        return (try? FileManager.default.contentsOfDirectory(
            at: logsURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ))?
        .filter { $0.lastPathComponent.hasPrefix("launch-") && $0.lastPathComponent.hasSuffix(".stderr.log") }
        .max { lhs, rhs in
            let left = try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let right = try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return (left ?? .distantPast) < (right ?? .distantPast)
        }
    }

    func performanceProcessIDs(for applicationID: UUID) -> [Int32] {
        performanceProcessIDs[applicationID] ?? []
    }

    func overlayGraphics(for applicationID: UUID) -> OverlayGraphicsDescriptor {
        guard let application = application(id: applicationID) else { return .unavailable }
        let plan = lastLaunchPlans[applicationID]
        let environmentName = environment(id: application.environmentID)?.runtime
        let gameAPI = plan?.directXAPI.displayName ?? "—"
        let translator = plan?.graphicsStack?.backend.displayName
            ?? plan?.graphicsBackend.displayName
            ?? application.graphics
        let hostAPI = plan?.graphicsStack?.hostAPI.displayName ?? "—"
        let runtime = environmentName ?? plan?.runtimeID ?? "—"
        return OverlayGraphicsDescriptor(gameAPI: gameAPI, translator: translator, hostAPI: hostAPI, runtime: runtime)
    }

    /// Process discovery is intentionally independent of overlay rendering.
    /// Wine/Steam can take several seconds to hand the launch request to the
    /// actual game, so refresh the exact executable match while it is running.
    func startPerformanceProcessTracking(
        session: WindowsProcessSession,
        environment: ManagedBorealEnvironment,
        runtime: InstalledRuntime,
        appID: UUID
    ) {
        performanceProcessTasks[appID]?.cancel()
        performanceProcessIDs[appID] = []
        observedGameProcesses.remove(appID)
        performanceProcessTasks[appID] = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let ids = await self.services.processRunner.gameProcessIDs(
                    session: session, environment: environment, runtime: runtime
                )
                guard !Task.isCancelled else { return }
                self.performanceProcessIDs[appID] = ids
                FrameGenerationCoordinator.shared.updateGamePIDs(
                    applicationID: appID,
                    gamePIDs: ids
                )
                if !ids.isEmpty,
                   let processName = session.processExecutableName,
                   self.observedGameProcesses.insert(appID).inserted,
                   let index = self.applications.firstIndex(where: { $0.id == appID }) {
                    if let report = self.applications[index].lastGraphicsResolution,
                       let key = report.key(for: report.selected.stack.backend) {
                        self.recordGraphicsResult(appID: appID, key: key, outcome: .processObserved, logURL: self.performanceLogURLs[appID])
                    }
                    self.applications[index].lastResult = "Running \(processName)"
                    self.applications[index].lastErrorDetail = nil
                    self.save()
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    func stopPerformanceProcessTracking(for appID: UUID) {
        performanceProcessTasks[appID]?.cancel()
        performanceProcessTasks[appID] = nil
        performanceProcessIDs[appID] = nil
        observedGameProcesses.remove(appID)
    }

    func refreshSteamMetadataIfNeeded(for game: StoreLibraryGame) {
        guard game.provider == .steam,
              (game.screenshotURLs?.isEmpty != false || game.videos?.isEmpty != false),
              steamMetadataRefreshes.insert(game.externalID).inserted else { return }
        Task {
            let refreshed = await services.steamLibrary.loadDetails(for: game)
            guard let index = storeGames.firstIndex(where: {
                $0.provider == .steam && $0.externalID == game.externalID
            }) else { return }
            var value = refreshed
            value.id = storeGames[index].id
            value.preserveMeasuredActivity(from: storeGames[index])
            value.customArtworkPath = storeGames[index].customArtworkPath
            value.customArtworkOriginalPath = storeGames[index].customArtworkOriginalPath
            value.customArtworkCrop = storeGames[index].customArtworkCrop
            storeGames[index] = value
            save()
        }
    }

    /// GOG and Epic catalog responses can omit the presentation fields used by
    /// the product card. Steam is used only as a field-level fallback; the
    /// game's provider and identity remain GOG/Epic.
    func refreshSteamPresentationFallbackIfNeeded(for game: StoreLibraryGame) {
        let reference = game.storeReference
        guard [.epic, .gog].contains(reference.provider),
              let currentGame = storeGames.first(where: { $0.storeReference == reference }),
              Self.needsSteamPresentationFallback(currentGame),
              steamPresentationFallbacks.insert(storePresentationKey(for: currentGame)).inserted else { return }
        let linkedTitle = linkedApplication(for: currentGame)?.name
        let searchTitles = [currentGame.name, linkedTitle]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .reduce(into: [String]()) { result, title in
                if !result.contains(title) { result.append(title) }
            }

        Task { [weak self] in
            guard let self else { return }
            var fallback: StoreLibraryGame?
            for title in searchTitles {
                if let match = await self.services.steamLibrary.searchStoreGame(named: title) {
                    fallback = match
                    break
                }
            }
            guard let fallback,
                  let index = self.storeGames.firstIndex(where: { $0.storeReference == reference }) else { return }
            var value = self.storeGames[index]
            guard Self.mergeSteamPresentationFallback(from: fallback, into: &value) else { return }
            self.storeGames[index] = value
            self.save()
        }
    }

    private func storePresentationKey(for game: StoreLibraryGame) -> String {
        "\(game.provider.rawValue)::\(game.externalID)"
    }

    private static func needsSteamPresentationFallback(_ game: StoreLibraryGame) -> Bool {
        guard [.epic, .gog].contains(game.provider) else { return false }
        return isMissingPresentationText(game.summary)
            || isMissingPresentationURL(game.portraitImageURL)
            || isMissingPresentationURL(game.headerImageURL)
            || isMissingPresentationURL(game.backgroundImageURL)
            || !hasUsableMedia(game.screenshotURLs)
            || !hasUsableVideos(game.videos)
            || game.storeRating?.positivePercent == nil
    }

    private static func mergeSteamPresentationFallback(
        from fallback: StoreLibraryGame,
        into game: inout StoreLibraryGame
    ) -> Bool {
        let original = game
        // Another edition's text or artwork still fits; its reviews do not.
        if game.storeRating?.positivePercent == nil, let rating = fallback.storeRating,
           SteamLibraryService.isSameStoreTitle(game.name, fallback.name) {
            var merged = rating
            merged.criticScore = game.storeRating?.criticScore ?? rating.criticScore
            game.storeRating = merged
        }
        if isMissingPresentationText(game.developer) { game.developer = fallback.developer }
        if isMissingPresentationText(game.summary) { game.summary = fallback.summary }
        if isMissingPresentationText(game.artworkPath) { game.artworkPath = fallback.artworkPath }
        if isMissingPresentationURL(game.portraitImageURL) { game.portraitImageURL = fallback.portraitImageURL }
        if isMissingPresentationURL(game.headerImageURL) { game.headerImageURL = fallback.headerImageURL }
        if isMissingPresentationURL(game.backgroundImageURL) { game.backgroundImageURL = fallback.backgroundImageURL }
        if !hasUsableMedia(game.screenshotURLs) { game.screenshotURLs = fallback.screenshotURLs }
        if !hasUsableVideos(game.videos) { game.videos = fallback.videos }
        return game != original
    }

    private static func isMissingPresentationText(_ value: String?) -> Bool {
        value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
    }

    private static func isMissingPresentationURL(_ value: String?) -> Bool {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty,
              let url = URL(string: value) else { return true }
        return url.scheme == nil
    }

    private static func hasUsableMedia(_ values: [String]?) -> Bool {
        values?.contains { !isMissingPresentationURL($0) } == true
    }

    private static func hasUsableVideos(_ values: [StoreVideo]?) -> Bool {
        values?.contains {
            !isMissingPresentationURL($0.videoURL) || !isMissingPresentationURL($0.thumbnailURL)
        } == true
    }

    func loadSteamCurrentPlayerCountIfNeeded(for gameID: UUID) async {
        guard let game = storeGame(id: gameID),
              game.provider == .steam else { return }
        let count = await services.steamLibrary.loadCurrentPlayerCount(appID: game.externalID)
        guard let index = storeGames.firstIndex(where: { $0.id == gameID }),
              storeGames[index].currentPlayerCount != count else { return }
        storeGames[index].currentPlayerCount = count
        save()
    }

    func loadStoreGameSizeIfNeeded(for gameID: UUID) async {
        guard let game = storeGame(id: gameID) else { return }
        let platform = preferredStoreInstallationPlatform(for: game)
        if let cached = game.sizeEstimate,
           cached.platform == platform,
           Date.now.timeIntervalSince(cached.fetchedAt) < 86_400 {
            return
        }
        let key = "\(storeOperationKey(for: game))::\(platform.rawValue)"
        guard storeSizeEstimateLoads.insert(key).inserted else { return }
        defer { storeSizeEstimateLoads.remove(key) }
        await storeSizeEstimateGate.acquire()

        let estimate: StoreGameSizeEstimate?
        do {
            let provider = try services.storeProviders.provider(for: game.provider)
            estimate = try await provider.sizeEstimate(for: game, platform: platform)
        } catch {
            await storeSizeEstimateGate.release()
            return
        }
        await storeSizeEstimateGate.release()
        guard let estimate,
              let index = storeGames.firstIndex(where: { $0.id == gameID }) else { return }
        storeGames[index].sizeEstimate = estimate
        save()
    }

    func loadGOGContentSystemBuild(for game: StoreLibraryGame) async throws -> GOGContentSystemBuild {
        guard game.provider == .gog else { throw GameStoreProviderError.unsupported(game.provider, String(localized: "GOG Content System builds", table: "Errors")) }
        let platform = installedPlatform(for: game) ?? preferredStoreInstallationPlatform(for: game)
        return try await services.gogLibrary.contentSystemBuild(
            appID: game.externalID,
            platform: platform,
            installationURL: installedLocation(for: game)
        )
    }

    func loadGOGContentSystemFiles(for game: StoreLibraryGame, buildID: String) async throws -> [GOGContentSystemFile] {
        guard game.provider == .gog else { throw GameStoreProviderError.unsupported(game.provider, String(localized: "GOG Content System manifests", table: "Errors")) }
        let platform = installedPlatform(for: game) ?? preferredStoreInstallationPlatform(for: game)
        return try await services.gogLibrary.contentSystemFiles(
            appID: game.externalID,
            platform: platform,
            buildID: buildID,
            installationURL: installedLocation(for: game)
        )
    }
    func linkedApplication(for game: StoreLibraryGame) -> WindowsApplication? {
        applications.first {
            $0.status != .unavailable
                && $0.installerPath != "steam-windows-client"
                && $0.storeProvider == game.provider
                && $0.storeExternalID == game.externalID
        }
    }

    func isWitcher3GraphicsFixReady(for game: StoreLibraryGame) -> Bool {
        guard Witcher3Adapter.supports(game: game),
              let application = linkedApplication(for: game),
              let environment = environment(id: application.environmentID) else { return false }
        let profile = compatibilityProfile(for: application)
        let runtimeID = profile.runtimeIDOverride ?? environment.runtimeID
        guard let runtimeID,
              let runtime = runtimeStatuses.first(where: {
                  $0.id == runtimeID
                      && $0.source == .installed
                      && $0.state == .installed
                      && $0.isVerified
              }),
              runtime.engine == .gamePortingToolkit,
              runtime.features?.hasVerifiedD3DMetal == true else { return false }

        let gameProfile = GameGraphicsProfiles.profile(for: application)
        let backend = GameGraphicsProfiles.requestedBackend(profile.graphicsBackend, for: gameProfile)
        if backend == .automatic {
            // Automatic chooses verified D3DMetal first for a GPTK runtime.
            return true
        }
        return backend == .d3dMetal
    }

    // MARK: - Mods
}
