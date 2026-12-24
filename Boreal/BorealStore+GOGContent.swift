import Foundation

extension BorealStore {
    func supportsGOGAudioLanguages(for game: StoreLibraryGame) -> Bool {
        game.provider == .gog
            && Witcher3Adapter.supports(game: game)
            && isInstalled(game)
            && installedPlatform(for: game) == .windows
            && installedLocation(for: game) != nil
    }

    func additionalGOGContent(for game: StoreLibraryGame) async throws -> [GOGAdditionalContentGroup] {
        guard game.provider == .gog else { throw CocoaError(.featureUnsupported) }
        return try await services.gogLibrary.additionalContent(appID: game.externalID)
    }

    func downloadedGOGAdditionalContentFiles(
        for game: StoreLibraryGame,
        groupID: String,
        item: GOGAdditionalContentItem
    ) -> [URL] {
        let directory = gogAdditionalContentDirectory(for: game, groupID: groupID, item: item)
        guard FileManager.default.fileExists(atPath: directory.path),
              let enumerator = FileManager.default.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
              ) else { return [] }
        return enumerator.compactMap { value in
            guard let url = value as? URL,
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            return url
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func gogAdditionalContentDownloadState(
        for game: StoreLibraryGame,
        groupID: String,
        item: GOGAdditionalContentItem
    ) -> GOGAdditionalContentDownloadState? {
        gogAdditionalContentDownloads[gogAdditionalContentDownloadKey(for: game, groupID: groupID, item: item)]
    }

    func isGOGAdditionalContentDownloaded(
        for game: StoreLibraryGame,
        groupID: String,
        item: GOGAdditionalContentItem
    ) -> Bool {
        let directory = gogAdditionalContentDirectory(for: game, groupID: groupID, item: item)
        let marker = directory.appending(path: ".boreal-gog-content-complete")
        guard let data = try? Data(contentsOf: marker),
              let relativePaths = try? JSONDecoder().decode([String].self, from: data),
              !relativePaths.isEmpty else { return false }
        return relativePaths.allSatisfy { relativePath in
            let fileURL = directory.appending(path: relativePath).standardizedFileURL
            guard fileURL.path.hasPrefix(directory.standardizedFileURL.path + "/"),
                  let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) else { return false }
            return values.isRegularFile == true && (values.fileSize ?? 0) > 0
        }
    }

    func downloadGOGAdditionalContent(
        _ item: GOGAdditionalContentItem,
        groupID: String,
        for game: StoreLibraryGame
    ) {
        guard game.provider == .gog else { return }
        let key = gogAdditionalContentDownloadKey(for: game, groupID: groupID, item: item)
        guard gogAdditionalContentDownloadTasks[key] == nil else { return }
        let totalBytes = !item.files.isEmpty && item.files.allSatisfy { $0.sizeBytes != nil }
            ? item.files.compactMap(\.sizeBytes).reduce(Int64(0), +)
            : nil
        let token = UUID()
        gogAdditionalContentDownloadTokens[key] = token
        gogAdditionalContentDownloads[key] = GOGAdditionalContentDownloadState(
            phase: .downloading,
            totalBytes: totalBytes
        )

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.services.gogLibrary.downloadAdditionalContent(
                    appID: game.externalID,
                    groupID: groupID,
                    item: item,
                    destinationRoot: self.gogAdditionalContentDirectory(for: game, groupID: groupID, item: item),
                    progress: { transferredBytes, totalBytes, networkBytesPerSecond in
                        await self.updateGOGAdditionalContentDownloadProgress(
                            key: key,
                            token: token,
                            transferredBytes: transferredBytes,
                            totalBytes: totalBytes,
                            networkBytesPerSecond: networkBytesPerSecond
                        )
                    }
                )
                guard self.gogAdditionalContentDownloadTokens[key] == token else { return }
                var state = self.gogAdditionalContentDownloads[key]
                    ?? GOGAdditionalContentDownloadState(phase: .downloaded)
                state.phase = .downloaded
                if let totalBytes = state.totalBytes { state.transferredBytes = totalBytes }
                state.error = nil
                self.gogAdditionalContentDownloads[key] = state
            } catch {
                guard self.gogAdditionalContentDownloadTokens[key] == token else { return }
                var state = self.gogAdditionalContentDownloads[key]
                    ?? GOGAdditionalContentDownloadState(phase: .failed)
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    state.phase = .cancelled
                    state.error = nil
                } else {
                    state.phase = .failed
                    state.error = error.localizedDescription
                }
                self.gogAdditionalContentDownloads[key] = state
            }
            self.gogAdditionalContentDownloadTasks[key] = nil
            self.gogAdditionalContentDownloadTokens[key] = nil
        }
        gogAdditionalContentDownloadTasks[key] = task
    }

    func cancelGOGAdditionalContentDownload(
        for game: StoreLibraryGame,
        groupID: String,
        item: GOGAdditionalContentItem
    ) {
        let key = gogAdditionalContentDownloadKey(for: game, groupID: groupID, item: item)
        guard gogAdditionalContentDownloadTasks[key] != nil else { return }
        gogAdditionalContentDownloadTokens[key] = nil
        gogAdditionalContentDownloadTasks[key]?.cancel()
        gogAdditionalContentDownloadTasks[key] = nil
        var state = gogAdditionalContentDownloads[key]
            ?? GOGAdditionalContentDownloadState(phase: .cancelled)
        state.phase = .cancelled
        state.error = nil
        gogAdditionalContentDownloads[key] = state
    }

    private func updateGOGAdditionalContentDownloadProgress(
        key: String,
        token: UUID,
        transferredBytes: Int64,
        totalBytes: Int64?,
        networkBytesPerSecond: Double?
    ) {
        guard gogAdditionalContentDownloadTokens[key] == token,
              var state = gogAdditionalContentDownloads[key],
              state.phase == .downloading else { return }
        let isCurrentProgress = transferredBytes >= state.transferredBytes
        state.transferredBytes = max(state.transferredBytes, transferredBytes)
        if let totalBytes, totalBytes > 0 { state.totalBytes = totalBytes }
        if isCurrentProgress, let networkBytesPerSecond, networkBytesPerSecond > 0 {
            state.networkBytesPerSecond = networkBytesPerSecond
        }
        gogAdditionalContentDownloads[key] = state
    }

    private func gogAdditionalContentDownloadKey(
        for game: StoreLibraryGame,
        groupID: String,
        item: GOGAdditionalContentItem
    ) -> String {
        "\(game.externalID):\(groupID):\(item.id)"
    }

    func installGOGAdditionalContent(_ installer: URL, for game: StoreLibraryGame) {
        guard game.provider == .gog,
              isInstalled(game),
              installedPlatform(for: game) == .windows else { return }
        let installationRoot = installedLocation(for: game)
        guard let installationRoot, isDirectory(installationRoot) else {
            presentedIssue = BorealIssue(
                title: String(localized: "\(game.name) installation couldn’t be found", table: "Errors"),
                stage: String(localized: "Preparing the GOG patch or DLC installer.", table: "Errors"),
                recovery: String(localized: "Verify or repair the GOG game installation, then try again.", table: "Errors"),
                technicalDetails: "GOG app ID: \(game.externalID)\nExpected path: \(installationRoot?.path ?? "unavailable")"
            )
            return
        }
        guard let application = linkedApplication(for: game),
              !application.isInstallerOnly,
              !application.isSteamRuntimeHost,
              application.status != .running,
              !application.status.isBusy else { return }
        let target = GOGAdditionalContentInstallTarget(
            appID: game.externalID,
            gameName: game.name,
            installationRoot: installationRoot
        )
        Task { await runWindowsInstallerAsync(installer, for: application.id, gogTarget: target) }
    }

    private func gogAdditionalContentDirectory(
        for game: StoreLibraryGame,
        groupID: String,
        item: GOGAdditionalContentItem
    ) -> URL {
        storageLayout.rootURL
            .appending(path: "Downloads/GOG/Additional Content", directoryHint: .isDirectory)
            .appending(path: Self.gogAdditionalContentPathComponent(game.externalID), directoryHint: .isDirectory)
            .appending(path: Self.gogAdditionalContentPathComponent(groupID), directoryHint: .isDirectory)
            .appending(path: Self.gogAdditionalContentPathComponent(item.id), directoryHint: .isDirectory)
            .standardizedFileURL
    }

    private nonisolated static func gogAdditionalContentPathComponent(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        let result = value.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }.joined()
        return result.isEmpty || result == "." || result == ".." ? "content" : result
    }

    func availableGOGAudioLanguages(for game: StoreLibraryGame) async throws -> [String] {
        guard supportsGOGAudioLanguages(for: game) else {
            throw CocoaError(.featureUnsupported)
        }
        return try await services.gogLibrary.availableLanguages(appID: game.externalID)
    }

    func installGOGAudioLanguage(_ languageCode: String, for game: StoreLibraryGame) {
        let key = storeOperationKey(for: game)
        guard supportsGOGAudioLanguages(for: game),
              game.resolvedEntitlementState.isUsable,
              storeGameOperations[key] == nil,
              linkedApplication(for: game)?.status.isBusy != true,
              let installationURL = installedLocation(for: game) else { return }

        let token = UUID()
        storeOperationTokens[key] = token
        storeGameOperations[key] = .installing(StoreGameOperationProgress(
            message: "Preparing GOG audio language…",
            fractionCompleted: nil,
            phase: .preparing
        ))
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let update: @Sendable (StoreGameOperationProgress) async -> Void = { [weak self] progress in
                    await self?.updateMaintenanceProgress(progress, key: key, token: token)
                }
                try await services.gogLibrary.installLanguage(
                    appID: game.externalID,
                    installationURL: installationURL,
                    platform: .windows,
                    languageCode: languageCode,
                    progress: update
                )
                try Task.checkCancellation()
                guard storeOperationTokens[key] == token else { return }
                if let index = installations.firstIndex(where: {
                    $0.gameID == game.id || $0.storeReference == game.storeReference
                }) {
                    installations[index].language = languageCode
                    installations[index].installedSize = GameStorage.allocatedSize(of: installationURL)
                    installations[index].lastSeenAt = .now
                    installations[index].updatedAt = .now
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
                present(
                    error,
                    title: String(localized: "The GOG audio language couldn’t be installed", table: "Errors"),
                    stage: String(localized: "Updating the existing Witcher 3 installation", table: "Errors")
                )
            }
        }
        storeOperationTasks[key] = task
    }
}
