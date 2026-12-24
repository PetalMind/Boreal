import SwiftUI

/// The build check of one GOG game.
///
/// Lives outside the page's own state. The check changes several times, and only
/// the views that show it are redrawn, not the whole page.
@Observable
final class GOGBuildCheck {
    private(set) var gameID: UUID?
    private(set) var build: GOGContentSystemBuild?
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var files: [GOGContentSystemFile]?
    private(set) var isLoadingFiles = false
    private(set) var filesError: String?
    /// Results of a replaced request are ignored.
    @ObservationIgnored private var request = UUID()

    func load(_ game: StoreLibraryGame, from store: BorealStore) async {
        let request = UUID()
        self.request = request
        isLoading = true
        error = nil
        defer { if self.request == request { isLoading = false } }
        do {
            let build = try await store.loadGOGContentSystemBuild(for: game)
            guard !Task.isCancelled, self.request == request else { return }
            self.build = build
            files = nil
            filesError = nil
        } catch {
            guard !Task.isCancelled, self.request == request else { return }
            if gameID != game.id { build = nil }
            self.error = error.localizedDescription
        }
        gameID = game.id
    }

    func loadFiles(of game: StoreLibraryGame, from store: BorealStore) async {
        guard gameID == game.id, let build, !isLoadingFiles else { return }
        isLoadingFiles = true
        filesError = nil
        defer { isLoadingFiles = false }
        do {
            let files = try await store.loadGOGContentSystemFiles(for: game, buildID: build.buildID)
            guard gameID == game.id else { return }
            self.files = files
        } catch {
            guard gameID == game.id else { return }
            filesError = error.localizedDescription
        }
    }
}
