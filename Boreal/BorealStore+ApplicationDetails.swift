import Foundation

extension BorealStore {
    func activePlaySessionStart(for game: StoreLibraryGame) -> Date? {
        guard let application = linkedApplication(for: game), activePlaySessions[application.id] != nil else { return nil }
        return storeGames.first(where: {
            $0.provider == game.provider && $0.externalID == game.externalID
        })?.activePlaySession?.startedAt
    }
    func activePlaySessionElapsed(for game: StoreLibraryGame) -> TimeInterval? {
        guard let application = linkedApplication(for: game),
              let active = activePlaySessions[application.id],
              let session = storeGames.first(where: {
                  $0.provider == game.provider && $0.externalID == game.externalID
              })?.playSessions?.first(where: { $0.id == active.sessionID }) else { return nil }
        let components = active.checkpointInstant.duration(to: ContinuousClock().now).components
        return session.duration
            + max(0, Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000)
    }
    func isFavorite(key: String) -> Bool { favoriteKeys.contains(key) }

    func auxiliaryExecutables(for application: WindowsApplication) -> [AuxiliaryExecutable] {
        application.resolvedAuxiliaryExecutables.filter {
            FileManager.default.fileExists(atPath: $0.executablePath)
        }
    }

    /// Changes the executable used by the main Play action while keeping the
    /// other discovered executables as auxiliary game actions. Provider launch
    /// plans must not replace an explicit user choice on the next launch.
    func setPrimaryExecutable(_ requestedURL: URL, for applicationID: UUID) {
        let selected = requestedURL.standardizedFileURL
        guard let index = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        let application = applications[index]
        guard !application.isSteamRuntimeHost,
              !application.isInstallerOnly,
              application.status != .running,
              !application.status.isBusy,
              selected.pathExtension.caseInsensitiveCompare("exe") == .orderedSame,
              FileManager.default.fileExists(atPath: selected.path),
              ExecutableDiscovery.isEligibleExecutablePath(selected.lastPathComponent) else {
            presentedIssue = BorealIssue(
                title: String(localized: "This executable couldn’t be selected"),
                stage: String(localized: "Validating the Windows executable for the main Play action."),
                recovery: String(localized: "Choose an existing Windows .exe file, not an installer, updater, helper, or uninstaller."),
                technicalDetails: selected.path
            )
            return
        }

        let previousRoot = auxiliarySearchRoot(for: application)
        let searchRoot = isWithin(selected, root: previousRoot)
            ? previousRoot
            : selected.deletingLastPathComponent().standardizedFileURL
        applications[index].executablePath = selected.path
        applications[index].usesCustomLaunchExecutable = true
        applications[index].auxiliaryExecutables = nil
        applications[index].status = .ready
        applications[index].lastResult = String(
            format: String(localized: "Main executable changed to %@"),
            selected.lastPathComponent
        )
        applications[index].lastExitCode = nil
        applications[index].lastFailureStage = nil
        applications[index].lastErrorDetail = nil
        executionStates[applicationID] = .idle
        lastLaunchDiagnoses[applicationID] = nil
        lastLaunchPlans[applicationID] = nil

        if let provider = application.storeProvider,
           let externalID = application.storeExternalID,
           let game = storeGames.first(where: { $0.provider == provider && $0.externalID == externalID }),
           let installation = installation(for: game),
           isWithin(selected, root: InstallationStateResolver.resolvedLocation(for: installation, layout: storageLayout)) {
            let platform = installation.platform
            recordInstallation(
                for: game,
                location: InstallationStateResolver.resolvedLocation(for: installation, layout: storageLayout),
                platform: platform,
                environmentID: application.environmentID,
                executable: selected
            )
        }
        save()

        Task { [weak self] in
            guard let self else { return }
            await refreshAuxiliaryExecutables(for: applicationID, searchRoot: searchRoot)
            save()
        }
    }

    func runAuxiliaryExecutable(_ action: AuxiliaryExecutable, for applicationID: UUID) {
        Task { await runAuxiliaryExecutableAsync(action, for: applicationID) }
    }

    func isWithin(_ child: URL, root: URL) -> Bool {
        let childPath = child.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        return childPath == rootPath || childPath.hasPrefix(rootPath + "/")
    }

    func runWindowsInstaller(_ installer: URL, for applicationID: UUID) {
        Task { await runWindowsInstallerAsync(installer, for: applicationID) }
    }

    func dlssUnlockerInstalled(for application: WindowsApplication) -> Bool {
        guard GameLaunchCompatibility.supportsDLSSUnlocker(for: application),
              let environmentRecord = environment(id: application.environmentID),
              let managed = managedEnvironment(from: environmentRecord),
              let executable = dlssUnlockerExecutable(for: application, in: managed) else { return false }
        return GameLaunchCompatibility.isDLSSUnlockerInstalled(nextTo: executable)
    }

    func installDLSSUnlocker(_ archive: URL, for applicationID: UUID) {
        Task { await installDLSSUnlockerAsync(archive, for: applicationID) }
    }

    func uninstallDLSSUnlocker(for applicationID: UUID) {
        Task { await uninstallDLSSUnlockerAsync(for: applicationID) }
    }

    func toggleFavorite(key: String) {
        if favoriteKeys.contains(key) { favoriteKeys.remove(key) }
        else { favoriteKeys.insert(key) }
        save()
    }

    func removeFromLibrary(key: String) {
        hiddenLibraryKeys.insert(key)
        favoriteKeys.remove(key)
        save()
    }

    func restoreToLibrary(key: String) {
        guard hiddenLibraryKeys.remove(key) != nil else { return }
        save()
    }

    func setCustomArtwork(from sourceURL: URL, for applicationID: UUID) {
        do {
            let data = try Data(contentsOf: sourceURL)
            saveCustomArtwork(originalData: data, renderedData: data, crop: .centered, for: applicationID)
        } catch {
            present(error, title: String(localized: "Boreal couldn’t set the custom cover", table: "Errors"), stage: String(localized: "Reading custom artwork", table: "Errors"))
        }
    }

    func setCustomArtwork(from sourceURL: URL, forStoreGameID gameID: UUID) {
        do {
            let data = try Data(contentsOf: sourceURL)
            saveCustomArtwork(originalData: data, renderedData: data, crop: .centered, forStoreGameID: gameID)
        } catch {
            present(error, title: String(localized: "Boreal couldn’t set the custom cover", table: "Errors"), stage: String(localized: "Reading custom artwork", table: "Errors"))
        }
    }

    func saveCustomArtwork(
        originalData: Data,
        renderedData: Data,
        crop: ArtworkCrop,
        for applicationID: UUID
    ) {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        do {
            let paths = try persistCustomArtwork(originalData: originalData, renderedData: renderedData, for: applicationID)
            applications[index].customArtworkPath = paths.processed
            applications[index].customArtworkOriginalPath = paths.original
            applications[index].customArtworkCrop = crop
            if let reference = applications[index].storeReference,
               let gameIndex = storeGames.firstIndex(where: { $0.storeReference == reference }) {
                storeGames[gameIndex].customArtworkPath = paths.processed
                storeGames[gameIndex].customArtworkOriginalPath = paths.original
                storeGames[gameIndex].customArtworkCrop = crop
            }
            save()
        } catch {
            present(error, title: String(localized: "Boreal couldn’t save the custom cover", table: "Errors"), stage: String(localized: "Writing custom artwork", table: "Errors"))
        }
    }

    func saveCustomArtwork(
        originalData: Data,
        renderedData: Data,
        crop: ArtworkCrop,
        forStoreGameID gameID: UUID
    ) {
        guard let index = storeGames.firstIndex(where: { $0.id == gameID }) else { return }
        do {
            let paths = try persistCustomArtwork(originalData: originalData, renderedData: renderedData, for: gameID)
            storeGames[index].customArtworkPath = paths.processed
            storeGames[index].customArtworkOriginalPath = paths.original
            storeGames[index].customArtworkCrop = crop
            if let applicationIndex = applications.firstIndex(where: { $0.storeReference == storeGames[index].storeReference }) {
                applications[applicationIndex].customArtworkPath = paths.processed
                applications[applicationIndex].customArtworkOriginalPath = paths.original
                applications[applicationIndex].customArtworkCrop = crop
            }
            save()
        } catch {
            present(error, title: String(localized: "Boreal couldn’t save the custom cover", table: "Errors"), stage: String(localized: "Writing custom artwork", table: "Errors"))
        }
    }

    func resetCustomArtwork(for applicationID: UUID) {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        let oldPaths = [applications[index].customArtworkPath, applications[index].customArtworkOriginalPath].compactMap { $0 }
        applications[index].customArtworkPath = nil
        applications[index].customArtworkOriginalPath = nil
        applications[index].customArtworkCrop = nil
        if let reference = applications[index].storeReference,
           let gameIndex = storeGames.firstIndex(where: { $0.storeReference == reference }) {
            storeGames[gameIndex].customArtworkPath = nil
            storeGames[gameIndex].customArtworkOriginalPath = nil
            storeGames[gameIndex].customArtworkCrop = nil
        }
        removeCustomArtworkFiles(oldPaths, for: applicationID)
        save()
    }

    func resetCustomArtwork(forStoreGameID gameID: UUID) {
        guard let index = storeGames.firstIndex(where: { $0.id == gameID }) else { return }
        let oldPaths = [storeGames[index].customArtworkPath, storeGames[index].customArtworkOriginalPath].compactMap { $0 }
        storeGames[index].customArtworkPath = nil
        storeGames[index].customArtworkOriginalPath = nil
        storeGames[index].customArtworkCrop = nil
        if let applicationIndex = applications.firstIndex(where: { $0.storeReference == storeGames[index].storeReference }) {
            applications[applicationIndex].customArtworkPath = nil
            applications[applicationIndex].customArtworkOriginalPath = nil
            applications[applicationIndex].customArtworkCrop = nil
        }
        removeCustomArtworkFiles(oldPaths, for: gameID)
        save()
    }

    private func persistCustomArtwork(originalData: Data, renderedData: Data, for targetID: UUID) throws -> (original: String, processed: String) {
        let directory = storageLayout.rootURL.appending(path: "Artwork/Custom/\(targetID.uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let originalURL = directory.appending(path: "cover-original", directoryHint: .notDirectory)
        let processedURL = directory.appending(path: "cover.png", directoryHint: .notDirectory)
        try originalData.write(to: originalURL, options: .atomic)
        try renderedData.write(to: processedURL, options: .atomic)
        return (originalURL.path, processedURL.path)
    }

    private func removeCustomArtworkFiles(_ paths: [String], for targetID: UUID) {
        for path in paths { try? FileManager.default.removeItem(at: URL(fileURLWithPath: path)) }
        let directory = storageLayout.rootURL.appending(path: "Artwork/Custom/\(targetID.uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: directory)
    }
}
