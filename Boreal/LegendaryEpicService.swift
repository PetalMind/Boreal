import CryptoKit
import Darwin
import Foundation

private nonisolated final class LegendaryOutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ value: Data) {
        lock.lock()
        data.append(value)
        lock.unlock()
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

nonisolated protocol EpicLibraryProviding: Sendable {
    func connectionState() async -> EpicConnectionState
    func prepareSupport() async throws
    func authenticate(authorizationCode: String) async throws -> String?
    func loadLibrary() async throws -> [StoreLibraryGame]
    func loadSizeEstimate(appID: String, platform: StoreGameInstallationPlatform) async throws -> StoreGameSizeEstimate?
    func installationURL(appID: String) async -> URL?
    func install(appID: String, progress: @escaping @Sendable (StoreGameOperationProgress) async -> Void) async throws
    func install(appID: String, destinationRoot: URL, progress: @escaping @Sendable (StoreGameOperationProgress) async -> Void) async throws
    func install(appID: String, destinationRoot: URL, platform: StoreGameInstallationPlatform, progress: @escaping @Sendable (StoreGameOperationProgress) async -> Void) async throws
    func update(appID: String, progress: @escaping @Sendable (StoreGameOperationProgress) async -> Void) async throws
    func verify(appID: String, progress: @escaping @Sendable (StoreGameOperationProgress) async -> Void) async throws
    func uninstall(appID: String) async throws
    func moveInstallation(appID: String, destinationRoot: URL) async throws -> URL
    func launchPlan(appID: String, runtime: InstalledRuntime, environment: ManagedBorealEnvironment) async throws -> WindowsLaunchPlan
    func disconnect() async throws
}

extension EpicLibraryProviding {
    func moveInstallation(appID: String, destinationRoot: URL) async throws -> URL {
        _ = appID
        _ = destinationRoot
        throw CocoaError(.featureUnsupported)
    }

    func update(appID: String, progress: @escaping @Sendable (StoreGameOperationProgress) async -> Void) async throws {
        _ = appID
        _ = progress
        throw CocoaError(.featureUnsupported)
    }

    func verify(appID: String, progress: @escaping @Sendable (StoreGameOperationProgress) async -> Void) async throws {
        _ = appID
        _ = progress
        throw CocoaError(.featureUnsupported)
    }

    func uninstall(appID: String) async throws {
        _ = appID
        throw CocoaError(.featureUnsupported)
    }

    func loadSizeEstimate(appID: String, platform: StoreGameInstallationPlatform) async throws -> StoreGameSizeEstimate? {
        _ = appID
        _ = platform
        return nil
    }

    func installationURL(appID: String) async -> URL? { nil }

    func install(appID: String, destinationRoot: URL, platform: StoreGameInstallationPlatform, progress: @escaping @Sendable (StoreGameOperationProgress) async -> Void) async throws {
        _ = platform
        try await install(appID: appID, destinationRoot: destinationRoot, progress: progress)
    }

    func install(appID: String, destinationRoot: URL, progress: @escaping @Sendable (StoreGameOperationProgress) async -> Void) async throws {
        _ = destinationRoot
        try await install(appID: appID, progress: progress)
    }
}

enum LegendaryEpicError: LocalizedError, Sendable {
    case unsupportedArchitecture
    case invalidAuthorizationCode
    case downloadFailed
    case verificationFailed
    case helperUnavailable
    case notAuthenticated
    case commandFailed(String)
    case invalidLibraryResponse
    case invalidLaunchPlan(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedArchitecture: String(localized: "Epic support is not available for this Mac architecture.", table: "Errors")
        case .invalidAuthorizationCode: String(localized: "Paste the authorizationCode returned after signing in to Epic.", table: "Errors")
        case .downloadFailed: String(localized: "Boreal couldn’t download the verified Epic support component.", table: "Errors")
        case .verificationFailed: String(localized: "The downloaded Epic support component failed SHA-256 verification and was not installed.", table: "Errors")
        case .helperUnavailable: String(localized: "Install Epic support before connecting your account.", table: "Errors")
        case .notAuthenticated: String(localized: "Connect your Epic Games account, then refresh the Library.", table: "Errors")
        case .commandFailed(let detail): String(localized: "Epic support returned an error: \(detail)", table: "Errors")
        case .invalidLibraryResponse: String(localized: "Epic returned Library data in an unsupported format.", table: "Errors")
        case .invalidLaunchPlan(let detail): String(localized: "Epic returned an unsafe or incomplete launch plan: \(detail)", table: "Errors")
        }
    }
}

actor LegendaryEpicService: EpicLibraryProviding {
    private struct ReleaseArtifact: Sendable {
        let url: URL
        let sha256: String
    }

    private struct InstalledGame: Decodable {
        let appName: String
        let installPath: String
        let installSize: Int64?

        enum CodingKeys: String, CodingKey {
            case appName = "app_name"
            case installPath = "install_path"
            case installSize = "install_size"
        }
    }

    private struct LegendaryLaunchPlan: Decodable {
        let gameParameters: [String]
        let gameExecutable: String
        let gameDirectory: String
        let eglParameters: [String]
        let launchCommand: [String]
        let workingDirectory: String
        let userParameters: [String]
        let environment: [String: String]
        let preLaunchCommand: String

        enum CodingKeys: String, CodingKey {
            case gameParameters = "game_parameters"
            case gameExecutable = "game_executable"
            case gameDirectory = "game_directory"
            case eglParameters = "egl_parameters"
            case launchCommand = "launch_command"
            case workingDirectory = "working_directory"
            case userParameters = "user_parameters"
            case environment
            case preLaunchCommand = "pre_launch_command"
        }
    }

    private let fileManager: FileManager
    private let session: URLSession
    private let rootURL: URL
    private let helperURL: URL
    private let configURL: URL

    init(applicationSupportURL: URL, fileManager: FileManager = .default, session: URLSession = .shared) {
        self.fileManager = fileManager
        self.session = session
        self.rootURL = applicationSupportURL.appending(path: "Tools/Legendary/0.21.1", directoryHint: .isDirectory)
        self.helperURL = rootURL.appending(path: "legendary")
        self.configURL = applicationSupportURL.appending(path: "Accounts/Epic", directoryHint: .isDirectory)
    }

    func connectionState() async -> EpicConnectionState {
        guard fileManager.isExecutableFile(atPath: helperURL.path) else { return .supportNotInstalled }
        guard let user = readUserData() else { return .disconnected }
        return .connected(displayName: user)
    }

    func prepareSupport() async throws {
        if fileManager.isExecutableFile(atPath: helperURL.path) { return }
        guard let artifact = Self.artifact else { throw LegendaryEpicError.unsupportedArchitecture }
        guard let (data, response) = try? await session.data(from: artifact.url),
              (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw LegendaryEpicError.downloadFailed
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == artifact.sha256 else { throw LegendaryEpicError.verificationFailed }
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let candidate = rootURL.appending(path: "legendary.download")
        try data.write(to: candidate, options: .atomic)
        guard chmod(candidate.path, S_IRUSR | S_IWUSR | S_IXUSR) == 0 else {
            try? fileManager.removeItem(at: candidate)
            throw LegendaryEpicError.helperUnavailable
        }
        if fileManager.fileExists(atPath: helperURL.path) { try fileManager.removeItem(at: helperURL) }
        try fileManager.moveItem(at: candidate, to: helperURL)
    }

    func authenticate(authorizationCode: String) async throws -> String? {
        let code = Self.normalizedAuthorizationCode(authorizationCode)
        guard !code.isEmpty else { throw LegendaryEpicError.invalidAuthorizationCode }
        _ = try await run(["auth", "--code", code])
        return readUserData()
    }

    func loadLibrary() async throws -> [StoreLibraryGame] {
        guard readUserData() != nil else { throw LegendaryEpicError.notAuthenticated }
        async let availableData = run(["list", "--platform", "Windows", "--json"])
        async let installedData = run(["list-installed", "--json", "--show-dirs"])
        let (libraryData, localData) = try await (availableData, installedData)
        guard let rows = try JSONSerialization.jsonObject(with: libraryData) as? [[String: Any]] else {
            throw LegendaryEpicError.invalidLibraryResponse
        }
        let installed = (try? JSONDecoder().decode([InstalledGame].self, from: localData)) ?? []
        let installedByID = Dictionary(installed.map { ($0.appName, $0) }, uniquingKeysWith: { _, latest in latest })
        return rows.compactMap { row in
            guard let appName = row["app_name"] as? String,
                  let title = row["app_title"] as? String,
                  !appName.isEmpty, !title.isEmpty else { return nil }
            let metadata = row["metadata"] as? [String: Any]
            let developer = (metadata?["developer"] as? String) ?? (metadata?["publisher"] as? String)
            let description = Self.cleanText(
                (metadata?["longDescription"] as? String)
                    ?? (metadata?["description"] as? String)
                    ?? (metadata?["shortDescription"] as? String)
            )
            let images = metadata?["keyImages"] as? [[String: Any]]
            let artwork = Self.imageURL(from: images, preferredTypes: [
                "DieselGameBoxTall", "DieselStoreFrontTall", "OfferImageTall", "Thumbnail"
            ])
            let header = Self.imageURL(from: images, preferredTypes: [
                "DieselGameBox", "DieselStoreFrontWide", "OfferImageWide", "DieselGameBoxWide"
            ])
            let media = Self.mediaURLs(from: images, excluding: [artwork].compactMap { $0 })
            let releaseInfo = metadata?["releaseInfo"] as? [[String: Any]]
            let platforms = releaseInfo?.flatMap { $0["platform"] as? [String] ?? [] } ?? []
            let installedGame = installedByID[appName]
            let installPath = installedGame?.installPath
            return StoreLibraryGame(
                provider: .epic,
                externalID: appName,
                name: title,
                developer: developer,
                summary: description,
                artworkPath: nil,
                portraitImageURL: artwork ?? header,
                headerImageURL: header ?? artwork,
                backgroundImageURL: header,
                // Epic's library response generally exposes promotional artwork,
                // not images explicitly labelled as screenshots. Keep every
                // additional landscape asset as store media instead of hiding the
                // Media section solely because Epic used a different type label.
                screenshotURLs: media.isEmpty ? nil : media,
                supportsWindows: platforms.contains { $0.caseInsensitiveCompare("Windows") == .orderedSame },
                supportsNativeMacOS: platforms.contains { $0.caseInsensitiveCompare("Mac") == .orderedSame },
                isInstalled: installPath != nil,
                installPath: installPath,
                storageBytes: installPath.flatMap { GameStorage.allocatedSize(of: URL(fileURLWithPath: $0, isDirectory: true)) },
                sizeEstimate: installedGame?.installSize.flatMap { bytes in
                    bytes > 0 ? StoreGameSizeEstimate(
                        installedBytes: bytes,
                        source: .epicManifest,
                        platform: .windows
                    ) : nil
                }
            )
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func loadSizeEstimate(appID: String, platform: StoreGameInstallationPlatform) async throws -> StoreGameSizeEstimate? {
        guard readUserData() != nil else { throw LegendaryEpicError.notAuthenticated }
        let data = try await run([
            "info", appID,
            "--platform", platform == .nativeMacOS ? "Mac" : "Windows",
            "--json"
        ])
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let manifest = root["manifest"] as? [String: Any] else {
            throw LegendaryEpicError.invalidLibraryResponse
        }
        let downloadBytes = Self.int64Value(manifest["download_size"])
        let installedBytes = Self.int64Value(manifest["disk_size"])
        guard downloadBytes.map({ $0 > 0 }) == true || installedBytes.map({ $0 > 0 }) == true else {
            throw LegendaryEpicError.invalidLibraryResponse
        }
        return StoreGameSizeEstimate(
            downloadBytes: downloadBytes,
            installedBytes: installedBytes,
            source: .epicManifest,
            platform: platform,
            buildID: manifest["build_id"].map(String.init(describing:)),
            executableArchitecture: StoreArchitectureInference.fromManifest(root)
        )
    }

    func installationURL(appID: String) async -> URL? {
        guard Self.isSafeAppID(appID), readUserData() != nil,
              let data = try? await run(["list-installed", "--json", "--show-dirs"]),
              let installed = try? JSONDecoder().decode([InstalledGame].self, from: data),
              let path = installed.first(where: { $0.appName == appID })?.installPath else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    func disconnect() async throws {
        guard fileManager.isExecutableFile(atPath: helperURL.path) else { throw LegendaryEpicError.helperUnavailable }
        _ = try await run(["auth", "--delete"])
    }

    func install(appID: String, progress: @escaping @Sendable (StoreGameOperationProgress) async -> Void) async throws {
        let defaultRoot = configURL.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Games/Epic", directoryHint: .isDirectory)
        try await install(appID: appID, destinationRoot: defaultRoot, progress: progress)
    }

    func install(appID: String, destinationRoot: URL, progress: @escaping @Sendable (StoreGameOperationProgress) async -> Void) async throws {
        try await install(appID: appID, destinationRoot: destinationRoot, platform: .windows, progress: progress)
    }

    func install(appID: String, destinationRoot: URL, platform: StoreGameInstallationPlatform, progress: @escaping @Sendable (StoreGameOperationProgress) async -> Void) async throws {
        guard readUserData() != nil else { throw LegendaryEpicError.notAuthenticated }
        try fileManager.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        let platformName = platform == .nativeMacOS ? "macOS" : "Windows"
        await progress(StoreGameOperationProgress(message: "Preparing Epic Games \(platformName) download…", fractionCompleted: nil))
        _ = try await run([
            "-y", "install", appID,
            "--platform", platform == .nativeMacOS ? "Mac" : "Windows",
            "--base-path", destinationRoot.path,
            "--skip-dlcs",
            "--max-workers", String(StoreDownloadConcurrency.maxWorkers),
        ], progress: progress)
        try Task.checkCancellation()
    }

    func uninstall(appID: String) async throws {
        guard readUserData() != nil else { throw LegendaryEpicError.notAuthenticated }
        guard Self.isSafeAppID(appID) else { throw LegendaryEpicError.invalidLibraryResponse }
        _ = try await run(["-y", "uninstall", appID])
    }

    func moveInstallation(appID: String, destinationRoot: URL) async throws -> URL {
        guard readUserData() != nil else { throw LegendaryEpicError.notAuthenticated }
        guard Self.isSafeAppID(appID) else { throw LegendaryEpicError.invalidLibraryResponse }
        try fileManager.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        _ = try await run(["-y", "move", appID, destinationRoot.path])
        let data = try await run(["list-installed", "--json", "--show-dirs"])
        guard let installed = try? JSONDecoder().decode([InstalledGame].self, from: data),
              let path = installed.first(where: { $0.appName == appID })?.installPath else {
            throw LegendaryEpicError.invalidLibraryResponse
        }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }

    func update(appID: String, progress: @escaping @Sendable (StoreGameOperationProgress) async -> Void) async throws {
        guard readUserData() != nil else { throw LegendaryEpicError.notAuthenticated }
        guard Self.isSafeAppID(appID) else { throw LegendaryEpicError.invalidLibraryResponse }
        await progress(StoreGameOperationProgress(
            message: "Checking Epic Games for updates…",
            fractionCompleted: nil,
            phase: .preparing
        ))
        _ = try await run([
            "-y", "install", appID,
            "--update-only", "--skip-dlcs",
            "--max-workers", String(StoreDownloadConcurrency.maxWorkers),
        ], progress: progress)
        try Task.checkCancellation()
    }

    func verify(appID: String, progress: @escaping @Sendable (StoreGameOperationProgress) async -> Void) async throws {
        guard readUserData() != nil else { throw LegendaryEpicError.notAuthenticated }
        guard Self.isSafeAppID(appID) else { throw LegendaryEpicError.invalidLibraryResponse }
        await progress(StoreGameOperationProgress(
            message: "Verifying Epic Games files…",
            fractionCompleted: nil,
            phase: .verifying
        ))
        _ = try await run(["verify", appID], progress: progress)
        try Task.checkCancellation()
    }

    func launchPlan(appID: String, runtime: InstalledRuntime, environment: ManagedBorealEnvironment) async throws -> WindowsLaunchPlan {
        guard readUserData() != nil else { throw LegendaryEpicError.notAuthenticated }
        let data = try await run([
            "launch", appID,
            "--json",
            "--wine", runtime.wineExecutable.path,
            "--wine-prefix", environment.prefixURL.path
        ])
        guard let value = try? JSONDecoder().decode(LegendaryLaunchPlan.self, from: data) else {
            throw LegendaryEpicError.invalidLaunchPlan(String(localized: "JSON could not be decoded", table: "Errors"))
        }
        guard value.preLaunchCommand.isEmpty else {
            throw LegendaryEpicError.invalidLaunchPlan(String(localized: "pre-launch shell commands are not executed by Boreal", table: "Errors"))
        }
        guard value.launchCommand.first == runtime.wineExecutable.path else {
            throw LegendaryEpicError.invalidLaunchPlan(String(localized: "the runtime executable does not match Boreal’s selected runtime", table: "Errors"))
        }
        let gameDirectory = URL(fileURLWithPath: value.gameDirectory, isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL
        let executable = gameDirectory.appending(path: value.gameExecutable)
            .resolvingSymlinksInPath().standardizedFileURL
        guard executable.path.hasPrefix(gameDirectory.path + "/"),
              fileManager.fileExists(atPath: executable.path) else {
            throw LegendaryEpicError.invalidLaunchPlan(String(localized: "the game executable is missing or outside its installation directory", table: "Errors"))
        }
        let workingDirectory = value.workingDirectory.isEmpty
            ? executable.deletingLastPathComponent()
            : URL(fileURLWithPath: value.workingDirectory, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        guard workingDirectory == gameDirectory || workingDirectory.path.hasPrefix(gameDirectory.path + "/") else {
            throw LegendaryEpicError.invalidLaunchPlan(String(localized: "the working directory is outside the game installation", table: "Errors"))
        }
        var providerEnvironment = value.environment
        providerEnvironment["WINEPREFIX"] = nil
        providerEnvironment["PATH"] = nil
        return WindowsLaunchPlan(
            executable: executable,
            arguments: value.gameParameters + value.userParameters + value.eglParameters,
            environment: providerEnvironment,
            workingDirectory: workingDirectory
        )
    }

    private func run(
        _ arguments: [String],
        progress: (@Sendable (StoreGameOperationProgress) async -> Void)? = nil
    ) async throws -> Data {
        guard fileManager.isExecutableFile(atPath: helperURL.path) else { throw LegendaryEpicError.helperUnavailable }
        try fileManager.createDirectory(at: configURL, withIntermediateDirectories: true)
        return try await Self.runProcess(
            executable: helperURL,
            arguments: arguments,
            environment: ["LEGENDARY_CONFIG_PATH": configURL.path],
            progress: progress
        )
    }

    private func readUserData() -> String? {
        let url = configURL.appending(path: "user.json")
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (root["displayName"] as? String) ?? (root["account_id"] as? String).map { "Epic account \($0.suffix(6))" }
    }

    private static func int64Value(_ value: Any?) -> Int64? {
        if let value = value as? Int64 { return value }
        if let value = value as? Int { return Int64(value) }
        if let value = value as? NSNumber { return value.int64Value }
        if let value = value as? String { return Int64(value) }
        return nil
    }

    private static func isSafeAppID(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-"
        }
    }

    private static var artifact: ReleaseArtifact? {
        #if arch(arm64)
        ReleaseArtifact(
            url: URL(string: "https://github.com/legendary-gl/legendary/releases/download/0.21.1/legendary_macOS_arm64")!,
            sha256: "d87978321dba9cb731fab40c72f0a30bed55baca8b5341ab21024c5733cd837e"
        )
        #elseif arch(x86_64)
        ReleaseArtifact(
            url: URL(string: "https://github.com/legendary-gl/legendary/releases/download/0.21.1/legendary_macOS_x64")!,
            sha256: "3dfab50277284b5bb0104f8710e4ff1d9ff00c992e44f5843fd0c977c5cc99c4"
        )
        #else
        nil
        #endif
    }

    private static func normalizedAuthorizationCode(_ input: String) -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = value.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let code = json["authorizationCode"] as? String {
            return code.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    }

    private static func imageURL(from images: [[String: Any]]?, preferredTypes: [String]) -> String? {
        for type in preferredTypes {
            if let url = images?.first(where: { ($0["type"] as? String) == type })?["url"] as? String { return url }
        }
        return images?.first?["url"] as? String
    }

    private static func mediaURLs(from images: [[String: Any]]?, excluding excludedURLs: [String]) -> [String] {
        let excluded = Set(excludedURLs)
        var seen = Set<String>()
        return (images ?? []).compactMap { image in
            guard let url = image["url"] as? String,
                  !url.isEmpty,
                  !excluded.contains(url),
                  seen.insert(url).inserted else { return nil }
            let type = (image["type"] as? String)?.lowercased() ?? ""
            let width = int64Value(image["width"]) ?? 0
            let height = int64Value(image["height"]) ?? 0
            let isLandscape = width > height && height > 0
            let isMediaType = type.contains("screenshot") || type.contains("featured") || type.contains("wide")
            return isLandscape || isMediaType ? url : nil
        }
    }

    private static func cleanText(_ value: String?) -> String? {
        guard let value else { return nil }
        let lineBreaks = value
            .replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "</p>", with: "\n\n", options: .caseInsensitive)
        let plain = lineBreaks.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let decoded = plain
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return decoded.isEmpty ? nil : decoded
    }

    private nonisolated static func runProcess(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        progress: (@Sendable (StoreGameOperationProgress) async -> Void)? = nil
    ) async throws -> Data {
        let processBox = CancellableStoreProcess()
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            let stdout = Pipe()
            let stderr = Pipe()
            let outputBuffer = LegendaryOutputBuffer()
            let errorBuffer = LegendaryOutputBuffer()
            let stdoutProgressBuffer = StoreProgressAccumulator(provider: "Epic Games")
            let stderrProgressBuffer = StoreProgressAccumulator(provider: "Epic Games")
            process.executableURL = executable
            process.arguments = arguments
            process.standardOutput = stdout
            process.standardError = stderr
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
            stdout.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if !data.isEmpty {
                    outputBuffer.append(data)
                    if let progress, let update = stdoutProgressBuffer.update(from: data) {
                        Task { await progress(update) }
                    }
                }
            }
            stderr.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if !data.isEmpty {
                    errorBuffer.append(data)
                    if let progress, let update = stderrProgressBuffer.update(from: data) {
                        Task { await progress(update) }
                    }
                }
            }
            process.terminationHandler = { process in
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                outputBuffer.append(stdout.fileHandleForReading.readDataToEndOfFile())
                errorBuffer.append(stderr.fileHandleForReading.readDataToEndOfFile())
                let output = outputBuffer.snapshot()
                let error = errorBuffer.snapshot()
                if process.terminationStatus == 0 {
                    continuation.resume(returning: output)
                } else {
                    let detail = String(data: error.isEmpty ? output : error, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let redactedDetail = detail.map(SecretRedactor.redact)
                    continuation.resume(throwing: LegendaryEpicError.commandFailed(redactedDetail?.isEmpty == false ? redactedDetail! : String(localized: "exit code \(String(process.terminationStatus))", table: "Errors")))
                }
            }
            do { try process.run(); processBox.attach(process) }
            catch { continuation.resume(throwing: error) }
            }
        } onCancel: {
            processBox.cancel()
        }
        try Task.checkCancellation()
        return result
    }
}
