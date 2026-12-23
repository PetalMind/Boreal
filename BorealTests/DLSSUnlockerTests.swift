import Foundation
import Testing
@testable import Boreal

struct DLSSUnlockerTests {
    @Test func installsIntoACleanGameFolderAndRemovesEverythingAgain() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try await GameLaunchCompatibility.installDLSSUnlocker(from: fixture.archive, nextTo: fixture.game) { _ in }
        #expect(try fixture.contents("winmm.dll") == "new winmm.dll")
        try await GameLaunchCompatibility.uninstallDLSSUnlocker(nextTo: fixture.game) { _ in }
        #expect(try fixture.listing() == ["Game.exe"])
    }

    @Test func uninstallRestoresTheOriginalFiles() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("original", to: "winmm.dll")
        try await GameLaunchCompatibility.installDLSSUnlocker(from: fixture.archive, nextTo: fixture.game) { _ in }
        #expect(try fixture.contents("winmm.dll") == "new winmm.dll")
        try await GameLaunchCompatibility.uninstallDLSSUnlocker(nextTo: fixture.game) { _ in }
        #expect(try fixture.contents("winmm.dll") == "original")
        #expect(try fixture.listing() == ["Game.exe", "winmm.dll"])
    }

    @Test func failedInstallationNeverRemovesFilesItDidNotBackUp() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        // nvngx.dll is inspected first and rejected, before winmm.dll has a backup.
        try FileManager.default.createDirectory(at: fixture.directory.appending(path: "nvngx.dll"), withIntermediateDirectories: false)
        try fixture.write("original", to: "winmm.dll")
        await #expect(throws: GameLaunchCompatibilityError.self) {
            try await GameLaunchCompatibility.installDLSSUnlocker(from: fixture.archive, nextTo: fixture.game) { _ in }
        }
        #expect(try fixture.contents("winmm.dll") == "original")
        #expect(try fixture.listing() == ["Game.exe", "nvngx.dll", "winmm.dll"])
    }

    @Test func failedRegistryImportRollsBack() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("original", to: "nvngx.dll")
        await #expect(throws: CocoaError.self) {
            try await GameLaunchCompatibility.installDLSSUnlocker(from: fixture.archive, nextTo: fixture.game) { _ in
                throw CocoaError(.featureUnsupported)
            }
        }
        #expect(try fixture.contents("nvngx.dll") == "original")
        #expect(try fixture.listing() == ["Game.exe", "nvngx.dll"])
    }

    private struct Fixture {
        let root: URL
        let directory: URL
        var game: URL { directory.appending(path: "Game.exe") }
        var archive: URL { root.appending(path: "unlocker.zip") }

        init() throws {
            root = FileManager.default.temporaryDirectory.appending(path: "boreal-dlss-\(UUID().uuidString)", directoryHint: .isDirectory)
            directory = root.appending(path: "Game", directoryHint: .isDirectory)
            let payload = root.appending(path: "payload", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
            try write("game", to: "Game.exe")
            let names = ["nvngx.dll", "nvngx.ini", "winmm.dll", "EnableSignatureOverride.reg", "DisableSignatureOverride.reg"]
            for name in names { try Data("new \(name)".utf8).write(to: payload.appending(path: name)) }
            let zip = try ToolProcess.run(
                URL(fileURLWithPath: "/usr/bin/zip"),
                arguments: ["-q", "-j", archive.path] + names.map { payload.appending(path: $0).path }
            )
            try #require(zip.exitCode == 0)
        }

        func write(_ text: String, to name: String) throws { try Data(text.utf8).write(to: directory.appending(path: name)) }
        func contents(_ name: String) throws -> String { try String(contentsOf: directory.appending(path: name), encoding: .utf8) }
        func listing() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() }
        func remove() { try? FileManager.default.removeItem(at: root) }
    }
}
