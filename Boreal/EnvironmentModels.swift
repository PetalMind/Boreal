import Foundation

nonisolated enum ManagedEnvironmentState: String, Codable, Sendable { case created, initializing, ready, invalid }

nonisolated enum EnvironmentPurpose: String, Codable, Sendable, Hashable {
    case game
    case sharedStore
    case launcher
    case temporary
    case manual
}

nonisolated enum WinePrefixMode: String, Codable, CaseIterable, Sendable, Equatable, Hashable, Identifiable {
    case wow64
    case legacyWin32
    case legacyWin64

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .wow64: "WoW64"
        case .legacyWin32: "Legacy Win32"
        case .legacyWin64: "Legacy Win64"
        }
    }

    var detail: String {
        switch self {
        case .wow64: "Modern combined prefix for 32-bit and 64-bit Windows applications."
        case .legacyWin32: "Classic 32-bit prefix using WINEARCH=win32."
        case .legacyWin64: "Classic 64-bit prefix using WINEARCH=win64."
        }
    }

    /// Resolves configurations written before prefix mode became a persisted
    /// choice. New profiles pass an explicit value; old configurations retain
    /// the safe automatic behavior based on the installed runtime.
    static func resolve(
        requestedMode: Self?,
        requestedArchitecture: String,
        runtimeSupportsWoW64: Bool
    ) -> Self {
        if let requestedMode { return requestedMode }
        if runtimeSupportsWoW64 { return .wow64 }
        return requestedArchitecture == WinePrefixArchitecture.win32.rawValue ? .legacyWin32 : .legacyWin64
    }

    var explicitWineArchitecture: String? {
        switch self {
        case .wow64: nil
        case .legacyWin32: WinePrefixArchitecture.win32.rawValue
        case .legacyWin64: WinePrefixArchitecture.win64.rawValue
        }
    }
}

nonisolated struct EnvironmentConfiguration: Codable, Sendable, Hashable {
    var name: String
    var windowsVersion: String = "win11"
    var architecture: String = "win64"
    /// Nil means this descriptor predates the user-selectable prefix mode and
    /// should resolve to WoW64 when the runtime supports it.
    var prefixMode: WinePrefixMode?
    var graphicsBackend: WineGraphicsBackend = .automatic
    var graphicsAPI: GraphicsAPI = .automatic
    var graphicsFallback: WineGraphicsFallback = .none
    var esyncEnabled: Bool = true
    var msyncEnabled: Bool = true
    var retinaModeEnabled: Bool = false
    var fullscreenFSREnabled: Bool = false
    var fullscreenFSRMode: FullscreenFSRMode = .balanced
    var fullscreenFSRStrength: Int = 2
    var fullscreenFSRCustomMode: String? = nil
    var upscalingBridge: TemporalUpscalingBridge = .none
    var temporalUpscaling: TemporalUpscalingConfiguration = .default
    var forceXInput: Bool = true
    var requiredDependencies: Set<RuntimeDependency> = []
    var requiredMediaCapabilities: Set<MediaCompatibilityCapability> = []
    /// Exact immutable component snapshots selected for this environment.
    /// Empty is retained for environments written by older Boreal versions.
    var graphicsComponentReferences: [GraphicsComponentReference] = []

    var graphicsConfiguration: GraphicsBackendConfiguration {
        GraphicsBackendConfiguration(
            backend: graphicsBackend,
            api: graphicsAPI,
            fullscreenFSREnabled: fullscreenFSREnabled,
            fullscreenFSRMode: fullscreenFSRMode,
            fullscreenFSRStrength: fullscreenFSRStrength,
            fullscreenFSRCustomMode: fullscreenFSRCustomMode
        )
    }

    init(
        name: String,
        windowsVersion: String = "win11",
        architecture: String = "win64",
        prefixMode: WinePrefixMode? = nil,
        profile: WineCompatibilityProfile? = nil
    ) {
        self.name = name
        self.windowsVersion = profile?.windowsVersion.rawValue ?? windowsVersion
        self.architecture = profile?.architecture.rawValue ?? architecture
        self.prefixMode = profile?.prefixMode ?? prefixMode
        self.graphicsBackend = profile?.graphicsBackend ?? .automatic
        self.graphicsAPI = profile?.graphicsAPI ?? .automatic
        self.graphicsFallback = profile?.graphicsFallback ?? .none
        self.esyncEnabled = profile?.esyncEnabled ?? true
        self.msyncEnabled = profile?.msyncEnabled ?? true
        self.retinaModeEnabled = profile?.retinaModeEnabled ?? false
        self.fullscreenFSREnabled = profile?.fullscreenFSREnabled ?? false
        self.fullscreenFSRMode = profile?.fullscreenFSRMode ?? .balanced
        self.fullscreenFSRStrength = profile?.fullscreenFSRStrength ?? 2
        self.fullscreenFSRCustomMode = profile?.fullscreenFSRCustomMode
        self.upscalingBridge = profile?.upscalingBridge ?? .none
        self.temporalUpscaling = profile?.temporalUpscaling ?? .default
        self.forceXInput = profile?.forceXInput ?? true
        self.requiredDependencies = profile?.dependencyOverrides ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case name, windowsVersion, architecture, prefixMode, graphicsBackend, graphicsAPI, graphicsFallback, esyncEnabled, msyncEnabled
        case retinaModeEnabled, fullscreenFSREnabled, fullscreenFSRMode, fullscreenFSRStrength, fullscreenFSRCustomMode, upscalingBridge, temporalUpscaling, forceXInput, requiredDependencies, requiredMediaCapabilities, graphicsComponentReferences
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        windowsVersion = try values.decodeIfPresent(String.self, forKey: .windowsVersion) ?? "win11"
        architecture = try values.decodeIfPresent(String.self, forKey: .architecture) ?? "win64"
        prefixMode = try values.decodeIfPresent(WinePrefixMode.self, forKey: .prefixMode)
        graphicsBackend = try values.decodeIfPresent(WineGraphicsBackend.self, forKey: .graphicsBackend) ?? .automatic
        graphicsAPI = try values.decodeIfPresent(GraphicsAPI.self, forKey: .graphicsAPI) ?? .automatic
        graphicsFallback = try values.decodeIfPresent(WineGraphicsFallback.self, forKey: .graphicsFallback) ?? .none
        esyncEnabled = try values.decodeIfPresent(Bool.self, forKey: .esyncEnabled) ?? true
        msyncEnabled = try values.decodeIfPresent(Bool.self, forKey: .msyncEnabled) ?? true
        retinaModeEnabled = try values.decodeIfPresent(Bool.self, forKey: .retinaModeEnabled) ?? false
        fullscreenFSREnabled = try values.decodeIfPresent(Bool.self, forKey: .fullscreenFSREnabled) ?? false
        fullscreenFSRMode = try values.decodeIfPresent(FullscreenFSRMode.self, forKey: .fullscreenFSRMode) ?? .balanced
        fullscreenFSRStrength = try values.decodeIfPresent(Int.self, forKey: .fullscreenFSRStrength) ?? 2
        fullscreenFSRCustomMode = try values.decodeIfPresent(String.self, forKey: .fullscreenFSRCustomMode)
        upscalingBridge = try values.decodeIfPresent(TemporalUpscalingBridge.self, forKey: .upscalingBridge) ?? .none
        if let temporalUpscaling = try values.decodeIfPresent(TemporalUpscalingConfiguration.self, forKey: .temporalUpscaling) {
            self.temporalUpscaling = temporalUpscaling
        } else if upscalingBridge == .ngxToMetalFX {
            var legacyTemporal = TemporalUpscalingConfiguration.default
            legacyTemporal.mode = .metalFXBridge
            self.temporalUpscaling = legacyTemporal
        } else {
            self.temporalUpscaling = .default
        }
        forceXInput = try values.decodeIfPresent(Bool.self, forKey: .forceXInput) ?? true
        requiredDependencies = try values.decodeIfPresent(Set<RuntimeDependency>.self, forKey: .requiredDependencies) ?? []
        requiredMediaCapabilities = try values.decodeIfPresent(Set<MediaCompatibilityCapability>.self, forKey: .requiredMediaCapabilities) ?? []
        graphicsComponentReferences = try values.decodeIfPresent([GraphicsComponentReference].self, forKey: .graphicsComponentReferences) ?? []
    }

    func resolvedPrefixMode(runtimeSupportsWoW64: Bool) -> WinePrefixMode {
        WinePrefixMode.resolve(
            requestedMode: prefixMode,
            requestedArchitecture: architecture,
            runtimeSupportsWoW64: runtimeSupportsWoW64
        )
    }

    /// `architecture` is the executable constraint. WoW64 is a combined
    /// prefix, so its graphics component layout is the Win64 layout even when
    /// the selected game executable is x86.
    func resolvedPrefixArchitecture(runtimeSupportsWoW64: Bool) -> WinePrefixArchitecture {
        switch resolvedPrefixMode(runtimeSupportsWoW64: runtimeSupportsWoW64) {
        case .wow64, .legacyWin64: .win64
        case .legacyWin32: .win32
        }
    }
}

nonisolated struct ManagedBorealEnvironment: Codable, Identifiable, Sendable, Hashable {
    var schemaVersion: Int = BorealStorageSchema.current
    let id: UUID
    var configuration: EnvironmentConfiguration
    let runtimeID: String
    let rootURL: URL
    let prefixURL: URL
    let logsURL: URL
    var state: ManagedEnvironmentState
    var purpose: EnvironmentPurpose = .game

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, configuration, runtimeID, rootURL, prefixURL, logsURL, state, purpose
    }

    init(
        schemaVersion: Int = BorealStorageSchema.current,
        id: UUID,
        configuration: EnvironmentConfiguration,
        runtimeID: String,
        rootURL: URL,
        prefixURL: URL,
        logsURL: URL,
        state: ManagedEnvironmentState,
        purpose: EnvironmentPurpose = .game
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.configuration = configuration
        self.runtimeID = runtimeID
        self.rootURL = rootURL
        self.prefixURL = prefixURL
        self.logsURL = logsURL
        self.state = state
        self.purpose = purpose
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        guard schemaVersion <= BorealStorageSchema.current else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: values, debugDescription: "Unsupported environment schema version")
        }
        id = try values.decode(UUID.self, forKey: .id)
        configuration = try values.decode(EnvironmentConfiguration.self, forKey: .configuration)
        runtimeID = try values.decode(String.self, forKey: .runtimeID)
        rootURL = try values.decode(URL.self, forKey: .rootURL)
        prefixURL = try values.decode(URL.self, forKey: .prefixURL)
        logsURL = try values.decode(URL.self, forKey: .logsURL)
        state = try values.decode(ManagedEnvironmentState.self, forKey: .state)
        purpose = try values.decodeIfPresent(EnvironmentPurpose.self, forKey: .purpose) ?? .game
    }
}

nonisolated struct EnvironmentValidation: Sendable, Equatable {
    var missingPaths: [String]
    var state: ManagedEnvironmentState
    var isReady: Bool { missingPaths.isEmpty && state == .ready }
}

nonisolated struct EnvironmentFailureDiagnostics: Sendable, Equatable {
    let directoryURL: URL
    let logURL: URL?
    let logExcerpt: String?

    func technicalDetails(for error: Error) -> String {
        var sections = [error.localizedDescription, "Diagnostics saved at: \(directoryURL.path)"]
        if let logURL { sections.append("Diagnostic log: \(logURL.path)") }
        if let logExcerpt, !logExcerpt.isEmpty {
            sections.append("Log excerpt:\n\(logExcerpt)")
        }
        return sections.joined(separator: "\n\n")
    }
}

nonisolated enum EnvironmentManagerError: LocalizedError, Sendable {
    case initializationFailed(exitCode: Int32, stderrLog: URL)
    case configurationFailed(exitCode: Int32, stderrLog: URL)
    case graphicsActivationRollbackFailed(String)
    case prefixInUse
    case prefixMutationInProgress
    case prefixSessionClosing
    case registryImportFailed(exitCode: Int32, stderrLog: URL)
    case validationFailed(EnvironmentValidation)
    case unsupportedPrefixMode(mode: WinePrefixMode, runtime: String)
    case runtimeMismatch
    case dependencyInstallerMissing(URL)
    case dependencyInstallerDownloadFailed
    case dependencyInstallerChecksumMismatch
    case dependencyInstallationFailed(dependency: RuntimeDependency, exitCode: Int32, stderrLog: URL)

    var errorDescription: String? {
        switch self {
        case .initializationFailed(let code, _): String(localized: "Wine couldn’t initialize the environment (exit code \(String(code))).", table: "Errors")
        case .configurationFailed(let code, _): String(localized: "Wine couldn’t apply the compatibility profile (exit code \(String(code))).", table: "Errors")
        case .graphicsActivationRollbackFailed(let detail): String(localized: "The graphics backend change failed and Boreal could not fully restore the previous prefix and registry state: \(detail)", table: "Errors")
        case .prefixInUse: String(localized: "This Windows environment is currently in use. Close its running applications before changing its configuration.", table: "Errors")
        case .prefixMutationInProgress: String(localized: "This Windows environment is being configured. Try launching the application again when configuration finishes.", table: "Errors")
        case .prefixSessionClosing: String(localized: "This Windows environment is being checked for shutdown. Try launching the application again in a moment.", table: "Errors")
        case .registryImportFailed(let code, _): String(localized: "Wine couldn’t import the registry override (exit code \(String(code))).", table: "Errors")
        case .validationFailed: String(localized: "The Windows environment is incomplete.", table: "Errors")
        case .unsupportedPrefixMode(let mode, let runtime): String(localized: "The \(mode.displayName) prefix is unavailable in the selected runtime (\(runtime)).", table: "Errors")
        case .runtimeMismatch: String(localized: "The selected runtime does not match this environment.", table: "Errors")
        case .dependencyInstallerMissing: String(localized: "This runtime package does not contain Boreal's dependency installer.", table: "Errors")
        case .dependencyInstallerDownloadFailed: String(localized: "Boreal could not download its dependency installer from the official source.", table: "Errors")
        case .dependencyInstallerChecksumMismatch: String(localized: "The downloaded dependency installer does not match the version Boreal expects, so it was not used.", table: "Errors")
        case .dependencyInstallationFailed(let dependency, let code, _): String(localized: "\(dependency.displayName) could not be installed (exit code \(String(code))).", table: "Errors")
        }
    }
}

nonisolated protocol EnvironmentManaging: Sendable {
    func create(configuration: EnvironmentConfiguration, runtime: InstalledRuntime) async throws -> ManagedBorealEnvironment
    func initialize(_ environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws
    func configure(_ environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws -> ManagedBorealEnvironment
    func importRegistry(_ registryFile: URL, in environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws
    func ngxDebugIndicatorState(in environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async -> NGXDebugIndicatorState
    func setNGXDebugIndicator(_ enabled: Bool, in environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws -> NGXDebugIndicatorReceipt
    func restoreNGXDebugIndicator(_ receipt: NGXDebugIndicatorReceipt, in environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws
    func validate(_ environment: ManagedBorealEnvironment) async throws -> EnvironmentValidation
    func dependencyStatuses(_ environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async -> [RuntimeDependencyStatus]
    func install(_ dependency: RuntimeDependency, in environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws
    func install(
        _ dependency: RuntimeDependency,
        in environment: ManagedBorealEnvironment,
        runtime: InstalledRuntime,
        mediaCapabilities: Set<MediaCompatibilityCapability>
    ) async throws
    func preserveFailureDiagnostics(_ environment: ManagedBorealEnvironment) async -> EnvironmentFailureDiagnostics?
    func remove(_ environment: ManagedBorealEnvironment) async throws
}

extension EnvironmentManaging {
    func configure(_ environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws -> ManagedBorealEnvironment { environment }
    func importRegistry(_ registryFile: URL, in environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws { throw CocoaError(.featureUnsupported) }
    func ngxDebugIndicatorState(in environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async -> NGXDebugIndicatorState {
        _ = environment; _ = runtime
        return NGXDebugIndicatorState(available: false, enabled: nil, detail: String(localized: "NGX registry diagnostics are unavailable for this environment implementation.", table: "Errors"))
    }
    func setNGXDebugIndicator(_ enabled: Bool, in environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws -> NGXDebugIndicatorReceipt {
        _ = enabled; _ = environment; _ = runtime
        throw CocoaError(.featureUnsupported)
    }
    func restoreNGXDebugIndicator(_ receipt: NGXDebugIndicatorReceipt, in environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws {
        _ = receipt; _ = environment; _ = runtime
        throw CocoaError(.featureUnsupported)
    }
    func preserveFailureDiagnostics(_ environment: ManagedBorealEnvironment) async -> EnvironmentFailureDiagnostics? { nil }
    func dependencyStatuses(_ environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async -> [RuntimeDependencyStatus] { [] }
    func install(_ dependency: RuntimeDependency, in environment: ManagedBorealEnvironment, runtime: InstalledRuntime) async throws { throw CocoaError(.featureUnsupported) }
    func install(
        _ dependency: RuntimeDependency,
        in environment: ManagedBorealEnvironment,
        runtime: InstalledRuntime,
        mediaCapabilities: Set<MediaCompatibilityCapability>
    ) async throws {
        _ = mediaCapabilities
        try await install(dependency, in: environment, runtime: runtime)
    }
}
