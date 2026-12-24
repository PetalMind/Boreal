import Foundation

/// Keeps the display awake while a game runs. macOS does not count gamepad
/// input as activity, so it would otherwise dim the screen in the middle of a
/// game. macOS drops the request by itself if Boreal quits.
@MainActor
final class DisplaySleepGuard {
    typealias Begin = @MainActor () -> any NSObjectProtocol
    typealias End = @MainActor (any NSObjectProtocol) -> Void

    private var games: Set<UUID> = []
    private var activity: (any NSObjectProtocol)?
    private let begin: Begin
    private let end: End

    init(
        begin: @escaping Begin = {
            ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .userInitiatedAllowingIdleSystemSleep],
                reason: "A Windows game is running"
            )
        },
        end: @escaping End = { ProcessInfo.processInfo.endActivity($0) }
    ) {
        self.begin = begin
        self.end = end
    }

    var isActive: Bool { activity != nil }

    func hold(for game: UUID) {
        games.insert(game)
        if activity == nil { activity = begin() }
    }

    func release(for game: UUID) {
        games.remove(game)
        guard games.isEmpty, let activity else { return }
        self.activity = nil
        end(activity)
    }
}
