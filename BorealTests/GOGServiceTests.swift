import Foundation
import Testing
@testable import Boreal

@Suite(.serialized)
struct GOGServiceTests {
    @Test func requiresGPTKForTaintedGrailUnityIL2CPPAndD3D11() {
        #expect(GameRuntimeProfiles.requiredEngine(provider: .gog, externalID: "1887281589") == .gamePortingToolkit)
        #expect(GameRuntimeProfiles.requiredEngine(provider: .steam, externalID: "1466060") == .gamePortingToolkit)
        #expect(GameRuntimeProfiles.requiredEngine(provider: .gog, externalID: "another-game") == nil)
    }

    @Test func usesTitanQuestOfficialDirectX9FallbackWithWine() {
        let wine = GOGService.compatibilityLaunchConfiguration(
            appID: "1196955511",
            runtimeEngine: .wine,
            arguments: ["/dx11", "-windowed"]
        )
        #expect(wine.arguments == ["-windowed", "/dx9"])
        #expect(wine.environment["WINE_D3D_CONFIG"] == "renderer=vulkan")

        let gptk = GOGService.compatibilityLaunchConfiguration(
            appID: "1196955511",
            runtimeEngine: .gamePortingToolkit,
            arguments: ["/dx11"]
        )
        #expect(gptk.arguments == ["/dx11"])
        #expect(gptk.environment.isEmpty)
    }

    @Test func appliesEngineSpecificBioShockLaunchProfiles() {
        let gptk = GOGService.compatibilityLaunchConfiguration(
            appID: "2022341186",
            runtimeEngine: .gamePortingToolkit,
            arguments: ["-dx9", "-windowed"]
        )
        #expect(gptk.arguments == ["-windowed", "-dx10"])
        #expect(gptk.environment.isEmpty)

        let wine = GOGService.compatibilityLaunchConfiguration(
            appID: "2022341186",
            runtimeEngine: .wine,
            arguments: ["-dx10"]
        )
        #expect(wine.arguments == ["-dx9"])
        #expect(wine.environment["WINE_D3D_CONFIG"] == "renderer=vulkan")
    }

    @Test func keepsPromotionalReleasesAsSeparateEntitlements() {
        let canonical = StoreLibraryGame(
            provider: .gog,
            externalID: "100",
            name: "Example Game",
            developer: "Studio",
            portraitImageURL: "https://example.com/cover.jpg",
            screenshotURLs: ["https://example.com/shot.jpg"],
            supportsWindows: true
        )
        let promotion = StoreLibraryGame(
            provider: .gog,
            externalID: "200",
            name: "Example Game - Amazon Prime",
            summary: "Promotional entitlement",
            supportsWindows: false
        )
        let distinctEdition = StoreLibraryGame(
            provider: .gog,
            externalID: "300",
            name: "Example Game: Definitive Edition"
        )

        let result = GOGReleaseNormalizer.deduplicate([promotion, distinctEdition, canonical])

        #expect(Set(result.map(\.externalID)) == ["100", "200", "300"])
        #expect(result.first { $0.externalID == "100" }?.portraitImageURL == canonical.portraitImageURL)
        #expect(result.first { $0.externalID == "200" }?.summary == promotion.summary)
    }

    @Test func retainsStandalonePromotionalReleaseWhenNoCanonicalReleaseExists() {
        let promotion = StoreLibraryGame(provider: .gog, externalID: "200", name: "Only Game - Amazon Luna")

        let result = GOGReleaseNormalizer.deduplicate([promotion])

        #expect(result == [promotion])
    }

    @Test func collapsesEntriesWithTheSameProductID() throws {
        let canonical = StoreLibraryGame(
            provider: .gog,
            externalID: "200",
            name: "Cyberpunk 2077",
            developer: "CD PROJEKT RED"
        )
        var installedDuplicate = StoreLibraryGame(
            provider: .gog,
            externalID: "200",
            name: "Cyberpunk 2077",
            developer: "CD PROJEKT RED",
            portraitImageURL: "https://example.com/cyberpunk.jpg"
        )
        installedDuplicate.isInstalled = true
        installedDuplicate.installPath = "/Games/Cyberpunk 2077"

        let result = GOGReleaseNormalizer.deduplicate([installedDuplicate, canonical])

        let merged = try #require(result.first)
        #expect(result.count == 1)
        #expect(merged.externalID == installedDuplicate.externalID)
        #expect(merged.name == canonical.name)
        #expect(merged.developer == canonical.developer)
        #expect(merged.portraitImageURL == installedDuplicate.portraitImageURL)
        #expect(merged.isInstalled)
    }

    @Test func catalogOutageKeepsOwnedGamesInTheLibrary() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "BorealGOGTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appending(path: "Tools/GOGDL/1.3.0/gogdl")
        for directory in [helper.deletingLastPathComponent(), root.appending(path: "Accounts/GOG")] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data(Self.helperScript.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GOGOutageURLProtocol.self]
        let service = GOGService(applicationSupportURL: root, session: URLSession(configuration: configuration))
        _ = try await service.authenticate(authorizationCode: "one-time-code")

        let games = try await service.loadLibrary()

        #expect(games.count == 2)
        #expect(games.first { $0.externalID == "12345" }?.hasPlaceholderName == false)
        #expect(games.first { $0.externalID == "67890" }?.hasPlaceholderName == true)
    }

    @Test func authenticatesImportsRichPaginatedLibraryInstallsAndBuildsContainedLaunchPlan() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "BorealGOGTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appending(path: "Tools/GOGDL/1.3.0/gogdl")
        let account = root.appending(path: "Accounts/GOG")
        try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
        try Data(Self.helperScript.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GOGURLProtocol.self]
        let service = GOGService(applicationSupportURL: root, session: URLSession(configuration: configuration))

        let displayName = try await service.authenticate(authorizationCode: "https://embed.gog.com/on_login_success?origin=client&code=one-time-code")
        #expect(displayName == "Boreal GOG Player")
        #expect(await service.connectionState() == .connected(displayName: "Boreal GOG Player"))

        let games = try await service.loadLibrary()
        #expect(games.count == 2)
        let game = try #require(games.first(where: { $0.externalID == "12345" }))
        #expect(game.provider == .gog)
        #expect(game.name == "Boreal GOG Game")
        #expect(game.developer == "Example Studio")
        #expect(game.summary == "A rich GOG library item")
        #expect(game.portraitImageURL == "https://images.example/portrait.jpg")
        #expect(game.backgroundImageURL == "https://images.example/background.jpg")
        #expect(game.screenshotURLs == ["https://images.example/screenshot.jpg"])
        #expect(game.storeRating?.criticScore == 88)
        #expect(game.supportsWindows == true)
        #expect(game.supportsNativeMacOS == false)
        #expect(!game.isInstalled)

        let size = try #require(try await service.loadSizeEstimate(appID: game.externalID, platform: .windows))
        #expect(size.downloadBytes == 4_500_000_000)
        #expect(size.installedBytes == 7_500_000_000)
        #expect(size.source == .gogManifest)
        #expect(size.buildID == "gog-build-42")

        try await service.install(appID: game.externalID) { _ in }
        let refreshed = try await service.loadLibrary()
        let installed = try #require(refreshed.first(where: { $0.externalID == game.externalID }))
        #expect(installed.isInstalled)
        #expect(installed.installPath?.hasSuffix("Games/GOG/12345") == true)

        let installedURL = try #require(installed.installPath.map { URL(fileURLWithPath: $0, isDirectory: true) })
        try await service.update(appID: game.externalID, installationURL: installedURL, platform: .windows) { _ in }
        let updateArguments = try String(contentsOf: account.appending(path: "maintenance-args.txt"), encoding: .utf8)
        #expect(updateArguments.contains("update 12345 --path \(installedURL.path) --platform windows"))
        #expect(updateArguments.contains("--skip-dlcs"))

        try await service.verify(appID: game.externalID, installationURL: installedURL, platform: .windows) { _ in }
        let repairArguments = try String(contentsOf: account.appending(path: "maintenance-args.txt"), encoding: .utf8)
        #expect(repairArguments.contains("repair 12345 --path \(installedURL.path) --platform windows"))
        #expect(repairArguments.contains("--skip-dlcs"))

        let runtime = InstalledRuntime(
            id: "test-runtime",
            displayName: "Test Runtime",
            wineVersion: "test",
            rootURL: root.appending(path: "Runtime"),
            wineExecutable: root.appending(path: "Runtime/wine"),
            wineServerExecutable: root.appending(path: "Runtime/wineserver"),
            wineBootExecutable: root.appending(path: "Runtime/wineboot"),
            architecture: .x86_64,
            requirements: []
        )
        let environment = ManagedBorealEnvironment(
            id: UUID(),
            configuration: EnvironmentConfiguration(name: "GOG"),
            runtimeID: runtime.id,
            rootURL: root.appending(path: "Environment"),
            prefixURL: root.appending(path: "Environment/prefix"),
            logsURL: root.appending(path: "Environment/Logs"),
            state: .ready
        )
        let plan = try await service.launchPlan(appID: game.externalID, runtime: runtime, environment: environment)
        #expect(plan.executable.path.hasSuffix("Games/GOG/12345/bin/BorealGame.exe"))
        #expect(plan.arguments == ["-windowed", "player one"])
        #expect(plan.workingDirectory.path.hasSuffix("Games/GOG/12345/bin"))

        let outside = root.appending(path: "outside.exe")
        try Data().write(to: outside)
        try FileManager.default.removeItem(at: plan.executable)
        try FileManager.default.createSymbolicLink(at: plan.executable, withDestinationURL: outside)
        await #expect(throws: GOGServiceError.self) {
            _ = try await service.launchPlan(appID: game.externalID, runtime: runtime, environment: environment)
        }
    }

    @Test func requestsNativeMacOSArtifactWhenSelected() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "BorealGOGNativeTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appending(path: "Tools/GOGDL/1.3.0/gogdl")
        let account = root.appending(path: "Accounts/GOG")
        try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
        try Data(Self.helperScript.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let service = GOGService(applicationSupportURL: root)
        _ = try await service.authenticate(authorizationCode: "native-test")

        let games = root.appending(path: "Games")
        try await service.install(appID: "12345", destinationRoot: games, platform: .nativeMacOS) { _ in }

        let arguments = try String(contentsOf: account.appending(path: "download-args.txt"), encoding: .utf8)
        #expect(arguments.contains("--platform osx"))
        let installation = await service.installationURL(
            appID: "12345",
            destinationRoot: games,
            platform: .nativeMacOS
        )
        #expect(installation?.lastPathComponent == "Boreal Native Game.app")
    }

    @Test func reportsWhenGOGHasNoNativeMacOSBuild() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "BorealGOGNoNativeBuildTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appending(path: "Tools/GOGDL/1.3.0/gogdl")
        let account = root.appending(path: "Accounts/GOG")
        try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
        try Data(Self.noNativeBuildHelperScript.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let service = GOGService(applicationSupportURL: root)
        _ = try await service.authenticate(authorizationCode: "no-native-build-test")

        await #expect(throws: GOGServiceError.noBuildsFound) {
            try await service.install(
                appID: "1207658755",
                destinationRoot: root.appending(path: "Games"),
                platform: .nativeMacOS
            ) { _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Games/1207658755").path))
    }

    @Test func acceptsNestedGOGDLWindowsInstallationAndResolvesItsRealDirectory() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "BorealGOGNestedTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appending(path: "Tools/GOGDL/1.3.0/gogdl")
        let account = root.appending(path: "Accounts/GOG")
        try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
        try Data(Self.nestedHelperScript.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let service = GOGService(applicationSupportURL: root)
        _ = try await service.authenticate(authorizationCode: "nested-test")
        let games = root.appending(path: "Games")

        try await service.install(appID: "1088641408", destinationRoot: games, platform: .windows) { _ in }

        let installation = await service.installationURL(appID: "1088641408", destinationRoot: games, platform: .windows)
        #expect(installation?.lastPathComponent == "18 Wheels of Steel Hard Truck")

        let runtime = InstalledRuntime(
            id: "test-runtime",
            displayName: "Test Runtime",
            wineVersion: "test",
            rootURL: root.appending(path: "Runtime"),
            wineExecutable: root.appending(path: "Runtime/wine"),
            wineServerExecutable: root.appending(path: "Runtime/wineserver"),
            wineBootExecutable: root.appending(path: "Runtime/wineboot"),
            architecture: .x86_64,
            requirements: []
        )
        let environment = ManagedBorealEnvironment(
            id: UUID(),
            configuration: EnvironmentConfiguration(name: "GOG"),
            runtimeID: runtime.id,
            rootURL: root.appending(path: "Environment"),
            prefixURL: root.appending(path: "Environment/prefix"),
            logsURL: root.appending(path: "Environment/Logs"),
            state: .ready
        )
        let container = games.appending(path: "1088641408", directoryHint: .isDirectory)
        let plan = try await service.launchPlan(
            appID: "1088641408",
            installationURL: container,
            runtime: runtime,
            environment: environment
        )
        #expect(plan.executable.lastPathComponent == "Hard Truck 18 Wheels of Steel.exe")
    }

    @Test func requestsOfOnePageShareOneSession() async throws {
        let (service, log, root) = try await countingService(expiresIn: 3_600)
        defer { try? FileManager.default.removeItem(at: root) }

        async let windows = service.loadSizeEstimate(appID: "12345", platform: .windows)
        async let mac = service.loadSizeEstimate(appID: "12345", platform: .nativeMacOS)
        _ = try await (windows, mac)
        _ = try await service.loadSizeEstimate(appID: "12345", platform: .windows)

        #expect(try authRuns(log) == 1)

        // Another account must not inherit the session.
        _ = try await service.authenticate(authorizationCode: "one-time-code")
        _ = try await service.loadSizeEstimate(appID: "12345", platform: .windows)
        #expect(try authRuns(log) == 3)
        try await service.disconnect()
        await #expect(throws: GOGServiceError.notAuthenticated) {
            _ = try await service.loadSizeEstimate(appID: "12345", platform: .windows)
        }
    }

    @Test func expiredSessionIsNotReused() async throws {
        let (service, log, root) = try await countingService(expiresIn: 30)
        defer { try? FileManager.default.removeItem(at: root) }
        for _ in 0..<2 { _ = try await service.loadSizeEstimate(appID: "12345", platform: .windows) }
        #expect(try authRuns(log) == 2)
    }

    private func countingService(expiresIn: Int) async throws -> (GOGService, URL, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "BorealGOGTests-\(UUID().uuidString)")
        let helper = root.appending(path: "Tools/GOGDL/1.3.0/gogdl")
        for directory in [helper.deletingLastPathComponent(), root.appending(path: "Accounts/GOG")] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let log = root.appending(path: "Accounts/GOG/runs.txt")
        let script = """
        #!/bin/sh
        echo "$3" >> "$(dirname "$2")/runs.txt"
        if [ "$3" = "auth" ]; then
          if [ "$4" = "--code" ]; then printf '{}' > "$2"; fi
          echo "{\\"access_token\\":\\"token\\",\\"user_id\\":\\"998877\\",\\"expires_in\\":\(expiresIn),\\"loginTime\\":$(date +%s).5}"
          exit 0
        fi
        echo '{"size":{"*":{"download_size":4,"disk_size":7}},"buildId":"b"}'
        """
        try Data(script.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        try Data("{}".utf8).write(to: root.appending(path: "Accounts/GOG/auth.json"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GOGURLProtocol.self]
        return (GOGService(applicationSupportURL: root, session: URLSession(configuration: configuration)), log, root)
    }

    private func authRuns(_ log: URL) throws -> Int {
        try String(contentsOf: log, encoding: .utf8).split(separator: "\n").filter { $0 == "auth" }.count
    }

    private static let helperScript = #"""
    #!/bin/sh
    auth_path="$2"
    command="$3"
    if [ "$command" = "auth" ]; then
      if [ "$4" = "--code" ]; then
        printf '{}' > "$auth_path"
      fi
      printf '%s\n' '{"access_token":"private-test-token","user_id":"998877"}'
      exit 0
    fi
    if [ "$command" = "download" ]; then
      printf '%s\n' "$*" > "$(dirname "$auth_path")/download-args.txt"
      destination="$6"
      if [ "$8" = "osx" ]; then
        mkdir -p "$destination/Boreal Native Game.app/Contents/MacOS"
        : > "$destination/Boreal Native Game.app/Contents/MacOS/BorealGame"
        exit 0
      fi
      mkdir -p "$destination/bin"
      : > "$destination/bin/BorealGame.exe"
      printf '%s\n' '{"playTasks":[{"isPrimary":true,"type":"FileTask","path":"bin\\BorealGame.exe","workingDir":"bin","arguments":"-windowed \"player one\""}]}' > "$destination/goggame-$4.info"
      exit 0
    fi
    if [ "$command" = "update" ] || [ "$command" = "repair" ]; then
      printf '%s\n' "$*" > "$(dirname "$auth_path")/maintenance-args.txt"
      exit 0
    fi
    if [ "$command" = "info" ]; then
      printf '%s\n' '{"size":{"*":{"download_size":4000000000,"disk_size":7000000000},"en-US":{"download_size":500000000,"disk_size":500000000}},"buildId":"gog-build-42"}'
      exit 0
    fi
    exit 64
    """#

    private static let nestedHelperScript = #"""
    #!/bin/sh
    auth_path="$2"
    command="$3"
    if [ "$command" = "auth" ]; then
      if [ "$4" = "--code" ]; then
        printf '{}' > "$auth_path"
      fi
      printf '%s\n' '{"access_token":"private-test-token","user_id":"998877"}'
      exit 0
    fi
    if [ "$command" = "download" ]; then
      destination="$6/18 Wheels of Steel Hard Truck"
      mkdir -p "$destination"
      : > "$destination/Hard Truck 18 Wheels of Steel.exe"
      printf '%s\n' '{"playTasks":[{"category":"launcher","isPrimary":true,"path":"Hard Truck 18 Wheels of Steel.exe","type":"FileTask"}]}' > "$destination/goggame-$4.info"
      exit 0
    fi
    exit 64
    """#

    private static let noNativeBuildHelperScript = #"""
    #!/bin/sh
    auth_path="$2"
    command="$3"
    if [ "$command" = "auth" ]; then
      printf '{}' > "$auth_path"
      printf '%s\n' '{"access_token":"private-test-token","user_id":"998877"}'
      exit 0
    fi
    if [ "$command" = "info" ]; then
      printf '%s\n' '[GENERIC DOWNLOAD_MANAGER] ERROR: No builds found' >&2
      exit 1
    fi
    exit 64
    """#
}

/// The catalog fails for one of the two owned games.
private nonisolated final class GOGOutageURLProtocol: GOGURLProtocol {
    override func startLoading() {
        guard let url = request.url, url.host == "gamesdb.gog.com", url.path.hasSuffix("/67890") else { return super.startLoading() }
        let response = HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private nonisolated class GOGURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let data: Data
        if url.host == "users.gog.com" {
            data = Data(#"{"username":"Boreal GOG Player"}"#.utf8)
        } else if url.host == "galaxy-library.gog.com", URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "page_token" }) == true {
            data = Data(#"{"items":[{"platform_id":"gog","external_id":"67890","certificate":"second-cert"}]}"#.utf8)
        } else if url.host == "galaxy-library.gog.com" {
            data = Data(#"{"items":[{"platform_id":"gog","external_id":"12345","certificate":"first-cert"},{"platform_id":"other","external_id":"0"}],"next_page_token":"next"}"#.utf8)
        } else if url.path.hasSuffix("/12345") {
            data = Data(#"{"title":{"*":"Boreal GOG Game"},"summary":{"*":"A rich GOG library item"},"supported_operating_systems":[{"slug":"windows"}],"game":{"title":{"*":"Boreal GOG Game"},"developers":[{"name":"Example Studio"}],"aggregated_rating":{"score":88},"vertical_cover":{"url_format":"https://images.example/portrait.{ext}"},"logo":{"url_format":"https://images.example/wide.{ext}"},"background":{"url_format":"https://images.example/background.{ext}"},"screenshots":[{"url_format":"https://images.example/screenshot.{ext}"}]}}"#.utf8)
        } else {
            data = Data(#"{"title":{"*":"Second GOG Game"},"summary":{"*":"Second item"},"supported_operating_systems":[{"slug":"windows"},{"slug":"osx"}],"game":{"title":{"*":"Second GOG Game"},"developers":[],"vertical_cover":{"url_format":"https://images.example/second.{ext}"}}}"#.utf8)
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { }
}
