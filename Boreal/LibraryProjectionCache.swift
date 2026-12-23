import Foundation

@MainActor
final class LibraryProjectionCache {
    private var applications: [WindowsApplication] = []
    private var storeGames: [StoreLibraryGame] = []
    private var installations: [GameInstallation] = []
    private var hiddenKeys: Set<String> = []
    private var visibleItems: [LibraryItem] = []
    private var hiddenItems: [LibraryItem] = []
    private var revision: UInt = 0
    private var filteredRevision: UInt?
    private var filteredRequest: LibraryProjectionRequest?
    private var filteredItems: [LibraryItem] = []
    private var facetsRevision: UInt?
    private var facetsRequest: LibraryProjectionRequest?
    private var cachedFacets = LibraryFacets()
    private var countsRevision: UInt?
    private var countsFavorites: Set<String> = []
    private var cachedCounts = LibraryCounts()
    private var consoleRevision: UInt?
    private var consoleScope: ConsoleLibraryScope?
    private var consoleFavorites: Set<String> = []
    private var cachedConsoleItems: [LibraryItem] = []

    /// Every item in the library except those the user removed from it.
    func items(
        applications: [WindowsApplication],
        storeGames: [StoreLibraryGame],
        installations: [GameInstallation],
        hiddenKeys: Set<String>
    ) -> [LibraryItem] {
        guard applications != self.applications || storeGames != self.storeGames || installations != self.installations || hiddenKeys != self.hiddenKeys else {
            return visibleItems
        }
        revision &+= 1
        self.applications = applications
        self.storeGames = storeGames
        self.installations = installations
        self.hiddenKeys = hiddenKeys
        let items = LibraryProjector.makeItems(applications: applications, storeGames: storeGames, installations: installations)
        visibleItems = items.filter { !hiddenKeys.contains($0.favoriteKey) }
        hiddenItems = items.filter { hiddenKeys.contains($0.favoriteKey) }
        return visibleItems
    }

    func projectedItems(
        applications: [WindowsApplication], storeGames: [StoreLibraryGame],
        installations: [GameInstallation], hiddenKeys: Set<String>,
        request: LibraryProjectionRequest
    ) -> [LibraryItem] {
        let visible = items(applications: applications, storeGames: storeGames, installations: installations, hiddenKeys: hiddenKeys)
        // The "recent" cutoff advances with time even if domain data stays unchanged.
        if !request.refinements.availability.contains(.recent), filteredRevision == revision, filteredRequest == request {
            return filteredItems
        }
        filteredItems = LibraryProjector.project(request.scope == .hidden ? hiddenItems : visible, request: request)
        filteredRevision = revision
        filteredRequest = request
        return filteredItems
    }

    func facets(
        applications: [WindowsApplication], storeGames: [StoreLibraryGame],
        installations: [GameInstallation], hiddenKeys: Set<String>,
        request: LibraryProjectionRequest
    ) -> LibraryFacets {
        let visible = items(applications: applications, storeGames: storeGames, installations: installations, hiddenKeys: hiddenKeys)
        // Order never changes a count, so sorting must not invalidate the facets.
        var key = request
        key.sort = .nameAscending
        key.reversed = false
        if facetsRevision == revision, facetsRequest == key { return cachedFacets }
        cachedFacets = LibraryProjector.facets(request.scope == .hidden ? hiddenItems : visible, request: request)
        facetsRevision = revision
        facetsRequest = key
        return cachedFacets
    }

    func counts(
        applications: [WindowsApplication], storeGames: [StoreLibraryGame],
        installations: [GameInstallation], hiddenKeys: Set<String>,
        favorites: Set<String>
    ) -> LibraryCounts {
        let visible = items(applications: applications, storeGames: storeGames, installations: installations, hiddenKeys: hiddenKeys)
        if countsRevision == revision, countsFavorites == favorites { return cachedCounts }
        cachedCounts = LibraryProjector.counts(visible, hidden: hiddenItems.count, favorites: favorites)
        countsRevision = revision
        countsFavorites = favorites
        return cachedCounts
    }

    func consoleItems(
        applications: [WindowsApplication], storeGames: [StoreLibraryGame],
        installations: [GameInstallation], hiddenKeys: Set<String>,
        scope: ConsoleLibraryScope, favorites: Set<String>
    ) -> [LibraryItem] {
        let source = items(applications: applications, storeGames: storeGames, installations: installations, hiddenKeys: hiddenKeys)
        let relevantFavorites: Set<String> = scope == .favorites ? favorites : []
        if consoleRevision == revision, consoleScope == scope, consoleFavorites == relevantFavorites {
            return cachedConsoleItems
        }
        cachedConsoleItems = source.filter { item in
            guard !item.isInstallerOnly else { return false }
            switch scope {
            case .all: return true
            case .installed: return item.installed
            case .recent: return item.lastUsed != nil
            case .favorites: return relevantFavorites.contains(item.favoriteKey)
            }
        }
        .sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }
        consoleRevision = revision
        consoleScope = scope
        consoleFavorites = relevantFavorites
        return cachedConsoleItems
    }

}
