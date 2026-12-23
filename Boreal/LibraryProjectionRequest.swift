import Foundation

nonisolated struct LibraryProjectionRequest: Equatable, Sendable {
    var scope: LibraryScope = .all
    var searchText = ""
    var refinements = LibraryRefinements()
    var sort: LibrarySort = .nameAscending
    var reversed = false
    var favorites: Set<String> = []
}

enum ConsoleLibraryScope: Equatable {
    case all, installed, recent, favorites
}
