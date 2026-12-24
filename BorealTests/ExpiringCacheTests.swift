import Foundation
import Testing
@testable import Boreal

@MainActor
struct ExpiringCacheTests {
    @Test func keepsAValueUntilItExpires() {
        let cache = ExpiringCache<String, Int?>(lifetime: 3)
        let start = Date(timeIntervalSince1970: 1_000)
        var calls = 0
        func read(at offset: TimeInterval) -> Int? {
            cache.value(for: "game", now: start.addingTimeInterval(offset)) { calls += 1; return calls == 1 ? nil : calls }
        }
        // A missing game is an answer too and must not be looked up again.
        #expect(read(at: 0) == nil)
        #expect(read(at: 2.9) == nil)
        #expect(calls == 1)
        #expect(read(at: 3.1) == 2)
        #expect(calls == 2)
    }

    @Test func staysWithinItsLimit() {
        let cache = ExpiringCache<Int, Int>(lifetime: 3, limit: 2)
        let now = Date(timeIntervalSince1970: 1_000)
        for key in 0..<3 { _ = cache.value(for: key, now: now) { key } }
        #expect(cache.value(for: 2, now: now) { -1 } == 2)
        #expect(cache.value(for: 0, now: now) { -1 } == -1)
    }

    @Test func findsStoreGamesAfterTheLibraryChangesOrder() {
        let store = BorealStore(
            storageURL: FileManager.default.temporaryDirectory.appending(path: "BorealTests-\(UUID().uuidString)/library.json")
        )
        let first = StoreLibraryGame(provider: .steam, externalID: "1", name: "First")
        let second = StoreLibraryGame(provider: .gog, externalID: "1", name: "Second")
        store.storeGames = [first, second]
        #expect(store.storeGame(provider: .gog, externalID: "1")?.id == second.id)
        store.storeGames = [second, first]
        #expect(store.storeGame(provider: .gog, externalID: "1")?.id == second.id)
        #expect(store.storeGame(provider: .steam, externalID: "1")?.id == first.id)
        store.storeGames = [first]
        #expect(store.storeGame(provider: .gog, externalID: "1") == nil)
    }

    /// Pages ask for the statuses on every redraw. Searching a large executable
    /// there blocked the whole window.
    @Test func dependencyStatusesDoNotReadTheExecutable() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "BorealTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appending(path: "Game.exe")
        try Data("PhysXLoader.dll".utf8).write(to: executable)
        #expect(RuntimeDependencyResolver.resolve(executableURL: executable)[.physX]?.0 == .required)
        let store = BorealStore(storageURL: root.appending(path: "library.json"))
        let environmentID = UUID()
        let application = WindowsApplication(
            name: "Game", publisher: "Boreal", executablePath: executable.path,
            installerPath: "existing-installation", environmentID: environmentID
        )

        let unknown = store.dependencyStatuses(for: environmentID, application: application)
        #expect(unknown.first { $0.dependency == .physX }?.recommendation == .optional)
        #expect(store.isCheckingComponents(of: application))

        store.environmentDependencyStatuses[environmentID] = [
            RuntimeDependencyStatus(dependency: .physX, state: .installed, detail: nil, recommendation: .required)
        ]
        #expect(store.dependencyStatuses(for: environmentID, application: application).map(\.recommendation) == [.required])
        #expect(!store.isCheckingComponents(of: application))
    }
}
