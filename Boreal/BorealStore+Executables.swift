import Foundation

extension BorealStore {
    func forceQuit(_ id: UUID) {
        Task {
            do {
                guard let app = application(id: id),
                      let environmentRecord = environment(id: app.environmentID),
                      let managed = activeEnvironments[id] ?? managedEnvironment(from: environmentRecord),
                      let runtime = try await runtime(for: environmentRecord) else {
                    throw InstallerServiceError.noRuntimeAvailable
                }
                // Mark the stop as requested before the session can end, so it
                // is not reported as a failed launch or retried with another
                // graphics backend.
                requestedStops.insert(id)
                if app.usesSharedSteamGameSession {
                    guard let session = activeSessions[id]
                        ?? recoveredSessionForSharedSteam(application: app, environment: managed) else {
                        throw ProcessRunnerError.sessionNotFound(id)
                    }
                    try await services.processRunner.forceQuitProcessGroup(
                        session: session,
                        environment: managed,
                        runtime: runtime
                    )
                } else {
                    try await services.processRunner.forceQuitEnvironment(environment: managed, runtime: runtime)
                }
                unexpectedLauncherFailures.remove(id)
                // The session monitor may have finished the session already.
                if requestedStops.contains(id) {
                    markEnvironmentEnded(appID: id, environmentSessionEnded: !app.usesSharedSteamGameSession)
                }
            }
            catch {
                requestedStops.remove(id)
                present(error, title: String(localized: "The application couldn’t be force quit", table: "Errors"), stage: String(localized: "Stopping the Windows environment", table: "Errors"))
            }
        }
    }

    func auxiliarySearchRoot(for application: WindowsApplication) -> URL {
        if let provider = application.storeProvider,
           let externalID = application.storeExternalID,
           let game = storeGames.first(where: {
               $0.provider == provider && $0.externalID == externalID
           }),
           let path = installedLocation(for: game)?.path {
            let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return url
            }
        }
        let installerURL = URL(fileURLWithPath: application.installerPath, isDirectory: true).standardizedFileURL
        var installerIsDirectory: ObjCBool = false
        if application.installerPath.hasPrefix("/"),
           FileManager.default.fileExists(atPath: installerURL.path, isDirectory: &installerIsDirectory),
           installerIsDirectory.boolValue {
            return installerURL
        }
        return URL(fileURLWithPath: application.executablePath).deletingLastPathComponent()
    }

    /// For existing GOG installations, hand off to the provider's declared
    /// play task only when it is paired with the selected executable. This
    /// preserves intentional custom choices such as SKSE while allowing
    /// manifest-specific direct game tasks such as Witcher 3's.
    func gogLauncherHandoffPlan(
        for application: WindowsApplication,
        environment: ManagedBorealEnvironment,
        runtime: InstalledRuntime
    ) async -> WindowsLaunchPlan? {
        guard application.storeProvider == .gog,
              let externalID = application.storeExternalID,
              let storedGame = storeGames.first(where: {
                  $0.provider == .gog && $0.externalID == externalID
              }) else { return nil }

        let game = canonicalStoreGame(storedGame)
        guard let candidate = try? await services.launchCoordinator.makeStoreLaunchPlan(
            for: game,
            runtime: runtime,
            environment: environment,
            providerRegistry: services.storeProviders
        ),
        let expectedGamePath = candidate.processExecutablePath,
        !expectedGamePath.isEmpty else { return nil }

        let normalizedPath: (URL) -> String = { $0.standardizedFileURL.path.lowercased() }
        let selectedExecutable = URL(fileURLWithPath: application.executablePath).standardizedFileURL
        let expectedExecutable = URL(fileURLWithPath: expectedGamePath).standardizedFileURL
        let selectedPath = normalizedPath(selectedExecutable)
        let expectedPath = normalizedPath(expectedExecutable)
        let launcherPath = normalizedPath(candidate.executable)
        let expectedWitcherRoot = expectedExecutable
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let isWitcher3REDprelauncher = externalID == "1207664643"
            && selectedExecutable.lastPathComponent.caseInsensitiveCompare("REDprelauncher.exe") == .orderedSame
            && expectedExecutable.lastPathComponent.caseInsensitiveCompare("witcher3.exe") == .orderedSame
            && normalizedPath(selectedExecutable.deletingLastPathComponent()) == normalizedPath(expectedWitcherRoot)
        guard selectedPath == expectedPath || selectedPath == launcherPath || isWitcher3REDprelauncher else { return nil }
        return candidate
    }

    func refreshAuxiliaryExecutables(for applicationID: UUID, searchRoot: URL? = nil) async {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }),
              !applications[index].isSteamRuntimeHost,
              !applications[index].isInstallerOnly else { return }
        let primary = URL(fileURLWithPath: applications[index].executablePath)
        let root = searchRoot ?? auxiliarySearchRoot(for: applications[index])
        let actions = await Task.detached {
            ExecutableDiscovery.auxiliaryExecutables(for: primary, searchRoot: root)
        }.value
        guard let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        applications[currentIndex].auxiliaryExecutables = actions
    }

    func refreshMissingAuxiliaryExecutables() async {
        let applicationIDs = applications.filter {
            $0.auxiliaryExecutables == nil && !$0.isSteamRuntimeHost && !$0.isInstallerOnly
        }.map(\.id)
        guard !applicationIDs.isEmpty else { return }
        for applicationID in applicationIDs {
            await refreshAuxiliaryExecutables(for: applicationID)
        }
        save()
    }

    func normalizeLauncherRedirectors() async {
        let candidates = applications.compactMap { application -> (UUID, URL, URL)? in
            guard !application.isSteamRuntimeHost,
                  !application.isInstallerOnly,
                  (!application.hasCustomLaunchExecutable
                      || isKnownGTASanAndreasDefinitiveEdition(application)) else { return nil }
            let primary = URL(fileURLWithPath: application.executablePath).standardizedFileURL
            return (application.id, primary, auxiliarySearchRoot(for: application))
        }
        let replacements = await Task.detached(priority: .utility) {
            candidates.compactMap { applicationID, primary, searchRoot -> (UUID, URL)? in
                let preferred = ExecutableDiscovery.preferredLaunchExecutable(
                    for: primary,
                    searchRoot: searchRoot
                )
                return preferred == primary ? nil : (applicationID, preferred)
            }
        }.value
        guard !replacements.isEmpty else { return }

        for (applicationID, executable) in replacements {
            guard let index = applications.firstIndex(where: { $0.id == applicationID }) else { continue }
            applications[index].executablePath = executable.path
            applications[index].usesCustomLaunchExecutable = false
            applications[index].auxiliaryExecutables = nil
            applications[index].lastResult = "Direct game executable selected: \(executable.lastPathComponent)"
        }
        save()
    }

    func isKnownGTASanAndreasDefinitiveEdition(_ application: WindowsApplication) -> Bool {
        if application.storeProvider == .steam,
           application.storeExternalID == GameLaunchCompatibility.gtaSanAndreasDefinitiveEditionSteamAppID {
            return true
        }
        let normalizedName = application.name.lowercased()
        return normalizedName.contains("grand theft auto")
            && normalizedName.contains("san andreas")
            && normalizedName.contains("definitive")
    }

    func runAuxiliaryExecutableAsync(_ requestedAction: AuxiliaryExecutable, for applicationID: UUID) async {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        let application = applications[index]
        guard application.status != .running, !application.status.isBusy else { return }
        guard let action = auxiliaryExecutables(for: application).first(where: { $0.id == requestedAction.id }) else {
            presentedIssue = BorealIssue(
                title: String(localized: "This game action is no longer available", table: "Errors"),
                stage: String(localized: "Validating the selected auxiliary executable.", table: "Errors"),
                recovery: String(localized: "Reopen the game details so Boreal can scan the installation again.", table: "Errors"),
                technicalDetails: requestedAction.executablePath
            )
            return
        }
        let executable = URL(fileURLWithPath: action.executablePath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: executable.path) else {
            presentedIssue = BorealIssue(
                title: String(localized: "\(action.displayName) couldn’t open", table: "Errors"),
                stage: String(localized: "Finding the selected executable.", table: "Errors"),
                recovery: String(localized: "Verify or reinstall the game files, then try again.", table: "Errors"),
                technicalDetails: executable.path
            )
            return
        }

        advancedConfigurations[applicationID] = await services.advancedConfigurationStore.configuration(for: applicationID)
        do {
            guard let environmentRecord = environment(id: application.environmentID),
                  var managed = managedEnvironment(from: environmentRecord),
                  let runtime = try await runtime(for: environmentRecord) else {
                throw InstallerServiceError.noRuntimeAvailable
            }
            let launchProfile = GameGraphicsProfiles.effectiveCompatibilityProfile(
                application.resolvedCompatibilityProfile,
                for: application
            )
            let existingComponentReferences = managed.configuration.graphicsComponentReferences
            managed.configuration = EnvironmentConfiguration(
                name: environmentRecord.name,
                profile: launchProfile
            )
            managed.configuration.graphicsComponentReferences = existingComponentReferences
            try GameLaunchCompatibility.prepare(
                application: application,
                environment: managed,
                runtime: runtime
            )
            managed = try await services.environmentManager.configure(managed, runtime: runtime)
            let windowsPlan = WindowsLaunchPlan(
                executable: executable,
                arguments: [],
                environment: [:],
                workingDirectory: executable.deletingLastPathComponent()
            )
            let launchPlan = await makeLaunchPlan(
                windowsPlan,
                applicationID: application.id,
                provider: application.storeProvider,
                externalID: application.storeExternalID,
                environment: managed,
                runtime: runtime,
                profile: launchProfile
            )
            lastLaunchPlans[application.id] = launchPlan
            if let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) {
                applications[currentIndex].graphics = launchPlan.graphicsStack?.backend.displayName ?? launchPlan.graphicsBackend.displayName
            }
            let session = try await services.launchCoordinator.start(
                plan: launchPlan,
                environment: managed,
                runtime: runtime
            ).processSession
            if let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) {
                applications[currentIndex].lastResult = "Opened \(action.displayName)"
                applications[currentIndex].lastErrorDetail = nil
                save()
            }
            Task { [weak self] in
                guard let self else { return }
                do {
                    let result = try await services.processRunner.waitForExit(session)
                    guard let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) else { return }
                    applications[currentIndex].lastResult = result.exitCode == 0
                        ? "\(action.displayName) closed"
                        : "\(action.displayName) exited with code \(result.exitCode)"
                    save()
                } catch {
                    // Losing the bookkeeping receipt does not make the game
                    // installation unavailable, so keep this out of app status.
                }
            }
        } catch {
            present(
                error,
                title: String(localized: "\(action.displayName) couldn’t open", table: "Errors"),
                stage: String(localized: "Starting the tool in \(application.name)’s Windows environment", table: "Errors")
            )
        }
    }

    func dlssUnlockerExecutable(
        for application: WindowsApplication,
        in environment: ManagedBorealEnvironment
    ) -> URL? {
        if application.storeProvider == .steam,
           application.storeExternalID == GameLaunchCompatibility.gtaSanAndreasDefinitiveEditionSteamAppID,
           let gameRoot = SteamWindowsService.installedGameDirectory(
               appID: GameLaunchCompatibility.gtaSanAndreasDefinitiveEditionSteamAppID,
               in: environment
           ) {
            return GameLaunchCompatibility.gtaSanAndreasExecutable(in: gameRoot)
                ?? SteamWindowsService.primaryExecutable(in: gameRoot, applicationName: application.name)
        }
        let executable = URL(fileURLWithPath: application.executablePath).standardizedFileURL
        if let gameExecutable = GameLaunchCompatibility.gtaSanAndreasExecutable(
            in: executable.deletingLastPathComponent()
        ) {
            return gameExecutable
        }
        return FileManager.default.isReadableFile(atPath: executable.path) ? executable : nil
    }

    func installDLSSUnlockerAsync(_ requestedArchive: URL, for applicationID: UUID) async {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        let application = applications[index]
        guard GameLaunchCompatibility.supportsDLSSUnlocker(for: application),
              application.status != .running,
              !application.status.isBusy,
              runtimeOperationDetail == nil else { return }

        let archive = requestedArchive.standardizedFileURL
        let hasSecurityScope = archive.startAccessingSecurityScopedResource()
        defer { if hasSecurityScope { archive.stopAccessingSecurityScopedResource() } }
        do {
            guard let environmentRecord = environment(id: application.environmentID),
                  let managed = managedEnvironment(from: environmentRecord),
                  let runtime = try await runtime(for: environmentRecord),
                  let gameExecutable = dlssUnlockerExecutable(for: application, in: managed) else {
                throw GameLaunchCompatibilityError.dlssUnlockerTargetUnavailable(
                    URL(fileURLWithPath: application.executablePath)
                )
            }
            let environmentManager = services.environmentManager
            try await GameLaunchCompatibility.installDLSSUnlocker(
                from: archive,
                nextTo: gameExecutable,
                importRegistry: { registryFile in
                    try await environmentManager.importRegistry(
                        registryFile,
                        in: managed,
                        runtime: runtime
                    )
                }
            )
            if let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) {
                applications[currentIndex].lastResult = "GTA SA DLSS Unlocker installed"
                applications[currentIndex].lastErrorDetail = "FSR 2.1 replacement is enabled for the next DX12 launch."
                save()
            }
            SoundService.shared.play(.confirmation)
        } catch {
            present(
                error,
                title: String(localized: "GTA SA DLSS Unlocker couldn’t be installed", table: "Errors"),
                stage: String(localized: "Validating the archive, backing up game DLLs, and importing the Wine signature override", table: "Errors")
            )
        }
    }

    func uninstallDLSSUnlockerAsync(for applicationID: UUID) async {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        let application = applications[index]
        guard GameLaunchCompatibility.supportsDLSSUnlocker(for: application),
              application.status != .running,
              !application.status.isBusy,
              runtimeOperationDetail == nil else { return }

        do {
            guard let environmentRecord = environment(id: application.environmentID),
                  let managed = managedEnvironment(from: environmentRecord),
                  let runtime = try await runtime(for: environmentRecord),
                  let gameExecutable = dlssUnlockerExecutable(for: application, in: managed) else {
                throw GameLaunchCompatibilityError.dlssUnlockerTargetUnavailable(
                    URL(fileURLWithPath: application.executablePath)
                )
            }
            let environmentManager = services.environmentManager
            try await GameLaunchCompatibility.uninstallDLSSUnlocker(
                nextTo: gameExecutable,
                importRegistry: { registryFile in
                    try await environmentManager.importRegistry(
                        registryFile,
                        in: managed,
                        runtime: runtime
                    )
                }
            )
            if let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) {
                applications[currentIndex].lastResult = "GTA SA DLSS Unlocker removed"
                applications[currentIndex].lastErrorDetail = nil
                save()
            }
            SoundService.shared.play(.confirmation)
        } catch {
            present(
                error,
                title: String(localized: "GTA SA DLSS Unlocker couldn’t be removed", table: "Errors"),
                stage: String(localized: "Restoring the original GTA San Andreas DLLs and disabling the Wine signature override", table: "Errors")
            )
        }
    }

    func runWindowsInstallerAsync(
        _ requestedInstaller: URL,
        for applicationID: UUID,
        gogTarget: GOGAdditionalContentInstallTarget? = nil
    ) async {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }) else { return }
        let application = applications[index]
        guard !application.isInstallerOnly,
              !application.isSteamRuntimeHost,
              application.status != .running,
              !application.status.isBusy else { return }

        let installer = requestedInstaller.standardizedFileURL
        let supportedExtensions = ["exe", "msi"]
        guard supportedExtensions.contains(installer.pathExtension.lowercased()),
              (try? installer.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            presentedIssue = BorealIssue(
                title: String(localized: "This Windows installer can’t be opened", table: "Errors"),
                stage: String(localized: "Validating the selected patch or DLC installer.", table: "Errors"),
                recovery: String(localized: "Choose a Windows installer in .exe or .msi format.", table: "Errors"),
                technicalDetails: installer.path
            )
            return
        }

        do {
            guard let environmentRecord = environment(id: application.environmentID),
                  var managed = managedEnvironment(from: environmentRecord),
                  let runtime = try await runtime(for: environmentRecord) else {
                throw InstallerServiceError.noRuntimeAvailable
            }
            if let gogTarget,
               (application.storeProvider != .gog
                || application.storeExternalID != gogTarget.appID
                || !isDirectory(gogTarget.installationRoot)) {
                presentedIssue = BorealIssue(
                    title: String(localized: "\(gogTarget.gameName) installation couldn’t be found", table: "Errors"),
                    stage: String(localized: "Preparing the GOG patch or DLC installer.", table: "Errors"),
                    recovery: String(localized: "Verify or repair the GOG game installation, then try again.", table: "Errors"),
                    technicalDetails: "GOG app ID: \(gogTarget.appID)\nExpected path: \(gogTarget.installationRoot.path)"
                )
                return
            }
            let launchProfile = GameGraphicsProfiles.effectiveCompatibilityProfile(
                application.resolvedCompatibilityProfile,
                for: application
            )
            let existingComponentReferences = managed.configuration.graphicsComponentReferences
            managed.configuration = EnvironmentConfiguration(
                name: environmentRecord.name,
                profile: launchProfile
            )
            managed.configuration.graphicsComponentReferences = existingComponentReferences
            managed = try await services.environmentManager.configure(managed, runtime: runtime)
            if let gogTarget {
                try await registerGOGGameLocation(
                    gogTarget,
                    in: managed,
                    runtime: runtime
                )
            }
            let session = try await services.processRunner.run(
                plan: WindowsLaunchPlan(
                    executable: installer,
                    arguments: [],
                    environment: [:],
                    workingDirectory: gogTarget?.installationRoot ?? installer.deletingLastPathComponent()
                ),
                environment: managed,
                runtime: runtime
            )
            if let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) {
                applications[currentIndex].lastResult = "Running \(installer.lastPathComponent)"
                applications[currentIndex].lastErrorDetail = nil
                save()
            }
            Task { [weak self] in
                guard let self else { return }
                do {
                    let result = try await services.processRunner.waitForExit(session)
                    guard let currentIndex = applications.firstIndex(where: { $0.id == applicationID }) else { return }
                    applications[currentIndex].lastResult = result.exitCode == 0
                        ? "\(installer.lastPathComponent) completed"
                        : "\(installer.lastPathComponent) exited with code \(result.exitCode)"
                    save()
                } catch {
                    // The external installer does not own the game lifecycle.
                }
            }
        } catch {
            present(
                error,
                title: String(localized: "\(installer.lastPathComponent) couldn’t open", table: "Errors"),
                stage: gogTarget == nil
                    ? String(localized: "Starting the installer in \(application.name)’s Windows environment", table: "Errors")
                    : String(localized: "Registering the GOG game location and starting the patch or DLC installer", table: "Errors")
            )
        }
    }

    private func registerGOGGameLocation(
        _ target: GOGAdditionalContentInstallTarget,
        in environment: ManagedBorealEnvironment,
        runtime: InstalledRuntime
    ) async throws {
        guard !target.appID.isEmpty, target.appID.allSatisfy(\.isNumber) else {
            throw CocoaError(.fileReadInvalidFileName)
        }

        let windowsPath = WineLaunchArguments.windowsPath(
            for: target.installationRoot,
            prefixURL: environment.prefixURL
        )
        guard !windowsPath.contains("\n"),
              !windowsPath.contains("\r"),
              !windowsPath.contains("\0"),
              !target.gameName.contains("\n"),
              !target.gameName.contains("\r"),
              !target.gameName.contains("\0") else {
            throw CocoaError(.fileReadInvalidFileName)
        }

        func registryString(_ value: String) -> String {
            value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
        }

        let appID = target.appID
        let registryKeys = [
            "HKEY_LOCAL_MACHINE\\Software\\GOG.com\\Games\\\(appID)",
            "HKEY_LOCAL_MACHINE\\Software\\Wow6432Node\\GOG.com\\Games\\\(appID)",
        ]
        let values = "\"PATH\"=\"\(registryString(windowsPath))\"\r\n\"GAMENAME\"=\"\(registryString(target.gameName))\""
        let registryText = "Windows Registry Editor Version 5.00\r\n\r\n"
            + registryKeys.map { "[\($0)]\r\n\(values)" }.joined(separator: "\r\n\r\n")
            + "\r\n"
        guard let encodedRegistry = registryText.data(using: .utf16LittleEndian) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        var registryData = Data([0xFF, 0xFE])
        registryData.append(encodedRegistry)

        let registryFile = FileManager.default.temporaryDirectory
            .appending(path: "boreal-gog-install-location-\(UUID().uuidString).reg")
        defer { try? FileManager.default.removeItem(at: registryFile) }
        try registryData.write(to: registryFile, options: .atomic)
        try await services.environmentManager.importRegistry(
            registryFile,
            in: environment,
            runtime: runtime
        )
    }

    func isDirectory(_ url: URL) -> Bool {
        var isDirectory = ObjCBool(false)
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }
}
