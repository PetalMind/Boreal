import Foundation

/// The winetricks script Boreal downloads when a runtime does not bring its own.
/// It runs with the user's rights, so exactly one released version is accepted.
nonisolated enum WinetricksRelease {
    static let version = "20260125"
    static let sha256 = "431f82fc74000e6c864409f1d8fb495d696c03928808e3e8acffc45179312a7b"
    static let url = URL(string: "https://raw.githubusercontent.com/Winetricks/winetricks/\(version)/src/winetricks")!
}
