import CoreGraphics
import Foundation

nonisolated enum WineLaunchArguments {
    static func make(
        for plan: WindowsLaunchPlan,
        environmentID: UUID,
        displayWidth: Int,
        displayHeight: Int,
        prefixURL: URL? = nil
    ) -> [String] {
        let executablePath = prefixURL.map { windowsPath(for: plan.executable, prefixURL: $0) } ?? plan.executable.path
        if plan.executable.pathExtension.lowercased() == "msi" {
            return ["msiexec", "/i", executablePath] + plan.arguments
        }
        guard plan.overlayCompatibleFullscreen else {
            return [executablePath] + plan.arguments
        }
        let width = max(displayWidth, 1)
        let height = max(displayHeight, 1)
        let desktopName = "Boreal-\(environmentID.uuidString.prefix(6))"
        return [
            "explorer",
            "/desktop=\(desktopName),\(width)x\(height)",
            executablePath,
        ] + plan.arguments
    }

    static func windowsPath(for executable: URL, prefixURL: URL) -> String {
        let executablePath = executable.standardizedFileURL.path
        let driveCPath = prefixURL.appending(path: "drive_c", directoryHint: .isDirectory).standardizedFileURL.path
        let separator = "\\"

        if executablePath == driveCPath {
            return "C:\\"
        }
        if executablePath.hasPrefix(driveCPath + "/") {
            let relativePath = String(executablePath.dropFirst(driveCPath.count + 1))
            return "C:\\" + relativePath.replacingOccurrences(of: "/", with: separator)
        }

        // Wine's default Z: drive maps to the macOS filesystem root. This is
        // required for imported games that remain outside the managed prefix.
        let absolutePath = executablePath.hasPrefix("/") ? String(executablePath.dropFirst()) : executablePath
        return "Z:\\" + absolutePath.replacingOccurrences(of: "/", with: separator)
    }
}

/// Resolves the actual GTA executable that owns CLEO. Store launchers may be
/// the process in `plan.executable`, while the game is exposed only as
/// `processExecutablePath` (or is nested below the install root). The DLL
/// overrides must be selected from the game executable, otherwise Wine can
/// silently fall back to builtin DLLs and skip the Ultimate ASI Loader.
nonisolated enum GTASACLEOLaunchSupport {
    struct Runtime: Sendable {
        let executable: URL
        let nativeDLLOverrides: [String]
    }

    private static let definitiveExecutableName = "SanAndreas.exe"
    private static let classicExecutableNames = [
        "gta_sa.exe",
        "gta-sa.exe",
        "gta_sa_enhanced.exe",
    ]
    private static let proxyNames: Set<String> = [
        "dinput8.dll",
        "dsound.dll",
        "version.dll",
        "winmm.dll",
        "vorbisfile.dll",
    ]

    static func runtime(for plan: WindowsLaunchPlan) -> Runtime? {
        let fileManager = FileManager.default
        let directCandidates = [
            plan.processExecutablePath.map { URL(fileURLWithPath: $0) },
            plan.executable,
        ].compactMap { $0 }

        for candidate in directCandidates {
            if let runtime = runtime(for: candidate, fileManager: fileManager) {
                return runtime
            }
        }

        var roots = directCandidates.map { $0.deletingLastPathComponent() }
        roots.append(plan.workingDirectory)
        var seen = Set<String>()
        for root in roots {
            let normalizedRoot = root.standardizedFileURL
            guard seen.insert(normalizedRoot.path).inserted else { continue }
            let candidates = [
                normalizedRoot.appending(path: definitiveExecutableName),
                normalizedRoot.appending(path: "Gameface/Binaries/Win64/\(definitiveExecutableName)"),
                normalizedRoot.deletingLastPathComponent()
                    .appending(path: "Gameface/Binaries/Win64/\(definitiveExecutableName)"),
            ] + classicExecutableNames.map { normalizedRoot.appending(path: $0) }
            for candidate in candidates {
                if let runtime = runtime(for: candidate, fileManager: fileManager) {
                    return runtime
                }
            }
        }
        return nil
    }

    static func isGameExecutable(_ executable: URL) -> Bool {
        let name = executable.lastPathComponent.lowercased()
        return name == definitiveExecutableName.lowercased()
            || classicExecutableNames.contains(where: { $0.lowercased() == name })
    }

    private static func runtime(for executable: URL, fileManager: FileManager) -> Runtime? {
        guard fileManager.isReadableFile(atPath: executable.path) else { return nil }
        let name = executable.lastPathComponent.lowercased()
        let directory = executable.deletingLastPathComponent()

        if name == definitiveExecutableName.lowercased() {
            guard ["version.dll", "cleo_redux64.asi"].allSatisfy({
                fileManager.isReadableFile(atPath: directory.appending(path: $0).path)
            }) else { return nil }
            return Runtime(executable: executable.standardizedFileURL, nativeDLLOverrides: ["version"])
        }

        let hasClassicCleo = fileManager.isReadableFile(atPath: directory.appending(path: "cleo.asi").path)
            || fileManager.isReadableFile(atPath: directory.appending(path: "cleo_redux.asi").path)
            || isDirectory(directory.appending(path: "CLEO", directoryHint: .isDirectory), fileManager: fileManager)
        guard classicExecutableNames.contains(where: { $0.lowercased() == name }), hasClassicCleo else {
            return nil
        }

        let nativeDLLs = (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ))?.filter { url in
            proxyNames.contains(url.lastPathComponent.lowercased())
                && fileManager.isReadableFile(atPath: url.path)
        }.map { $0.deletingPathExtension().lastPathComponent.lowercased() } ?? []
        guard !nativeDLLs.isEmpty else { return nil }
        return Runtime(
            executable: executable.standardizedFileURL,
            nativeDLLOverrides: Array(Set(nativeDLLs)).sorted()
        )
    }

    private static func isDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

nonisolated struct ProcessGroupPolling: Sendable {
    var interval: Duration = .seconds(1)
    /// How long to wait without any sighting of the game process.
    var evidenceTimeout: Duration = .seconds(120)
    var missesConfirmingExit = 3
}

actor WindowsProcessRunner: WindowsProcessRunning {
    private static let metalHUDEnvironmentKeys = WineProcessEnvironment.metalHUDEnvironmentKeys
    private let processExecutor: any ProcessExecuting
    private let probeObservationWindow: Duration
    private let processListing: @Sendable () async -> String?
    private let processGroupPolling: ProcessGroupPolling
    private var executorIDs: [UUID: UUID] = [:]
    private var directDrawRestorations: [UUID: DirectDrawShimRestoration] = [:]

    init(
        processExecutor: any ProcessExecuting,
        probeObservationWindow: Duration = .milliseconds(250),
        processGroupPolling: ProcessGroupPolling = ProcessGroupPolling(),
        processListing: @escaping @Sendable () async -> String? = WindowsProcessRunner.systemProcessListing
    ) {
        self.processExecutor = processExecutor
        self.probeObservationWindow = probeObservationWindow
        self.processGroupPolling = processGroupPolling
        self.processListing = processListing
    }

    /// Returns nil when the list could not be read. That is not evidence that
    /// a game has ended.
    nonisolated static let systemProcessListing: @Sendable () async -> String? = {
        guard let output = try? await ToolProcess.runDetached(
            URL(fileURLWithPath: "/bin/ps"),
            arguments: ["-axo", "pid=,command="],
            capturesStandardError: false
        ), output.exitCode == 0, !output.data.isEmpty else { return nil }
        return output.text
    }

    /// Returns the currently running process(es) belonging to the launched
    /// game. The overlay uses these IDs for process-scoped CPU and memory
    /// instead of presenting the Wine launcher as if it were the game.
    func gameProcessIDs(
        session: WindowsProcessSession,
        environment: ManagedBorealEnvironment,
        runtime: InstalledRuntime
    ) async -> [Int32] {
        await runningGameProcessIDs(session: session, environment: environment) ?? []
    }

    func run(executable: URL, arguments: [String], environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws -> WindowsProcessSession {
        let plan = WindowsLaunchPlan(
            executable: executable,
            arguments: arguments,
            environment: [:],
            workingDirectory: executable.deletingLastPathComponent(),
            processExecutableName: executable.lastPathComponent,
            processExecutablePath: executable.standardizedFileURL.path
        )
        return try await run(plan: plan, environment: environment, runtime: runtime)
    }

    func run(plan: WindowsLaunchPlan, environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws -> WindowsProcessSession {
        let sessionID = UUID()
        try await PrefixUsageCoordinator.shared.acquireRuntimeLease(
            for: environment.prefixURL,
            sessionID: sessionID
        )
        do {
            let session = try await launch(
                plan: plan,
                environment: environment,
                runtime: runtime,
                sessionID: sessionID
            )
            await PrefixUsageCoordinator.shared.markRuntimeLeaseStarted(
                for: environment.prefixURL,
                sessionID: sessionID
            )
            return session
        } catch {
            await PrefixUsageCoordinator.shared.releaseRuntimeLease(
                for: environment.prefixURL,
                sessionID: sessionID
            )
            throw error
        }
    }

    private func launch(
        plan: WindowsLaunchPlan,
        environment: ManagedBorealEnvironment,
        runtime: InstalledRuntime,
        sessionID: UUID
    ) async throws -> WindowsProcessSession {
        let traceSegment = plan.traceID?.description ?? sessionID.uuidString.lowercased()
        let stem = "launch-\(traceSegment)"
        let displayID = plan.overlayDisplayID.flatMap {
            let candidate = CGDirectDisplayID($0)
            let bounds = CGDisplayBounds(candidate)
            return CGDisplayIsOnline(candidate) != 0 && !bounds.isEmpty ? candidate : nil
        } ?? CGMainDisplayID()
        var launchPlan = CounterStrike16Compatibility.applying(to: plan, runtime: runtime)
        let cleoRuntime = GTASACLEOLaunchSupport.runtime(for: plan)
        if let cleoExecutable = cleoRuntime?.executable {
            // CLEO resolves its boot directory and relative configuration
            // files from the game's binary directory. Keep direct launches
            // anchored there even when an older profile stored another cwd.
            // The install also contains PlayGTASanAndreas.exe, but that file
            // is a Steam/Rockstar redirector. A standalone Wine prefix must
            // start the actual Unreal binary instead.
            launchPlan.executable = cleoExecutable
            launchPlan.workingDirectory = cleoExecutable.deletingLastPathComponent()
            launchPlan.processExecutableName = cleoExecutable.lastPathComponent
            launchPlan.processExecutablePath = cleoExecutable.path
        }
        if cleoRuntime != nil {
            // CLEO/ASI hooks need the game's native window and loader search
            // path. Boreal's explorer desktop and capture overlays can keep
            // the Unreal process alive while its native startup fails.
            launchPlan.overlayCompatibleFullscreen = false
        }
        if Heroes3DirectDrawCompatibility.usesWineBuiltinDirectDraw(for: plan.executable) {
            // The virtual explorer desktop keeps the legacy DirectDraw
            // frontbuffer alive but does not expose the resulting window on
            // this runtime. Let Heroes 3 create its own Wine window instead.
            launchPlan.overlayCompatibleFullscreen = false
        }
        if plan.executable.lastPathComponent.caseInsensitiveCompare("BoundByFlame.exe") == .orderedSame {
            // Bound by Flame remains alive inside the virtual explorer
            // desktop but does not expose its game window on this runtime.
            // Always use Wine's native window path, including for older
            // persisted profiles that still have overlay enabled.
            launchPlan.overlayCompatibleFullscreen = false
        }
        let wineArguments = WineLaunchArguments.make(
            for: launchPlan,
            environmentID: environment.id,
            displayWidth: Int(CGDisplayBounds(displayID).width),
            displayHeight: Int(CGDisplayBounds(displayID).height),
            prefixURL: environment.prefixURL
        )
        var processEnvironment = wineEnvironment(
            for: environment,
            runtime: runtime,
            loggingLevel: launchPlan.wineLoggingLevel
        )
        processEnvironment.merge(launchPlan.environment) { _, providerValue in providerValue }
        WineProcessEnvironment.applySynchronization(
            to: &processEnvironment, configuration: environment.configuration, features: runtime.features
        )
        WineProcessEnvironment.applyBundledRuntimeLibraries(to: &processEnvironment, runtime: runtime)
        Self.removeDeveloperToolsEnvironment(from: &processEnvironment)
        if environment.configuration.graphicsConfiguration.capabilities(runtime: runtime).metalHUD != true {
            // A provider launch plan must not be able to opt into an
            // unverified HUD path after the managed environment sanitized it.
            for key in Self.metalHUDEnvironmentKeys {
                processEnvironment.removeValue(forKey: key)
            }
        }
        let prefixArchitecture = environment.configuration.resolvedPrefixArchitecture(
            runtimeSupportsWoW64: runtime.features?.resolvedArchitectureCapabilities.usesNewWoW64 == true
        )
        var fullscreenFSRConfiguration = environment.configuration.graphicsConfiguration
        fullscreenFSRConfiguration.overlayCompatibleFullscreen = launchPlan.overlayCompatibleFullscreen
        // Wine Fullscreen FSR1 is spatial and remains a separate setting. Do
        // not activate it on the same launch when the resolved temporal path
        // owns upscaling for the game.
        if launchPlan.temporalUpscalingPlan?.isActive == true {
            fullscreenFSRConfiguration.fullscreenFSREnabled = false
        }
        processEnvironment.removeValue(forKey: "WINE_FULLSCREEN_FSR")
        processEnvironment.removeValue(forKey: "WINE_FULLSCREEN_FSR_MODE")
        processEnvironment.removeValue(forKey: "WINE_FULLSCREEN_FSR_STRENGTH")
        processEnvironment.removeValue(forKey: "WINE_FULLSCREEN_FSR_CUSTOM_MODE")
        processEnvironment.removeValue(forKey: "D3DM_ENABLE_METALFX")
        processEnvironment.merge(fullscreenFSRConfiguration.launchEnvironment(runtime: runtime, architecture: prefixArchitecture)) { _, configured in configured }
        // The launch plan is the source of truth here. A per-game profile may
        // select D3DMetal even when the shared environment's persisted
        // renderer is different; using the environment alone would silently
        // skip the bridge for that launch.
        let resolvedGraphicsBackend = launchPlan.temporalUpscalingPlan?.effective == .metalFXBridge
            ? GraphicsBackend.d3dMetal
            : environment.configuration.graphicsConfiguration.resolvedBackend(
                runtime: runtime,
                architecture: prefixArchitecture
            )
        if launchPlan.temporalUpscalingPlan?.effective == .metalFXBridge,
           resolvedGraphicsBackend == .d3dMetal {
            applyMetalFXBridge(to: &processEnvironment, runtime: runtime)
        }
        if environment.configuration.graphicsBackend == .wineD3D,
           environment.configuration.graphicsFallback == .wineD3DVulkan {
            // The prefix may still contain a previously activated DXVK
            // DLL. Force Wine builtin D3D for this process as well, so the
            // first retry works even before the next environment reconfigure
            // has restored the managed prefix files. A game-specific launch
            // profile remains authoritative: Dragon Age: Origins, for
            // example, must override a persisted Vulkan fallback with
            // WineD3D/OpenGL on the affected MoltenVK runtime.
            if plan.environment["WINE_D3D_CONFIG"] == nil {
                processEnvironment["WINE_D3D_CONFIG"] = "renderer=vulkan"
            }
            let libraries = Set(RendererLaunchFailureDetector.builtinDLLOverrides(for: environment.configuration.graphicsAPI))
            let existing = processEnvironment["WINEDLLOVERRIDES"]?.split(separator: ";").map(String.init) ?? []
            let preserved = existing.filter { entry in
                let library = entry.split(separator: "=", maxSplits: 1).first.map { $0.lowercased() } ?? ""
                return !libraries.contains(library)
            }
            processEnvironment["WINEDLLOVERRIDES"] = (preserved + libraries.sorted().map { "\($0)=b" }).joined(separator: ";")
        }
        // GTA San Andreas loads CLEO through a native Ultimate ASI Loader
        // proxy. Wine's builtin DLL otherwise wins the search and the game
        // starts without loading the CLEO runtime. Resolve the real game
        // executable even when a store launcher owns the initial plan.
        if let cleoRuntime {
            let existing = processEnvironment["WINEDLLOVERRIDES"]?.split(separator: ";").map(String.init) ?? []
            let nativeDLLs = Set(cleoRuntime.nativeDLLOverrides)
            let preserved = existing.filter { entry in
                let library = entry.split(separator: "=", maxSplits: 1).first.map { $0.lowercased() } ?? ""
                let normalizedLibrary = library.hasSuffix(".dll")
                    ? String(library.dropLast(4))
                    : library
                return !nativeDLLs.contains(normalizedLibrary)
            }
            processEnvironment["WINEDLLOVERRIDES"] = (preserved + nativeDLLs.sorted().map { "\($0)=n,b" }).joined(separator: ";")
        }
        if let temporalPlan = launchPlan.temporalUpscalingPlan,
           temporalPlan.effective == .optiScaler,
           temporalPlan.requested.optiScaler.enabled {
            let gameExecutable = launchPlan.processExecutablePath.map(URL.init(fileURLWithPath:))
                ?? launchPlan.executable
            _ = OptiScalerProxyResolver.applyWineOverride(
                to: &processEnvironment,
                gameExecutable: gameExecutable,
                strategy: temporalPlan.requested.optiScaler.proxyStrategy
            )
        }
        if environment.configuration.graphicsConfiguration.resolvedBackend(runtime: runtime, architecture: prefixArchitecture) == .dxvk,
           plan.executable.lastPathComponent.caseInsensitiveCompare("Darksiders2.exe") == .orderedSame {
            let configuration = environment.rootURL.appending(path: "Darksiders2-dxvk.conf")
            // Darksiders II renders its 3D scene correctly at ultrawide
            // resolutions, but its minimap markers are positioned against the
            // full 21:9 surface instead of the circular map. Expose only 16:9
            // D3D9 modes so fullscreen keeps the HUD geometry intact.
            try "d3d9.presentInterval = 0\ndxvk.tearFree = True\nd3d9.maxFrameLatency = 1\nd3d9.forceAspectRatio = \"16:9\"\n"
                .write(to: configuration, atomically: true, encoding: .utf8)
            processEnvironment["DXVK_CONFIG_FILE"] = configuration.path
        }
        if Heroes3DirectDrawCompatibility.usesWineBuiltinDirectDraw(for: plan.executable) {
            // Heroes 3 uses DirectDraw for its 2D surfaces and Bink videos.
            // WineD3D's GL/Vulkan paths leave its palettized menu surfaces
            // partially composed on this runtime. GDI preserves the old
            // DirectDraw blit and palette semantics needed by the menu/video
            // frontbuffer.
            // Keep this renderer override scoped to Heroes 3 only.
            processEnvironment["WINE_D3D_CONFIG"] = "renderer=gdi"
        }
        // The managed environment always owns these values. Provider metadata
        // cannot redirect a launch into another prefix or runtime search path.
        processEnvironment["WINEPREFIX"] = environment.prefixURL.path
        processEnvironment["PATH"] = runtime.wineExecutable.deletingLastPathComponent().path + ":" + (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")
        let prefixMode = environment.configuration.resolvedPrefixMode(runtimeSupportsWoW64: runtime.features?.resolvedArchitectureCapabilities.usesNewWoW64 == true)
        if let architecture = prefixMode.explicitWineArchitecture {
            processEnvironment["WINEARCH"] = architecture
        } else {
            processEnvironment.removeValue(forKey: "WINEARCH")
        }
        let request = ProcessLaunchRequest(
            executable: runtime.wineExecutable,
            arguments: wineArguments,
            environment: processEnvironment,
            currentDirectory: launchPlan.workingDirectory,
            stdoutLog: environment.logsURL.appending(path: "\(stem).stdout.log"),
            stderrLog: environment.logsURL.appending(path: "\(stem).stderr.log")
        )
        var directDrawRestoration: DirectDrawShimRestoration?
        do {
            directDrawRestoration = try Heroes3DirectDrawCompatibility.prepareIfNeeded(
                executable: plan.executable,
                environment: environment
            )
            let receipt = try await processExecutor.launch(request)
            executorIDs[sessionID] = receipt.id
            if let directDrawRestoration {
                directDrawRestorations[sessionID] = directDrawRestoration
            }
            return WindowsProcessSession(
                id: sessionID,
                environmentID: environment.id,
                launcherPID: receipt.pid,
                startedAt: receipt.startedAt,
                stdoutLog: receipt.stdoutLog,
                stderrLog: receipt.stderrLog,
                sessionScope: launchPlan.sessionScope,
                processExecutableName: launchPlan.processExecutableName,
                processExecutablePath: launchPlan.processExecutablePath
            )
        } catch {
            if let directDrawRestoration { try? Heroes3DirectDrawCompatibility.restore(directDrawRestoration) }
            throw error
        }
    }

    func waitForExit(_ session: WindowsProcessSession) async throws -> ProcessExecutionResult {
        guard let id = executorIDs[session.id] else { throw ProcessRunnerError.sessionNotFound(session.id) }
        defer {
            executorIDs[session.id] = nil
            if let restoration = directDrawRestorations.removeValue(forKey: session.id) {
                try? Heroes3DirectDrawCompatibility.restore(restoration)
            }
        }
        return try await processExecutor.waitForExit(id)
    }

    func state(of session: WindowsProcessSession) async throws -> ProcessExecutionState {
        guard let id = executorIDs[session.id] else { throw ProcessRunnerError.sessionNotFound(session.id) }
        return try await processExecutor.state(of: id)
    }

    func stopApplication(_ session: WindowsProcessSession) async throws {
        guard let processID = executorIDs[session.id] else { throw ProcessRunnerError.sessionNotFound(session.id) }
        try await processExecutor.terminate(processID)
    }

    func environmentSessionState(environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async -> EnvironmentSessionState {
        let request = controlRequest(
            executable: runtime.wineServerExecutable,
            arguments: ["-w"],
            name: "session-probe",
            environment: environment,
            runtime: runtime
        )
        guard let receipt = try? await processExecutor.launch(request) else { return .unknown }

        do {
            try await Task.sleep(for: probeObservationWindow)
            switch try await processExecutor.state(of: receipt.id) {
            case .terminated(let result):
                return result.exitCode == 0 ? .inactive : .unknown
            case .running:
                // This terminates only the local `wineserver -w` observer. It does
                // not send a control command to the environment's wineserver.
                await stopProbeObserver(receipt.id)
                return .active
            }
        } catch is CancellationError {
            await stopProbeObserver(receipt.id)
            return .unknown
        } catch {
            await stopProbeObserver(receipt.id)
            return .unknown
        }
    }

    func waitForEnvironmentSessionEnd(environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws {
        let probeID = UUID()
        while true {
            try Task.checkCancellation()
            do {
                if try await PrefixUsageCoordinator.shared.beginIdleProbe(
                    for: environment.prefixURL,
                    probeID: probeID
                ) {
                    break
                }
            } catch EnvironmentManagerError.prefixSessionClosing {
                // Another observer owns the short idle-check barrier. Let it
                // finish rather than competing to release the same leases.
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let request = controlRequest(
            executable: runtime.wineServerExecutable,
            arguments: ["-w"],
            name: "session-wait",
            environment: environment,
            runtime: runtime
        )
        do {
            try Task.checkCancellation()
            let receipt = try await processExecutor.launch(request)
            let result = try await processExecutor.waitForExit(receipt.id)
            guard result.exitCode == 0 else {
                throw ProcessRunnerError.launchFailed(String(localized: "wineserver -w exited with code \(String(result.exitCode)).", table: "Errors"))
            }
            await PrefixUsageCoordinator.shared.finishIdleProbe(
                for: environment.prefixURL,
                probeID: probeID,
                prefixIsIdle: true
            )
        } catch {
            await PrefixUsageCoordinator.shared.finishIdleProbe(
                for: environment.prefixURL,
                probeID: probeID,
                prefixIsIdle: false
            )
            throw error
        }
    }

    func adoptRuntimeLease(for session: WindowsProcessSession, environment: ManagedBorealEnvironment) async throws {
        try await PrefixUsageCoordinator.shared.acquireRuntimeLease(
            for: environment.prefixURL,
            sessionID: session.id
        )
        await PrefixUsageCoordinator.shared.markRuntimeLeaseStarted(
            for: environment.prefixURL,
            sessionID: session.id
        )
    }

    func confirmPrefixIdle(
        environment: ManagedBorealEnvironment,
        runtime: InstalledRuntime
    ) async -> EnvironmentSessionState {
        let probeID = UUID()
        do {
            guard try await PrefixUsageCoordinator.shared.beginIdleProbe(
                for: environment.prefixURL,
                probeID: probeID
            ) else { return .unknown }
        } catch {
            return .unknown
        }
        let state = await environmentSessionState(environment: environment, runtime: runtime)
        await PrefixUsageCoordinator.shared.finishIdleProbe(
            for: environment.prefixURL,
            probeID: probeID,
            prefixIsIdle: state == .inactive
        )
        return state
    }

    func waitForProcessGroupEnd(session: WindowsProcessSession, environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws {
        let clock = ContinuousClock()
        // Pushed back by every sighting of the game, so the limit applies only
        // while there is no evidence: a Steam client can be slow to spawn the
        // game, or the game can have exited before monitoring starts. Playtime
        // must neither stop during a long session nor run forever without one.
        var deadline = clock.now + processGroupPolling.evidenceTimeout
        var observedGameProcess = false
        var consecutiveMisses = 0
        while clock.now < deadline {
            try Task.checkCancellation()
            switch await runningGameProcessIDs(session: session, environment: environment)?.isEmpty {
            case false?:
                observedGameProcess = true
                consecutiveMisses = 0
                deadline = clock.now + processGroupPolling.evidenceTimeout
            case true? where observedGameProcess:
                // Launchers can hand over to a second process with the same
                // name; one empty reading is not the end of the session.
                consecutiveMisses += 1
                if consecutiveMisses >= processGroupPolling.missesConfirmingExit { return }
            default:
                break
            }
            try await Task.sleep(for: processGroupPolling.interval)
        }
    }

    func stopProcessGroup(session: WindowsProcessSession, environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws {
        try await signalProcessGroup(
            session: session,
            environment: environment,
            signal: "-TERM",
            failureMessage: String(localized: "The Steam game process could not be stopped.", table: "Errors")
        )
    }

    func forceQuitProcessGroup(session: WindowsProcessSession, environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws {
        try await signalProcessGroup(
            session: session,
            environment: environment,
            signal: "-KILL",
            failureMessage: String(localized: "The Steam game process could not be force quit.", table: "Errors")
        )
    }

    private func signalProcessGroup(
        session: WindowsProcessSession,
        environment: ManagedBorealEnvironment,
        signal: String,
        failureMessage: String
    ) async throws {
        guard let processIDs = await runningGameProcessIDs(session: session, environment: environment) else {
            throw ProcessRunnerError.launchFailed(String(localized: "\(failureMessage) The process list is unavailable.", table: "Errors"))
        }
        if processIDs.isEmpty {
            // The Steam launch request can still be the only observable
            // process while Steam is handing the request to an already-running
            // client. Stop that request, but never terminate the shared Wine
            // environment here.
            try? await stopApplication(session)
            return
        }

        for processID in processIDs {
            let request = ProcessLaunchRequest(
                executable: URL(fileURLWithPath: "/bin/kill"),
                arguments: [signal, String(processID)],
                environment: ProcessInfo.processInfo.environment,
                currentDirectory: environment.rootURL,
                stdoutLog: environment.logsURL.appending(path: "process-group-stop-\(processID).stdout.log"),
                stderrLog: environment.logsURL.appending(path: "process-group-stop-\(processID).stderr.log")
            )
            guard let receipt = try? await processExecutor.launch(request),
                  let result = try? await processExecutor.waitForExit(receipt.id),
                  result.exitCode == 0 else {
                throw ProcessRunnerError.launchFailed("\(failureMessage) (PID \(processID)).")
            }
        }
    }

    func terminateEnvironmentSession(environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws {
        let invocation = WineProcessEnvironment.wineBootInvocation(runtime: runtime, arguments: ["--end-session"])
        let request = controlRequest(executable: invocation.executable, arguments: invocation.arguments, name: "stop", environment: environment, runtime: runtime)
        if let receipt = try? await processExecutor.launch(request) { _ = try? await processExecutor.waitForExit(receipt.id) }
    }

    func forceQuitEnvironment(environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws {
        let request = controlRequest(executable: runtime.wineServerExecutable, arguments: ["-k"], name: "force-quit", environment: environment, runtime: runtime)
        let receipt = try await processExecutor.launch(request)
        let result = try await processExecutor.waitForExit(receipt.id)
        guard result.exitCode == 0 else {
            throw ProcessRunnerError.launchFailed(String(localized: "wineserver -k exited with code \(String(result.exitCode)).", table: "Errors"))
        }
    }

    func forceQuit(_ session: WindowsProcessSession, environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws {
        try await forceQuitEnvironment(environment: environment, runtime: runtime)
        if let processID = executorIDs[session.id] {
            try await processExecutor.forceTerminate(processID)
            _ = try? await processExecutor.waitForExit(processID)
        }
        if let restoration = directDrawRestorations.removeValue(forKey: session.id) {
            try? Heroes3DirectDrawCompatibility.restore(restoration)
        }
    }

    private func stopProbeObserver(_ id: UUID) async {
        try? await processExecutor.terminate(id)
        for _ in 0..<20 {
            if case .terminated = try? await processExecutor.state(of: id) { return }
            try? await Task.sleep(for: .milliseconds(25))
        }
        try? await processExecutor.forceTerminate(id)
    }

    /// Returns nil when the process list is unavailable.
    private func runningGameProcessIDs(session: WindowsProcessSession, environment: ManagedBorealEnvironment) async -> [Int32]? {
        guard let output = await processListing() else { return nil }

        let executableName = (
            session.processExecutableName
            ?? session.processExecutablePath.map { URL(fileURLWithPath: $0).lastPathComponent }
        )?.lowercased()
        let executablePathHints = processPathHints(session.processExecutablePath, prefixURL: environment.prefixURL)
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard let pid = fields.first.flatMap({ Int32($0) }), fields.count > 1 else { return nil }
            let command = String(fields[1]).lowercased()
            if let executableName {
                guard command.contains(executableName) else { return nil }
                if !executablePathHints.isEmpty,
                   command.contains(":\\") || command.contains(":/") {
                    guard executablePathHints.contains(where: command.contains) else { return nil }
                }
                return pid
            }
            let excluded = ["steam.exe", "steamwebhelper.exe", "wineserver", "services.exe", "plugplay.exe", "explorer.exe"]
            guard command.contains(".exe"), !excluded.contains(where: command.contains) else { return nil }
            return pid
        }
    }

    private func processPathHints(_ unixPath: String?, prefixURL: URL) -> [String] {
        guard let unixPath else { return [] }
        let normalizedPath = URL(fileURLWithPath: unixPath).standardizedFileURL.path
        let driveCPath = prefixURL.appending(path: "drive_c", directoryHint: .isDirectory).standardizedFileURL.path
        let windowsPath: String
        if normalizedPath.hasPrefix(driveCPath + "/") {
            let relative = String(normalizedPath.dropFirst(driveCPath.count + 1))
            windowsPath = "c:\\" + relative.replacingOccurrences(of: "/", with: "\\")
        } else if normalizedPath.hasPrefix(prefixURL.standardizedFileURL.path + "/") {
            let relative = String(normalizedPath.dropFirst(prefixURL.standardizedFileURL.path.count + 1))
            windowsPath = "z:\\" + relative.replacingOccurrences(of: "/", with: "\\")
        } else {
            // Imported games may remain outside the managed prefix. Wine
            // exposes those files through its default Z: drive, so retain a
            // path hint instead of falling back to an executable-name-only
            // match.
            let absolute = normalizedPath.hasPrefix("/")
                ? String(normalizedPath.dropFirst())
                : normalizedPath
            windowsPath = "z:\\" + absolute.replacingOccurrences(of: "/", with: "\\")
        }
        return [
            windowsPath.lowercased(),
            windowsPath.replacingOccurrences(of: "\\", with: "/").lowercased()
        ]
    }

    private func controlRequest(executable: URL, arguments: [String], name: String, environment: ManagedBorealEnvironment, runtime: InstalledRuntime) -> ProcessLaunchRequest {
        ProcessLaunchRequest(
            executable: executable,
            arguments: arguments,
            environment: wineEnvironment(for: environment, runtime: runtime),
            currentDirectory: environment.rootURL,
            stdoutLog: environment.logsURL.appending(path: "\(name).stdout.log"),
            stderrLog: environment.logsURL.appending(path: "\(name).stderr.log")
        )
    }

    private func applyMetalFXBridge(to values: inout [String: String], runtime: InstalledRuntime) {
        guard runtime.resolvedEngine == .gamePortingToolkit else { return }
        let componentStoreRoot = runtime.rootURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Components", directoryHint: .isDirectory)
        let componentStore = GraphicsComponentStore(rootURL: componentStoreRoot)
        let version = "gptk-" + runtime.id
        guard let reference = componentStore.upscalingReference(for: .ngxToMetalFX, version: version),
              componentStore.contains(reference) else { return }
        let bridgeDirectory = componentStore
            .upscalingComponentURL(.ngxToMetalFX, version: reference.version)
            .appending(path: "x64-windows", directoryHint: .isDirectory)
        let requiredFiles = ["nvngx.dll", "nvapi64.dll"]
        guard requiredFiles.allSatisfy({ FileManager.default.isReadableFile(atPath: bridgeDirectory.appending(path: $0).path) }) else { return }

        values["D3DM_ENABLE_METALFX"] = "1"
        let existingPaths = values["WINEDLLPATH"]?.split(separator: ":").map(String.init) ?? []
        values["WINEDLLPATH"] = ([bridgeDirectory.path] + existingPaths).joined(separator: ":")
        let bridgeOverrides = ["nvngx=n", "nvapi64=n"]
        let existingOverrides = values["WINEDLLOVERRIDES"]?.split(separator: ";").map(String.init) ?? []
        let preserved = existingOverrides.filter { entry in
            let library = entry.split(separator: "=", maxSplits: 1).first.map { $0.lowercased() } ?? ""
            return !["nvngx", "nvapi64"].contains(library)
        }
        values["WINEDLLOVERRIDES"] = (preserved + bridgeOverrides).joined(separator: ";")
    }

    private func wineEnvironment(
        for environment: ManagedBorealEnvironment,
        runtime: InstalledRuntime,
        loggingLevel: WineLoggingLevel = .errorsOnly
    ) -> [String: String] {
        var values = ProcessInfo.processInfo.environment
        WineProcessEnvironment.removeInheritedRuntimeConfiguration(from: &values)
        values["WINEPREFIX"] = environment.prefixURL.path
        let prefixMode = environment.configuration.resolvedPrefixMode(runtimeSupportsWoW64: runtime.features?.supportsWoW64 == true)
        if let architecture = prefixMode.explicitWineArchitecture {
            values["WINEARCH"] = architecture
        } else {
            // A current WoW64 runtime owns the prefix architecture. Also clear
            // any value inherited from Boreal's parent process.
            values.removeValue(forKey: "WINEARCH")
        }
        values.removeValue(forKey: "WINEESYNC")
        values.removeValue(forKey: "WINEMSYNC")
        values.removeValue(forKey: "WINE_FULLSCREEN_FSR")
        values.removeValue(forKey: "WINE_FULLSCREEN_FSR_MODE")
        values.removeValue(forKey: "WINE_FULLSCREEN_FSR_STRENGTH")
        values.removeValue(forKey: "WINE_FULLSCREEN_FSR_CUSTOM_MODE")
        values.removeValue(forKey: "D3DM_ENABLE_METALFX")
        values.removeValue(forKey: "WINEDLLPATH")
        values.removeValue(forKey: "D3DMETAL_FRAMEWORK_PATH")
        values.removeValue(forKey: "DYLD_FALLBACK_LIBRARY_PATH")
        values.removeValue(forKey: "DXMT_CONFIG")
        // BLG tuning switches are diagnostic-only and must not leak from the
        // Boreal parent process into a normal game launch. The Sacred graphics
        // plan adds back only the validated values it owns.
        for key in [
            "BLG_TEXTURE_SAMPLING",
            "BLG_TEXTURE_STORAGE",
            "BLG_SOFTWARE_RENDERING",
            "BLG_FRAME_LATENCY",
            "BLG_PRESENT_INTERVAL_MS",
            "BLG_SWAPCHAIN_MODE",
            "BLG_GEOMETRY_CULLING"
        ] {
            values.removeValue(forKey: key)
        }
        // Renderer selection is process-scoped. Do not let a host shell or an
        // older Boreal build leak either the documented Wine key or the old
        // unsupported WINED3D_RENDERER spelling into another game.
        values.removeValue(forKey: "WINE_D3D_CONFIG")
        values.removeValue(forKey: "WINED3D_RENDERER")
        // GPTK 4 chooses its Metal generation automatically. Do not inherit
        // D3DM_MTL4 from Boreal's parent process, since it is not a GreedFall
        // setting and primarily controls the D3D12 path.
        values.removeValue(forKey: "D3DM_MTL4")
        if runtime.resolvedEngine == .gamePortingToolkit {
            // GPTK loads D3DMetal from the runtime selected for this game. Do
            // not inherit a host-wide path: it can point at another GPTK
            // generation and make dxgi fail during device initialization.
            let d3dMetalBinary = runtime.rootURL.appending(
                path: "Runtime/Wine.app/Contents/Resources/wine/lib/external/D3DMetal.framework/D3DMetal"
            )
            if FileManager.default.isReadableFile(atPath: d3dMetalBinary.path) {
                values["D3DMETAL_FRAMEWORK_PATH"] = d3dMetalBinary.path
                let wineLibraries = runtime.rootURL.appending(
                    path: "Runtime/Wine.app/Contents/Resources/wine/lib",
                    directoryHint: .isDirectory
                )
                let fallbackLibraries = [
                    wineLibraries.appending(path: "external", directoryHint: .isDirectory),
                    wineLibraries
                ].filter { FileManager.default.fileExists(atPath: $0.path) }
                if !fallbackLibraries.isEmpty {
                    // Keep @rpath resolution inside the selected GPTK
                    // snapshot when Wine loads the Unix-side D3D modules.
                    values["DYLD_FALLBACK_LIBRARY_PATH"] = fallbackLibraries.map(\.path).joined(separator: ":")
                }
            }
        }
        WineProcessEnvironment.applySynchronization(
            to: &values, configuration: environment.configuration, features: runtime.features
        )
        WineProcessEnvironment.applyBundledRuntimeLibraries(to: &values, runtime: runtime)
        let prefixArchitecture = environment.configuration.resolvedPrefixArchitecture(runtimeSupportsWoW64: runtime.features?.supportsWoW64 == true)
        let resolvedGraphicsBackend = environment.configuration.graphicsConfiguration.resolvedBackend(
            runtime: runtime,
            architecture: prefixArchitecture
        )
        if resolvedGraphicsBackend == .dxmt {
            let componentStoreRoot = runtime.rootURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appending(path: "Components", directoryHint: .isDirectory)
            let componentStore = GraphicsComponentStore(rootURL: componentStoreRoot)
            let configuredDXMTLibraries = environment.configuration.graphicsComponentReferences
                .first(where: { $0.component == .dxmt })
                .map { componentStore.componentURL(.dxmt, version: $0.version).appending(path: "x64-unix", directoryHint: .isDirectory) }
            let dxmtUnixLibraries = [
                configuredDXMTLibraries,
                runtime.rootURL.appending(path: "GraphicsComponents/DXMT/x64-unix", directoryHint: .isDirectory),
                runtime.rootURL.appending(path: "Runtime/Wine.app/Contents/Resources/wine/lib/wine/x86_64-unix", directoryHint: .isDirectory)
            ]
            .compactMap { $0 }
            .first { FileManager.default.fileExists(atPath: $0.appending(path: "winemetal.so").path) }
            if let dxmtUnixLibraries {
                values["WINEDLLPATH"] = dxmtUnixLibraries.path
            }
        }
        if resolvedGraphicsBackend == .dxvk {
            // MoltenVK dynamically grows exhausted descriptor pools. Its warning
            // for every allocation can otherwise write megabytes per minute.
            values["MVK_CONFIG_LOG_LEVEL"] = "0"
        }
        // winebus can use its bundled SDL backend to expose macOS controllers
        // as Windows HID/XInput devices. These also keep hot-plug events alive
        // after the Wine window becomes the foreground application.
        if runtime.features?.wineBusControllerMapping == true {
            values = ControllerWineSupport.applyingEnvironment(to: values)
        }
        // Prefix registry state owns renderer overrides. Clear only inherited
        // parent state here; a per-game launch plan may intentionally add a
        // legacy-wrapper override after this base environment is built.
        values.removeValue(forKey: "WINEDLLOVERRIDES")
        // FPS telemetry is high-frequency. Keeping Wine's broad warning channels
        // enabled can produce hundreds of megabytes per session and push the most
        // recent FPS record out of the sampler's bounded read window.
        // Select bounded diagnostic channels explicitly. In particular, do
        // not inherit a broad +all trace from the parent process by default.
        let debugChannels = loggingLevel.wineDebugChannels
        values["WINEDEBUG"] = debugChannels.contains("+fps") ? debugChannels : debugChannels + ",+fps"
        // Never inherit Metal HUD settings from Boreal's parent process. HUD
        // creates MTLTools resources and is unsafe when the selected runtime
        // has not explicitly declared support for it.
        for key in Self.metalHUDEnvironmentKeys {
            values.removeValue(forKey: key)
        }
        if environment.configuration.graphicsConfiguration.capabilities(runtime: runtime).metalHUD == true {
            // D3DMetal does not pass its presents through Wine's +fps channel.
            // Ask Metal HUD to emit per-frame present intervals to macOS's
            // unified log. The native HUD stays transparent because Boreal
            // renders those metrics in its own overlay.
            values["MTL_HUD_ENABLED"] = "1"
            values["MTL_HUD_LOG_ENABLED"] = "1"
            values["MTL_HUD_ELEMENTS"] = "fps,frameinterval"
            values["MTL_HUD_OPACITY"] = "0.0"
            values["MTL_HUD_DISABLE_MENU_BAR"] = "1"
        }
        values["PATH"] = runtime.wineExecutable.deletingLastPathComponent().path + ":" + (values["PATH"] ?? "/usr/bin:/bin")
        return values
    }

    private static func removeDeveloperToolsEnvironment(from values: inout [String: String]) {
        WineProcessEnvironment.removeDeveloperToolsEnvironment(from: &values)
    }
}
