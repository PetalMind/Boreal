import Foundation
import CryptoKit

// MARK: - Evidence-backed compatibility models

nonisolated enum CompatibilityConfidence: String, Codable, CaseIterable, Hashable, Sendable {
    case low
    case medium
    case high
    case verified
}

nonisolated struct DetectionEvidence: Codable, Hashable, Sendable, Identifiable {
    let id: UUID
    let source: String
    let value: String
    let detail: String

    init(id: UUID = UUID(), source: String, value: String, detail: String) {
        self.id = id
        self.source = source
        self.value = value
        self.detail = detail
    }
}

nonisolated struct DirectXDetectionResult: Codable, Hashable, Sendable {
    let api: GraphicsAPI?
    let confidence: CompatibilityConfidence
    let evidence: [DetectionEvidence]
    let candidates: [GraphicsAPI]

    init(
        api: GraphicsAPI?,
        confidence: CompatibilityConfidence,
        evidence: [DetectionEvidence],
        candidates: [GraphicsAPI] = []
    ) {
        self.api = api
        self.confidence = confidence
        self.evidence = evidence
        self.candidates = candidates
    }
}

nonisolated enum CompatibilityRecommendationSource: String, Codable, Hashable, Sendable {
    case executableImports
    case relatedGameFiles
    case gameProfile
    case storeMetadata
    case userProfile
    case runtimeCapabilities
    case fallback
}

nonisolated struct GraphicsStackRecommendation: Codable, Hashable, Sendable {
    let backend: GraphicsBackend
    let source: CompatibilityRecommendationSource
    let confidence: CompatibilityConfidence
    let reason: String
    let evidence: [DetectionEvidence]
}

nonisolated struct DependencyEvidence: Codable, Hashable, Sendable, Identifiable {
    let id: UUID
    let source: String
    let library: String
    let detail: String

    init(id: UUID = UUID(), source: String, library: String, detail: String) {
        self.id = id
        self.source = source
        self.library = library
        self.detail = detail
    }

    /// Evidence is weighted by provenance instead of treating a filename as
    /// equivalent to a PE import. This is intentionally computed so older
    /// persisted compatibility reports remain decodable.
    var confidenceWeight: Double {
        switch source {
        case "user profile": 1.0
        case "Wine log": 0.95
        case "PE import table": 1.0
        case "related PE import table": 0.85
        case "bounded executable strings": 0.65
        case "related game file strings": 0.5
        case "game file inventory":
            switch library.lowercased() {
            case "wmv", "asf", "wma": 0.85
            case "avi": 0.55
            case "mp4": 0.45
            default: 0.0
            }
        default: 0.4
        }
    }

    var mediaCapability: MediaCompatibilityCapability? {
        switch library.lowercased() {
        case "mf.dll", "mfplat.dll", "mfreadwrite.dll", "mfplay.dll", "wmvcore.dll", "wmv9vcm.dll", "mp4":
            .mediaFoundation
        case "quartz.dll", "qasf.dll", "qedit.dll", "amstream.dll", "avi":
            .directShow
        default: nil
        }
    }
}

nonisolated struct DependencyRecommendation: Codable, Hashable, Sendable, Identifiable {
    let id: RuntimeDependency
    let dependency: RuntimeDependency
    let confidence: CompatibilityConfidence
    let recommendation: RuntimeDependencyRecommendation
    let reason: String
    let evidence: [DependencyEvidence]
    let isInstalled: Bool

    init(
        dependency: RuntimeDependency,
        confidence: CompatibilityConfidence,
        recommendation: RuntimeDependencyRecommendation = .required,
        reason: String,
        evidence: [DependencyEvidence] = [],
        isInstalled: Bool = false
    ) {
        id = dependency
        self.dependency = dependency
        self.confidence = confidence
        self.recommendation = recommendation
        self.reason = reason
        self.evidence = evidence
        self.isInstalled = isInstalled
    }

    var confidenceScore: Double { evidence.map(\.confidenceWeight).max() ?? 0 }
    var mediaCapabilities: Set<MediaCompatibilityCapability> {
        Set(evidence.compactMap(\.mediaCapability))
    }
}

nonisolated struct RuntimeRecommendation: Codable, Hashable, Sendable {
    let runtimeID: String?
    let engine: RuntimeEngine?
    let confidence: CompatibilityConfidence
    let reason: String
    let evidence: [DetectionEvidence]
}

nonisolated struct CompatibilityWarning: Codable, Hashable, Sendable, Identifiable {
    let id: UUID
    let title: String
    let detail: String
    let confidence: CompatibilityConfidence

    init(id: UUID = UUID(), title: String, detail: String, confidence: CompatibilityConfidence) {
        self.id = id
        self.title = title
        self.detail = detail
        self.confidence = confidence
    }
}

/// `ExecutableAnalysis` is the existing persisted-free PE discovery model.
/// Keep the vocabulary used by the compatibility feature without creating a
/// second executable inventory that could drift from the launch path.
typealias ExecutableCompatibilityAnalysis = ExecutableAnalysis

nonisolated struct CompatibilityResolutionRequest: Sendable {
    let applicationID: UUID
    let installation: GameInstallation?
    let executable: GameExecutable
    let executableAnalysis: ExecutableCompatibilityAnalysis?
    let storeReference: StoreReference?
    let gameProfile: GameGraphicsProfile?
    let userProfile: WineCompatibilityProfile
    let installedRuntimes: [InstalledRuntime]
    let executableURL: URL?
    let relatedFiles: [URL]
    let runtimeLogs: [URL]
    let prefixURL: URL?

    init(
        applicationID: UUID,
        installation: GameInstallation? = nil,
        executable: GameExecutable,
        executableAnalysis: ExecutableCompatibilityAnalysis? = nil,
        storeReference: StoreReference? = nil,
        gameProfile: GameGraphicsProfile? = nil,
        userProfile: WineCompatibilityProfile = .default,
        installedRuntimes: [InstalledRuntime] = [],
        executableURL: URL? = nil,
        relatedFiles: [URL] = [],
        runtimeLogs: [URL] = [],
        prefixURL: URL? = nil
    ) {
        self.applicationID = applicationID
        self.installation = installation
        self.executable = executable
        self.executableAnalysis = executableAnalysis
        self.storeReference = storeReference
        self.gameProfile = gameProfile
        self.userProfile = userProfile
        self.installedRuntimes = installedRuntimes
        self.executableURL = executableURL
        self.relatedFiles = relatedFiles
        self.runtimeLogs = runtimeLogs
        self.prefixURL = prefixURL
    }
}

nonisolated struct CompatibilityResolution: Codable, Hashable, Sendable {
    let executableArchitecture: WindowsExecutableArchitecture
    let recommendedPrefixMode: WinePrefixMode
    let recommendedWindowsVersion: WineWindowsVersion
    let detectedDirectX: DirectXDetectionResult
    let recommendedGraphicsStack: GraphicsStackRecommendation
    let requiredDependencies: [DependencyRecommendation]
    let runtimeRecommendation: RuntimeRecommendation
    let warnings: [CompatibilityWarning]
    let confidence: CompatibilityConfidence
}

nonisolated enum DirectXDetector {
    static func detect(
        executable: URL?,
        relatedFiles: [URL] = [],
        profile: GameGraphicsProfile? = nil,
        fileManager: FileManager = .default
    ) -> DirectXDetectionResult {
        var evidence: [DetectionEvidence] = []
        var candidates = Set<GraphicsAPI>()
        var primaryImports = Set<GraphicsAPI>()

        if let executable {
            for signal in detectAPIs(in: executable, fileManager: fileManager) {
                let api = signal.api
                candidates.insert(api)
                if signal.source == "PE imports" { primaryImports.insert(api) }
                evidence.append(DetectionEvidence(
                    source: signal.source,
                    value: api.displayName,
                    detail: "\(executable.lastPathComponent) contains a \(api.displayName) graphics signal (\(signal.library))."
                ))
            }
        }

        for file in relatedFiles {
            for signal in detectAPIs(in: file, fileManager: fileManager) where !candidates.contains(signal.api) {
                let api = signal.api
                candidates.insert(api)
                evidence.append(DetectionEvidence(
                    source: signal.source == "PE imports" ? "related PE imports" : "related game file",
                    value: api.displayName,
                    detail: "\(file.lastPathComponent) contains a \(api.displayName) graphics signal (\(signal.library))."
                ))
            }
        }

        if let profileAPI = profile?.enforcedAPI, profileAPI != .automatic {
            candidates.insert(profileAPI)
            evidence.append(DetectionEvidence(
                source: "known game profile",
                value: profileAPI.displayName,
                detail: "The local compatibility profile explicitly requires this DirectX API."
            ))
        } else if let profileAPI = profile?.defaultAPI, profileAPI != .automatic {
            candidates.insert(profileAPI)
            evidence.append(DetectionEvidence(
                source: "known game profile",
                value: profileAPI.displayName,
                detail: "The local compatibility profile lists this API as the default launch path."
            ))
        }

        let ordered = candidates.sorted { apiRank($0) < apiRank($1) }
        let selected: GraphicsAPI?
        let confidence: CompatibilityConfidence
        if primaryImports.count == 1 {
            // Delay-loaded APIs often represent an optional renderer. Keep
            // all candidates in diagnostics, but prefer the regular import
            // used by the primary executable for automatic preparation.
            selected = primaryImports.first
            confidence = .high
        } else if ordered.count == 1 {
            selected = ordered.first
            confidence = evidence.contains(where: { $0.source == "PE imports" }) ? .high : .medium
        } else if ordered.isEmpty {
            selected = nil
            confidence = .low
        } else {
            // Conflicting strings/imports are deliberately not collapsed into a
            // confident answer. A game can ship optional render paths.
            selected = nil
            confidence = .low
        }
        return DirectXDetectionResult(
            api: selected,
            confidence: confidence,
            evidence: evidence,
            candidates: ordered
        )
    }

    private struct APISignal {
        let api: GraphicsAPI
        let library: String
        let source: String
    }

    private static func detectAPIs(in file: URL, fileManager: FileManager) -> [APISignal] {
        guard fileManager.fileExists(atPath: file.path) else { return [] }
        let inspection = WindowsPEInspection.inspect(file, fileManager: fileManager)
        if inspection.isPE {
            let imports = inspection.imports.compactMap { library in
                api(for: library).map { APISignal(api: $0, library: library, source: "PE imports") }
            }
            let delayImports = inspection.delayImports.subtracting(inspection.imports).compactMap { library in
                api(for: library).map { APISignal(api: $0, library: library, source: "PE delay imports") }
            }
            return imports + delayImports
        }
        guard let data = readData(file, fileManager: fileManager) else { return [] }
        let text = String(decoding: data, as: UTF8.self).lowercased()
        return [
            ("d3d12.dll", GraphicsAPI.directX12),
            ("d3d12core.dll", GraphicsAPI.directX12),
            ("d3d11.dll", GraphicsAPI.directX11),
            ("d3d10.dll", GraphicsAPI.directX10),
            ("d3d10_1.dll", GraphicsAPI.directX10),
            ("d3d10core.dll", GraphicsAPI.directX10),
            ("d3d9.dll", GraphicsAPI.directX9),
            ("d3dx9_", GraphicsAPI.directX9),
            ("d3d8.dll", GraphicsAPI.directX8),
            ("ddraw.dll", GraphicsAPI.directDraw),
            ("d3dim.dll", GraphicsAPI.directDraw),
            ("d3dim700.dll", GraphicsAPI.directDraw),
            ("opengl32.dll", GraphicsAPI.openGL)
        ].compactMap { marker, api in
            text.contains(marker) ? APISignal(api: api, library: marker, source: "bounded file strings") : nil
        }
    }

    private static func api(for library: String) -> GraphicsAPI? {
        let name = library.lowercased()
        if name == "d3d12.dll" || name == "d3d12core.dll" { return .directX12 }
        if name == "d3d11.dll" { return .directX11 }
        if name == "d3d10.dll" || name == "d3d10_1.dll" || name == "d3d10core.dll" { return .directX10 }
        if name == "d3d9.dll" || name.hasPrefix("d3dx9_") { return .directX9 }
        if name == "d3d8.dll" { return .directX8 }
        if ["ddraw.dll", "d3dim.dll", "d3dim700.dll"].contains(name) { return .directDraw }
        if name == "opengl32.dll" { return .openGL }
        return nil
    }

    private static func readData(_ url: URL, fileManager: FileManager) -> Data? {
        guard fileManager.fileExists(atPath: url.path),
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: 32 * 1_024 * 1_024)
    }

    private static func apiRank(_ api: GraphicsAPI) -> Int {
        switch api {
        case .directX12: 0
        case .directX11: 1
        case .directX10: 2
        case .directX9: 3
        case .directX8: 4
        case .directDraw: 5
        case .openGL: 6
        case .automatic: 7
        }
    }
}

actor CompatibilityResolver {
    private let dependencyAnalyzer: DependencyAnalyzer

    init(dependencyAnalyzer: DependencyAnalyzer = DependencyAnalyzer()) {
        self.dependencyAnalyzer = dependencyAnalyzer
    }

    func resolve(_ request: CompatibilityResolutionRequest) async -> CompatibilityResolution {
        let architecture = resolveArchitecture(request)
        let relatedFiles = request.relatedFiles.isEmpty
            ? request.executableAnalysis?.relatedFiles ?? []
            : request.relatedFiles
        let directX = DirectXDetector.detect(
            executable: request.executableURL,
            relatedFiles: relatedFiles,
            profile: request.gameProfile
        )
        let api = directX.api ?? request.gameProfile?.defaultAPI ?? request.userProfile.graphicsAPI ?? .automatic
        let requiredEngine = request.storeReference.flatMap {
            GameRuntimeProfiles.requiredEngine(provider: $0.provider, externalID: $0.externalID)
        }
        let runtime = bestRuntime(for: request, api: api, architecture: architecture)
        let prefixMode = resolvePrefixMode(request: request, architecture: architecture, runtime: runtime)
        let prefixArchitecture: WinePrefixArchitecture = prefixMode == .legacyWin32 ? .win32 : .win64

        let graphicsResolution: GraphicsStackResolution
        if let runtime {
            graphicsResolution = GraphicsBackendResolver.resolve(
                api: api,
                requestedBackend: request.userProfile.graphicsBackend,
                gameProfile: request.gameProfile,
                runtime: runtime,
                architecture: prefixArchitecture,
                fallback: request.userProfile.graphicsFallback
            )
        } else {
            graphicsResolution = GraphicsStackResolution(
                stack: GraphicsStackCatalog.stack(for: .wineD3D)!,
                score: -1_000,
                reasons: ["No installed runtime is available for validation"]
            )
        }

        let analyzedDependencies = await dependencyAnalyzer.analyze(
            executable: request.executableURL,
            relatedFiles: relatedFiles,
            prefixURL: request.prefixURL,
            userDependencies: request.userProfile.dependencyOverrides
        )
        let logDependencies = await dependencyAnalyzer.analyzeLogs(
            request.runtimeLogs,
            prefixURL: request.prefixURL
        )
        let dependencyRequirements = mergeDependencyRequirements(analyzedDependencies + logDependencies)
        let dependencies = dependencyRequirements.map { requirement in
            DependencyRecommendation(
                dependency: requirement.dependency,
                confidence: requirement.confidence,
                recommendation: requirement.recommendation,
                reason: requirement.reason,
                evidence: requirement.evidence,
                isInstalled: requirement.isInstalled
            )
        }

        var warnings: [CompatibilityWarning] = []
        if directX.api == nil {
            warnings.append(CompatibilityWarning(
                title: "DirectX API could not be confirmed",
                detail: directX.candidates.isEmpty
                    ? "No DirectX import was found in the supplied executable and related files."
                    : "The executable contains conflicting DirectX candidates: \(directX.candidates.map(\.displayName).joined(separator: ", ")).",
                confidence: directX.confidence
            ))
        }
        if request.executable.architecture == nil && architecture == .unknown {
            warnings.append(CompatibilityWarning(
                title: "Executable architecture is unknown",
                detail: "Prefix and runtime recommendations remain conservative until a valid PE header is available.",
                confidence: .low
            ))
        }
        if runtime == nil {
            warnings.append(CompatibilityWarning(
                title: "Runtime not installed",
                detail: "The recommendation is based on game evidence only and has not been validated against an installed runtime.",
                confidence: .low
            ))
        }
        if !graphicsResolution.isAvailable {
            warnings.append(CompatibilityWarning(
                title: "Graphics stack is unavailable",
                detail: graphicsResolution.reasons.joined(separator: "; "),
                confidence: .low
            ))
        }

        let graphicsSource: CompatibilityRecommendationSource = request.userProfile.graphicsBackend == .automatic
            ? (request.gameProfile == nil ? .runtimeCapabilities : .gameProfile)
            : .userProfile
        let graphicsConfidence: CompatibilityConfidence = request.userProfile.graphicsBackend == .automatic
            ? (request.gameProfile != nil && directX.api != nil ? .high : .medium)
            : .verified
        let graphicsRecommendation = GraphicsStackRecommendation(
            backend: graphicsResolution.stack.backend,
            source: graphicsSource,
            confidence: graphicsConfidence,
            reason: graphicsResolution.reasons.joined(separator: "; "),
            evidence: directX.evidence
        )
        let runtimeRecommendation = RuntimeRecommendation(
            runtimeID: runtime?.id,
            engine: runtime?.resolvedEngine ?? requiredEngine,
            confidence: runtime == nil ? .low : .high,
            reason: runtime.map { "Selected \($0.displayName) because it satisfies the executable and graphics constraints." }
                ?? "No installed runtime satisfies all constraints.",
            evidence: runtime.map {
                [DetectionEvidence(source: "runtime capabilities", value: $0.id, detail: $0.runtimeDescription)]
            } ?? []
        )

        return CompatibilityResolution(
            executableArchitecture: architecture,
            recommendedPrefixMode: prefixMode,
            recommendedWindowsVersion: request.userProfile.windowsVersion,
            detectedDirectX: directX,
            recommendedGraphicsStack: graphicsRecommendation,
            requiredDependencies: dependencies,
            runtimeRecommendation: runtimeRecommendation,
            warnings: warnings,
            confidence: overallConfidence(
                directX: directX,
                runtime: runtime,
                graphics: graphicsResolution,
                dependencies: dependencies
            )
        )
    }

    private func resolveArchitecture(_ request: CompatibilityResolutionRequest) -> WindowsExecutableArchitecture {
        if let architecture = request.executable.architecture {
            return architecture == .x86 ? .x86 : .x86_64
        }
        if let primary = request.executableAnalysis?.gameExecutable?.architecture {
            return primary
        }
        guard let url = request.executableURL else { return .unknown }
        return WindowsExecutableArchitecture.inspect(url)
    }

    private func bestRuntime(
        for request: CompatibilityResolutionRequest,
        api: GraphicsAPI,
        architecture: WindowsExecutableArchitecture
    ) -> InstalledRuntime? {
        let profile = request.userProfile
        let requiredEngine: RuntimeEngine?
        if let reference = request.storeReference {
            requiredEngine = GameRuntimeProfiles.requiredEngine(
                provider: reference.provider,
                externalID: reference.externalID
            )
        } else {
            requiredEngine = nil
        }
        let runtimeRequest = RuntimeSelectionRequest(
            architectures: [architecture],
            prefixMode: profile.prefixMode,
            requestedBackend: profile.graphicsBackend,
            directXAPI: api,
            gameProfile: request.gameProfile,
            requiredEngine: requiredEngine,
            runtimeIDOverride: profile.runtimeIDOverride
        )
        return request.installedRuntimes
            .filter { CompatibilityPreparationResolver.runtimeSatisfies($0, request: runtimeRequest) }
            .max { lhs, rhs in
                CompatibilityPreparationResolver.score(lhs, request: runtimeRequest)
                    < CompatibilityPreparationResolver.score(rhs, request: runtimeRequest)
            }
    }

    private func resolvePrefixMode(
        request: CompatibilityResolutionRequest,
        architecture: WindowsExecutableArchitecture,
        runtime: InstalledRuntime?
    ) -> WinePrefixMode {
        let supportsWoW64 = runtime?.features?.resolvedArchitectureCapabilities.usesNewWoW64 == true
        if let explicit = request.userProfile.prefixMode { return explicit }
        if supportsWoW64 { return .wow64 }
        return architecture == .x86 ? .legacyWin32 : .legacyWin64
    }

    private func overallConfidence(
        directX: DirectXDetectionResult,
        runtime: InstalledRuntime?,
        graphics: GraphicsStackResolution,
        dependencies: [DependencyRecommendation]
    ) -> CompatibilityConfidence {
        guard runtime != nil, graphics.isAvailable else { return .low }
        if directX.confidence == .low { return .medium }
        if dependencies.contains(where: { !$0.isInstalled && $0.confidence == .high }) { return .medium }
        return directX.confidence == .high ? .high : .medium
    }

    private func mergeDependencyRequirements(_ requirements: [DependencyRequirement]) -> [DependencyRequirement] {
        var merged: [RuntimeDependency: DependencyRequirement] = [:]
        for requirement in requirements {
            guard let current = merged[requirement.dependency] else {
                merged[requirement.dependency] = requirement
                continue
            }
            let confidence = maxConfidence(current.confidence, requirement.confidence)
            let recommendation = current.recommendation == .required || requirement.recommendation == .required
                ? RuntimeDependencyRecommendation.required
                : (current.recommendation == .recommended || requirement.recommendation == .recommended
                    ? .recommended
                    : .optional)
            merged[requirement.dependency] = DependencyRequirement(
                dependency: requirement.dependency,
                confidence: confidence,
                recommendation: recommendation,
                reason: current.reason == requirement.reason ? current.reason : "\(current.reason) \(requirement.reason)",
                evidence: current.evidence + requirement.evidence,
                isInstalled: current.isInstalled || requirement.isInstalled
            )
        }
        return merged.values.sorted { $0.dependency.rawValue < $1.dependency.rawValue }
    }

    private func maxConfidence(_ lhs: CompatibilityConfidence, _ rhs: CompatibilityConfidence) -> CompatibilityConfidence {
        let rank: [CompatibilityConfidence: Int] = [.low: 0, .medium: 1, .high: 2, .verified: 3]
        return rank[lhs, default: 0] >= rank[rhs, default: 0] ? lhs : rhs
    }
}

// MARK: - Static dependency analysis

nonisolated struct DependencyRequirement: Codable, Hashable, Sendable, Identifiable {
    let id: RuntimeDependency
    let dependency: RuntimeDependency
    let confidence: CompatibilityConfidence
    let recommendation: RuntimeDependencyRecommendation
    let reason: String
    let evidence: [DependencyEvidence]
    let isInstalled: Bool

    init(
        dependency: RuntimeDependency,
        confidence: CompatibilityConfidence,
        recommendation: RuntimeDependencyRecommendation = .required,
        reason: String,
        evidence: [DependencyEvidence],
        isInstalled: Bool
    ) {
        id = dependency
        self.dependency = dependency
        self.confidence = confidence
        self.recommendation = recommendation
        self.reason = reason
        self.evidence = evidence
        self.isInstalled = isInstalled
    }

    var confidenceScore: Double { evidence.map(\.confidenceWeight).max() ?? 0 }
    var mediaCapabilities: Set<MediaCompatibilityCapability> {
        Set(evidence.compactMap(\.mediaCapability))
    }
}

private nonisolated func mediaEvidenceDetail(
    extension mediaExtension: String,
    fileName: String,
    hasMediaFoundationImports: Bool,
    hasDirectShowImports: Bool
) -> String {
    switch mediaExtension {
    case "wmv", "asf", "wma":
        return "Found \(fileName), a strong Windows Media asset signal."

    case "mp4" where hasMediaFoundationImports:
        return "Found \(fileName) together with Media Foundation imports."

    case "mp4":
        return "Found \(fileName), but no Media Foundation imports were detected."

    case "avi" where hasDirectShowImports:
        return "Found \(fileName) together with DirectShow imports."

    case "avi":
        return "Found \(fileName), but no DirectShow imports were detected."

    default:
        return "Found media asset \(fileName)."
    }
}

actor DependencyAnalyzer {
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    func analyze(
        executable: URL?,
        relatedFiles: [URL] = [],
        prefixURL: URL? = nil,
        userDependencies: Set<RuntimeDependency> = []
    ) -> [DependencyRequirement] {
        var evidenceByDependency: [RuntimeDependency: [DependencyEvidence]] = [:]
        let files = ([executable].compactMap { $0 } + relatedFiles).deduplicatedURLs
        for file in files {
            guard let data = read(file) else { continue }
            let inspection = WindowsPEInspection.inspect(file, fileManager: fileManager)
            let text = inspection.isPE ? nil : String(decoding: data, as: UTF8.self).lowercased()
            for signature in Self.signatures {
                // Managed libraries beside a game run on whatever hosts them,
                // usually Unity's own Mono. Only the program itself counts.
                if file != executable,
                   AutomaticRuntimeDependencyDetection.hostFrameworks.contains(signature.dependency) { continue }
                for library in signature.libraries where Self.matches(library, imports: inspection.imports, fallbackText: text) {
                    let source: String
                    if inspection.isPE {
                        source = file == executable ? "PE import table" : "related PE import table"
                    } else {
                        source = file == executable ? "bounded executable strings" : "related game file strings"
                    }
                    evidenceByDependency[signature.dependency, default: []].append(DependencyEvidence(
                        source: source,
                        library: library,
                        detail: "\(file.lastPathComponent) references \(library), which maps to \(signature.detail)."
                    ))
                }
            }

            let mediaExtension = file.pathExtension.lowercased()
            let mediaEvidence = evidenceByDependency[.windowsMediaCompatibility] ?? []
            let hasMediaFoundationImport = mediaEvidence.contains {
                $0.mediaCapability == .mediaFoundation && $0.source != "game file inventory"
            }
            let hasDirectShowImport = mediaEvidence.contains {
                $0.mediaCapability == .directShow && $0.source != "game file inventory"
            }
            let shouldAddMediaAsset = switch mediaExtension {
            case "wmv", "asf", "wma": true
            case "mp4": hasMediaFoundationImport
            case "avi": hasDirectShowImport
            default: false
            }
            if shouldAddMediaAsset {
                evidenceByDependency[.windowsMediaCompatibility, default: []].append(
                    DependencyEvidence(
                        source: "game file inventory",
                        library: mediaExtension,
                        detail: mediaEvidenceDetail(
                            extension: mediaExtension,
                            fileName: file.lastPathComponent,
                            hasMediaFoundationImports: hasMediaFoundationImport,
                            hasDirectShowImports: hasDirectShowImport
                        )
                    )
                )
            }
        }

        var results: [DependencyRequirement] = []
        for dependency in RuntimeDependency.allCases {
            var evidence = evidenceByDependency[dependency] ?? []
            if userDependencies.contains(dependency) {
                evidence.append(DependencyEvidence(
                    source: "user profile",
                    library: dependency.rawValue,
                    detail: "This dependency was explicitly selected by the user."
                ))
            }
            guard !evidence.isEmpty else { continue }
            let installed = prefixURL.map { Self.isInstalled(dependency, prefixURL: $0, fileManager: fileManager) } ?? false
            let hasMediaAsset = dependency == .windowsMediaCompatibility && evidence.contains { $0.source == "game file inventory" }
            let confirmedRuntimeFailure = evidence.contains { $0.source == "Wine log" }
            let confirmedImport = evidence.contains { $0.source == "PE import table" }
            let recommendation: RuntimeDependencyRecommendation = userDependencies.contains(dependency) || confirmedRuntimeFailure
                ? .required
                : (hasMediaAsset ? .recommended : (confirmedImport ? .required : .recommended))
            let reason: String
            if userDependencies.contains(dependency) {
                reason = "\(dependency.displayName) is required by the current compatibility profile."
            } else if confirmedRuntimeFailure {
                reason = "Wine logs report a missing or unloadable \(dependency.displayName) component."
            } else if hasMediaAsset {
                let capabilities = evidence.compactMap(\.mediaCapability)
                let capabilityText = Set(capabilities).map(\.displayName).sorted().joined(separator: " + ")
                reason = capabilityText.isEmpty
                    ? "Game media suggests optional \(dependency.displayName) support."
                    : "Game media and \(capabilityText) evidence suggest optional \(dependency.displayName) support."
            } else if confirmedImport {
                reason = "\(dependency.displayName) is required by a Windows executable import."
            } else {
                reason = "Game files indicate possible use of \(dependency.displayName); Boreal will not install it automatically without a confirmed import."
            }
            let score = evidence.map(\.confidenceWeight).max() ?? 0
            results.append(DependencyRequirement(
                dependency: dependency,
                confidence: Self.confidence(for: score, dependency: dependency, hasMediaAsset: hasMediaAsset),
                recommendation: recommendation,
                reason: reason,
                evidence: evidence,
                isInstalled: installed
            ))
        }
        return results.sorted { $0.dependency.rawValue < $1.dependency.rawValue }
    }

    func analyzeLogs(
        _ logs: [URL],
        prefixURL: URL? = nil
    ) -> [DependencyRequirement] {
        let values = logs.compactMap(read).map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n").lowercased()
        // The library must be named on the line that reports it missing.
        let missingLines = values.split(whereSeparator: \.isNewline).filter { $0.contains("not found") }
        var result: [DependencyRequirement] = []
        for signature in Self.signatures {
            let missing = signature.libraries.first { library in
                missingLines.contains { $0.contains(library.lowercased()) }
            }
            guard let missing else { continue }
            result.append(DependencyRequirement(
                dependency: signature.dependency,
                confidence: .verified,
                recommendation: .required,
                reason: "Wine logs report that \(missing) could not be loaded.",
                evidence: [DependencyEvidence(source: "Wine log", library: missing, detail: "The library was reported as missing by the runtime.")],
                isInstalled: prefixURL.map { Self.isInstalled(signature.dependency, prefixURL: $0, fileManager: fileManager) } ?? false
            ))
        }
        return result.sorted { $0.dependency.rawValue < $1.dependency.rawValue }
    }

    private func read(_ url: URL) -> Data? {
        guard fileManager.fileExists(atPath: url.path), let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: 32 * 1_024 * 1_024)
    }

    private static let signatures: [DependencySignature] = [
        DependencySignature(.windowsMediaCompatibility, ["mf.dll", "mfplat.dll", "mfreadwrite.dll", "mfplay.dll", "wmvcore.dll", "wmv9vcm.dll"], "Windows Media / Media Foundation"),
        DependencySignature(.windowsMediaCompatibility, ["quartz.dll", "qasf.dll", "qedit.dll", "amstream.dll"], "Windows Media / DirectShow"),
        DependencySignature(.vc2005, ["vcruntime80.dll", "msvcp80.dll", "msvcr80.dll", "mfc80.dll"], "Visual C++ 2005"),
        DependencySignature(.vc2008, ["vcruntime90.dll", "msvcp90.dll", "msvcr90.dll", "mfc90.dll"], "Visual C++ 2008 SP1"),
        DependencySignature(.vc2015To2022, ["vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll"], "Visual C++ 2015–2022"),
        DependencySignature(.vc2010, ["msvcp100.dll", "msvcr100.dll"], "Visual C++ 2010"),
        DependencySignature(.vc2012, ["msvcp110.dll", "msvcr110.dll", "mfc110.dll"], "Visual C++ 2012"),
        DependencySignature(.vc2013, ["msvcp120.dll", "msvcr120.dll", "mfc120.dll"], "Visual C++ 2013"),
        DependencySignature(.xinput, ["xinput1_3.dll", "xinput1_4.dll", "xinput9_1_0.dll"], "XInput"),
        DependencySignature(.xact, ["xactengine3_7.dll", "xactengine2_0.dll"], "XACT"),
        DependencySignature(.xaudio, ["xaudio2_7.dll", "xaudio2_8.dll", "xaudio2_9.dll", "x3daudio1_7.dll"], "XAudio"),
        DependencySignature(.legacyDirectX, ["d3dx9_", "d3dcompiler_43.dll"], "Legacy DirectX"),
        DependencySignature(.physX, ["physxloader.dll", "physx3"], "PhysX"),
        DependencySignature(.dotNetFramework, ["mscoree.dll"], ".NET Framework"),
        DependencySignature(.openAL, ["openal32.dll"], "OpenAL"),
        DependencySignature(.xna, ["microsoft.xna.framework", "xnanative.dll"], "XNA Framework"),
        DependencySignature(.msxml, ["msxml3.dll", "msxml4.dll", "msxml6.dll"], "MSXML")
    ]

    private struct DependencySignature {
        let dependency: RuntimeDependency
        let libraries: [String]
        let detail: String

        init(_ dependency: RuntimeDependency, _ libraries: [String], _ detail: String) {
            self.dependency = dependency
            self.libraries = libraries
            self.detail = detail
        }
    }

    private static func confidence(
        for score: Double,
        dependency: RuntimeDependency,
        hasMediaAsset: Bool
    ) -> CompatibilityConfidence {
        if dependency == .windowsMediaCompatibility && hasMediaAsset && score < 0.8 { return .medium }
        if score >= 0.95 { return .verified }
        if score >= 0.8 { return .high }
        if score >= 0.5 { return .medium }
        return .low
    }

    private static func matches(_ signature: String, imports: Set<String>, fallbackText: String?) -> Bool {
        let normalized = signature.lowercased()
        if imports.contains(where: { imported in
            imported == normalized || (normalized.hasSuffix("_") && imported.hasPrefix(normalized)) || (normalized.hasSuffix("3") && imported.hasPrefix(normalized))
        }) {
            return true
        }
        return fallbackText?.contains(normalized) == true
    }

    private static func isInstalled(_ dependency: RuntimeDependency, prefixURL: URL, fileManager: FileManager) -> Bool {
        let marker = prefixURL.appending(path: ".boreal-dependencies/\(dependency.rawValue)")
        let legacyMarker = dependency == .legacyDirectX
            ? prefixURL.appending(path: ".boreal-dependencies/directXRuntime")
            : nil
        if fileManager.fileExists(atPath: marker.path) || legacyMarker.map({ fileManager.fileExists(atPath: $0.path) }) == true {
            return true
        }
        let roots = [
            prefixURL.appending(path: "drive_c/windows/system32", directoryHint: .isDirectory),
            prefixURL.appending(path: "drive_c/windows/syswow64", directoryHint: .isDirectory)
        ]
        return roots.contains { root in
            guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return false }
            for case let url as URL in enumerator {
                let name = url.lastPathComponent.lowercased()
                if dependency.detectionLibraries.contains(where: { name == $0.lowercased() || ($0.hasSuffix("_") && name.hasPrefix($0.lowercased())) }) {
                    return true
                }
            }
            return false
        }
    }
}

// MARK: - Launch diagnostics

nonisolated enum LaunchFailureCategory: String, Codable, CaseIterable, Hashable, Sendable {
    case missingDependency
    case architectureMismatch
    case unsupportedDirectX
    case graphicsInitialization
    case runtimeFailure
    case missingExecutable
    case invalidWorkingDirectory
    case providerFailure
    case launcherFailure
    case antiCheatSuspected
    case permissionFailure
    case corruptedPrefix
    case applicationCrash
    case unknown
}

nonisolated struct DiagnosticEvidence: Codable, Hashable, Sendable, Identifiable {
    let id: UUID
    let source: String
    let detail: String

    init(id: UUID = UUID(), source: String, detail: String) {
        self.id = id
        self.source = source
        self.detail = detail
    }
}

nonisolated enum DiagnosticActionKind: String, Codable, Hashable, Sendable {
    case installDependency
    case changeGraphicsBackend
    case inspectLogs
    case verifyInstallation
    case rebuildEnvironment
    case revealExecutable
    case enableAVX
    case retry
}

nonisolated extension DiagnosticActionKind {
    var symbol: String {
        switch self {
        case .installDependency: "shippingbox"
        case .changeGraphicsBackend: "paintbrush.pointed"
        case .inspectLogs: "doc.text.magnifyingglass"
        case .verifyInstallation: "checkmark.seal"
        case .rebuildEnvironment: "arrow.triangle.2.circlepath"
        case .revealExecutable: "folder"
        case .enableAVX: "cpu"
        case .retry: "arrow.clockwise"
        }
    }
}

nonisolated struct DiagnosticAction: Codable, Hashable, Sendable, Identifiable {
    let id: UUID
    let kind: DiagnosticActionKind
    let title: String
    let requiresConfirmation: Bool

    init(id: UUID = UUID(), kind: DiagnosticActionKind, title: String, requiresConfirmation: Bool = false) {
        self.id = id
        self.kind = kind
        self.title = title
        self.requiresConfirmation = requiresConfirmation
    }
}

nonisolated struct LaunchFailureInput: Sendable {
    let exitCode: Int32?
    let stdout: String
    let stderr: String
    let wineLogs: [String]
    let rendererLogs: [String]
    let launchPlan: LaunchPlan?
    let runtime: InstalledRuntime?
    let environment: ManagedBorealEnvironment?
    let dependencyStatuses: [RuntimeDependencyStatus]

    init(
        exitCode: Int32? = nil,
        stdout: String = "",
        stderr: String = "",
        wineLogs: [String] = [],
        rendererLogs: [String] = [],
        launchPlan: LaunchPlan? = nil,
        runtime: InstalledRuntime? = nil,
        environment: ManagedBorealEnvironment? = nil,
        dependencyStatuses: [RuntimeDependencyStatus] = []
    ) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.wineLogs = wineLogs
        self.rendererLogs = rendererLogs
        self.launchPlan = launchPlan
        self.runtime = runtime
        self.environment = environment
        self.dependencyStatuses = dependencyStatuses
    }
}

nonisolated struct LaunchFailureDiagnosis: Codable, Hashable, Sendable {
    let category: LaunchFailureCategory
    let confidence: CompatibilityConfidence
    let summary: String
    let evidence: [DiagnosticEvidence]
    let suggestedActions: [DiagnosticAction]
    /// The component the log named as missing.
    var dependency: RuntimeDependency? = nil
}

nonisolated enum LaunchRepairError: LocalizedError, Sendable {
    case unsupported(LaunchFailureCategory)
    case noActionableDependency

    var errorDescription: String? {
        switch self {
        case .unsupported(let category): String(localized: "Boreal has no automatic repair for this problem: \(category.playerTitle).", table: "Errors")
        case .noActionableDependency: String(localized: "The failure did not identify a missing dependency that can be installed safely.", table: "Errors")
        }
    }
}

/// Reads the parts of a launch log that explain a failure. Wine reports
/// start-up problems first and a crash last, while a long session fills the
/// middle with frame-rate lines.
nonisolated enum LaunchLogExcerpt {
    static func read(_ url: URL, head: Int = 128 * 1_024, tail: Int = 512 * 1_024) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return "" }
        try? handle.seek(toOffset: 0)
        guard size > UInt64(head + tail) else {
            return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
        }
        let beginning = String(decoding: (try? handle.read(upToCount: head)) ?? Data(), as: UTF8.self)
        try? handle.seek(toOffset: size - UInt64(tail))
        let ending = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
        // Both cuts can fall inside a line; a half line is not evidence.
        let wholeBeginning = beginning.lastIndex(where: \.isNewline).map { String(beginning[..<$0]) } ?? beginning
        let wholeEnding = ending.firstIndex(where: \.isNewline).map { String(ending[ending.index(after: $0)...]) } ?? ending
        return wholeBeginning + "\n" + wholeEnding
    }
}

actor LaunchFailureAnalyzer {
    /// A log split once into lines, so that every rule can require its
    /// evidence to stand on a single line. Words that merely occur somewhere
    /// in a long log say nothing about why a game stopped.
    private struct LaunchOutput {
        let lines: [(original: Substring, lowercased: String)]

        init(_ text: String) {
            lines = text.split(whereSeparator: \.isNewline).map { ($0, $0.lowercased()) }
        }

        func first(_ matches: (String) -> Bool) -> String? {
            lines.first { matches($0.lowercased) }.map { Self.trimmed($0.original) }
        }

        func first(containing terms: [String], and others: [String]) -> String? {
            first { line in terms.contains(where: line.contains) && others.contains(where: line.contains) }
        }

        func last(_ matches: (String) -> Bool) -> String? {
            lines.last { matches($0.lowercased) }.map { Self.trimmed($0.original) }
        }

        func firstOriginal(matching pattern: String) -> String? {
            lines.first { $0.original.range(of: pattern, options: .regularExpression) != nil }.map { Self.trimmed($0.original) }
        }

        private static func trimmed(_ line: Substring) -> String {
            String(line.trimmingCharacters(in: .whitespaces).prefix(400))
        }
    }

    private static let failureWords = ["fail", "error", "unable", "could not", "couldn't", "cannot", "can't", "not supported", "unsupported", "not found"]
    private static let crashMarkers = [
        "unhandled page fault", "unhandled exception", "unhandled c++ exception", "unhandled illegal instruction",
        "unhandled privileged instruction", "unhandled stack overflow", "unhandled division by zero",
        "unhandled array bounds", "unhandled unaligned access", "unhandled wine assertion"
    ]

    func analyze(_ input: LaunchFailureInput) -> LaunchFailureDiagnosis {
        let output = LaunchOutput(([input.stdout, input.stderr] + input.wineLogs + input.rendererLogs).joined(separator: "\n"))
        if let plan = input.launchPlan {
            if !FileManager.default.fileExists(atPath: plan.executable.path) {
                return diagnosis(.missingExecutable, .verified, String(localized: "The game executable is missing.", table: "Errors"), [
                    DiagnosticEvidence(source: "Launch plan", detail: plan.executable.path)
                ], [.init(kind: .revealExecutable, title: "Reveal installation")])
            }
            if !FileManager.default.fileExists(atPath: plan.workingDirectory.path) {
                return diagnosis(.invalidWorkingDirectory, .verified, String(localized: "The launch working directory is missing.", table: "Errors"), [
                    DiagnosticEvidence(source: "Launch plan", detail: plan.workingDirectory.path)
                ], [.init(kind: .verifyInstallation, title: "Verify installation")])
            }
            if plan.executableArchitecture == .x86 && plan.prefixMode == .legacyWin64 {
                return diagnosis(.architectureMismatch, .high, String(localized: "The 32-bit executable is paired with a legacy Win64 prefix.", table: "Errors"), [
                    DiagnosticEvidence(source: "Launch plan", detail: "Executable architecture: x86; prefix: legacy Win64")
                ], [.init(kind: .rebuildEnvironment, title: "Rebuild with a compatible prefix", requiresConfirmation: true)])
            }
            if plan.executableArchitecture == .x86_64 && plan.prefixMode == .legacyWin32 {
                return diagnosis(.architectureMismatch, .high, String(localized: "The 64-bit executable cannot run in a legacy Win32 prefix.", table: "Errors"), [
                    DiagnosticEvidence(source: "Launch plan", detail: "Executable architecture: x86_64; prefix: legacy Win32")
                ], [.init(kind: .rebuildEnvironment, title: "Rebuild with a compatible prefix", requiresConfirmation: true)])
            }
        }

        let viewLogs = DiagnosticAction(kind: .inspectLogs, title: "View logs")
        if let missing = missingDependency(in: output) {
            var result = diagnosis(.missingDependency, .high, String(localized: "A Windows dependency could not be loaded.", table: "Errors"), [
                DiagnosticEvidence(source: "Wine output", detail: "\(missing.line) (\(missing.dependency.displayName))")
            ], [.init(kind: .installDependency, title: "Install missing dependency", requiresConfirmation: true), viewLogs])
            result.dependency = missing.dependency
            return result
        }
        // "EAC" is matched as a word of its own: the letters also occur in
        // "each", "reached" and "unreachable".
        if let line = output.first({ line in
            ["anti-cheat", "anticheat", "battleye", "beservice"].contains(where: line.contains)
        }) ?? output.firstOriginal(matching: #"(^|[^A-Za-z])(EAC|eac_launcher|EOSAC)([^A-Za-z]|$)"#) {
            return diagnosis(.antiCheatSuspected, .medium, String(localized: "The launch output suggests an anti-cheat compatibility restriction.", table: "Errors"), [
                DiagnosticEvidence(source: "Launch output", detail: line),
                DiagnosticEvidence(source: "Launch output", detail: "An anti-cheat marker was found; the game vendor may block Wine.")
            ], [viewLogs])
        }
        if let backend = input.launchPlan?.graphicsBackend, backend == .dxmt || backend == .dxvk,
           let line = output.first(containing: ["d3d12"], and: Self.failureWords) {
            return diagnosis(.unsupportedDirectX, .high, String(localized: "DirectX 12 initialization is not supported by the selected renderer.", table: "Errors"), [
                DiagnosticEvidence(source: "Renderer output", detail: line),
                DiagnosticEvidence(source: "Renderer output", detail: "DirectX 12 was requested with \(backend.displayName).")
            ], [.init(kind: .changeGraphicsBackend, title: "Choose a DirectX 12 renderer"), viewLogs])
        }
        if let line = output.first({ line in
            line.contains("err:")
                && ["d3d", "dxgi", "vulkan", "metal"].contains(where: line.contains)
                && Self.failureWords.contains(where: line.contains)
        }) {
            return diagnosis(.graphicsInitialization, .medium, String(localized: "The graphics renderer failed during initialization.", table: "Errors"), [
                DiagnosticEvidence(source: "Renderer output", detail: line)
            ], [.init(kind: .changeGraphicsBackend, title: "Review graphics settings"), viewLogs])
        }
        if let crash = applicationCrash(in: output, plan: input.launchPlan) { return crash }
        if let line = output.first(containing: ["wineserver", "wineboot"], and: Self.failureWords)
            ?? output.first(containing: ["prefix"], and: ["corrupt", "not a valid wine prefix"]) {
            return diagnosis(.corruptedPrefix, .medium, String(localized: "The Wine environment appears to be incomplete or corrupted.", table: "Errors"), [
                DiagnosticEvidence(source: "Wine output", detail: line)
            ], [.init(kind: .rebuildEnvironment, title: "Rebuild environment", requiresConfirmation: true), viewLogs])
        }
        if let line = output.first({ $0.contains("permission denied") || $0.contains("operation not permitted") }) {
            return diagnosis(.permissionFailure, .high, String(localized: "The game or environment could not be accessed.", table: "Errors"), [
                DiagnosticEvidence(source: "Launch output", detail: line)
            ], [.init(kind: .verifyInstallation, title: "Verify installation"), viewLogs])
        }
        if let line = output.first(
            containing: ["steam", "gog", "legendary", "epic", "provider"],
            and: ["authentication", "login", "request failed", "api error", "download failed"]
        ) {
            return diagnosis(.providerFailure, .medium, String(localized: "The store provider failed before the game could launch.", table: "Errors"), [
                DiagnosticEvidence(source: "Provider output", detail: line)
            ], [.init(kind: .verifyInstallation, title: "Check provider connection"), viewLogs])
        }
        if let line = output.first(containing: ["launcher"], and: ["failed", "not found"]) {
            return diagnosis(.launcherFailure, .medium, String(localized: "The game's launcher failed before the game executable started.", table: "Errors"), [
                DiagnosticEvidence(source: "Launch output", detail: line)
            ], [.init(kind: .verifyInstallation, title: "Verify installation"), viewLogs])
        }
        if let exitCode = input.exitCode, exitCode != 0 {
            return diagnosis(.runtimeFailure, .low, String(localized: "The Windows process exited with code \(String(exitCode)).", table: "Errors"), [
                DiagnosticEvidence(source: "Process result", detail: String(localized: "Exit code: \(String(exitCode))", table: "Errors"))
            ], [.init(kind: .inspectLogs, title: "View logs"), .init(kind: .retry, title: "Try again")])
        }
        return diagnosis(.unknown, .low, String(localized: "Boreal could not determine the launch failure cause.", table: "Errors"), [
            DiagnosticEvidence(source: "Launch output", detail: String(localized: "No recognized high-signal failure marker was found.", table: "Errors"))
        ], [.init(kind: .inspectLogs, title: "View logs"), .init(kind: .retry, title: "Try again")])
    }

    /// Wine names the library and the failure on one line, for example
    /// "err:module:import_dll Library MSVCP140.dll (which is needed by …) not found".
    private func missingDependency(in output: LaunchOutput) -> (dependency: RuntimeDependency, line: String)? {
        let failures = ["not found", "failed to load", "could not load", "couldn't load", "cannot load"]
        for dependency in RuntimeDependency.allCases {
            let names = dependency.detectionLibraries.map { $0.lowercased() }
            if let line = output.first(containing: names, and: failures) {
                return (dependency, line)
            }
        }
        return nil
    }

    private func applicationCrash(in output: LaunchOutput, plan: LaunchPlan?) -> LaunchFailureDiagnosis? {
        let viewLogs = DiagnosticAction(kind: .inspectLogs, title: "View logs")
        let retry = DiagnosticAction(kind: .retry, title: "Try again")
        if let line = output.last({ line in Self.crashMarkers.contains(where: line.contains) }) {
            let evidence = [DiagnosticEvidence(source: "Wine output", detail: line)]
            guard line.lowercased().contains("illegal instruction") else {
                return diagnosis(.applicationCrash, .high, String(localized: "The game started and then crashed.", table: "Errors"), evidence, [viewLogs, retry])
            }
            // Rosetta reports AVX as missing unless a program is told
            // otherwise; games that use it without checking stop right here.
            return plan?.compatibilityProfile?.advertisesAVX == true
                ? diagnosis(.applicationCrash, .high, String(localized: "The game used a processor instruction that Rosetta cannot run.", table: "Errors"), evidence, [viewLogs])
                : diagnosis(
                    .applicationCrash, .high,
                    String(localized: "The game used a processor instruction that was unavailable. It may need AVX.", table: "Errors"),
                    evidence,
                    [.init(kind: .enableAVX, title: "Turn on AVX in this game's settings, then try again"), viewLogs]
                )
        }
        if let line = output.last({ $0.contains("unimplemented function") }) {
            return diagnosis(.applicationCrash, .high, String(localized: "The game called a Windows function that this Wine version does not have.", table: "Errors"), [
                DiagnosticEvidence(source: "Wine output", detail: line)
            ], [.init(kind: .changeGraphicsBackend, title: "Try a different or newer runtime"), viewLogs])
        }
        return nil
    }

    private func diagnosis(
        _ category: LaunchFailureCategory,
        _ confidence: CompatibilityConfidence,
        _ summary: String,
        _ evidence: [DiagnosticEvidence],
        _ actions: [DiagnosticAction]
    ) -> LaunchFailureDiagnosis {
        LaunchFailureDiagnosis(category: category, confidence: confidence, summary: summary, evidence: evidence, suggestedActions: actions)
    }
}

// MARK: - Trace IDs and operation state

nonisolated struct OperationTraceID: Hashable, Codable, Sendable, CustomStringConvertible {
    let rawValue: UUID

    init(_ rawValue: UUID = UUID()) { self.rawValue = rawValue }
    var description: String { rawValue.uuidString.lowercased() }
    var shortValue: String { String(description.prefix(8)) }
}

nonisolated enum BorealOperationKind: String, Codable, Hashable, Sendable {
    case creatingSnapshot
    case restoringSnapshot
    case analyzingCompatibility
    case scanningSaves
    case creatingSaveBackup
    case calculatingStorage
    case repairingEnvironment
    case benchmarkCapture
    case installingModification
}

nonisolated struct BorealOperationState: Codable, Hashable, Sendable, Identifiable {
    let id: OperationTraceID
    let kind: BorealOperationKind
    var progress: Double?
    var phase: String
    var canCancel: Bool

    init(id: OperationTraceID = OperationTraceID(), kind: BorealOperationKind, progress: Double? = nil, phase: String, canCancel: Bool = true) {
        self.id = id
        self.kind = kind
        self.progress = progress
        self.phase = phase
        self.canCancel = canCancel
    }
}

// MARK: - Environment snapshots and rollback

nonisolated enum SnapshotReason: String, Codable, CaseIterable, Hashable, Sendable {
    case dependencyInstallation
    case graphicsBackendChange
    case dllOverrideChange
    case windowsVersionChange
    case manualCompatibilityChange
    case environmentRepair
    case runtimeMigration
    case modInstallation
    case beforeRestore
}

nonisolated enum SnapshotStorageMode: String, Codable, Hashable, Sendable {
    case cloneOnWrite
    case copy
}

nonisolated struct EnvironmentSnapshot: Codable, Identifiable, Hashable, Sendable {
    let schemaVersion: Int
    let id: UUID
    let environmentID: UUID
    let createdAt: Date
    let reason: SnapshotReason
    let sourceConfiguration: EnvironmentConfiguration
    let snapshotURL: URL
    let sizeBytes: Int64?
    let storageMode: SnapshotStorageMode
    let traceID: OperationTraceID

    init(
        schemaVersion: Int = BorealStorageSchema.current,
        id: UUID = UUID(),
        environmentID: UUID,
        createdAt: Date = .now,
        reason: SnapshotReason,
        sourceConfiguration: EnvironmentConfiguration,
        snapshotURL: URL,
        sizeBytes: Int64? = nil,
        storageMode: SnapshotStorageMode = .copy,
        traceID: OperationTraceID = OperationTraceID()
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.environmentID = environmentID
        self.createdAt = createdAt
        self.reason = reason
        self.sourceConfiguration = sourceConfiguration
        self.snapshotURL = snapshotURL
        self.sizeBytes = sizeBytes
        self.storageMode = storageMode
        self.traceID = traceID
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, environmentID, createdAt, reason, sourceConfiguration
        case snapshotURL, sizeBytes, storageMode, traceID
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        guard schemaVersion <= BorealStorageSchema.current else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: values, debugDescription: "Unsupported snapshot schema version")
        }
        id = try values.decode(UUID.self, forKey: .id)
        environmentID = try values.decode(UUID.self, forKey: .environmentID)
        createdAt = try values.decodeIfPresent(Date.self, forKey: .createdAt) ?? .distantPast
        reason = try values.decodeIfPresent(SnapshotReason.self, forKey: .reason) ?? .manualCompatibilityChange
        sourceConfiguration = try values.decode(EnvironmentConfiguration.self, forKey: .sourceConfiguration)
        snapshotURL = try values.decode(URL.self, forKey: .snapshotURL)
        sizeBytes = try values.decodeIfPresent(Int64.self, forKey: .sizeBytes)
        storageMode = try values.decodeIfPresent(SnapshotStorageMode.self, forKey: .storageMode) ?? .copy
        traceID = try values.decodeIfPresent(OperationTraceID.self, forKey: .traceID) ?? OperationTraceID()
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(schemaVersion, forKey: .schemaVersion)
        try values.encode(id, forKey: .id)
        try values.encode(environmentID, forKey: .environmentID)
        try values.encode(createdAt, forKey: .createdAt)
        try values.encode(reason, forKey: .reason)
        try values.encode(sourceConfiguration, forKey: .sourceConfiguration)
        try values.encode(snapshotURL, forKey: .snapshotURL)
        try values.encodeIfPresent(sizeBytes, forKey: .sizeBytes)
        try values.encode(storageMode, forKey: .storageMode)
        try values.encode(traceID, forKey: .traceID)
    }
}

nonisolated struct EnvironmentSnapshotPruneResult: Sendable {
    var removedCount: Int = 0
    var freedBytes: Int64 = 0
}

nonisolated enum SnapshotError: LocalizedError, Sendable {
    case activeSession
    case insufficientSpace
    case sourceMissing
    case validationFailed
    case restoreFailed
    case invalidSnapshot

    var errorDescription: String? {
        switch self {
        case .activeSession: String(localized: "The environment has an active game session. Stop it before restoring a snapshot.", table: "Errors")
        case .insufficientSpace: String(localized: "There is not enough space to create a safe snapshot.", table: "Errors")
        case .sourceMissing: String(localized: "The environment files to snapshot are missing.", table: "Errors")
        case .validationFailed: String(localized: "The snapshot did not pass validation.", table: "Errors")
        case .restoreFailed: String(localized: "The environment could not be restored atomically.", table: "Errors")
        case .invalidSnapshot: String(localized: "The snapshot is incomplete or belongs to another environment.", table: "Errors")
        }
    }
}

actor EnvironmentSnapshotManager {
    private let snapshotsRootURL: URL
    private let fileManager: FileManager

    init(snapshotsRootURL: URL, fileManager: FileManager = .default) {
        self.snapshotsRootURL = snapshotsRootURL.standardizedFileURL
        self.fileManager = fileManager
    }

    init(applicationSupportURL: URL, fileManager: FileManager = .default) {
        self.init(snapshotsRootURL: applicationSupportURL.appending(path: "Snapshots", directoryHint: .isDirectory), fileManager: fileManager)
    }

    func createSnapshot(
        for environment: ManagedBorealEnvironment,
        reason: SnapshotReason,
        traceID: OperationTraceID = OperationTraceID()
    ) async throws -> EnvironmentSnapshot {
        try await PrefixUsageCoordinator.shared.withLock(for: environment.prefixURL) {
            try await self.createSnapshotUnderPrefixLock(for: environment, reason: reason, traceID: traceID)
        }
    }

    private func createSnapshotUnderPrefixLock(
        for environment: ManagedBorealEnvironment,
        reason: SnapshotReason,
        traceID: OperationTraceID
    ) async throws -> EnvironmentSnapshot {
        guard fileManager.fileExists(atPath: environment.rootURL.path) else { throw SnapshotError.sourceMissing }
        let sourceSize = allocatedSize(of: environment.rootURL)
        if let sourceSize,
           let available = GameStorage.availableCapacity(at: snapshotsRootURL.deletingLastPathComponent()),
           available < sourceSize {
            throw SnapshotError.insufficientSpace
        }
        let snapshotID = UUID()
        let directory = snapshotsRootURL
            .appending(path: environment.id.uuidString, directoryHint: .isDirectory)
            .appending(path: snapshotID.uuidString, directoryHint: .isDirectory)
        let staging = directory.deletingLastPathComponent().appending(path: ".\(snapshotID.uuidString).staging", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: staging.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fileManager.removeItem(at: staging)
        do {
            try fileManager.copyItem(at: environment.rootURL, to: staging)
            let snapshot = EnvironmentSnapshot(
                id: snapshotID,
                environmentID: environment.id,
                reason: reason,
                sourceConfiguration: environment.configuration,
                snapshotURL: directory,
                sizeBytes: allocatedSize(of: staging),
                storageMode: .copy,
                traceID: traceID
            )
            guard validateSnapshot(staging, environmentID: environment.id) else { throw SnapshotError.validationFailed }
            try fileManager.moveItem(at: staging, to: directory)
            try writeMetadata(snapshot)
            return snapshot
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
    }

    func snapshots(for environmentID: UUID) -> [EnvironmentSnapshot] {
        let directory = snapshotsRootURL.appending(path: environmentID.uuidString, directoryHint: .isDirectory)
        guard let children = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        return children.compactMap { child in
            let metadataURL = child.appending(path: "snapshot.json")
            guard let data = try? Data(contentsOf: metadataURL), let value = try? JSONDecoder().decode(EnvironmentSnapshot.self, from: data), fileManager.fileExists(atPath: value.snapshotURL.path) else { return nil }
            return value
        }.sorted { $0.createdAt > $1.createdAt }
    }

    /// Keeps recent recovery points for environments that still exist and
    /// removes old snapshots whose source environment has been deleted.
    /// Every retained environment keeps at least its newest valid snapshot.
    func pruneSnapshots(
        retainingEnvironmentIDs: Set<UUID>,
        maximumSnapshotsPerEnvironment: Int = 2,
        maximumTotalBytes: Int64 = 8 * 1_024 * 1_024 * 1_024,
        orphanGracePeriod: TimeInterval = 7 * 24 * 60 * 60,
        now: Date = .now
    ) -> EnvironmentSnapshotPruneResult {
        guard let environmentDirectories = try? fileManager.contentsOfDirectory(
            at: snapshotsRootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: []
        ) else { return EnvironmentSnapshotPruneResult() }

        let cutoff = now.addingTimeInterval(-orphanGracePeriod)
        let stagingCutoff = now.addingTimeInterval(-24 * 60 * 60)
        let maximumPerEnvironment = max(maximumSnapshotsPerEnvironment, 1)
        var result = EnvironmentSnapshotPruneResult()
        var retainedByEnvironment: [UUID: [SnapshotPruneEntry]] = [:]

        for environmentDirectory in environmentDirectories {
            guard (try? environmentDirectory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { continue }
            if environmentDirectory.lastPathComponent.hasSuffix(".staging") {
                removeIfOlder(environmentDirectory, than: stagingCutoff, result: &result)
                continue
            }
            if environmentDirectory.lastPathComponent.hasPrefix(".") { continue }
            guard (try? environmentDirectory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            guard let environmentID = UUID(uuidString: environmentDirectory.lastPathComponent) else {
                removeIfOlder(environmentDirectory, than: cutoff, result: &result)
                continue
            }

            guard retainingEnvironmentIDs.contains(environmentID) else {
                removeIfOlder(environmentDirectory, than: cutoff, result: &result)
                continue
            }

            guard let snapshotDirectories = try? fileManager.contentsOfDirectory(
                at: environmentDirectory,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: []
            ) else { continue }

            var environmentSnapshots: [SnapshotPruneEntry] = []
            for snapshotDirectory in snapshotDirectories {
                guard (try? snapshotDirectory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { continue }
                if snapshotDirectory.lastPathComponent.hasSuffix(".staging") {
                    removeIfOlder(snapshotDirectory, than: stagingCutoff, result: &result)
                    continue
                }
                if snapshotDirectory.lastPathComponent.hasPrefix(".") { continue }
                guard (try? snapshotDirectory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                let metadataURL = snapshotDirectory.appending(path: "snapshot.json")
                guard let data = try? Data(contentsOf: metadataURL),
                      let snapshot = try? JSONDecoder().decode(EnvironmentSnapshot.self, from: data),
                      snapshot.environmentID == environmentID,
                      snapshot.snapshotURL.standardizedFileURL == snapshotDirectory.standardizedFileURL,
                      fileManager.fileExists(atPath: snapshotDirectory.path) else {
                    removeIfOlder(snapshotDirectory, than: cutoff, result: &result)
                    continue
                }
                environmentSnapshots.append(SnapshotPruneEntry(
                    directory: snapshotDirectory,
                    environmentID: environmentID,
                    createdAt: snapshot.createdAt,
                    sizeBytes: snapshot.sizeBytes ?? allocatedSize(of: snapshotDirectory) ?? 0
                ))
            }

            let newestFirst = environmentSnapshots.sorted { $0.createdAt > $1.createdAt }
            var retainedForEnvironment = Array(newestFirst.prefix(maximumPerEnvironment))
            for obsolete in newestFirst.dropFirst(maximumPerEnvironment) {
                if !remove(obsolete.directory, count: 1, sizeBytes: obsolete.sizeBytes, result: &result) {
                    retainedForEnvironment.append(obsolete)
                }
            }
            retainedByEnvironment[environmentID] = retainedForEnvironment
        }

        var retainedBytes = retainedByEnvironment.values
            .flatMap { $0 }
            .reduce(Int64(0)) { $0 + $1.sizeBytes }
        let olderOptionalSnapshots = retainedByEnvironment.values
            .flatMap { snapshots in
                let newest = snapshots.max { $0.createdAt < $1.createdAt }
                return snapshots.filter { $0.directory != newest?.directory }
            }
            .sorted { $0.createdAt < $1.createdAt }

        for snapshot in olderOptionalSnapshots where retainedBytes > maximumTotalBytes {
            guard let current = retainedByEnvironment[snapshot.environmentID], current.count > 1 else { continue }
            if remove(snapshot.directory, count: 1, sizeBytes: snapshot.sizeBytes, result: &result) {
                retainedByEnvironment[snapshot.environmentID] = current.filter { $0.directory != snapshot.directory }
                retainedBytes -= snapshot.sizeBytes
            }
        }

        for environmentDirectory in environmentDirectories {
            guard (try? environmentDirectory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  let children = try? fileManager.contentsOfDirectory(atPath: environmentDirectory.path),
                  children.isEmpty else { continue }
            try? fileManager.removeItem(at: environmentDirectory)
        }
        return result
    }

    func restore(
        _ snapshot: EnvironmentSnapshot,
        to environment: ManagedBorealEnvironment,
        activeSession: Bool,
        preserveCurrent: Bool = true,
        traceID: OperationTraceID = OperationTraceID()
    ) async throws -> ManagedBorealEnvironment {
        try await PrefixUsageCoordinator.shared.withLock(for: environment.prefixURL) {
            try await self.restoreUnderPrefixLock(
                snapshot,
                to: environment,
                activeSession: activeSession,
                preserveCurrent: preserveCurrent,
                traceID: traceID
            )
        }
    }

    private func restoreUnderPrefixLock(
        _ snapshot: EnvironmentSnapshot,
        to environment: ManagedBorealEnvironment,
        activeSession: Bool,
        preserveCurrent: Bool,
        traceID: OperationTraceID
    ) async throws -> ManagedBorealEnvironment {
        guard !activeSession else { throw SnapshotError.activeSession }
        guard snapshot.environmentID == environment.id,
              snapshot.snapshotURL.standardizedFileURL.path.hasPrefix(snapshotsRootURL.path + "/"),
              fileManager.fileExists(atPath: snapshot.snapshotURL.path),
              validateSnapshot(snapshot.snapshotURL, environmentID: environment.id) else { throw SnapshotError.invalidSnapshot }

        if preserveCurrent {
            _ = try await createSnapshotUnderPrefixLock(for: environment, reason: .beforeRestore, traceID: traceID)
        }
        let parent = environment.rootURL.deletingLastPathComponent()
        let staging = parent.appending(path: ".\(environment.id.uuidString).restore-staging", directoryHint: .isDirectory)
        let displaced = parent.appending(path: ".\(environment.id.uuidString).restore-previous", directoryHint: .isDirectory)
        try? fileManager.removeItem(at: staging)
        try? fileManager.removeItem(at: displaced)
        do {
            try fileManager.copyItem(at: snapshot.snapshotURL, to: staging)
            guard validateSnapshot(staging, environmentID: environment.id) else { throw SnapshotError.validationFailed }
            if fileManager.fileExists(atPath: environment.rootURL.path) { try fileManager.moveItem(at: environment.rootURL, to: displaced) }
            try fileManager.moveItem(at: staging, to: environment.rootURL)
            var restored = environment
            restored.configuration = snapshot.sourceConfiguration
            restored.state = .ready
            try writeEnvironment(restored)
            try? fileManager.removeItem(at: displaced)
            return restored
        } catch {
            try? fileManager.removeItem(at: staging)
            if fileManager.fileExists(atPath: displaced.path) {
                try? fileManager.removeItem(at: environment.rootURL)
                try? fileManager.moveItem(at: displaced, to: environment.rootURL)
            }
            throw error is SnapshotError ? error : SnapshotError.restoreFailed
        }
    }

    func delete(_ snapshot: EnvironmentSnapshot) throws {
        guard snapshot.snapshotURL.standardizedFileURL.path.hasPrefix(snapshotsRootURL.path + "/") else { throw SnapshotError.invalidSnapshot }
        try fileManager.removeItem(at: snapshot.snapshotURL)
    }

    private func writeMetadata(_ snapshot: EnvironmentSnapshot) throws {
        let metadataURL = snapshot.snapshotURL.appending(path: "snapshot.json")
        try fileManager.createDirectory(at: snapshot.snapshotURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(snapshot).write(to: metadataURL, options: .atomic)
    }

    private func writeEnvironment(_ environment: ManagedBorealEnvironment) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(environment).write(to: environment.rootURL.appending(path: "environment.json"), options: .atomic)
    }

    private func validateSnapshot(_ url: URL, environmentID: UUID) -> Bool {
        guard fileManager.fileExists(atPath: url.appending(path: "environment.json").path),
              let data = try? Data(contentsOf: url.appending(path: "environment.json")),
              let value = try? JSONDecoder().decode(ManagedBorealEnvironment.self, from: data),
              value.id == environmentID else { return false }
        return true
    }

    private func allocatedSize(of url: URL) -> Int64? {
        guard let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileAllocatedSizeKey, .fileSizeKey], options: [.skipsHiddenFiles]) else { return nil }
        var total: Int64 = 0
        for case let child as URL in enumerator {
            guard let values = try? child.resourceValues(forKeys: [.isRegularFileKey, .fileAllocatedSizeKey, .fileSizeKey]), values.isRegularFile == true else { continue }
            total += Int64(values.fileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total > 0 ? total : nil
    }

    private struct SnapshotPruneEntry {
        let directory: URL
        let environmentID: UUID
        let createdAt: Date
        let sizeBytes: Int64
    }

    private func removeIfOlder(_ url: URL, than cutoff: Date, result: inout EnvironmentSnapshotPruneResult) {
        guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return }
        let modifiedAt = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        guard let modifiedAt, modifiedAt < cutoff else { return }
        var snapshotCount = 1
        if url.deletingLastPathComponent().standardizedFileURL == snapshotsRootURL.standardizedFileURL,
           let children = try? fileManager.contentsOfDirectory(
             at: url,
             includingPropertiesForKeys: [.isDirectoryKey],
             options: [.skipsHiddenFiles]
           ) {
            snapshotCount = max(children.filter {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }.count, 1)
        }
        remove(url, count: snapshotCount, sizeBytes: allocatedSize(of: url) ?? 0, result: &result)
    }

    @discardableResult
    private func remove(
        _ url: URL,
        count: Int,
        sizeBytes: Int64,
        result: inout EnvironmentSnapshotPruneResult
    ) -> Bool {
        do {
            try fileManager.removeItem(at: url)
            result.removedCount += count
            result.freedBytes += sizeBytes
            return true
        } catch {
            // A locked or otherwise unavailable recovery point stays in place
            // and will be considered during the next maintenance pass.
            return false
        }
    }
}

// MARK: - Saves

nonisolated enum SaveLocationSource: String, Codable, Hashable, Sendable {
    case compatibilityProfile
    case steamMetadata
    case knownPath
    case heuristic
    case manual
}

nonisolated struct GameSaveLocation: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    let relativePath: String
    let source: SaveLocationSource
    let confidence: CompatibilityConfidence

    init(id: UUID = UUID(), relativePath: String, source: SaveLocationSource, confidence: CompatibilityConfidence) {
        self.id = id
        self.relativePath = relativePath
        self.source = source
        self.confidence = confidence
    }
}

nonisolated enum SaveBackupTrigger: String, Codable, Hashable, Sendable {
    case manual
    case beforeEnvironmentRebuild
    case beforeUninstall
    case beforeSnapshotRestore
    case beforeCloudSaveSync
    case afterGameExit
}

nonisolated struct SaveBackupRetentionPolicy: Codable, Hashable, Sendable {
    var keepLast: Int = 10
    var keepDailyDays: Int = 7
    var keepWeeklyWeeks: Int = 4

    static let `default` = SaveBackupRetentionPolicy()
}

nonisolated struct GameSaveBackup: Codable, Identifiable, Hashable, Sendable {
    let schemaVersion: Int
    let id: UUID
    let applicationID: UUID
    let createdAt: Date
    let sourcePaths: [String]
    let archiveURL: URL
    let sizeBytes: Int64
    let trigger: SaveBackupTrigger
    let traceID: OperationTraceID
    /// Identifies a store game across installations. Reinstalling a game
    /// creates a new application, which must still find its old backups.
    let gameKey: String?
    /// The installation folder at the time of the backup.
    let installationPath: String?

    init(
        schemaVersion: Int = BorealStorageSchema.current,
        id: UUID,
        applicationID: UUID,
        createdAt: Date,
        sourcePaths: [String],
        archiveURL: URL,
        sizeBytes: Int64,
        trigger: SaveBackupTrigger,
        traceID: OperationTraceID,
        gameKey: String? = nil,
        installationPath: String? = nil
    ) {
        self.gameKey = gameKey
        self.installationPath = installationPath
        self.schemaVersion = schemaVersion
        self.id = id
        self.applicationID = applicationID
        self.createdAt = createdAt
        self.sourcePaths = sourcePaths
        self.archiveURL = archiveURL
        self.sizeBytes = sizeBytes
        self.trigger = trigger
        self.traceID = traceID
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, applicationID, createdAt, sourcePaths, archiveURL, sizeBytes, trigger, traceID
        case gameKey, installationPath
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        guard schemaVersion <= BorealStorageSchema.current else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: values, debugDescription: "Unsupported save backup schema version")
        }
        id = try values.decode(UUID.self, forKey: .id)
        applicationID = try values.decode(UUID.self, forKey: .applicationID)
        createdAt = try values.decodeIfPresent(Date.self, forKey: .createdAt) ?? .distantPast
        sourcePaths = try values.decodeIfPresent([String].self, forKey: .sourcePaths) ?? []
        archiveURL = try values.decode(URL.self, forKey: .archiveURL)
        sizeBytes = try values.decodeIfPresent(Int64.self, forKey: .sizeBytes) ?? 0
        trigger = try values.decodeIfPresent(SaveBackupTrigger.self, forKey: .trigger) ?? .manual
        traceID = try values.decodeIfPresent(OperationTraceID.self, forKey: .traceID) ?? OperationTraceID()
        gameKey = try values.decodeIfPresent(String.self, forKey: .gameKey)
        installationPath = try values.decodeIfPresent(String.self, forKey: .installationPath)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(gameKey, forKey: .gameKey)
        try values.encodeIfPresent(installationPath, forKey: .installationPath)
        try values.encode(schemaVersion, forKey: .schemaVersion)
        try values.encode(id, forKey: .id)
        try values.encode(applicationID, forKey: .applicationID)
        try values.encode(createdAt, forKey: .createdAt)
        try values.encode(sourcePaths, forKey: .sourcePaths)
        try values.encode(archiveURL, forKey: .archiveURL)
        try values.encode(sizeBytes, forKey: .sizeBytes)
        try values.encode(trigger, forKey: .trigger)
        try values.encode(traceID, forKey: .traceID)
    }
}

nonisolated enum SaveManagerError: LocalizedError, Sendable {
    case noSaveData
    case invalidBackup
    case restoreFailed
    case backupRequired(String)
    case gameIsRunning

    var errorDescription: String? {
        switch self {
        case .backupRequired(let detail): String(localized: "Boreal couldn’t back up the save data, so nothing was removed. \(detail)", table: "Errors")
        case .gameIsRunning: String(localized: "Quit the game before restoring its save data.", table: "Errors")
        case .noSaveData: String(localized: "No existing save data was found at the selected locations.", table: "Errors")
        case .invalidBackup: String(localized: "The save backup is incomplete or outside Boreal's backup directory.", table: "Errors")
        case .restoreFailed: String(localized: "The save backup could not be restored safely.", table: "Errors")
        }
    }
}

actor GameSaveManager {
    private let supportURL: URL
    private let fileManager: FileManager

    init(applicationSupportURL: URL, fileManager: FileManager = .default) {
        supportURL = applicationSupportURL.standardizedFileURL
        self.fileManager = fileManager
    }

    func detect(
        applicationID: UUID,
        installationURL: URL,
        prefixURL: URL? = nil,
        knownRelativePaths: [String] = [],
        manualRelativePaths: [String] = []
    ) -> [GameSaveLocation] {
        var candidates: [GameSaveLocation] = []
        candidates += knownRelativePaths.compactMap { path in
            let value = normalized(path)
            return isSafeRelativePath(value) ? GameSaveLocation(relativePath: value, source: .compatibilityProfile, confidence: .high) : nil
        }
        candidates += manualRelativePaths.compactMap { path in
            let value = normalized(path)
            return isSafeRelativePath(value) ? GameSaveLocation(relativePath: value, source: .manual, confidence: .verified) : nil
        }
        if let prefixURL {
            let users = prefixURL.appending(path: "drive_c/users", directoryHint: .isDirectory)
            if let userDirectories = try? fileManager.contentsOfDirectory(at: users, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                for user in userDirectories where isDirectory(user) {
                    for path in ["Documents", "Documents/My Games", "Saved Games", "AppData/Local", "AppData/LocalLow", "AppData/Roaming"] {
                        let candidate = user.appending(path: path, directoryHint: .isDirectory)
                        if isDirectory(candidate) {
                            candidates.append(GameSaveLocation(relativePath: relativePath(candidate, from: prefixURL), source: .knownPath, confidence: .medium))
                        }
                    }
                }
            }
        }
        for path in ["userdata", "steamapps/compatdata"] {
            let candidate = installationURL.appending(path: path, directoryHint: .isDirectory)
            if isDirectory(candidate) {
                candidates.append(GameSaveLocation(relativePath: relativePath(candidate, from: installationURL), source: .steamMetadata, confidence: .medium))
            }
        }
        return deduplicate(candidates)
    }

    func backup(
        applicationID: UUID,
        locations: [URL],
        trigger: SaveBackupTrigger,
        traceID: OperationTraceID = OperationTraceID(),
        gameKey: String? = nil,
        installationURL: URL? = nil
    ) throws -> GameSaveBackup {
        let existing = locations.filter { fileManager.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { throw SaveManagerError.noSaveData }
        let id = UUID()
        let parent = supportURL.appending(path: "SaveBackups/\(applicationID.uuidString)", directoryHint: .isDirectory)
        let archiveURL = parent.appending(path: id.uuidString, directoryHint: .isDirectory)
        let staging = parent.appending(path: ".\(id.uuidString).staging", directoryHint: .isDirectory)
        let sourcesURL = staging.appending(path: "Sources", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        try? fileManager.removeItem(at: staging)
        do {
            try fileManager.createDirectory(at: sourcesURL, withIntermediateDirectories: true)
            for (index, source) in existing.enumerated() {
                try fileManager.copyItem(at: source, to: sourcesURL.appending(path: "\(index)-\(source.lastPathComponent)"))
            }
            let paths = existing.map(\.path)
            let size = allocatedSize(of: staging)
            let backup = GameSaveBackup(id: id, applicationID: applicationID, createdAt: .now, sourcePaths: paths, archiveURL: archiveURL, sizeBytes: size, trigger: trigger, traceID: traceID, gameKey: gameKey, installationPath: installationURL?.standardizedFileURL.path)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(backup).write(to: staging.appending(path: "backup.json"), options: .atomic)
            try fileManager.moveItem(at: staging, to: archiveURL)
            return backup
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
    }

    /// Restores to the current prefix and installation, which can differ from
    /// the ones the backup was made of after a rebuild or a reinstallation.
    func restore(_ backup: GameSaveBackup, prefixURL: URL?, installationURL: URL?) throws {
        let destinations = try backup.sourcePaths.map { path in
            guard let destination = currentDestination(
                for: path, backup: backup, prefixURL: prefixURL, installationURL: installationURL
            ) else { throw SaveManagerError.invalidBackup }
            return destination
        }
        try restore(backup, to: destinations)
    }

    func restore(_ backup: GameSaveBackup) throws {
        try restore(backup, to: backup.sourcePaths.map { URL(fileURLWithPath: $0) })
    }

    private func currentDestination(
        for path: String, backup: GameSaveBackup, prefixURL: URL?, installationURL: URL?
    ) -> URL? {
        let recorded = URL(fileURLWithPath: path).standardizedFileURL
        guard path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
        for root in [prefixURL, installationURL].compactMap({ $0 }) where isWithin(recorded, root: root) { return recorded }
        if let prefixURL, let drive = path.range(of: "/drive_c/") {
            var components = path[drive.upperBound...].split(separator: "/").map(String.init)
            if components.count > 1, components[0].lowercased() == "users" {
                components[1] = PrefixSaveMigrator.userName(for: components[1], in: prefixURL, fileManager: fileManager)
            }
            guard !components.isEmpty else { return nil }
            return prefixURL.appending(path: "drive_c").appending(path: components.joined(separator: "/")).standardizedFileURL
        }
        if let installationURL, let oldRoot = backup.installationPath.map({ URL(fileURLWithPath: $0) }), isWithin(recorded, root: oldRoot) {
            let relative = relativePath(recorded, from: oldRoot)
            return relative.isEmpty ? nil : installationURL.appending(path: relative).standardizedFileURL
        }
        return nil
    }

    private func restore(_ backup: GameSaveBackup, to destinations: [URL]) throws {
        let root = supportURL.appending(path: "SaveBackups").standardizedFileURL
        guard backup.archiveURL.standardizedFileURL.path.hasPrefix(root.path + "/"),
              fileManager.fileExists(atPath: backup.archiveURL.appending(path: "Sources").path) else { throw SaveManagerError.invalidBackup }
        guard backup.sourcePaths.count > 0 else { throw SaveManagerError.invalidBackup }
        let sources = try fileManager.contentsOfDirectory(at: backup.archiveURL.appending(path: "Sources"), includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]).sorted { sourceIndex($0) < sourceIndex($1) }
        guard sources.count == backup.sourcePaths.count else { throw SaveManagerError.invalidBackup }
        var staged: [URL] = []
        var displaced: [(destination: URL, previous: URL)] = []
        do {
            for (source, destination) in zip(sources, destinations) {
                try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                let suffix = UUID().uuidString
                let staging = destination.deletingLastPathComponent().appending(path: ".\(destination.lastPathComponent).boreal-restore-\(suffix)")
                let previous = destination.deletingLastPathComponent().appending(path: ".\(destination.lastPathComponent).boreal-previous-\(suffix)")
                try fileManager.copyItem(at: source, to: staging)
                staged.append(staging)
                displaced.append((destination, previous))
                // Not fileExists: a dangling folder link has to be moved aside too.
                if try FileEntryKind.inspect(destination) != .missing { try fileManager.moveItem(at: destination, to: previous) }
                try fileManager.moveItem(at: staging, to: destination)
            }
            for previous in displaced { try? fileManager.removeItem(at: previous.previous) }
            staged.removeAll()
        } catch {
            for staging in staged { try? fileManager.removeItem(at: staging) }
            for pair in displaced.reversed() {
                if (try? FileEntryKind.inspect(pair.previous)) != .missing {
                    try? fileManager.removeItem(at: pair.destination)
                    try? fileManager.moveItem(at: pair.previous, to: pair.destination)
                }
            }
            throw error is SaveManagerError ? error : SaveManagerError.restoreFailed
        }
    }

    func backups(for applicationID: UUID, gameKey: String? = nil) -> [GameSaveBackup] {
        let root = supportURL.appending(path: "SaveBackups", directoryHint: .isDirectory)
        var result = backups(in: root.appending(path: applicationID.uuidString, directoryHint: .isDirectory))
        if let gameKey, let owners = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for owner in owners where owner.lastPathComponent != applicationID.uuidString {
                result += backups(in: owner).filter { $0.gameKey == gameKey }
            }
        }
        return result.sorted { $0.createdAt > $1.createdAt }
    }

    private func backups(in root: URL) -> [GameSaveBackup] {
        guard let folders = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appending(path: "backup.json")) else { return nil }
            return try? JSONDecoder().decode(GameSaveBackup.self, from: data)
        }
    }

    func prune(
        applicationID: UUID,
        policy: SaveBackupRetentionPolicy = .default,
        now: Date = .now,
        calendar: Calendar = .autoupdatingCurrent
    ) throws -> [UUID] {
        // Only backups Boreal makes on its own around every session are thinned
        // out. Frequent cloud syncs must not push out a manual backup or the
        // last copy made before a rebuild or an uninstallation.
        let all = backups(for: applicationID).filter { $0.trigger == .beforeCloudSaveSync || $0.trigger == .afterGameExit }
        var keep = Set(all.prefix(max(0, policy.keepLast)).map(\.id))
        let dailyCutoff = calendar.date(byAdding: .day, value: -policy.keepDailyDays, to: now) ?? now
        let weeklyCutoff = calendar.date(byAdding: .weekOfYear, value: -policy.keepWeeklyWeeks, to: now) ?? now
        // `all` is sorted newest first, so the first one of a period is its latest.
        var days: Set<DateComponents> = []
        for backup in all where backup.createdAt >= dailyCutoff {
            if days.insert(calendar.dateComponents([.year, .month, .day], from: backup.createdAt)).inserted { keep.insert(backup.id) }
        }
        var weeks: Set<DateComponents> = []
        for backup in all where backup.createdAt >= weeklyCutoff {
            if weeks.insert(calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: backup.createdAt)).inserted { keep.insert(backup.id) }
        }
        var removed: [UUID] = []
        for backup in all where !keep.contains(backup.id) {
            try fileManager.removeItem(at: backup.archiveURL)
            removed.append(backup.id)
        }
        return removed
    }

    private func normalized(_ path: String) -> String { path.replacingOccurrences(of: "\\", with: "/").trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
    private func isSafeRelativePath(_ path: String) -> Bool {
        !path.isEmpty && !path.split(separator: "/").contains("..")
    }
    private func isDirectory(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    private func relativePath(_ url: URL, from root: URL) -> String { String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
    private func isWithin(_ url: URL, root: URL) -> Bool {
        let rootPath = root.standardizedFileURL.path
        let candidatePath = url.standardizedFileURL.path
        return candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/")
    }
    private func sourceIndex(_ url: URL) -> Int {
        Int(url.lastPathComponent.split(separator: "-", maxSplits: 1).first ?? "") ?? Int.max
    }

    private func deduplicate(_ values: [GameSaveLocation]) -> [GameSaveLocation] {
        var seen = Set<String>()
        return values.filter { seen.insert($0.relativePath.lowercased()).inserted }
    }
    private func allocatedSize(of url: URL) -> Int64 {
        guard let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileAllocatedSizeKey, .fileSizeKey], options: [.skipsHiddenFiles]) else { return 0 }
        return enumerator.reduce(into: Int64(0)) { result, element in
            guard let file = element as? URL, let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileAllocatedSizeKey, .fileSizeKey]), values.isRegularFile == true else { return }
            result += Int64(values.fileAllocatedSize ?? values.fileSize ?? 0)
        }
    }
}

// MARK: - Per-game advanced configuration

nonisolated enum ControllerInputMode: String, Codable, CaseIterable, Hashable, Sendable {
    case automatic
    case xinput
    case directInput
    case mouseKeyboardEmulation
}

nonisolated struct GameControllerProfile: Codable, Hashable, Sendable {
    var preferredControllerID: String?
    var inputMode: ControllerInputMode
    var deadZone: Double
    var desktopNavigationEnabled: Bool
    var mouseEmulationEnabled: Bool

    init(
        preferredControllerID: String? = nil,
        inputMode: ControllerInputMode = .automatic,
        deadZone: Double = 0.15,
        desktopNavigationEnabled: Bool = true,
        mouseEmulationEnabled: Bool = false
    ) {
        self.preferredControllerID = preferredControllerID
        self.inputMode = inputMode
        self.deadZone = deadZone
        self.desktopNavigationEnabled = desktopNavigationEnabled
        self.mouseEmulationEnabled = mouseEmulationEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case preferredControllerID, inputMode, deadZone, desktopNavigationEnabled, mouseEmulationEnabled
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        preferredControllerID = try values.decodeIfPresent(String.self, forKey: .preferredControllerID)
        inputMode = try values.decodeIfPresent(ControllerInputMode.self, forKey: .inputMode) ?? .automatic
        deadZone = min(max(try values.decodeIfPresent(Double.self, forKey: .deadZone) ?? 0.15, 0), 1)
        desktopNavigationEnabled = try values.decodeIfPresent(Bool.self, forKey: .desktopNavigationEnabled) ?? true
        mouseEmulationEnabled = try values.decodeIfPresent(Bool.self, forKey: .mouseEmulationEnabled) ?? false
    }

    static let `default` = GameControllerProfile(preferredControllerID: nil, inputMode: .automatic, deadZone: 0.15, desktopNavigationEnabled: true, mouseEmulationEnabled: false)
}

nonisolated struct CustomEnvironmentVariable: Codable, Hashable, Sendable, Identifiable {
    var key: String
    var value: String
    var enabled: Bool
    var id: String { key }
}

nonisolated struct EnvironmentSanitizationResult: Sendable, Hashable {
    let values: [String: String]
    let rejectedKeys: [String]
    let warnings: [String]
}

nonisolated enum EnvironmentVariableSanitizer {
    static let borealOwnedKeys: Set<String> = ["WINEPREFIX", "PATH", "WINEARCH", "WINE", "WINE64"]
    static let collisionWarningKeys: Set<String> = ["WINEDLLOVERRIDES", "WINEDLLPATH", "WINEESYNC", "WINEMSYNC"]

    static func merge(
        base: [String: String],
        custom: [CustomEnvironmentVariable],
        borealOwned: [String: String],
        developerMode: Bool = false
    ) -> EnvironmentSanitizationResult {
        var values = base
        var rejected: [String] = []
        var warnings: [String] = []
        for key in Array(values.keys) where borealOwnedKeys.contains(key.uppercased()) {
            values.removeValue(forKey: key)
        }
        for variable in custom where variable.enabled {
            let key = variable.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, key.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil else {
                rejected.append(variable.key)
                continue
            }
            if borealOwnedKeys.contains(key.uppercased()) {
                rejected.append(key)
                warnings.append("\(key) is managed by Boreal and was not overridden.")
                continue
            }
            if collisionWarningKeys.contains(key.uppercased()) && !developerMode {
                warnings.append("\(key) may conflict with Boreal's active environment configuration.")
            }
            values[key] = variable.value
        }
        for (key, value) in borealOwned { values[key] = value }
        return EnvironmentSanitizationResult(values: values, rejectedKeys: rejected.sorted(), warnings: warnings.sorted())
    }
}

nonisolated struct DLLOverrideMergeResult: Sendable, Hashable {
    let overrides: [DLLOverride]
    let warnings: [String]
}

nonisolated enum DLLOverrideMerger {
    static func merge(managed: [DLLOverride], manual: [DLLOverride]) -> DLLOverrideMergeResult {
        var byLibrary: [String: DLLOverride] = [:]
        var warnings: [String] = []
        for override in managed {
            guard isSafeLibraryName(override.library) else {
                warnings.append("Boreal ignored an invalid managed DLL override for \(override.library).")
                continue
            }
            byLibrary[override.library.lowercased()] = override
        }
        for override in manual {
            guard isSafeLibraryName(override.library) else {
                warnings.append("Boreal ignored an invalid manual DLL override for \(override.library).")
                continue
            }
            let key = override.library.lowercased()
            if let existing = byLibrary[key], existing.mode != override.mode {
                warnings.append("\(override.library) is managed by the active graphics stack; the manual override may conflict.")
            }
            if byLibrary[key] == nil {
                byLibrary[key] = override
            }
        }
        return DLLOverrideMergeResult(overrides: byLibrary.values.sorted { $0.library.localizedStandardCompare($1.library) == .orderedAscending }, warnings: warnings.sorted())
    }

    private static func isSafeLibraryName(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil
    }
}

nonisolated struct GameAdvancedConfiguration: Codable, Hashable, Sendable {
    var schemaVersion: Int = BorealStorageSchema.current
    let applicationID: UUID
    var dllOverrides: [DLLOverride]
    var environmentVariables: [CustomEnvironmentVariable]
    var manualSavePaths: [String]
    /// Optional GOG cloud path in Windows form, resolved inside the game's
    /// managed prefix. It remains separate from generic manual backup paths.
    var cloudSaveWindowsPath: String?
    /// Last path selected by Boreal's detector. It is retained separately from
    /// the manual override so a reset can return to a previously trusted path
    /// without rescanning a different similarly named directory.
    var detectedCloudSaveWindowsPath: String?
    /// Cloud sync is opt-out after a user has configured a save path.
    var automaticCloudSaveSync: Bool
    var controllerProfile: GameControllerProfile
    var updatedAt: Date

    init(
        applicationID: UUID,
        dllOverrides: [DLLOverride] = [],
        environmentVariables: [CustomEnvironmentVariable] = [],
        manualSavePaths: [String] = [],
        cloudSaveWindowsPath: String? = nil,
        detectedCloudSaveWindowsPath: String? = nil,
        automaticCloudSaveSync: Bool = true,
        controllerProfile: GameControllerProfile = .default,
        updatedAt: Date = .now
    ) {
        self.applicationID = applicationID
        self.dllOverrides = dllOverrides
        self.environmentVariables = environmentVariables
        self.manualSavePaths = manualSavePaths
        self.cloudSaveWindowsPath = cloudSaveWindowsPath
        self.detectedCloudSaveWindowsPath = detectedCloudSaveWindowsPath
        self.automaticCloudSaveSync = automaticCloudSaveSync
        self.controllerProfile = controllerProfile
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, applicationID, dllOverrides, environmentVariables, manualSavePaths
        case cloudSaveWindowsPath, detectedCloudSaveWindowsPath, automaticCloudSaveSync, controllerProfile, updatedAt
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        guard schemaVersion <= BorealStorageSchema.current else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: values, debugDescription: "Unsupported game configuration schema version")
        }
        applicationID = try values.decode(UUID.self, forKey: .applicationID)
        dllOverrides = try values.decodeIfPresent([DLLOverride].self, forKey: .dllOverrides) ?? []
        environmentVariables = try values.decodeIfPresent([CustomEnvironmentVariable].self, forKey: .environmentVariables) ?? []
        manualSavePaths = try values.decodeIfPresent([String].self, forKey: .manualSavePaths) ?? []
        cloudSaveWindowsPath = try values.decodeIfPresent(String.self, forKey: .cloudSaveWindowsPath)
        detectedCloudSaveWindowsPath = try values.decodeIfPresent(String.self, forKey: .detectedCloudSaveWindowsPath)
        automaticCloudSaveSync = try values.decodeIfPresent(Bool.self, forKey: .automaticCloudSaveSync) ?? true
        controllerProfile = try values.decodeIfPresent(GameControllerProfile.self, forKey: .controllerProfile) ?? .default
        updatedAt = try values.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
    }
}

actor GameAdvancedConfigurationStore {
    private let url: URL
    private let fileManager: FileManager
    private var values: [UUID: GameAdvancedConfiguration] = [:]
    private var loaded = false
    private var isPreserved = true

    init(applicationSupportURL: URL, fileManager: FileManager = .default) {
        url = applicationSupportURL.appending(path: "Library/game-configurations.json")
        self.fileManager = fileManager
    }

    func configuration(for applicationID: UUID) -> GameAdvancedConfiguration {
        loadIfNeeded()
        return values[applicationID] ?? GameAdvancedConfiguration(applicationID: applicationID)
    }

    func save(_ configuration: GameAdvancedConfiguration) throws {
        loadIfNeeded()
        values[configuration.applicationID] = configuration
        try write()
    }

    func remove(applicationID: UUID) throws {
        loadIfNeeded()
        values[applicationID] = nil
        try write()
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard fileManager.fileExists(atPath: url.path) else { return }
        let decoded = (try? Data(contentsOf: url)).flatMap {
            try? JSONDecoder().decode(LossyArray<GameAdvancedConfiguration>.self, from: $0)
        }
        if decoded == nil || decoded!.droppedCount > 0 {
            isPreserved = DocumentQuarantine.preserve(url, fileManager: fileManager) != nil
        }
        values = Dictionary((decoded?.elements ?? []).map { ($0.applicationID, $0) }, uniquingKeysWith: { _, latest in latest })
    }

    private func write() throws {
        // The file holds settings this build can't read and there is no copy.
        guard isPreserved else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path]) }
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(values.values.sorted { $0.applicationID.uuidString < $1.applicationID.uuidString })
            .write(to: url, options: .atomic)
    }
}

// MARK: - Shader cache and storage service boundaries

nonisolated enum ShaderCacheOwner: String, Codable, Hashable, Sendable {
    case d3dMetal
    case dxmt
    case dxvk
    case vkd3d
    case wineD3D
    case runtime
    case unknown
}

nonisolated struct ShaderCacheLocation: Codable, Hashable, Sendable, Identifiable {
    let url: URL
    let owner: ShaderCacheOwner
    let safeToDelete: Bool
    var id: URL { url }
}

nonisolated protocol ShaderCacheManaging: Sendable {
    func locations(gameURL: URL?, prefixURL: URL?, backend: GraphicsBackend?) -> [ShaderCacheLocation]
    func clear(_ locations: [ShaderCacheLocation]) throws
}

nonisolated struct FileSystemShaderCacheManager: ShaderCacheManaging {
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) { self.fileManager = fileManager }

    func locations(gameURL: URL?, prefixURL: URL?, backend: GraphicsBackend?) -> [ShaderCacheLocation] {
        let roots = [gameURL, prefixURL].compactMap { $0 }
        var result: [ShaderCacheLocation] = []
        for root in roots {
            guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in enumerator {
                let name = url.lastPathComponent.lowercased()
                guard ["shadercache", "shader_cache", "d3dscache", "dxvk-cache"].contains(name) else { continue }
                result.append(ShaderCacheLocation(url: url, owner: owner(for: backend), safeToDelete: true))
            }
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0.url.standardizedFileURL.path).inserted }
    }

    func clear(_ locations: [ShaderCacheLocation]) throws {
        for location in locations where location.safeToDelete && fileManager.fileExists(atPath: location.url.path) {
            try fileManager.removeItem(at: location.url)
        }
    }

    private func owner(for backend: GraphicsBackend?) -> ShaderCacheOwner {
        switch backend {
        case .d3dMetal: .d3dMetal
        case .dxmt: .dxmt
        case .dxvk: .dxvk
        case .vkd3d: .vkd3d
        case .wineD3D: .wineD3D
        default: .unknown
        }
    }
}

actor StorageAnalyzer {
    private let fileManager: FileManager
    init(fileManager: FileManager = .default) { self.fileManager = fileManager }

    func scan(
        layout: BorealStorageLayout,
        applications: [WindowsApplication],
        storeGames: [StoreLibraryGame],
        environments: [WindowsEnvironment],
        installations: [GameInstallation]
    ) -> BorealStorageReport {
        // The existing scanner is the canonical storage ownership boundary.
        // Keep the potentially expensive traversal off MainActor behind this
        // actor while preserving its actual category rules.
        BorealStorageScanner.scan(layout: layout, applications: applications, storeGames: storeGames, environments: environments, installations: installations)
    }
}

// MARK: - Reports, benchmark and modification receipts

nonisolated struct LocalCompatibilityReport: Codable, Identifiable, Hashable, Sendable {
    let schemaVersion: Int
    let id: UUID
    let applicationID: UUID
    let gameVersion: String?
    let runtimeID: String
    let runtimeFingerprint: String
    /// The full launch configuration fingerprint is kept separately from the
    /// runtime identity so reports can be compared after a graphics or
    /// per-game override change.
    let configurationFingerprint: String?
    let graphicsStack: GraphicsStack
    let windowsVersion: WineWindowsVersion
    let result: CompatibilityRating
    let notes: String?
    let createdAt: Date
    let traceID: OperationTraceID

    init(
        schemaVersion: Int = BorealStorageSchema.current,
        id: UUID,
        applicationID: UUID,
        gameVersion: String?,
        runtimeID: String,
        runtimeFingerprint: String,
        configurationFingerprint: String? = nil,
        graphicsStack: GraphicsStack,
        windowsVersion: WineWindowsVersion,
        result: CompatibilityRating,
        notes: String?,
        createdAt: Date,
        traceID: OperationTraceID = OperationTraceID()
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.applicationID = applicationID
        self.gameVersion = gameVersion
        self.runtimeID = runtimeID
        self.runtimeFingerprint = runtimeFingerprint
        self.configurationFingerprint = configurationFingerprint
        self.graphicsStack = graphicsStack
        self.windowsVersion = windowsVersion
        self.result = result
        self.notes = notes
        self.createdAt = createdAt
        self.traceID = traceID
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, applicationID, gameVersion, runtimeID, runtimeFingerprint
        case configurationFingerprint, graphicsStack, windowsVersion, result, notes, createdAt, traceID
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        guard schemaVersion <= BorealStorageSchema.current else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: values, debugDescription: "Unsupported compatibility report schema version")
        }
        id = try values.decode(UUID.self, forKey: .id)
        applicationID = try values.decode(UUID.self, forKey: .applicationID)
        gameVersion = try values.decodeIfPresent(String.self, forKey: .gameVersion)
        runtimeID = try values.decode(String.self, forKey: .runtimeID)
        runtimeFingerprint = try values.decode(String.self, forKey: .runtimeFingerprint)
        configurationFingerprint = try values.decodeIfPresent(String.self, forKey: .configurationFingerprint)
        graphicsStack = try values.decode(GraphicsStack.self, forKey: .graphicsStack)
        windowsVersion = try values.decode(WineWindowsVersion.self, forKey: .windowsVersion)
        result = try values.decode(CompatibilityRating.self, forKey: .result)
        notes = try values.decodeIfPresent(String.self, forKey: .notes)
        createdAt = try values.decodeIfPresent(Date.self, forKey: .createdAt) ?? .distantPast
        traceID = try values.decodeIfPresent(OperationTraceID.self, forKey: .traceID) ?? OperationTraceID()
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(schemaVersion, forKey: .schemaVersion)
        try values.encode(id, forKey: .id)
        try values.encode(applicationID, forKey: .applicationID)
        try values.encodeIfPresent(gameVersion, forKey: .gameVersion)
        try values.encode(runtimeID, forKey: .runtimeID)
        try values.encode(runtimeFingerprint, forKey: .runtimeFingerprint)
        try values.encodeIfPresent(configurationFingerprint, forKey: .configurationFingerprint)
        try values.encode(graphicsStack, forKey: .graphicsStack)
        try values.encode(windowsVersion, forKey: .windowsVersion)
        try values.encode(result, forKey: .result)
        try values.encodeIfPresent(notes, forKey: .notes)
        try values.encode(createdAt, forKey: .createdAt)
        try values.encode(traceID, forKey: .traceID)
    }
}

nonisolated enum CompatibilityReportError: LocalizedError, Sendable {
    case noInstalledRuntime
    case noGraphicsStack

    var errorDescription: String? {
        switch self {
        case .noInstalledRuntime: String(localized: "The compatibility report needs an installed runtime fingerprint.", table: "Errors")
        case .noGraphicsStack: String(localized: "The compatibility report needs a resolved graphics stack.", table: "Errors")
        }
    }
}

nonisolated protocol CompatibilityReportProviding: Sendable {
    func reports(for applicationID: UUID) async -> [LocalCompatibilityReport]
    func save(_ report: LocalCompatibilityReport) async throws
}

actor CompatibilityReportStore: CompatibilityReportProviding {
    private let url: URL
    private let fileManager: FileManager
    private var loaded = false
    private var values: [LocalCompatibilityReport] = []

    init(applicationSupportURL: URL, fileManager: FileManager = .default) {
        url = applicationSupportURL.appending(path: "Library/compatibility-reports.json")
        self.fileManager = fileManager
    }

    func reports(for applicationID: UUID) async -> [LocalCompatibilityReport] {
        loadIfNeeded()
        return values.filter { $0.applicationID == applicationID }.sorted { $0.createdAt > $1.createdAt }
    }

    func save(_ report: LocalCompatibilityReport) async throws {
        loadIfNeeded()
        values.append(report)
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(values).write(to: url, options: .atomic)
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: url), let decoded = try? JSONDecoder().decode([LocalCompatibilityReport].self, from: data) else { return }
        values = decoded
    }
}

nonisolated struct BenchmarkSession: Codable, Identifiable, Hashable, Sendable {
    let schemaVersion: Int
    let id: UUID
    let applicationID: UUID
    let configurationFingerprint: String
    let startedAt: Date
    let duration: TimeInterval
    let averageFPS: Double?
    let onePercentLow: Double?
    let averageFrameTime: Double?
    let crashOccurred: Bool
    let traceID: OperationTraceID

    init(
        schemaVersion: Int = BorealStorageSchema.current,
        id: UUID,
        applicationID: UUID,
        configurationFingerprint: String,
        startedAt: Date,
        duration: TimeInterval,
        averageFPS: Double?,
        onePercentLow: Double?,
        averageFrameTime: Double?,
        crashOccurred: Bool,
        traceID: OperationTraceID
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.applicationID = applicationID
        self.configurationFingerprint = configurationFingerprint
        self.startedAt = startedAt
        self.duration = duration
        self.averageFPS = averageFPS
        self.onePercentLow = onePercentLow
        self.averageFrameTime = averageFrameTime
        self.crashOccurred = crashOccurred
        self.traceID = traceID
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, applicationID, configurationFingerprint, startedAt, duration
        case averageFPS, onePercentLow, averageFrameTime, crashOccurred, traceID
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        guard schemaVersion <= BorealStorageSchema.current else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: values, debugDescription: "Unsupported benchmark schema version")
        }
        id = try values.decode(UUID.self, forKey: .id)
        applicationID = try values.decode(UUID.self, forKey: .applicationID)
        configurationFingerprint = try values.decode(String.self, forKey: .configurationFingerprint)
        startedAt = try values.decode(Date.self, forKey: .startedAt)
        duration = try values.decode(TimeInterval.self, forKey: .duration)
        averageFPS = try values.decodeIfPresent(Double.self, forKey: .averageFPS)
        onePercentLow = try values.decodeIfPresent(Double.self, forKey: .onePercentLow)
        averageFrameTime = try values.decodeIfPresent(Double.self, forKey: .averageFrameTime)
        crashOccurred = try values.decode(Bool.self, forKey: .crashOccurred)
        traceID = try values.decodeIfPresent(OperationTraceID.self, forKey: .traceID) ?? OperationTraceID()
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(schemaVersion, forKey: .schemaVersion)
        try values.encode(id, forKey: .id)
        try values.encode(applicationID, forKey: .applicationID)
        try values.encode(configurationFingerprint, forKey: .configurationFingerprint)
        try values.encode(startedAt, forKey: .startedAt)
        try values.encode(duration, forKey: .duration)
        try values.encodeIfPresent(averageFPS, forKey: .averageFPS)
        try values.encodeIfPresent(onePercentLow, forKey: .onePercentLow)
        try values.encodeIfPresent(averageFrameTime, forKey: .averageFrameTime)
        try values.encode(crashOccurred, forKey: .crashOccurred)
        try values.encode(traceID, forKey: .traceID)
    }
}

nonisolated struct ConfigurationFingerprint: Hashable, Sendable {
    static func make(
        runtimeFingerprint: String,
        graphicsStack: GraphicsStack,
        componentVersions: [String: String],
        prefixMode: WinePrefixMode,
        windowsVersion: WineWindowsVersion,
        dependencies: [RuntimeDependency],
        dllOverrides: [DLLOverride],
        environmentVariables: [CustomEnvironmentVariable],
        upscalingConfiguration: String
    ) -> String {
        let components = componentVersions.keys.sorted().map { "\($0)=\(componentVersions[$0] ?? "")" }
        let overrides = dllOverrides.sorted { $0.library < $1.library }.map { "\($0.library)=\($0.mode.rawValue)" }
        let variables = environmentVariables.filter(\.enabled).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        let value = [
            "runtime=\(runtimeFingerprint)",
            "graphics=\(graphicsStack.backend.rawValue)",
            "api=\(graphicsStack.supportedAPIs.map(\.rawValue).sorted().joined(separator: ","))",
            "components=\(components.joined(separator: ","))",
            "prefix=\(prefixMode.rawValue)",
            "windows=\(windowsVersion.rawValue)",
            "dependencies=\(dependencies.map(\.rawValue).sorted().joined(separator: ","))",
            "overrides=\(overrides.joined(separator: ","))",
            "variables=\(variables.joined(separator: ","))",
            "upscaling=\(upscalingConfiguration)"
        ].joined(separator: "|")
        return sha256Hex(Data(value.utf8))
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated struct ManagedFileChange: Codable, Hashable, Sendable {
    let relativePath: String
    let action: String
    let checksum: String?
}

nonisolated struct ManagedGameModification: Codable, Identifiable, Hashable, Sendable {
    let schemaVersion: Int
    let id: UUID
    let applicationID: UUID
    let name: String
    let version: String?
    let installedAt: Date
    let installedFiles: [ManagedFileChange]
    let backupReference: UUID?

    init(
        schemaVersion: Int = BorealStorageSchema.current,
        id: UUID,
        applicationID: UUID,
        name: String,
        version: String?,
        installedAt: Date,
        installedFiles: [ManagedFileChange],
        backupReference: UUID?
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.applicationID = applicationID
        self.name = name
        self.version = version
        self.installedAt = installedAt
        self.installedFiles = installedFiles
        self.backupReference = backupReference
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, applicationID, name, version, installedAt, installedFiles, backupReference
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        guard schemaVersion <= BorealStorageSchema.current else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: values, debugDescription: "Unsupported modification receipt schema version")
        }
        id = try values.decode(UUID.self, forKey: .id)
        applicationID = try values.decode(UUID.self, forKey: .applicationID)
        name = try values.decode(String.self, forKey: .name)
        version = try values.decodeIfPresent(String.self, forKey: .version)
        installedAt = try values.decode(Date.self, forKey: .installedAt)
        installedFiles = try values.decodeIfPresent([ManagedFileChange].self, forKey: .installedFiles) ?? []
        backupReference = try values.decodeIfPresent(UUID.self, forKey: .backupReference)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(schemaVersion, forKey: .schemaVersion)
        try values.encode(id, forKey: .id)
        try values.encode(applicationID, forKey: .applicationID)
        try values.encode(name, forKey: .name)
        try values.encodeIfPresent(version, forKey: .version)
        try values.encode(installedAt, forKey: .installedAt)
        try values.encode(installedFiles, forKey: .installedFiles)
        try values.encodeIfPresent(backupReference, forKey: .backupReference)
    }
}

// MARK: - Small collection helpers

private nonisolated extension Array where Element == URL {
    var deduplicatedURLs: [URL] {
        var seen = Set<String>()
        return filter { seen.insert($0.standardizedFileURL.path).inserted }
    }
}
