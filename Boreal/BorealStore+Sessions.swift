import Foundation
import os

extension BorealStore {
    func managedEnvironment(from record: WindowsEnvironment) -> ManagedBorealEnvironment? {
        guard let runtimeID = record.runtimeID, let root = record.rootPath, let prefix = record.prefixPath, let logs = record.logsPath else { return nil }
        let rootURL = URL(fileURLWithPath: root).standardizedFileURL
        let prefixURL = URL(fileURLWithPath: prefix).standardizedFileURL
        let logsURL = URL(fileURLWithPath: logs).standardizedFileURL
        let descriptor = rootURL.appending(path: "environment.json")
        if let data = try? Data(contentsOf: descriptor),
           let stored = try? JSONDecoder().decode(ManagedBorealEnvironment.self, from: data),
           stored.id == record.id,
           stored.runtimeID == runtimeID,
           stored.rootURL.standardizedFileURL == rootURL,
           stored.prefixURL.standardizedFileURL == prefixURL,
           stored.logsURL.standardizedFileURL == logsURL {
            return stored
        }

        // Legacy records did not persist the managed descriptor separately.
        // Reconstruct only the fields that the old UI record could represent.
        return ManagedBorealEnvironment(
            id: record.id,
            configuration: EnvironmentConfiguration(
                name: record.name,
                windowsVersion: "win11",
                architecture: record.architecture == "64-bit" ? "win64" : "win32"
            ),
            runtimeID: runtimeID,
            rootURL: rootURL,
            prefixURL: prefixURL,
            logsURL: logsURL,
            state: .ready
        )
    }

    func monitorLauncher(session: WindowsProcessSession, appID: UUID) {
        Task { [weak self] in
            guard let self else { return }
            let result = try? await services.processRunner.waitForExit(session)
            guard let index = applications.firstIndex(where: { $0.id == appID }),
                  performanceLogURLs[appID] == session.stderrLog || activeSessions[appID]?.id == session.id else { return }

            // A store launcher can finish after handing the game process to
            // Wine. The launcher is not the user-visible session in that
            // case: keep the session, process discovery, and performance
            // tracking alive until the expected game process/environment ends.
            let launchedProcessName = lastLaunchPlans[appID]?.executable.lastPathComponent.lowercased()
            let expectedProcessName = session.processExecutableName?.lowercased()
            let hasLauncherHandoff = expectedProcessName != nil
                && launchedProcessName != expectedProcessName
            if hasLauncherHandoff {
                applications[index].lastExitCode = result?.exitCode
                applications[index].lastResult = result?.exitCode == 0
                    ? "Launcher closed; waiting for \(session.processExecutableName ?? "the game")"
                    : "Launcher exited with code \(result?.exitCode ?? -1); waiting for \(session.processExecutableName ?? "the game")"
                applications[index].lastErrorDetail = nil
                save()
                return
            }

            let wasRequested = requestedStops.contains(appID)
            let fallbackWasAlreadyPrepared = automaticRendererFallbackLogURLs.remove(session.stderrLog) != nil
            let shouldRetryWithGraphicsFallback = !wasRequested
                && !fallbackWasAlreadyPrepared
                && prepareAutomaticRendererFallback(appID: appID, logURL: session.stderrLog)
            if shouldRetryWithGraphicsFallback {
                applications[index].lastResult = String(localized: "Renderer initialization failed; preparing the next compatible backend", table: "Errors")
                applications[index].lastExitCode = result?.exitCode
            } else if !wasRequested, !fallbackWasAlreadyPrepared,
                      let backend = applications[index].lastGraphicsResolution?.selected.stack.backend,
                      (graphicsAttempts[appID] ?? []).contains(backend) {
                // Recovery classified this session and exhausted the ranking.
                // Keep that actionable diagnosis even when the launcher exits 0.
                unexpectedLauncherFailures.insert(appID)
                applications[index].lastExitCode = result?.exitCode
                applications[index].lastFailureStage = "Graphics initialization"
            } else if let result, result.exitCode != 0, !wasRequested, !fallbackWasAlreadyPrepared {
                SoundService.shared.play(.error)
                unexpectedLauncherFailures.insert(appID)
                applications[index].lastResult = String(localized: "Exited unexpectedly", table: "Errors")
                applications[index].lastExitCode = result.exitCode
                applications[index].lastFailureStage = applications[index].isInstallerOnly ? "Running installer" : "Running application"
                applications[index].lastErrorDetail = String(localized: "The application process exited with code \(String(result.exitCode)).", table: "Errors")
                if !applications[index].isInstallerOnly,
                   let diagnosis = await diagnoseLaunchFailure(for: appID),
                   ![.runtimeFailure, .unknown].contains(diagnosis.category),
                   // The library can change while the log is being read.
                   let currentIndex = applications.firstIndex(where: { $0.id == appID }) {
                    applications[currentIndex].lastErrorDetail = diagnosis.summary
                }
            } else {
                applications[index].lastResult = applications[index].isInstallerOnly
                    ? (wasRequested ? "Installer stopped" : "Installer exited normally")
                    : (wasRequested ? "Launcher stopped" : "Launcher exited normally")
                applications[index].lastExitCode = result?.exitCode
            }
            executionStates[appID] = .terminated(exitCode: result?.exitCode)
            activeSessions[appID] = nil
            stopPerformanceProcessTracking(for: appID)
            save()
            if !wasRequested,
               let application = application(id: appID),
               !application.usesSharedSteamGameSession,
               !application.isInstallerOnly {
                schedulePrimaryProcessExit(appID: appID)
            }
        }
    }

    private func schedulePrimaryProcessExit(appID: UUID) {
        guard let expectedSessionID = activePlaySessions[appID]?.sessionID else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, activePlaySessions[appID]?.sessionID == expectedSessionID else { return }
            endPlaySession(appID: appID)
        }
    }

    func monitorEnvironmentSession(environment: ManagedBorealEnvironment, runtime: InstalledRuntime, appID: UUID) {
        let monitorID = UUID()
        environmentMonitorIDs[appID] = monitorID
        let application = application(id: appID)
        let session = activeSessions[appID] ?? recoveredSessionForSharedSteam(
            application: application,
            environment: environment
        )
        Task { [weak self] in
            guard let self else { return }
            if let session, session.sessionScope == .processGroup {
                do {
                    try await services.gameSessionCoordinator.waitForEnd(
                        session: session,
                        environment: environment,
                        runtime: runtime
                    )
                    _ = await services.processRunner.confirmPrefixIdle(environment: environment, runtime: runtime)
                    guard environmentMonitorIDs[appID] == monitorID else { return }
                    // Steam's client and wineserver intentionally survive the
                    // game. Only the process-group session has ended here.
                    markEnvironmentEnded(appID: appID, environmentSessionEnded: false)
                } catch is CancellationError {
                    return
                } catch {
                    guard environmentMonitorIDs[appID] == monitorID else { return }
                    markEnvironmentUnknown(appID: appID, detail: error.localizedDescription)
                }
                return
            }
            for _ in 0..<40 {
                guard environmentMonitorIDs[appID] == monitorID else { return }
                switch await services.processRunner.environmentSessionState(environment: environment, runtime: runtime) {
                case .active:
                    environmentSessionStates[environment.id] = .active
                    do {
                        try await services.gameSessionCoordinator.waitForEnd(
                            session: session ?? WindowsProcessSession(
                                id: UUID(),
                                environmentID: environment.id,
                                launcherPID: 0,
                                startedAt: .now,
                                stdoutLog: environment.logsURL.appending(path: "session-monitor.stdout.log"),
                                stderrLog: environment.logsURL.appending(path: "session-monitor.stderr.log")
                            ),
                            environment: environment,
                            runtime: runtime
                        )
                        guard environmentMonitorIDs[appID] == monitorID else { return }
                        markEnvironmentEnded(appID: appID)
                    } catch {
                        guard environmentMonitorIDs[appID] == monitorID else { return }
                        markEnvironmentUnknown(appID: appID, detail: error.localizedDescription)
                    }
                    return
                case .unknown:
                    markEnvironmentUnknown(appID: appID, detail: String(localized: "Boreal couldn’t determine whether the Windows environment is active.", table: "Errors"))
                    return
                case .inactive:
                    if await launcherIsRunning(appID: appID) {
                        try? await Task.sleep(for: .milliseconds(250))
                        continue
                    }
                    switch await services.processRunner.confirmPrefixIdle(environment: environment, runtime: runtime) {
                    case .inactive:
                        markEnvironmentEnded(appID: appID)
                    case .active:
                        continue
                    case .unknown:
                        markEnvironmentUnknown(appID: appID, detail: String(localized: "Boreal couldn’t confirm that the Windows environment is idle.", table: "Errors"))
                    }
                    return
                }
            }
            markEnvironmentUnknown(appID: appID, detail: String(localized: "The Windows environment did not reach a stable session state.", table: "Errors"))
        }
    }

    private func launcherIsRunning(appID: UUID) async -> Bool {
        guard let session = activeSessions[appID],
              let state = try? await services.processRunner.state(of: session) else { return false }
        if case .running = state { return true }
        return false
    }

    func recoveredSessionForSharedSteam(
        application: WindowsApplication?,
        environment: ManagedBorealEnvironment
    ) -> WindowsProcessSession? {
        guard let application, application.usesSharedSteamGameSession else { return nil }
        let gameExecutable = SteamWindowsService.installedGameDirectory(
            appID: application.storeExternalID ?? "",
            in: environment
        ).flatMap {
            SteamWindowsService.primaryExecutable(in: $0, applicationName: application.name)
        }
        return WindowsProcessSession(
            id: UUID(),
            environmentID: environment.id,
            launcherPID: 0,
            startedAt: .now,
            stdoutLog: environment.logsURL.appending(path: "recovered-steam.stdout.log"),
            stderrLog: environment.logsURL.appending(path: "recovered-steam.stderr.log"),
            sessionScope: .processGroup,
            processExecutableName: gameExecutable?.lastPathComponent,
            processExecutablePath: gameExecutable?.path
        )
    }

    private func recoveredSessionForApplication(
        application: WindowsApplication,
        environment: ManagedBorealEnvironment
    ) -> WindowsProcessSession {
        let plan = lastLaunchPlans[application.id]
        return WindowsProcessSession(
            id: UUID(),
            environmentID: environment.id,
            launcherPID: 0,
            startedAt: application.lastOpened ?? .now,
            stdoutLog: environment.logsURL.appending(path: "recovered-\(application.id.uuidString).stdout.log"),
            stderrLog: performanceLogURL(for: application.id) ?? environment.logsURL.appending(path: "recovered-\(application.id.uuidString).stderr.log"),
            sessionScope: .exclusiveEnvironment,
            processExecutableName: plan?.processExecutableName ?? URL(fileURLWithPath: application.executablePath).lastPathComponent,
            processExecutablePath: plan?.processExecutablePath ?? application.executablePath
        )
    }

    func recoverPersistedSessions(appIDs: [UUID]) async {
        for appID in appIDs {
            guard let app = application(id: appID),
                  let environmentRecord = environment(id: app.environmentID),
                  let managed = managedEnvironment(from: environmentRecord),
                  let installedRuntime = try? await runtime(for: environmentRecord) else {
                markEnvironmentUnknown(appID: appID, detail: String(localized: "Boreal couldn’t reconstruct the environment runtime after restart.", table: "Errors"))
                continue
            }
            activeEnvironments[appID] = managed
            activeRuntimes[appID] = installedRuntime
            advancedConfigurations[appID] = await services.advancedConfigurationStore.configuration(for: appID)
            if app.usesSharedSteamGameSession {
                let recoveredSession = recoveredSessionForSharedSteam(
                    application: app,
                    environment: managed
                )
                if let recoveredSession {
                    do {
                        try await services.processRunner.adoptRuntimeLease(
                            for: recoveredSession,
                            environment: managed
                        )
                    } catch {
                        markEnvironmentUnknown(appID: appID, detail: error.localizedDescription)
                        continue
                    }
                    activeSessions[appID] = recoveredSession
                    performanceLogURLs[appID] = recoveredSession.stderrLog
                    startPerformanceProcessTracking(session: recoveredSession, environment: managed, runtime: installedRuntime, appID: appID)
                    startFrameGeneration(appID: appID, profile: compatibilityProfile(for: app))
                }
                if let index = applications.firstIndex(where: { $0.id == appID }) { applications[index].status = .running }
                executionStates[appID] = .running
                beginPlaySession(appID: appID)
                if !app.isInstallerOnly {
                    ControllerManager.shared.activate(
                        for: appID,
                        profileName: app.name,
                        keyboardMappingEnabled: !compatibilityProfile(for: app).disableSteamInputEquivalent
                            && (advancedConfigurations[appID]?.controllerProfile.desktopNavigationEnabled ?? true),
                        controllerProfile: advancedConfigurations[appID]?.controllerProfile ?? .default
                    )
                }
                save()
                monitorEnvironmentSession(environment: managed, runtime: installedRuntime, appID: appID)
                continue
            }
            let recoveredSession = activeSessions[appID]
                ?? recoveredSessionForApplication(application: app, environment: managed)
            do {
                try await services.processRunner.adoptRuntimeLease(
                    for: recoveredSession,
                    environment: managed
                )
            } catch {
                markEnvironmentUnknown(appID: appID, detail: error.localizedDescription)
                continue
            }
            activeSessions[appID] = recoveredSession
            switch await services.processRunner.confirmPrefixIdle(environment: managed, runtime: installedRuntime) {
            case .active:
                performanceLogURLs[appID] = recoveredSession.stderrLog
                startPerformanceProcessTracking(session: recoveredSession, environment: managed, runtime: installedRuntime, appID: appID)
                startFrameGeneration(appID: appID, profile: compatibilityProfile(for: app))
                environmentSessionStates[managed.id] = .active
                if let index = applications.firstIndex(where: { $0.id == appID }) { applications[index].status = .running }
                executionStates[appID] = .running
                beginPlaySession(appID: appID)
                if !app.isInstallerOnly {
                    ControllerManager.shared.activate(
                        for: appID,
                        profileName: app.name,
                        keyboardMappingEnabled: !compatibilityProfile(for: app).disableSteamInputEquivalent
                            && (advancedConfigurations[appID]?.controllerProfile.desktopNavigationEnabled ?? true),
                        controllerProfile: advancedConfigurations[appID]?.controllerProfile ?? .default
                    )
                }
                save()
                monitorEnvironmentSession(environment: managed, runtime: installedRuntime, appID: appID)
            case .inactive:
                markEnvironmentEnded(appID: appID)
            case .unknown:
                markEnvironmentUnknown(appID: appID, detail: String(localized: "Boreal couldn’t recover the Windows environment session after restart.", table: "Errors"))
            }
        }
    }

    func runtime(for record: WindowsEnvironment) async throws -> InstalledRuntime? {
        guard let runtimeID = record.runtimeID else { return nil }
        return try await services.runtimeManager.installedRuntimes().first { $0.id == runtimeID }
    }

    func markEnvironmentEnded(appID: UUID, environmentSessionEnded: Bool = true) {
        displaySleepGuard.release(for: appID)
        guard let index = applications.firstIndex(where: { $0.id == appID }) else { return }
        FrameGenerationCoordinator.shared.requestStop(applicationID: appID)
        let shouldUploadCloudSaves = applications[index].storeProvider == .gog && !applications[index].isInstallerOnly
        let expectedProcessName = activeSessions[appID]?.processExecutableName
        let gameProcessWasObserved = observedGameProcesses.remove(appID) != nil
        stopPerformanceProcessTracking(for: appID)
        endPlaySession(appID: appID)
        let environmentID = applications[index].environmentID
        let wasRequested = requestedStops.remove(appID) != nil
        let shouldRetryWithGraphicsFallback = !wasRequested && (
            automaticRendererFallbacksPending.remove(appID) != nil
            || prepareAutomaticRendererFallback(appID: appID, logURL: nil)
        )
        if shouldRetryWithGraphicsFallback {
            automaticRendererFallbacksPending.remove(appID)
            unexpectedLauncherFailures.remove(appID)
            applications[index].status = .ready
            applications[index].lastResult = "Retrying with the next compatible graphics backend"
            applications[index].lastErrorDetail = nil
        } else if unexpectedLauncherFailures.remove(appID) != nil && !wasRequested {
            applications[index].status = .needsAttention
        } else if let expectedProcessName, !gameProcessWasObserved, !wasRequested {
            applications[index].status = .needsAttention
            applications[index].lastResult = String(localized: "\(expectedProcessName) did not start", table: "Errors")
            applications[index].lastErrorDetail = String(localized: "The store launcher ended, but Boreal did not observe the expected game process in the Windows environment.", table: "Errors")
        } else {
            applications[index].status = .ready
            if wasRequested { applications[index].lastResult = "Stopped" }
        }
        executionStates[appID] = .terminated(exitCode: applications[index].lastExitCode)
        if environmentSessionEnded {
            environmentSessionStates[environmentID] = .inactive
        }
        activeSessions[appID] = nil
        performanceLogURLs[appID] = nil
        activeEnvironments[appID] = nil
        activeRuntimes[appID] = nil
        ControllerManager.shared.deactivate(for: appID)
        environmentMonitorIDs[appID] = nil
        save()
        if !shouldRetryWithGraphicsFallback { graphicsAttempts[appID] = nil }
        if shouldUploadCloudSaves { scheduleCloudSaveUpload(appID: appID) }
        if shouldRetryWithGraphicsFallback {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self,
                      self.applications.first(where: { $0.id == appID })?.status == .ready else { return }
                await self.toggleRunningAsync(appID)
            }
        }
    }

    func startFrameGeneration(
        appID: UUID,
        profile: WineCompatibilityProfile
    ) {
        guard let application = application(id: appID) else {
            frameGenerationLogger.error("Frame Generation start skipped: application not found; appID=\(appID.uuidString, privacy: .public)")
            return
        }
        guard !application.isInstallerOnly else {
            frameGenerationLogger.info("Frame Generation start skipped for installer-only application; appID=\(appID.uuidString, privacy: .public)")
            return
        }

        let configuration = profile.temporalUpscaling.optiScaler
        frameGenerationLogger.info(
            "In-process Frame Generation launch requested; appID=\(appID.uuidString, privacy: .public), enabled=\(configuration.frameGenerationEnabled, privacy: .public), input=\(configuration.frameGeneration.input.rawValue, privacy: .public), output=\(configuration.frameGeneration.output.rawValue, privacy: .public)"
        )

        guard configuration.frameGenerationEnabled,
              let launchPlan = lastLaunchPlans[appID],
              launchPlan.temporalUpscalingPlan?.effective == .optiScaler else {
            frameGenerationLogger.info("In-process Frame Generation is disabled or no launch plan is available; appID=\(appID.uuidString, privacy: .public)")
            FrameGenerationCoordinator.shared.requestStop(applicationID: appID)
            return
        }

        let executable = launchPlan.processExecutablePath.map { URL(fileURLWithPath: $0) } ?? launchPlan.executable
        let gameRoot = executable.deletingLastPathComponent().standardizedFileURL
        guard !OptiScalerRecoveryManager.shouldDisable(gameRoot: gameRoot) else {
            frameGenerationLogger.error("OptiFG remains disabled by crash-loop protection; appID=\(appID.uuidString, privacy: .public)")
            FrameGenerationCoordinator.shared.requestStop(applicationID: appID)
            return
        }
        FrameGenerationCoordinator.shared.start(
            applicationID: appID,
            gamePID: activeSessions[appID]?.launcherPID,
            gameRoot: gameRoot,
            executable: executable,
            configuration: configuration
        )
    }

    private func scheduleCloudSaveUpload(appID: UUID) {
        guard let application = application(id: appID),
              let provider = application.storeProvider,
              provider == .gog,
              let externalID = application.storeExternalID,
              let game = storeGames.first(where: { $0.provider == provider && $0.externalID == externalID }) else { return }
        let pendingTask = cloudSaveTasks[game.storeReference]
        Task { [weak self] in
            guard let self else { return }
            if let pendingTask { await pendingTask.value }
            let configuration = await services.advancedConfigurationStore.configuration(for: appID)
            guard configuration.automaticCloudSaveSync else { return }
            syncCloudSaves(for: game, direction: .automatic)
        }
    }

    private func prepareAutomaticRendererFallback(appID: UUID, logURL: URL?) -> Bool {
        guard let index = applications.firstIndex(where: { $0.id == appID }),
              !applications[index].isInstallerOnly,
              let report = applications[index].lastGraphicsResolution,
              report.automaticFallbackAllowed,
              (applications[index].compatibilityProfile?.graphicsBackend ?? .automatic) == .automatic,
              GameGraphicsProfiles.profile(for: applications[index])?.enforcedBackend == nil,
              let resolvedLogURL = logURL ?? performanceLogURLs[appID],
              !automaticRendererFallbackLogURLs.contains(resolvedLogURL),
              let logData = try? Data(contentsOf: resolvedLogURL) else { return false }
        let stderr = String(decoding: logData, as: UTF8.self)
        let failedBackend = lastLaunchPlans[appID]?.graphicsStack?.backend ?? report.selected.stack.backend
        guard !(graphicsAttempts[appID] ?? []).contains(failedBackend),
              RendererLaunchFailureDetector.isInitializationFailure(
                stderr: stderr, resolvedBackend: failedBackend
              ) else { return false }
        automaticRendererFallbackLogURLs.insert(resolvedLogURL)
        graphicsAttempts[appID, default: []].insert(failedBackend)
        if let key = report.key(for: failedBackend) {
            recordGraphicsResult(appID: appID, key: key, outcome: .failedInitialization, logURL: resolvedLogURL)
        }
        guard let next = report.fallbackPlan.first(where: {
            !(graphicsAttempts[appID] ?? []).contains($0.stack.backend)
        }) else {
            unexpectedLauncherFailures.insert(appID)
            applications[index].lastResult = String(localized: "No compatible graphics fallback remains", table: "Errors")
            applications[index].lastErrorDetail = String(localized: "Every available graphics backend in the resolver's fallback plan failed initialization.", table: "Errors")
            save()
            return false
        }
        automaticRendererFallbacksPending.insert(appID)
        var events = applications[index].compatibilityFallbackEvents ?? []
        events.append(CompatibilityFallbackEvent(
            failedBackend: failedBackend, fallbackBackend: next.stack.backend,
            reason: .graphicsDeviceInitialization, logReference: resolvedLogURL,
            environmentID: applications[index].environmentID, resolverRevision: 2
        ))
        applications[index].compatibilityFallbackEvents = Array(events.suffix(100))
        applications[index].lastResult = String(localized: "Renderer initialization failed; retrying with \(next.stack.backend.displayName)", table: "Errors")
        save()
        return true
    }

    func recordGraphicsResult(
        appID: UUID, key: GraphicsCompatibilityKey,
        outcome: GraphicsCompatibilityResult.Outcome, logURL: URL?
    ) {
        guard let index = applications.firstIndex(where: { $0.id == appID }) else { return }
        var results = applications[index].graphicsCompatibilityResults ?? []
        results.removeAll { $0.key == key }
        results.append(GraphicsCompatibilityResult(key: key, outcome: outcome, date: .now, logReference: logURL))
        applications[index].graphicsCompatibilityResults = Array(results.suffix(100))
    }

    func clearLearnedGraphicsResults(for applicationID: UUID) {
        guard let index = applications.firstIndex(where: { $0.id == applicationID }),
              !applications[index].status.isBusy, applications[index].status != .running else { return }
        applications[index].graphicsCompatibilityResults = nil
        graphicsAttempts[applicationID] = nil
        save()
    }

    func configuredGraphicsRuntimeID(for application: WindowsApplication) -> String? {
        environment(id: application.environmentID)?.runtimeID
    }

    func configuredGraphicsComponentReferences(for application: WindowsApplication) -> [GraphicsComponentReference] {
        guard let record = environment(id: application.environmentID),
              let managed = managedEnvironment(from: record) else { return [] }
        return managed.configuration.graphicsComponentReferences
    }

    func beginPlaySession(appID: UUID, at date: Date = .now) {
        if application(id: appID)?.isInstallerOnly == false { displaySleepGuard.hold(for: appID) }
        guard activePlaySessions[appID] == nil,
              let application = application(id: appID),
              let session = services.activityService.begin(
                  application: application,
                  games: &storeGames,
                  at: date
              ) else { return }
        save()
        activePlaySessions[appID] = ActivePlaySession(
            sessionID: session.id,
            checkpointInstant: ContinuousClock().now
        )
        startPlaySessionCheckpointing(appID: appID, sessionID: session.id)
    }

    func endPlaySession(appID: UUID, at date: Date = .now) {
        playSessionCheckpointTasks[appID]?.cancel()
        playSessionCheckpointTasks[appID] = nil
        checkpointPlaySession(appID: appID, at: date)
        let active = activePlaySessions.removeValue(forKey: appID)
        guard let application = application(id: appID) else { return }
        services.activityService.finish(
            sessionID: active?.sessionID,
            application: application,
            games: &storeGames,
            at: date
        )
        save()
    }

    private func startPlaySessionCheckpointing(appID: UUID, sessionID: UUID) {
        playSessionCheckpointTasks[appID]?.cancel()
        playSessionCheckpointTasks[appID] = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self,
                      activePlaySessions[appID]?.sessionID == sessionID else { return }
                checkpointPlaySession(appID: appID)
            }
        }
    }

    private func checkpointPlaySession(appID: UUID, at date: Date = .now) {
        guard var active = activePlaySessions[appID],
              let application = application(id: appID) else { return }
        let now = ContinuousClock().now
        let elapsed = active.checkpointInstant.duration(to: now)
        let components = elapsed.components
        let elapsedSeconds = Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000
        services.activityService.checkpoint(
            sessionID: active.sessionID,
            application: application,
            games: &storeGames,
            elapsed: elapsedSeconds,
            at: date
        )
        active.checkpointInstant = now
        activePlaySessions[appID] = active
        save()
    }

    private func markEnvironmentUnknown(appID: UUID, detail: String) {
        displaySleepGuard.release(for: appID)
        guard let index = applications.firstIndex(where: { $0.id == appID }) else { return }
        stopPerformanceProcessTracking(for: appID)
        applications[index].status = .needsAttention
        applications[index].lastErrorDetail = detail
        environmentSessionStates[applications[index].environmentID] = .unknown
        environmentMonitorIDs[appID] = nil
        SoundService.shared.play(.warning)
        save()
    }
}
