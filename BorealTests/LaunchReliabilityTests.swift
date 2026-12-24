import Foundation
import Testing
@testable import Boreal

struct DependencyDetectionTests {
    @Test func unityManagedLibrariesDoNotRequireDotNet() throws {
        let root = try temporaryDirectory("unity")
        defer { try? FileManager.default.removeItem(at: root) }
        let managed = root.appending(path: "Game_Data/Managed", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: managed, withIntermediateDirectories: true)
        let game = root.appending(path: "Game.exe")
        try PEFixture.data(imports: ["UnityPlayer.dll"]).write(to: game)
        try managedAssembly(imports: ["mscoree.dll"]).write(to: managed.appending(path: "Assembly-CSharp.dll"))
        try managedAssembly(imports: ["mscoree.dll"]).write(to: root.appending(path: "ModdingTool.exe"))

        let analysis = ExecutableCompatibilityAnalyzer.analyze(root: root, applicationName: "Game", knownPrimary: game)

        #expect(!AutomaticRuntimeDependencyDetection.requiredDependencies(in: analysis).contains(.dotNetFramework))
    }

    @Test func managedGameRequiresDotNet() throws {
        let root = try temporaryDirectory("managed-game")
        defer { try? FileManager.default.removeItem(at: root) }
        let game = root.appending(path: "Game.exe")
        try managedAssembly(imports: ["mscoree.dll"]).write(to: game)

        let analysis = ExecutableCompatibilityAnalyzer.analyze(root: root, applicationName: "Game", knownPrimary: game)

        #expect(AutomaticRuntimeDependencyDetection.requiredDependencies(in: analysis).contains(.dotNetFramework))
    }

    @Test func nativeProgramNamingTheDotNetLoaderDoesNotRequireDotNet() throws {
        let root = try temporaryDirectory("native")
        defer { try? FileManager.default.removeItem(at: root) }
        let game = root.appending(path: "Game.exe")
        try (PEFixture.data() + Data("mscoree.dll".utf8)).write(to: game)

        #expect(RuntimeDependencyResolver.resolve(executableURL: game)[.dotNetFramework]?.0 == .optional)
    }

    @Test func gamesWithTheirOwnXNADoNotRequireMicrosofts() throws {
        let root = try temporaryDirectory("fna")
        defer { try? FileManager.default.removeItem(at: root) }
        let game = root.appending(path: "Game.exe")
        try (PEFixture.data() + Data("Microsoft.Xna.Framework".utf8)).write(to: game)
        #expect(RuntimeDependencyResolver.resolve(executableURL: game)[.xna]?.0 == .required)

        try PEFixture.data().write(to: root.appending(path: "FNA.dll"))
        #expect(RuntimeDependencyResolver.resolve(executableURL: game)[.xna]?.0 == .optional)
    }

    @Test func outdatedFrameworkRequirementsAreForgottenUnlessTheyAreInUse() {
        func retained(
            detected: Set<RuntimeDependency> = [], selected: Set<RuntimeDependency> = [], installed: Set<RuntimeDependency> = []
        ) -> Set<RuntimeDependency> {
            AutomaticRuntimeDependencyDetection.retained(
                [.dotNetFramework, .physX], detected: detected, selected: selected, installed: installed
            )
        }
        #expect(retained() == [.physX])
        #expect(retained(detected: [.dotNetFramework]) == [.dotNetFramework, .physX])
        #expect(retained(selected: [.dotNetFramework]) == [.dotNetFramework, .physX])
        #expect(retained(installed: [.dotNetFramework]) == [.dotNetFramework, .physX])
    }

    private func managedAssembly(imports: [String]) -> Data {
        var data = PEFixture.data(imports: imports)
        // PE32+ data directory 14 (CLR header): address, then size.
        let directory = 0x80 + 24 + 112 + 14 * 8
        data[directory + 1] = 0x20
        data[directory + 4] = 0x48
        return data
    }
}

struct LaunchFailureAnalyzerTests {
    @Test(arguments: [
        ("err:module:import_dll reached end, network unreachable", LaunchFailureCategory.runtimeFailure),
        ("fixme:font: each face loaded", .runtimeFailure),
        ("downloads loaded\nshader cache not found\nfixme:xinput1_4.dll stub", .runtimeFailure),
        ("EAC: launcher refused to start", .antiCheatSuspected),
        ("loading EasyAntiCheat_x64.dll", .antiCheatSuspected),
        ("err:module:import_dll Library MSVCP140.dll (which is needed by L\"C:\\\\Game.exe\") not found", .missingDependency),
        ("err:d3d:wined3d_device_create failed for each adapter", .graphicsInitialization),
        ("wineserver: started\nwine: Unhandled page fault on read access to 0 at address 0000000140001000", .applicationCrash),
        ("wine: Unhandled illegal instruction at address 0000000140001000 (thread 0024), starting debugger...", .applicationCrash),
        ("wine: Call from 00006FFFFFF to unimplemented function d3dcompiler_47.dll.Foo, aborting", .applicationCrash),
        ("wineserver: using server-side synchronization", .runtimeFailure),
        ("wine: could not exec wineserver", .corruptedPrefix)
    ])
    func classifiesByTheLineThatDescribesTheFailure(log: String, category: LaunchFailureCategory) async {
        let diagnosis = await LaunchFailureAnalyzer().analyze(LaunchFailureInput(exitCode: 5, stderr: log))
        #expect(diagnosis.category == category, "\(diagnosis.summary)")
    }

    @Test func missingDependencyNeedsALineThatNamesIt() async {
        let missing = RuntimeDependencyStatus(dependency: .vc2015To2022, state: .missing, detail: nil)
        let diagnosis = await LaunchFailureAnalyzer().analyze(LaunchFailureInput(
            exitCode: 1, stderr: "textures loaded", dependencyStatuses: [missing]
        ))
        #expect(diagnosis.category == .runtimeFailure)
    }

    @Test func aCrashAtTheEndOfALongLogIsFound() async throws {
        let root = try temporaryDirectory("log")
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appending(path: "launch.stderr.log")
        let frames = String(repeating: "0100:trace:fps:Present 60.0 fps\n", count: 60_000)
        try ("first line\n" + frames + "wine: Unhandled page fault on read access to 0 at address 1\n")
            .write(to: log, atomically: true, encoding: .utf8)

        let excerpt = LaunchLogExcerpt.read(log)

        #expect(excerpt.hasPrefix("first line\n"))
        #expect(excerpt.utf8.count < 700_000)
        #expect(excerpt.split(separator: "\n").dropFirst().dropLast().allSatisfy { $0 == "0100:trace:fps:Present 60.0 fps" })
        let diagnosis = await LaunchFailureAnalyzer().analyze(LaunchFailureInput(exitCode: 5, stderr: excerpt))
        #expect(diagnosis.category == .applicationCrash)
    }

    @Test func shortLogsAreReadCompletely() throws {
        let root = try temporaryDirectory("short-log")
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appending(path: "launch.stderr.log")
        try "one\ntwo".write(to: log, atomically: true, encoding: .utf8)
        #expect(LaunchLogExcerpt.read(log) == "one\ntwo")
    }
}

struct LaunchTuningTests {
    @Test func defaultProfileAddsNothing() {
        #expect(LaunchTuning.applying(.default, to: ["A": "B"]) == ["A": "B"])
    }

    @Test func frameRateLimitKeepsTheGameProfilesOwnDXMTOptions() {
        var profile = WineCompatibilityProfile.default
        profile.frameRateLimit = 60
        profile.advertisesAVX = true

        let environment = LaunchTuning.applying(profile, to: ["DXMT_CONFIG": "d3d11.defuseFma=True;"])

        #expect(environment == [
            "ROSETTA_ADVERTISE_AVX": "1",
            "DXVK_FRAME_RATE": "60",
            "VKD3D_FRAME_RATE": "60",
            "DXMT_CONFIG": "d3d11.defuseFma=True;d3d11.preferredMaxFrameRate=60;"
        ])
    }

    @Test func profilesSavedBeforeTheseSettingsStillLoad() throws {
        let old = try JSONDecoder().decode(WineCompatibilityProfile.self, from: Data(#"{"esyncEnabled":false}"#.utf8))
        #expect(!old.advertisesAVX && old.frameRateLimit == nil && !old.esyncEnabled)

        var profile = old
        profile.advertisesAVX = true
        profile.frameRateLimit = 40
        #expect(try JSONDecoder().decode(WineCompatibilityProfile.self, from: JSONEncoder().encode(profile)) == profile)
    }
}

@MainActor
struct DisplaySleepGuardTests {
    @Test func theDisplayStaysAwakeUntilTheLastGameEnds() {
        var begun = 0
        var ended = 0
        let displaySleep = DisplaySleepGuard(begin: { begun += 1; return NSObject() }, end: { _ in ended += 1 })
        let first = UUID()
        let second = UUID()

        displaySleep.hold(for: first)
        displaySleep.hold(for: first)
        displaySleep.hold(for: second)
        displaySleep.release(for: first)
        #expect(displaySleep.isActive && begun == 1 && ended == 0)

        displaySleep.release(for: second)
        displaySleep.release(for: second)
        #expect(!displaySleep.isActive && begun == 1 && ended == 1)

        displaySleep.hold(for: first)
        #expect(displaySleep.isActive && begun == 2)
    }
}

struct WinePrefixRegistryTests {
    @Test func documentSetsAndDeletesValues() {
        let document = WineRegistryDocument.make(
            setting: [.retinaMode: .string("Y"), .wineBus("Enable SDL"): .dword(1), .dllOverride("d3d11"): .string("native,builtin")],
            deleting: [.dllOverride("*d3d11")]
        )
        #expect(document == #"""
        REGEDIT4

        [HKEY_CURRENT_USER\Software\Wine\DllOverrides]
        "*d3d11"=-
        "d3d11"="native,builtin"

        [HKEY_CURRENT_USER\Software\Wine\Mac Driver]
        "RetinaMode"="Y"

        [HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\WineBus]
        "Enable SDL"=dword:00000001

        """#)
    }

    @Test func filesAreReadInWinesOwnFormat() throws {
        let prefix = try temporaryDirectory("registry")
        defer { try? FileManager.default.removeItem(at: prefix) }
        try #"""
        WINE REGISTRY Version 2
        ;; All keys relative to \\User\\S-1-5-21-0-0-0-1000

        #arch=win64

        [Software\\Wine\\DllOverrides] 1700000000
        #time=1da0000000000
        "*d3d11"="native,builtin"
        "dxgi"=str(2):"native"

        [Software\\Wine\\Mac Driver] 1700000000
        "RetinaMode"="Y"
        """#.write(to: prefix.appending(path: "user.reg"), atomically: true, encoding: .utf8)
        try #"""
        WINE REGISTRY Version 2

        [Software\\Microsoft\\Windows NT\\CurrentVersion] 1700000000
        "CurrentBuildNumber"="19045"

        [System\\ControlSet001\\Services\\winebus] 1700000000
        "Enable SDL"=dword:00000001

        [System\\ControlSet001\\Services\\winebus\\Other] 1700000000
        "Map Controllers"=dword:00000001
        """#.write(to: prefix.appending(path: "system.reg"), atomically: true, encoding: .utf8)
        let files = WineRegistryFiles(prefixURL: prefix)

        #expect(files.values(for: [
            .retinaMode, .dllOverride("*d3d11"), .dllOverride("d3d11"), .dllOverride("dxgi"),
            .wineBus("Enable SDL"), .wineBus("Map Controllers")
        ]) == [
            .retinaMode: .string("Y"),
            .dllOverride("*d3d11"): .string("native,builtin"),
            .dllOverride("dxgi"): .other(#"str(2):"native""#),
            .wineBus("Enable SDL"): .dword(1)
        ])
        #expect(files.reports(windowsVersion: "win10"))
        #expect(!files.reports(windowsVersion: "win11"))
    }
}

/// Runs against a stand-in for Wine that keeps a registry and writes it to
/// the prefix the way Wine does.
struct EnvironmentConfigurationTests {
    @Test func anUnchangedEnvironmentStartsNoWineProcess() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        #expect(await fixture.wine.takeCommands().contains { $0.hasPrefix("winecfg /v win11") })

        _ = try await fixture.manager.configure(fixture.environment, runtime: fixture.runtime)

        #expect(await fixture.wine.takeCommands().isEmpty)
    }

    @Test func aChangedSettingIsWrittenInOneImport() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = await fixture.wine.takeCommands()
        var changed = fixture.environment
        changed.configuration.retinaModeEnabled = true

        _ = try await fixture.manager.configure(changed, runtime: fixture.runtime)

        let commands = await fixture.wine.takeCommands()
        #expect(commands.count == 1 && commands.allSatisfy { $0.hasPrefix("regedit /S") }, "\(commands)")
        #expect(fixture.values[.retinaMode] == .string("Y"))
        #expect(fixture.values[.wineBus("Enable SDL")] == .dword(1))
    }

    @Test func aChangeMadeByAnotherProgramIsUndone() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        await fixture.wine.set(.dllOverride("*d3d11"), to: .string("native"), in: fixture.environment.prefixURL)
        _ = await fixture.wine.takeCommands()

        _ = try await fixture.manager.configure(fixture.environment, runtime: fixture.runtime)

        #expect(await !fixture.wine.takeCommands().isEmpty)
        #expect(fixture.values[.dllOverride("*d3d11")] == nil)
    }

    @Test func aDifferentWindowsVersionIsApplied() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = await fixture.wine.takeCommands()
        var changed = fixture.environment
        changed.configuration.windowsVersion = "win7"

        _ = try await fixture.manager.configure(changed, runtime: fixture.runtime)

        #expect(await fixture.wine.takeCommands() == ["winecfg /v win7"])
        #expect(WineRegistryFiles(prefixURL: fixture.environment.prefixURL).reports(windowsVersion: "win7"))
    }

    @Test func anImportedRegistryFileIsFollowedByAFullCheck() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let file = fixture.root.appending(path: "user.reg")
        try "REGEDIT4\n".write(to: file, atomically: true, encoding: .utf8)
        try await fixture.manager.importRegistry(file, in: fixture.environment, runtime: fixture.runtime)
        _ = await fixture.wine.takeCommands()

        _ = try await fixture.manager.configure(fixture.environment, runtime: fixture.runtime)

        #expect(await !fixture.wine.takeCommands().isEmpty)
    }

    @Test func aFailedImportRestoresTheOverridesAndIsRetried() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        await fixture.wine.set(.dllOverride("dxgi"), to: .string("builtin"), in: fixture.environment.prefixURL)
        await fixture.wine.failNextImport()

        await #expect(throws: EnvironmentManagerError.self) {
            _ = try await fixture.manager.configure(fixture.environment, runtime: fixture.runtime)
        }
        #expect(fixture.values[.dllOverride("dxgi")] == .string("builtin"))

        _ = try await fixture.manager.configure(fixture.environment, runtime: fixture.runtime)
        #expect(fixture.values[.dllOverride("dxgi")] == nil)
    }

    private struct Fixture {
        let root: URL
        let wine = FakeWine()
        let runtime: InstalledRuntime
        let manager: EnvironmentManager
        let environment: ManagedBorealEnvironment

        init() async throws {
            root = try temporaryDirectory("configure")
            let bin = root.appending(path: "runtime/bin", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            runtime = InstalledRuntime(
                id: "fake", displayName: "Fake", wineVersion: "11.0",
                rootURL: root.appending(path: "runtime"),
                wineExecutable: bin.appending(path: "wine"),
                wineServerExecutable: bin.appending(path: "wineserver"),
                wineBootExecutable: bin.appending(path: "wineboot"),
                architecture: .x86_64, requirements: [],
                features: RuntimeFeatures(
                    wow64: true, wineMono: false, wineGecko: false, d3dmetal: false, dxmt: false,
                    esync: true, msync: true, fullscreenFSR: true, wineBusControllerMapping: true
                )
            )
            manager = EnvironmentManager(
                applicationSupportURL: root.appending(path: "support"),
                processExecutor: wine,
                prefixInitializationAttempts: 2,
                prefixInitializationInterval: .milliseconds(1)
            )
            let created = try await manager.create(
                configuration: EnvironmentConfiguration(name: "Game", profile: WineCompatibilityProfile(graphicsBackend: .wineD3D)),
                runtime: runtime
            )
            try await manager.initialize(created, runtime: runtime)
            environment = try await manager.load(at: created.rootURL)
        }

        var values: [WineRegistryValueID: WineRegistryData] {
            WineRegistryFiles(prefixURL: environment.prefixURL).values(for: [
                .retinaMode, .wineBus("Enable SDL"), .dllOverride("dxgi"), .dllOverride("*d3d11")
            ])
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }
}

private actor FakeWine: ProcessExecuting {
    private typealias Registry = [String: [String: String]]

    private var commands: [String] = []
    private var results: [UUID: ProcessExecutionResult] = [:]
    private var importFails = false

    func takeCommands() -> [String] {
        defer { commands = [] }
        return commands
    }

    func failNextImport() { importFails = true }

    func set(_ identifier: WineRegistryValueID, to value: WineRegistryData, in prefix: URL) {
        guard case .string(let text) = value else { return }
        var registry = load(prefix)
        registry[identifier.key, default: [:]][identifier.name] = "\"\(text)\""
        store(registry, in: prefix)
    }

    func launch(_ request: ProcessLaunchRequest) async throws -> ProcessLaunchReceipt {
        let prefix = URL(fileURLWithPath: request.environment["WINEPREFIX"] ?? "")
        let arguments = request.arguments
        commands.append(arguments.joined(separator: " "))
        var output = ""
        var exitCode: Int32 = 0
        switch arguments.first {
        case "winecfg":
            let builds = ["win11": "22000", "win10": "19045", "win7": "7601"]
            var registry = load(prefix)
            registry[#"HKEY_LOCAL_MACHINE\Software\Microsoft\Windows NT\CurrentVersion"#, default: [:]]["CurrentBuildNumber"] = "\"\(builds[arguments[2]] ?? "")\""
            store(registry, in: prefix)
        case "regedit":
            if importFails {
                importFails = false
                exitCode = 1
            } else {
                let path = arguments[2].replacingOccurrences(of: "\\", with: "/").replacingOccurrences(of: "C:", with: "drive_c")
                store(applying(try String(contentsOf: prefix.appending(path: path), encoding: .utf8), to: load(prefix)), in: prefix)
            }
        case "reg":
            for (name, value) in load(prefix)[#"HKEY_CURRENT_USER\Software\Wine\DllOverrides"#] ?? [:] {
                output += "    \(name)    REG_SZ    \(value.replacingOccurrences(of: "\"", with: ""))\n"
            }
        default:
            for folder in ["drive_c", "dosdevices"] {
                try FileManager.default.createDirectory(at: prefix.appending(path: folder), withIntermediateDirectories: true)
            }
            store([:], in: prefix)
        }
        try FileManager.default.createDirectory(at: request.stdoutLog.deletingLastPathComponent(), withIntermediateDirectories: true)
        try output.write(to: request.stdoutLog, atomically: true, encoding: .utf8)
        let id = UUID()
        results[id] = ProcessExecutionResult(
            pid: 1, startedAt: .now, terminatedAt: .now, exitCode: exitCode, terminationReason: 1,
            stdoutLog: request.stdoutLog, stderrLog: request.stderrLog
        )
        return ProcessLaunchReceipt(id: id, pid: 1, startedAt: .now, stdoutLog: request.stdoutLog, stderrLog: request.stderrLog)
    }

    func waitForExit(_ id: UUID) async throws -> ProcessExecutionResult { try #require(results[id]) }
    func state(of id: UUID) async throws -> ProcessExecutionState { .terminated(try #require(results[id])) }
    func terminate(_ id: UUID) async throws {}
    func forceTerminate(_ id: UUID) async throws {}

    private func applying(_ document: String, to registry: Registry) -> Registry {
        var result = registry
        var key = ""
        for line in document.split(separator: "\n") {
            if line.hasPrefix("[") {
                key = String(line.dropFirst().dropLast())
            } else if let separator = line.firstIndex(of: "="), line.hasPrefix("\"") {
                let name = String(line[..<separator].dropFirst().dropLast())
                let value = String(line[line.index(after: separator)...])
                result[key, default: [:]][name] = value == "-" ? nil : value
            }
        }
        return result
    }

    private func load(_ prefix: URL) -> Registry {
        (try? JSONDecoder().decode(Registry.self, from: Data(contentsOf: prefix.appending(path: "registry.json")))) ?? [:]
    }

    /// Writes the two registry files like Wine: hives apart, backslashes
    /// doubled and CurrentControlSet under its real name.
    private func store(_ registry: Registry, in prefix: URL) {
        try? JSONEncoder().encode(registry).write(to: prefix.appending(path: "registry.json"))
        for (hive, file) in [(#"HKEY_CURRENT_USER\"#, "user.reg"), (#"HKEY_LOCAL_MACHINE\"#, "system.reg")] {
            var text = "WINE REGISTRY Version 2\n"
            for (key, values) in registry where key.hasPrefix(hive) {
                let path = key.dropFirst(hive.count)
                    .replacingOccurrences(of: "CurrentControlSet", with: "ControlSet001")
                    .replacingOccurrences(of: #"\"#, with: #"\\"#)
                text += "\n[\(path)] 1700000000\n#time=1da0000000000\n"
                for (name, value) in values { text += "\"\(name)\"=\(value)\n" }
            }
            try? text.write(to: prefix.appending(path: file), atomically: true, encoding: .utf8)
        }
    }
}

private func temporaryDirectory(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "boreal-\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
