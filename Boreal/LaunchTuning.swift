import Foundation

/// Per-game switches that only exist as environment variables of the started
/// process. They change nothing in the Wine environment.
nonisolated enum LaunchTuning {
    static let frameRateLimits = [30, 40, 60, 90, 120]

    /// D3DMetal and WineD3D document no frame limit of their own.
    static func supportsFrameRateLimit(_ backend: GraphicsBackend) -> Bool {
        switch backend {
        case .dxmt, .dxvk, .vkd3d: true
        case .automatic, .d3dMetal, .wineD3D: false
        }
    }

    static func applying(
        _ profile: WineCompatibilityProfile,
        to environment: [String: String]
    ) -> [String: String] {
        var result = environment
        if profile.advertisesAVX { result["ROSETTA_ADVERTISE_AVX"] = "1" }
        if let limit = profile.frameRateLimit, limit > 0 {
            // Each translation layer reads only its own variable.
            result["DXVK_FRAME_RATE"] = String(limit)
            result["VKD3D_FRAME_RATE"] = String(limit)
            var options = (result["DXMT_CONFIG"] ?? "").split(separator: ";").map(String.init)
            options.append("d3d11.preferredMaxFrameRate=\(limit)")
            result["DXMT_CONFIG"] = options.joined(separator: ";") + ";"
        }
        return result
    }
}
