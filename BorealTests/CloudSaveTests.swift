import CryptoKit
import Foundation
import Testing
@testable import Boreal

struct CloudSaveTests {
    // MARK: Data loss

    @Test func rebuiltEnvironmentNeverDeletesCloudSaves() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        for index in 1...10 { try fixture.write("save \(index)", to: "slot\(index).sav") }
        _ = try await fixture.sync()
        #expect(await fixture.cloud.names.count == 10)

        // The rebuilt prefix has the same path, and the game has just created
        // one new file when the automatic upload runs.
        try fixture.rebuildPrefix()
        try fixture.write("settings", to: "settings.ini")
        let result = try await fixture.sync()

        #expect(result.deletedCount == 0)
        #expect(result.downloadedCount == 10)
        #expect(result.uploadedCount == 1)
        #expect(await fixture.cloud.names.count == 11)
        #expect(try fixture.read("slot7.sav") == "save 7")
    }

    @Test func rebuiltEnvironmentAsksWhenANewSaveOverlapsTheCloud() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("hours of progress", to: "slot1.sav")
        try fixture.write("other", to: "slot2.sav")
        _ = try await fixture.sync()
        try fixture.rebuildPrefix()
        try fixture.write("new game", to: "slot1.sav")
        await fixture.expectConflict()
        #expect(await fixture.cloud.text("slot1.sav") == "hours of progress")
        #expect(try fixture.read("slot1.sav") == "new game")
    }

    @Test func anotherSaveFolderIsNotMergedIntoTheCloud() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("one", to: "slot1.sav")
        _ = try await fixture.sync()
        await #expect(throws: CloudSaveError.self) {
            let other = fixture.prefix.appending(path: "drive_c/other", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            try Data("unrelated".utf8).write(to: other.appending(path: "notes.txt"))
            _ = try await fixture.coordinator.sync(fixture.request(directory: other, windowsPath: "C:\\other"), direction: .automatic)
        }
        #expect(await fixture.cloud.names == ["slot1.sav"])
    }

    @Test func losingMostFilesWithoutReplacementNeedsConfirmation() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        for index in 1...8 { try fixture.write("save \(index)", to: "slot\(index).sav") }
        _ = try await fixture.sync()
        for index in 1...7 { try fixture.delete("slot\(index).sav") }
        await fixture.expectConflict()
        #expect(await fixture.cloud.names.count == 8)
        // The user can still confirm it explicitly.
        _ = try await fixture.sync(.useLocal)
        #expect(await fixture.cloud.names == ["slot8.sav"])
    }

    @Test func anEmptyCloudListingNeverDeletesLocalSaves() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("one", to: "slot1.sav")
        _ = try await fixture.sync()
        await fixture.cloud.removeAll()
        await fixture.expectConflict()
        #expect(try fixture.read("slot1.sav") == "one")
    }

    // MARK: Ordinary synchronization

    @Test func rotatingAutosavesAndSingleDeletionsStaySynchronized() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        for index in 1...3 { try fixture.write("auto \(index)", to: "auto\(index).sav") }
        try fixture.write("manual", to: "manual.sav")
        _ = try await fixture.sync()
        for index in 1...3 {
            try fixture.delete("auto\(index).sav")
            try fixture.write("auto \(index + 3)", to: "auto\(index + 3).sav")
        }
        _ = try await fixture.sync()
        #expect(await fixture.cloud.names == ["auto4.sav", "auto5.sav", "auto6.sav", "manual.sav"])
        try fixture.delete("manual.sav")
        _ = try await fixture.sync()
        #expect(await fixture.cloud.names == ["auto4.sav", "auto5.sav", "auto6.sav"])
    }

    @Test func aFileDeletedOnBothSidesIsNotAConflict() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("one", to: "a.sav")
        try fixture.write("two", to: "b.sav")
        _ = try await fixture.sync()
        try fixture.delete("a.sav")
        await fixture.cloud.remove("a.sav")
        _ = try await fixture.sync()
        #expect(await fixture.cloud.names == ["b.sav"])
    }

    @Test func letterCaseDoesNotCreateSecondSaves() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("one", to: "Save1.sav")
        _ = try await fixture.sync()
        try fixture.delete("Save1.sav")
        try fixture.write("two", to: "save1.SAV")
        let result = try await fixture.sync()
        #expect(result.uploadedCount == 1)
        #expect(await fixture.cloud.names == ["Save1.sav"])
        #expect(await fixture.cloud.text("Save1.sav") == "two")
    }

    @Test func hiddenSavesAreSynchronizedButFinderFilesAreNot() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        await fixture.cloud.put("profile", as: ".profile")
        await fixture.cloud.put("finder", as: ".DS_Store")
        _ = try await fixture.sync()
        #expect(try fixture.read(".profile") == "profile")
        try fixture.write("finder", to: ".DS_Store")
        #expect(try await fixture.sync().uploadedCount == 0)
    }

    // MARK: Interrupted transfers

    @Test func interruptedDownloadLeavesLocalSavesUntouched() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("old a", to: "a.sav")
        try fixture.write("old b", to: "b.sav")
        _ = try await fixture.sync()
        await fixture.cloud.put("new a", as: "a.sav")
        await fixture.cloud.put("new b", as: "b.sav")
        await fixture.cloud.fail(after: 1)
        await #expect(throws: (any Error).self) { try await fixture.sync() }
        #expect(try fixture.read("a.sav") == "old a")
        #expect(try fixture.read("b.sav") == "old b")
        await fixture.cloud.fail(after: nil)
        #expect(try await fixture.sync().downloadedCount == 2)
        #expect(try fixture.read("b.sav") == "new b")
    }

    @Test func interruptedUploadResumesWithoutAConflict() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("old a", to: "a.sav")
        try fixture.write("old b", to: "b.sav")
        _ = try await fixture.sync()
        try fixture.write("new a", to: "a.sav")
        try fixture.write("new b", to: "b.sav")
        await fixture.cloud.fail(after: 1)
        await #expect(throws: (any Error).self) { try await fixture.sync() }
        await fixture.cloud.fail(after: nil)
        #expect(try await fixture.sync().uploadedCount == 1)
        #expect(await fixture.cloud.text("b.sav") == "new b")
    }

    // MARK: Compression

    @Test(arguments: [0, 1, 1_000, 100_000, 5_000_000])
    func highlyCompressibleSavesSurviveARoundTrip(size: Int) throws {
        let payload = Data(repeating: 0x20, count: size)
        #expect(try GOGCloudCompression.gunzip(GOGCloudCompression.gzip(payload)) == payload)
    }

    @Test func truncatedPayloadIsRejected() throws {
        let archive = try GOGCloudCompression.gzip(Data((0..<20_000).map { UInt8(truncatingIfNeeded: $0 * 31) }))
        #expect(throws: (any Error).self) { try GOGCloudCompression.gunzip(archive.dropLast(200)) }
    }
}

private struct Fixture {
    let root: URL
    let cloud = MemoryCloud()
    let coordinator: CloudSaveCoordinator
    var prefix: URL { root.appending(path: "prefix", directoryHint: .isDirectory) }
    var saves: URL { prefix.appending(path: "drive_c/saves", directoryHint: .isDirectory) }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "boreal-cloud-\(UUID().uuidString)", directoryHint: .isDirectory)
        coordinator = CloudSaveCoordinator(applicationSupportURL: root.appending(path: "Support"), provider: cloud)
        try FileManager.default.createDirectory(at: saves, withIntermediateDirectories: true)
    }

    func request(directory: URL? = nil, windowsPath: String = "C:\\saves") -> CloudSaveRequest {
        let directory = directory ?? saves
        return CloudSaveRequest(
            applicationID: UUID(),
            game: StoreLibraryGame(provider: .gog, externalID: "123", name: "Game"),
            localDirectory: directory,
            path: CloudSavePathResolution(windowsPath: windowsPath, resolvedURL: directory, source: .manual),
            location: CloudSaveLocationIdentity(windowsPath: windowsPath, prefixURL: prefix),
            namespace: CloudSaveDefaults.namespace
        )
    }

    func sync(_ direction: CloudSaveSyncDirection = .automatic) async throws -> CloudSaveSyncResult {
        try await coordinator.sync(request(), direction: direction)
    }

    func expectConflict() async {
        do {
            _ = try await sync()
            Issue.record("Expected a conflict")
        } catch CloudSaveError.conflict {
        } catch { Issue.record("Unexpected error: \(error)") }
    }

    func rebuildPrefix() throws {
        try FileManager.default.removeItem(at: prefix)
        try FileManager.default.createDirectory(at: saves, withIntermediateDirectories: true)
    }

    func write(_ text: String, to name: String) throws { try Data(text.utf8).write(to: saves.appending(path: name)) }
    func read(_ name: String) throws -> String { try String(contentsOf: saves.appending(path: name), encoding: .utf8) }
    func delete(_ name: String) throws { try FileManager.default.removeItem(at: saves.appending(path: name)) }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

private actor MemoryCloud: CloudSaveProvider {
    nonisolated let provider = GameLibraryProvider.gog
    private var files: [String: Data] = [:]
    private var remainingTransfers: Int?

    var names: [String] { files.keys.sorted() }
    func text(_ name: String) -> String? { files[name].map { String(decoding: $0, as: UTF8.self) } }
    func put(_ text: String, as name: String) { files[name] = Data(text.utf8) }
    func remove(_ name: String) { files[name] = nil }
    func removeAll() { files = [:] }
    func fail(after transfers: Int?) { remainingTransfers = transfers }

    private func transfer() throws {
        guard let remaining = remainingTransfers else { return }
        guard remaining > 0 else { throw URLError(.networkConnectionLost) }
        remainingTransfers = remaining - 1
    }

    private func hash(_ data: Data) -> String { Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    func availability(for game: StoreLibraryGame) async throws {}
    func commit(for game: StoreLibraryGame, namespace: String) async throws {}

    func remoteManifest(for game: StoreLibraryGame, namespace: String) async throws -> CloudSaveManifest {
        CloudSaveManifest(productID: game.externalID, files: Dictionary(uniqueKeysWithValues: files.map { name, data in
            (name, CloudSaveFile(relativePath: name, hash: "", providerHash: hash(data), modifiedAt: nil, sizeBytes: Int64(data.count)))
        }))
    }

    func download(_ file: CloudSaveFile, for game: StoreLibraryGame, namespace: String, to destination: URL) async throws {
        try transfer()
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files[file.relativePath, default: Data()].write(to: destination)
    }

    func upload(file: URL, relativePath: String, modifiedAt: Date?, for game: StoreLibraryGame, namespace: String) async throws -> String? {
        try transfer()
        let data = try Data(contentsOf: file)
        files[relativePath] = data
        return hash(data)
    }

    func delete(_ file: CloudSaveFile, for game: StoreLibraryGame, namespace: String) async throws { files[file.relativePath] = nil }
}
