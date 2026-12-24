//
//  BorealTests.swift
//  BorealTests
//
//  Created by Dominik on 24/08/2026.
//

import Foundation
import Testing
@testable import Boreal

struct BorealTests {

    @Test func layeredStorageSeparatesCatalogFromTransientAndInstallationState() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "boreal-layered-storage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = BorealStorageLayout(applicationSupportURL: root)
        let executable = layout.gamesURL.appending(path: "GOG/12345/Game.exe")
        let environmentID = UUID()
        let application = WindowsApplication(
            name: "Layered Game",
            publisher: "Boreal",
            executablePath: executable.path,
            installerPath: "/tmp/installer.exe",
            environmentID: environmentID,
            status: .running,
            lastOpened: .now,
            lastResult: "Running",
            storeProvider: .gog,
            storeExternalID: "12345"
        )
        let game = StoreLibraryGame(
            provider: .gog,
            externalID: "12345",
            name: "Layered Game",
            playtimeMinutes: 15,
            borealPlaytimeSeconds: 90,
            playSessions: [GamePlaySession(startedAt: .now, endedAt: nil)]
        )

        let snapshot = BorealStorageSnapshot(
            applications: [application],
            storeGames: [game],
            favoriteKeys: ["GOG::12345"],
            storeDownloads: [:],
            lastAutomaticLibraryRefreshAt: .now,
            layout: layout
        )
        let data = try JSONEncoder().encode(snapshot.library)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let applicationRecord = try #require(object["applications"] as? [[String: Any]])[0]
        let gameRecord = try #require(object["games"] as? [[String: Any]])[0]

        #expect(object["schemaVersion"] as? Int == BorealStorageSchema.current)
        #expect(applicationRecord["status"] == nil)
        #expect(applicationRecord["lastOpened"] == nil)
        #expect(applicationRecord["lastResult"] == nil)
        #expect(applicationRecord["installerPath"] as? String == "")
        #expect(gameRecord["playSessions"] == nil)
        #expect(gameRecord["isInstalled"] == nil)
        #expect(gameRecord["installPath"] == nil)
        #expect(snapshot.library.installations.first?.location == .managed(relativePath: "GOG/12345"))
        #expect(snapshot.sessions.records.first?.sessions.count == 1)
        #expect(snapshot.favorites.keys == ["GOG::12345"])
        #expect(snapshot.appState.lastAutomaticLibraryRefreshAt != nil)
    }

    @Test func storeGameRecordsMeasuredPlaySessionsAndKeepsHistoryNewestFirst() {
        let firstStart = Date(timeIntervalSince1970: 1_700_000_000)
        let secondStart = firstStart.addingTimeInterval(3_600)
        var game = StoreLibraryGame(provider: .gog, externalID: "game", name: "Game", playtimeMinutes: 120)

        game.appendPlaySession(GamePlaySession(
            startedAt: firstStart,
            endedAt: firstStart.addingTimeInterval(600),
            measuredDurationSeconds: 600,
            lastCheckpointAt: firstStart.addingTimeInterval(600)
        ))
        game.appendPlaySession(GamePlaySession(
            startedAt: secondStart,
            endedAt: secondStart.addingTimeInterval(3_661),
            measuredDurationSeconds: 3_661,
            lastCheckpointAt: secondStart.addingTimeInterval(3_661)
        ))
        game.borealPlaytimeSeconds = game.resolvedPlaySessions.reduce(0) { $0 + $1.duration }
        game.lastPlayed = secondStart.addingTimeInterval(3_661)

        #expect(game.measuredPlaytime == 4_261)
        #expect(game.playtimeMinutes == 120)
        #expect(game.lastPlayed == secondStart.addingTimeInterval(3_661))
        #expect(game.resolvedPlaySessions.map(\.startedAt) == [secondStart, firstStart])

        var refreshed = StoreLibraryGame(provider: .gog, externalID: "game", name: "Game", playtimeMinutes: 10)
        refreshed.preserveMeasuredActivity(from: game)
        #expect(refreshed.measuredPlaytime == 4_261)
        // The store's own counter and Boreal's measurement stay separate.
        #expect(refreshed.playtimeMinutes == 120)
        #expect(refreshed.resolvedPlaySessions.count == 2)
    }

    @Test func unfinishedSessionSurvivesPersistenceAndShortSessionsStayExact() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var session = GamePlaySession(
            startedAt: start,
            endedAt: nil,
            measuredDurationSeconds: 0,
            lastCheckpointAt: start
        )
        session.checkpoint(elapsed: 1.75, at: start.addingTimeInterval(2))

        let restored = try JSONDecoder().decode(
            GamePlaySession.self,
            from: JSONEncoder().encode(session)
        )

        #expect(restored.isActive)
        #expect(restored.duration == 1.75)
        #expect(restored.lastCheckpointAt == start.addingTimeInterval(2))
    }

    @Test func clockRollbackCannotCreateNegativeSessionDuration() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var session = GamePlaySession(
            startedAt: start,
            endedAt: nil,
            measuredDurationSeconds: 12,
            lastCheckpointAt: start
        )

        session.checkpoint(elapsed: -3_600, at: start.addingTimeInterval(-3_600))
        session.finish(at: start.addingTimeInterval(-3_600))

        #expect(session.duration == 12)
        #expect(session.endedAt == start)
    }

    @Test func activityStatisticsUseCalendarWeeksAndRealSessionDurations() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.firstWeekday = 2
        let now = Date(timeIntervalSince1970: 1_725_532_800) // 2024-09-05 12:00 UTC
        let thisWeekStart = calendar.dateInterval(of: .weekOfYear, for: now)!.start
        let sessions = [
            GamePlaySession(
                startedAt: thisWeekStart.addingTimeInterval(3_600),
                endedAt: thisWeekStart.addingTimeInterval(7_200),
                measuredDurationSeconds: 3_600,
                lastCheckpointAt: nil
            ),
            GamePlaySession(
                startedAt: thisWeekStart.addingTimeInterval(-86_400),
                endedAt: thisWeekStart.addingTimeInterval(-86_400 + 7_200),
                measuredDurationSeconds: 7_200,
                lastCheckpointAt: nil
            ),
        ]

        let statistics = GameActivityStatistics(sessions: sessions, now: now, calendar: calendar)

        #expect(statistics.thisWeek == 3_600)
        #expect(statistics.lastWeek == 7_200)
        #expect(statistics.averageSession == 5_400)
        #expect(statistics.longestSession == 7_200)
        #expect(statistics.days.count == 84)
        #expect(statistics.days.reduce(0) { $0 + $1.duration } == 10_800)
    }

    @Test func automaticLibraryRefreshRunsAtMostThreeTimesPerDay() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)

        #expect(BorealStore.automaticLibraryRefreshInterval == 8 * 60 * 60)
        #expect(BorealStore.automaticLibraryRefreshIsDue(lastRefresh: nil, now: now))
        #expect(!BorealStore.automaticLibraryRefreshIsDue(
            lastRefresh: now.addingTimeInterval(-(8 * 60 * 60) + 1),
            now: now
        ))
        #expect(BorealStore.automaticLibraryRefreshIsDue(
            lastRefresh: now.addingTimeInterval(-(8 * 60 * 60)),
            now: now
        ))
    }
    @Test func gameMetricsParsesWineAndMetalHUDFrameRates() {
        #expect(GameMetricsSampler.frameRate(inLogText: "trace:fps:wglSwapBuffers @ approx 25.28fps") == 25.28)

        let metalLog = "metal-HUD: 120,512.0,2048.0,16.0,4.0,17.0,5.0,15.0,4.5"
        let metalFPS = GameMetricsSampler.frameRate(inLogText: metalLog)
        #expect(metalFPS != nil)
        #expect(abs((metalFPS ?? 0) - 62.5) < 0.001)
    }

    @Test func gameMetricsUsesMostRecentMetalHUDRecord() {
        let log = """
        metal-HUD: 1,100.0,200.0,20.0,2.0,20.0,2.0
        metal-HUD: 2,100.0,200.0,10.0,2.0,10.0,2.0
        """
        #expect(GameMetricsSampler.frameRate(inLogText: log) == 100)
    }

    @Test func windowsExecutableArchitectureReadsPEOptionalHeader() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "boreal-pe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let pe32 = root.appending(path: "game32.exe")
        let pe64 = root.appending(path: "game64.exe")
        try syntheticPE(optionalHeaderMagic: 0x10B).write(to: pe32)
        try syntheticPE(optionalHeaderMagic: 0x20B).write(to: pe64)

        #expect(WindowsExecutableArchitecture.inspect(pe32) == .x86)
        #expect(WindowsExecutableArchitecture.inspect(pe64) == .x86_64)
        #expect(WindowsExecutableArchitecture.inspect(root.appending(path: "missing.exe")) == .unknown)
    }

    @Test func storeArchitectureInferenceIsConservative() {
        #expect(StoreArchitectureInference.fromManifest(["game_executable": "Binaries/Win64/Game.exe"]) == .x86_64)
        #expect(StoreArchitectureInference.fromManifest(["architecture": "x86"]) == .x86)
        #expect(StoreArchitectureInference.fromManifest([
            "game_executable": "Binaries/Win64/Game.exe",
            "helper_executable": "Tools/Win32/Helper.exe"
        ]) == nil)
        #expect(StoreArchitectureInference.fromManifest(["files": ["Binaries/Game.exe"]]) == nil)
        #expect(StoreArchitectureInference.fromSystemRequirements([
            "minimum": "Requires a 64-bit processor and operating system"
        ]) == .x86_64)
    }

    @Test func sha256UsesStreamingCompatibleDigest() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "boreal-sha-\(UUID().uuidString)")
        try Data("abc".utf8).write(to: url)
        #expect(try RuntimeSecurity.sha256(of: url) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func processExecutorCapturesPIDLogsAndExitCode() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "boreal-process-\(UUID().uuidString)")
        let executor = SystemProcessExecutor()
        let receipt = try await executor.launch(ProcessLaunchRequest(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "echo BOREAL_TEST_STARTED; echo BOREAL_TEST_DIAGNOSTIC >&2; exit 42"],
            environment: ProcessInfo.processInfo.environment,
            stdoutLog: root.appending(path: "stdout.log"),
            stderrLog: root.appending(path: "stderr.log")
        ))
        let result = try await executor.waitForExit(receipt.id)

        #expect(receipt.pid > 0)
        #expect(result.exitCode == 42)
        #expect(try String(contentsOf: result.stdoutLog, encoding: .utf8).contains("BOREAL_TEST_STARTED"))
        #expect(try String(contentsOf: result.stderrLog, encoding: .utf8).contains("BOREAL_TEST_DIAGNOSTIC"))
    }

    @Test func runtimeInstallationAndEnvironmentInitializationAreRealAndAtomic() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "boreal-runtime-test-\(UUID().uuidString)")
        let payloadRoot = root.appending(path: "payload")
        let payload = payloadRoot.appending(path: "Runtime/Wine.app/Contents/Resources/wine/bin")
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: payloadRoot.appending(path: "Dependencies"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: payloadRoot.appending(path: "Support"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: payloadRoot.appending(path: "Licenses"), withIntermediateDirectories: true)
        try Data("Test-only third-party notices".utf8).write(to: payloadRoot.appending(path: "Licenses/THIRD_PARTY_NOTICES.txt"))
        try Data("{\"spdxVersion\":\"SPDX-2.3\"}".utf8).write(to: payloadRoot.appending(path: "SBOM.spdx.json"))
        try executable("#!/bin/sh\necho wine-11.14\n", at: payload.appending(path: "wine"))
        try executable("#!/bin/sh\nexit 0\n", at: payload.appending(path: "wineserver"))
        try executable("#!/bin/sh\nmkdir -p \"$WINEPREFIX/drive_c\" \"$WINEPREFIX/dosdevices\"\ntouch \"$WINEPREFIX/system.reg\" \"$WINEPREFIX/user.reg\"\nexit 0\n", at: payload.appending(path: "wineboot"))

        let packageManifest = RuntimePackageManifest(
            schemaVersion: 1,
            id: "wine-11.14-boreal.test",
            displayName: "Boreal Runtime Test",
            wineVersion: "11.14",
            borealRevision: 1,
            architecture: .x86_64,
            minimumMacOS: "15.0",
            requiresRosetta: false,
            channel: .stable,
            features: RuntimeFeatures(wow64: true, wineMono: false, wineGecko: false, d3dmetal: false, dxmt: false),
            components: RuntimeComponents(),
            layout: .canonical
        )
        let packageEncoder = JSONEncoder()
        packageEncoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try packageEncoder.encode(packageManifest).write(to: payloadRoot.appending(path: "runtime.json"))

        let archive = root.appending(path: "fake-runtime.tar.xz")
        let executor = SystemProcessExecutor()
        let tar = try await executor.launch(ProcessLaunchRequest(
            executable: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-cJf", archive.path, "-C", root.appending(path: "payload").path, "."],
            environment: ProcessInfo.processInfo.environment,
            stdoutLog: root.appending(path: "tar.stdout.log"),
            stderrLog: root.appending(path: "tar.stderr.log")
        ))
        let tarResult = try await executor.waitForExit(tar.id)
        #expect(tarResult.exitCode == 0)

        let manifest = BorealRuntime(
            schemaVersion: 1,
            id: "wine-11.14-boreal.test",
            displayName: "Boreal Runtime Test",
            wineVersion: "11.14",
            architecture: .x86_64,
            minimumMacOS: "15.0",
            channel: .stable,
            requirements: [],
            features: RuntimeFeatures(wow64: true, wineMono: false, wineGecko: false, d3dmetal: false, dxmt: false),
            artifact: RuntimeArtifact(url: archive, sha256: try RuntimeSecurity.sha256(of: archive), compressedSize: Int64((try Data(contentsOf: archive)).count))
        )
        let support = root.appending(path: "support")
        let runtimeManager = RuntimeManager(applicationSupportURL: support, catalog: StaticCatalog(runtimes: [manifest]), processExecutor: executor, requirementChecker: SatisfiedRequirements())
        let installed = try await runtimeManager.install(manifest)
        let validation = try await runtimeManager.validate(installed)

        #expect(validation.isReady)
        #expect(validation.detectedWineVersion == "wine-11.14")
        #expect(FileManager.default.fileExists(atPath: support.appending(path: "Runtimes/\(manifest.id)/installed-runtime.json").path))
        #expect(FileManager.default.fileExists(atPath: support.appending(path: "Runtimes/\(manifest.id)/runtime.json").path))
        let permissions = try FileManager.default.attributesOfItem(atPath: installed.rootURL.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o555)

        let environments = EnvironmentManager(applicationSupportURL: support, processExecutor: executor)
        let environment = try await environments.create(configuration: EnvironmentConfiguration(name: "Test App"), runtime: installed)
        try await environments.initialize(environment, runtime: installed)
        let environmentValidation = try await environments.validate(environment)
        #expect(environmentValidation.isReady)
        #expect(FileManager.default.fileExists(atPath: environment.prefixURL.appending(path: "drive_c").path))
        #expect(environment.prefixURL.path.hasPrefix(support.path))

        try await runtimeManager.remove(installed)
        #expect(!FileManager.default.fileExists(atPath: installed.rootURL.path))
    }

    @Test func environmentInitializationTrustsACompleteValidatedPrefixOverWinebootExitCode() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "boreal-complete-prefix-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = try testRuntime(at: root, wineboot: """
        #!/bin/sh
        mkdir -p "$WINEPREFIX/drive_c" "$WINEPREFIX/dosdevices"
        touch "$WINEPREFIX/system.reg" "$WINEPREFIX/user.reg"
        echo "configuration updated despite status" >&2
        exit 1
        """)
        let manager = EnvironmentManager(
            applicationSupportURL: root.appending(path: "support"),
            processExecutor: SystemProcessExecutor(),
            prefixInitializationAttempts: 2,
            prefixInitializationInterval: .milliseconds(1)
        )
        let environment = try await manager.create(
            configuration: EnvironmentConfiguration(name: "Complete Prefix"),
            runtime: runtime
        )

        try await manager.initialize(environment, runtime: runtime)
        let validation = try await manager.validate(environment)

        #expect(validation.isReady)
        #expect(validation.missingPaths.isEmpty)
    }

    @Test func modernWoW64RuntimeDoesNotForceWineArchitectureForARequestedWin32Environment() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "boreal-wow64-prefix-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = try testRuntime(at: root, supportsWoW64: true, wineboot: """
        #!/bin/sh
        if [ -n "${WINEARCH+x}" ]; then
            echo "WINEARCH must be unset in wow64 mode" >&2
            exit 1
        fi
        if [ "$1" != "-u" ]; then
            echo "wineboot must update or create the automatic prefix" >&2
            exit 1
        fi
        mkdir -p "$WINEPREFIX/drive_c" "$WINEPREFIX/dosdevices"
        touch "$WINEPREFIX/system.reg" "$WINEPREFIX/user.reg"
        """)
        let manager = EnvironmentManager(
            applicationSupportURL: root.appending(path: "support"),
            processExecutor: SystemProcessExecutor(),
            prefixInitializationAttempts: 2,
            prefixInitializationInterval: .milliseconds(1)
        )
        let environment = try await manager.create(
            configuration: EnvironmentConfiguration(name: "PE32 Game", architecture: "win32", prefixMode: .wow64),
            runtime: runtime
        )

        #expect(environment.configuration.architecture == "win32")
        #expect(environment.configuration.prefixMode == .wow64)
        try await manager.initialize(environment, runtime: runtime)
        #expect(try await manager.validate(environment).isReady)
    }

    @Test func environmentInitializationAppliesAndPersistsSelectedCompatibilityOptions() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "boreal-configured-prefix-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let capture = root.appending(path: "wine-configuration.txt")
        let runtime = try testRuntime(at: root, wineboot: """
        #!/bin/sh
        mkdir -p "$WINEPREFIX/drive_c" "$WINEPREFIX/dosdevices"
        touch "$WINEPREFIX/system.reg" "$WINEPREFIX/user.reg"
        """)
        try executable("""
        #!/bin/sh
        printf 'ARGS:%s\\n' "$*" >> "\(capture.path)"
        printf 'ENV:%s|%s|%s|%s\\n' "$WINEARCH" "$WINEESYNC" "$WINEMSYNC" "$WINE_FULLSCREEN_FSR" >> "\(capture.path)"
        if [ "$1" = regedit ]; then cat "$WINEPREFIX"/drive_c/windows/temp/*.reg >> "\(capture.path)"; fi
        exit 0
        """, at: runtime.wineExecutable)
        let profile = WineCompatibilityProfile(
            windowsVersion: .windows7,
            architecture: .win32,
            prefixMode: .legacyWin32,
            graphicsBackend: .wineD3D,
            esyncEnabled: false,
            msyncEnabled: false,
            retinaModeEnabled: false,
            fullscreenFSREnabled: true
        )
        let manager = EnvironmentManager(
            applicationSupportURL: root.appending(path: "support"),
            processExecutor: SystemProcessExecutor(),
            prefixInitializationAttempts: 2,
            prefixInitializationInterval: .milliseconds(1)
        )
        let environment = try await manager.create(
            configuration: EnvironmentConfiguration(name: "Configured", profile: profile),
            runtime: runtime
        )

        try await manager.initialize(environment, runtime: runtime)

        let captured = try String(contentsOf: capture, encoding: .utf8)
        #expect(captured.contains("ARGS:winecfg /v win7"))
        #expect(captured.contains(#"ARGS:regedit /S C:\windows\temp\boreal-managed-"#))
        #expect(captured.contains("[HKEY_CURRENT_USER\\Software\\Wine\\Mac Driver]\n\"RetinaMode\"=\"N\"\n"))
        let environmentLines = captured.split(separator: "\n").filter { $0.hasPrefix("ENV:") }
        #expect(!environmentLines.isEmpty)
        #expect(environmentLines.allSatisfy { $0 == "ENV:win32|0|0|" })
        let stored = try await manager.load(at: environment.rootURL)
        #expect(stored.state == .ready)
        #expect(stored.configuration == EnvironmentConfiguration(name: "Configured", profile: profile))
    }

    @Test func failedWinebootRetryStartsWithAFreshStagingPrefix() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "boreal-prefix-retry-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let attemptMarker = root.appending(path: "first-attempt-failed")
        let runtime = try testRuntime(at: root, supportsWoW64: true, wineboot: """
        #!/bin/sh
        if [ ! -e "\(attemptMarker.path)" ]; then
            touch "\(attemptMarker.path)"
            mkdir -p "$WINEPREFIX/drive_c"
            touch "$WINEPREFIX/stale-from-failed-attempt"
            exit 1
        fi
        if [ -e "$WINEPREFIX/stale-from-failed-attempt" ]; then
            echo "retry reused a partial prefix" >&2
            exit 2
        fi
        mkdir -p "$WINEPREFIX/drive_c" "$WINEPREFIX/dosdevices"
        touch "$WINEPREFIX/system.reg" "$WINEPREFIX/user.reg"
        """)
        let manager = EnvironmentManager(
            applicationSupportURL: root.appending(path: "support"),
            processExecutor: SystemProcessExecutor(),
            prefixInitializationAttempts: 1,
            prefixInitializationInterval: .zero
        )
        let environment = try await manager.create(
            configuration: EnvironmentConfiguration(name: "Retry"),
            runtime: runtime
        )

        do {
            try await manager.initialize(environment, runtime: runtime)
            Issue.record("The partial first prefix should fail initialization")
        } catch { }

        #expect(!FileManager.default.fileExists(atPath: environment.prefixURL.path))
        #expect(!FileManager.default.fileExists(atPath: environment.rootURL.appending(path: ".prefix-installing").path))

        try await manager.initialize(environment, runtime: runtime)

        #expect(try await manager.validate(environment).isReady)
        #expect(!FileManager.default.fileExists(atPath: environment.prefixURL.appending(path: "stale-from-failed-attempt").path))
        #expect(!FileManager.default.fileExists(atPath: environment.rootURL.appending(path: ".prefix-installing").path))
    }

    @Test func failedEnvironmentPreservesDiagnosticLogBeforeTransactionalRemoval() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "boreal-failed-prefix-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = try testRuntime(at: root, wineboot: """
        #!/bin/sh
        echo "BOREAL_WINEBOOT_FAILURE_DETAIL" >&2
        exit 1
        """)
        let manager = EnvironmentManager(
            applicationSupportURL: root.appending(path: "support"),
            processExecutor: SystemProcessExecutor(),
            prefixInitializationAttempts: 1,
            prefixInitializationInterval: .zero
        )
        let environment = try await manager.create(
            configuration: EnvironmentConfiguration(name: "Failed Prefix"),
            runtime: runtime
        )
        var initializationError: Error?
        do {
            try await manager.initialize(environment, runtime: runtime)
            Issue.record("An incomplete prefix should not pass validation")
        } catch {
            initializationError = error
            if case .initializationFailed(let exitCode, _) = error as? EnvironmentManagerError {
                #expect(exitCode == 1)
            } else {
                Issue.record("Expected EnvironmentManagerError.initializationFailed")
            }
        }

        let diagnostics = await manager.preserveFailureDiagnostics(environment)
        try await manager.remove(environment)

        #expect(!FileManager.default.fileExists(atPath: environment.rootURL.path))
        #expect(diagnostics?.logURL.map { FileManager.default.fileExists(atPath: $0.path) } == true)
        #expect(diagnostics?.logExcerpt?.contains("BOREAL_WINEBOOT_FAILURE_DETAIL") == true)
        if let initializationError, let diagnostics {
            let details = diagnostics.technicalDetails(for: initializationError)
            #expect(details.contains("Diagnostics saved at:"))
            #expect(details.contains("BOREAL_WINEBOOT_FAILURE_DETAIL"))
        }
    }

    @Test func legacyRuntimeChannelsDecodeIntoVersionedChannels() throws {
        let developer = try JSONDecoder().decode(RuntimeChannel.self, from: Data("\"devel\"".utf8))
        let preview = try JSONDecoder().decode(RuntimeChannel.self, from: Data("\"staging\"".utf8))
        #expect(developer == .developer)
        #expect(preview == .preview)
    }

    @Test func localWineImportCreatesValidatedImmutableSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "boreal-local-runtime-\(UUID().uuidString)")
        let applications = root.appending(path: "Applications", directoryHint: .isDirectory)
        let sourceApp = applications.appending(path: "Wine Test.app", directoryHint: .isDirectory)
        let sourceBin = sourceApp.appending(path: "Contents/Resources/wine/bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sourceBin, withIntermediateDirectories: true)
        try executable("""
        #!/bin/sh
        case "${0##*/}" in
          wine) echo wine-11.15 ;;
          wineboot)
            mkdir -p "$WINEPREFIX/drive_c" "$WINEPREFIX/dosdevices"
            touch "$WINEPREFIX/system.reg" "$WINEPREFIX/user.reg" "$WINEPREFIX/userdef.reg"
            ;;
          *) exit 64 ;;
        esac
        """, at: sourceBin.appending(path: "wine"))
        try executable("#!/bin/sh\nexit 0\n", at: sourceBin.appending(path: "wineserver"))
        try FileManager.default.createSymbolicLink(atPath: sourceBin.appending(path: "wineboot").path, withDestinationPath: "wine")

        let candidate = LocalRuntimeCandidate(
            id: "local-wine-test-11-15-x86_64-r1",
            displayName: "Wine Test",
            wineVersion: "11.15",
            appURL: sourceApp,
            architecture: .x86_64,
            requirements: [],
            minimumMacOS: "15.0",
            estimatedSize: nil
        )
        let support = root.appending(path: "support", directoryHint: .isDirectory)
        let manager = RuntimeManager(
            applicationSupportURL: support,
            catalog: StaticCatalog(runtimes: []),
            processExecutor: SystemProcessExecutor(),
            requirementChecker: SatisfiedRequirements(),
            localApplicationRoots: [applications]
        )

        let installed = try await manager.importLocalRuntime(candidate)
        let validation = try await manager.validate(installed)
        #expect(installed.origin == .localImport)
        #expect(validation.isReady)
        #expect(FileManager.default.fileExists(atPath: sourceBin.appending(path: "wine").path))
        #expect(FileManager.default.fileExists(atPath: installed.rootURL.appending(path: "Licenses/THIRD_PARTY_NOTICES.txt").path))
        #expect(FileManager.default.fileExists(atPath: installed.rootURL.appending(path: "SBOM.spdx.json").path))
        let permissions = try FileManager.default.attributesOfItem(atPath: installed.rootURL.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o555)

        try await manager.remove(installed)
        #expect(!FileManager.default.fileExists(atPath: installed.rootURL.path))
    }

    @Test func runtimeValidationErrorIdentifiesIncompleteSmokeTestArtifacts() {
        let validation = RuntimeValidation(
            detectedWineVersion: "11.16",
            versionMatchesManifest: true,
            missingPaths: ["/tmp/smoke/userdef.reg"],
            unmetRequirements: [],
            executablePaths: ["/tmp/runtime/wineboot"]
        )

        let message = RuntimeManagerError.validationFailed(validation).errorDescription
        #expect(message?.contains("userdef.reg") == true)
        // The text follows the language of the Mac that runs the tests.
        let missing = validation.missingPaths.joined(separator: ", ")
        #expect(message?.contains(String(localized: "Missing or incomplete: \(missing)", table: "Errors")) == true)
    }

    @Test func localWineDiscoveryReadsCanonicalAppMetadataAndArchitecture() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "boreal-local-discovery-\(UUID().uuidString)")
        let applications = root.appending(path: "Applications", directoryHint: .isDirectory)
        let app = applications.appending(path: "Wine Discovery.app", directoryHint: .isDirectory)
        let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
        let bin = contents.appending(path: "Resources/wine/bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for name in ["wine", "wineserver", "wineboot"] {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: bin.appending(path: name))
        }
        // Standard Wine ships its own d3d12.dll. Its presence does not mean
        // the app contains Apple's D3DMetal / Game Porting Toolkit runtime.
        let wineD3D12 = contents.appending(path: "Resources/wine/lib/wine/x86_64-windows", directoryHint: .isDirectory)
        let wineI386 = contents.appending(path: "Resources/wine/lib/wine/i386-windows", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: wineD3D12, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: wineI386, withIntermediateDirectories: true)
        try Data().write(to: wineD3D12.appending(path: "d3d12.dll"))
        try Data().write(to: wineD3D12.appending(path: "wow64cpu.dll"))
        try Data().write(to: wineI386.appending(path: "ntdll.dll"))
        let info: [String: Any] = [
            "CFBundleName": "Wine Discovery",
            "CFBundleShortVersionString": "11.16",
            "LSMinimumSystemVersion": "15.0"
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        let manager = RuntimeManager(
            applicationSupportURL: root.appending(path: "support"),
            catalog: StaticCatalog(runtimes: []),
            processExecutor: SystemProcessExecutor(),
            requirementChecker: SatisfiedRequirements(),
            localApplicationRoots: [applications]
        )

        let candidates = await manager.localRuntimeCandidates()
        let candidate = try #require(candidates.first)
        #expect(candidates.count == 1)
        #expect(candidate.displayName == "Wine Discovery")
        #expect(candidate.wineVersion == "11.16")
        #expect(candidate.architecture == .arm64)
        #expect(candidate.engine == .wine)
        #expect(candidate.features.wow64)
        #expect(candidate.appURL.resolvingSymlinksInPath() == app.resolvingSymlinksInPath())
    }

    @Test func localGPTKDiscoverySupportsBundledWine64WithoutNativeWineboot() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "boreal-gptk-discovery-\(UUID().uuidString)")
        let applications = root.appending(path: "Applications", directoryHint: .isDirectory)
        let app = applications.appending(path: "Game Porting Toolkit.app", directoryHint: .isDirectory)
        let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
        let bin = contents.appending(path: "Resources/wine/bin", directoryHint: .isDirectory)
        let d3dMetal = contents.appending(path: "Resources/wine/lib/external/D3DMetal.framework/Versions/A", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: d3dMetal, withIntermediateDirectories: true)
        for name in ["wine64", "wineserver"] {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: bin.appending(path: name))
        }
        try Data().write(to: d3dMetal.appending(path: "D3DMetal"))
        let info: [String: Any] = [
            "CFBundleName": "Game Porting Toolkit",
            "CFBundleShortVersionString": "3.0-2",
            "LSMinimumSystemVersion": "14.0"
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        let manager = RuntimeManager(
            applicationSupportURL: root.appending(path: "support"),
            catalog: StaticCatalog(runtimes: []),
            processExecutor: SystemProcessExecutor(),
            requirementChecker: SatisfiedRequirements(),
            localApplicationRoots: [applications]
        )

        let candidate = try #require(await manager.localRuntimeCandidates().first)
        #expect(candidate.displayName == "Game Porting Toolkit")
        #expect(candidate.wineVersion == "3.0-2")
        #expect(candidate.engine == .gamePortingToolkit)
        #expect(candidate.features.d3dmetal)
        #expect(!candidate.features.wow64)
        #expect(candidate.layout.wineExecutable.hasSuffix("/wine64"))
        #expect(candidate.layout.wineBootExecutable == "Support/wineboot")

        let selectedManager = RuntimeManager(
            applicationSupportURL: root.appending(path: "selected-support"),
            catalog: StaticCatalog(runtimes: []),
            processExecutor: SystemProcessExecutor(),
            requirementChecker: SatisfiedRequirements(),
            localApplicationRoots: []
        )
        let manuallySelected = try await selectedManager.localRuntimeCandidate(at: app)
        #expect(manuallySelected.id == candidate.id)
        #expect(manuallySelected.engine == .gamePortingToolkit)
        #expect(manuallySelected.features.d3dmetal)
    }

    @Test func installedLocalRuntimeRefreshesStaleWoW64MetadataFromSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "boreal-local-runtime-refresh-\(UUID().uuidString)")
        let support = root.appending(path: "support", directoryHint: .isDirectory)
        let runtimeRoot = support.appending(path: "Runtimes/local-wine", directoryHint: .isDirectory)
        let copiedWineRoot = runtimeRoot.appending(path: "Runtime/Wine.app/Contents/Resources/wine", directoryHint: .isDirectory)
        let i386Windows = copiedWineRoot.appending(path: "lib/wine/i386-windows", directoryHint: .isDirectory)
        let x64Windows = copiedWineRoot.appending(path: "lib/wine/x86_64-windows", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: i386Windows, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: x64Windows, withIntermediateDirectories: true)
        try Data().write(to: i386Windows.appending(path: "ntdll.dll"))
        try Data().write(to: x64Windows.appending(path: "wow64cpu.dll"))

        let stale = InstalledRuntime(
            id: "local-wine",
            displayName: "Wine Devel (Local Snapshot)",
            wineVersion: "11.16",
            rootURL: runtimeRoot,
            wineExecutable: copiedWineRoot.appending(path: "bin/wine"),
            wineServerExecutable: copiedWineRoot.appending(path: "bin/wineserver"),
            wineBootExecutable: copiedWineRoot.appending(path: "bin/wineboot"),
            architecture: .x86_64,
            requirements: [],
            origin: .localImport,
            engine: .wine,
            features: RuntimeFeatures(wow64: false, wineMono: false, wineGecko: false, d3dmetal: false, dxmt: false)
        )
        try JSONEncoder().encode(stale).write(to: runtimeRoot.appending(path: "installed-runtime.json"))

        let manager = RuntimeManager(
            applicationSupportURL: support,
            catalog: StaticCatalog(runtimes: []),
            processExecutor: SystemProcessExecutor(),
            requirementChecker: SatisfiedRequirements(),
            localApplicationRoots: []
        )

        let installed = try #require(try await manager.installedRuntimes().first)
        #expect(installed.features?.wow64 == true)
    }

    @Test func providerLaunchPlanCannotOverrideManagedPrefixOrRuntimePath() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "boreal-launch-plan-\(UUID().uuidString)")
        let runtimeBin = root.appending(path: "runtime/bin", directoryHint: .isDirectory)
        let workingDirectory = root.appending(path: "game", directoryHint: .isDirectory)
        let logs = root.appending(path: "environment/logs", directoryHint: .isDirectory)
        let prefix = root.appending(path: "environment/prefix", directoryHint: .isDirectory)
        let capture = root.appending(path: "captured.txt")
        try FileManager.default.createDirectory(at: runtimeBin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        let wine = runtimeBin.appending(path: "wine")
        try executable("#!/bin/sh\nprintf '%s\\n' \"$WINEPREFIX\" \"$PATH\" \"$EPIC_ENV\" \"${WINEARCH-unset}\" \"$PWD\" \"$@\" > \"\(capture.path)\"\n", at: wine)
        let game = workingDirectory.appending(path: "Game.exe")
        try Data().write(to: game)
        let runtime = InstalledRuntime(
            id: "runtime",
            displayName: "Runtime",
            wineVersion: "test",
            rootURL: root.appending(path: "runtime"),
            wineExecutable: wine,
            wineServerExecutable: runtimeBin.appending(path: "wineserver"),
            wineBootExecutable: runtimeBin.appending(path: "wineboot"),
            architecture: .arm64,
            requirements: [],
            features: RuntimeFeatures(wow64: true, wineMono: false, wineGecko: false, d3dmetal: false, dxmt: false)
        )
        let environment = ManagedBorealEnvironment(
            id: UUID(),
            configuration: EnvironmentConfiguration(name: "Game"),
            runtimeID: runtime.id,
            rootURL: root.appending(path: "environment"),
            prefixURL: prefix,
            logsURL: logs,
            state: .ready
        )
        let plan = WindowsLaunchPlan(
            executable: game,
            arguments: ["-windowed"],
            environment: ["WINEPREFIX": "/unsafe", "PATH": "/unsafe", "WINEARCH": "win32", "EPIC_ENV": "preserved"],
            workingDirectory: workingDirectory
        )
        let runner = WindowsProcessRunner(processExecutor: SystemProcessExecutor())
        let session = try await runner.run(plan: plan, environment: environment, runtime: runtime)
        let result = try await runner.waitForExit(session)
        #expect(result.exitCode == 0)
        let lines = try String(contentsOf: capture, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lines[0] == prefix.path)
        #expect(lines[1].hasPrefix(runtimeBin.path + ":"))
        #expect(lines[2] == "preserved")
        #expect(lines[3] == "unset")
        #expect(URL(fileURLWithPath: lines[4]).resolvingSymlinksInPath() == workingDirectory.resolvingSymlinksInPath())
        // Wine receives the Windows path of a game stored outside drive_c.
        #expect(lines[5] == "Z:" + game.path.replacingOccurrences(of: "/", with: "\\"))
        #expect(lines[6] == "-windowed")
    }

    @Test func overlayCompatibleFullscreenWrapsEveryRendererLaunchInWineDesktop() {
        let environmentID = UUID(uuidString: "00000000-0000-0000-0000-000000000042")!
        let executable = URL(fileURLWithPath: "/Games/Darksiders II/Darksiders2.exe")
        let plan = WindowsLaunchPlan(
            executable: executable,
            arguments: ["-dx11"],
            environment: ["WINEDLLOVERRIDES": "d3d11=n,b"],
            workingDirectory: executable.deletingLastPathComponent(),
            overlayCompatibleFullscreen: true
        )

        let prefixURL = URL(fileURLWithPath: "/Boreal/Environments/test/prefix", isDirectory: true)
        let arguments = WineLaunchArguments.make(
            for: plan,
            environmentID: environmentID,
            displayWidth: 2560,
            displayHeight: 1440,
            prefixURL: prefixURL
        )

        #expect(arguments == [
            "explorer",
            "/desktop=Boreal-000000,2560x1440",
            "Z:\\Games\\Darksiders II\\Darksiders2.exe",
            "-dx11",
        ])
        #expect(plan.environment["WINEDLLOVERRIDES"] == "d3d11=n,b")

        let inPrefixExecutable = prefixURL.appending(path: "drive_c/Games/Darksiders2.exe")
        let inPrefixPlan = WindowsLaunchPlan(
            executable: inPrefixExecutable,
            arguments: [],
            environment: [:],
            workingDirectory: inPrefixExecutable.deletingLastPathComponent(),
            overlayCompatibleFullscreen: true
        )
        #expect(WineLaunchArguments.make(
            for: inPrefixPlan,
            environmentID: environmentID,
            displayWidth: 1280,
            displayHeight: 720,
            prefixURL: prefixURL
        )[2] == "C:\\Games\\Darksiders2.exe")
    }

    @Test func libraryProjectionSearchesMetadataAndCombinesFilterCategories() {
        let steam = StoreLibraryGame(
            provider: .steam,
            externalID: "10",
            name: "Żółta Przygoda",
            developer: "North Studio",
            playtimeMinutes: 180,
            lastPlayed: .now,
            isInstalled: true,
            compatibility: CommunityCompatibility(
                source: .protonDB,
                tier: .gold,
                reportCount: 12,
                fetchedAt: .now
            )
        )
        let epic = StoreLibraryGame(provider: .epic, externalID: "20", name: "Cloud Quest", isInstalled: false)
        let native = StoreLibraryGame(
            provider: .gog,
            externalID: "30",
            name: "Mac Native",
            supportsNativeMacOS: true,
            isInstalled: false
        )
        let installation = GameInstallation(
            gameID: steam.id,
            storeReference: steam.storeReference,
            location: .external(path: "/Games/Zolta"),
            platform: .windows
        )
        let items = LibraryProjector.makeItems(
            applications: [], storeGames: [epic, native, steam], installations: [installation]
        )

        let result = LibraryProjector.project(
            items,
            searchText: "zolta north",
            sources: [.steam],
            availability: [.installed],
            compatibility: [.good],
            sort: .nameAscending
        )

        #expect(result.map(\.name) == ["Żółta Przygoda"])

        let producerFiltered = LibraryProjector.project(
            items,
            searchText: "",
            sources: [],
            availability: [],
            compatibility: [],
            sort: .nameAscending,
            producer: "North Studio"
        )
        #expect(producerFiltered.map(\.name) == ["Żółta Przygoda"])

        let nativeFiltered = LibraryProjector.project(
            items,
            searchText: "",
            sources: [],
            availability: [],
            compatibility: [.nativeMacOS],
            sort: .nameAscending
        )
        #expect(nativeFiltered.map(\.name) == ["Mac Native"])
        #expect(LibraryProjector.compatibilityFilter(nativeFiltered[0]) == .nativeMacOS)
    }

    @Test func libraryProjectionKeepsStoreMetadataForGameLinkedToApplication() throws {
        let executable = FileManager.default.temporaryDirectory.appending(path: "bioshock-\(UUID().uuidString).exe")
        try Data().write(to: executable)
        defer { try? FileManager.default.removeItem(at: executable) }
        let application = WindowsApplication(
            name: "BioShock",
            publisher: "2K",
            executablePath: executable.path,
            installerPath: "/tmp/bioshock-installer.exe",
            environmentID: UUID(),
            storeProvider: .steam,
            storeExternalID: "7670"
        )
        let storeGame = StoreLibraryGame(
            provider: .steam,
            externalID: "7670",
            name: "BioShock",
            developer: "2K Boston",
            summary: "A store description",
            portraitImageURL: "https://example.com/bioshock-cover.jpg",
            backgroundImageURL: "https://example.com/bioshock-background.jpg"
        )

        let installation = GameInstallation(
            gameID: storeGame.id,
            storeReference: storeGame.storeReference,
            location: .external(path: executable.deletingLastPathComponent().path),
            platform: .windows,
            preparationState: .ready
        )
        let items = LibraryProjector.makeItems(
            applications: [application], storeGames: [storeGame], installations: [installation]
        )

        #expect(items.count == 1)
        #expect(items.first?.name == "BioShock")
        #expect(items.first?.id == .storeGame(storeGame.id))
        #expect(items.first?.readyToPlay == true)
        guard case .storeGame(let projectedGame) = items.first?.kind else {
            Issue.record("A linked store game must remain the canonical library item")
            return
        }
        #expect(projectedGame.summary == "A store description")
        #expect(projectedGame.portraitImageURL == "https://example.com/bioshock-cover.jpg")
        #expect(projectedGame.backgroundImageURL == "https://example.com/bioshock-background.jpg")
    }

    @Test func metadataOnlyStoreLinkRemainsCustomInstalled() throws {
        let application = WindowsApplication(
            name: "Darksiders II Deathinitive Edition",
            publisher: "Gunfire Games",
            executablePath: "/tmp/Darksiders2.exe",
            installerPath: "/tmp/setup.exe",
            environmentID: UUID(),
            storeProvider: .steam,
            storeExternalID: "388410",
            storeMetadataOnly: true
        )
        let storeGame = StoreLibraryGame(
            provider: .steam,
            externalID: "388410",
            name: "Darksiders II Deathinitive Edition"
        )

        let item = try #require(LibraryProjector.makeItems(
            applications: [application],
            storeGames: [storeGame]
        ).first)

        #expect(item.source == .boreal)
        #expect(item.id == .storeGame(storeGame.id))
        #expect(!application.usesSharedSteamEnvironment)
    }

    @Test func libraryProjectionIgnoresUnavailableLinkedApplicationForStoreState() {
        let application = WindowsApplication(
            name: "Not Downloaded",
            publisher: "Publisher",
            executablePath: "/tmp/missing-game.exe",
            installerPath: "/tmp/missing-installer.exe",
            environmentID: UUID(),
            status: .unavailable,
            storeProvider: .gog,
            storeExternalID: "not-downloaded"
        )
        let storeGame = StoreLibraryGame(
            provider: .gog,
            externalID: "not-downloaded",
            name: "Not Downloaded",
            isInstalled: false
        )

        let item = LibraryProjector.makeItems(applications: [application], storeGames: [storeGame]).first

        #expect(item?.running == false)
        #expect(item?.installed == false)
        #expect(item?.readyToPlay == false)
        #expect(item?.needsAttention == false)
        #expect(item?.statusText == "Available")
    }

    @Test func libraryProjectionKeepsLinkedApplicationWhenStoreMetadataIsUnavailable() {
        let application = WindowsApplication(
            name: "Orphaned Store Game",
            publisher: "Publisher",
            executablePath: "/tmp/orphan.exe",
            installerPath: "/tmp/orphan-installer.exe",
            environmentID: UUID(),
            storeProvider: .gog,
            storeExternalID: "missing"
        )

        let items = LibraryProjector.makeItems(applications: [application], storeGames: [])

        #expect(items.count == 1)
        #expect(items.first?.id == .application(application.id))
    }

    @Test func libraryProjectionSortsMissingActivityLastAndRecognizesAttention() {
        let environmentID = UUID()
        let healthy = WindowsApplication(
            name: "Later",
            publisher: "Boreal",
            executablePath: "/tmp/later.exe",
            installerPath: "/tmp/later-installer.exe",
            environmentID: environmentID,
            status: .ready,
            lastOpened: .now
        )
        let attention = WindowsApplication(
            name: "Attention",
            publisher: "Boreal",
            executablePath: "/tmp/attention.exe",
            installerPath: "/tmp/attention-installer.exe",
            environmentID: environmentID,
            status: .needsAttention
        )
        let items = LibraryProjector.makeItems(applications: [attention, healthy], storeGames: [])

        let sorted = LibraryProjector.project(
            items,
            searchText: "",
            sources: [],
            availability: [],
            compatibility: [],
            sort: .lastUsed
        )
        let filtered = LibraryProjector.project(
            items,
            searchText: "needs attention",
            sources: [],
            availability: [.needsAttention],
            compatibility: [],
            sort: .nameAscending
        )

        #expect(sorted.map(\.name) == ["Later", "Attention"])
        #expect(filtered.map(\.name) == ["Attention"])
    }

    private func executable(_ contents: String, at url: URL) throws {
        try Data(contents.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func testRuntime(at root: URL, supportsWoW64: Bool = false, wineboot: String) throws -> InstalledRuntime {
        let bin = root.appending(path: "runtime/bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let wine = bin.appending(path: "wine")
        let wineserver = bin.appending(path: "wineserver")
        let boot = bin.appending(path: "wineboot")
        try executable("#!/bin/sh\nexit 0\n", at: wine)
        try executable("#!/bin/sh\nexit 0\n", at: wineserver)
        try executable(wineboot, at: boot)
        return InstalledRuntime(
            id: "test-runtime-\(UUID().uuidString)",
            displayName: "Test Runtime",
            wineVersion: "test",
            rootURL: root.appending(path: "runtime"),
            wineExecutable: wine,
            wineServerExecutable: wineserver,
            wineBootExecutable: boot,
            architecture: .x86_64,
            requirements: [],
            features: RuntimeFeatures(
                wow64: supportsWoW64,
                wineMono: false,
                wineGecko: false,
                d3dmetal: false,
                dxmt: false,
                esync: true,
                msync: true,
                fullscreenFSR: true,
                wineBusControllerMapping: true
            )
        )
    }

    private func syntheticPE(optionalHeaderMagic: UInt16) -> Data {
        var bytes = Data(repeating: 0, count: 0x80 + 26)
        bytes[0] = 0x4D
        bytes[1] = 0x5A
        bytes[60] = 0x80
        bytes[0x80] = 0x50
        bytes[0x81] = 0x45
        bytes[0x98] = UInt8(optionalHeaderMagic & 0xFF)
        bytes[0x99] = UInt8(optionalHeaderMagic >> 8)
        return bytes
    }
}

nonisolated private struct StaticCatalog: RuntimeCatalogLoading {
    let runtimes: [BorealRuntime]
    func loadCatalog() async throws -> [BorealRuntime] { runtimes }
}

nonisolated private struct SatisfiedRequirements: RuntimeRequirementChecking {
    func isSatisfied(_ requirement: RuntimeRequirement) async -> Bool { true }
}
