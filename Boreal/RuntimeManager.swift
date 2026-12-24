import Foundation
import Security

actor RuntimeManager: RuntimeManaging {
    private struct RuntimeSmokeTestResult {
        let architectureCapabilities: RuntimeArchitectureCapabilities?
        let d3dmetalVerified: Bool?
        let d3d11Verified: Bool?
    }

    private struct WineBase {
        let sourceAppURL: URL
        let wineVersion: String
        let architecture: RuntimeArchitecture
        let requirements: Set<RuntimeRequirement>
        let minimumMacOS: String
        let features: RuntimeFeatures
        let layout: RuntimeLayout
        let isGPTKHost: Bool
    }

    private struct GraphicsLibrary {
        let url: URL
        let architecture: WindowsExecutableArchitecture
    }

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            let name: String
            let size: Int64
            let digest: String?
            let browserDownloadURL: URL

            private enum CodingKeys: String, CodingKey {
                case name, size, digest
                case browserDownloadURL = "browser_download_url"
            }
        }
        let tagName: String
        let assets: [Asset]

        private enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case assets
        }
    }
    private let runtimesURL: URL
    private let componentStore: GraphicsComponentStore
    private let catalog: any RuntimeCatalogLoading
    private let processExecutor: any ProcessExecuting
    private let requirementChecker: any RuntimeRequirementChecking
    private let session: URLSession
    private let localApplicationRoots: [URL]
    private let graphicsProbeURL: URL?
    private let graphicsProbe32URL: URL?
    private let fileManager = FileManager.default

    private static let minimumGPTKWineVersion = "11.17"

    init(
        applicationSupportURL: URL,
        catalog: any RuntimeCatalogLoading,
        processExecutor: any ProcessExecuting,
        requirementChecker: any RuntimeRequirementChecking,
        session: URLSession = .shared,
        localApplicationRoots: [URL]? = nil,
        graphicsProbeURL: URL? = nil,
        graphicsProbe32URL: URL? = nil
    ) {
        self.runtimesURL = applicationSupportURL.appending(path: "Runtimes", directoryHint: .isDirectory)
        self.componentStore = GraphicsComponentStore(applicationSupportURL: applicationSupportURL)
        self.catalog = catalog
        self.processExecutor = processExecutor
        self.requirementChecker = requirementChecker
        self.session = session
        self.localApplicationRoots = localApplicationRoots ?? [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications", directoryHint: .isDirectory)
        ]
        self.graphicsProbeURL = graphicsProbeURL
            ?? Bundle.main.url(forResource: "BorealGraphicsProbe", withExtension: "exe")
        self.graphicsProbe32URL = graphicsProbe32URL
            ?? Bundle.main.url(forResource: "BorealGraphicsProbe32", withExtension: "exe")
    }

    func availableRuntimes() async throws -> [BorealRuntime] { try await catalog.loadCatalog() }

    func localRuntimeCandidates() async -> [LocalRuntimeCandidate] {
        discoveredLocalRuntimeCandidates()
    }

    private func discoveredLocalRuntimeCandidates() -> [LocalRuntimeCandidate] {
        var candidates: [LocalRuntimeCandidate] = []
        var seen = Set<String>()
        for root in localApplicationRoots {
            guard let apps = try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for app in apps where app.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
                guard let candidate = makeLocalRuntimeCandidate(at: app) else { continue }
                let id = candidate.id
                guard seen.insert(id).inserted else { continue }
                candidates.append(candidate)
            }
        }
        return candidates.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    func localRuntimeCandidate(at appURL: URL) async throws -> LocalRuntimeCandidate {
        guard let candidate = makeLocalRuntimeCandidate(at: appURL.standardizedFileURL) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The selected app does not contain a complete Wine or Game Porting Toolkit runtime.", table: "Errors"))
        }
        guard candidate.engine == .gamePortingToolkit, candidate.features.d3dmetal else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The selected app is not a Game Porting Toolkit runtime with D3DMetal.", table: "Errors"))
        }
        if let d3dMetalVersion = candidate.features.d3dmetalVersion,
           let majorVersion = runtimeMajorVersion(d3dMetalVersion),
           majorVersion >= 4,
           !supportsGPTKGraphicsHost(at: candidate.appURL) {
            throw RuntimeManagerError.localRuntimeInvalid(
                String(localized: "GPTK 4 requires a GPTK-capable Wine host. This app's Wine build lacks Apple's exception-unwind integration needed by D3DMetal.", table: "Errors")
            )
        }
        return candidate
    }

    private func makeLocalRuntimeCandidate(at app: URL) -> LocalRuntimeCandidate? {
        guard app.pathExtension.caseInsensitiveCompare("app") == .orderedSame else { return nil }
        let info = Bundle(url: app)?.infoDictionary
        let name = (info?["CFBundleDisplayName"] as? String)
            ?? (info?["CFBundleName"] as? String)
            ?? app.deletingPathExtension().lastPathComponent
        let engine = detectEngine(app: app, name: name)
        guard let relativeWine = firstExecutable(in: app, candidates: [
            "Contents/Resources/wine/bin/wine",
            // GPTK 1.x/3.x bundles expose the launcher as wine64 only.
            // Prefer the canonical `wine` launcher when a newer bundle has
            // both, but retain the real GPTK executable instead of falling
            // back to Contents/MacOS/wine (the app launcher, not Wine).
            "Contents/Resources/wine/bin/wine64",
            "Contents/MacOS/wine"
        ]) else { return nil }
        let wine = app.appending(path: relativeWine)
        let server = app.appending(path: "Contents/Resources/wine/bin/wineserver")
        let relativeBoot = "Contents/Resources/wine/bin/wineboot"
        let boot = app.appending(path: relativeBoot)
        let usesGeneratedGPTKWineBoot = engine == .gamePortingToolkit
            && !fileManager.fileExists(atPath: boot.path)
        guard [wine, server].allSatisfy({ fileManager.isExecutableFile(atPath: $0.path) }),
              (fileManager.isExecutableFile(atPath: boot.path) || usesGeneratedGPTKWineBoot),
              let architecture = executableArchitecture(at: wine) else { return nil }
        let version = (info?["CFBundleShortVersionString"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let version, !version.isEmpty else { return nil }
        let minimumMacOS = (info?["LSMinimumSystemVersion"] as? String) ?? "10.15"
        var requirements = Set<RuntimeRequirement>()
        #if arch(arm64)
        if architecture == .x86_64 { requirements.insert(.rosetta2) }
        #endif
        let capabilities = detectsArchitectureCapabilities(in: app)
        return LocalRuntimeCandidate(
            id: localRuntimeID(name: name, version: version, architecture: architecture),
            displayName: name,
            wineVersion: version,
            appURL: app,
            architecture: architecture,
            requirements: requirements,
            minimumMacOS: minimumMacOS,
            estimatedSize: nil,
            engine: engine,
            features: RuntimeFeatures(
                wow64: capabilities.usesNewWoW64,
                supportsWin32Execution: capabilities.canRunX86,
                supportsWin64Execution: capabilities.canRunX86_64,
                architectureCapabilities: capabilities,
                wineMono: false,
                wineGecko: false,
                d3dmetal: engine == .gamePortingToolkit,
                d3dmetalVersion: engine == .gamePortingToolkit ? readD3DMetalPayloadVersion(inApp: app) : nil,
                d3dmetalVerified: engine == .gamePortingToolkit ? false : nil,
                dxmt: false
            ),
            layout: RuntimeLayout(
                wineExecutable: "Runtime/Wine.app/\(relativeWine)",
                wineServerExecutable: "Runtime/Wine.app/Contents/Resources/wine/bin/wineserver",
                wineBootExecutable: usesGeneratedGPTKWineBoot
                    ? "Support/wineboot"
                    : "Runtime/Wine.app/\(relativeBoot)",
                dependenciesDirectory: "Dependencies",
                supportDirectory: "Support",
                licensesDirectory: "Licenses",
                noticesFile: "Licenses/THIRD_PARTY_NOTICES.txt",
                sbomFile: "SBOM.spdx.json"
            )
        )
    }

    func installedRuntimes() async throws -> [InstalledRuntime] {
        try prepareDirectories()
        let children = try fileManager.contentsOfDirectory(at: runtimesURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        var runtimes: [InstalledRuntime] = []
        for root in children {
            let descriptor = root.appending(path: "installed-runtime.json")
            guard let data = try? Data(contentsOf: descriptor), var runtime = try? JSONDecoder().decode(InstalledRuntime.self, from: data) else { continue }
            if runtime.rootURL != root {
                runtime = relocated(runtime, from: runtime.rootURL, to: root)
            }
            // Runtime packages published by older Boreal builds can still
            // contain the duplicate MoltenVK image. Repair the immutable
            // snapshot before any launch can load both Objective-C class
            // implementations into the same Wine process.
            try normalizeInstalledRuntimePayload(of: runtime)
            let refreshed = refreshingDetectedFeatures(of: runtime)
            var inspected = await revalidateLegacyGPTKRuntime(refreshed)
            inspected.baseIdentity = RuntimeInventory.baseIdentity(for: inspected)
            inspected.graphicsComponents = RuntimeInventory.graphicsComponents(for: inspected, store: componentStore)
            runtimes.append(inspected)
        }
        return runtimes
    }

    func downloadAndInstallGraphicsComponent(
        _ backend: WineGraphicsBackend,
        into runtimeID: String
    ) async throws -> InstalledRuntime {
        let repository: String
        switch backend {
        case .dxvk: repository = "Gcenx/DXVK-macOS"
        case .dxmt: repository = "3Shain/dxmt"
        case .vkd3d:
            return try await downloadAndInstallComponent(.vkd3d, into: runtimeID)
        default:
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "Only DXMT, DXVK and VKD3D-Proton can be installed as optional components.", table: "Errors"))
        }
        guard let releaseURL = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
            throw RuntimeManagerError.invalidManifest
        }
        var request = URLRequest(url: releaseURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Boreal", forHTTPHeaderField: "User-Agent")
        let (releaseData, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw RuntimeManagerError.downloadFailed(String(localized: "The official release service is currently unavailable.", table: "Errors"))
        }
        let release = try JSONDecoder().decode(GitHubRelease.self, from: releaseData)
        let asset = release.assets.first {
            let name = $0.name.lowercased()
            return name.hasSuffix(".tar.gz")
                && !name.contains("builtin")
                && !name.contains("debug")
        } ?? release.assets.first {
            let name = $0.name.lowercased()
            return name.hasSuffix(".zip") && !name.contains("debug")
                && ((backend != .dxmt && backend != .dxvk) || !name.contains("builtin"))
        } ?? release.assets.first {
            let name = $0.name.lowercased()
            return backend == .dxmt && name.hasSuffix(".tar.gz") && name.contains("builtin") && !name.contains("debug")
        }
        guard let asset,
              asset.browserDownloadURL.scheme == "https",
              asset.browserDownloadURL.host == "github.com",
              asset.size > 0,
              asset.size <= 250 * 1_024 * 1_024,
              let digest = verifiedDigest(
                  asset.digest,
                  repository: repository,
                  releaseTag: release.tagName,
                  assetName: asset.name
              ) else {
            throw RuntimeManagerError.downloadFailed(String(localized: "No compatible binary artifact was found in the official \(release.tagName) release.", table: "Errors"))
        }

        try prepareDirectories()
        let transactionRoot = componentStore.rootURL.appending(path: ".downloads/\(UUID().uuidString)", directoryHint: .isDirectory)
        let archive = transactionRoot.appending(path: asset.name)
        let extracted = transactionRoot.appending(path: "package", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: extracted, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: transactionRoot) }
        let artifact = RuntimeArtifact(
            url: asset.browserDownloadURL,
            sha256: digest,
            compressedSize: asset.size
        )
        try await download(artifact, to: archive)
        let actual = try RuntimeSecurity.sha256(of: archive)
        guard actual.caseInsensitiveCompare(digest) == .orderedSame else {
            throw RuntimeManagerError.checksumMismatch(expected: digest, actual: actual)
        }
        try await extractGraphicsArchive(archive, to: extracted)
        return try await installGraphicsComponent(
            backend,
            from: extracted,
            into: runtimeID,
            version: release.tagName,
            sha256: digest,
            compressedSize: asset.size,
            sourceRepository: repository
        )
    }

    func downloadAndInstallLegacyWrapper(
        _ wrapper: LegacyGraphicsWrapper,
        into runtimeID: String
    ) async throws -> InstalledRuntime {
        if wrapper == .borealLegacyGraphics {
            guard let packageRoot = Bundle.main.resourceURL?.appending(
                path: "GraphicsComponents/BorealLegacyGraphics",
                directoryHint: .isDirectory
            ), fileManager.fileExists(atPath: packageRoot.appending(path: "manifest.json").path) else {
                throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The Boreal Legacy Graphics component is not bundled with this app build.", table: "Errors"))
            }
            let digest = try RuntimeSecurity.sha256(ofDirectory: packageRoot)
            return try await installLegacyWrapper(
                wrapper,
                from: packageRoot,
                into: runtimeID,
                version: "bundled-0.1.0",
                sha256: digest,
                compressedSize: nil,
                sourceRepository: "boreal-local"
            )
        }
        let repository: String
        let releaseAsset: (GitHubRelease.Asset) -> Bool
        switch wrapper {
        case .dd7to9:
            repository = "elishacloud/dxwrapper"
            releaseAsset = { $0.name.caseInsensitiveCompare("dxwrapper.zip") == .orderedSame }
        case .dgVoodoo2:
            repository = "dege-diosg/dgVoodoo2"
            releaseAsset = { asset in
                let name = asset.name.lowercased()
                return name.hasPrefix("dgvoodoo2_")
                    && name.hasSuffix(".zip")
                    && !name.contains("_dbg")
                    && !name.contains("_dev")
                    && !name.contains("api")
                    && !name.contains("winmm")
            }
        case .borealLegacyGraphics:
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The bundled Boreal Legacy Graphics component does not use a remote release.", table: "Errors"))
        case .none:
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "Disabled legacy graphics wrappers cannot be downloaded.", table: "Errors"))
        }
        guard let releaseURL = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
            throw RuntimeManagerError.invalidManifest
        }
        var request = URLRequest(url: releaseURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Boreal", forHTTPHeaderField: "User-Agent")
        let (releaseData, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw RuntimeManagerError.downloadFailed(String(localized: "The official \(wrapper.displayName) release service is currently unavailable.", table: "Errors"))
        }
        let release = try JSONDecoder().decode(GitHubRelease.self, from: releaseData)
        guard let asset = release.assets.first(where: releaseAsset),
              asset.browserDownloadURL.scheme == "https",
              asset.browserDownloadURL.host == "github.com",
              asset.size > 0,
              asset.size <= 250 * 1_024 * 1_024,
              let digest = verifiedDigest(asset.digest) else {
            throw RuntimeManagerError.downloadFailed(String(localized: "The official \(wrapper.displayName) release does not contain a verified standard package artifact.", table: "Errors"))
        }

        try prepareDirectories()
        let transactionRoot = componentStore.rootURL.appending(path: ".downloads/legacy-\(UUID().uuidString)", directoryHint: .isDirectory)
        let archive = transactionRoot.appending(path: asset.name)
        let extracted = transactionRoot.appending(path: "package", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: extracted, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: transactionRoot) }
        try await download(
            RuntimeArtifact(url: asset.browserDownloadURL, sha256: digest, compressedSize: asset.size),
            to: archive
        )
        let actual = try RuntimeSecurity.sha256(of: archive)
        guard actual.caseInsensitiveCompare(digest) == .orderedSame else {
            throw RuntimeManagerError.checksumMismatch(expected: digest, actual: actual)
        }
        try await extractGraphicsArchive(archive, to: extracted)
        return try await installLegacyWrapper(
            wrapper,
            from: extracted,
            into: runtimeID,
            version: release.tagName,
            sha256: digest,
            compressedSize: asset.size,
            sourceRepository: repository
        )
    }

    func componentUpdates() async throws -> [RuntimeComponentUpdate] {
        let runtimes = try await installedRuntimes().filter { $0.resolvedEngine == .wine }
        guard !runtimes.isEmpty else { return [] }
        var releases: [RuntimeComponent: GitHubRelease] = [:]
        for component in RuntimeComponent.allCases {
            releases[component] = try await latestRelease(for: component)
        }
        let hosts = runtimes.sorted {
            if $0.wineVersion != $1.wineVersion {
                return isRuntimeVersion($0.wineVersion, newerThan: $1.wineVersion)
            }
            return $0.id < $1.id
        }
        // Downloads publish a shared component once. Legacy embedded copies
        // remain intact, and games keep their pinned component references.
        return RuntimeComponent.allCases.compactMap { component in
            guard let release = releases[component], let runtime = hosts.first else { return nil }
            let installedVersion = componentStore.reference(for: component)?.version
                ?? hosts.compactMap { componentReceipt(component, in: $0)?.version }.first
                ?? hosts.flatMap { $0.graphicsComponents ?? [] }.first {
                    switch component {
                    case .dxmt: $0.backend == .dxmt
                    case .dxvk: $0.backend == .dxvk
                    case .vkd3d: $0.backend == .vkd3d
                    }
                }?.version
            let state: RuntimeComponentUpdate.State = if let installedVersion {
                installedVersion == release.tagName ? .current : .available
            } else {
                .notInstalled
            }
            return RuntimeComponentUpdate(
                runtimeID: runtime.id,
                runtimeName: runtime.inventoryName,
                component: component,
                installedVersion: installedVersion,
                latestVersion: release.tagName,
                state: state
            )
        }
    }

    func downloadAndInstallComponent(_ component: RuntimeComponent, into runtimeID: String) async throws -> InstalledRuntime {
        if component == .dxmt {
            return try await downloadAndInstallGraphicsComponent(.dxmt, into: runtimeID)
        }
        if component == .dxvk {
            return try await downloadAndInstallGraphicsComponent(.dxvk, into: runtimeID)
        }
        let repository = "HansKristian-Work/vkd3d-proton"
        let release = try await latestRelease(for: component)
        guard let asset = release.assets.first(where: {
            let name = $0.name.lowercased()
            return (name.hasSuffix(".tar.zst") || name.hasSuffix(".tar.gz") || name.hasSuffix(".zip"))
                && !name.contains("debug") && !name.contains("source")
        }), asset.browserDownloadURL.scheme == "https", asset.browserDownloadURL.host == "github.com",
            asset.size > 0, asset.size <= 250 * 1_024 * 1_024,
            let digest = verifiedDigest(asset.digest) else {
            throw RuntimeManagerError.downloadFailed(String(localized: "No compatible binary artifact was found in the official \(release.tagName) release.", table: "Errors"))
        }
        try prepareDirectories()
        let transactionRoot = componentStore.rootURL.appending(path: ".downloads/\(UUID().uuidString)", directoryHint: .isDirectory)
        let archive = transactionRoot.appending(path: asset.name)
        let extracted = transactionRoot.appending(path: "package", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: extracted, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: transactionRoot) }
        try await download(RuntimeArtifact(url: asset.browserDownloadURL, sha256: digest, compressedSize: asset.size), to: archive)
        let actual = try RuntimeSecurity.sha256(of: archive)
        guard actual.caseInsensitiveCompare(digest) == .orderedSame else {
            throw RuntimeManagerError.checksumMismatch(expected: digest, actual: actual)
        }
        try await extractComponentArchive(archive, to: extracted)
        return try await installVKD3D(
            from: extracted,
            into: runtimeID,
            version: release.tagName,
            sha256: digest,
            compressedSize: asset.size,
            sourceRepository: repository
        )
    }

    func installUpscalingBridge(
        _ bridge: TemporalUpscalingBridge,
        fromRuntimeID runtimeID: String
    ) async throws -> UpscalingBridgeReference {
        guard bridge == .ngxToMetalFX else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "There is no installable component for the disabled bridge selection.", table: "Errors"))
        }
        try prepareDirectories()
        guard !runtimeID.isEmpty, !runtimeID.contains("/"), !runtimeID.contains(".."),
              let runtime = try await installedRuntimes().first(where: { $0.id == runtimeID }) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The selected runtime is no longer installed.", table: "Errors"))
        }
        guard runtime.resolvedEngine == .gamePortingToolkit else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The NGX → MetalFX bridge is supplied by Game Porting Toolkit and requires a D3DMetal runtime.", table: "Errors"))
        }

        let sourceCandidates = [
            runtime.rootURL.appending(path: "Runtime/Wine.app/Contents/Resources/wine/lib/wine/x86_64-windows", directoryHint: .isDirectory),
            runtime.rootURL.appending(path: "Runtime/Wine.app/Contents/Resources/wine/lib64/wine/x86_64-windows", directoryHint: .isDirectory)
        ]
        let requiredFiles = ["nvngx-on-metalfx.dll", "nvapi64.dll"]
        guard let source = sourceCandidates.first(where: { root in
            requiredFiles.allSatisfy { fileManager.isReadableFile(atPath: root.appending(path: $0).path) }
        }) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "This GPTK runtime does not contain the nvngx-on-metalfx and nvapi64 bridge files.", table: "Errors"))
        }

        let version = "gptk-" + runtime.id
        guard GraphicsComponentStore.isSafeVersion(version) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The GPTK bridge version contains an unsafe path.", table: "Errors"))
        }
        let destination = componentStore.upscalingComponentURL(bridge, version: version)
        let staging = componentStore.rootURL.appending(path: ".installing/" + UUID().uuidString, directoryHint: .isDirectory)
        let existingDigest = componentStore.upscalingReference(for: bridge, version: version, fileManager: fileManager)
        if let existingDigest {
            if componentStore.contains(existingDigest, fileManager: fileManager) {
                return existingDigest
            }
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The existing GPTK bridge snapshot is incomplete and cannot be replaced in place.", table: "Errors"))
        }

        var published = false
        do {
            let destinationFolder = staging.appending(path: "x64-windows", directoryHint: .isDirectory)
            try fileManager.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
            let windowsFiles: [(source: String, destination: String)] = [
                // GPTK keeps the bridge under its descriptive name. Wine games
                // request the normal NGX entry point, so the managed snapshot
                // publishes the bridge as nvngx.dll.
                ("nvngx-on-metalfx.dll", "nvngx.dll"),
                ("nvapi64.dll", "nvapi64.dll")
            ]
            for file in windowsFiles {
                try fileManager.copyItem(
                    at: source.appending(path: file.source),
                    to: destinationFolder.appending(path: file.destination)
                )
            }
            let unixSource = source.appending(path: "../x86_64-unix/nvngx-on-metalfx.so").standardizedFileURL
            var installedFiles = windowsFiles.map { "x64-windows/\($0.destination)" }
            if fileManager.isReadableFile(atPath: unixSource.path) {
                let unixFolder = staging.appending(path: "x64-unix", directoryHint: .isDirectory)
                try fileManager.createDirectory(at: unixFolder, withIntermediateDirectories: true)
                try fileManager.copyItem(at: unixSource, to: unixFolder.appending(path: "nvngx.so"))
                installedFiles.append("x64-unix/nvngx.so")
            }
            let digest = try RuntimeSecurity.sha256(ofDirectory: staging)
            installedFiles.sort()
            let receipt = UpscalingBridgeReceipt(
                bridge: bridge,
                version: version,
                sourceRuntimeID: runtime.id,
                installedAt: Date(),
                sha256: digest,
                installedFiles: installedFiles
            )
            try makeEncoder().encode(receipt).write(to: staging.appending(path: "bridge.json"), options: .atomic)
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.moveItem(at: staging, to: destination)
            published = true
            try makeImmutable(destination)
            return UpscalingBridgeReference(
                bridge: bridge,
                version: version,
                sha256: digest,
                installedFiles: installedFiles
            )
        } catch {
            try? fileManager.removeItem(at: staging)
            if published {
                try? makeWritable(destination)
                try? fileManager.removeItem(at: destination)
            }
            throw error
        }
    }

    func upscalingBridgeReferences(_ bridge: TemporalUpscalingBridge) async throws -> [UpscalingBridgeReference] {
        try prepareDirectories()
        return componentStore.upscalingReferences(for: bridge, fileManager: fileManager)
    }

    func installGraphicsComponent(
        _ backend: WineGraphicsBackend,
        from source: URL,
        into runtimeID: String
    ) async throws -> InstalledRuntime {
        try prepareDirectories()
        guard backend == .dxmt || backend == .dxvk else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "Only DXMT and DXVK component packages can be imported.", table: "Errors"))
        }
        guard !runtimeID.isEmpty, !runtimeID.contains("/"), !runtimeID.contains("..") else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The target runtime identifier is unsafe.", table: "Errors"))
        }
        guard let runtime = try await installedRuntimes().first(where: { $0.id == runtimeID }) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The selected runtime is no longer installed.", table: "Errors"))
        }
        guard runtime.resolvedEngine == .wine else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "DXMT and DXVK packages require a Wine runtime. D3DMetal is supplied by Game Porting Toolkit.", table: "Errors"))
        }
        if backend == .dxmt {
            #if !arch(arm64)
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "DXMT currently requires an Apple silicon Mac.", table: "Errors"))
            #endif
            guard ProcessInfo.processInfo.isOperatingSystemAtLeast(
                OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)
            ) else {
                throw RuntimeManagerError.localRuntimeInvalid(String(localized: "DXMT requires macOS 14 or later.", table: "Errors"))
            }
        }

        let source = source.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The selected graphics package no longer exists.", table: "Errors"))
        }
        let extractionRoot: URL?
        let packageRoot: URL
        if isDirectory.boolValue {
            extractionRoot = nil
            packageRoot = source
        } else if source.pathExtension.lowercased() == "zip" {
            let root = componentStore.rootURL.appending(path: ".downloads/import-\(UUID().uuidString)", directoryHint: .isDirectory)
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            extractionRoot = root
            packageRoot = root.appending(path: "package", directoryHint: .isDirectory)
            try fileManager.createDirectory(at: packageRoot, withIntermediateDirectories: true)
            let request = ProcessLaunchRequest(
                executable: URL(fileURLWithPath: "/usr/bin/ditto"),
                arguments: ["-x", "-k", source.path, packageRoot.path],
                environment: ProcessInfo.processInfo.environment,
                currentDirectory: root,
                stdoutLog: root.appending(path: "extract.stdout.log"),
                stderrLog: root.appending(path: "extract.stderr.log")
            )
            let receipt = try await processExecutor.launch(request)
            let result = try await processExecutor.waitForExit(receipt.id)
            guard result.exitCode == 0 else {
                try? fileManager.removeItem(at: root)
                throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The ZIP archive could not be extracted safely.", table: "Errors"))
            }
        } else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "Choose an extracted package folder or a ZIP archive.", table: "Errors"))
        }
        defer { if let extractionRoot { try? fileManager.removeItem(at: extractionRoot) } }
        let digest = try RuntimeSecurity.sha256(ofDirectory: packageRoot)
        guard digest.count == 64 else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The graphics package could not be fingerprinted safely.", table: "Errors"))
        }
        return try await installGraphicsComponent(
            backend,
            from: packageRoot,
            into: runtimeID,
            version: "imported-\(digest.prefix(16))",
            sha256: digest,
            compressedSize: nil,
            sourceRepository: "local-import"
        )
    }

    func installLegacyWrapper(
        _ wrapper: LegacyGraphicsWrapper,
        from source: URL,
        into runtimeID: String
    ) async throws -> InstalledRuntime {
        try prepareDirectories()
        guard wrapper != .none else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "Disabled legacy graphics wrappers cannot be imported.", table: "Errors"))
        }
        guard !runtimeID.isEmpty, !runtimeID.contains("/"), !runtimeID.contains(".."),
              let runtime = try await installedRuntimes().first(where: { $0.id == runtimeID }),
              runtime.resolvedEngine == .wine else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "\(wrapper.displayName) requires an installed Wine runtime.", table: "Errors"))
        }

        let source = source.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The selected \(wrapper.displayName) package no longer exists.", table: "Errors"))
        }
        let extractionRoot: URL?
        let packageRoot: URL
        if isDirectory.boolValue {
            extractionRoot = nil
            packageRoot = source
        } else if source.pathExtension.caseInsensitiveCompare("zip") == .orderedSame {
            let root = componentStore.rootURL.appending(path: ".downloads/import-legacy-\(UUID().uuidString)", directoryHint: .isDirectory)
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            extractionRoot = root
            packageRoot = root.appending(path: "package", directoryHint: .isDirectory)
            try fileManager.createDirectory(at: packageRoot, withIntermediateDirectories: true)
            let request = ProcessLaunchRequest(
                executable: URL(fileURLWithPath: "/usr/bin/ditto"),
                arguments: ["-x", "-k", source.path, packageRoot.path],
                environment: ProcessInfo.processInfo.environment,
                currentDirectory: root,
                stdoutLog: root.appending(path: "extract.stdout.log"),
                stderrLog: root.appending(path: "extract.stderr.log")
            )
            let receipt = try await processExecutor.launch(request)
            let result = try await processExecutor.waitForExit(receipt.id)
            guard result.exitCode == 0 else {
                try? fileManager.removeItem(at: root)
                throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The \(wrapper.displayName) ZIP archive could not be extracted safely.", table: "Errors"))
            }
        } else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "Choose an extracted \(wrapper.displayName) package folder or a ZIP archive.", table: "Errors"))
        }
        defer { if let extractionRoot { try? fileManager.removeItem(at: extractionRoot) } }
        let digest = try RuntimeSecurity.sha256(ofDirectory: packageRoot)
        return try await installLegacyWrapper(
            wrapper,
            from: packageRoot,
            into: runtimeID,
            version: "imported-\(digest.prefix(16))",
            sha256: digest,
            compressedSize: nil,
            sourceRepository: "local-import"
        )
    }

    private func installGraphicsComponent(
        _ backend: WineGraphicsBackend,
        from packageRoot: URL,
        into runtimeID: String,
        version: String,
        sha256: String,
        compressedSize: Int64?,
        sourceRepository: String
    ) async throws -> InstalledRuntime {
        guard let runtime = try await installedRuntimes().first(where: { $0.id == runtimeID }) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The selected runtime is no longer installed.", table: "Errors"))
        }
        let discovered = try discoverGraphicsLibraries(in: packageRoot, backend: backend)
        let discoveredUnix = backend == .dxmt
            ? try discoverDXMTUnixLibraries(in: packageRoot)
            : []
        if backend == .dxvk {
            for library in discovered {
                try GraphicsBackendManager.validateNativeDXVKLibrary(library.url)
            }
        }
        guard !discovered.isEmpty else {
            throw RuntimeManagerError.localRuntimeInvalid(
                String(localized: "The selected package does not contain compiled \(backend.displayName) DLLs. Choose a release/build artifact, not the project source folder.", table: "Errors")
            )
        }
        let required = backend == .dxmt
            ? Set(["dxgi.dll", "d3d11.dll", "winemetal.dll"])
            : Set(["d3d10core.dll", "d3d11.dll"])
        let names64 = Set(discovered.filter { $0.architecture == .x86_64 }.map { $0.url.lastPathComponent.lowercased() })
        guard required.isSubset(of: names64) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The package is incomplete. Required 64-bit libraries: \(required.sorted().joined(separator: ", ")).", table: "Errors"))
        }
        if backend == .dxmt,
           runtime.features?.resolvedArchitectureCapabilities.canRunX86 == true {
            let names32 = Set(discovered.filter { $0.architecture == .x86 }.map { $0.url.lastPathComponent.lowercased() })
            let required32 = Set(["dxgi.dll", "d3d11.dll", "winemetal.dll"])
            guard required32.isSubset(of: names32) else {
                throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The package is incomplete. Required 32-bit libraries: \(required32.sorted().joined(separator: ", ")).", table: "Errors"))
            }
        }
        if backend == .dxmt, discoveredUnix.isEmpty {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The DXMT package is incomplete. Required 64-bit Unix library: winemetal.so.", table: "Errors"))
        }

        let component = backend == .dxmt ? RuntimeComponent.dxmt : .dxvk
        guard GraphicsComponentStore.isSafeVersion(version) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The component release version contains an unsafe path.", table: "Errors"))
        }
        let destination = componentStore.componentURL(component, version: version)
        let staging = componentStore.rootURL.appending(path: ".installing/\(UUID().uuidString)", directoryHint: .isDirectory)
        guard !fileManager.fileExists(atPath: destination.path) else {
            if componentStore.contains(
                GraphicsComponentReference(component: component, version: version, sha256: sha256, installedFiles: []),
                fileManager: fileManager
            ) {
                return refreshingDetectedFeatures(of: runtime)
            }
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "An immutable \(backend.displayName) component with version \(version) is already installed with a different digest.", table: "Errors"))
        }
        var published = false
        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            var installedFiles: [String] = []
            var installedFileSHA256: [String: String] = [:]
            for library in discovered {
                let architectureFolder = library.architecture == .x86 ? "x32" : "x64"
                let folder = staging.appending(path: architectureFolder, directoryHint: .isDirectory)
                try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
                let relative = "\(architectureFolder)/\(library.url.lastPathComponent.lowercased())"
                let installedURL = staging.appending(path: relative)
                try fileManager.copyItem(at: library.url, to: installedURL)
                installedFiles.append(relative)
                installedFileSHA256[relative] = try RuntimeSecurity.sha256(of: installedURL)
            }
            if backend == .dxmt {
                let unixFolder = staging.appending(path: "x64-unix", directoryHint: .isDirectory)
                try fileManager.createDirectory(at: unixFolder, withIntermediateDirectories: true)
                for library in discoveredUnix {
                    let relative = "x64-unix/winemetal.so"
                    let installedURL = staging.appending(path: relative)
                    try fileManager.copyItem(at: library, to: installedURL)
                    installedFiles.append(relative)
                    installedFileSHA256[relative] = try RuntimeSecurity.sha256(of: installedURL)
                }
            }
            let receipt = RuntimeComponentReceipt(
                component: component,
                version: version,
                sourceRepository: sourceRepository,
                installedAt: Date(),
                sha256: sha256,
                compressedSize: compressedSize,
                installedFiles: installedFiles.sorted(),
                installedFileSHA256: installedFileSHA256
            )
            try makeEncoder().encode(receipt).write(to: staging.appending(path: "component.json"), options: .atomic)
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.moveItem(at: staging, to: destination)
            published = true
            try makeImmutable(destination)
            let refreshed = refreshingDetectedFeatures(of: runtime)
            guard backend != .dxmt else {
                let architectures: [WindowsExecutableArchitecture] = [
                    .x86_64,
                    runtime.features?.resolvedArchitectureCapabilities.canRunX86 == true ? .x86 : nil
                ].compactMap { $0 }
                var verifiedArchitectures = Set<WindowsExecutableArchitecture>()
                for architecture in architectures {
                    let result = try await d3d11SelfTest(
                        runtimeID: runtimeID,
                        backend: .dxmt,
                        architecture: architecture
                    )
                    guard result.passed else {
                        throw graphicsProbeValidationError(result, runtime: refreshed, executable: nil)
                    }
                    verifiedArchitectures.insert(architecture)
                }
                var features = refreshed.features ?? RuntimeFeatures(
                    wow64: false,
                    wineMono: false,
                    wineGecko: false,
                    d3dmetal: false,
                    dxmt: true
                )
                features.d3d11Verified = true
                features.d3d11VerifiedArchitectures = verifiedArchitectures
                let verifiedRuntime = runtimeWithFeatures(refreshed, features: features)
                return try persistRuntimeFeatures(features, for: verifiedRuntime)
            }
            return refreshed
        } catch {
            try? fileManager.removeItem(at: staging)
            if published {
                try? makeWritable(destination)
                try? fileManager.removeItem(at: destination)
            }
            throw error
        }
    }

    private func installLegacyWrapper(
        _ wrapper: LegacyGraphicsWrapper,
        from packageRoot: URL,
        into runtimeID: String,
        version: String,
        sha256: String,
        compressedSize: Int64?,
        sourceRepository: String
    ) async throws -> InstalledRuntime {
        guard wrapper != .none,
              let runtime = try await installedRuntimes().first(where: { $0.id == runtimeID }),
              runtime.resolvedEngine == .wine else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "\(wrapper.displayName) requires an installed Wine runtime.", table: "Errors"))
        }
        guard GraphicsComponentStore.isSafeVersion(version) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The \(wrapper.displayName) release version contains an unsafe path.", table: "Errors"))
        }

        let sourceFilesByArchitecture: [String: [String: URL]]
        let supportedAPIsByArchitecture: [String: [String]]
        let manifestFiles: [String]?
        let manifestFilesByAPI: [String: [String]]?
        switch wrapper {
        case .dd7to9:
            let sourceFiles = try discoverDd7to9Files(in: packageRoot)
            sourceFilesByArchitecture = ["x86": sourceFiles]
            supportedAPIsByArchitecture = ["x86": [LegacyGraphicsAPI.directDraw.rawValue]]
            manifestFiles = ["ddraw.dll", "dxwrapper.dll", "dxwrapper.ini"]
            manifestFilesByAPI = nil
        case .dgVoodoo2:
            let sourceFiles = try discoverDgVoodooFiles(in: packageRoot)
            guard !sourceFiles.isEmpty else {
                throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The dgVoodoo2 package does not contain supported Windows DLLs.", table: "Errors"))
            }
            sourceFilesByArchitecture = sourceFiles
            supportedAPIsByArchitecture = sourceFiles.mapValues { files in
                LegacyGraphicsAPI.allCases.compactMap { api in
                    files["\(api.libraryName).dll"] == nil ? nil : api.rawValue
                }
            }
            manifestFiles = nil
            manifestFilesByAPI = Dictionary(uniqueKeysWithValues: LegacyGraphicsAPI.allCases.compactMap { api in
                let fileName = "\(api.libraryName).dll"
                guard sourceFiles.values.contains(where: { $0[fileName] != nil }) else { return nil }
                return (api.rawValue, [fileName])
            })
        case .borealLegacyGraphics:
            let library = packageRoot.appending(path: "x86/ddraw.dll")
            guard fileManager.isReadableFile(atPath: library.path),
                  WindowsExecutableArchitecture.inspect(library) == .x86 else {
                throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The bundled Boreal Legacy Graphics component is missing its 32-bit ddraw.dll.", table: "Errors"))
            }
            sourceFilesByArchitecture = ["x86": ["ddraw.dll": library]]
            supportedAPIsByArchitecture = ["x86": [LegacyGraphicsAPI.directDraw.rawValue]]
            manifestFiles = nil
            manifestFilesByAPI = [LegacyGraphicsAPI.directDraw.rawValue: ["ddraw.dll"]]
        case .none:
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "Disabled legacy graphics wrappers cannot be installed.", table: "Errors"))
        }
        let supportedAPIs = LegacyGraphicsAPI.allCases.filter { api in
            supportedAPIsByArchitecture.values.contains { $0.contains(api.rawValue) }
        }
        guard !supportedAPIs.isEmpty else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The \(wrapper.displayName) package does not contain a supported API entry point.", table: "Errors"))
        }
        if wrapper == .borealLegacyGraphics {
            do {
                try LegacyWrapperManager.ensureBorealHostShim(
                    componentRoot: packageRoot,
                    runtime: runtime
                )
            } catch {
                throw RuntimeManagerError.localRuntimeInvalid(error.localizedDescription)
            }
        }
        let destination = LegacyWrapperManager.componentStorageURL(
            for: wrapper,
            version: version,
            runtime: runtime
        )
        let expectedFiles = sourceFilesByArchitecture.flatMap { architecture, files in
            files.keys.map { "\(architecture)/\($0)" }
        }
        if fileManager.fileExists(atPath: destination.path) {
            let manifestURL = destination.appending(path: "manifest.json")
            if let data = try? Data(contentsOf: manifestURL),
               let manifest = try? JSONDecoder().decode(LegacyWrapperComponentManifest.self, from: data),
               manifest.id.caseInsensitiveCompare(wrapper.rawValue) == .orderedSame,
               manifest.version == version,
               expectedFiles.allSatisfy({
                   fileManager.fileExists(atPath: destination.appending(path: $0).path)
               }) {
                return refreshingDetectedFeatures(of: runtime)
            }
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "A \(wrapper.displayName) component with version \(version) is already installed with a different payload.", table: "Errors"))
        }

        let staging = componentStore.rootURL.appending(path: ".installing/legacy-\(UUID().uuidString)", directoryHint: .isDirectory)
        var published = false
        do {
            for (architecture, sourceFiles) in sourceFilesByArchitecture {
                let stagingArchitecture = staging.appending(path: architecture, directoryHint: .isDirectory)
                try fileManager.createDirectory(at: stagingArchitecture, withIntermediateDirectories: true)
                for (name, source) in sourceFiles {
                    try fileManager.copyItem(at: source, to: stagingArchitecture.appending(path: name))
                }
            }
            let manifest = LegacyWrapperComponentManifest(
                id: wrapper.rawValue,
                version: version,
                architectures: sourceFilesByArchitecture.keys.sorted(),
                supportedAPIs: supportedAPIs,
                files: manifestFiles,
                filesByAPI: manifestFilesByAPI,
                supportedAPIsByArchitecture: wrapper == .dgVoodoo2 ? supportedAPIsByArchitecture : nil,
                sourceRepository: sourceRepository,
                sha256: sha256,
                compressedSize: compressedSize
            )
            try makeEncoder().encode(manifest).write(to: staging.appending(path: "manifest.json"), options: .atomic)
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.moveItem(at: staging, to: destination)
            published = true
            try makeImmutable(destination)
            return refreshingDetectedFeatures(of: runtime)
        } catch {
            try? fileManager.removeItem(at: staging)
            if published {
                try? makeWritable(destination)
                try? fileManager.removeItem(at: destination)
            }
            throw error
        }
    }

    private func installVKD3D(
        from source: URL,
        into runtimeID: String,
        version: String,
        sha256: String,
        compressedSize: Int64?,
        sourceRepository: String
    ) async throws -> InstalledRuntime {
        try prepareDirectories()
        guard !runtimeID.isEmpty, !runtimeID.contains("/"), !runtimeID.contains(".."),
              let runtime = try await installedRuntimes().first(where: { $0.id == runtimeID }),
              runtime.resolvedEngine == .wine else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "VKD3D-Proton requires an installed Wine runtime.", table: "Errors"))
        }
        let libraries = try discoverComponentLibraries(
            in: source,
            names: ["d3d12.dll", "d3d12core.dll"]
        )
        let x64Names = Set(libraries.filter { $0.architecture == .x86_64 }.map { $0.url.lastPathComponent.lowercased() })
        guard x64Names.contains("d3d12.dll") else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The package does not contain a compiled 64-bit d3d12.dll.", table: "Errors"))
        }
        let component = RuntimeComponent.vkd3d
        guard GraphicsComponentStore.isSafeVersion(version) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The component release version contains an unsafe path.", table: "Errors"))
        }
        let destination = componentStore.componentURL(component, version: version)
        let staging = componentStore.rootURL.appending(path: ".installing/\(UUID().uuidString)", directoryHint: .isDirectory)
        guard !fileManager.fileExists(atPath: destination.path) else {
            if componentStore.contains(
                GraphicsComponentReference(component: component, version: version, sha256: sha256, installedFiles: []),
                fileManager: fileManager
            ) {
                return refreshingDetectedFeatures(of: runtime)
            }
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "An immutable VKD3D-Proton component with version \(version) is already installed with a different digest.", table: "Errors"))
        }
        var published = false
        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            var installedFiles: [String] = []
            var installedFileSHA256: [String: String] = [:]
            for library in libraries {
                let architectureFolder = library.architecture == .x86 ? "x32" : "x64"
                let folder = staging.appending(path: architectureFolder, directoryHint: .isDirectory)
                try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
                let relative = "\(architectureFolder)/\(library.url.lastPathComponent.lowercased())"
                let installedURL = staging.appending(path: relative)
                try fileManager.copyItem(at: library.url, to: installedURL)
                installedFiles.append(relative)
                installedFileSHA256[relative] = try RuntimeSecurity.sha256(of: installedURL)
            }
            let receipt = RuntimeComponentReceipt(
                component: component,
                version: version,
                sourceRepository: sourceRepository,
                installedAt: Date(),
                sha256: sha256,
                compressedSize: compressedSize,
                installedFiles: installedFiles.sorted(),
                installedFileSHA256: installedFileSHA256
            )
            try makeEncoder().encode(receipt).write(to: staging.appending(path: "component.json"), options: .atomic)
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.moveItem(at: staging, to: destination)
            published = true
            try makeImmutable(destination)
            return refreshingDetectedFeatures(of: runtime)
        } catch {
            try? fileManager.removeItem(at: staging)
            if published {
                try? makeWritable(destination)
                try? fileManager.removeItem(at: destination)
            }
            throw error
        }
    }

    func importLocalRuntime(_ candidate: LocalRuntimeCandidate) async throws -> InstalledRuntime {
        try await importLocalRuntime(candidate, requiresApplicationsFolder: true)
    }

    func importSelectedLocalRuntime(_ candidate: LocalRuntimeCandidate) async throws -> InstalledRuntime {
        try await importLocalRuntime(candidate, requiresApplicationsFolder: false)
    }

    func buildMSyncRuntime(dependencyPrefix: URL?, progress: @escaping @Sendable (String) async -> Void) async throws -> InstalledRuntime {
        try prepareDirectories()
        let id = localRuntimeID(name: "Wine MSync", version: WineMSyncBuilder.wineVersion, architecture: .x86_64)
        guard !fileManager.fileExists(atPath: runtimesURL.appending(path: id).path) else {
            throw RuntimeManagerError.alreadyInstalled(id)
        }
        let buildID = UUID().uuidString
        // GNU make's Wine source paths must not include Application Support's
        // spaces. Compiler outputs live in a private temporary directory;
        // diagnostics are retained in Application Support.
        let workspace = fileManager.temporaryDirectory
            .appending(path: "Boreal-MSync-\(buildID)", directoryHint: .isDirectory)
        let logs = runtimesURL.deletingLastPathComponent()
            .appending(path: "RuntimeBuilds/MSync-\(buildID)/Logs", directoryHint: .isDirectory)
        let builder = WineMSyncBuilder(executor: processExecutor, session: session)
        let app = try await builder.build(in: workspace, dependencyPrefix: dependencyPrefix, logs: logs, progress: progress)
        guard var candidate = makeLocalRuntimeCandidate(at: app) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The compiled MSync runtime is incomplete. Build logs: \(logs.path)", table: "Errors"))
        }
        let runtime = InstalledRuntime(
            id: candidate.id, displayName: candidate.displayName, wineVersion: candidate.wineVersion,
            rootURL: workspace,
            wineExecutable: app.appending(path: String(candidate.layout.wineExecutable.dropFirst("Runtime/Wine.app/".count))),
            wineServerExecutable: app.appending(path: String(candidate.layout.wineServerExecutable.dropFirst("Runtime/Wine.app/".count))),
            wineBootExecutable: app.appending(path: String(candidate.layout.wineBootExecutable.dropFirst("Runtime/Wine.app/".count))),
            architecture: candidate.architecture, requirements: candidate.requirements,
            origin: .localImport, engine: .wine, features: candidate.features
        )
        let synchronization = detectedSynchronization(in: runtime)
        guard synchronization.msync else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The compiled server and client do not both contain MSync. Build logs: \(logs.path)", table: "Errors"))
        }
        candidate.features.esync = synchronization.esync
        candidate.features.msync = synchronization.msync
        await progress(String(localized: "Verifying MSync in an isolated Windows environment…"))
        try await verifyMSync(runtimeWithFeatures(runtime, features: candidate.features), workspace: workspace, logs: logs)
        await progress(String(localized: "Importing and validating the Wine MSync runtime…"))
        let installed = try await importSelectedLocalRuntime(candidate)
        // Sources and the patch remain in the imported app. Retain logs, but
        // release the expensive compiler outputs after successful publication.
        try? fileManager.removeItem(at: workspace)
        return refreshingDetectedFeatures(of: installed)
    }

    private func verifyMSync(_ runtime: InstalledRuntime, workspace: URL, logs: URL) async throws {
        let prefix = workspace.appending(path: "MSync-Probe", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: prefix, withIntermediateDirectories: true)
        var environment = runtimeEnvironment(runtime)
        environment["WINEPREFIX"] = prefix.path
        environment["WINEMSYNC"] = "1"
        environment["WINEDEBUG"] = "-all"
        // This probe checks Wine/MSync startup, without interactive downloads
        // of optional Mono and Gecko components in its disposable prefix.
        environment["WINEDLLOVERRIDES"] = "mscoree,mshtml=d"
        // The devel recipe contains MSync without ESync.
        let request = ProcessLaunchRequest(
            executable: runtime.wineExecutable, arguments: ["wineboot", "--init"],
            environment: environment, currentDirectory: prefix,
            stdoutLog: logs.appending(path: "msync-probe.stdout.log"),
            stderrLog: logs.appending(path: "msync-probe.stderr.log")
        )
        do {
            let receipt = try await processExecutor.launch(request)
            let executor = processExecutor
            let watchdog = Task {
                do {
                    try await Task.sleep(for: .seconds(120))
                    try await executor.forceTerminate(receipt.id)
                } catch { }
            }
            defer { watchdog.cancel() }
            let result = try await processExecutor.waitForExit(receipt.id)
            let output = (try? String(contentsOf: request.stderrLog, encoding: .utf8)) ?? ""
            guard result.exitCode == 0, output.contains("msync: up and running.") else {
                let reason = output.contains("msync: up and running.")
                    ? String(localized: "MSync started, but Wine failed to initialize the isolated prefix.", table: "Errors")
                    : String(localized: "MSync did not confirm startup in the isolated prefix.", table: "Errors")
                let diagnostics = output.split(separator: "\n").suffix(12).joined(separator: "\n")
                throw RuntimeManagerError.localRuntimeInvalid(String(localized: "\(reason) Exit code: \(String(result.exitCode)).\n\(diagnostics)\nLogs: \(logs.path)", table: "Errors"))
            }
        } catch {
            await stopWineServer(runtime, environment: environment, prefix: prefix)
            throw error
        }
        await stopWineServer(runtime, environment: environment, prefix: prefix)
        try? fileManager.removeItem(at: prefix)
    }

    func importSelectedGPTKRuntime(from source: URL) async throws -> InstalledRuntime {
        let source = source.standardizedFileURL
        if source.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
            let candidate = try await localRuntimeCandidate(at: source)
            // An app bundle already owns its Wine loader and its matching
            // D3DMetal integration. Importing it as a graphics overlay onto a
            // different Wine build can mix incompatible Wine/D3DMetal ABIs
            // and make the D3D11 probe exit before either marker is emitted.
            // Only a standalone GPTK 4 `lib`/`redist/lib` tree is an overlay.
            return try await importSelectedLocalRuntime(candidate)
        }

        // Apple has shipped the evaluation environment in both an extracted
        // `redist/lib` tree and a folder whose `lib` directory is already at
        // the selected root. Resolve the payload layout before validating it;
        // otherwise a valid GPTK 4 download fails before D3DMetal is tested.
        let payloadLibrary = try gptk4PayloadLibrary(at: source)
        try validateGPTK4Payload(in: payloadLibrary)
        let d3dMetalInfo = payloadLibrary.appending(
            path: "external/D3DMetal.framework/Versions/A/Resources/Info.plist"
        )
        guard fileManager.fileExists(atPath: d3dMetalInfo.path),
              fileManager.fileExists(atPath: payloadLibrary.appending(path: "external/D3DMetal.framework/Versions/A/D3DMetal").path) else {
            throw RuntimeManagerError.localRuntimeInvalid(
                String(localized: "The selected folder is not an Apple evaluation environment with a complete D3DMetal lib payload.", table: "Errors")
            )
        }
        guard let d3dMetalVersion = try? readD3DMetalPayloadVersion(from: payloadLibrary),
              let majorVersion = runtimeMajorVersion(d3dMetalVersion), majorVersion >= 4 else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The selected evaluation environment does not report D3DMetal 4 or newer.", table: "Errors"))
        }

        return try await importGPTKGraphicsOverlay(
            from: payloadLibrary,
            version: d3dMetalVersion
        )
    }

    private func gptk4PayloadLibrary(at source: URL) throws -> URL {
        let candidates = [
            source.appending(path: "redist/lib", directoryHint: .isDirectory),
            source.appending(path: "lib", directoryHint: .isDirectory),
            source
        ]
        let marker = "external/D3DMetal.framework/D3DMetal"
        guard let payload = candidates.first(where: {
            fileManager.isReadableFile(atPath: $0.appending(path: marker).path)
        }) else {
            throw RuntimeManagerError.localRuntimeInvalid(
                String(localized: "The selected folder is not an Apple evaluation environment with a complete D3DMetal lib payload.", table: "Errors")
            )
        }
        return payload
    }

    private func importGPTKGraphicsOverlay(
        from payloadLibrary: URL,
        version d3dMetalVersion: String
    ) async throws -> InstalledRuntime {
        let base = try await compatibleWineBase()
        guard base.architecture == .x86_64 else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "GPTK 4 D3DMetal requires an x86_64 GPTK host or GPTK-capable Wine 11.17 or newer base runtime.", table: "Errors"))
        }
        try validateGPTK4Payload(in: payloadLibrary)
        try prepareDirectories()

        let displayName = "\(base.isGPTKHost ? "GPTK" : "Wine") \(base.wineVersion) + D3DMetal \(d3dMetalVersion)"
        let composedID = localRuntimeID(
            name: "wine-\(base.wineVersion)-d3dmetal",
            version: d3dMetalVersion,
            architecture: base.architecture
        )
        let destination = runtimesURL.appending(path: composedID, directoryHint: .isDirectory)
        if let existing = try await installedRuntimes().first(where: { $0.id == composedID }) {
            return existing
        }

        let stagingApp = runtimesURL.appending(
            path: ".installing/gptk-overlay-\(UUID().uuidString).app",
            directoryHint: .isDirectory
        )
        defer { try? fileManager.removeItem(at: stagingApp) }
        do {
            try fileManager.copyItem(at: base.sourceAppURL, to: stagingApp)
            let wineLibraries = stagingApp.appending(
                path: "Contents/Resources/wine/lib",
                directoryHint: .isDirectory
            )
            try overlayGPTKGraphicsPayload(
                from: payloadLibrary,
                into: wineLibraries,
                includeWineGraphics: !base.isGPTKHost
            )
            try validateGPTK4Payload(in: wineLibraries)
            try validateD3DMetalCodeSignature(in: stagingApp)

            let candidate = LocalRuntimeCandidate(
                id: composedID,
                displayName: displayName,
                wineVersion: base.wineVersion,
                appURL: stagingApp,
                architecture: base.architecture,
                requirements: base.requirements,
                minimumMacOS: base.minimumMacOS,
                estimatedSize: nil,
                engine: .gamePortingToolkit,
                features: RuntimeFeatures(
                    wow64: base.features.wow64,
                    supportsWin32Execution: base.features.supportsWin32Execution,
                    supportsWin64Execution: base.features.supportsWin64Execution,
                    architectureCapabilities: base.features.architectureCapabilities,
                    wineMono: base.features.wineMono,
                    wineGecko: base.features.wineGecko,
                    d3dmetal: true,
                    d3dmetalVersion: d3dMetalVersion,
                    d3dmetalVerified: false,
                    dxmt: false
                ),
                layout: base.layout,
                hostEngine: base.isGPTKHost ? .gamePortingToolkit : .wine
            )
            try validateGPTK4Candidate(candidate)
            guard !fileManager.fileExists(atPath: destination.path) else {
                throw RuntimeManagerError.alreadyInstalled(composedID)
            }
            return try await importSelectedLocalRuntime(candidate)
        } catch {
            throw error
        }
    }

    private func validateD3DMetalCodeSignature(in app: URL) throws {
        let framework = app.appending(
            path: "Contents/Resources/wine/lib/external/D3DMetal.framework",
            directoryHint: .isDirectory
        )
        try validateD3DMetalCodeSignature(at: framework)
    }

    private func validateD3DMetalCodeSignature(at framework: URL) throws {
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(framework as CFURL, [], &staticCode)
        guard createStatus == errSecSuccess, let staticCode else {
            throw RuntimeManagerError.localRuntimeInvalid(
                String(localized: "D3DMetal could not be inspected (code-signing status \(String(createStatus))). Download a fresh Game Porting Toolkit evaluation environment from Apple.", table: "Errors")
            )
        }
        let validationStatus = SecStaticCodeCheckValidity(
            staticCode,
            SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures),
            nil
        )
        guard validationStatus == errSecSuccess || isAppleEvaluationD3DMetal(staticCode, status: validationStatus) else {
            throw RuntimeManagerError.localRuntimeInvalid(
                String(localized: "D3DMetal failed Apple code-signing validation (status \(String(validationStatus))). Download and extract a fresh Game Porting Toolkit evaluation environment, then import that folder again.", table: "Errors")
            )
        }
    }

    private func isAppleEvaluationD3DMetal(_ staticCode: SecStaticCode, status: OSStatus) -> Bool {
        // Apple's GPTK evaluation framework carries an embedded Apple
        // D3DMetal signature, but its evaluation certificate is not trusted by
        // every macOS installation. Keep strict validation as the first path;
        // for this one documented trust-only failure, require the signed
        // identifier before allowing the runtime smoke test to decide whether
        // the payload is actually usable.
        guard status == CSSMERR_TP_NOT_TRUSTED else { return false }
        var signingInformation: CFDictionary?
        let informationStatus = SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &signingInformation
        )
        guard informationStatus == errSecSuccess,
              let information = signingInformation as? [String: Any],
              let identifier = information[kSecCodeInfoIdentifier as String] as? String else {
            return false
        }
        return identifier == "com.apple.D3DMetal"
    }

    private func validateGPTK4Candidate(_ candidate: LocalRuntimeCandidate) throws {
        guard candidate.engine == .gamePortingToolkit, candidate.features.d3dmetal else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The selected runtime is not a Game Porting Toolkit D3DMetal environment.", table: "Errors"))
        }
        guard let d3dMetalVersion = candidate.features.d3dmetalVersion,
              let majorVersion = runtimeMajorVersion(d3dMetalVersion), majorVersion >= 4 else {
            throw RuntimeManagerError.localRuntimeInvalid(
                String(localized: "Select Game Porting Toolkit 4 or newer. The selected D3DMetal payload version could not be verified.", table: "Errors")
            )
        }
    }

    private func validateGPTK4Payload(in libraryRoot: URL) throws {
        let requiredPaths = [
            "external/libd3dshared.dylib",
            "external/D3DMetal.framework/D3DMetal",
            "external/D3DMetal.framework/Resources/Info.plist",
            "wine/x86_64-unix/dxgi.so",
            "wine/x86_64-unix/d3d11.so",
            "wine/x86_64-unix/d3d12.so",
            "wine/x86_64-windows/dxgi.dll",
            "wine/x86_64-windows/d3d11.dll",
            "wine/x86_64-windows/d3d12.dll"
        ]
        let missing = requiredPaths.filter {
            !fileManager.isReadableFile(atPath: libraryRoot.appending(path: $0).path)
        }
        guard missing.isEmpty else {
            throw RuntimeManagerError.localRuntimeInvalid(
                String(localized: "The GPTK 4 payload is incomplete. Missing: \(missing.joined(separator: ", ")).", table: "Errors")
            )
        }
        guard let version = try? readD3DMetalPayloadVersion(from: libraryRoot),
              let majorVersion = runtimeMajorVersion(version), majorVersion >= 4 else {
            throw RuntimeManagerError.localRuntimeInvalid(
                String(localized: "The GPTK 4 D3DMetal framework does not report version 4 or newer.", table: "Errors")
            )
        }

        // GPTK exposes the D3D10/D3D11/D3D12/DXGI Unix side through the one
        // libd3dshared image. A symlink that resolves elsewhere indicates
        // that the redist was mixed with another Wine/GPTK generation.
        let shared = libraryRoot.appending(path: "external/libd3dshared.dylib").resolvingSymlinksInPath()
            .standardizedFileURL
        for module in ["dxgi", "d3d11", "d3d12"] {
            let unixModule = libraryRoot.appending(path: "wine/x86_64-unix/\(module).so")
            let values = try? unixModule.resourceValues(forKeys: [.isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                let resolved = unixModule.resolvingSymlinksInPath().standardizedFileURL
                guard resolved == shared else {
                    throw RuntimeManagerError.localRuntimeInvalid(
                        String(localized: "The GPTK 4 Unix-side \(module) module does not resolve to libd3dshared.dylib.", table: "Errors")
                    )
                }
            }
        }
    }

    private func runtimeMajorVersion(_ version: String) -> Int? {
        version.split(whereSeparator: { !$0.isNumber }).first.flatMap { Int($0) }
    }

    private func readD3DMetalPayloadVersion(from libraryRoot: URL) throws -> String {
        let infoURL = libraryRoot.appending(path: "external/D3DMetal.framework/Resources/Info.plist")
        let data = try Data(contentsOf: infoURL)
        guard let info = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let version = (info["CFBundleShortVersionString"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !version.isEmpty else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The D3DMetal framework does not contain a readable version.", table: "Errors"))
        }
        return version
    }

    private func readD3DMetalPayloadVersion(inApp app: URL) -> String? {
        try? readD3DMetalPayloadVersion(
            from: app.appending(path: "Contents/Resources/wine/lib", directoryHint: .isDirectory)
        )
    }

    private func overlayGPTKGraphicsPayload(
        from source: URL,
        into wineLibraries: URL,
        includeWineGraphics: Bool = true
    ) throws {
        let externalSource = source.appending(path: "external", directoryHint: .isDirectory)
        let externalDestination = wineLibraries.appending(path: "external", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: externalDestination, withIntermediateDirectories: true)
        for name in ["libd3dshared.dylib", "D3DMetal.framework"] {
            try overlayItem(
                from: externalSource.appending(path: name),
                to: externalDestination.appending(path: name)
            )
        }

        guard includeWineGraphics else { return }
        for directory in ["x86_64-unix", "x86_64-windows"] {
            let sourceDirectory = source.appending(path: "wine/\(directory)", directoryHint: .isDirectory)
            let destinationDirectory = wineLibraries.appending(path: "wine/\(directory)", directoryHint: .isDirectory)
            try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
            guard let items = try? fileManager.contentsOfDirectory(at: sourceDirectory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: []) else {
                throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The GPTK 4 graphics payload is missing its \(directory) overlay directory.", table: "Errors"))
            }
            for item in items where isGPTKGraphicsLibrary(item.lastPathComponent) {
                try overlayItem(from: item, to: destinationDirectory.appending(path: item.lastPathComponent))
            }
        }
    }

    private func isGPTKGraphicsLibrary(_ name: String) -> Bool {
        let normalized = name.lowercased()
        return normalized.hasPrefix("d3d")
            || normalized.hasPrefix("dxgi")
            || normalized.hasPrefix("nvapi")
            || normalized.hasPrefix("nvngx")
            || normalized.hasPrefix("winemetal")
    }

    private func overlayItem(from source: URL, to destination: URL) throws {
        guard fileManager.fileExists(atPath: source.path) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The GPTK graphics payload is missing \(source.lastPathComponent).", table: "Errors"))
        }
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: source, to: destination)
    }

    private func compatibleWineBase() async throws -> WineBase {
        let localCandidates = discoveredLocalRuntimeCandidates()
            .filter { $0.architecture == .x86_64 && supportsWin64Execution($0.features) }
        let localGPTKHosts = localCandidates
            .filter { $0.engine == .gamePortingToolkit && supportsGPTKGraphicsHost(at: $0.appURL) }
            .sorted { isRuntimeVersion($0.wineVersion, newerThan: $1.wineVersion) }
        if let candidate = localGPTKHosts.first {
            return WineBase(
                sourceAppURL: candidate.appURL,
                wineVersion: candidate.wineVersion,
                architecture: candidate.architecture,
                requirements: candidate.requirements,
                minimumMacOS: candidate.minimumMacOS,
                features: candidate.features,
                layout: candidate.layout,
                isGPTKHost: true
            )
        }
        let localWineCandidates = localCandidates
            .filter { $0.engine == .wine }
            .sorted { isRuntimeVersion($0.wineVersion, newerThan: $1.wineVersion) }
        if let candidate = localWineCandidates.first(where: {
            isRuntimeVersion($0.wineVersion, atLeast: Self.minimumGPTKWineVersion)
                && supportsGPTKGraphicsHost(at: $0.appURL)
        }) {
            return WineBase(
                sourceAppURL: candidate.appURL,
                wineVersion: candidate.wineVersion,
                architecture: candidate.architecture,
                requirements: candidate.requirements,
                minimumMacOS: candidate.minimumMacOS,
                features: candidate.features,
                layout: candidate.layout,
                isGPTKHost: false
            )
        }

        let installedRuntimeSnapshot = try await installedRuntimes()
        let installedBases = installedRuntimeSnapshot
            .compactMap { runtime -> WineBase? in
                let isGPTKHost = runtime.resolvedEngine == .gamePortingToolkit
                guard (runtime.resolvedEngine == .wine || isGPTKHost),
                      runtime.architecture == .x86_64,
                      let manifestData = try? Data(contentsOf: runtime.rootURL.appending(path: "runtime.json")),
                      let manifest = try? JSONDecoder().decode(RuntimePackageManifest.self, from: manifestData),
                      supportsWin64Execution(runtime.features ?? manifest.features) else {
                    return nil
                }
                let sourceAppURL = runtime.rootURL.appending(path: "Runtime/Wine.app", directoryHint: .isDirectory)
                guard fileManager.fileExists(atPath: sourceAppURL.path),
                      (isGPTKHost || isRuntimeVersion(runtime.wineVersion, atLeast: Self.minimumGPTKWineVersion)),
                      supportsGPTKGraphicsHost(at: sourceAppURL) else {
                    return nil
                }
                return WineBase(
                    sourceAppURL: sourceAppURL,
                    wineVersion: runtime.wineVersion,
                    architecture: runtime.architecture,
                    requirements: runtime.requirements,
                    minimumMacOS: manifest.minimumMacOS,
                    features: runtime.features ?? manifest.features,
                    layout: manifest.layout,
                    isGPTKHost: isGPTKHost
                )
            }
            .sorted {
                if $0.isGPTKHost != $1.isGPTKHost { return $0.isGPTKHost }
                return isRuntimeVersion($0.wineVersion, newerThan: $1.wineVersion)
            }
        if let installedBase = installedBases.first {
            return installedBase
        }

        let availableVersions = (localWineCandidates.map(\.wineVersion) + installedRuntimeSnapshot
            .filter { $0.resolvedEngine == .wine }
            .map(\.wineVersion))
            .sorted { isRuntimeVersion($0, newerThan: $1) }
        let available = availableVersions.first ?? String(localized: "none", table: "Errors")
        let hasRequiredWineVersion = availableVersions.contains {
            isRuntimeVersion($0, atLeast: Self.minimumGPTKWineVersion)
        }
        throw RuntimeManagerError.localRuntimeInvalid(
            hasRequiredWineVersion
                ? String(localized: "GPTK 4 requires a GPTK-capable x86_64 Wine \(Self.minimumGPTKWineVersion)+ base. The available Wine build lacks Apple's GPTK exception-unwind integration; import a complete GPTK-capable Wine runtime or a full GPTK app.", table: "Errors")
                : String(localized: "GPTK 4 requires a complete x86_64 Wine \(Self.minimumGPTKWineVersion)+ base runtime. Available Wine base: \(available). Import Wine 11.17 or newer first.", table: "Errors")
        )
    }

    /// Apple's D3DMetal payload is C++ code loaded as a Wine builtin. A Wine
    /// version number alone does not establish compatibility: the host must
    /// contain the GPTK patch that lets Wine's x86_64 unwinder dispatch
    /// personality routines from builtin modules. Without that integration the
    /// payload loads, then crashes in the first D3D11 initialization path.
    private func supportsGPTKGraphicsHost(at wineApp: URL) -> Bool {
        let ntdll = wineApp.appending(
            path: "Contents/Resources/wine/lib/wine/x86_64-unix/ntdll.so"
        )
        guard let data = try? Data(contentsOf: ntdll, options: [.mappedIfSafe]) else {
            return false
        }
        return data.range(of: Data("libunwind_virtual_unwind".utf8)) != nil
    }

    private func supportsWin64Execution(_ features: RuntimeFeatures) -> Bool {
        features.supportsWin64Execution ?? features.resolvedArchitectureCapabilities.canRunX86_64
    }

    private func isRuntimeVersion(_ lhs: String, atLeast rhs: String) -> Bool {
        let left = runtimeVersionComponents(lhs)
        let right = runtimeVersionComponents(rhs)
        for index in 0..<max(left.count, right.count) {
            let lhsValue = index < left.count ? left[index] : 0
            let rhsValue = index < right.count ? right[index] : 0
            if lhsValue != rhsValue { return lhsValue > rhsValue }
        }
        return true
    }

    private func isRuntimeVersion(_ lhs: String, newerThan rhs: String) -> Bool {
        let left = runtimeVersionComponents(lhs)
        let right = runtimeVersionComponents(rhs)
        for index in 0..<max(left.count, right.count) {
            let lhsValue = index < left.count ? left[index] : 0
            let rhsValue = index < right.count ? right[index] : 0
            if lhsValue != rhsValue { return lhsValue > rhsValue }
        }
        return false
    }

    private func runtimeVersionComponents(_ version: String) -> [Int] {
        var components: [Int] = []
        var digits = ""
        for character in version {
            if character.isNumber {
                digits.append(character)
            } else if !digits.isEmpty {
                components.append(Int(digits) ?? 0)
                digits.removeAll(keepingCapacity: true)
            }
        }
        if !digits.isEmpty { components.append(Int(digits) ?? 0) }
        return components
    }

    private func importLocalRuntime(
        _ candidate: LocalRuntimeCandidate,
        requiresApplicationsFolder: Bool
    ) async throws -> InstalledRuntime {
        try prepareDirectories()
        guard !candidate.id.isEmpty, !candidate.id.contains("/"), !candidate.id.contains("..") else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "Its generated identifier is unsafe.", table: "Errors"))
        }
        let source = candidate.appURL.standardizedFileURL
        let allowedRoots = localApplicationRoots.map(\.standardizedFileURL)
        guard (!requiresApplicationsFolder || allowedRoots.contains(where: { source.deletingLastPathComponent() == $0 })),
              source.pathExtension.caseInsensitiveCompare("app") == .orderedSame else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "Only Wine apps installed directly in an Applications folder are supported.", table: "Errors"))
        }
        let copiedPrefix = "Runtime/Wine.app/"
        guard candidate.layout.wineExecutable.hasPrefix(copiedPrefix) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "Its runtime layout is invalid.", table: "Errors"))
        }
        let sourceWine = source.appending(path: String(candidate.layout.wineExecutable.dropFirst(copiedPrefix.count)))
        guard fileManager.isExecutableFile(atPath: sourceWine.path) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The Wine executable is missing.", table: "Errors"))
        }
        var detectedFeatures = candidate.features
        let layoutCapabilities = detectsArchitectureCapabilities(in: source)
        detectedFeatures = applying(layoutCapabilities, to: detectedFeatures)
        for requirement in candidate.requirements where !(await requirementChecker.isSatisfied(requirement)) {
            throw RuntimeManagerError.requirementMissing(requirement)
        }

        let destination = runtimesURL.appending(path: candidate.id, directoryHint: .isDirectory)
        guard !fileManager.fileExists(atPath: destination.path) else { throw RuntimeManagerError.alreadyInstalled(candidate.id) }
        let staging = runtimesURL.appending(path: ".installing/\(candidate.id)-\(UUID().uuidString)", directoryHint: .isDirectory)
        let runtimeDirectory = staging.appending(path: "Runtime", directoryHint: .isDirectory)
        let copiedApp = runtimeDirectory.appending(path: "Wine.app", directoryHint: .isDirectory)
        do {
            try fileManager.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true)
            try fileManager.copyItem(at: source, to: copiedApp)
            if candidate.engine == .gamePortingToolkit {
                try validateD3DMetalCodeSignature(in: copiedApp)
            }
            // Some GPTK app bundles ship a second MoltenVK image inside
            // GStreamer's private library directory. Keeping both copies in
            // one Wine process makes Objective-C class resolution ambiguous
            // and can crash Metal during device setup. The copied snapshot is
            // still staging here, so normalize it before publishing it as an
            // immutable runtime.
            try removeBundledGStreamerMoltenVKDuplicate(from: copiedApp)
            try fileManager.createDirectory(at: staging.appending(path: "Dependencies", directoryHint: .isDirectory), withIntermediateDirectories: true)
            try fileManager.createDirectory(at: staging.appending(path: "Support", directoryHint: .isDirectory), withIntermediateDirectories: true)
            try fileManager.createDirectory(at: staging.appending(path: "Licenses", directoryHint: .isDirectory), withIntermediateDirectories: true)

            let notice = """
            Boreal local runtime snapshot

            Imported from: \(source.path)
            Product: \(candidate.displayName) \(candidate.wineVersion)
            Boreal copied this user-installed app and does not distribute or attest its original package.
            Wine is free software. License and source information: https://www.winehq.org/source/
            """
            try Data(notice.utf8).write(to: staging.appending(path: RuntimeLayout.canonical.noticesFile), options: .atomic)
            let sbom: [String: Any] = [
                "spdxVersion": "SPDX-2.3",
                "dataLicense": "CC0-1.0",
                "SPDXID": "SPDXRef-DOCUMENT",
                "name": "\(candidate.displayName)-local-snapshot",
                "documentNamespace": "https://boreal.local/spdx/\(candidate.id)/\(UUID().uuidString)",
                "creationInfo": ["creators": ["Tool: Boreal"], "created": ISO8601DateFormatter().string(from: Date())],
                "packages": [[
                    "name": candidate.displayName,
                    "SPDXID": "SPDXRef-Package-Wine",
                    "versionInfo": candidate.wineVersion,
                    "downloadLocation": "NOASSERTION",
                    "filesAnalyzed": false,
                    "licenseConcluded": "NOASSERTION",
                    "licenseDeclared": "NOASSERTION",
                    "copyrightText": "NOASSERTION"
                ]]
            ]
            try JSONSerialization.data(withJSONObject: sbom, options: [.prettyPrinted, .sortedKeys])
                .write(to: staging.appending(path: RuntimeLayout.canonical.sbomFile), options: .atomic)

            if candidate.engine == .gamePortingToolkit,
               candidate.layout.wineBootExecutable == "Support/wineboot" {
                let wrapper = staging.appending(path: candidate.layout.wineBootExecutable)
                let winePathFromSupport = "../\(candidate.layout.wineExecutable)"
                let script = """
                #!/bin/sh
                exec "$(dirname "$0")/\(winePathFromSupport)" wineboot "$@"
                """
                try Data(script.utf8).write(to: wrapper, options: .atomic)
                try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
            }

            let localManifest = BorealRuntime(
                schemaVersion: 1,
                id: candidate.id,
                displayName: "\(candidate.displayName) (Local Snapshot)",
                wineVersion: candidate.wineVersion,
                architecture: candidate.architecture,
                minimumMacOS: candidate.minimumMacOS,
                channel: .preview,
                engine: candidate.engine,
                requirements: candidate.requirements,
                features: detectedFeatures,
                layout: candidate.layout,
                artifact: RuntimeArtifact(url: source, sha256: String(repeating: "0", count: 64), compressedSize: 0)
            )
            try makeEncoder().encode(localManifest.packageManifest)
                .write(to: staging.appending(path: "runtime.json"), options: .atomic)
            try validateExtractedTree(staging)
            let provisional = try resolveRuntime(manifest: localManifest, root: staging)
            // Requirements were checked against the source immediately before
            // starting this transaction. Do not repeat a platform probe after
            // the expensive copy: Rosetta detection is an external check and a
            // transient second failure must not invalidate a sound snapshot.
            let validation = try await validate(
                provisional,
                checkingRequirements: false,
                requireGraphicsVerification: false
            )
            guard validation.isReady else { throw RuntimeManagerError.validationFailed(validation) }
            let smoke = try await smokeTest(provisional)
            if let probedCapabilities = smoke.architectureCapabilities {
                detectedFeatures = applying(probedCapabilities, to: detectedFeatures)
            }
            if let d3dmetalVerified = smoke.d3dmetalVerified {
                detectedFeatures.d3dmetalVerified = d3dmetalVerified
            }
            if let d3d11Verified = smoke.d3d11Verified {
                detectedFeatures.d3d11Verified = d3d11Verified
                detectedFeatures.d3d11VerifiedArchitectures = [.x86_64]
            }
            if smoke.architectureCapabilities != nil || smoke.d3dmetalVerified != nil || smoke.d3d11Verified != nil {
                let updatedManifest = BorealRuntime(
                    schemaVersion: localManifest.schemaVersion,
                    id: localManifest.id,
                    displayName: localManifest.displayName,
                    wineVersion: localManifest.wineVersion,
                    borealRevision: localManifest.borealRevision,
                    architecture: localManifest.architecture,
                    minimumMacOS: localManifest.minimumMacOS,
                    channel: localManifest.channel,
                    engine: localManifest.engine,
                    requirements: localManifest.requirements,
                    features: detectedFeatures,
                    layout: localManifest.layout,
                    artifact: localManifest.artifact
                )
                try makeEncoder().encode(updatedManifest.packageManifest)
                    .write(to: staging.appending(path: "runtime.json"), options: .atomic)
            }

            let verifiedProvisional = runtimeWithFeatures(provisional, features: detectedFeatures)
            let verifiedValidation = try await validate(
                verifiedProvisional,
                checkingRequirements: false,
                requireGraphicsVerification: true
            )
            guard verifiedValidation.isReady else {
                throw RuntimeManagerError.validationFailed(verifiedValidation)
            }

            let installed = InstalledRuntime(
                id: candidate.id,
                displayName: localManifest.displayName,
                wineVersion: candidate.wineVersion,
                rootURL: destination,
                wineExecutable: destination.appending(path: candidate.layout.wineExecutable),
                wineServerExecutable: destination.appending(path: candidate.layout.wineServerExecutable),
                wineBootExecutable: destination.appending(path: candidate.layout.wineBootExecutable),
                architecture: candidate.architecture,
                requirements: candidate.requirements,
                origin: .localImport,
                engine: candidate.engine,
                features: detectedFeatures,
                hostEngine: candidate.hostEngine ?? candidate.engine
            )
            try makeEncoder().encode(installed)
                .write(to: staging.appending(path: "installed-runtime.json"), options: .atomic)
            try fileManager.moveItem(at: staging, to: destination)
            try makeImmutable(destination)
            return installed
        } catch {
            if fileManager.fileExists(atPath: staging.path) {
                try? makeWritable(staging)
                try? fileManager.removeItem(at: staging)
            }
            if fileManager.fileExists(atPath: destination.path) {
                try? makeWritable(destination)
                try? fileManager.removeItem(at: destination)
            }
            throw error
        }
    }

    func install(_ runtime: BorealRuntime) async throws -> InstalledRuntime {
        try prepareDirectories()
        try validateManifest(runtime)
        let destination = runtimesURL.appending(path: runtime.id, directoryHint: .isDirectory)
        guard !fileManager.fileExists(atPath: destination.path) else { throw RuntimeManagerError.alreadyInstalled(runtime.id) }

        if runtime.requirements.contains(.gStreamerFramework) {
            throw RuntimeManagerError.nonSelfContained(.gStreamerFramework)
        }
        for requirement in runtime.requirements where !(await requirementChecker.isSatisfied(requirement)) {
            throw RuntimeManagerError.requirementMissing(requirement)
        }

        let transactionID = "\(runtime.id)-\(UUID().uuidString)"
        let downloadURL = runtimesURL.appending(path: ".downloads/\(transactionID).tar.xz")
        let staging = runtimesURL.appending(path: ".installing/\(transactionID)", directoryHint: .isDirectory)
        do {
            try await download(runtime.artifact, to: downloadURL)
            let actualHash = try RuntimeSecurity.sha256(of: downloadURL)
            guard actualHash.caseInsensitiveCompare(runtime.artifact.sha256) == .orderedSame else {
                throw RuntimeManagerError.checksumMismatch(expected: runtime.artifact.sha256, actual: actualHash)
            }
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            try await extract(downloadURL, to: staging)
            // Normalize older catalog artifacts as well as newly built ones;
            // this runs only in the disposable staging tree, before the
            // runtime is published read-only.
            try removeBundledGStreamerMoltenVKDuplicate(
                from: staging.appending(path: "Runtime/Wine.app", directoryHint: .isDirectory)
            )
            try validateExtractedTree(staging)
            let packageManifestURL = staging.appending(path: "runtime.json")
            guard let packageData = try? Data(contentsOf: packageManifestURL),
                  let packageManifest = try? JSONDecoder().decode(RuntimePackageManifest.self, from: packageData),
                  packageManifest == runtime.packageManifest else {
                throw RuntimeManagerError.packageManifestMismatch
            }
            let provisional = try resolveRuntime(manifest: runtime, root: staging)
            let validation = try await validate(
                provisional,
                checkingRequirements: false,
                requireGraphicsVerification: false
            )
            guard validation.isReady else { throw RuntimeManagerError.validationFailed(validation) }
            var installedFeatures = runtime.features
            let smoke = try await smokeTest(provisional)
            if let probedCapabilities = smoke.architectureCapabilities {
                installedFeatures = applying(probedCapabilities, to: installedFeatures)
            }
            if let d3dmetalVerified = smoke.d3dmetalVerified {
                installedFeatures.d3dmetalVerified = d3dmetalVerified
            }
            if let d3d11Verified = smoke.d3d11Verified {
                installedFeatures.d3d11Verified = d3d11Verified
                installedFeatures.d3d11VerifiedArchitectures = [.x86_64]
            }
            if smoke.architectureCapabilities != nil || smoke.d3dmetalVerified != nil || smoke.d3d11Verified != nil {
                let updatedManifest = BorealRuntime(
                    schemaVersion: runtime.schemaVersion,
                    id: runtime.id,
                    displayName: runtime.displayName,
                    wineVersion: runtime.wineVersion,
                    borealRevision: runtime.borealRevision,
                    architecture: runtime.architecture,
                    minimumMacOS: runtime.minimumMacOS,
                    channel: runtime.channel,
                    engine: runtime.engine,
                    requirements: runtime.requirements,
                    features: installedFeatures,
                    components: runtime.components,
                    layout: runtime.layout,
                    artifact: runtime.artifact
                )
                try makeEncoder().encode(updatedManifest.packageManifest)
                    .write(to: staging.appending(path: "runtime.json"), options: .atomic)
            }
            let verifiedProvisional = runtimeWithFeatures(provisional, features: installedFeatures)
            let verifiedValidation = try await validate(
                verifiedProvisional,
                checkingRequirements: false,
                requireGraphicsVerification: true
            )
            guard verifiedValidation.isReady else {
                throw RuntimeManagerError.validationFailed(verifiedValidation)
            }

            let relativeWine = try relativePath(of: provisional.wineExecutable, inside: staging)
            let relativeServer = try relativePath(of: provisional.wineServerExecutable, inside: staging)
            let relativeBoot = try relativePath(of: provisional.wineBootExecutable, inside: staging)
            let installed = InstalledRuntime(
                id: runtime.id,
                displayName: runtime.displayName,
                wineVersion: runtime.wineVersion,
                rootURL: destination,
                wineExecutable: destination.appending(path: relativeWine),
                wineServerExecutable: destination.appending(path: relativeServer),
                wineBootExecutable: destination.appending(path: relativeBoot),
                architecture: runtime.architecture,
                requirements: runtime.requirements,
                engine: runtime.engine,
                features: installedFeatures
            )
            let descriptorData = try makeEncoder().encode(installed)
            try descriptorData.write(to: staging.appending(path: "installed-runtime.json"), options: .atomic)
            try fileManager.moveItem(at: staging, to: destination)
            try makeImmutable(destination)
            try? fileManager.removeItem(at: downloadURL)
            return installed
        } catch {
            if fileManager.fileExists(atPath: downloadURL.path) { try? fileManager.removeItem(at: downloadURL) }
            if fileManager.fileExists(atPath: staging.path) {
                try? makeWritable(staging)
                try? fileManager.removeItem(at: staging)
            }
            if fileManager.fileExists(atPath: destination.path) {
                try? makeWritable(destination)
                try? fileManager.removeItem(at: destination)
            }
            throw error
        }
    }

    func validate(_ runtime: InstalledRuntime) async throws -> RuntimeValidation {
        try await validate(runtime, checkingRequirements: true, requireGraphicsVerification: true)
    }

    private func validate(
        _ runtime: InstalledRuntime,
        checkingRequirements: Bool,
        requireGraphicsVerification: Bool
    ) async throws -> RuntimeValidation {
        let executables = [runtime.wineExecutable, runtime.wineServerExecutable, runtime.wineBootExecutable]
        var missing = executables.filter { !fileManager.isExecutableFile(atPath: $0.path) }.map(\.path)
        let metadata = runtime.rootURL.appending(path: "runtime.json")
        var manifestD3DMetalVerified = false
        if let data = try? Data(contentsOf: metadata),
           let manifest = try? JSONDecoder().decode(RuntimePackageManifest.self, from: data) {
            manifestD3DMetalVerified = manifest.features.hasVerifiedD3DMetal
            for path in [manifest.layout.dependenciesDirectory, manifest.layout.supportDirectory, manifest.layout.licensesDirectory, manifest.layout.noticesFile, manifest.layout.sbomFile] {
                if let required = try? containedURL(path, root: runtime.rootURL), !fileManager.fileExists(atPath: required.path) { missing.append(required.path) }
            }
        } else {
            missing.append(metadata.path)
        }
        if runtime.resolvedEngine == .gamePortingToolkit {
            let wineApp = runtime.rootURL.appending(path: "Runtime/Wine.app", directoryHint: .isDirectory)
            if !supportsGPTKGraphicsHost(at: wineApp) {
                missing.append("GPTK-capable Wine host")
            }
        }
        if requireGraphicsVerification,
           runtime.resolvedEngine == .gamePortingToolkit,
           (runtime.features?.hasVerifiedD3DMetal != true || !manifestD3DMetalVerified) {
            missing.append("D3DMetal graphics self-test")
        }
        var unmet: Set<RuntimeRequirement> = []
        if checkingRequirements {
            for requirement in runtime.requirements {
                if requirement == .gStreamerFramework {
                    unmet.insert(requirement)
                } else if !(await requirementChecker.isSatisfied(requirement)) {
                    unmet.insert(requirement)
                }
            }
        }
        var detectedVersion: String?
        if missing.isEmpty && unmet.isEmpty {
            let logs = runtimesURL.appending(path: ".validation/\(runtime.id)", directoryHint: .isDirectory)
            let request = ProcessLaunchRequest(
                executable: runtime.wineExecutable,
                arguments: ["--version"],
                environment: runtimeEnvironment(runtime),
                currentDirectory: runtime.rootURL,
                stdoutLog: logs.appending(path: "wine-version.stdout.log"),
                stderrLog: logs.appending(path: "wine-version.stderr.log")
            )
            if let receipt = try? await processExecutor.launch(request),
               let result = try? await processExecutor.waitForExit(receipt.id), result.exitCode == 0,
               let output = try? String(contentsOf: result.stdoutLog, encoding: .utf8) {
                detectedVersion = output.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let versionMatchesManifest = runtimeVersionMatchesManifest(
            detectedVersion,
            runtime: runtime
        )
        return RuntimeValidation(detectedWineVersion: detectedVersion, versionMatchesManifest: versionMatchesManifest, missingPaths: missing, unmetRequirements: unmet, executablePaths: executables.map(\.path))
    }

    private func runtimeVersionMatchesManifest(
        _ detectedVersion: String?,
        runtime: InstalledRuntime
    ) -> Bool {
        guard let detectedVersion else { return false }
        if runtime.resolvedEngine == .gamePortingToolkit {
            // Older GPTK app bundles identify themselves in Wine's version
            // string (for example `wine-7.7 (Game Porting Toolkit 1.1)`),
            // while newer composed snapshots report the compatible Wine base
            // version (for example `wine-11.17`). The manifest's
            // `wineVersion` is the bundle version for the former and the base
            // Wine version for the latter, so accept either authoritative
            // identity instead of comparing unlike version namespaces.
            return detectedVersion.localizedCaseInsensitiveContains("Game Porting Toolkit")
                || detectedVersion.localizedCaseInsensitiveContains(runtime.wineVersion)
        }
        return detectedVersion.localizedCaseInsensitiveContains(runtime.wineVersion)
    }

    func remove(_ runtime: InstalledRuntime) async throws {
        let standardizedRoot = runtime.rootURL.standardizedFileURL
        guard standardizedRoot.deletingLastPathComponent() == runtimesURL.standardizedFileURL else { throw RuntimeManagerError.runtimeLayoutNotFound }
        try makeWritable(standardizedRoot)
        try fileManager.removeItem(at: standardizedRoot)
        let validationRoot = runtimesURL.appending(path: ".validation/\(runtime.id)", directoryHint: .isDirectory)
        if fileManager.fileExists(atPath: validationRoot.path) {
            try? makeWritable(validationRoot)
            try? fileManager.removeItem(at: validationRoot)
        }
    }

    private func prepareDirectories() throws {
        try fileManager.createDirectory(at: runtimesURL.appending(path: ".downloads"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: runtimesURL.appending(path: ".installing"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: runtimesURL.appending(path: ".validation"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: componentStore.rootURL.appending(path: ".downloads"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: componentStore.rootURL.appending(path: ".installing"), withIntermediateDirectories: true)
    }

    private func validateManifest(_ runtime: BorealRuntime) throws {
        guard runtime.schemaVersion == 1,
              !runtime.id.isEmpty,
              !runtime.id.contains("/"),
              !runtime.id.contains(".."),
              runtime.artifact.sha256.count == 64,
              runtime.artifact.sha256.allSatisfy({ $0.isHexDigit }),
              runtime.artifact.compressedSize >= 0,
              runtime.borealRevision > 0,
              runtime.artifact.url.isFileURL || runtime.artifact.url.scheme == "https" else {
            throw RuntimeManagerError.invalidManifest
        }
        guard !runtime.requirements.contains(.gStreamerFramework),
              secureRelativePaths(runtime.layout).allSatisfy({ $0 }) else {
            throw RuntimeManagerError.invalidManifest
        }
        guard runtime.features.wineMono == (runtime.components.mono != nil),
              runtime.features.wineGecko == (runtime.components.gecko != nil) else {
            throw RuntimeManagerError.invalidManifest
        }
        let parts = runtime.minimumMacOS.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty else { throw RuntimeManagerError.invalidManifest }
        let required = OperatingSystemVersion(majorVersion: parts[0], minorVersion: parts.count > 1 ? parts[1] : 0, patchVersion: parts.count > 2 ? parts[2] : 0)
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(required) else { throw RuntimeManagerError.invalidManifest }
    }

    private func download(_ artifact: RuntimeArtifact, to destination: URL) async throws {
        if artifact.url.isFileURL {
            try fileManager.copyItem(at: artifact.url, to: destination)
            try validateDownloadedSize(artifact, at: destination)
            return
        }
        let (temporary, response) = try await session.download(from: artifact.url)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw RuntimeManagerError.downloadFailed(String(localized: "The server returned an unexpected response.", table: "Errors"))
        }
        if artifact.compressedSize > 0 && response.expectedContentLength > 0 && response.expectedContentLength != artifact.compressedSize {
            throw RuntimeManagerError.downloadFailed(String(localized: "The artifact size does not match its manifest.", table: "Errors"))
        }
        try fileManager.moveItem(at: temporary, to: destination)
        try validateDownloadedSize(artifact, at: destination)
    }

    private func extract(_ archive: URL, to destination: URL) async throws {
        guard archive.lastPathComponent.hasSuffix(".tar.xz") else { throw RuntimeManagerError.unsupportedArchive }
        let listing = try await archiveListing(archive, logs: destination)
        for entry in listing.split(whereSeparator: \.isNewline).map(String.init) {
            let normalized = entry.hasPrefix("./") ? String(entry.dropFirst(2)) : entry
            if normalized.hasPrefix("/") || normalized.split(separator: "/").contains("..") {
                throw RuntimeManagerError.unsafeArchive(entry)
            }
        }
        let request = ProcessLaunchRequest(
            executable: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-xJf", archive.path, "-C", destination.path],
            environment: ProcessInfo.processInfo.environment,
            stdoutLog: destination.appending(path: "extract.stdout.log"),
            stderrLog: destination.appending(path: "extract.stderr.log")
        )
        let receipt = try await processExecutor.launch(request)
        let result = try await processExecutor.waitForExit(receipt.id)
        guard result.exitCode == 0 else { throw RuntimeManagerError.unsupportedArchive }
    }

    private func extractGraphicsArchive(_ archive: URL, to destination: URL) async throws {
        if archive.lastPathComponent.lowercased().hasSuffix(".zip") {
            let request = ProcessLaunchRequest(
                executable: URL(fileURLWithPath: "/usr/bin/ditto"),
                arguments: ["-x", "-k", archive.path, destination.path],
                environment: ProcessInfo.processInfo.environment,
                currentDirectory: destination,
                stdoutLog: destination.appending(path: "extract.stdout.log"),
                stderrLog: destination.appending(path: "extract.stderr.log")
            )
            let receipt = try await processExecutor.launch(request)
            let result = try await processExecutor.waitForExit(receipt.id)
            guard result.exitCode == 0 else { throw RuntimeManagerError.unsupportedArchive }
            return
        }
        guard archive.lastPathComponent.lowercased().hasSuffix(".tar.gz") else {
            throw RuntimeManagerError.unsupportedArchive
        }
        let listingRequest = ProcessLaunchRequest(
            executable: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-tzf", archive.path],
            environment: ProcessInfo.processInfo.environment,
            currentDirectory: destination,
            stdoutLog: destination.appending(path: "listing.stdout.log"),
            stderrLog: destination.appending(path: "listing.stderr.log")
        )
        let listingReceipt = try await processExecutor.launch(listingRequest)
        let listingResult = try await processExecutor.waitForExit(listingReceipt.id)
        guard listingResult.exitCode == 0,
              let listing = try? String(contentsOf: listingResult.stdoutLog, encoding: .utf8) else {
            throw RuntimeManagerError.unsupportedArchive
        }
        for entry in listing.split(whereSeparator: \.isNewline).map(String.init) {
            let normalized = entry.hasPrefix("./") ? String(entry.dropFirst(2)) : entry
            guard !normalized.hasPrefix("/"), !normalized.split(separator: "/").contains("..") else {
                throw RuntimeManagerError.unsafeArchive(entry)
            }
        }
        let request = ProcessLaunchRequest(
            executable: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-xzf", archive.path, "-C", destination.path],
            environment: ProcessInfo.processInfo.environment,
            currentDirectory: destination,
            stdoutLog: destination.appending(path: "extract.stdout.log"),
            stderrLog: destination.appending(path: "extract.stderr.log")
        )
        let receipt = try await processExecutor.launch(request)
        let result = try await processExecutor.waitForExit(receipt.id)
        guard result.exitCode == 0 else { throw RuntimeManagerError.unsupportedArchive }
    }
    private func resolveRuntime(manifest: BorealRuntime, root: URL) throws -> InstalledRuntime {
        let wine = try containedURL(manifest.layout.wineExecutable, root: root)
        let server = try containedURL(manifest.layout.wineServerExecutable, root: root)
        let boot = try containedURL(manifest.layout.wineBootExecutable, root: root)
        guard [wine, server, boot].allSatisfy({ fileManager.isExecutableFile(atPath: $0.path) }) else { throw RuntimeManagerError.runtimeLayoutNotFound }
        for path in [manifest.layout.dependenciesDirectory, manifest.layout.supportDirectory, manifest.layout.licensesDirectory, manifest.layout.noticesFile, manifest.layout.sbomFile] {
            guard fileManager.fileExists(atPath: try containedURL(path, root: root).path) else { throw RuntimeManagerError.runtimeLayoutNotFound }
        }
        if manifest.features.wineMono { guard fileManager.fileExists(atPath: try containedURL(manifest.layout.supportDirectory + "/wine-mono", root: root).path) else { throw RuntimeManagerError.runtimeLayoutNotFound } }
        if manifest.features.wineGecko { guard fileManager.fileExists(atPath: try containedURL(manifest.layout.supportDirectory + "/wine-gecko", root: root).path) else { throw RuntimeManagerError.runtimeLayoutNotFound } }
        return InstalledRuntime(id: manifest.id, displayName: manifest.displayName, wineVersion: manifest.wineVersion, rootURL: root, wineExecutable: wine, wineServerExecutable: server, wineBootExecutable: boot, architecture: manifest.architecture, requirements: manifest.requirements, engine: manifest.engine, features: manifest.features)
    }

    private func smokeTest(_ runtime: InstalledRuntime) async throws -> RuntimeSmokeTestResult {
        let prefix = runtimesURL.appending(path: ".installing/smoke-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: prefix, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: prefix) }
        if runtime.resolvedEngine == .gamePortingToolkit {
            let wineApp = runtime.rootURL.appending(path: "Runtime/Wine.app", directoryHint: .isDirectory)
            guard supportsGPTKGraphicsHost(at: wineApp) else {
                throw RuntimeManagerError.localRuntimeInvalid(
                    String(localized: "The selected GPTK runtime uses a Wine host without Apple's GPTK exception-unwind integration. D3DMetal cannot be started safely with this host.", table: "Errors")
                )
            }
        }
        var environment = runtimeEnvironment(runtime)
        environment["WINEPREFIX"] = prefix.path
        // A modern WoW64 runtime chooses its architecture from the prefix.
        // Never let an inherited WINEARCH force the wrong mode during import.
        environment.removeValue(forKey: "WINEARCH")
        environment["WINEDEBUG"] = "-all"
        var probedCapabilities: RuntimeArchitectureCapabilities?
        var d3dmetalVerified: Bool?
        var d3d11Verified: Bool?
        let invocation = WineProcessEnvironment.wineBootInvocation(runtime: runtime, arguments: ["--init"])
        let request = ProcessLaunchRequest(
            executable: invocation.executable,
            arguments: invocation.arguments,
            environment: environment,
            currentDirectory: prefix,
            stdoutLog: prefix.appending(path: "wineboot.stdout.log"),
            stderrLog: prefix.appending(path: "wineboot.stderr.log")
        )
        do {
            let receipt = try await processExecutor.launch(request)
            let result = try await processExecutor.waitForExit(receipt.id)
            guard result.exitCode == 0 else {
                throw RuntimeManagerError.validationFailed(RuntimeValidation(
                    detectedWineVersion: runtime.wineVersion,
                    versionMatchesManifest: true,
                    missingPaths: ["wineboot smoke test exited with \(result.exitCode)"],
                    unmetRequirements: [],
                    executablePaths: [runtime.wineBootExecutable.path]
                ))
            }
            let expectedPrefixPaths = [
                prefix.appending(path: "drive_c", directoryHint: .isDirectory),
                prefix.appending(path: "dosdevices", directoryHint: .isDirectory),
                prefix.appending(path: "system.reg"),
                prefix.appending(path: "user.reg"),
                prefix.appending(path: "userdef.reg")
            ]
            // WineHQ can return from wineboot before its server has flushed all
            // registry files. Give the isolated prefix up to two minutes.
            for _ in 0..<480 {
                try Task.checkCancellation()
                if expectedPrefixPaths.allSatisfy({ fileManager.fileExists(atPath: $0.path) }) { break }
                try await Task.sleep(for: .milliseconds(250))
            }
            let missing = expectedPrefixPaths.filter { !fileManager.fileExists(atPath: $0.path) }.map(\.path)
            guard missing.isEmpty else {
                throw RuntimeManagerError.validationFailed(RuntimeValidation(
                    detectedWineVersion: runtime.wineVersion,
                    versionMatchesManifest: true,
                    missingPaths: missing,
                    unmetRequirements: [],
                    executablePaths: [runtime.wineBootExecutable.path]
                ))
            }
            probedCapabilities = await probeArchitectureCapabilities(runtime, prefix: prefix)
            if runtime.resolvedEngine == .gamePortingToolkit {
                let probe = try await runD3D11GraphicsProbe(
                    runtime,
                    prefix: prefix,
                    backend: .d3dMetal,
                    architecture: .x86_64,
                    logRoot: prefix
                )
                guard probe.passed else {
                    throw graphicsProbeValidationError(probe, runtime: runtime, executable: graphicsProbeURL)
                }
                d3dmetalVerified = true
                d3d11Verified = true
            }
        } catch {
            await stopWineServer(runtime, environment: environment, prefix: prefix)
            throw error
        }
        await stopWineServer(runtime, environment: environment, prefix: prefix)
        return RuntimeSmokeTestResult(
            architectureCapabilities: probedCapabilities,
            d3dmetalVerified: d3dmetalVerified,
            d3d11Verified: d3d11Verified
        )
    }

    /// Runs the independent Windows-side check and keeps its logs under
    /// Runtime diagnostics. The disposable prefix is removed afterwards, but
    /// the stdout/stderr pair remains available for Developer Mode reports.
    func d3d11SelfTest(
        runtimeID: String,
        backend: WineGraphicsBackend,
        architecture: WindowsExecutableArchitecture
    ) async throws -> D3D11SelfTestResult {
        guard [.wineD3D, .dxmt, .d3dMetal].contains(backend) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The D3D11 self-test supports WineD3D, DXMT, and D3DMetal only.", table: "Errors"))
        }
        guard architecture != .unknown,
              let runtime = try await installedRuntimes().first(where: { $0.id == runtimeID }) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The selected runtime is no longer installed.", table: "Errors"))
        }
        guard !(backend == .d3dMetal && architecture == .x86) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "D3DMetal is available only for Win64. Use DXMT for the Win32 D3D11 path.", table: "Errors"))
        }
        guard architecture == .x86_64 || runtime.features?.resolvedArchitectureCapabilities.canRunX86 == true else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The selected runtime does not provide verified Win32 execution.", table: "Errors"))
        }
        if backend == .d3dMetal {
            let wineApp = runtime.rootURL.appending(path: "Runtime/Wine.app", directoryHint: .isDirectory)
            guard supportsGPTKGraphicsHost(at: wineApp) else {
                throw RuntimeManagerError.localRuntimeInvalid(
                    String(localized: "D3DMetal requires a GPTK-capable Wine host with Apple's exception-unwind integration.", table: "Errors")
                )
            }
        }

        let logRoot = runtimesURL.appending(
            path: ".diagnostics/d3d11-" + runtimeID + "-" + UUID().uuidString,
            directoryHint: .isDirectory
        )
        let prefix = logRoot.appending(path: "prefix", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: prefix, withIntermediateDirectories: true)
        var environment = runtimeEnvironment(runtime)
        environment["WINEPREFIX"] = prefix.path
        if runtime.features?.resolvedArchitectureCapabilities.usesNewWoW64 == true {
            environment.removeValue(forKey: "WINEARCH")
        } else {
            environment["WINEARCH"] = architecture == .x86
                ? WinePrefixArchitecture.win32.rawValue
                : WinePrefixArchitecture.win64.rawValue
        }
        environment["WINEDEBUG"] = "-all"
        let invocation = WineProcessEnvironment.wineBootInvocation(runtime: runtime, arguments: ["--init"])
        let boot = ProcessLaunchRequest(
            executable: invocation.executable,
            arguments: invocation.arguments,
            environment: environment,
            currentDirectory: prefix,
            stdoutLog: logRoot.appending(path: "wineboot.stdout.log"),
            stderrLog: logRoot.appending(path: "wineboot.stderr.log")
        )
        let receipt = try await processExecutor.launch(boot)
        let bootResult = try await processExecutor.waitForExit(receipt.id)
        guard bootResult.exitCode == 0, await waitForProbePrefix(prefix) else {
            await stopWineServer(runtime, environment: environment, prefix: prefix)
            throw RuntimeManagerError.validationFailed(RuntimeValidation(
                detectedWineVersion: runtime.wineVersion,
                versionMatchesManifest: true,
                missingPaths: ["D3D11 self-test prefix initialization"],
                unmetRequirements: [],
                executablePaths: [runtime.wineBootExecutable.path]
            ))
        }

        do {
            let result = try await runD3D11GraphicsProbe(
                runtime,
                prefix: prefix,
                backend: backend,
                architecture: architecture,
                logRoot: logRoot
            )
            await stopWineServer(runtime, environment: environment, prefix: prefix)
            if result.passed, backend == .dxmt {
                var features = runtime.features ?? RuntimeFeatures(
                    wow64: false,
                    wineMono: false,
                    wineGecko: false,
                    d3dmetal: false,
                    dxmt: true
                )
                var verifiedArchitectures = features.d3d11VerifiedArchitectures ?? []
                verifiedArchitectures.insert(architecture)
                features.d3d11VerifiedArchitectures = verifiedArchitectures
                let requiredArchitectures: Set<WindowsExecutableArchitecture> = runtime.features?.resolvedArchitectureCapabilities.canRunX86 == true
                    ? [.x86, .x86_64]
                    : [.x86_64]
                features.d3d11Verified = requiredArchitectures.isSubset(of: verifiedArchitectures)
                _ = try? persistRuntimeFeatures(features, for: runtimeWithFeatures(runtime, features: features))
            }
            return result
        } catch {
            await stopWineServer(runtime, environment: environment, prefix: prefix)
            throw error
        }
    }

    private func runD3D11GraphicsProbe(
        _ runtime: InstalledRuntime,
        prefix: URL,
        backend: WineGraphicsBackend,
        architecture: WindowsExecutableArchitecture,
        logRoot: URL
    ) async throws -> D3D11SelfTestResult {
        let probeURL: URL?
        switch architecture {
        case .x86: probeURL = graphicsProbe32URL
        case .x86_64: probeURL = graphicsProbeURL
        case .unknown: probeURL = nil
        }
        let probeName = architecture == .x86 ? "BorealGraphicsProbe32.exe" : "BorealGraphicsProbe.exe"
        guard let probeURL,
              fileManager.isReadableFile(atPath: probeURL.path) else {
            throw RuntimeManagerError.validationFailed(RuntimeValidation(
                detectedWineVersion: runtime.wineVersion,
                versionMatchesManifest: true,
                missingPaths: ["\(probeName) is not bundled with Boreal"],
                unmetRequirements: [],
                executablePaths: [runtime.wineExecutable.path]
            ))
        }

        let wineLibraries = runtime.rootURL.appending(
            path: "Runtime/Wine.app/Contents/Resources/wine/lib",
            directoryHint: .isDirectory
        )
        var environment = runtimeEnvironment(runtime)
        environment["WINEPREFIX"] = prefix.path
        if runtime.features?.resolvedArchitectureCapabilities.usesNewWoW64 == true {
            environment.removeValue(forKey: "WINEARCH")
        } else {
            environment["WINEARCH"] = architecture == .x86
                ? WinePrefixArchitecture.win32.rawValue
                : WinePrefixArchitecture.win64.rawValue
        }
        environment["WINEDEBUG"] = "err+all"
        var managedEnvironment: ManagedBorealEnvironment?
        var graphicsManager: GraphicsBackendManager?
        if backend == .d3dMetal {
            let d3dMetalBinary = wineLibraries.appending(path: "external/D3DMetal.framework/D3DMetal")
            let externalLibraries = wineLibraries.appending(path: "external", directoryHint: .isDirectory)
            let unixLibraries = wineLibraries.appending(path: "wine/x86_64-unix", directoryHint: .isDirectory)
            guard fileManager.isReadableFile(atPath: d3dMetalBinary.path),
                  fileManager.fileExists(atPath: externalLibraries.path),
                  fileManager.fileExists(atPath: unixLibraries.path) else {
                throw RuntimeManagerError.validationFailed(RuntimeValidation(
                    detectedWineVersion: runtime.wineVersion,
                    versionMatchesManifest: true,
                    missingPaths: [
                        "D3DMetal.framework/D3DMetal",
                        "D3DMetal external library directory",
                        "GPTK x86_64 Unix shim directory"
                    ],
                    unmetRequirements: [],
                    executablePaths: [runtime.wineExecutable.path]
                ))
            }
            environment["D3DMETAL_FRAMEWORK_PATH"] = d3dMetalBinary.path
            environment["DYLD_FALLBACK_LIBRARY_PATH"] = [externalLibraries.path, wineLibraries.path].joined(separator: ":")
            environment["WINEDLLPATH"] = unixLibraries.path
            environment["WINEDLLOVERRIDES"] = [
                "d3d10=n,b", "d3d10_1=n,b", "d3d10core=n,b", "d3d11=n,b",
                "d3d12=n,b", "d3d12core=n,b", "dxgi=n,b"
            ].joined(separator: ";")
        } else if backend == .dxmt {
            var configuration = EnvironmentConfiguration(
                name: "D3D11 self-test",
                architecture: architecture == .x86 ? WinePrefixArchitecture.win32.rawValue : WinePrefixArchitecture.win64.rawValue,
                prefixMode: runtime.features?.resolvedArchitectureCapabilities.usesNewWoW64 == true
                    ? .wow64
                    : (architecture == .x86 ? .legacyWin32 : .legacyWin64)
            )
            configuration.graphicsBackend = .dxmt
            configuration.graphicsAPI = .directX11
            let managed = ManagedBorealEnvironment(
                id: UUID(),
                configuration: configuration,
                runtimeID: runtime.id,
                rootURL: logRoot,
                prefixURL: prefix,
                logsURL: logRoot,
                state: .ready,
                purpose: .temporary
            )
            var testRuntime = runtime
            // The component is being tested before it can be promoted to
            // d3d11Verified. The actual component files still have to be
            // present and activation remains fully capability-aware.
            var features = testRuntime.features ?? RuntimeFeatures(
                wow64: false,
                wineMono: false,
                wineGecko: false,
                d3dmetal: false,
                dxmt: true
            )
            features.dxmt = true
            features.d3d11Verified = true
            testRuntime.features = features
            let manager = GraphicsBackendManager(componentsURL: componentStore.rootURL)
            let activation = try manager.activate(.dxmt, in: managed, runtime: testRuntime)
            guard activation.backend == .dxmt else {
                throw GraphicsBackendManagerError.componentPackageMissing(.dxmt)
            }
            let componentRoot = activation.componentReference.map {
                componentStore.componentURL($0.component, version: $0.version)
            } ?? runtime.rootURL.appending(path: "GraphicsComponents/DXMT", directoryHint: .isDirectory)
            let componentUnixLibraries = componentRoot.appending(path: "x64-unix", directoryHint: .isDirectory)
            let builtinUnixLibraries = runtime.rootURL.appending(
                path: "Runtime/Wine.app/Contents/Resources/wine/lib/wine/x86_64-unix",
                directoryHint: .isDirectory
            )
            let unixLibraries = fileManager.fileExists(atPath: componentUnixLibraries.appending(path: "winemetal.so").path)
                ? componentUnixLibraries
                : builtinUnixLibraries
            guard fileManager.fileExists(atPath: unixLibraries.appending(path: "winemetal.so").path) else {
                try? manager.reset(managed)
                throw GraphicsBackendManagerError.componentPackageEmpty(.dxmt)
            }
            environment["WINEDLLPATH"] = unixLibraries.path
            environment["WINEDLLOVERRIDES"] = activation.dllOverrides
                .map { $0 + "=n,b" }
                .joined(separator: ";")
            managedEnvironment = managed
            graphicsManager = manager
        }

        defer {
            if let managedEnvironment, let graphicsManager {
                try? graphicsManager.reset(managedEnvironment)
            }
        }
        let logPrefix = "d3d11-" + backend.rawValue + "-" + architecture.rawValue
        let stdoutLog = logRoot.appending(path: logPrefix + ".stdout.log")
        let stderrLog = logRoot.appending(path: logPrefix + ".stderr.log")
        let request = ProcessLaunchRequest(
            executable: runtime.wineExecutable,
            arguments: [probeURL.path],
            environment: environment,
            currentDirectory: prefix,
            stdoutLog: stdoutLog,
            stderrLog: stderrLog
        )
        let receipt = try await processExecutor.launch(request)
        let processResult = try await processExecutor.waitForExit(receipt.id)
        let output = (try? String(contentsOf: stdoutLog, encoding: .utf8)) ?? ""
        let featureLevel = output.split(whereSeparator: \.isNewline)
            .compactMap { line -> String? in
                let value = String(line)
                guard value.hasPrefix("BOREAL_D3D11_FEATURE_LEVEL=") else { return nil }
                return String(value.dropFirst("BOREAL_D3D11_FEATURE_LEVEL=".count))
            }
            .first
        return D3D11SelfTestResult(
            backend: backend,
            architecture: architecture,
            dxgiInitialized: output.contains("BOREAL_DXGI_INITIALIZED"),
            adapterInitialized: output.contains("BOREAL_DXGI_ADAPTER_INITIALIZED"),
            deviceInitialized: output.contains("BOREAL_D3D11_DEVICE_INITIALIZED"),
            featureLevel: featureLevel,
            swapchainInitialized: output.contains("BOREAL_D3D11_SWAPCHAIN_INITIALIZED"),
            renderTargetInitialized: output.contains("BOREAL_D3D11_RENDER_TARGET_INITIALIZED"),
            clearSucceeded: output.contains("BOREAL_D3D11_CLEAR_SUCCEEDED"),
            presentSucceeded: output.contains("BOREAL_D3D11_PRESENT_SUCCEEDED"),
            processExitCode: processResult.exitCode,
            stdoutLog: stdoutLog,
            stderrLog: stderrLog
        )
    }

    private func graphicsProbeValidationError(
        _ result: D3D11SelfTestResult,
        runtime: InstalledRuntime,
        executable: URL?
    ) -> RuntimeManagerError {
        var missing = [String]()
        if !result.dxgiInitialized { missing.append("DXGI initialization") }
        if !result.adapterInitialized { missing.append("DXGI adapter enumeration") }
        if !result.deviceInitialized { missing.append("D3D11 device initialization") }
        if result.featureLevel == nil { missing.append("D3D11 feature level") }
        if !result.swapchainInitialized { missing.append("swapchain initialization") }
        if !result.renderTargetInitialized { missing.append("render-target initialization") }
        if !result.clearSucceeded { missing.append("render-target clear") }
        if !result.presentSucceeded { missing.append("Present") }
        if result.processExitCode != 0 { missing.append("process exit " + String(result.processExitCode)) }
        let logs = [result.stdoutLog, result.stderrLog].compactMap { $0?.lastPathComponent }.joined(separator: ", ")
        return RuntimeManagerError.validationFailed(RuntimeValidation(
            detectedWineVersion: runtime.wineVersion,
            versionMatchesManifest: true,
            missingPaths: ["D3D11 graphics probe failed: " + missing.joined(separator: ", "), "Probe logs: " + logs],
            unmetRequirements: [],
            executablePaths: [runtime.wineExecutable.path, executable?.path].compactMap { $0 }
        ))
    }

    private func stopWineServer(_ runtime: InstalledRuntime, environment: [String: String], prefix: URL) async {
        let serverRequest = ProcessLaunchRequest(
            executable: runtime.wineServerExecutable,
            arguments: ["-k"],
            environment: environment,
            currentDirectory: prefix,
            stdoutLog: prefix.appending(path: "wineserver.stdout.log"),
            stderrLog: prefix.appending(path: "wineserver.stderr.log")
        )
        if let server = try? await processExecutor.launch(serverRequest) { _ = try? await processExecutor.waitForExit(server.id) }
    }

    private func archiveListing(_ archive: URL, logs: URL) async throws -> String {
        let request = ProcessLaunchRequest(
            executable: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-tJf", archive.path],
            environment: ProcessInfo.processInfo.environment,
            stdoutLog: logs.appending(path: "listing.stdout.log"),
            stderrLog: logs.appending(path: "listing.stderr.log")
        )
        let receipt = try await processExecutor.launch(request)
        let result = try await processExecutor.waitForExit(receipt.id)
        guard result.exitCode == 0 else { throw RuntimeManagerError.unsupportedArchive }
        return try String(contentsOf: result.stdoutLog, encoding: .utf8)
    }

    private func validateDownloadedSize(_ artifact: RuntimeArtifact, at url: URL) throws {
        guard artifact.compressedSize > 0 else { return }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) ?? -1
        guard size == artifact.compressedSize else { throw RuntimeManagerError.downloadFailed(String(localized: "The downloaded artifact size does not match its manifest.", table: "Errors")) }
    }

    private func containedURL(_ relativePath: String, root: URL) throws -> URL {
        guard isSecureRelativePath(relativePath) else { throw RuntimeManagerError.runtimeLayoutNotFound }
        let candidate = root.appending(path: relativePath).standardizedFileURL
        let resolvedCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL
        guard resolvedCandidate.path.hasPrefix(canonicalRoot.path + "/") else { throw RuntimeManagerError.runtimeLayoutNotFound }
        return candidate
    }

    private func secureRelativePaths(_ layout: RuntimeLayout) -> [Bool] {
        [layout.wineExecutable, layout.wineServerExecutable, layout.wineBootExecutable, layout.dependenciesDirectory, layout.supportDirectory, layout.licensesDirectory, layout.noticesFile, layout.sbomFile].map(isSecureRelativePath)
    }

    private func isSecureRelativePath(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
    }

    private func makeImmutable(_ root: URL) throws {
        guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: []) else { return }
        var urls = [root]
        for case let url as URL in enumerator { urls.append(url) }
        for url in urls.reversed() {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { continue }
            let isDirectory = values?.isDirectory == true
            let executable = !isDirectory && fileManager.isExecutableFile(atPath: url.path)
            try fileManager.setAttributes([.posixPermissions: isDirectory || executable ? 0o555 : 0o444], ofItemAtPath: url.path)
        }
    }

    private func makeWritable(_ root: URL) throws {
        guard fileManager.fileExists(atPath: root.path) else { return }
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isExecutableKey, .isSymbolicLinkKey], options: []) else { return }
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isExecutableKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { continue }
            let permissions = values.isDirectory == true || values.isExecutable == true ? 0o755 : 0o644
            try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        }
    }

    private func validateExtractedTree(_ root: URL) throws {
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL
        guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey], options: []) else { return }
        for case let url as URL in enumerator {
            if (try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                let target = url.resolvingSymlinksInPath().standardizedFileURL
                guard target.path.hasPrefix(canonicalRoot.path + "/") else { throw RuntimeManagerError.unsafeArchive(url.path) }
            }
        }
    }

    private func removeBundledGStreamerMoltenVKDuplicate(from wineApp: URL) throws {
        let wineLibraries = wineApp.appending(
            path: "Contents/Resources/wine/lib",
            directoryHint: .isDirectory
        )
        let primary = wineLibraries.appending(path: "libMoltenVK.dylib")
        let gStreamerCopy = wineLibraries.appending(
            path: "GStreamer.framework/Versions/1.0/lib/libMoltenVK.dylib"
        )
        guard fileManager.fileExists(atPath: primary.path),
              fileManager.fileExists(atPath: gStreamerCopy.path) else { return }
        try fileManager.removeItem(at: gStreamerCopy)
    }

    private func normalizeInstalledRuntimePayload(of runtime: InstalledRuntime) throws {
        let wineApp = runtime.rootURL.appending(
            path: "Runtime/Wine.app",
            directoryHint: .isDirectory
        )
        let wineLibraries = wineApp.appending(
            path: "Contents/Resources/wine/lib",
            directoryHint: .isDirectory
        )
        let primary = wineLibraries.appending(path: "libMoltenVK.dylib")
        let gStreamerCopy = wineLibraries.appending(
            path: "GStreamer.framework/Versions/1.0/lib/libMoltenVK.dylib"
        )
        guard fileManager.fileExists(atPath: primary.path),
              fileManager.fileExists(atPath: gStreamerCopy.path) else { return }

        do {
            // Published runtimes are immutable by design. Keep the repair
            // transactional and restore the invariant even if removal fails.
            try makeWritable(runtime.rootURL)
            try removeBundledGStreamerMoltenVKDuplicate(from: wineApp)
            try makeImmutable(runtime.rootURL)
        } catch {
            try? makeImmutable(runtime.rootURL)
            throw RuntimeManagerError.localRuntimeInvalid(
                String(localized: "The installed runtime contains a duplicate MoltenVK library and could not be repaired safely.", table: "Errors")
            )
        }
    }

    private func runtimeEnvironment(_ runtime: InstalledRuntime) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        // Runtime validation is launched from the Boreal process itself. If
        // Boreal was started with Xcode GPU diagnostics, or from a shell that
        // already has Wine/D3DMetal overrides, forwarding that environment
        // makes the probe load the wrong interposer or prefix. Rebuild only
        // the runtime-owned values explicitly at each call site.
        WineProcessEnvironment.removeInheritedRuntimeConfiguration(from: &environment)
        WineProcessEnvironment.applyBundledRuntimeLibraries(to: &environment, runtime: runtime)
        let bin = runtime.wineExecutable.deletingLastPathComponent().path
        environment["PATH"] = bin + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        return environment
    }

    private func runtimeWithFeatures(_ runtime: InstalledRuntime, features: RuntimeFeatures) -> InstalledRuntime {
        var updated = runtime
        updated.features = features
        return updated
    }

    private func relocated(_ runtime: InstalledRuntime, from oldRoot: URL, to newRoot: URL) -> InstalledRuntime {
        func move(_ url: URL) -> URL {
            let relative = (try? relativePath(of: url, inside: oldRoot)) ?? url.lastPathComponent
            return newRoot.appending(path: relative)
        }
        return InstalledRuntime(id: runtime.id, displayName: runtime.displayName, wineVersion: runtime.wineVersion, rootURL: newRoot, wineExecutable: move(runtime.wineExecutable), wineServerExecutable: move(runtime.wineServerExecutable), wineBootExecutable: move(runtime.wineBootExecutable), architecture: runtime.architecture, requirements: runtime.requirements, origin: runtime.origin, engine: runtime.engine, features: runtime.features, baseIdentity: runtime.baseIdentity, graphicsComponents: runtime.graphicsComponents, hostEngine: runtime.hostEngine)
    }

    private func firstExecutable(in app: URL, candidates: [String]) -> String? {
        candidates.first { fileManager.isExecutableFile(atPath: app.appending(path: $0).path) }
    }

    private func latestRelease(for component: RuntimeComponent) async throws -> GitHubRelease {
        let repository: String
        switch component {
        case .dxmt: repository = "3Shain/dxmt"
        case .dxvk: repository = "Gcenx/DXVK-macOS"
        case .vkd3d: repository = "HansKristian-Work/vkd3d-proton"
        }
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
            throw RuntimeManagerError.invalidManifest
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Boreal", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw RuntimeManagerError.downloadFailed(String(localized: "The official release service is currently unavailable.", table: "Errors"))
        }
        return try JSONDecoder().decode(GitHubRelease.self, from: data)
    }

    private func verifiedDigest(_ digest: String?) -> String? {
        guard let digest else { return nil }
        let normalized = digest.replacingOccurrences(of: "sha256:", with: "").lowercased()
        guard normalized.count == 64, normalized.allSatisfy({ $0.isHexDigit }) else { return nil }
        return normalized
    }

    private func verifiedDigest(
        _ digest: String?,
        repository: String,
        releaseTag: String,
        assetName: String
    ) -> String? {
        if let digest = verifiedDigest(digest) {
            return digest
        }

        // GitHub's API does not expose a digest for the standard DXVK-macOS
        // archive from this older release, although the archive remains the
        // correct non-builtin package. Keep its independently verified digest
        // pinned instead of accepting an arbitrary downloaded file or falling
        // back to the builtin variant.
        guard repository == "Gcenx/DXVK-macOS",
              releaseTag == "v1.10.3-20230507-repack",
              assetName == "dxvk-macOS-async-v1.10.3-20230507-repack.tar.gz" else {
            return nil
        }
        return "acd1520ad105d8ef124a09c8e11a259a5dc8bdc565ad18e0e52693f9807b2477"
    }

    private func componentReceipt(_ component: RuntimeComponent, in runtime: InstalledRuntime) -> RuntimeComponentReceipt? {
        if let reference = componentStore.reference(for: component),
           let data = try? Data(contentsOf: componentStore.componentURL(component, version: reference.version).appending(path: "component.json")) {
            return try? JSONDecoder().decode(RuntimeComponentReceipt.self, from: data)
        }
        // Read legacy embedded receipts without modifying the immutable runtime.
        let legacyURL = runtime.rootURL.appending(path: "GraphicsComponents/\(component.directoryName)/component.json")
        guard let data = try? Data(contentsOf: legacyURL) else { return nil }
        return try? JSONDecoder().decode(RuntimeComponentReceipt.self, from: data)
    }

    private func discoverComponentLibraries(in root: URL, names: Set<String>) throws -> [GraphicsLibrary] {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        var selected: [String: GraphicsLibrary] = [:]
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  names.contains(url.lastPathComponent.lowercased()) else { continue }
            let architecture = WindowsExecutableArchitecture.inspect(url)
            guard architecture == .x86 || architecture == .x86_64 else { continue }
            selected["\(architecture)-\(url.lastPathComponent.lowercased())"] = GraphicsLibrary(url: url, architecture: architecture)
        }
        return Array(selected.values)
    }

    private func extractComponentArchive(_ archive: URL, to destination: URL) async throws {
        if archive.lastPathComponent.lowercased().hasSuffix(".tar.zst") {
            guard let zstd = zstdTool() else {
                throw RuntimeManagerError.archiveToolUnavailable("Zstandard (zstd)")
            }
            let uncompressed = archive.deletingLastPathComponent()
                .appending(path: ".\(UUID().uuidString).tar")
            defer { try? fileManager.removeItem(at: uncompressed) }

            let decompression = ProcessLaunchRequest(
                executable: zstd,
                arguments: ["--decompress", "--force", archive.path, "-o", uncompressed.path],
                environment: ProcessInfo.processInfo.environment, currentDirectory: destination,
                stdoutLog: destination.appending(path: "decompress.stdout.log"),
                stderrLog: destination.appending(path: "decompress.stderr.log")
            )
            let decompressionReceipt = try await processExecutor.launch(decompression)
            guard try await processExecutor.waitForExit(decompressionReceipt.id).exitCode == 0,
                  fileManager.isReadableFile(atPath: uncompressed.path) else {
                throw RuntimeManagerError.unsupportedArchive
            }
            try await extractTarArchive(uncompressed, to: destination)
            return
        }
        try await extractGraphicsArchive(archive, to: destination)
    }

    private func extractTarArchive(_ archive: URL, to destination: URL) async throws {
        let listing = ProcessLaunchRequest(
            executable: URL(fileURLWithPath: "/usr/bin/tar"), arguments: ["-tf", archive.path],
            environment: ProcessInfo.processInfo.environment, currentDirectory: destination,
            stdoutLog: destination.appending(path: "listing.stdout.log"),
            stderrLog: destination.appending(path: "listing.stderr.log")
        )
        let listingReceipt = try await processExecutor.launch(listing)
        let listingResult = try await processExecutor.waitForExit(listingReceipt.id)
        guard listingResult.exitCode == 0,
              let contents = try? String(contentsOf: listingResult.stdoutLog, encoding: .utf8) else {
            throw RuntimeManagerError.unsupportedArchive
        }
        for entry in contents.split(whereSeparator: \.isNewline).map(String.init) {
            guard !entry.hasPrefix("/"), !entry.split(separator: "/").contains("..") else {
                throw RuntimeManagerError.unsafeArchive(entry)
            }
        }
        let extraction = ProcessLaunchRequest(
            executable: URL(fileURLWithPath: "/usr/bin/tar"), arguments: ["-xf", archive.path, "-C", destination.path],
            environment: ProcessInfo.processInfo.environment, currentDirectory: destination,
            stdoutLog: destination.appending(path: "extract.stdout.log"),
            stderrLog: destination.appending(path: "extract.stderr.log")
        )
        let extractionReceipt = try await processExecutor.launch(extraction)
        guard try await processExecutor.waitForExit(extractionReceipt.id).exitCode == 0 else {
            throw RuntimeManagerError.unsupportedArchive
        }
    }

    private func zstdTool() -> URL? {
        let standardLocations = [
            "/opt/homebrew/bin/zstd",
            "/usr/local/bin/zstd",
            "/opt/local/bin/zstd",
            "/usr/bin/zstd",
            "/bin/zstd"
        ]
        let pathLocations = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map { String($0) + "/zstd" }
        var seen = Set<String>()
        return (standardLocations + pathLocations)
            .filter { seen.insert($0).inserted }
            .map(URL.init(fileURLWithPath:))
            .first { fileManager.isExecutableFile(atPath: $0.path) }
    }

    private func discoverGraphicsLibraries(
        in root: URL,
        backend: WineGraphicsBackend
    ) throws -> [GraphicsLibrary] {
        let supported: Set<String> = backend == .dxmt
            ? ["d3d10.dll", "d3d10_1.dll", "d3d10core.dll", "d3d11.dll", "dxgi.dll", "winemetal.dll"]
            : ["d3d8.dll", "d3d9.dll", "d3d10.dll", "d3d10_1.dll", "d3d10core.dll", "d3d11.dll", "dxgi.dll"]
        return try discoverComponentLibraries(in: root, names: supported).sorted {
            if $0.architecture != $1.architecture { return String(describing: $0.architecture) < String(describing: $1.architecture) }
            return $0.url.lastPathComponent < $1.url.lastPathComponent
        }
    }

    private func discoverDXMTUnixLibraries(in root: URL) throws -> [URL] {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        let matches = try enumerator.compactMap { item -> URL? in
            guard let url = item as? URL,
                  url.lastPathComponent.caseInsensitiveCompare("winemetal.so") == .orderedSame else { return nil }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return values.isRegularFile == true && values.isSymbolicLink != true ? url : nil
        }
        if let x64 = matches.first(where: { $0.path.contains("/x86_64-unix/") }) {
            return [x64]
        }
        return matches.first.map { [$0] } ?? []
    }

    private func detectEngine(app: URL, name: String) -> RuntimeEngine {
        let normalizedName = name.lowercased()
        if normalizedName.contains("game porting toolkit") || normalizedName.contains("gptk") { return .gamePortingToolkit }
        let resources = app.appending(path: "Contents/Resources")
        let markers = [
            "wine/lib/external/libD3DMetal.dylib",
            "wine/lib/external/D3DMetal.framework/Versions/A/D3DMetal"
        ]
        return markers.contains(where: { fileManager.fileExists(atPath: resources.appending(path: $0).path) }) ? .gamePortingToolkit : .wine
    }

    /// Performs a cheap layout preflight used to populate the local-runtime
    /// picker. It deliberately does not look for `bin/wine64`: current Wine
    /// releases use one `wine` launcher. The authoritative result is refreshed
    /// by the disposable-prefix capability probe during import/install.
    private func detectsArchitectureCapabilities(in app: URL) -> RuntimeArchitectureCapabilities {
        let wineRoot = app.appending(path: "Contents/Resources/wine", directoryHint: .isDirectory)
        let has32BitWindowsNTDLL = fileManager.fileExists(
            atPath: wineRoot.appending(path: "lib/wine/i386-windows/ntdll.dll").path
        )
        let has64BitWindowsNTDLL = fileManager.fileExists(
            atPath: wineRoot.appending(path: "lib/wine/x86_64-windows/ntdll.dll").path
        )
        let hasNewWoW64CPU = fileManager.fileExists(
            atPath: wineRoot.appending(path: "lib/wine/x86_64-windows/wow64cpu.dll").path
        )
        // Do not require the removed `wine64` loader. `wow64cpu.dll` together
        // with the 32-bit Windows module is the portable layout signal; the
        // disposable-prefix probe below is the authoritative execution test.
        let usesNewWoW64 = has32BitWindowsNTDLL && hasNewWoW64CPU
        return RuntimeArchitectureCapabilities(
            canRunX86: has32BitWindowsNTDLL,
            canRunX86_64: has64BitWindowsNTDLL || usesNewWoW64,
            usesNewWoW64: usesNewWoW64,
            supportsLegacyWin32Prefix: has32BitWindowsNTDLL && !usesNewWoW64
        )
    }

    private func applying(
        _ capabilities: RuntimeArchitectureCapabilities,
        to features: RuntimeFeatures
    ) -> RuntimeFeatures {
        var updated = features
        updated.architectureCapabilities = capabilities
        updated.wow64 = capabilities.usesNewWoW64
        updated.supportsWin32Execution = capabilities.canRunX86
        updated.supportsWin64Execution = capabilities.canRunX86_64
        return updated
    }

    /// Verifies executable capability in a disposable prefix. The Windows
    /// `cmd.exe` files are shipped by Wine itself and give us real PE32/PE32+
    /// execution evidence without requiring a legacy `wine64` loader name.
    private func probeArchitectureCapabilities(
        _ runtime: InstalledRuntime,
        prefix: URL
    ) async -> RuntimeArchitectureCapabilities? {
        let system32Command = prefix.appending(path: "drive_c/windows/system32/cmd.exe")
        let syswow64Command = prefix.appending(path: "drive_c/windows/syswow64/cmd.exe")
        let canRunX86WithNewWoW64 = await runArchitectureProbe(
            runtime: runtime,
            prefix: prefix,
            executable: syswow64Command,
            expectedArchitecture: .x86,
            name: "architecture-x86-wow64"
        )
        let canRunX86_64 = await runArchitectureProbe(
            runtime: runtime,
            prefix: prefix,
            executable: system32Command,
            expectedArchitecture: .x86_64,
            name: "architecture-x64"
        )
        let hasProbeFiles = fileManager.fileExists(atPath: system32Command.path)
            || fileManager.fileExists(atPath: syswow64Command.path)
        guard hasProbeFiles else { return nil }

        var supportsLegacyWin32Prefix = false
        if !canRunX86WithNewWoW64 {
            let legacyPrefix = prefix.deletingLastPathComponent().appending(path: "legacy-win32-\(UUID().uuidString)", directoryHint: .isDirectory)
            try? fileManager.createDirectory(at: legacyPrefix, withIntermediateDirectories: true)
            var environment = runtimeEnvironment(runtime)
            environment["WINEPREFIX"] = legacyPrefix.path
            environment["WINEARCH"] = WinePrefixArchitecture.win32.rawValue
            let invocation = WineProcessEnvironment.wineBootInvocation(runtime: runtime, arguments: ["--init"])
            let boot = ProcessLaunchRequest(
                executable: invocation.executable,
                arguments: invocation.arguments,
                environment: environment,
                currentDirectory: legacyPrefix,
                stdoutLog: legacyPrefix.appending(path: "wineboot.stdout.log"),
                stderrLog: legacyPrefix.appending(path: "wineboot.stderr.log")
            )
            if let receipt = try? await processExecutor.launch(boot),
               let result = try? await processExecutor.waitForExit(receipt.id),
               result.exitCode == 0,
               await waitForProbePrefix(legacyPrefix),
               await runArchitectureProbe(
                   runtime: runtime,
                   prefix: legacyPrefix,
                   executable: legacyPrefix.appending(path: "drive_c/windows/system32/cmd.exe"),
                   expectedArchitecture: .x86,
                   name: "architecture-x86-legacy"
               ) {
                supportsLegacyWin32Prefix = true
            }
            await stopWineServer(runtime, environment: environment, prefix: legacyPrefix)
            try? fileManager.removeItem(at: legacyPrefix)
        }

        return RuntimeArchitectureCapabilities(
            canRunX86: canRunX86WithNewWoW64 || supportsLegacyWin32Prefix,
            canRunX86_64: canRunX86_64,
            usesNewWoW64: canRunX86WithNewWoW64 && canRunX86_64,
            supportsLegacyWin32Prefix: supportsLegacyWin32Prefix
        )
    }

    private func runArchitectureProbe(
        runtime: InstalledRuntime,
        prefix: URL,
        executable: URL,
        expectedArchitecture: WindowsExecutableArchitecture,
        name: String
    ) async -> Bool {
        guard (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              WindowsExecutableArchitecture.inspect(executable) == expectedArchitecture else { return false }
        var environment = runtimeEnvironment(runtime)
        environment["WINEPREFIX"] = prefix.path
        environment.removeValue(forKey: "WINEARCH")
        let request = ProcessLaunchRequest(
            executable: runtime.wineExecutable,
            arguments: ["C:\\windows\\\(expectedArchitecture == .x86 ? "syswow64" : "system32")\\cmd.exe", "/c", "exit", "0"],
            environment: environment,
            currentDirectory: prefix,
            stdoutLog: prefix.appending(path: "\(name).stdout.log"),
            stderrLog: prefix.appending(path: "\(name).stderr.log")
        )
        guard let receipt = try? await processExecutor.launch(request),
              let result = try? await processExecutor.waitForExit(receipt.id) else { return false }
        return result.exitCode == 0
    }

    private func waitForProbePrefix(_ prefix: URL) async -> Bool {
        let expected = [
            prefix.appending(path: "drive_c", directoryHint: .isDirectory),
            prefix.appending(path: "system.reg"),
            prefix.appending(path: "user.reg")
        ]
        for _ in 0..<120 {
            if expected.allSatisfy({ fileManager.fileExists(atPath: $0.path) }) { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    /// Runtime snapshots imported by older Boreal builds can contain stale
    /// capability flags. Keep the immutable snapshot intact and refresh the
    /// in-memory values from its copied payload and managed graphics packages.
    private func refreshingDetectedFeatures(of runtime: InstalledRuntime) -> InstalledRuntime {
        let copiedApp = runtime.rootURL.appending(path: "Runtime/Wine.app", directoryHint: .isDirectory)
        var features = runtime.features ?? RuntimeFeatures(
            wow64: false,
            wineMono: false,
            wineGecko: false,
            d3dmetal: runtime.resolvedEngine == .gamePortingToolkit,
            dxmt: false
        )
        if runtime.origin == .localImport, features.architectureCapabilities == nil {
            let capabilities = detectsArchitectureCapabilities(in: copiedApp)
            features.architectureCapabilities = capabilities
            features.wow64 = capabilities.usesNewWoW64
            features.supportsWin32Execution = capabilities.canRunX86
            features.supportsWin64Execution = capabilities.canRunX86_64
        }
        features.dxmt = hasGraphicsComponent("DXMT", requiredX64: ["dxgi.dll", "d3d11.dll", "winemetal.dll"], in: runtime)
            || RuntimeInventory.hasBundledDXMT(in: runtime)
        if !features.dxmt, !features.d3dmetal {
            features.d3d11Verified = nil
            features.d3d11VerifiedArchitectures = nil
        }
        features.dxvk = hasGraphicsComponent("DXVK", requiredX64: ["d3d10core.dll", "d3d11.dll"], in: runtime)
            || hasGraphicsComponent("D9VK", requiredX64: ["d3d9.dll"], in: runtime)
        features.vkd3d = hasGraphicsComponent("VKD3D", requiredX64: ["d3d12.dll"], in: runtime)
        let synchronization = detectedSynchronization(in: runtime)
        features.esync = synchronization.esync
        features.msync = synchronization.msync
        let declaredFullscreenFSR = features.fullscreenFSRCapabilities
        let payloadHasFullscreenFSR = runtimePayloadContains("WINE_FULLSCREEN_FSR", in: runtime)
        features.fullscreenFSR = payloadHasFullscreenFSR && (declaredFullscreenFSR?.available ?? true)
        let confidence: FullscreenFSRCapabilityConfidence = if !features.fullscreenFSR {
            .detected
        } else if declaredFullscreenFSR?.confidence == .verified {
            .verified
        } else {
            .detected
        }
        features.fullscreenFSRCapabilities = FullscreenFSRCapabilities(
            available: features.fullscreenFSR,
            source: .payloadInspection,
            confidence: confidence,
            supportsMode: runtimePayloadContains("WINE_FULLSCREEN_FSR_MODE", in: runtime) && (declaredFullscreenFSR?.supportsMode ?? true),
            supportsStrength: runtimePayloadContains("WINE_FULLSCREEN_FSR_STRENGTH", in: runtime) && (declaredFullscreenFSR?.supportsStrength ?? true),
            supportsCustomMode: runtimePayloadContains("WINE_FULLSCREEN_FSR_CUSTOM_MODE", in: runtime) && (declaredFullscreenFSR?.supportsCustomMode ?? true)
        )
        let wineRoot = copiedApp.appending(path: "Contents/Resources/wine", directoryHint: .isDirectory)
        let hasWineBus = ["lib/wine/x86_64-windows/winebus.sys", "lib/wine/i386-windows/winebus.sys"]
            .contains { fileManager.fileExists(atPath: wineRoot.appending(path: $0).path) }
        let hasSDL = ["lib/libSDL2-2.0.0.dylib", "lib/libSDL3.0.dylib", "lib/libSDL3.dylib"]
            .contains { fileManager.fileExists(atPath: wineRoot.appending(path: $0).path) }
        features.wineBusControllerMapping = hasWineBus && hasSDL
        features.dd7to9 = LegacyWrapperManager().isAvailable(.dd7to9, in: runtime)
        features.dgVoodoo2 = hasValidDGvoodooComponent(in: runtime)
        features.borealLegacyGraphics = LegacyWrapperManager().isAvailable(.borealLegacyGraphics, in: runtime)
        return InstalledRuntime(
            id: runtime.id,
            displayName: runtime.displayName,
            wineVersion: runtime.wineVersion,
            rootURL: runtime.rootURL,
            wineExecutable: runtime.wineExecutable,
            wineServerExecutable: runtime.wineServerExecutable,
            wineBootExecutable: runtime.wineBootExecutable,
            architecture: runtime.architecture,
            requirements: runtime.requirements,
            origin: runtime.origin,
            engine: runtime.engine,
            features: features,
            hostEngine: runtime.hostEngine
        )
    }

    private func revalidateLegacyGPTKRuntime(_ runtime: InstalledRuntime) async -> InstalledRuntime {
        guard runtime.resolvedEngine == .gamePortingToolkit,
              runtime.features?.d3dmetal == true,
              runtime.features?.d3dmetalVerified != true else { return runtime }

        // Older snapshots were published before D3DMetal verification was
        // persisted. Re-run the same disposable-prefix probe used by imports;
        // a framework marker alone never upgrades a runtime to ready.
        guard let smoke = try? await smokeTest(runtime),
              smoke.d3dmetalVerified == true else { return runtime }

        var features = runtime.features ?? RuntimeFeatures(
            wow64: false,
            wineMono: false,
            wineGecko: false,
            d3dmetal: true,
            dxmt: false
        )
        if let capabilities = smoke.architectureCapabilities {
            features = applying(capabilities, to: features)
        }
        features.d3dmetalVerified = true
        return (try? persistRuntimeFeatures(features, for: runtime)) ?? runtime
    }

    private func persistRuntimeFeatures(
        _ features: RuntimeFeatures,
        for runtime: InstalledRuntime
    ) throws -> InstalledRuntime {
        let manifestURL = runtime.rootURL.appending(path: "runtime.json")
        let descriptorURL = runtime.rootURL.appending(path: "installed-runtime.json")
        guard let manifestData = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(RuntimePackageManifest.self, from: manifestData),
              let descriptorData = try? Data(contentsOf: descriptorURL) else {
            return runtime
        }

        let updatedManifest = RuntimePackageManifest(
            schemaVersion: manifest.schemaVersion,
            id: manifest.id,
            displayName: manifest.displayName,
            wineVersion: manifest.wineVersion,
            borealRevision: manifest.borealRevision,
            architecture: manifest.architecture,
            minimumMacOS: manifest.minimumMacOS,
            requiresRosetta: manifest.requiresRosetta,
            channel: manifest.channel,
            engine: manifest.engine,
            features: features,
            components: manifest.components,
            layout: manifest.layout
        )
        let updatedRuntime = runtimeWithFeatures(runtime, features: features)
        let updatedManifestData = try makeEncoder().encode(updatedManifest)
        let updatedDescriptorData = try makeEncoder().encode(updatedRuntime)

        // The snapshot remains immutable after the metadata-only migration.
        // Restore both original descriptors if either write or republishing
        // fails, so validation can never observe a half-upgraded snapshot.
        try makeWritable(runtime.rootURL)
        do {
            try updatedManifestData.write(to: manifestURL, options: .atomic)
            try updatedDescriptorData.write(to: descriptorURL, options: .atomic)
            try makeImmutable(runtime.rootURL)
        } catch {
            try? manifestData.write(to: manifestURL, options: .atomic)
            try? descriptorData.write(to: descriptorURL, options: .atomic)
            try? makeImmutable(runtime.rootURL)
            throw error
        }
        return updatedRuntime
    }

    private func hasGraphicsComponent(
        _ directoryName: String,
        requiredX64: Set<String>,
        in runtime: InstalledRuntime
    ) -> Bool {
        let component: RuntimeComponent? = switch directoryName.uppercased() {
        case "DXMT": .dxmt
        case "DXVK", "D9VK": .dxvk
        case "VKD3D": .vkd3d
        default: nil
        }
        let root = component.flatMap { componentStore.reference(for: $0) }
            .map { componentStore.componentURL($0.component, version: $0.version) }
            ?? runtime.rootURL.appending(path: "GraphicsComponents/\(directoryName)", directoryHint: .isDirectory)
        let x64Root = root.appending(path: "x64", directoryHint: .isDirectory)
        guard let files = try? fileManager.contentsOfDirectory(at: x64Root, includingPropertiesForKeys: nil) else {
            return false
        }
        let names = Set(files.map { $0.lastPathComponent.lowercased() })
        let hasFiles = requiredX64.isSubset(of: names)
        if directoryName.caseInsensitiveCompare("DXMT") == .orderedSame {
            let hasX32: Bool
            if runtime.features?.resolvedArchitectureCapabilities.canRunX86 == true {
                let x32Root = root.appending(path: "x32", directoryHint: .isDirectory)
                guard let files32 = try? fileManager.contentsOfDirectory(at: x32Root, includingPropertiesForKeys: nil) else {
                    return false
                }
                let names32 = Set(files32.map { $0.lastPathComponent.lowercased() })
                hasX32 = Set(["dxgi.dll", "d3d11.dll", "winemetal.dll"]).isSubset(of: names32)
            } else {
                hasX32 = true
            }
            return hasFiles
                && hasX32
                && fileManager.fileExists(atPath: root.appending(path: "x64-unix/winemetal.so").path)
        }
        return hasFiles
    }

    private func detectedSynchronization(in runtime: InstalledRuntime) -> (esync: Bool, msync: Bool) {
        let server = try? Data(contentsOf: runtime.wineServerExecutable, options: [.mappedIfSafe])
        let clients = runtimeNTDLLCandidates(in: runtime).compactMap {
            try? Data(contentsOf: $0, options: [.mappedIfSafe])
        }
        func supports(_ marker: String) -> Bool {
            let needle = Data(marker.utf8)
            // A server-only marker does not establish client-side support.
            return server?.range(of: needle) != nil
                && clients.contains { $0.range(of: needle) != nil }
        }
        return (supports("WINEESYNC"), supports("WINEMSYNC"))
    }

    private func runtimeNTDLLCandidates(in runtime: InstalledRuntime) -> [URL] {
        let bundledRoot = runtime.rootURL.appending(path: "Runtime/Wine.app/Contents/Resources/wine", directoryHint: .isDirectory)
        let executableRoot = runtime.wineExecutable.deletingLastPathComponent().deletingLastPathComponent()
        var candidates = Set<URL>()
        for root in Set([bundledRoot, executableRoot]) {
            for directory in ["lib", "lib64"] {
                guard let enumerator = fileManager.enumerator(
                    at: root.appending(path: directory, directoryHint: .isDirectory),
                    includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
                ) else { continue }
                for case let url as URL in enumerator {
                    if ["ntdll.so", "ntdll.dll", "ntdll.dylib", "ntdll.dll.so"].contains(url.lastPathComponent.lowercased()) {
                        candidates.insert(url)
                    }
                }
            }
        }
        return Array(candidates)
    }

    private func runtimePayloadContains(_ marker: String, in runtime: InstalledRuntime) -> Bool {
        let wineRoot = runtime.rootURL.appending(path: "Runtime/Wine.app/Contents/Resources/wine", directoryHint: .isDirectory)
        let candidates = [
            wineRoot.appending(path: "bin/wineserver"),
            wineRoot.appending(path: "lib/wine/x86_64-unix/ntdll.so"),
            wineRoot.appending(path: "lib/wine/x86_32on64-unix/ntdll.so"),
            wineRoot.appending(path: "lib/wine/i386-unix/ntdll.so")
        ]
        let needle = Data(marker.utf8)
        return candidates.contains { url in
            guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return false }
            return data.range(of: needle) != nil
        }
    }

    private func hasValidDGvoodooComponent(in runtime: InstalledRuntime) -> Bool {
        LegacyWrapperManager().isAvailable(.dgVoodoo2, in: runtime)
    }

    private func discoverDd7to9Files(in root: URL) throws -> [String: URL] {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The Dd7to9 package could not be read.", table: "Errors"))
        }
        var matches: [String: URL] = [:]
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let name = url.lastPathComponent.lowercased()
            if name == "ddraw.dll" {
                let parent = url.deletingLastPathComponent().lastPathComponent.lowercased()
                if parent == "stub" || matches["ddraw.dll"] == nil { matches["ddraw.dll"] = url }
            } else if name == "dxwrapper.dll" || name == "dxwrapper.ini" {
                if matches[name] == nil { matches[name] = url }
            }
        }
        let required = ["ddraw.dll", "dxwrapper.dll", "dxwrapper.ini"]
        guard required.allSatisfy({ matches[$0] != nil }) else {
            throw RuntimeManagerError.localRuntimeInvalid(
                String(localized: "The Dd7to9 package is incomplete. Required files: \(required.joined(separator: ", ")).", table: "Errors")
            )
        }
        guard required.dropLast().allSatisfy({ WindowsExecutableArchitecture.inspect(matches[$0]!) == .x86 }) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "Dd7to9 must provide 32-bit ddraw.dll and dxwrapper.dll for this 32-bit DirectDraw game.", table: "Errors"))
        }
        guard let ini = matches["dxwrapper.ini"],
              let contents = try? String(contentsOf: ini, encoding: .utf8),
              contents.range(of: "Dd7to9", options: .caseInsensitive) != nil else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "dxwrapper.ini does not contain the Dd7to9 compatibility option.", table: "Errors"))
        }
        return matches
    }

    private func discoverDgVoodooFiles(in root: URL) throws -> [String: [String: URL]] {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The dgVoodoo2 package could not be read.", table: "Errors"))
        }
        let supportedNames = Set(LegacyGraphicsAPI.allCases.map { "\($0.libraryName).dll" })
        var matches: [String: [String: URL]] = [:]
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let name = url.lastPathComponent.lowercased()
            guard supportedNames.contains(name) else { continue }

            // The official archive stores Windows binaries under MS/x86 and
            // MS/x64. Restricting the importer to these folders avoids
            // accidentally installing ARM/ARM64X or D3DImm binaries.
            let architectureFolder = url.deletingLastPathComponent().lastPathComponent.lowercased()
            let productFolder = url.deletingLastPathComponent()
                .deletingLastPathComponent()
                .lastPathComponent.lowercased()
            let architecture: String
            let expectedArchitecture: WindowsExecutableArchitecture
            switch architectureFolder {
            case "x86":
                architecture = "x86"
                expectedArchitecture = .x86
            case "x64":
                architecture = "x64"
                expectedArchitecture = .x86_64
            default:
                continue
            }
            guard productFolder == "ms",
                  WindowsExecutableArchitecture.inspect(url) == expectedArchitecture else { continue }
            if matches[architecture]?[name] == nil {
                matches[architecture, default: [:]][name] = url
            }
        }
        guard !matches.isEmpty else {
            throw RuntimeManagerError.localRuntimeInvalid(
                String(localized: "The dgVoodoo2 package is incomplete. Expected 32-bit or 64-bit DDraw/D3D8/D3D9 DLLs under MS/x86 or MS/x64.", table: "Errors")
            )
        }
        return matches
    }

    private func localRuntimeID(name: String, version: String, architecture: RuntimeArchitecture) -> String {
        let raw = "local-\(name)-\(version)-\(architecture.rawValue)-r1".lowercased()
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return raw.unicodeScalars.map { allowed.contains($0) ? Character(String($0)) : "-" }
            .reduce(into: "") { value, character in
                if character != "-" || value.last != "-" { value.append(character) }
            }
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    private func executableArchitecture(at url: URL) -> RuntimeArchitecture? {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]), data.count >= 8 else { return nil }
        let bytes = [UInt8](data.prefix(512))
        let magic = Array(bytes[0..<4])
        if magic == [0xca, 0xfe, 0xba, 0xbe] || magic == [0xbe, 0xba, 0xfe, 0xca] {
            let littleEndian = magic[0] == 0xbe
            func value(at offset: Int) -> UInt32 {
                if littleEndian {
                    return UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
                }
                return UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16 | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
            }
            let count = min(Int(exactly: value(at: 4)) ?? 0, 20)
            var architectures = Set<RuntimeArchitecture>()
            for index in 0..<count {
                let offset = 8 + index * 20
                guard offset + 4 <= bytes.count else { break }
                switch value(at: offset) {
                case 0x01000007: architectures.insert(.x86_64)
                case 0x0100000c: architectures.insert(.arm64)
                default: break
                }
            }
            #if arch(arm64)
            return architectures.contains(.arm64) ? .arm64 : (architectures.contains(.x86_64) ? .x86_64 : nil)
            #else
            return architectures.contains(.x86_64) ? .x86_64 : architectures.first
            #endif
        }
        let littleEndian = magic == [0xcf, 0xfa, 0xed, 0xfe] || magic == [0xce, 0xfa, 0xed, 0xfe]
        let bigEndian = magic == [0xfe, 0xed, 0xfa, 0xcf] || magic == [0xfe, 0xed, 0xfa, 0xce]
        guard littleEndian || bigEndian else { return nil }
        let cpu: UInt32
        if littleEndian {
            cpu = UInt32(bytes[4]) | UInt32(bytes[5]) << 8 | UInt32(bytes[6]) << 16 | UInt32(bytes[7]) << 24
        } else {
            cpu = UInt32(bytes[4]) << 24 | UInt32(bytes[5]) << 16 | UInt32(bytes[6]) << 8 | UInt32(bytes[7])
        }
        switch cpu {
        case 0x01000007: return .x86_64
        case 0x0100000c: return .arm64
        default: return nil
        }
    }

    private func relativePath(of child: URL, inside root: URL) throws -> String {
        let childComponents = child.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let rootComponents = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        guard childComponents.count > rootComponents.count,
              Array(childComponents.prefix(rootComponents.count)) == rootComponents else {
            throw RuntimeManagerError.runtimeLayoutNotFound
        }
        return childComponents.dropFirst(rootComponents.count).joined(separator: "/")
    }

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}
