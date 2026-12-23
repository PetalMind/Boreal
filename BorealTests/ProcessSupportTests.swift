import Foundation
import Testing
@testable import Boreal

struct ProcessSupportTests {
    // MARK: Secrets

    @Test(arguments: [
        "Authorization: Bearer SECRETVALUE",
        "authorization=SECRETVALUE",
        "curl -H 'Authorization: Basic SECRETVALUE' https://example.com",
        #"{"access_token": "SECRETVALUE", "expires_in": 3600}"#,
        #"{"refresh_token":"SECRETVALUE"}"#,
        "{'id_token': 'SECRETVALUE'}",
        "legendary auth --code SECRETVALUE",
        "helper --token=SECRETVALUE --verbose",
        "https://embed.gog.com/on_login_success?origin=client&code=SECRETVALUE",
        "https://example.com/?code=SECRETVALUE&state=1",
        "client_secret=SECRETVALUE&grant_type=refresh_token",
        "sid: 0123456789abcdefSECRETVALUE",
        "epic_access_token=SECRETVALUE",
    ])
    func redactsCredentials(_ text: String) {
        let redacted = SecretRedactor.redact(text)
        #expect(!redacted.contains("SECRETVALUE"), "\(redacted)")
        #expect(redacted.contains("<redacted>"))
    }

    @Test(arguments: [
        "Process finished with exit code: 5",
        "Error Domain=NSCocoaErrorDomain Code=260",
        "HTTP status code=404 for https://example.com/builds",
        "Progress: 37.5 100/200, Running for 00:01, ETA: 00:02",
        "The authorization code was rejected.",
    ])
    func keepsDiagnosticsReadable(_ text: String) {
        #expect(SecretRedactor.redact(text) == text)
    }

    // MARK: Progress

    @Test func progressSurvivesChunksThatSplitCharactersAndLines() {
        let accumulator = StoreProgressAccumulator(provider: "GOG")
        let bytes = Array("Pobieranie „Żółta gra”\nProgress: 25.00 50/200\nProgress: 50.00 100/200\nProgress: 75".utf8)
        var latest: StoreGameOperationProgress?
        for byte in bytes {
            latest = accumulator.update(from: Data([byte])) ?? latest
        }
        #expect(latest?.fractionCompleted == 0.5)
        #expect(latest?.transferredBytes == 100)
    }

    // MARK: Tools

    @Test func toolOutputLargerThanThePipeBufferDoesNotDeadlock() throws {
        let output = try ToolProcess.run(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "i=0; while [ $i -lt 5000 ]; do echo 'a line that is about sixty characters long, more or less ..'; i=$((i+1)); done; exit 3"]
        )
        #expect(output.exitCode == 3)
        #expect(output.data.count > 256 * 1_024)
    }

    @Test func standardInputLargerThanThePipeBufferReachesTheTool() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data(repeating: 0x61, count: 512 * 1_024)
        let executor = SystemProcessExecutor()
        let receipt = try await executor.launch(ProcessLaunchRequest(
            executable: URL(fileURLWithPath: "/bin/cat"),
            arguments: [],
            environment: [:],
            currentDirectory: root,
            standardInput: payload,
            stdoutLog: root.appending(path: "out.log"),
            stderrLog: root.appending(path: "err.log")
        ))
        #expect(try await executor.waitForExit(receipt.id).exitCode == 0)
        #expect(try Data(contentsOf: root.appending(path: "out.log")) == payload)
    }

    @Test func fileEntryKindDistinguishesMissingFilesAndLinks() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "file")
        let link = root.appending(path: "dangling")
        try Data().write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appending(path: "nowhere"))
        #expect(try FileEntryKind.inspect(root) == .directory)
        #expect(try FileEntryKind.inspect(file) == .regularFile)
        #expect(try FileEntryKind.inspect(link) == .symbolicLink)
        #expect(try FileEntryKind.inspect(root.appending(path: "nowhere")) == .missing)
        #expect(try FileEntryKind.inspect(file.appending(path: "child")) == .missing)
    }

    @Test func dependencyNamesMatchRegardlessOfLinkerCase() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appending(path: "Game.exe")
        try PEFixture.data(imports: ["MSVCP140.dll", "PhysXLoader.dll", "XINPUT1_3.dll"]).write(to: executable)
        let resolved = RuntimeDependencyResolver.resolve(executableURL: executable)
        #expect(resolved[.vc2015To2022]?.0 == .required)
        #expect(resolved[.physX]?.0 == .required)
        #expect(resolved[.xinput]?.0 == .required)
        #expect(resolved[.openAL]?.0 == .optional)
    }

    // MARK: Steam process groups

    @Test func processGroupOutlivesTheEvidenceTimeoutAndSingleMisses() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let game = "  42 C:\\Games\\Game.exe -windowed"
        // Nil stands for an unreadable process list.
        let readings = ProcessReadings([nil, ""] + Array(repeating: game, count: 40) + ["", game, nil, nil, nil, nil, game, "", "", ""])
        let runner = WindowsProcessRunner(
            processExecutor: SystemProcessExecutor(),
            processGroupPolling: ProcessGroupPolling(
                interval: .milliseconds(10), evidenceTimeout: .milliseconds(200), missesConfirmingExit: 3
            ),
            processListing: { await readings.next() }
        )
        try await runner.waitForProcessGroupEnd(
            session: session(root: root), environment: environment(root: root), runtime: TestRuntime.make(root: root)
        )
        #expect(await readings.remaining == 0)
    }

    @Test func processGroupWithoutEvidenceEndsAfterTheTimeout() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let runner = WindowsProcessRunner(
            processExecutor: SystemProcessExecutor(),
            processGroupPolling: ProcessGroupPolling(interval: .milliseconds(5), evidenceTimeout: .milliseconds(50)),
            processListing: { "" }
        )
        try await runner.waitForProcessGroupEnd(
            session: session(root: root), environment: environment(root: root), runtime: TestRuntime.make(root: root)
        )
    }

    private func session(root: URL) -> WindowsProcessSession {
        WindowsProcessSession(
            id: UUID(), environmentID: UUID(), launcherPID: 0, startedAt: .now,
            stdoutLog: root.appending(path: "out.log"), stderrLog: root.appending(path: "err.log"),
            sessionScope: .processGroup, processExecutableName: "Game.exe"
        )
    }

    private func environment(root: URL) -> ManagedBorealEnvironment {
        ManagedBorealEnvironment(
            id: UUID(), configuration: EnvironmentConfiguration(name: "Test"), runtimeID: "test",
            rootURL: root, prefixURL: root.appending(path: "prefix"), logsURL: root.appending(path: "Logs"), state: .ready
        )
    }

    private func temporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "boreal-process-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}

private actor ProcessReadings {
    private var values: [String?]
    init(_ values: [String?]) { self.values = values }
    var remaining: Int { values.count }
    func next() -> String? { values.isEmpty ? "" : values.removeFirst() }
}
