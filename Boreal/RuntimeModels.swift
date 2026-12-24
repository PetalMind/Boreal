import Foundation

nonisolated enum RuntimeArchitecture: String, Codable, Sendable { case x86_64, arm64 }
nonisolated enum RuntimeChannel: String, Codable, Sendable {
    case developer, preview, stable

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        switch value {
        case "developer", "devel": self = .developer
        case "preview", "staging": self = .preview
        case "stable": self = .stable
        default: throw DecodingError.dataCorruptedError(in: try decoder.singleValueContainer(), debugDescription: "Unknown runtime channel: \(value)")
        }
    }
}
nonisolated enum RuntimeRequirement: String, Codable, Sendable, Hashable { case rosetta2, gStreamerFramework }
nonisolated enum RuntimeOrigin: String, Codable, Sendable, Hashable { case catalog, localImport }
nonisolated enum RuntimeEngine: String, Codable, Sendable, Hashable, CaseIterable {
    case wine
    case gamePortingToolkit

    var displayName: String {
        switch self {
        case .wine: "Wine"
        case .gamePortingToolkit: "Game Porting Toolkit"
        }
    }

    var graphicsName: String { self == .gamePortingToolkit ? "D3DMetal" : "WineD3D" }
}

/// Runtime architecture is an executable capability, not the presence of a
/// helper named `wine64`.  New WoW64 builds intentionally expose one `wine`
/// launcher, so callers must use these capabilities instead of checking a
/// legacy filename.
nonisolated struct RuntimeArchitectureCapabilities: Codable, Sendable, Hashable {
    var canRunX86: Bool
    var canRunX86_64: Bool
    var usesNewWoW64: Bool
    var supportsLegacyWin32Prefix: Bool

    static let unknown = RuntimeArchitectureCapabilities(
        canRunX86: false,
        canRunX86_64: false,
        usesNewWoW64: false,
        supportsLegacyWin32Prefix: false
    )
}

/// Optional fields mean unverified, never inferred from the Wine/GPTK version.
nonisolated struct GraphicsBackendCapabilities: Codable, Sendable, Hashable {
    var metal4: Bool?
    var hdr: Bool?
    var upscaling: Bool?
    var frameGeneration: Bool?
    var performanceInsights: Bool?
    var metalHUD: Bool?
    var gpuCapture: Bool?
    var metalSystemTrace: Bool?
    var fullscreenFSRSupport: FullscreenFSRSupportLevel?
}

nonisolated enum FullscreenFSRCapabilitySource: String, Codable, Sendable, Hashable {
    case runtimeManifest
    case payloadInspection
    case runtimeProbe
}

nonisolated enum FullscreenFSRCapabilityConfidence: String, Codable, Sendable, Hashable {
    case declared
    case detected
    case verified
}

nonisolated enum FullscreenFSRSupportLevel: String, Codable, Sendable, Hashable {
    case unsupported
    case candidate
    case verified
}

nonisolated struct FullscreenFSRCapabilities: Codable, Sendable, Hashable {
    var available: Bool
    var source: FullscreenFSRCapabilitySource
    var confidence: FullscreenFSRCapabilityConfidence
    var supportsMode: Bool
    var supportsStrength: Bool
    var supportsCustomMode: Bool

    init(
        available: Bool,
        source: FullscreenFSRCapabilitySource,
        confidence: FullscreenFSRCapabilityConfidence = .detected,
        supportsMode: Bool = false,
        supportsStrength: Bool = false,
        supportsCustomMode: Bool = false
    ) {
        self.available = available
        self.source = source
        self.confidence = confidence
        self.supportsMode = supportsMode
        self.supportsStrength = supportsStrength
        self.supportsCustomMode = supportsCustomMode
    }

    private enum CodingKeys: String, CodingKey {
        case available, source, confidence, supportsMode, supportsStrength, supportsCustomMode
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        available = try values.decode(Bool.self, forKey: .available)
        source = try values.decode(FullscreenFSRCapabilitySource.self, forKey: .source)
        confidence = try values.decodeIfPresent(FullscreenFSRCapabilityConfidence.self, forKey: .confidence) ?? .detected
        supportsMode = try values.decodeIfPresent(Bool.self, forKey: .supportsMode) ?? false
        supportsStrength = try values.decodeIfPresent(Bool.self, forKey: .supportsStrength) ?? false
        supportsCustomMode = try values.decodeIfPresent(Bool.self, forKey: .supportsCustomMode) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(available, forKey: .available)
        try values.encode(source, forKey: .source)
        try values.encode(confidence, forKey: .confidence)
        try values.encode(supportsMode, forKey: .supportsMode)
        try values.encode(supportsStrength, forKey: .supportsStrength)
        try values.encode(supportsCustomMode, forKey: .supportsCustomMode)
    }
}

nonisolated extension FullscreenFSRSupportLevel {
    var isUsable: Bool { self == .verified }
}

nonisolated enum FullscreenFSRMode: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case ultra
    case quality
    case balanced
    case performance

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .ultra: "Ultra Quality"
        case .quality: "Quality"
        case .balanced: "Balanced"
        case .performance: "Performance"
        }
    }
}

nonisolated enum FullscreenFSRUnavailableReason: String, Codable, Sendable, Hashable {
    case runtimeUnsupported
    case runtimeNotVerified
    case graphicsStackUnsupported
    case graphicsStackNotVerified
    case windowModeUnsupported
}

nonisolated struct EffectiveFullscreenFSR: Codable, Sendable, Hashable {
    let requestedEnabled: Bool
    let enabled: Bool
    let availability: FullscreenFSRUnavailableReason?
    let capabilities: FullscreenFSRCapabilities
    let supportLevel: FullscreenFSRSupportLevel
    let mode: FullscreenFSRMode
    let strength: Int
    let customMode: String?
}

nonisolated enum UpscalingDetectionStatus: String, Codable, Sendable, Hashable {
    case unavailable
    case notDetected
    case detected
    case candidate
    case verified
}

/// A temporal upscaling bridge is an optional, immutable component snapshot.
/// The bridge is selected per game; it is never inferred from a renderer
/// name and it is never copied into the read-only GPTK runtime itself.
nonisolated enum TemporalUpscalingBridge: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case none
    case ngxToMetalFX

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: "Disabled"
        case .ngxToMetalFX: "NGX → MetalFX"
        }
    }

    var detail: String {
        switch self {
        case .none: "Do not load a temporal bridge for this game."
        case .ngxToMetalFX: "Uses the GPTK NVIDIA NGX forwarder with Apple's MetalFX path."
        }
    }
}

nonisolated struct UpscalingCapability: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let title: String
    let status: UpscalingDetectionStatus
    let detail: String
}

/// Exact immutable snapshot of a temporal bridge copied from a runtime or
/// imported as a managed component. The launch path validates this receipt
/// before exposing any bridge DLLs to Wine.
nonisolated struct UpscalingBridgeReference: Codable, Sendable, Hashable {
    let bridge: TemporalUpscalingBridge
    let version: String
    let sha256: String
    let installedFiles: [String]
}

nonisolated struct UpscalingResolution: Codable, Sendable, Hashable {
    let spatial: UpscalingCapability
    let nativeInterfaces: [UpscalingCapability]
    let temporalReplacement: UpscalingCapability
    let bridge: UpscalingCapability
    let metalFXBridge: UpscalingCapability
    let currentRenderer: GraphicsBackend
    let compatibility: UpscalingDetectionStatus
}

/// Describes upscaling paths without claiming that an experimental bridge is
/// installed or functional. Detection is deliberately file/metadata based;
/// only a real runtime smoke test may promote a candidate to verified.
nonisolated enum UpscalingResolver {
    static func resolve(
        application: WindowsApplication,
        runtimeFeatures: RuntimeFeatures?,
        backend: GraphicsBackend
    ) -> UpscalingResolution {
        let files = gameFiles(for: application)
        let runtimeCapabilities = runtimeFeatures?.fullscreenFSRCapabilities
            ?? (runtimeFeatures?.fullscreenFSR == true
                ? FullscreenFSRCapabilities(available: true, source: .payloadInspection)
                : FullscreenFSRCapabilities(available: false, source: .payloadInspection))
        let stackLevel = runtimeFeatures?.graphicsCapabilities?[backend.rawValue]?.fullscreenFSRSupport
            ?? GraphicsStackCatalog.stack(for: backend)?.fullscreenFSRSupportLevel
            ?? .unsupported
        let spatial: UpscalingCapability
        if !runtimeCapabilities.available || stackLevel == .unsupported {
            spatial = UpscalingCapability(
                id: "wine-fsr1",
                title: "Wine FSR 1",
                status: .unavailable,
                detail: "Requires compatible Vulkan graphics path"
            )
        } else if runtimeCapabilities.confidence == .verified && stackLevel == .verified {
            spatial = UpscalingCapability(
                id: "wine-fsr1",
                title: "Wine FSR 1",
                status: .verified,
                detail: "Verified for the selected runtime and graphics path"
            )
        } else {
            spatial = UpscalingCapability(
                id: "wine-fsr1",
                title: "Wine FSR 1",
                status: .candidate,
                detail: "Detected, but not verified on this macOS graphics path"
            )
        }

        let nativeInterfaces = [
            ("dlss", "DLSS", ["nvngx_dlss.dll", "nvngx_dlssg.dll", "libnvngx.so"]),
            ("fsr", "FSR", ["amd_fidelityfx_dx12.dll", "ffx_fsr2_api_x64.dll", "ffx_fsr3_x64.dll"]),
            ("xess", "XeSS", ["libxess.dll", "libxess.so", "xess.dll"])
        ].compactMap { id, title, names -> UpscalingCapability? in
            guard names.contains(where: { files.contains($0) }) else { return nil }
            return UpscalingCapability(id: id, title: title, status: .detected, detail: "Game interface detected")
        }

        let cyberFSRDetected = ["nvngx.dll", "nvngx.ini", "winmm.dll"].allSatisfy(files.contains)
        let optiScalerDetected = files.contains("optiscaler.dll")
        let temporalReplacement = UpscalingCapability(
            id: "temporal-fsr-replacement",
            title: "FSR replacement",
            status: optiScalerDetected || cyberFSRDetected ? .candidate : .notDetected,
            detail: cyberFSRDetected
                ? "GTA SA DLSS Unlocker detected; compatibility is not verified"
                : optiScalerDetected
                ? "Experimental temporal replacement through OptiScaler"
                : "No temporal replacement bridge detected"
        )
        let bridge = UpscalingCapability(
            id: cyberFSRDetected ? "cyberfsr" : "optiscaler",
            title: cyberFSRDetected ? "GTA SA DLSS Unlocker" : "Bridge",
            status: optiScalerDetected || cyberFSRDetected ? .candidate : .notDetected,
            detail: cyberFSRDetected
                ? "GTA SA DLSS Unlocker detected; output and compatibility are not verified"
                : optiScalerDetected
                ? "OptiScaler detected; output and compatibility are not verified"
                : "OptiScaler is not installed for this game"
        )
        let metalFXForwarderDetected = files.contains("nvngx-on-metalfx.dll")
            || files.contains("nvngx_on_metalfx.dll")
            || files.contains("libnvngx-on-metalfx.dylib")
        let metalFXReported = backend == .d3dMetal && (
            runtimeFeatures?.graphicsCapabilities?[backend.rawValue]?.upscaling == true
                || metalFXForwarderDetected
        )
        let metalFXBridge = UpscalingCapability(
            id: "metalfx-bridge",
            title: "NGX → MetalFX",
            status: metalFXReported ? .candidate : .notDetected,
            detail: metalFXForwarderDetected
                ? "NVIDIA NGX forwarder detected; the MetalFX bridge is not verified"
                : metalFXReported
                    ? "Runtime reports an upscaling path; the NVIDIA NGX bridge is not verified"
                : "No verified NVIDIA NGX to MetalFX bridge detected"
        )
        let compatibility: UpscalingDetectionStatus = optiScalerDetected || cyberFSRDetected ? .candidate : .notDetected
        return UpscalingResolution(
            spatial: spatial,
            nativeInterfaces: nativeInterfaces,
            temporalReplacement: temporalReplacement,
            bridge: bridge,
            metalFXBridge: metalFXBridge,
            currentRenderer: backend,
            compatibility: compatibility
        )
    }

    private static func gameFiles(for application: WindowsApplication) -> Set<String> {
        let executable = URL(fileURLWithPath: application.executablePath)
        let gameRoot = executable.deletingLastPathComponent()
        let searchRoots = [
            gameRoot,
            gameRoot.appending(path: "Binaries/Win64", directoryHint: .isDirectory),
            gameRoot.appending(path: "Engine/Binaries/Win64", directoryHint: .isDirectory),
            gameRoot.appending(path: "Plugins", directoryHint: .isDirectory)
        ]
        var names = Set<String>()
        let fileManager = FileManager.default
        for root in searchRoots where fileManager.fileExists(atPath: root.path) {
            guard let entries = try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            names.formUnion(entries.map { $0.lastPathComponent.lowercased() })
        }
        return names
    }
}

nonisolated struct GraphicsBackendConfiguration: Sendable, Hashable {
    var backend: GraphicsBackend
    var api: GraphicsAPI
    var fullscreenFSREnabled: Bool
    var fullscreenFSRMode: FullscreenFSRMode = .balanced
    var fullscreenFSRStrength: Int = 2
    var fullscreenFSRCustomMode: String? = nil
    var overlayCompatibleFullscreen: Bool = true

    func resolvedBackend(
        runtime: InstalledRuntime,
        architecture: WinePrefixArchitecture = .win64
    ) -> GraphicsBackend {
        GraphicsBackendManager().resolve(
            backend,
            graphicsAPI: api,
            runtime: runtime,
            architecture: architecture
        )
    }

    func capabilities(runtime: InstalledRuntime) -> GraphicsBackendCapabilities {
        let resolved = resolvedBackend(runtime: runtime)
        var result = runtime.features?.graphicsCapabilities?[resolved.rawValue] ?? GraphicsBackendCapabilities()
        // D3DMetal runtimes expose FPS through Apple's Metal HUD rather than
        // Wine's +fps channel. Older GPTK imports do not carry the newer
        // graphicsCapabilities metadata, so keep the telemetry path available
        // for a runtime whose D3DMetal payload was actually detected. The
        // launch runner strips Xcode/GPUTools validation before starting Wine;
        // without that isolation, MTLTools can abort the game during a save
        // load even when the HUD itself is requested.
        if result.metalHUD == nil,
           resolved == .d3dMetal,
           runtime.features?.hasVerifiedD3DMetal == true {
            result.metalHUD = true
        }
        return result
    }

    func effectiveFullscreenFSR(
        runtime: InstalledRuntime,
        architecture: WinePrefixArchitecture = .win64
    ) -> EffectiveFullscreenFSR {
        let runtimeCapabilities = runtime.features?.fullscreenFSRCapabilities
            ?? (runtime.features?.fullscreenFSR == true
                ? FullscreenFSRCapabilities(available: true, source: .payloadInspection)
                : FullscreenFSRCapabilities(available: false, source: .payloadInspection))
        let resolved = resolvedBackend(runtime: runtime, architecture: architecture)
        let stackSupportLevel = runtime.features?.graphicsCapabilities?[resolved.rawValue]?.fullscreenFSRSupport
            ?? GraphicsStackCatalog.stack(for: resolved)?.fullscreenFSRSupportLevel
            ?? .unsupported
        let unavailable: FullscreenFSRUnavailableReason? = if !runtimeCapabilities.available {
            .runtimeUnsupported
        } else if runtimeCapabilities.confidence != .verified {
            .runtimeNotVerified
        } else if stackSupportLevel == .unsupported {
            .graphicsStackUnsupported
        } else if !stackSupportLevel.isUsable {
            .graphicsStackNotVerified
        } else if overlayCompatibleFullscreen {
            .windowModeUnsupported
        } else {
            nil
        }
        return EffectiveFullscreenFSR(
            requestedEnabled: fullscreenFSREnabled,
            enabled: fullscreenFSREnabled && unavailable == nil,
            availability: unavailable,
            capabilities: runtimeCapabilities,
            supportLevel: stackSupportLevel,
            mode: fullscreenFSRMode,
            strength: min(max(fullscreenFSRStrength, 0), 5),
            customMode: fullscreenFSRCustomMode
        )
    }

    /// Fullscreen FSR is a launch-time setting, not a prefix property.
    func launchEnvironment(
        runtime: InstalledRuntime,
        architecture: WinePrefixArchitecture = .win64
    ) -> [String: String] {
        let effective = effectiveFullscreenFSR(runtime: runtime, architecture: architecture)
        guard effective.enabled else { return [:] }
        var values = ["WINE_FULLSCREEN_FSR": "1"]
        if effective.capabilities.supportsMode {
            values["WINE_FULLSCREEN_FSR_MODE"] = effective.mode.rawValue
        }
        if effective.capabilities.supportsStrength {
            values["WINE_FULLSCREEN_FSR_STRENGTH"] = String(effective.strength)
        }
        if effective.capabilities.supportsCustomMode, let customMode = effective.customMode, !customMode.isEmpty {
            values["WINE_FULLSCREEN_FSR_CUSTOM_MODE"] = customMode
        }
        return values
    }
}

nonisolated struct RuntimeFeatures: Codable, Sendable, Hashable {
    var wow64: Bool
    /// Optional explicit capability metadata. Older manifests derive Win32
    /// support from WoW64 and conservatively treat Win64 as available.
    var supportsWin32Execution: Bool?
    var supportsWin64Execution: Bool?
    var architectureCapabilities: RuntimeArchitectureCapabilities?
    var wineMono: Bool
    var wineGecko: Bool
    var d3dmetal: Bool
    /// Version of the separately supplied D3DMetal graphics payload. This is
    /// intentionally distinct from `wineVersion`: GPTK graphics can be
    /// layered onto a compatible full Wine runtime.
    var d3dmetalVersion: String?
    /// A D3DMetal marker or framework is not enough to make the backend
    /// usable. Only a successful DXGI/D3D11 graphics probe sets this flag to
    /// true; legacy snapshots with no result must be treated as unverified.
    var d3dmetalVerified: Bool?
    var dxmt: Bool
    /// A package marker is not enough to make a D3D11 translation layer
    /// usable. This flag is promoted only by Boreal's independent graphics
    /// probe, after device, render-target, clear and present succeed.
    var d3d11Verified: Bool?
    /// Keeps the Win32/Win64 evidence separate. `d3d11Verified` remains the
    /// aggregate compatibility bit used by older manifests and the resolver.
    var d3d11VerifiedArchitectures: Set<WindowsExecutableArchitecture>?
    var dxvk: Bool = false
    var vkd3d: Bool = false
    var esync: Bool = false
    var msync: Bool = false
    var fullscreenFSR: Bool = false
    var fullscreenFSRCapabilities: FullscreenFSRCapabilities?
    var wineBusControllerMapping: Bool = false
    var dd7to9: Bool = false
    var dgVoodoo2: Bool = false
    var borealLegacyGraphics: Bool = false
    var graphicsCapabilities: [String: GraphicsBackendCapabilities]?

    private enum CodingKeys: String, CodingKey {
        case wow64, supportsWin32Execution, supportsWin64Execution, architectureCapabilities, wineMono, wineGecko, d3dmetal, d3dmetalVersion, d3dmetalVerified, dxmt, d3d11Verified, d3d11VerifiedArchitectures, dxvk, d9vk, vkd3d
        case esync, msync, fullscreenFSR, fullscreenFSRCapabilities, wineBusControllerMapping, dd7to9, dgVoodoo2, borealLegacyGraphics, graphicsCapabilities
    }

    init(wow64: Bool, supportsWin32Execution: Bool? = nil, supportsWin64Execution: Bool? = nil, architectureCapabilities: RuntimeArchitectureCapabilities? = nil, wineMono: Bool, wineGecko: Bool, d3dmetal: Bool, d3dmetalVersion: String? = nil, d3dmetalVerified: Bool? = nil, dxmt: Bool, d3d11Verified: Bool? = nil, d3d11VerifiedArchitectures: Set<WindowsExecutableArchitecture>? = nil, dxvk: Bool = false, d9vk: Bool = false, vkd3d: Bool = false, esync: Bool = false, msync: Bool = false, fullscreenFSR: Bool = false, fullscreenFSRCapabilities: FullscreenFSRCapabilities? = nil, wineBusControllerMapping: Bool = false, dd7to9: Bool = false, dgVoodoo2: Bool = false, borealLegacyGraphics: Bool = false) {
        self.wow64 = wow64
        self.architectureCapabilities = architectureCapabilities
        self.supportsWin32Execution = supportsWin32Execution ?? architectureCapabilities?.canRunX86
        self.supportsWin64Execution = supportsWin64Execution ?? architectureCapabilities?.canRunX86_64
        self.wineMono = wineMono
        self.wineGecko = wineGecko
        self.d3dmetal = d3dmetal
        self.d3dmetalVersion = d3dmetalVersion
        self.d3dmetalVerified = d3dmetalVerified
        self.dxmt = dxmt
        self.d3d11Verified = d3d11Verified
        self.d3d11VerifiedArchitectures = d3d11VerifiedArchitectures
        self.dxvk = dxvk || d9vk
        self.vkd3d = vkd3d
        self.esync = esync
        self.msync = msync
        self.fullscreenFSR = fullscreenFSR
        self.fullscreenFSRCapabilities = fullscreenFSRCapabilities
        self.wineBusControllerMapping = wineBusControllerMapping
        self.dd7to9 = dd7to9
        self.dgVoodoo2 = dgVoodoo2
        self.borealLegacyGraphics = borealLegacyGraphics
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        wow64 = try values.decodeIfPresent(Bool.self, forKey: .wow64) ?? false
        supportsWin32Execution = try values.decodeIfPresent(Bool.self, forKey: .supportsWin32Execution)
        supportsWin64Execution = try values.decodeIfPresent(Bool.self, forKey: .supportsWin64Execution)
        architectureCapabilities = try values.decodeIfPresent(RuntimeArchitectureCapabilities.self, forKey: .architectureCapabilities)
        wineMono = try values.decodeIfPresent(Bool.self, forKey: .wineMono) ?? false
        wineGecko = try values.decodeIfPresent(Bool.self, forKey: .wineGecko) ?? false
        d3dmetal = try values.decodeIfPresent(Bool.self, forKey: .d3dmetal) ?? false
        d3dmetalVersion = try values.decodeIfPresent(String.self, forKey: .d3dmetalVersion)
        d3dmetalVerified = try values.decodeIfPresent(Bool.self, forKey: .d3dmetalVerified)
        dxmt = try values.decodeIfPresent(Bool.self, forKey: .dxmt) ?? false
        d3d11Verified = try values.decodeIfPresent(Bool.self, forKey: .d3d11Verified)
        d3d11VerifiedArchitectures = try values.decodeIfPresent(Set<WindowsExecutableArchitecture>.self, forKey: .d3d11VerifiedArchitectures)
        let storedDXVK = try values.decodeIfPresent(Bool.self, forKey: .dxvk) ?? false
        let storedLegacyD9VK = try values.decodeIfPresent(Bool.self, forKey: .d9vk) ?? false
        dxvk = storedDXVK || storedLegacyD9VK
        vkd3d = try values.decodeIfPresent(Bool.self, forKey: .vkd3d) ?? false
        esync = try values.decodeIfPresent(Bool.self, forKey: .esync) ?? false
        msync = try values.decodeIfPresent(Bool.self, forKey: .msync) ?? false
        fullscreenFSR = try values.decodeIfPresent(Bool.self, forKey: .fullscreenFSR) ?? false
        fullscreenFSRCapabilities = try values.decodeIfPresent(FullscreenFSRCapabilities.self, forKey: .fullscreenFSRCapabilities)
        wineBusControllerMapping = try values.decodeIfPresent(Bool.self, forKey: .wineBusControllerMapping) ?? false
        dd7to9 = try values.decodeIfPresent(Bool.self, forKey: .dd7to9) ?? false
        dgVoodoo2 = try values.decodeIfPresent(Bool.self, forKey: .dgVoodoo2) ?? false
        borealLegacyGraphics = try values.decodeIfPresent(Bool.self, forKey: .borealLegacyGraphics) ?? false
        graphicsCapabilities = try values.decodeIfPresent([String: GraphicsBackendCapabilities].self, forKey: .graphicsCapabilities)
    }

    /// Compatibility accessor for callers and persisted data from the period
    /// when D9VK was modelled as a separate backend. D9VK is now part of DXVK.
    var d9vk: Bool { dxvk }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(wow64, forKey: .wow64)
        try values.encodeIfPresent(supportsWin32Execution, forKey: .supportsWin32Execution)
        try values.encodeIfPresent(supportsWin64Execution, forKey: .supportsWin64Execution)
        try values.encodeIfPresent(architectureCapabilities, forKey: .architectureCapabilities)
        try values.encode(wineMono, forKey: .wineMono)
        try values.encode(wineGecko, forKey: .wineGecko)
        try values.encode(d3dmetal, forKey: .d3dmetal)
        try values.encodeIfPresent(d3dmetalVersion, forKey: .d3dmetalVersion)
        try values.encodeIfPresent(d3dmetalVerified, forKey: .d3dmetalVerified)
        try values.encode(dxmt, forKey: .dxmt)
        try values.encodeIfPresent(d3d11Verified, forKey: .d3d11Verified)
        try values.encodeIfPresent(d3d11VerifiedArchitectures, forKey: .d3d11VerifiedArchitectures)
        try values.encode(dxvk, forKey: .dxvk)
        try values.encode(vkd3d, forKey: .vkd3d)
        try values.encode(esync, forKey: .esync)
        try values.encode(msync, forKey: .msync)
        try values.encode(fullscreenFSR, forKey: .fullscreenFSR)
        try values.encodeIfPresent(fullscreenFSRCapabilities, forKey: .fullscreenFSRCapabilities)
        try values.encode(wineBusControllerMapping, forKey: .wineBusControllerMapping)
        try values.encode(dd7to9, forKey: .dd7to9)
        try values.encode(dgVoodoo2, forKey: .dgVoodoo2)
        try values.encode(borealLegacyGraphics, forKey: .borealLegacyGraphics)
        try values.encodeIfPresent(graphicsCapabilities, forKey: .graphicsCapabilities)
    }

    /// Backwards-compatible capability projection for manifests written
    /// before the explicit architecture probe was introduced.
    var resolvedArchitectureCapabilities: RuntimeArchitectureCapabilities {
        architectureCapabilities ?? RuntimeArchitectureCapabilities(
            canRunX86: supportsWin32Execution ?? wow64,
            canRunX86_64: supportsWin64Execution ?? true,
            usesNewWoW64: wow64,
            supportsLegacyWin32Prefix: !wow64
        )
    }

    var supportsWoW64: Bool { resolvedArchitectureCapabilities.usesNewWoW64 }

    var hasVerifiedD3DMetal: Bool {
        d3dmetal && d3dmetalVerified == true
    }
}

nonisolated enum RuntimeComponent: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case dxmt
    case dxvk
    case vkd3d

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        switch value {
        case "d9vk": self = .dxvk
        default:
            guard let component = Self(rawValue: value) else {
                throw DecodingError.dataCorruptedError(
                    in: try decoder.singleValueContainer(),
                    debugDescription: "Unknown runtime component: \(value)"
                )
            }
            self = component
        }
    }

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .dxmt: "DXMT"
        case .dxvk: "DXVK"
        case .vkd3d: "VKD3D-Proton"
        }
    }
    var directoryName: String {
        switch self {
        case .dxmt: "DXMT"
        case .dxvk: "DXVK"
        case .vkd3d: "VKD3D"
        }
    }
}

/// Exact immutable component snapshot selected by an environment. The digest
/// is mandatory for published/downloaded components and is also used for
/// locally imported snapshots.
nonisolated struct GraphicsComponentReference: Codable, Sendable, Hashable {
    let component: RuntimeComponent
    let version: String
    let sha256: String
    let installedFiles: [String]
}

nonisolated enum MediaCompatibilityCapability: String, Codable, CaseIterable, Sendable, Hashable {
    case mediaFoundation
    case directShow

    var displayName: String {
        switch self {
        case .mediaFoundation: "Media Foundation"
        case .directShow: "DirectShow"
        }
    }
}

/// Windows redistributables belong to a mutable game environment, never to
/// the immutable runtime package or the user's global Wine prefix.
nonisolated enum RuntimeDependency: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case windowsMediaCompatibility
    case legacyDirectX
    case vc2005, vc2008, vc2010, vc2012, vc2013, vc2015To2022
    case xact, xaudio, xinput
    case dotNetFramework, openAL, xna, msxml, physX

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        switch value {
        case "directXRuntime": self = .legacyDirectX
        default:
            guard let dependency = Self(rawValue: value) else {
                throw DecodingError.dataCorruptedError(
                    in: try decoder.singleValueContainer(),
                    debugDescription: "Unknown runtime dependency: \(value)"
                )
            }
            self = dependency
        }
    }
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .windowsMediaCompatibility: "Windows Media Compatibility"
        case .legacyDirectX: "Legacy DirectX runtime"
        case .vc2005: "VC++ 2005"
        case .vc2008: "VC++ 2008 SP1"
        case .vc2010: "VC++ 2010"
        case .vc2012: "VC++ 2012"
        case .vc2013: "VC++ 2013"
        case .vc2015To2022: "VC++ 2015–2022"
        case .xact: "XACT"
        case .xaudio: "XAudio"
        case .xinput: "XInput"
        case .dotNetFramework: ".NET Framework"
        case .openAL: "OpenAL"
        case .xna: "XNA Framework"
        case .msxml: "MSXML"
        case .physX: "PhysX"
        }
    }

    /// Winetricks verbs are verified against the bundled helper. A logical
    /// dependency may be composed of more than one supported verb, while the
    /// UI still presents one actionable compatibility package.
    var winetricksVerbs: [String] {
        switch self {
        case .windowsMediaCompatibility: ["mf"]
        case .legacyDirectX: ["d3dx9"]
        case .vc2005: ["vcrun2005"]
        case .vc2008: ["vcrun2008"]
        case .vc2010: ["vcrun2010"]
        case .vc2012: ["vcrun2012"]
        case .vc2013: ["vcrun2013"]
        case .vc2015To2022: ["vcrun2022"]
        case .xact: ["xact"]
        case .xaudio: ["xact", "xaudio29"]
        case .xinput: ["xinput"]
        case .dotNetFramework: ["dotnet48"]
        case .openAL: ["openal"]
        case .xna: ["xna40"]
        case .msxml: ["msxml6"]
        case .physX: ["physx"]
        }
    }

    /// Resolves a logical package to the smallest helper payload supported by
    /// the selected prefix and the evidence found in the game files. The
    /// static `winetricksVerbs` accessor above remains the compatibility
    /// default for persisted data and diagnostics.
    func winetricksVerbs(
        prefixMode: WinePrefixMode? = nil,
        executableArchitecture: String? = nil,
        mediaCapabilities: Set<MediaCompatibilityCapability> = []
    ) -> [String] {
        switch self {
        case .windowsMediaCompatibility:
            let capabilities: Set<MediaCompatibilityCapability> = mediaCapabilities.isEmpty ? [.mediaFoundation] : mediaCapabilities
            return [
                capabilities.contains(.mediaFoundation) ? "mf" : nil,
                capabilities.contains(.directShow) ? "directshow" : nil
            ].compactMap { $0 }
        case .xact, .xaudio:
            let xactVerbs: [String]
            if prefixMode == .wow64 {
                xactVerbs = ["xact", "xact_x64"]
            } else if prefixMode == .legacyWin64 || executableArchitecture == WinePrefixArchitecture.win64.rawValue {
                xactVerbs = ["xact_x64"]
            } else {
                xactVerbs = ["xact"]
            }
            return self == .xaudio ? xactVerbs + ["xaudio29"] : xactVerbs
        default:
            return winetricksVerbs
        }
    }

    /// Kept as a compatibility accessor for diagnostics written before a
    /// dependency could contain multiple installer verbs.
    var winetricksVerb: String { winetricksVerbs[0] }

    var detectionLibraries: [String] {
        switch self {
        case .windowsMediaCompatibility: [
            "mf.dll", "mfplat.dll", "mfreadwrite.dll", "mfplay.dll",
            "wmvcore.dll", "wmv9vcm.dll", "quartz.dll", "qasf.dll", "qedit.dll", "amstream.dll"
        ]
        case .legacyDirectX: ["d3dx9_43.dll", "d3dcompiler_43.dll"]
        case .vc2005: ["msvcp80.dll", "msvcr80.dll", "mfc80.dll"]
        case .vc2008: ["msvcp90.dll", "msvcr90.dll", "mfc90.dll"]
        case .vc2010: ["msvcp100.dll", "msvcr100.dll"]
        case .vc2012: ["msvcp110.dll", "msvcr110.dll", "mfc110.dll"]
        case .vc2013: ["msvcp120.dll", "msvcr120.dll", "mfc120.dll"]
        case .vc2015To2022: ["msvcp140.dll", "vcruntime140.dll"]
        case .xact: ["xactengine3_7.dll", "xactengine2_0.dll"]
        case .xaudio: ["xaudio2_7.dll", "xaudio2_9.dll", "x3daudio1_7.dll"]
        case .xinput: ["xinput1_3.dll", "xinput1_4.dll"]
        case .dotNetFramework: ["mscoree.dll"]
        case .openAL: ["OpenAL32.dll"]
        case .xna: ["XnaNative.dll", "Microsoft.Xna.Framework.dll"]
        case .msxml: ["msxml3.dll", "msxml4.dll", "msxml6.dll"]
        case .physX: ["PhysXLoader.dll"]
        }
    }

    /// Wine ships builtin copies of the VC runtime DLLs. Their presence in a
    /// prefix is therefore not evidence that the native redistributable has
    /// been installed. Boreal writes an explicit marker after winetricks
    /// completes, which is the reliable signal for these dependencies.
    var requiresExplicitInstallationEvidence: Bool {
        switch self {
        case .windowsMediaCompatibility, .vc2005, .vc2008, .vc2010, .vc2012, .vc2013, .vc2015To2022, .dotNetFramework, .xna:
            true
        default:
            false
        }
    }
}

nonisolated enum RuntimeDependencyState: String, Codable, Sendable, Hashable {
    case installed, missing, installing, failed, partial, broken, detected, externallyInstalled

    var satisfiesDependency: Bool {
        switch self {
        case .installed, .detected, .externallyInstalled: true
        case .missing, .installing, .failed, .partial, .broken: false
        }
    }
}

nonisolated enum RuntimeDependencyRecommendation: String, Codable, Sendable, Hashable {
    case required, recommended, optional
}

nonisolated struct RuntimeDependencyStatus: Identifiable, Codable, Sendable, Hashable {
    var id: RuntimeDependency { dependency }
    let dependency: RuntimeDependency
    var state: RuntimeDependencyState
    var detail: String?
    var recommendation: RuntimeDependencyRecommendation = .optional
}

/// Finds ASCII names in binary data in one pass, ignoring case.
nonisolated enum ASCIIPatternScanner {
    /// `patterns` must be lowercase.
    static func matches(of patterns: [String], in data: Data) -> Set<String> {
        var candidates = [[(name: String, bytes: [UInt8])]](repeating: [], count: 256)
        for pattern in Set(patterns) {
            let bytes = Array(pattern.utf8)
            guard let first = bytes.first else { continue }
            candidates[Int(first)].append((pattern, bytes))
        }
        var remaining = Set(patterns).count
        var found: Set<String> = []
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            for start in 0..<buffer.count {
                let first = lowercased(buffer[start])
                guard !candidates[Int(first)].isEmpty else { continue }
                let matched = candidates[Int(first)].filter { candidate in
                    start + candidate.bytes.count <= buffer.count
                        && candidate.bytes.indices.allSatisfy { lowercased(buffer[start + $0]) == candidate.bytes[$0] }
                }
                guard !matched.isEmpty else { continue }
                found.formUnion(matched.map(\.name))
                candidates[Int(first)].removeAll { found.contains($0.name) }
                remaining -= matched.count
                if remaining == 0 { return }
            }
        }
        return found
    }

    @inline(__always)
    private static func lowercased(_ byte: UInt8) -> UInt8 {
        byte >= 0x41 && byte <= 0x5a ? byte | 0x20 : byte
    }
}

nonisolated enum RuntimeDependencyResolver {
    static func resolve(executableURL: URL?) -> [RuntimeDependency: (RuntimeDependencyRecommendation, String)] {
        var result: [RuntimeDependency: (RuntimeDependencyRecommendation, String)] = [
            .windowsMediaCompatibility: (.optional, "Install only when the game uses Windows Media, DirectShow or Media Foundation"),
            .vc2015To2022: (.recommended, "Common runtime for modern Windows games"),
            .xinput: (.recommended, "Common controller API for Windows games"),
            .legacyDirectX: (.optional, "Install only when the game needs legacy DirectX components"),
            .vc2005: (.optional, "Install only for games built with Visual C++ 2005"),
            .vc2008: (.optional, "Install only for games built with Visual C++ 2008"),
            .vc2010: (.optional, "Install only for games built with Visual C++ 2010"),
            .vc2012: (.optional, "Install only for games built with Visual C++ 2012"),
            .vc2013: (.optional, "Install only for games built with Visual C++ 2013"),
            .xact: (.optional, "Install only for games using legacy XACT audio"),
            .xaudio: (.optional, "Install only for games using the XAudio redistributable"),
            .dotNetFramework: (.optional, "Install only when this game explicitly requires .NET Framework"),
            .openAL: (.optional, "Install only for games using OpenAL"),
            .xna: (.optional, "Install only for games built with XNA Framework"),
            .msxml: (.optional, "Install only for launchers or games requiring MSXML"),
            .physX: (.optional, "Install only for games that use NVIDIA PhysX")
        ]
        guard let executableURL,
              let data = try? Data(contentsOf: executableURL, options: [.mappedIfSafe]),
              !data.isEmpty else { return result }

        let evidence: [(RuntimeDependency, [String], String)] = [
            (.windowsMediaCompatibility, ["mf.dll", "mfplat.dll", "mfreadwrite.dll", "mfplay.dll", "wmvcore.dll", "quartz.dll", "devenum.dll"], "Required by this executable's Windows media imports"),
            (.legacyDirectX, ["d3dx9_", "d3dcompiler_43.dll"], "Required by this executable's legacy DirectX imports"),
            (.vc2005, ["msvcp80.dll", "msvcr80.dll", "mfc80.dll"], "Required by this executable's Visual C++ 2005 imports"),
            (.vc2008, ["msvcp90.dll", "msvcr90.dll", "mfc90.dll"], "Required by this executable's Visual C++ 2008 imports"),
            (.vc2010, ["msvcp100.dll", "msvcr100.dll"], "Required by this executable's Visual C++ 2010 imports"),
            (.vc2012, ["msvcp110.dll", "msvcr110.dll", "mfc110.dll"], "Required by this executable's Visual C++ 2012 imports"),
            (.vc2013, ["msvcp120.dll", "msvcr120.dll", "mfc120.dll"], "Required by this executable's Visual C++ 2013 imports"),
            (.vc2015To2022, ["msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll"], "Required by this executable's Visual C++ runtime imports"),
            (.xact, ["xactengine"], "Required by this executable's XACT audio import"),
            (.xaudio, ["xaudio2_", "x3daudio"], "Required by this executable's XAudio import"),
            (.xinput, ["xinput1_3.dll", "xinput1_4.dll", "xinput9_1_0.dll"], "Required by this executable's controller API import"),
            (.openAL, ["openal32.dll"], "Required by this executable's OpenAL import"),
            (.xna, ["microsoft.xna.framework", "xnanative.dll"], "Required by this executable's XNA runtime import"),
            (.msxml, ["msxml3.dll", "msxml4.dll", "msxml6.dll"], "Required by this executable's MSXML import"),
            (.physX, ["physxloader.dll", "physx3"], "Required by this executable's NVIDIA PhysX import")
        ]
        // PE import names are ASCII and keep whatever case the linker saw, for
        // example "MSVCP140.dll" or "PhysXLoader.dll". Scanning the
        // memory-mapped bytes also catches delay-loaded imports without
        // executing or modifying the game.
        let found = ASCIIPatternScanner.matches(of: evidence.flatMap(\.1), in: data)
        for (dependency, names, detail) in evidence where !found.isDisjoint(with: names) {
            result[dependency] = (.required, detail)
        }
        // "mscoree.dll" also appears as plain text in native programs that can
        // host .NET. Only the CLR header proves that this program is managed.
        if WindowsPEInspection.isManagedAssembly(data) {
            result[.dotNetFramework] = (.required, "Required by this managed .NET executable")
        }
        // FNA and MonoGame bring their own implementation of the
        // Microsoft.Xna.Framework namespace, so the name alone is not a
        // reason to install Microsoft's XNA runtime.
        if result[.xna]?.0 == .required, bundlesXNAReplacement(beside: executableURL) {
            result[.xna] = (.optional, "This game brings its own XNA implementation")
        }
        return result
    }

    private static func bundlesXNAReplacement(beside executableURL: URL) -> Bool {
        let directory = executableURL.deletingLastPathComponent()
        return ["FNA.dll", "MonoGame.Framework.dll"].contains {
            FileManager.default.fileExists(atPath: directory.appending(path: $0).path)
        }
    }
}

nonisolated struct RuntimeComponentReceipt: Codable, Sendable, Hashable {
    let component: RuntimeComponent
    let version: String
    let sourceRepository: String
    let installedAt: Date
    let sha256: String
    let compressedSize: Int64?
    let installedFiles: [String]
    /// Hashes of the published component files. Empty only for receipts
    /// written by older Boreal versions before file-level integrity checks.
    let installedFileSHA256: [String: String]

    init(
        component: RuntimeComponent,
        version: String,
        sourceRepository: String,
        installedAt: Date,
        sha256: String = "",
        compressedSize: Int64? = nil,
        installedFiles: [String] = [],
        installedFileSHA256: [String: String] = [:]
    ) {
        self.component = component
        self.version = version
        self.sourceRepository = sourceRepository
        self.installedAt = installedAt
        self.sha256 = sha256
        self.compressedSize = compressedSize
        self.installedFiles = installedFiles
        self.installedFileSHA256 = installedFileSHA256
    }

    private enum CodingKeys: String, CodingKey {
        case component, version, sourceRepository, installedAt, sha256, compressedSize, installedFiles, installedFileSHA256
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        component = try values.decode(RuntimeComponent.self, forKey: .component)
        version = try values.decode(String.self, forKey: .version)
        sourceRepository = try values.decode(String.self, forKey: .sourceRepository)
        installedAt = try values.decode(Date.self, forKey: .installedAt)
        sha256 = try values.decodeIfPresent(String.self, forKey: .sha256) ?? ""
        compressedSize = try values.decodeIfPresent(Int64.self, forKey: .compressedSize)
        installedFiles = try values.decodeIfPresent([String].self, forKey: .installedFiles) ?? []
        installedFileSHA256 = try values.decodeIfPresent([String: String].self, forKey: .installedFileSHA256) ?? [:]
    }
}

nonisolated struct UpscalingBridgeReceipt: Codable, Sendable, Hashable {
    let bridge: TemporalUpscalingBridge
    let version: String
    let sourceRuntimeID: String
    let installedAt: Date
    let sha256: String
    let installedFiles: [String]

    init(
        bridge: TemporalUpscalingBridge,
        version: String,
        sourceRuntimeID: String,
        installedAt: Date,
        sha256: String,
        installedFiles: [String]
    ) {
        self.bridge = bridge
        self.version = version
        self.sourceRuntimeID = sourceRuntimeID
        self.installedAt = installedAt
        self.sha256 = sha256
        self.installedFiles = installedFiles
    }
}

nonisolated struct RuntimeComponentUpdate: Identifiable, Sendable, Hashable {
    enum State: Sendable, Hashable { case notInstalled, current, available }
    var id: String { "\(runtimeID):\(component.rawValue)" }
    let runtimeID: String
    let runtimeName: String
    let component: RuntimeComponent
    let installedVersion: String?
    let latestVersion: String
    let state: State
}

nonisolated enum WindowsExecutableArchitecture: String, Codable, Hashable, Sendable {
    case x86, x86_64, unknown

    static func inspect(_ url: URL) -> Self {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .unknown }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 64),
              header.count >= 64,
              header[0] == 0x4D,
              header[1] == 0x5A else { return .unknown }

        let peOffsetValue = UInt32(header[60])
            | (UInt32(header[61]) << 8)
            | (UInt32(header[62]) << 16)
            | (UInt32(header[63]) << 24)
        guard let peOffset = Int(exactly: peOffsetValue),
              peOffset >= 0,
              (try? handle.seek(toOffset: UInt64(peOffset))) != nil,
              let peHeader = try? handle.read(upToCount: 26),
              peHeader.count >= 26,
              Array(peHeader.prefix(4)) == [0x50, 0x45, 0x00, 0x00] else { return .unknown }

        let optionalHeaderMagic = UInt16(peHeader[24]) | (UInt16(peHeader[25]) << 8)
        switch optionalHeaderMagic {
        case 0x10B: return .x86
        case 0x20B: return .x86_64
        default: return .unknown
        }
    }
}

/// Modern Unity IL2CPP builds depend on Windows Runtime API-set imports that
/// are not available in the legacy GPTK runtime shipped with older Boreal
/// installations. Route these builds through the maintained Wine runtime.
nonisolated enum UnityIL2CPPRuntimeCompatibility {
    static func requiresModernWine(at executable: URL, fileManager: FileManager = .default) -> Bool {
        guard WindowsExecutableArchitecture.inspect(executable) == .x86_64 else { return false }
        let gameDirectory = executable.deletingLastPathComponent()
        return fileManager.fileExists(atPath: gameDirectory.appending(path: "GameAssembly.dll").path)
            && fileManager.fileExists(atPath: gameDirectory.appending(path: "UnityPlayer.dll").path)
    }

    static func recommendedRuntimeEngine(for executable: URL) -> RuntimeEngine {
        if requiresModernWine(at: executable) { return .wine }
        // PE bitness is a runtime constraint, not a Wine/GPTK selector. Keep
        // the neutral Wine default for the UI; RuntimeManaging can still pick
        // any compatible installed runtime when no engine is explicitly set.
        return .wine
    }

    static func recommendedGraphicsAPI(for executable: URL, fileManager: FileManager = .default) -> GraphicsAPI? {
        // This UnityPlayer build contains the D3D11 graphics entry point.
        // D3D12 strings are also present for optional Unity code paths, so
        // raw string detection in the main executable must not select D3D12.
        guard requiresModernWine(at: executable, fileManager: fileManager) else { return nil }
        let unityPlayer = executable.deletingLastPathComponent().appending(path: "UnityPlayer.dll")
        guard let data = try? Data(contentsOf: unityPlayer, options: [.mappedIfSafe]) else { return nil }
        let text = String(decoding: data, as: UTF8.self).lowercased()
        return text.contains("d3d11.dll") ? .directX11 : nil
    }
}

nonisolated struct RuntimeArtifact: Codable, Sendable, Hashable {
    let url: URL
    let sha256: String
    let compressedSize: Int64
}

nonisolated struct RuntimeComponents: Codable, Sendable, Hashable {
    var mono: String? = nil
    var gecko: String? = nil
}

nonisolated struct RuntimeLayout: Codable, Sendable, Hashable {
    var wineExecutable: String
    var wineServerExecutable: String
    var wineBootExecutable: String
    var dependenciesDirectory: String
    var supportDirectory: String
    var licensesDirectory: String
    var noticesFile: String
    var sbomFile: String

    static let canonical = RuntimeLayout(
        wineExecutable: "Runtime/Wine.app/Contents/Resources/wine/bin/wine",
        wineServerExecutable: "Runtime/Wine.app/Contents/Resources/wine/bin/wineserver",
        wineBootExecutable: "Runtime/Wine.app/Contents/Resources/wine/bin/wineboot",
        dependenciesDirectory: "Dependencies",
        supportDirectory: "Support",
        licensesDirectory: "Licenses",
        noticesFile: "Licenses/THIRD_PARTY_NOTICES.txt",
        sbomFile: "SBOM.spdx.json"
    )
}

nonisolated struct RuntimePackageManifest: Codable, Sendable, Hashable {
    let schemaVersion: Int
    let id: String
    let displayName: String
    let wineVersion: String
    let borealRevision: Int
    let architecture: RuntimeArchitecture
    let minimumMacOS: String
    let requiresRosetta: Bool
    let channel: RuntimeChannel
    let engine: RuntimeEngine
    let features: RuntimeFeatures
    let components: RuntimeComponents
    let layout: RuntimeLayout

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, displayName, wineVersion, borealRevision, architecture, minimumMacOS, requiresRosetta, channel, engine, features, components, layout
    }

    init(
        schemaVersion: Int,
        id: String,
        displayName: String,
        wineVersion: String,
        borealRevision: Int = 1,
        architecture: RuntimeArchitecture,
        minimumMacOS: String,
        requiresRosetta: Bool,
        channel: RuntimeChannel,
        engine: RuntimeEngine = .wine,
        features: RuntimeFeatures,
        components: RuntimeComponents = RuntimeComponents(),
        layout: RuntimeLayout = .canonical
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.displayName = displayName
        self.wineVersion = wineVersion
        self.borealRevision = borealRevision
        self.architecture = architecture
        self.minimumMacOS = minimumMacOS
        self.requiresRosetta = requiresRosetta
        self.channel = channel
        self.engine = engine
        self.features = features
        self.components = components
        self.layout = layout
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        id = try values.decode(String.self, forKey: .id)
        displayName = try values.decode(String.self, forKey: .displayName)
        wineVersion = try values.decode(String.self, forKey: .wineVersion)
        borealRevision = try values.decodeIfPresent(Int.self, forKey: .borealRevision) ?? 1
        architecture = try values.decode(RuntimeArchitecture.self, forKey: .architecture)
        minimumMacOS = try values.decode(String.self, forKey: .minimumMacOS)
        requiresRosetta = try values.decodeIfPresent(Bool.self, forKey: .requiresRosetta) ?? false
        channel = try values.decode(RuntimeChannel.self, forKey: .channel)
        features = try values.decode(RuntimeFeatures.self, forKey: .features)
        // Old package manifests encoded GPTK only through d3dmetal. Accept
        // that format on read, while every manifest Boreal writes is explicit.
        engine = try values.decodeIfPresent(RuntimeEngine.self, forKey: .engine)
            ?? (features.d3dmetal ? .gamePortingToolkit : .wine)
        components = try values.decodeIfPresent(RuntimeComponents.self, forKey: .components) ?? RuntimeComponents()
        layout = try values.decodeIfPresent(RuntimeLayout.self, forKey: .layout) ?? .canonical
    }
}

nonisolated struct BorealRuntime: Codable, Identifiable, Sendable, Hashable {
    let schemaVersion: Int
    let id: String
    let displayName: String
    let wineVersion: String
    let borealRevision: Int
    let architecture: RuntimeArchitecture
    let minimumMacOS: String
    let channel: RuntimeChannel
    let engine: RuntimeEngine
    let requirements: Set<RuntimeRequirement>
    let features: RuntimeFeatures
    let components: RuntimeComponents
    let layout: RuntimeLayout
    let artifact: RuntimeArtifact

    var packageManifest: RuntimePackageManifest {
        RuntimePackageManifest(
            schemaVersion: schemaVersion,
            id: id,
            displayName: displayName,
            wineVersion: wineVersion,
            borealRevision: borealRevision,
            architecture: architecture,
            minimumMacOS: minimumMacOS,
            requiresRosetta: requirements.contains(.rosetta2),
            channel: channel,
            engine: engine,
            features: features,
            components: components,
            layout: layout
        )
    }

    init(
        schemaVersion: Int,
        id: String,
        displayName: String,
        wineVersion: String,
        borealRevision: Int = 1,
        architecture: RuntimeArchitecture,
        minimumMacOS: String,
        channel: RuntimeChannel,
        engine: RuntimeEngine = .wine,
        requirements: Set<RuntimeRequirement>,
        features: RuntimeFeatures,
        components: RuntimeComponents = RuntimeComponents(),
        layout: RuntimeLayout = .canonical,
        artifact: RuntimeArtifact
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.displayName = displayName
        self.wineVersion = wineVersion
        self.borealRevision = borealRevision
        self.architecture = architecture
        self.minimumMacOS = minimumMacOS
        self.channel = channel
        self.engine = engine
        self.requirements = requirements
        self.features = features
        self.components = components
        self.layout = layout
        self.artifact = artifact
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, displayName, wineVersion, borealRevision, architecture, minimumMacOS, requiresRosetta, channel, engine, requirements, features, components, layout, artifact
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        id = try values.decode(String.self, forKey: .id)
        displayName = try values.decode(String.self, forKey: .displayName)
        wineVersion = try values.decode(String.self, forKey: .wineVersion)
        borealRevision = try values.decodeIfPresent(Int.self, forKey: .borealRevision) ?? 1
        architecture = try values.decode(RuntimeArchitecture.self, forKey: .architecture)
        minimumMacOS = try values.decode(String.self, forKey: .minimumMacOS)
        channel = try values.decode(RuntimeChannel.self, forKey: .channel)
        let decodedFeatures = try values.decode(RuntimeFeatures.self, forKey: .features)
        features = decodedFeatures
        engine = try values.decodeIfPresent(RuntimeEngine.self, forKey: .engine)
            ?? (decodedFeatures.d3dmetal ? .gamePortingToolkit : .wine)
        var decodedRequirements = try values.decodeIfPresent(Set<RuntimeRequirement>.self, forKey: .requirements) ?? []
        if try values.decodeIfPresent(Bool.self, forKey: .requiresRosetta) == true { decodedRequirements.insert(.rosetta2) }
        requirements = decodedRequirements
        components = try values.decodeIfPresent(RuntimeComponents.self, forKey: .components) ?? RuntimeComponents()
        layout = try values.decodeIfPresent(RuntimeLayout.self, forKey: .layout) ?? .canonical
        artifact = try values.decode(RuntimeArtifact.self, forKey: .artifact)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(schemaVersion, forKey: .schemaVersion)
        try values.encode(id, forKey: .id)
        try values.encode(displayName, forKey: .displayName)
        try values.encode(wineVersion, forKey: .wineVersion)
        try values.encode(borealRevision, forKey: .borealRevision)
        try values.encode(architecture, forKey: .architecture)
        try values.encode(minimumMacOS, forKey: .minimumMacOS)
        try values.encode(requirements.contains(.rosetta2), forKey: .requiresRosetta)
        try values.encode(channel, forKey: .channel)
        try values.encode(engine, forKey: .engine)
        try values.encode(requirements, forKey: .requirements)
        try values.encode(features, forKey: .features)
        try values.encode(components, forKey: .components)
        try values.encode(layout, forKey: .layout)
        try values.encode(artifact, forKey: .artifact)
    }
}

nonisolated struct InstalledRuntime: Codable, Identifiable, Sendable, Hashable {
    let id: String
    let displayName: String
    let wineVersion: String
    let rootURL: URL
    let wineExecutable: URL
    let wineServerExecutable: URL
    let wineBootExecutable: URL
    let architecture: RuntimeArchitecture
    let requirements: Set<RuntimeRequirement>
    var origin: RuntimeOrigin? = nil
    var engine: RuntimeEngine? = nil
    var features: RuntimeFeatures? = nil

    var baseIdentity: RuntimeBaseIdentity? = nil
    var graphicsComponents: [InstalledGraphicsComponent]? = nil
    /// Host provenance is independent of the legacy engine field used by
    /// compatibility profiles for D3DMetal qualification.
    var hostEngine: RuntimeEngine? = nil

    var resolvedEngine: RuntimeEngine {
        engine ?? (features?.d3dmetal == true ? .gamePortingToolkit : .wine)
    }

    var inventoryName: String { RuntimeInventory.displayName(displayName, engine: hostEngine ?? resolvedEngine, version: wineVersion) }
    var runtimeDescription: String { "\(inventoryName) · \(resolvedEngine.displayName) \(wineVersion)" }
    var graphicsName: String { resolvedEngine.graphicsName }
}

nonisolated struct LocalRuntimeCandidate: Identifiable, Sendable, Hashable {
    let id: String
    let displayName: String
    let wineVersion: String
    let appURL: URL
    let architecture: RuntimeArchitecture
    let requirements: Set<RuntimeRequirement>
    let minimumMacOS: String
    let estimatedSize: Int64?
    var engine: RuntimeEngine = .wine
    var features: RuntimeFeatures = RuntimeFeatures(wow64: false, wineMono: false, wineGecko: false, d3dmetal: false, dxmt: false)
    var layout: RuntimeLayout = .canonical
    var hostEngine: RuntimeEngine? = nil
}

nonisolated struct RuntimeValidation: Sendable, Equatable {
    var detectedWineVersion: String?
    var versionMatchesManifest: Bool
    var missingPaths: [String]
    var unmetRequirements: Set<RuntimeRequirement>
    var executablePaths: [String]
    var isReady: Bool { missingPaths.isEmpty && unmetRequirements.isEmpty && detectedWineVersion != nil && versionMatchesManifest }
}

/// Result of the independent Windows-side D3D11 probe. A component is not
/// considered usable merely because its DLLs exist: the probe must create a
/// device, swapchain, render target, clear it, and present one frame.
nonisolated struct D3D11SelfTestResult: Codable, Sendable, Hashable {
    let backend: GraphicsBackend
    let architecture: WindowsExecutableArchitecture
    let dxgiInitialized: Bool
    let adapterInitialized: Bool
    let deviceInitialized: Bool
    let featureLevel: String?
    let swapchainInitialized: Bool
    let renderTargetInitialized: Bool
    let clearSucceeded: Bool
    let presentSucceeded: Bool
    let processExitCode: Int32
    let stdoutLog: URL?
    let stderrLog: URL?

    var passed: Bool {
        dxgiInitialized
            && adapterInitialized
            && deviceInitialized
            && featureLevel == "11_0"
            && swapchainInitialized
            && renderTargetInitialized
            && clearSucceeded
            && presentSucceeded
            && processExitCode == 0
    }
}

nonisolated enum RuntimeManagerError: LocalizedError, Sendable {
    case invalidManifest
    case manifestSignatureInvalid
    case alreadyInstalled(String)
    case checksumMismatch(expected: String, actual: String)
    case unsupportedArchive
    case archiveToolUnavailable(String)
    case runtimeLayoutNotFound
    case packageManifestMismatch
    case unsafeArchive(String)
    case nonSelfContained(RuntimeRequirement)
    case validationFailed(RuntimeValidation)
    case requirementMissing(RuntimeRequirement)
    case downloadFailed(String)
    case localRuntimeInvalid(String)
    case msyncBuildFailed(String)
    case incompatible32BitExecutable(runtime: String)
    case incompatible64BitExecutable
    case noCompatibleRuntime(String)
    case runtimeInUse(String)
    case invalidRuntimeDisplayName

    var errorDescription: String? {
        switch self {
        case .invalidManifest: return String(localized: "The runtime manifest is invalid.", table: "Errors")
        case .manifestSignatureInvalid: return String(localized: "The runtime manifest signature is invalid.", table: "Errors")
        case .alreadyInstalled(let id): return String(localized: "Runtime \(id) is already installed.", table: "Errors")
        case .checksumMismatch: return String(localized: "Runtime verification failed because its SHA-256 checksum does not match.", table: "Errors")
        case .unsupportedArchive: return String(localized: "The runtime archive format is not supported.", table: "Errors")
        case .archiveToolUnavailable(let tool): return String(localized: "This runtime archive requires \(tool), but the extractor is not installed.", table: "Errors")
        case .runtimeLayoutNotFound: return String(localized: "Boreal couldn’t locate Wine inside the runtime package.", table: "Errors")
        case .packageManifestMismatch: return String(localized: "The runtime package manifest does not match the signed catalog entry.", table: "Errors")
        case .unsafeArchive(let path): return String(localized: "The runtime archive contains an unsafe path: \(path)", table: "Errors")
        case .nonSelfContained(.gStreamerFramework): return String(localized: "This runtime depends on a system GStreamer installation and is not self-contained.", table: "Errors")
        case .nonSelfContained(.rosetta2): return String(localized: "Rosetta is a platform requirement, not a bundled runtime dependency.", table: "Errors")
        case .validationFailed(let validation):
            var details: [String] = []
            if !validation.missingPaths.isEmpty {
                details.append(String(localized: "Missing or incomplete: \(validation.missingPaths.joined(separator: ", "))", table: "Errors"))
            }
            if !validation.unmetRequirements.isEmpty {
                let requirements = validation.unmetRequirements.map {
                    switch $0 {
                    case .rosetta2: "Rosetta 2"
                    case .gStreamerFramework: "GStreamer.framework"
                    }
                }.sorted()
                details.append(String(localized: "Unmet requirements: \(requirements.joined(separator: ", "))", table: "Errors"))
            }
            if validation.detectedWineVersion == nil {
                details.append(String(localized: "Wine did not return a version.", table: "Errors"))
            } else if !validation.versionMatchesManifest {
                details.append(String(localized: "Detected Wine version does not match the imported app.", table: "Errors"))
            }
            return details.isEmpty
                ? String(localized: "The installed runtime did not pass validation.", table: "Errors")
                : String(localized: "The installed runtime did not pass validation. \(details.joined(separator: " "))", table: "Errors")
        case .requirementMissing(.rosetta2): return String(localized: "Rosetta 2 is required by this runtime.", table: "Errors")
        case .requirementMissing(.gStreamerFramework): return String(localized: "GStreamer.framework is required by this development runtime.", table: "Errors")
        case .downloadFailed(let reason): return String(localized: "Runtime download failed: \(reason)", table: "Errors")
        case .localRuntimeInvalid(let reason): return String(localized: "The installed Wine app can’t be imported: \(reason)", table: "Errors")
        case .msyncBuildFailed(let reason): return reason
        case .incompatible32BitExecutable(let runtime): return String(localized: "This game is 32-bit, but \(runtime) does not provide WoW64 support. Use a Wine runtime that supports 32-bit Windows applications.", table: "Errors")
        case .incompatible64BitExecutable: return String(localized: "This application is 64-bit and cannot run in a 32-bit Wine prefix. Choose the Win64 architecture.", table: "Errors")
        case .noCompatibleRuntime(let detail): return String(localized: "No compatible runtime is available. \(detail)", table: "Errors")
        case .runtimeInUse(let detail): return String(localized: "This runtime is still in use. \(detail)", table: "Errors")
        case .invalidRuntimeDisplayName: return String(localized: "The runtime name must contain 1–80 visible characters.", table: "Errors")
        }
    }
}

nonisolated protocol RuntimeManaging: Sendable {
    func availableRuntimes() async throws -> [BorealRuntime]
    func installedRuntimes() async throws -> [InstalledRuntime]
    func localRuntimeCandidates() async -> [LocalRuntimeCandidate]
    func localRuntimeCandidate(at appURL: URL) async throws -> LocalRuntimeCandidate
    func importLocalRuntime(_ candidate: LocalRuntimeCandidate) async throws -> InstalledRuntime
    func importSelectedLocalRuntime(_ candidate: LocalRuntimeCandidate) async throws -> InstalledRuntime
    func buildMSyncRuntime(dependencyPrefix: URL?, progress: @escaping @Sendable (String) async -> Void) async throws -> InstalledRuntime
    /// Imports either a GPTK `.app` bundle or Apple's mounted evaluation
    /// environment directory. GPTK 4 graphics are layered onto a complete,
    /// GPTK-capable Wine base before the snapshot is published.
    func importSelectedGPTKRuntime(from source: URL) async throws -> InstalledRuntime
    func install(_ runtime: BorealRuntime) async throws -> InstalledRuntime
    func validate(_ runtime: InstalledRuntime) async throws -> RuntimeValidation
    func remove(_ runtime: InstalledRuntime) async throws
    func installGraphicsComponent(
        _ backend: WineGraphicsBackend,
        from source: URL,
        into runtimeID: String
    ) async throws -> InstalledRuntime
    func downloadAndInstallGraphicsComponent(
        _ backend: WineGraphicsBackend,
        into runtimeID: String
    ) async throws -> InstalledRuntime
    func installLegacyWrapper(
        _ wrapper: LegacyGraphicsWrapper,
        from source: URL,
        into runtimeID: String
    ) async throws -> InstalledRuntime
    func downloadAndInstallLegacyWrapper(
        _ wrapper: LegacyGraphicsWrapper,
        into runtimeID: String
    ) async throws -> InstalledRuntime
    func componentUpdates() async throws -> [RuntimeComponentUpdate]
    func downloadAndInstallComponent(_ component: RuntimeComponent, into runtimeID: String) async throws -> InstalledRuntime
    func installUpscalingBridge(_ bridge: TemporalUpscalingBridge, fromRuntimeID runtimeID: String) async throws -> UpscalingBridgeReference
    func upscalingBridgeReferences(_ bridge: TemporalUpscalingBridge) async throws -> [UpscalingBridgeReference]
    func d3d11SelfTest(
        runtimeID: String,
        backend: WineGraphicsBackend,
        architecture: WindowsExecutableArchitecture
    ) async throws -> D3D11SelfTestResult
}

nonisolated extension RuntimeManaging {
    func buildMSyncRuntime(dependencyPrefix: URL?, progress: @escaping @Sendable (String) async -> Void) async throws -> InstalledRuntime {
        throw CocoaError(.featureUnsupported)
    }

    func localRuntimeCandidate(at appURL: URL) async throws -> LocalRuntimeCandidate {
        throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The selected runtime import is unavailable.", table: "Errors"))
    }

    func importSelectedLocalRuntime(_ candidate: LocalRuntimeCandidate) async throws -> InstalledRuntime {
        throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The selected runtime import is unavailable.", table: "Errors"))
    }

    func importSelectedGPTKRuntime(from source: URL) async throws -> InstalledRuntime {
        throw RuntimeManagerError.localRuntimeInvalid(String(localized: "The selected Game Porting Toolkit import is unavailable.", table: "Errors"))
    }

    func componentUpdates() async throws -> [RuntimeComponentUpdate] { [] }
    func downloadAndInstallComponent(_ component: RuntimeComponent, into runtimeID: String) async throws -> InstalledRuntime {
        if component == .dxmt { return try await downloadAndInstallGraphicsComponent(.dxmt, into: runtimeID) }
        if component == .dxvk { return try await downloadAndInstallGraphicsComponent(.dxvk, into: runtimeID) }
        throw CocoaError(.featureUnsupported)
    }

    func installUpscalingBridge(_ bridge: TemporalUpscalingBridge, fromRuntimeID runtimeID: String) async throws -> UpscalingBridgeReference {
        throw CocoaError(.featureUnsupported)
    }

    func upscalingBridgeReferences(_ bridge: TemporalUpscalingBridge) async throws -> [UpscalingBridgeReference] { [] }
    func d3d11SelfTest(
        runtimeID _: String,
        backend _: WineGraphicsBackend,
        architecture _: WindowsExecutableArchitecture
    ) async throws -> D3D11SelfTestResult {
        throw CocoaError(.featureUnsupported)
    }
    func installGraphicsComponent(
        _ backend: WineGraphicsBackend,
        from source: URL,
        into runtimeID: String
    ) async throws -> InstalledRuntime {
        throw CocoaError(.featureUnsupported)
    }

    func downloadAndInstallGraphicsComponent(
        _ backend: WineGraphicsBackend,
        into runtimeID: String
    ) async throws -> InstalledRuntime {
        throw CocoaError(.featureUnsupported)
    }

    func installLegacyWrapper(
        _: LegacyGraphicsWrapper,
        from _: URL,
        into _: String
    ) async throws -> InstalledRuntime {
        throw CocoaError(.featureUnsupported)
    }

    func downloadAndInstallLegacyWrapper(
        _: LegacyGraphicsWrapper,
        into _: String
    ) async throws -> InstalledRuntime {
        throw CocoaError(.featureUnsupported)
    }
}
