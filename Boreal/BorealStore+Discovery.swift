import Foundation

extension BorealStore {
    func loadDiscoveryCatalog() {
        guard discoveryState != .loading else { return }
        discoveryPaginationTask?.cancel()
        discoveryPaginationState = .idle
        discoveryState = .loading
        discoveryLoadTask?.cancel()
        discoveryLoadTask = Task { [weak self] in
            guard let self else { return }
            do {
                if discoveryCatalog == nil, var saved = await services.discoveryCatalog.savedCatalog() {
                    guard !Task.isCancelled else { return }
                    saved.isStale = true
                    saved.sourceNotice = "Showing the last saved catalog."
                    applyDiscoveryCatalog(saved)
                }
                let catalog = try await services.discoveryCatalog.loadCatalog(forceRefresh: false)
                guard !Task.isCancelled else { return }
                applyDiscoveryCatalog(catalog)
                discoveryState = .loaded
            } catch {
                guard !Task.isCancelled else { return }
                discoveryState = .failed(SecretRedactor.redact(error.localizedDescription))
            }
        }
    }

    func refreshDiscoveryCatalog() {
        guard discoveryState != .loading else { return }
        unavailableDiscoveryMetadata.removeAll()
        discoveryPaginationTask?.cancel()
        discoveryPaginationState = .idle
        discoveryState = .loading
        discoveryLoadTask?.cancel()
        discoveryLoadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let catalog = try await services.discoveryCatalog.loadCatalog(forceRefresh: true)
                guard !Task.isCancelled else { return }
                applyDiscoveryCatalog(catalog)
                discoveryState = .loaded
            } catch {
                guard !Task.isCancelled else { return }
                discoveryState = .failed(SecretRedactor.redact(error.localizedDescription))
            }
        }
    }

    func gogRevivedAvailability(for game: AppleGamingWikiGame) -> GOGRevivedAvailability {
        discoveryGOGRevivedAvailability[game.id] ?? .unknown
    }

    func ensureGOGRevivedAvailability(for game: AppleGamingWikiGame) async {
        guard discoveryGOGRevivedAvailability[game.id] == nil,
              discoveryGOGRevivedLoads.insert(game.id).inserted else { return }
        discoveryGOGRevivedAvailability[game.id] = .checking
        defer {
            discoveryGOGRevivedLoads.remove(game.id)
            if Task.isCancelled, discoveryGOGRevivedAvailability[game.id] == .checking {
                discoveryGOGRevivedAvailability.removeValue(forKey: game.id)
            }
        }

        do {
            let entry = try await services.gogRevivedCatalog.lookup(named: game.title)
            guard !Task.isCancelled else { return }
            discoveryGOGRevivedAvailability[game.id] = entry.map(GOGRevivedAvailability.available) ?? .notFound
        } catch {
            guard !Task.isCancelled else { return }
            discoveryGOGRevivedAvailability[game.id] = .unavailable
        }
    }

    func loadDiscoveryMetadata(for game: AppleGamingWikiGame) {
        Task { await ensureDiscoveryMetadata(for: game) }
    }

    func ensureDiscoveryMetadata(for game: AppleGamingWikiGame) async {
        guard discoveryMetadata[game.id] == nil else { return }
        guard discoveryMetadataLoads.insert(game.id).inserted else {
            await waitForDiscoveryMetadataLoadToFinish(for: game.id)
            guard !Task.isCancelled else { return }
            await ensureDiscoveryMetadata(for: game)
            return
        }
        await discoveryMetadataGate.acquire()
        guard !Task.isCancelled else {
            discoveryMetadataLoads.remove(game.id)
            await discoveryMetadataGate.release()
            return
        }
        let metadata = await services.discoveryCatalog.metadata(for: game, forceRefresh: false)
        guard !Task.isCancelled else {
            discoveryMetadataLoads.remove(game.id)
            await discoveryMetadataGate.release()
            return
        }
        if let metadata {
            unavailableDiscoveryMetadata.remove(game.id)
            cacheDiscoveryMetadata(metadata, for: game.id)
            scheduleDiscoveryCatalogEnrichment()
        } else {
            unavailableDiscoveryMetadata.insert(game.id)
        }
        discoveryMetadataLoads.remove(game.id)
        await discoveryMetadataGate.release()
    }

    func loadMoreDiscoveryGames() {
        guard discoveryState != .loading,
              discoveryPaginationState != .loading,
              let catalog = discoverySourceCatalog ?? discoveryCatalog,
              (catalog.steamOffset ?? 0) < (catalog.steamTotal ?? .max) else { return }
        discoveryPaginationState = .loading
        discoveryPaginationTask?.cancel()
        discoveryPaginationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let loaded = try await services.discoveryCatalog.loadMoreSteam(in: catalog)
                guard !Task.isCancelled else { return }
                applyDiscoveryCatalog(loaded)
                discoveryPaginationState = .loaded
            } catch {
                guard !Task.isCancelled else { return }
                discoveryPaginationState = .failed("Steam catalog could not be loaded: \(error.localizedDescription). Try again.")
            }
        }
    }

    func prepareDiscoverySearch(_ query: String) {
        let hadSearchResults = !discoverySearchResults.isEmpty
        discoverySearchQuery = query
        discoverySearchResults = []
        discoverySearchState = .loading
        discoverySearchMessage = String(localized: "Searching the live Steam macOS catalog…")
        if hadSearchResults { rebuildDiscoveryCatalog() }
    }

    func searchDiscoveryGames(_ query: String) async {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            clearDiscoverySearch()
            return
        }
        prepareDiscoverySearch(query)
        do {
            let games = try await services.discoveryCatalog.searchMacGames(named: query)
            guard !Task.isCancelled, discoverySearchQuery == query else { return }
            discoverySearchResults = games
            discoverySearchState = .loaded
            if !games.isEmpty { rebuildDiscoveryCatalog() }
            discoverySearchMessage = games.count.formatted() + " " + String(localized: "macOS results from Steam; combined with local compatibility records.")
        } catch {
            guard !Task.isCancelled, discoverySearchQuery == query else { return }
            discoverySearchResults = []
            discoverySearchState = .failed(String(localized: "Live Steam search is unavailable."))
            discoverySearchMessage = String(localized: "Live Steam search is unavailable. Showing matches in the saved catalog.")
        }
    }

    func clearDiscoverySearch() {
        let hadSearchResults = !discoverySearchResults.isEmpty
        discoverySearchQuery = ""
        discoverySearchResults = []
        discoverySearchState = .idle
        discoverySearchMessage = nil
        if hadSearchResults { rebuildDiscoveryCatalog() }
    }

    func searchDiscoveryGames(developer: String) async {
        let developer = developer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !developer.isEmpty else {
            discoveryProducerQuery = ""
            discoveryProducerResults = []
            discoveryProducerSearchState = .idle
            return
        }
        discoveryProducerQuery = developer
        discoveryProducerSearchState = .loading
        do {
            let games = try await services.discoveryCatalog.searchMacGames(developer: developer)
            guard !Task.isCancelled, discoveryProducerQuery == developer else { return }
            discoveryProducerResults = games
            discoveryProducerSearchState = .loaded
        } catch {
            guard !Task.isCancelled, discoveryProducerQuery == developer else { return }
            discoveryProducerResults = []
            discoveryProducerSearchState = .failed("Discovery games by this developer could not be loaded.")
        }
    }

    func discoveryGames(developer: String) -> [AppleGamingWikiGame] {
        discoveryProducerQuery == developer.trimmingCharacters(in: .whitespacesAndNewlines)
            ? discoveryProducerResults
            : []
    }

    private func applyDiscoveryCatalog(_ catalog: AppleGamingWikiCatalog) {
        discoverySourceCatalog = catalog
        rebuildDiscoveryCatalog()
    }

    private func rebuildDiscoveryCatalog() {
        guard var value = discoverySourceCatalog else { return }
        var enrichmentChanged = false
        value.games = value.games.map { game in
            let enriched = enrichedDiscoveryGame(game)
            if enriched != game { enrichmentChanged = true }
            return enriched
        }
        // Preserve lightweight fields after the full metadata leaves the bounded cache.
        // Otherwise eviction changes filters and causes cards to jump while browsing.
        if enrichmentChanged { discoverySourceCatalog = value }
        if !discoverySearchResults.isEmpty {
            value.games = AppleGamingWikiDiscoveryService.merge(value.games, discoverySearchResults.map(enrichedDiscoveryGame))
        }
        guard discoveryCatalog != value else { return }
        discoveryCatalog = value
        discoveryCatalogRevision &+= 1
    }

    private func enrichedDiscoveryGame(_ game: AppleGamingWikiGame) -> AppleGamingWikiGame {
        guard let metadata = discoveryMetadata[game.id] else { return game }
        var enriched = game
        enriched.steamAppID = metadata.steamAppID ?? game.steamAppID
        enriched.coverURL = metadata.coverImageURL ?? game.coverURL
        enriched.genres = game.genres?.isEmpty == false ? game.genres : metadata.genres
        return enriched
    }

    private func scheduleDiscoveryCatalogEnrichment() {
        guard discoveryEnrichmentTask == nil else { return }
        discoveryEnrichmentTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            discoveryEnrichmentTask = nil
            rebuildDiscoveryCatalog()
        }
    }

    func isDiscoveryGameSaved(_ game: AppleGamingWikiGame) -> Bool {
        savedDiscoveryGames.contains { $0.id == game.id || (game.steamAppID != nil && $0.steamAppID == game.steamAppID) }
    }

    func toggleDiscoveryGame(_ game: AppleGamingWikiGame) {
        var saved = savedDiscoveryGames
        if isDiscoveryGameSaved(game) {
            saved.removeAll { $0.id == game.id || (game.steamAppID != nil && $0.steamAppID == game.steamAppID) }
        } else {
            var value = game
            if let metadata = discoveryMetadata[game.id] {
                value.steamAppID = metadata.steamAppID ?? value.steamAppID
                value.coverURL = metadata.coverImageURL ?? value.coverURL
                value.genres = metadata.genres ?? value.genres
            }
            saved.append(value)
        }
        do {
            let url = storageLayout.rootURL.appending(path: "Discovery/saved-games.json")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: url, options: .atomic)
            savedDiscoveryGames = saved
        } catch {
            present(error, title: "Couldn’t save Discovery games", stage: "Saving your library")
        }
    }

    func isDiscoveryMetadataLoading(for game: AppleGamingWikiGame) -> Bool {
        discoveryMetadataLoads.contains(game.id)
    }

    func discoveryMetadata(for game: AppleGamingWikiGame) -> DiscoveryGameMetadata? {
        discoveryMetadata[game.id]
    }

    func isDiscoveryMetadataUnavailable(for game: AppleGamingWikiGame) -> Bool {
        unavailableDiscoveryMetadata.contains(game.id)
    }

    func discoveryPriceSummary(for game: AppleGamingWikiGame) -> DiscoveryPriceSummary? {
        discoveryPriceSummaries[game.id]
    }

    func isDiscoveryPriceLoading(for game: AppleGamingWikiGame) -> Bool {
        discoveryPriceLoads.contains(game.id) || discoveryOffersLoads.contains(game.id)
    }

    func invalidateDiscoveryPrices() {
        discoveryPriceSummaries.removeAll()
        discoveryPriceAccessOrder.removeAll()
        discoveryPriceLoads.removeAll()
        discoveryOffersLoads.removeAll()
        loadedDiscoveryOffers.removeAll()
    }

    func ensureDiscoveryPrice(for game: AppleGamingWikiGame) async {
        guard discoveryPriceSummaries[game.id] == nil else { return }
        guard discoveryPriceLoads.insert(game.id).inserted else {
            await waitForDiscoveryPriceLoadToFinish(for: game.id)
            guard !Task.isCancelled else { return }
            await ensureDiscoveryPrice(for: game)
            return
        }
        await discoveryPriceGate.acquire()
        guard !Task.isCancelled else {
            discoveryPriceLoads.remove(game.id)
            await discoveryPriceGate.release()
            return
        }
        var resolvedGame = game
        if let metadata = discoveryMetadata[game.id] {
            resolvedGame.steamAppID = metadata.steamAppID ?? game.steamAppID
        }
        let summary = await services.discoveryPricing.loadOverview(for: resolvedGame)
        discoveryPriceLoads.remove(game.id)
        if !Task.isCancelled, let summary {
            cacheDiscoveryPriceSummary(summary, for: game.id)
        }
        await discoveryPriceGate.release()
    }

    func ensureDiscoveryOffers(for game: AppleGamingWikiGame) async {
        await ensureDiscoveryPrice(for: game)
        guard !Task.isCancelled else { return }
        guard var summary = discoveryPriceSummaries[game.id],
              !loadedDiscoveryOffers.contains(game.id),
              discoveryOffersLoads.insert(game.id).inserted else { return }
        guard !Task.isCancelled else {
            discoveryOffersLoads.remove(game.id)
            return
        }
        let offers = await services.discoveryPricing.loadOffers(for: summary.itadGameID)
        discoveryOffersLoads.remove(game.id)
        guard !Task.isCancelled, let offers else { return }
        summary.offers = offers
        cacheDiscoveryPriceSummary(summary, for: game.id)
        loadedDiscoveryOffers.insert(game.id)
    }

    func loadDiscoveryPriceHistory(for game: AppleGamingWikiGame, since: Date?) async -> [ITADPriceHistoryPoint]? {
        await ensureDiscoveryPrice(for: game)
        guard !Task.isCancelled,
              let itadGameID = discoveryPriceSummaries[game.id]?.itadGameID else { return nil }
        return await services.discoveryPricing.loadHistory(for: itadGameID, since: since)
    }

    func discoveryStoreDetails(for game: AppleGamingWikiGame) async -> StoreLibraryGame? {
        guard !Task.isCancelled else { return nil }
        let details: StoreLibraryGame?
        if let appID = game.steamAppID ?? discoveryMetadata[game.id]?.steamAppID {
            details = await services.steamLibrary.loadDetails(
                for: StoreLibraryGame(provider: .steam, externalID: appID, name: game.title)
            )
        } else {
            details = await services.steamLibrary.searchStoreGame(named: game.title)
        }
        guard var details else { return nil }
        guard !Task.isCancelled else { return nil }
        details.currentPlayerCount = await services.steamLibrary.loadCurrentPlayerCount(appID: details.externalID)
        guard !Task.isCancelled else { return nil }
        return details
    }

    private func cacheDiscoveryMetadata(_ metadata: DiscoveryGameMetadata, for id: String) {
        discoveryMetadata[id] = metadata
        discoveryMetadataAccessOrder.removeAll { $0 == id }
        discoveryMetadataAccessOrder.append(id)
        while discoveryMetadataAccessOrder.count > Self.discoveryMetadataMemoryLimit {
            let evictedID = discoveryMetadataAccessOrder.removeFirst()
            discoveryMetadata.removeValue(forKey: evictedID)
        }
    }

    private func waitForDiscoveryMetadataLoadToFinish(for id: String) async {
        while discoveryMetadataLoads.contains(id) {
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                return
            }
        }
    }

    private func waitForDiscoveryPriceLoadToFinish(for id: String) async {
        while discoveryPriceLoads.contains(id) {
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                return
            }
        }
    }

    private func cacheDiscoveryPriceSummary(_ summary: DiscoveryPriceSummary, for id: String) {
        discoveryPriceSummaries[id] = summary
        discoveryPriceAccessOrder.removeAll { $0 == id }
        discoveryPriceAccessOrder.append(id)
        while discoveryPriceAccessOrder.count > Self.discoveryPriceMemoryLimit {
            let evictedID = discoveryPriceAccessOrder.removeFirst()
            discoveryPriceSummaries.removeValue(forKey: evictedID)
            loadedDiscoveryOffers.remove(evictedID)
        }
    }

    func addDiscoveryGameToLibrary(_ game: AppleGamingWikiGame, details: StoreLibraryGame) {
        guard !storeGames.contains(where: {
            $0.provider == details.provider && $0.externalID == details.externalID
        }) else { return }
        storeGames.append(details)
        storeGames.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if !isDiscoveryGameSaved(game) { toggleDiscoveryGame(game) }
        save()
        SoundService.shared.play(.confirmation)
    }
}
