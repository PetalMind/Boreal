import AppKit
import Foundation

extension BorealStore {
    func supportsMods(for game: StoreLibraryGame) -> Bool {
        modGameContext(for: game) != nil
    }

    /// Keeps the Mods entry point visible when Boreal can identify the game,
    /// even if its verified mod runtime is not available for that edition.
    func shouldShowModsTab(for game: StoreLibraryGame) -> Bool {
        // The key covers everything that decides about support except the files.
        let key = [game.id.uuidString, game.name, installedLocation(for: game)?.path ?? "", linkedApplication(for: game)?.executablePath ?? ""]
            .joined(separator: "|")
        return modSupport.value(for: key) { supportsMods(for: game) }
            || GTAIVModAdapter.supports(game: game)
            || Witcher2Adapter.supports(game: game)
            || Witcher3Adapter.supports(game: game)
            || GTASAModLoaderAdapter.isDefinitiveEdition(game: game)
    }

    func modGameRoot(for game: StoreLibraryGame) -> URL? {
        modGameContext(for: game)?.gameRoot
    }

    func modState(for game: StoreLibraryGame) -> ModGameState? {
        modStates[game.id]
    }

    func modProfiles(for game: StoreLibraryGame) -> [ModProfileDescriptor] {
        modManager(for: game).profiles(for: game.id)
    }

    func modDeploymentHealth(for game: StoreLibraryGame) -> ModDeploymentHealth? {
        modHealth[game.id]
    }

    func isModOperationActive(for game: StoreLibraryGame) -> Bool {
        modOperationGameIDs.contains(game.id) || modLibraryLoadingGameIDs.contains(game.id)
    }

    func modOperationMessage(for game: StoreLibraryGame) -> String? {
        if let message = modOperationMessages[game.id] {
            return message
        }
        if modLibraryLoadingGameIDs.contains(game.id) {
            return "Loading mods…"
        }
        if modOperationGameIDs.contains(game.id) {
            return "Updating mods…"
        }
        return nil
    }

    func refreshMods(for game: StoreLibraryGame) {
        guard !isModOperationActive(for: game) else { return }
        guard let context = modGameContext(for: game) else {
            modStates[game.id] = nil
            modHealth[game.id] = nil
            return
        }
        let gameID = game.id
        let manager = modManager(for: game)
        guard modLibraryLoadingGameIDs.insert(gameID).inserted else { return }
        Task { @MainActor [weak self] in
            defer { self?.modLibraryLoadingGameIDs.remove(gameID) }
            do {
                let state = try await Task.detached(priority: .utility) {
                    try manager.load(
                        gameID: gameID,
                        gameRoot: context.gameRoot,
                        pluginsFile: context.pluginsFile,
                        profileID: nil,
                        auxiliaryRoot: context.auxiliaryRoot
                    )
                }.value
                var contextualState = state
                contextualState.auxiliaryRoot = context.auxiliaryRoot
                self?.modStates[gameID] = contextualState
                self?.refreshModHealth(for: game, state: contextualState, context: context)
            } catch {
                self?.present(error, title: "Mods couldn’t be loaded", stage: "Reading the mod profile")
            }
        }
    }

    func gtaIVXLiveLessStatus(for game: StoreLibraryGame) -> GTAIVXLiveLessStatus {
        guard GTAIVModAdapter.supports(game: game) else { return .unavailable }
        return gtaIVXLiveLessStatuses[game.id] ?? .checking
    }

    func refreshGTAIVXLiveLess(for game: StoreLibraryGame) {
        guard GTAIVModAdapter.supports(game: game),
              let gameRoot = gtaIVGameRoot(for: game) else {
            gtaIVXLiveLessStatuses[game.id] = .unavailable
            return
        }
        let installer = gtaIVXLiveLessInstaller
        let gameID = game.id
        gtaIVXLiveLessStatuses[gameID] = .checking
        Task { @MainActor [weak self] in
            let status = await Task.detached(priority: .utility) {
                installer.status(gameID: gameID, gameRoot: gameRoot)
            }.value
            self?.gtaIVXLiveLessStatuses[gameID] = status
        }
    }

    func installGTAIVXLiveLess(for game: StoreLibraryGame) {
        guard GTAIVModAdapter.supports(game: game) else { return }
        guard !isGameActive(for: game) else {
            present(GTAIVXLiveLessError.gameActive, title: "XLiveLess couldn’t be installed", stage: "Close GTA IV before changing its game files")
            return
        }
        guard let gameRoot = gtaIVGameRoot(for: game),
              !isModOperationActive(for: game),
              modOperationGameIDs.insert(game.id).inserted else { return }
        let gameID = game.id
        let installer = gtaIVXLiveLessInstaller
        Task { @MainActor [weak self] in
            defer {
                self?.modOperationGameIDs.remove(gameID)
                self?.refreshGTAIVXLiveLess(for: game)
            }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try await installer.install(gameID: gameID, gameRoot: gameRoot)
                }.value
            } catch {
                self?.present(error, title: "XLiveLess couldn’t be installed", stage: "Downloading, validating, and installing xlive.dll")
            }
        }
    }

    func restoreOriginalGTAIVXLiveLess(for game: StoreLibraryGame) {
        guard GTAIVModAdapter.supports(game: game) else { return }
        guard !isGameActive(for: game) else {
            present(GTAIVXLiveLessError.gameActive, title: "XLiveLess couldn’t be removed", stage: "Close GTA IV before changing its game files")
            return
        }
        guard let gameRoot = gtaIVGameRoot(for: game),
              !isModOperationActive(for: game),
              modOperationGameIDs.insert(game.id).inserted else { return }
        let gameID = game.id
        let installer = gtaIVXLiveLessInstaller
        Task { @MainActor [weak self] in
            defer {
                self?.modOperationGameIDs.remove(gameID)
                self?.refreshGTAIVXLiveLess(for: game)
            }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try installer.restoreOriginal(gameID: gameID, gameRoot: gameRoot)
                }.value
            } catch {
                self?.present(error, title: "XLiveLess couldn’t be removed", stage: "Restoring the original xlive.dll")
            }
        }
    }

    private func gtaIVGameRoot(for game: StoreLibraryGame) -> URL? {
        GTAIVModAdapter.gameRoot(
            installationRoot: installedLocation(for: game),
            executable: linkedApplication(for: game).map { URL(fileURLWithPath: $0.executablePath) }
        )
    }

    private func isGameActive(for game: StoreLibraryGame) -> Bool {
        linkedApplication(for: game).map { $0.status == .running || $0.status.isBusy } ?? false
    }

    func inspectModArchive(_ archive: URL, for game: StoreLibraryGame) async -> ModInstallPreview? {
        guard let manager = modManagerIfSupported(for: game) else {
            present(ModManagerError.unsupportedGame(game.name), title: "Mod manager unavailable", stage: "Checking the selected game")
            return nil
        }
        guard !isModOperationActive(for: game), modOperationGameIDs.insert(game.id).inserted else { return nil }
        modOperationMessages[game.id] = "Inspecting \(archive.lastPathComponent)…"
        defer {
            modOperationMessages.removeValue(forKey: game.id)
            modOperationGameIDs.remove(game.id)
        }
        let context = modGameContext(for: game)
        do {
            return try await Task.detached(priority: .userInitiated) {
                try manager.inspect(
                    archive: archive,
                    gameID: game.id,
                    gameRoot: context?.gameRoot,
                    pluginsFile: context?.pluginsFile
                )
            }.value
        } catch {
            present(error, title: "Mod archive couldn’t be read", stage: "Inspecting the archive")
            return nil
        }
    }

    func discardModInstallPreview(_ preview: ModInstallPreview) {
        modManager(for: preview.adapter).discardPreview(preview)
    }

    func installMod(_ preview: ModInstallPreview, for game: StoreLibraryGame) {
        guard preview.gameID == game.id,
              let context = modGameContext(for: game),
              let profileID = modStates[game.id]?.profileID,
              !isModOperationActive(for: game),
              modOperationGameIDs.insert(game.id).inserted else { return }
        let gameID = game.id
        modOperationMessages[gameID] = "Adding \(preview.archiveName)…"
        let manager = modManager(for: game)
        Task { @MainActor [weak self] in
            defer {
                self?.modOperationMessages.removeValue(forKey: gameID)
                self?.modOperationGameIDs.remove(gameID)
            }
            do {
                let state = try await Task.detached(priority: .userInitiated) {
                    var installed = try manager.install(
                        preview: preview,
                        gameRoot: context.gameRoot,
                        pluginsFile: context.pluginsFile,
                        profileID: profileID,
                        auxiliaryRoot: context.auxiliaryRoot
                    )
                    installed.auxiliaryRoot = context.auxiliaryRoot
                    // GTA SA:DE and Skyrim archives are immediately deployed
                    // after every install, including a first install. Skyrim
                    // must publish its enabled plugin list to plugins.txt as
                    // soon as the profile receives a new plugin.
                    if preview.adapter == .gtaSanAndreasDefinitiveEdition
                        || preview.adapter == .skyrimSpecialEdition
                        || preview.isUpdate {
                        return try manager.deploy(
                            state: installed,
                            gameRoot: context.gameRoot,
                            pluginsFile: context.pluginsFile
                        )
                    }
                    return installed
                }.value
                var contextualState = state
                contextualState.auxiliaryRoot = context.auxiliaryRoot
                self?.modStates[gameID] = contextualState
                self?.refreshModHealth(for: game, state: contextualState, context: context)
            } catch {
                self?.present(
                    error,
                    title: preview.isUpdate ? "Mod couldn’t be updated" : "Mod couldn’t be installed",
                    stage: preview.adapter == .gtaSanAndreasDefinitiveEdition
                        || preview.adapter == .skyrimSpecialEdition
                        || preview.isUpdate
                        ? "Installing and verifying the deployed mod archive"
                        : "Staging the mod archive"
                )
                self?.modOperationGameIDs.remove(gameID)
                self?.refreshMods(for: game)
            }
        }
    }

    func setModEnabled(_ enabled: Bool, modID: UUID, for game: StoreLibraryGame) {
        guard var state = modStates[game.id], let index = state.mods.firstIndex(where: { $0.id == modID }) else { return }
        guard !state.mods[index].isExternallyDetected || state.adapter == .witcher3 else { return }
        state.mods[index].enabled = enabled
        persistModState(state, for: game)
    }

    func setModsEnabled(_ enabled: Bool, modIDs: Set<UUID>, for game: StoreLibraryGame) {
        guard var state = modStates[game.id] else { return }
        var changed = false
        for index in state.mods.indices where modIDs.contains(state.mods[index].id) && state.mods[index].enabled != enabled {
            guard !state.mods[index].isExternallyDetected || state.adapter == .witcher3 else { continue }
            state.mods[index].enabled = enabled
            changed = true
        }
        if changed { persistModState(state, for: game) }
    }

    func setModVersion(_ version: String?, modID: UUID, for game: StoreLibraryGame) {
        guard var state = modStates[game.id], let index = state.mods.firstIndex(where: { $0.id == modID }) else { return }
        guard !state.mods[index].isExternallyDetected else { return }

        let normalizedVersion = version?.trimmingCharacters(in: .whitespacesAndNewlines)
        state.mods[index].version = normalizedVersion?.isEmpty == true ? nil : normalizedVersion
        persistModState(state, for: game)
    }

    func removeMod(_ modID: UUID, for game: StoreLibraryGame) {
        guard let state = modStates[game.id],
              state.mods.first(where: { $0.id == modID })?.isExternallyDetected != true,
              let context = modGameContext(for: game),
              !isModOperationActive(for: game),
              modOperationGameIDs.insert(game.id).inserted else { return }
        let manager = modManager(for: game)
        let gameID = game.id
        Task { @MainActor [weak self] in
            defer { self?.modOperationGameIDs.remove(gameID) }
            do {
                let next = try await Task.detached(priority: .userInitiated) {
                    try manager.removeMod(modID, from: state)
                }.value
                var contextualState = next
                contextualState.auxiliaryRoot = context.auxiliaryRoot
                self?.modStates[gameID] = contextualState
                self?.refreshModHealth(for: game, state: contextualState, context: context)
            } catch {
                self?.present(error, title: "Mod couldn’t be removed", stage: "Removing the staged mod package")
                self?.modOperationGameIDs.remove(gameID)
                self?.refreshMods(for: game)
            }
        }
    }

    func openModFiles(_ modID: UUID, for game: StoreLibraryGame) {
        guard let manager = modManagerIfSupported(for: game),
              let url = manager.stagedModURL(gameID: game.id, modID: modID) else { return }
        NSWorkspace.shared.open(url)
    }

    func moveMod(from offsets: IndexSet, to destination: Int, for game: StoreLibraryGame) {
        guard !isModOperationActive(for: game), var state = modStates[game.id] else { return }
        var mods = state.mods.sorted { $0.priority < $1.priority }
        let previousOrder = mods.map(\.id)
        guard state.adapter == .witcher3
            || !offsets.contains(where: { mods.indices.contains($0) && mods[$0].isExternallyDetected }) else { return }
        mods = reordered(mods, from: offsets, to: destination)
        guard mods.map(\.id) != previousOrder else { return }
        for index in mods.indices { mods[index].priority = index }
        state.mods = mods
        persistModState(state, for: game)
        if modStates[game.id]?.mods.map(\.id) == mods.map(\.id) {
            deployMods(for: game)
        }
    }

    func setPluginEnabled(_ enabled: Bool, pluginID: String, for game: StoreLibraryGame) {
        guard var state = modStates[game.id], let index = state.plugins.firstIndex(where: { $0.id == pluginID }) else { return }
        state.plugins[index].enabled = enabled
        persistModState(state, for: game)
    }

    func movePlugin(from offsets: IndexSet, to destination: Int, for game: StoreLibraryGame) {
        guard var state = modStates[game.id] else { return }
        var plugins = state.plugins.sorted { $0.loadOrder < $1.loadOrder }
        plugins = reordered(plugins, from: offsets, to: destination)
        for index in plugins.indices { plugins[index].loadOrder = index }
        state.plugins = plugins
        persistModState(state, for: game)
    }

    func deployMods(for game: StoreLibraryGame) {
        guard !isModOperationActive(for: game) else { return }
        guard let state = modStates[game.id] else {
            present(
                ModManagerError.deploymentFailed("The active mod profile is not loaded yet. Refresh the mod list and try again."),
                title: "Mods couldn’t be deployed",
                stage: "Loading the active mod profile"
            )
            refreshMods(for: game)
            return
        }
        guard let context = modGameContext(for: game) else {
            present(
                ModManagerError.gameRootUnavailable,
                title: "Mods couldn’t be deployed",
                stage: "Locating the game installation"
            )
            return
        }
        guard !isModOperationActive(for: game), modOperationGameIDs.insert(game.id).inserted else { return }
        let gameID = game.id
        let manager = modManager(for: game)
        Task { @MainActor [weak self] in
            defer { self?.modOperationGameIDs.remove(gameID) }
            do {
                let deployed = try await Task.detached(priority: .userInitiated) {
                    try manager.deploy(state: state, gameRoot: context.gameRoot, pluginsFile: context.pluginsFile)
                }.value
                var contextualState = deployed
                contextualState.auxiliaryRoot = context.auxiliaryRoot
                self?.modStates[gameID] = contextualState
                self?.refreshModHealth(for: game, state: contextualState, context: context)
            } catch {
                self?.present(error, title: "Mods couldn’t be deployed", stage: "Applying the selected mod profile")
            }
        }
    }

    func switchModProfile(to profileID: String, for game: StoreLibraryGame) {
        guard let context = modGameContext(for: game),
              !isModOperationActive(for: game),
              modOperationGameIDs.insert(game.id).inserted else { return }
        let gameID = game.id
        let manager = modManager(for: game)
        Task { @MainActor [weak self] in
            defer { self?.modOperationGameIDs.remove(gameID) }
            do {
                let state = try await Task.detached(priority: .userInitiated) {
                    try manager.load(
                        gameID: gameID,
                        gameRoot: context.gameRoot,
                        pluginsFile: context.pluginsFile,
                        profileID: profileID,
                        auxiliaryRoot: context.auxiliaryRoot
                    )
                }.value
                try manager.activateProfile(profileID, for: gameID)
                var contextualState = state
                contextualState.auxiliaryRoot = context.auxiliaryRoot
                self?.modStates[gameID] = contextualState
                self?.refreshModHealth(for: game, state: contextualState, context: context)
            } catch {
                self?.present(error, title: "Mod profile couldn’t be loaded", stage: "Switching the active profile")
            }
        }
    }

    func createModProfile(named name: String, for game: StoreLibraryGame) {
        guard let state = modStates[game.id],
              let context = modGameContext(for: game),
              !isModOperationActive(for: game),
              modOperationGameIDs.insert(game.id).inserted else { return }
        let gameID = game.id
        let manager = modManager(for: game)
        Task { @MainActor [weak self] in
            defer { self?.modOperationGameIDs.remove(gameID) }
            do {
                let created = try await Task.detached(priority: .userInitiated) {
                    try manager.createProfile(name: name, from: state)
                }.value
                var contextualState = created
                contextualState.auxiliaryRoot = context.auxiliaryRoot
                self?.modStates[gameID] = contextualState
                self?.refreshModHealth(for: game, state: contextualState, context: context)
            } catch {
                self?.present(error, title: "Mod profile couldn’t be created", stage: "Saving the new profile")
            }
        }
    }

    private func persistModState(_ state: ModGameState, for game: StoreLibraryGame) {
        guard !isModOperationActive(for: game) else { return }
        var normalized = state
        normalized.mods = normalized.mods.enumerated().map { index, mod in
            var value = mod
            value.priority = index
            return value
        }
        normalized.plugins = normalized.plugins.enumerated().map { index, plugin in
            var value = plugin
            value.loadOrder = index
            return value
        }
        do {
            try modManager(for: game).saveProfile(
                gameID: game.id,
                profileID: normalized.profileID,
                profileName: normalized.profileName,
                mods: normalized.mods,
                plugins: normalized.plugins
            )
            modStates[game.id] = normalized
            if let context = modGameContext(for: game) {
                refreshModHealth(for: game, state: normalized, context: context)
            }
        } catch {
            present(error, title: "Mod profile couldn’t be saved", stage: "Saving mod changes")
        }
    }

    private func refreshModHealth(for game: StoreLibraryGame, state: ModGameState, context: ModGameContext) {
        let manager = modManager(for: context.adapter)
        let gameID = game.id
        let fingerprint = ModProfileFingerprint.make(
            mods: state.mods,
            plugins: state.plugins,
            includeExternallyDetected: context.adapter == .witcher3
        )
        Task { @MainActor [weak self] in
            let health = await Task.detached(priority: .utility) {
                manager.deploymentHealth(
                    for: state,
                    gameRoot: context.gameRoot,
                    pluginsFile: context.pluginsFile,
                    auxiliaryRoot: context.auxiliaryRoot
                )
            }.value
            guard let self,
                  let current = self.modStates[gameID],
                  current.profileID == state.profileID,
                  ModProfileFingerprint.make(
                      mods: current.mods,
                      plugins: current.plugins,
                      includeExternallyDetected: context.adapter == .witcher3
                  ) == fingerprint else { return }
            self.modHealth[gameID] = health
        }
    }

    /// Foundation's IndexSet does not provide the SwiftUI Array.move helper.
    /// Keep the reorder operation in the store independent from the view layer.
    private func reordered<Element>(_ values: [Element], from offsets: IndexSet, to destination: Int) -> [Element] {
        let validOffsets = offsets.sorted().filter { values.indices.contains($0) }
        guard !validOffsets.isEmpty else { return values }

        let moving = validOffsets.map { values[$0] }
        var remaining = values.enumerated()
            .filter { !offsets.contains($0.offset) }
            .map(\.element)
        let removedBeforeDestination = validOffsets.filter { $0 < destination }.count
        let insertionIndex = min(
            max(destination - removedBeforeDestination, 0),
            remaining.count
        )
        remaining.insert(contentsOf: moving, at: insertionIndex)
        return remaining
    }

    func repairModdingRuntime(for game: StoreLibraryGame) {
        guard let context = modGameContext(for: game),
              context.adapter == .gtaSanAndreas,
              !isModOperationActive(for: game),
              modOperationGameIDs.insert(game.id).inserted else { return }
        let manager = modManager(for: context.adapter)
        let gameID = game.id
        Task { @MainActor [weak self] in
            defer { self?.modOperationGameIDs.remove(gameID) }
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try manager.repairRuntime(gameRoot: context.gameRoot)
                }.value
                self?.modOperationGameIDs.remove(gameID)
                self?.refreshMods(for: game)
            } catch {
                self?.present(error, title: "Modding runtime couldn’t be repaired", stage: "Preparing GTA San Andreas modding folders")
            }
        }
    }

    private struct ModGameContext: Sendable {
        let gameRoot: URL
        let pluginsFile: URL?
        let adapter: ModGameAdapter
        let auxiliaryRoot: URL?
    }

    private func modGameContext(for game: StoreLibraryGame) -> ModGameContext? {
        let installationRoot = installedLocation(for: game)
        let executable = linkedApplication(for: game).map { URL(fileURLWithPath: $0.executablePath) }
        if SkyrimModAdapter.supports(game: game),
           let gameRoot = SkyrimModAdapter.gameRoot(installationRoot: installationRoot, executable: executable) {
            let pluginsFile = linkedApplication(for: game)
                .flatMap { environment(id: $0.environmentID)?.prefixPath }
                .flatMap { SkyrimModAdapter.pluginsFile(in: URL(fileURLWithPath: $0, isDirectory: true)) }
            return ModGameContext(gameRoot: gameRoot, pluginsFile: pluginsFile, adapter: .skyrimSpecialEdition, auxiliaryRoot: nil)
        }
        if DragonAgeOriginsAdapter.supports(game: game),
           let gameRoot = DragonAgeOriginsAdapter.gameRoot(installationRoot: installationRoot, executable: executable) {
            let managedPrefixAddIns = linkedApplication(for: game)
                .flatMap { environment(id: $0.environmentID)?.prefixPath }
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
                .flatMap { DragonAgeOriginsAdapter.addInsFile(inPrefix: $0) }
            return ModGameContext(
                gameRoot: gameRoot,
                pluginsFile: managedPrefixAddIns ?? DragonAgeOriginsAdapter.addInsFile(in: gameRoot),
                adapter: .dragonAgeOrigins,
                auxiliaryRoot: nil
            )
        }
        if Witcher2Adapter.supports(game: game),
           let gameRoot = Witcher2Adapter.gameRoot(installationRoot: installationRoot, executable: executable) {
            let auxiliaryRoot = linkedApplication(for: game)
                .flatMap { environment(id: $0.environmentID)?.prefixPath }
                .flatMap { Witcher2Adapter.userDataRoot(inPrefix: URL(fileURLWithPath: $0, isDirectory: true)) }
                ?? Witcher2Adapter.userDataRoot(forGameRoot: gameRoot)
            return ModGameContext(gameRoot: gameRoot, pluginsFile: nil, adapter: .witcher2, auxiliaryRoot: auxiliaryRoot)
        }
        if Witcher3Adapter.supports(game: game),
           let gameRoot = Witcher3Adapter.gameRoot(installationRoot: installationRoot, executable: executable) {
            let prefixURL = linkedApplication(for: game)
                .flatMap { environment(id: $0.environmentID)?.prefixPath }
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
            let auxiliaryRoot = prefixURL.flatMap { Witcher3Adapter.documentsRoot(inPrefix: $0) }
                ?? Witcher3Adapter.documentsRoot(forGameRoot: gameRoot)
            return ModGameContext(gameRoot: gameRoot, pluginsFile: nil, adapter: .witcher3, auxiliaryRoot: auxiliaryRoot)
        }
        if GTASADefinitiveEditionAdapter.supports(game: game),
           let gameRoot = GTASADefinitiveEditionAdapter.gameRoot(installationRoot: installationRoot, executable: executable) {
            return ModGameContext(gameRoot: gameRoot, pluginsFile: nil, adapter: .gtaSanAndreasDefinitiveEdition, auxiliaryRoot: nil)
        }
        if GTASAModLoaderAdapter.supports(game: game),
           let gameRoot = GTASAModLoaderAdapter.gameRoot(installationRoot: installationRoot, executable: executable) {
            return ModGameContext(gameRoot: gameRoot, pluginsFile: nil, adapter: .gtaSanAndreas, auxiliaryRoot: nil)
        }
        return nil
    }

    private func modManagerIfSupported(for game: StoreLibraryGame) -> (any GameModManaging)? {
        guard modGameContext(for: game) != nil else { return nil }
        return modManager(for: game)
    }

    func modManager(for game: StoreLibraryGame) -> any GameModManaging {
        if GTASADefinitiveEditionAdapter.supports(game: game) { return gtaDefinitiveEditionModManager }
        if DragonAgeOriginsAdapter.supports(game: game) { return dragonAgeOriginsModManager }
        if Witcher2Adapter.supports(game: game) { return witcher2ModManager }
        if Witcher3Adapter.supports(game: game) { return witcher3ModManager }
        return GTASAModLoaderAdapter.supports(game: game) ? gtaModManager : modManager
    }

    func modManager(for adapter: ModGameAdapter) -> any GameModManaging {
        switch adapter {
        case .gtaSanAndreas: gtaModManager
        case .gtaSanAndreasDefinitiveEdition: gtaDefinitiveEditionModManager
        case .skyrimSpecialEdition: modManager
        case .dragonAgeOrigins: dragonAgeOriginsModManager
        case .witcher2: witcher2ModManager
        case .witcher3: witcher3ModManager
        }
    }

    func modLoaderLaunchArguments(for application: WindowsApplication, gameRoot: URL?) -> [String] {
        let candidate = storeGames.first { game in
            game.provider == application.storeProvider
                && game.externalID == application.storeExternalID
        } ?? {
            guard let provider = application.storeProvider,
                  let externalID = application.storeExternalID else { return nil }
            return StoreLibraryGame(provider: provider, externalID: externalID, name: application.name)
        }()
        guard let candidate, GTASAModLoaderAdapter.supports(game: candidate) else { return [] }
        return gtaModManager.launchArguments(for: gameRoot)
    }
}
