import Foundation
import Testing
@testable import Boreal

struct SaveProtectionTests {
    @Test func migrationCarriesPlayerFilesIntoTheReplacementPrefix() throws {
        let fixture = try PrefixFixture()
        defer { fixture.remove() }
        try fixture.write("save", to: "old/drive_c/users/crossover/Documents/My Games/Skyrim/save1.ess")
        try fixture.write("profile", to: "old/drive_c/users/crossover/Saved Games/Game/.profile")
        try fixture.write("config", to: "old/drive_c/users/crossover/AppData/Local/Game/settings.ini")
        try fixture.write("cache", to: "old/drive_c/users/crossover/AppData/Local/Temp/junk.tmp")
        try fixture.write("custom", to: "old/drive_c/GameData/slot.sav")
        try fixture.write("new runtime", to: "new/drive_c/users/player/AppData/Local/Game/settings.ini")
        try FileManager.default.createDirectory(at: fixture.url("new/drive_c/users/Public"), withIntermediateDirectories: true)

        let copied = try PrefixSaveMigrator.migrate(
            from: fixture.url("old"), to: fixture.url("new"), additionalRelativePaths: ["drive_c/GameData", "../outside", "drive_c/missing"]
        )

        #expect(copied == 3)
        #expect(try fixture.read("new/drive_c/users/player/Documents/My Games/Skyrim/save1.ess") == "save")
        #expect(try fixture.read("new/drive_c/users/player/Saved Games/Game/.profile") == "profile")
        #expect(try fixture.read("new/drive_c/GameData/slot.sav") == "custom")
        // Files of the new runtime win, and the old prefix is left intact.
        #expect(try fixture.read("new/drive_c/users/player/AppData/Local/Game/settings.ini") == "new runtime")
        #expect(!FileManager.default.fileExists(atPath: fixture.url("new/drive_c/users/player/AppData/Local/Temp/junk.tmp").path))
        #expect(try fixture.read("old/drive_c/users/crossover/Saved Games/Game/.profile") == "profile")
    }

    @Test func migrationFollowsTheNewFolderLinkAndSkipsTheOldOne() throws {
        let fixture = try PrefixFixture()
        defer { fixture.remove() }
        try fixture.write("shared", to: "home/shared.txt")
        try fixture.write("save", to: "old/drive_c/users/me/Documents/save.dat")
        try FileManager.default.createDirectory(at: fixture.url("old/drive_c/users/me/AppData"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: fixture.url("old/drive_c/users/me/Saved Games"), withDestinationURL: fixture.url("home"))
        try FileManager.default.createDirectory(at: fixture.url("new/drive_c/users/me"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: fixture.url("new/drive_c/users/me/Documents"), withDestinationURL: fixture.url("home"))

        #expect(try PrefixSaveMigrator.migrate(from: fixture.url("old"), to: fixture.url("new")) == 1)
        #expect(try fixture.read("home/save.dat") == "save")
        #expect(!FileManager.default.fileExists(atPath: fixture.url("new/drive_c/users/me/Saved Games").path))
    }

    @Test func backupIsRestoredIntoARebuiltPrefixAndAReinstalledGame() async throws {
        let fixture = try PrefixFixture()
        defer { fixture.remove() }
        let manager = GameSaveManager(applicationSupportURL: fixture.url("Support"))
        try fixture.write("save", to: "old/drive_c/users/crossover/Documents/save.dat")
        try fixture.write("userdata", to: "Games/Old/userdata/slot.dat")
        let oldApplication = UUID()
        let backup = try await manager.backup(
            applicationID: oldApplication,
            locations: [fixture.url("old/drive_c/users/crossover/Documents"), fixture.url("Games/Old/userdata")],
            trigger: .beforeUninstall,
            gameKey: "GOG::1",
            installationURL: fixture.url("Games/Old")
        )
        try FileManager.default.removeItem(at: fixture.url("old"))
        try FileManager.default.removeItem(at: fixture.url("Games/Old"))
        try FileManager.default.createDirectory(at: fixture.url("new/drive_c/users/player"), withIntermediateDirectories: true)

        #expect(await manager.backups(for: UUID(), gameKey: "GOG::1").map(\.id) == [backup.id])
        #expect(await manager.backups(for: UUID(), gameKey: "GOG::2").isEmpty)
        try await manager.restore(backup, prefixURL: fixture.url("new"), installationURL: fixture.url("Games/New"))

        #expect(try fixture.read("new/drive_c/users/player/Documents/save.dat") == "save")
        #expect(try fixture.read("Games/New/userdata/slot.dat") == "userdata")
        #expect(!FileManager.default.fileExists(atPath: fixture.url("old").path))
    }

    @Test func backupOutsideTheCurrentGameIsRejected() async throws {
        let fixture = try PrefixFixture()
        defer { fixture.remove() }
        let manager = GameSaveManager(applicationSupportURL: fixture.url("Support"))
        try fixture.write("elsewhere", to: "elsewhere/file.txt")
        let backup = try await manager.backup(applicationID: UUID(), locations: [fixture.url("elsewhere")], trigger: .manual)
        await #expect(throws: SaveManagerError.self) {
            try await manager.restore(backup, prefixURL: fixture.url("new"), installationURL: fixture.url("Games/New"))
        }
    }

    @Test func pruningKeepsManualBackupsAndOnePerPeriod() async throws {
        let fixture = try PrefixFixture()
        defer { fixture.remove() }
        let manager = GameSaveManager(applicationSupportURL: fixture.url("Support"))
        let application = UUID()
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        // 2 January 2026 is in ISO week 1 of 2026.
        let now = Date(timeIntervalSince1970: 1_767_355_200)
        func add(daysAgo: Double, trigger: SaveBackupTrigger = .beforeCloudSaveSync) throws -> UUID {
            let id = UUID()
            let archive = fixture.url("Support/SaveBackups/\(application.uuidString)/\(id.uuidString)")
            try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
            let backup = GameSaveBackup(
                id: id, applicationID: application, createdAt: now.addingTimeInterval(-daysAgo * 86_400),
                sourcePaths: ["/a"], archiveURL: archive, sizeBytes: 1, trigger: trigger, traceID: OperationTraceID()
            )
            try JSONEncoder().encode(backup).write(to: archive.appending(path: "backup.json"))
            return id
        }
        let today = try add(daysAgo: 0)
        let earlierToday = try add(daysAgo: 0.1)
        let yesterday = try add(daysAgo: 1)
        let lastWeek = try add(daysAgo: 10)
        let ancient = try add(daysAgo: 200)
        let manual = try add(daysAgo: 300, trigger: .manual)
        let beforeUninstall = try add(daysAgo: 301, trigger: .beforeUninstall)

        let removed = try await manager.prune(
            applicationID: application, policy: SaveBackupRetentionPolicy(keepLast: 1), now: now, calendar: calendar
        )

        #expect(Set(removed) == [earlierToday, ancient])
        #expect(Set(await manager.backups(for: application).map(\.id)) == [today, yesterday, lastWeek, manual, beforeUninstall])
    }
}

private struct PrefixFixture {
    let root = FileManager.default.temporaryDirectory.appending(path: "boreal-saves-\(UUID().uuidString)", directoryHint: .isDirectory)

    init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }

    func url(_ path: String) -> URL { root.appending(path: path) }
    func write(_ text: String, to path: String) throws {
        try FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url(path))
    }
    func read(_ path: String) throws -> String { try String(contentsOf: url(path), encoding: .utf8) }
    func remove() { try? FileManager.default.removeItem(at: root) }
}
