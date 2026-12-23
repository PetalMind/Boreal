import Foundation

extension BorealStore {
    func install(_ candidate: InstallCandidate, runtimeEngine: RuntimeEngine? = nil) async -> UUID? {
        SoundService.shared.play(.installationStarted)
        installation = InstallationProgress(state: .installing, stage: .preparingRuntime)
        do {
            let commit = try await services.installer.install(candidate.url, name: candidate.name, preferredEngine: runtimeEngine) { [weak self] stage in
                await self?.updateInstallation(stage)
            }
            let communityProfile: CommunityCompatibility? = nil
            let managed = commit.environment
            let environment = WindowsEnvironment(
                id: managed.id,
                name: managed.configuration.name,
                windowsVersion: (WineWindowsVersion(rawValue: managed.configuration.windowsVersion) ?? .windows11).displayName,
                architecture: managed.configuration.architecture == "win64" ? "64-bit" : "32-bit",
                runtime: runtimeDescription(for: commit.runtime),
                graphics: managed.configuration.graphicsBackend.displayName,
                runtimeID: commit.runtime.id,
                rootPath: managed.rootURL.path,
                prefixPath: managed.prefixURL.path,
                logsPath: managed.logsURL.path
            )
            let metadata = await matchStoreMetadata(for: [
                candidate.name,
                commit.executable.deletingPathExtension().lastPathComponent,
                commit.executable.deletingLastPathComponent().lastPathComponent,
            ])
            let gogIdentity = GOGInstalledGameDetector.detect(executable: commit.executable)
            let app = WindowsApplication(
                name: metadata?.name ?? candidate.name,
                publisher: metadata?.developer ?? "Windows application",
                executablePath: commit.executable.path,
                installerPath: candidate.url.path,
                environmentID: environment.id,
                status: commit.firstLaunch == nil ? .ready : .running,
                compatibility: communityProfile?.tier.rating ?? .unknown,
                graphics: managed.configuration.graphicsBackend.displayName,
                lastOpened: .now,
                iconSymbol: symbol(for: candidate.name),
                lastResult: commit.firstLaunch == nil ? "Compatibility prepared; ready to play" : "First launch verified",
                storeProvider: gogIdentity == nil ? metadata?.provider : .gog,
                storeExternalID: gogIdentity?.externalID ?? metadata?.externalID,
                storeMetadataOnly: metadata == nil && gogIdentity == nil ? nil : true,
                communityCompatibility: communityProfile,
                compatibilityProfile: .default
            )
            environments.append(environment)
            applications.append(app)
            if var metadata {
                metadata.isInstalled = false
                metadata.installPath = nil
                metadata.installedPlatform = nil
                if !storeGames.contains(where: { $0.provider == metadata.provider && $0.externalID == metadata.externalID }) {
                    storeGames.append(metadata)
                }
            }
            if let gogIdentity, let appIndex = applications.indices.last {
                adoptGOGInstallationIdentity(gogIdentity, forApplicationAt: appIndex)
            }
            await refreshAuxiliaryExecutables(for: app.id)
            if let firstLaunch = commit.firstLaunch {
                activeSessions[app.id] = firstLaunch
                beginPlaySession(appID: app.id)
                performanceLogURLs[app.id] = firstLaunch.stderrLog
                activeEnvironments[app.id] = managed
                activeRuntimes[app.id] = commit.runtime
            }
            save()
            installation.completedStages = Set(InstallationStage.allCases)
            installation.state = .succeeded(app.id)
            SoundService.shared.play(.installationCompleted)
            if let firstLaunch = commit.firstLaunch {
                startPerformanceProcessTracking(session: firstLaunch, environment: managed, runtime: commit.runtime, appID: app.id)
                monitorLauncher(session: firstLaunch, appID: app.id)
                monitorEnvironmentSession(environment: managed, runtime: commit.runtime, appID: app.id)
            }
            await refreshRuntimeStatuses()
            return app.id
        } catch is CancellationError {
            installation = InstallationProgress(state: .cancelled)
            return nil
        } catch {
            installation.state = .failed
            installation.failureMessage = error.localizedDescription
            installation.rollbackCompleted = installation.stage != .preparingRuntime
            SoundService.shared.play(.error)
            return nil
        }
    }

    /// Registers a selected installer as an installer-only Library entry and
    /// launches it directly. No game executable discovery or first-launch
    /// verification is performed in this path.
    func runInstallerOnly(_ candidate: InstallCandidate, runtimeEngine: RuntimeEngine) async -> UUID? {
        SoundService.shared.play(.installationStarted)
        installation = InstallationProgress(state: .installing, stage: .preparingRuntime)
        do {
            let commit = try await services.installer.launchInstaller(
                candidate.url,
                name: candidate.name,
                preferredEngine: runtimeEngine
            ) { [weak self] stage in
                await self?.updateInstallation(stage)
            }
            let managed = commit.environment
            let environment = WindowsEnvironment(
                id: managed.id,
                name: managed.configuration.name,
                windowsVersion: WineWindowsVersion(rawValue: managed.configuration.windowsVersion)?.displayName ?? "Windows 11",
                architecture: managed.configuration.architecture == "win64" ? "64-bit" : "32-bit",
                runtime: runtimeDescription(for: commit.runtime),
                graphics: commit.runtime.graphicsName,
                runtimeID: commit.runtime.id,
                rootPath: managed.rootURL.path,
                prefixPath: managed.prefixURL.path,
                logsPath: managed.logsURL.path
            )
            let app = WindowsApplication(
                name: candidate.name,
                publisher: "Game installer",
                executablePath: candidate.url.path,
                installerPath: candidate.url.path,
                environmentID: environment.id,
                status: .running,
                graphics: commit.runtime.graphicsName,
                lastOpened: .now,
                iconSymbol: "shippingbox.fill",
                lastResult: "Installer launched with \(commit.runtime.resolvedEngine.displayName)",
                applicationRole: .installer
            )
            environments.append(environment)
            applications.append(app)
            activeSessions[app.id] = commit.installerSession
            performanceLogURLs[app.id] = commit.installerSession.stderrLog
            activeEnvironments[app.id] = managed
            activeRuntimes[app.id] = commit.runtime
            installation.completedStages = [.preparingRuntime, .creatingEnvironment, .startingInstaller]
            installation.stage = .startingInstaller
            installation.state = .succeeded(app.id)
            save()
            SoundService.shared.play(.installationCompleted)
            monitorLauncher(session: commit.installerSession, appID: app.id)
            monitorEnvironmentSession(environment: managed, runtime: commit.runtime, appID: app.id)
            await refreshRuntimeStatuses()
            return app.id
        } catch is CancellationError {
            installation = InstallationProgress(state: .cancelled)
            return nil
        } catch {
            installation.state = .failed
            installation.failureMessage = error.localizedDescription
            installation.rollbackCompleted = installation.stage != .preparingRuntime
            SoundService.shared.play(.error)
            return nil
        }
    }

    func matchStoreMetadata(for rawNames: [String]) async -> StoreLibraryGame? {
        let names = rawNames.map(Self.storeSearchTitle).filter { !$0.isEmpty }
        for name in names {
            let normalized = SteamLibraryService.normalizedStoreTitle(name)
            let localMatches = storeGames.filter {
                SteamLibraryService.normalizedStoreTitle($0.name) == normalized
                    && hasCatalogPresentationMetadata($0)
            }
            if localMatches.count == 1 { return localMatches[0] }
            if localMatches.count > 1 { continue }
            if let match = await services.steamLibrary.searchStoreGame(named: name) { return match }
        }

        // Epic and GOG expose the signed-in library, not a public title search.
        // That library is still the real provider source for matching custom installs.
        async let epicGames = try? await services.epicLibrary.loadLibrary()
        async let gogGames = try? await services.gogLibrary.loadLibrary()
        let (epic, gog) = await (epicGames ?? [], gogGames ?? [])
        for name in names {
            if let match = matchingStoreGame(named: name, in: epic) { return match }
            if let match = matchingStoreGame(named: name, in: gog) { return match }
        }
        return nil
    }

    private func hasCatalogPresentationMetadata(_ game: StoreLibraryGame) -> Bool {
        game.summary != nil
            || game.artworkPath != nil
            || game.portraitImageURL != nil
            || game.headerImageURL != nil
            || game.backgroundImageURL != nil
            || game.screenshotURLs?.isEmpty == false
            || game.videos?.isEmpty == false
            || game.storeRating != nil
    }

    private func matchingStoreGame(named name: String, in games: [StoreLibraryGame]) -> StoreLibraryGame? {
        let normalized = SteamLibraryService.normalizedStoreTitle(name)
        let exact = games.filter { SteamLibraryService.normalizedStoreTitle($0.name) == normalized }
        if exact.count == 1 { return exact[0] }
        let queryTokens = Set(normalized.split(separator: " "))
        let candidates = games.filter { game in
            let tokens = Set(SteamLibraryService.normalizedStoreTitle(game.name).split(separator: " "))
            return !queryTokens.isEmpty && queryTokens.isSubset(of: tokens)
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    func importedGameMetadata(
        executable: URL,
        name: String,
        gogIdentity: GOGInstalledGameIdentity?
    ) async -> StoreLibraryGame? {
        if let gogIdentity,
           let games = try? await services.gogLibrary.loadLibrary(),
           let game = games.first(where: { $0.externalID == gogIdentity.externalID }),
           hasCatalogPresentationMetadata(game) {
            return game
        }
        guard var metadata = await matchStoreMetadata(for: [
            gogIdentity?.name,
            name,
            executable.deletingPathExtension().lastPathComponent,
            executable.deletingLastPathComponent().lastPathComponent,
        ].compactMap { $0 }) else { return nil }
        if let gogIdentity {
            metadata.id = UUID()
            metadata.provider = .gog
            metadata.externalID = gogIdentity.externalID
            metadata.name = gogIdentity.name ?? metadata.name
        }
        return metadata
    }

    func upsertImportedPresentationMetadata(_ metadata: StoreLibraryGame) {
        if let index = storeGames.firstIndex(where: { $0.storeReference == metadata.storeReference }) {
            var value = metadata
            value.id = storeGames[index].id
            value.preserveMeasuredActivity(from: storeGames[index])
            value.customArtworkPath = storeGames[index].customArtworkPath
            value.customArtworkOriginalPath = storeGames[index].customArtworkOriginalPath
            value.customArtworkCrop = storeGames[index].customArtworkCrop
            if let installation = installation(for: storeGames[index]) {
                value.isInstalled = installation.state.representsAnInstallation
                value.installPath = StoragePathResolver.resolve(installation.location, layout: storageLayout).path
                value.installedPlatform = installation.platform
                value.storageBytes = installation.installedSize
            } else {
                value.isInstalled = false
                value.installPath = nil
                value.installedPlatform = nil
                value.storageBytes = nil
            }
            storeGames[index] = value
        } else {
            storeGames.append(metadata)
        }
    }

    func applyRenamedApplicationMetadata(_ metadata: StoreLibraryGame?, to applicationID: UUID, requestedName: String) {
        guard let applicationIndex = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        guard applications[applicationIndex].name == requestedName else { return }
        guard let metadata else {
            applications[applicationIndex].lastResult = "Renamed; no matching metadata found in Steam, Epic Games or GOG."
            save()
            return
        }

        // Keep the user's library name; the store record supplies artwork and
        // description, while the linked application remains the display-name source.
        applications[applicationIndex].name = requestedName
        applications[applicationIndex].publisher = metadata.developer ?? applications[applicationIndex].publisher
        applications[applicationIndex].storeProvider = metadata.provider
        applications[applicationIndex].storeExternalID = metadata.externalID
        applications[applicationIndex].storeMetadataOnly = true
        applications[applicationIndex].lastResult = "Matched metadata from \(metadata.provider.rawValue)"
        if let environmentIndex = environments.firstIndex(where: { $0.id == applications[applicationIndex].environmentID }) {
            environments[environmentIndex].name = requestedName
        }

        if let existingIndex = storeGames.firstIndex(where: {
            $0.provider == metadata.provider && $0.externalID == metadata.externalID
        }) {
            var value = metadata
            value.id = storeGames[existingIndex].id
            value.preserveMeasuredActivity(from: storeGames[existingIndex])
            value.customArtworkPath = storeGames[existingIndex].customArtworkPath
            value.customArtworkOriginalPath = storeGames[existingIndex].customArtworkOriginalPath
            value.customArtworkCrop = storeGames[existingIndex].customArtworkCrop
            // The rename resolved a new presentation identity. Do not merge
            // the old artwork back into the fresh metadata: artworkPath is
            // preferred by GameArtworkView and could otherwise keep showing
            // the provider cover belonging to the previous title. The user's
            // explicitly selected custom cover is independent and preserved.
            if let installation = installation(for: storeGames[existingIndex]) {
                value.isInstalled = installation.state.representsAnInstallation
                value.installPath = StoragePathResolver.resolve(installation.location, layout: storageLayout).path
                value.installedPlatform = installation.platform
                value.storageBytes = installation.installedSize
            } else {
                value.isInstalled = false
                value.installPath = nil
                value.installedPlatform = nil
                value.storageBytes = nil
            }
            storeGames[existingIndex] = value
        } else {
            storeGames.append(metadata)
        }
        save()
    }

    func enrichInstalledApplicationMetadata() async {
        guard !isEnrichingInstalledApplicationMetadata else { return }
        isEnrichingInstalledApplicationMetadata = true
        defer { isEnrichingInstalledApplicationMetadata = false }
        let candidates = applications.filter {
            guard !$0.isSteamRuntimeHost else { return false }
            guard !$0.isInstallerOnly else { return false }
            if $0.storeProvider == nil && $0.storeExternalID == nil { return true }
            guard $0.usesStoreMetadataOnly,
                  let reference = $0.storeReference else { return false }
            guard let game = storeGames.first(where: { $0.storeReference == reference }) else { return true }
            return game.artworkPath == nil
                && game.portraitImageURL == nil
                && game.headerImageURL == nil
                && game.backgroundImageURL == nil
                && game.screenshotURLs?.isEmpty != false
        }
        var changed = false
        for candidate in candidates {
            let executable = URL(fileURLWithPath: candidate.executablePath)
            var metadata: StoreLibraryGame?
            if candidate.usesStoreMetadataOnly,
               let provider = candidate.storeProvider,
               let externalID = candidate.storeExternalID {
                switch provider {
                case .steam:
                    let seed = StoreLibraryGame(provider: .steam, externalID: externalID, name: candidate.name)
                    let refreshed = await services.steamLibrary.loadDetails(for: seed)
                    metadata = refreshed.hasPresentationMetadata ? refreshed : nil
                case .epic:
                    metadata = try? await services.epicLibrary.loadLibrary().first { $0.externalID == externalID }
                case .gog:
                    metadata = try? await services.gogLibrary.loadLibrary().first { $0.externalID == externalID }
                    if metadata.map(hasCatalogPresentationMetadata) != true {
                        metadata = await matchStoreMetadata(for: [
                            candidate.name,
                            executable.deletingPathExtension().lastPathComponent,
                            executable.deletingLastPathComponent().lastPathComponent,
                        ])
                        metadata?.id = UUID()
                        metadata?.provider = .gog
                        metadata?.externalID = externalID
                        metadata?.name = candidate.name
                    }
                }
            } else if candidate.storeProvider == nil && candidate.storeExternalID == nil {
                metadata = await matchStoreMetadata(for: [
                    candidate.name,
                    executable.deletingPathExtension().lastPathComponent,
                    executable.deletingLastPathComponent().lastPathComponent,
                ])
            } else {
                metadata = nil
            }
            guard let metadata,
            let index = applications.firstIndex(where: { $0.id == candidate.id }) else { continue }
            applications[index].publisher = metadata.developer ?? applications[index].publisher
            applications[index].storeProvider = metadata.provider
            applications[index].storeExternalID = metadata.externalID
            applications[index].storeMetadataOnly = true
            upsertImportedPresentationMetadata(metadata)
            changed = true
        }
        if changed { save() }
    }

    func adoptGOGInstallationIdentity(
        _ identity: GOGInstalledGameIdentity,
        forApplicationAt applicationIndex: Int
    ) {
        guard applications.indices.contains(applicationIndex) else { return }
        let previousReference = applications[applicationIndex].storeReference
        applications[applicationIndex].storeProvider = .gog
        applications[applicationIndex].storeExternalID = identity.externalID
        applications[applicationIndex].storeMetadataOnly = true
        applications[applicationIndex].lastResult = "Recognized installed GOG game"

        if let existingIndex = storeGames.firstIndex(where: {
            $0.provider == .gog && $0.externalID == identity.externalID
        }) {
            let game = storeGames[existingIndex]
            recordInstallation(
                for: game,
                location: identity.installationURL,
                platform: .windows,
                environmentID: applications[applicationIndex].environmentID,
                executable: URL(fileURLWithPath: applications[applicationIndex].executablePath)
            )
            return
        }

        let presentation = previousReference.flatMap { reference in
            storeGames.first { $0.storeReference == reference }
        }
        let game = StoreLibraryGame(
            provider: .gog,
            externalID: identity.externalID,
            name: identity.name ?? applications[applicationIndex].name,
            developer: presentation?.developer ?? applications[applicationIndex].publisher,
            summary: presentation?.summary,
            artworkPath: presentation?.artworkPath,
            customArtworkPath: applications[applicationIndex].customArtworkPath,
            customArtworkOriginalPath: applications[applicationIndex].customArtworkOriginalPath,
            customArtworkCrop: applications[applicationIndex].customArtworkCrop,
            portraitImageURL: presentation?.portraitImageURL,
            headerImageURL: presentation?.headerImageURL,
            backgroundImageURL: presentation?.backgroundImageURL,
            screenshotURLs: presentation?.screenshotURLs,
            videos: presentation?.videos,
            storeRating: presentation?.storeRating,
            supportsWindows: true,
            supportsNativeMacOS: false,
            isInstalled: true,
            installPath: identity.installationURL.path,
            installedPlatform: .windows,
            storageBytes: applications[applicationIndex].storageBytes,
            compatibility: presentation?.compatibility
        )
        storeGames.append(game)
        recordInstallation(
            for: game,
            location: identity.installationURL,
            platform: .windows,
            environmentID: applications[applicationIndex].environmentID,
            executable: URL(fileURLWithPath: applications[applicationIndex].executablePath)
        )
    }

    nonisolated static func storeSearchTitle(from installerName: String) -> String {
        var value = installerName.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: " ")
        if value.lowercased().hasPrefix("setup ") { value.removeFirst("setup ".count) }
        for suffix in [" setup", " installer", " install"] where value.lowercased().hasSuffix(suffix) {
            value.removeLast(suffix.count)
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func beginInstallation(_ candidate: InstallCandidate, runtimeEngine: RuntimeEngine? = nil) {
        guard installationTask == nil else { return }
        let token = UUID()
        installationToken = token
        installationTask = Task { [weak self] in
            guard let self else { return nil }
            let result = await self.install(candidate, runtimeEngine: runtimeEngine)
            if self.installationToken == token {
                self.installationTask = nil
                self.installationToken = nil
            }
            return result
        }
    }

    func beginInstallerLaunch(_ candidate: InstallCandidate, runtimeEngine: RuntimeEngine) {
        guard installationTask == nil else { return }
        let token = UUID()
        installationToken = token
        installationTask = Task { [weak self] in
            guard let self else { return nil }
            let result = await self.runInstallerOnly(candidate, runtimeEngine: runtimeEngine)
            if self.installationToken == token {
                self.installationTask = nil
                self.installationToken = nil
            }
            return result
        }
    }

    func cancelInstallation() {
        installationTask?.cancel()
        installationTask = nil
        installationToken = nil
        installation = InstallationProgress(state: .cancelled)
    }

    func resetInstallation() {
        installationTask?.cancel()
        installationTask = nil
        installationToken = nil
        installation = InstallationProgress()
    }
}
