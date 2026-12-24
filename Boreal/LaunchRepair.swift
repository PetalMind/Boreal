import Foundation

/// A change Boreal can make by itself after a failed launch.
nonisolated enum LaunchRepair: Hashable, Sendable {
    case enableAVX
    case installDependencies([RuntimeDependency])
    case changeGraphicsBackend(GraphicsBackend)
    case rebuildEnvironment

    struct Context: Sendable {
        let diagnosis: LaunchFailureDiagnosis
        let profile: WineCompatibilityProfile
        /// The game runs inside Steam's environment, which other games share.
        let usesSharedSteamEnvironment: Bool
        /// The game only works with one renderer.
        let hasFixedBackend: Bool
        /// Renderers this runtime offers for the game, best first.
        let availableBackends: [GraphicsBackend]
        /// The renderer of the failed launch and those that failed before it.
        let failedBackends: Set<GraphicsBackend>
        let missingDependencies: [RuntimeDependency]
    }

    /// Nil when the cause is unknown or lies outside Boreal, for example a
    /// missing game file or a game that blocks Wine.
    static func suggestion(for context: Context) -> LaunchRepair? {
        switch context.diagnosis.category {
        case .applicationCrash:
            let needsAVX = context.diagnosis.suggestedActions.contains { $0.kind == .enableAVX }
            return needsAVX && !context.profile.advertisesAVX ? .enableAVX : nil
        case .missingDependency:
            // The log is better evidence than the prefix, where Wine keeps a
            // placeholder under the name of the original library.
            let named = context.diagnosis.dependency.map { [$0] } ?? []
            let all = Set(named + context.missingDependencies).sorted { $0.rawValue < $1.rawValue }
            return all.isEmpty ? nil : .installDependencies(all)
        case .graphicsInitialization, .unsupportedDirectX:
            guard !context.usesSharedSteamEnvironment, !context.hasFixedBackend else { return nil }
            // The automatic choice also moves on by itself when it fails.
            if context.profile.graphicsBackend != .automatic { return .changeGraphicsBackend(.automatic) }
            return context.availableBackends.first { !context.failedBackends.contains($0) }.map(LaunchRepair.changeGraphicsBackend)
        case .corruptedPrefix, .architectureMismatch:
            return context.usesSharedSteamEnvironment ? nil : .rebuildEnvironment
        default:
            return nil
        }
    }

    var buttonTitle: String {
        switch self {
        case .enableAVX: String(localized: "Turn on AVX and play")
        case .installDependencies: String(localized: "Install and play")
        case .changeGraphicsBackend: String(localized: "Change renderer and play")
        case .rebuildEnvironment: String(localized: "Rebuild and play")
        }
    }

    var explanation: String {
        switch self {
        case .enableAVX:
            String(localized: "Boreal will let the game use AVX instructions.")
        case .installDependencies(let dependencies):
            String(localized: "Boreal will install \(dependencies.map(\.displayName).formatted(.list(type: .and))) in the game's environment.")
        case .changeGraphicsBackend(.automatic):
            String(localized: "Boreal will choose the renderer itself instead of the one set for this game.")
        case .changeGraphicsBackend(let backend):
            String(localized: "Boreal will switch the renderer to \(backend.displayName).")
        case .rebuildEnvironment:
            String(localized: "Boreal will create a new Windows environment for the game and move your saves to it.")
        }
    }
}

nonisolated extension LaunchFailureCategory {
    /// The cause in plain words, for the game's page.
    var playerTitle: String {
        switch self {
        case .missingDependency: String(localized: "A Windows component is missing")
        case .architectureMismatch, .corruptedPrefix: String(localized: "The game's environment is damaged or does not fit")
        case .unsupportedDirectX, .graphicsInitialization: String(localized: "The game could not start its graphics")
        case .missingExecutable: String(localized: "The game's files are missing")
        case .invalidWorkingDirectory: String(localized: "The game's folder is missing")
        case .providerFailure: String(localized: "The store did not let the game start")
        case .launcherFailure: String(localized: "The game's launcher failed")
        case .antiCheatSuspected: String(localized: "Anti-cheat probably blocked the game")
        case .permissionFailure: String(localized: "macOS denied access to the game's files")
        case .applicationCrash: String(localized: "The game crashed")
        case .runtimeFailure, .unknown: String(localized: "The last launch failed")
        }
    }

    /// What the player can do when Boreal has no repair to offer.
    var playerAdvice: String {
        switch self {
        case .missingDependency: String(localized: "Check the required components on the Compatibility tab.")
        case .architectureMismatch, .corruptedPrefix: String(localized: "Restore an earlier snapshot in the environment's details.")
        case .unsupportedDirectX, .graphicsInitialization: String(localized: "Choose another renderer or runtime in the compatibility settings.")
        case .missingExecutable, .invalidWorkingDirectory: String(localized: "Verify the installation, or connect the disk that holds the game.")
        case .providerFailure: String(localized: "Check that you are signed in to the store and online.")
        case .launcherFailure: String(localized: "Verify the installation and try again.")
        case .antiCheatSuspected: String(localized: "The publisher decides whether the game may run through Wine. Boreal cannot change that.")
        case .permissionFailure: String(localized: "Allow Boreal to use the folder in System Settings, under Privacy & Security.")
        case .applicationCrash, .runtimeFailure, .unknown: String(localized: "Try again. If it keeps happening, another renderer or runtime can help.")
        }
    }
}
