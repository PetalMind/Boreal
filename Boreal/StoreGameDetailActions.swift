import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct StoreGameCoverEditorState: Identifiable {
    let gameID: UUID
    let sourceData: Data
    let crop: ArtworkCrop

    var id: UUID { gameID }
}

extension StoreGameDetailView {
    func showGameFiles() {
        guard let url = store.installedLocation(for: currentGame) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func chooseCustomCover() {
        if let path = currentGame.customArtworkOriginalPath, let data = imageData(atPath: path) {
            coverEditorState = StoreGameCoverEditorState(
                gameID: currentGame.id,
                sourceData: data,
                crop: currentGame.customArtworkCrop ?? .centered
            )
            return
        }
        if let path = currentGame.customArtworkPath, let data = imageData(atPath: path) {
            coverEditorState = StoreGameCoverEditorState(gameID: currentGame.id, sourceData: data, crop: .centered)
            return
        }

        let panel = NSOpenPanel()
        panel.title = String(localized: .Library.changeCoverTitle)
        panel.message = String(localized: .Library.changeCoverMessage)
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let hasSecurityScope = url.startAccessingSecurityScopedResource()
        defer { if hasSecurityScope { url.stopAccessingSecurityScopedResource() } }
        guard let data = imageData(atPath: url.path) else { return }
        coverEditorState = StoreGameCoverEditorState(gameID: currentGame.id, sourceData: data, crop: .centered)
    }

    private func imageData(atPath path: String) -> Data? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), NSImage(data: data) != nil else { return nil }
        return data
    }

    func openSteam() {
        let isInstalled = store.isInstalled(currentGame)
        let action = isInstalled
            ? "rungameid"
            : (store.usesSteamOnM1Wine || currentGame.supportsNativeMacOS == true ? "install" : "store")
        if !store.usesSteamOnM1Wine, isInstalled,
           store.installedPlatform(for: currentGame) == .nativeMacOS,
           let location = store.installedLocation(for: currentGame) {
            expectNativeGame(at: URL(fileURLWithPath: location.path, isDirectory: true))
        }
        if let url = URL(string: "steam://\(action)/\(game.externalID)") {
            store.openSteam(url, launchArguments: linkedApplication?.resolvedCompatibilityProfile.parsedLaunchArguments ?? [])
        }
    }

    func openNativeInstallation() {
        guard let path = store.installedLocation(for: currentGame)?.path else { return }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        if let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            for case let candidate as URL in enumerator
            where candidate.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
                expectNativeGame(at: candidate)
                NSWorkspace.shared.open(candidate)
                return
            }
        }
        NSWorkspace.shared.open(root)
    }

    private func expectNativeGame(at url: URL) {
        GameOverlayController.shared.expectNativeGame(
            name: currentGame.name,
            installationURL: url,
            artworkURL: currentGame.portraitImageURL ?? currentGame.headerImageURL,
            storeURL: currentGame.discordStorePageURL
        )
    }

    func locateInstalledGame() {
        let acceptsMacApplications = store.preferredStoreInstallationPlatform(for: currentGame) == .nativeMacOS
        let panel = NSOpenPanel()
        panel.title = String(localized: .Library.locateGameTitle(game.name))
        panel.message = String(localized: acceptsMacApplications ? .Library.locateGameMessageMac : .Library.locateGameMessageWindows)
        panel.prompt = String(localized: .Library.addToBoreal)
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types = [UTType(filenameExtension: "exe") ?? .data]
        if acceptsMacApplications { types.append(.applicationBundle) }
        panel.allowedContentTypes = types
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.registerExistingGame(game, at: url)
    }

    func openStorePage() {
        guard let url = URL(string: "https://store.steampowered.com/app/\(game.externalID)") else { return }
        NSWorkspace.shared.open(url)
    }

    var uninstallConfirmationMessage: LocalizedStringResource {
        if game.provider == .steam { return .Library.uninstallMessageSteam }
        if linkedApplication != nil {
            return game.provider == .gog ? .Library.uninstallMessageLinkedGOG : .Library.uninstallMessageLinkedEpic
        }
        return game.provider == .gog ? .Library.uninstallMessageGOG : .Library.uninstallMessageEpic
    }

    func uninstallGame() {
        if let application = linkedApplication, application.usesStoreMetadataOnly {
            store.removeApplication(application.id)
        } else if game.provider == .steam {
            if let url = URL(string: "steam://uninstall/\(game.externalID)") { store.openSteam(url) }
        } else {
            store.uninstallStoreGame(currentGame)
        }
    }
}

/// File pickers shared by store games and apps added by hand.
enum GameFilePanels {
    static func selectMainExecutable(for application: WindowsApplication, store: BorealStore) {
        let panel = panel(
            title: .Library.changeMainExecutableTitle,
            message: .Library.changeMainExecutableMessage,
            prompt: .Library.useAsMain,
            types: [UTType(filenameExtension: "exe") ?? .data]
        )
        panel.directoryURL = URL(fileURLWithPath: application.executablePath).deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let hasSecurityScope = url.startAccessingSecurityScopedResource()
        defer { if hasSecurityScope { url.stopAccessingSecurityScopedResource() } }
        store.setPrimaryExecutable(url, for: application.id)
    }

    static func selectWindowsInstaller(for application: WindowsApplication, store: BorealStore) {
        let panel = panel(
            title: .Library.installPatchTitle(application.name),
            message: .Library.installPatchMessage(application.name),
            prompt: .Library.runInstaller,
            types: [UTType(filenameExtension: "exe") ?? .data, UTType(filenameExtension: "msi") ?? .data]
        )
        guard panel.runModal() == .OK, let installer = panel.url else { return }
        store.runWindowsInstaller(installer, for: application.id)
    }

    static func selectDLSSUnlockerArchive(for application: WindowsApplication, store: BorealStore) {
        let panel = panel(
            title: .Library.installUnlockerTitle,
            message: .Library.installUnlockerMessage,
            prompt: .Library.installUnlocker,
            types: [.zip]
        )
        guard panel.runModal() == .OK, let archive = panel.url else { return }
        store.installDLSSUnlocker(archive, for: application.id)
    }

    private static func panel(
        title: LocalizedStringResource,
        message: LocalizedStringResource,
        prompt: LocalizedStringResource,
        types: [UTType]
    ) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.title = String(localized: title)
        panel.message = String(localized: message)
        panel.prompt = String(localized: prompt)
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = types
        return panel
    }
}
