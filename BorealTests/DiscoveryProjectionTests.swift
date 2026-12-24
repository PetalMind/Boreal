import Foundation
import Testing
@testable import Boreal

struct DiscoveryFiltersTests {
    @Test func refiningTheRecommendedPageOpensTheListOfAllGames() {
        var filters = DiscoveryFilters()
        filters.refine { $0.compatibility = .playable }
        #expect(filters.scope == .all)
        #expect(!filters.showsShowcase)

        filters = DiscoveryFilters()
        filters.refine { $0.genre = .any }
        #expect(filters.scope == .recommended)
    }

    @Test func returningToTheRecommendedPageStartsOver() {
        var filters = DiscoveryFilters(
            scope: .windows, method: .wine, genre: .named("RPG"), sortOrder: .nameDescending, query: "gothic"
        )
        filters.select(.recommended)
        #expect(filters == DiscoveryFilters(query: "gothic"))
        #expect(!filters.showsShowcase)
        filters.query = ""
        #expect(filters.showsShowcase)
    }

    @Test func changingTheScopeDropsAWayToPlayItDoesNotOffer() {
        var filters = DiscoveryFilters(scope: .windows, method: .wine, genre: .named("RPG"))
        filters.select(.mac)
        #expect(filters.method == .all)
        #expect(filters.genre == .named("RPG"))
    }

    @Test func clearingRefinementsKeepsScopeOrderAndSearch() {
        var filters = DiscoveryFilters(
            scope: .mac, method: .native, compatibility: .playable, storefront: .steam,
            sortOrder: .nameAscending, hasCompatibilityReportOnly: true, query: "a"
        )
        filters.clearRefinements()
        #expect(filters == DiscoveryFilters(scope: .mac, sortOrder: .nameAscending, query: "a"))
        #expect(!filters.hasRefinements)
    }

    @Test func ratingsOnlyCountForTheChosenWayToPlay() {
        let mixed = game("Mixed", crossover: .perfect, wine: .unplayable)
        let nativeOnly = game("Native", native: .perfect)

        #expect(DiscoveryFilters(scope: .windows, compatibility: .playable).matches(mixed))
        #expect(!DiscoveryFilters(scope: .windows, method: .wine, compatibility: .playable).matches(mixed))
        #expect(DiscoveryFilters(scope: .windows, method: .wine, compatibility: .rating(.unplayable)).matches(mixed))
        #expect(!DiscoveryFilters(scope: .windows).matches(nativeOnly))
        #expect(!DiscoveryFilters(scope: .mac, method: .rosetta2).matches(nativeOnly))
    }

    @Test func unknownSelectsGamesWithoutAnyReport() {
        let filters = DiscoveryFilters(scope: .all, compatibility: .rating(.unknown))
        #expect(filters.matches(game("Untested")))
        #expect(!filters.matches(game("Broken", wine: .unplayable)))
        #expect(!DiscoveryFilters(scope: .all, hasCompatibilityReportOnly: true).matches(game("Untested")))
    }

    @Test func bestReportPrefersTheEarlierWayToPlay() {
        let value = game("Game", rosetta2: .playable, crossover: .perfect, parallels: .perfect)
        #expect(DiscoveryFilters().bestReport(for: value)?.title == "CrossOver")
        #expect(DiscoveryFilters(scope: .mac).bestReport(for: value)?.title == "Rosetta 2")
        #expect(DiscoveryFilters().bestReport(for: game("Untested")) == nil)
    }

    @Test func sortsResults() {
        let catalog = catalog([
            game("Beta", wine: .runs), game("Alpha"), game("Gamma", crossover: .perfect), game("Delta", native: .perfect)
        ])
        func titles(_ order: DiscoverySortOrder) -> [String] {
            DiscoveryFilters(scope: .all, sortOrder: order).project(catalog).games.map(\.title)
        }
        #expect(titles(.recommended) == ["Delta", "Gamma", "Beta", "Alpha"])
        #expect(titles(.nameAscending) == ["Alpha", "Beta", "Delta", "Gamma"])
        #expect(titles(.nameDescending) == ["Gamma", "Delta", "Beta", "Alpha"])
    }
}

struct DiscoveryShowcaseTests {
    private let games = (0..<60).map { index in
        game("Native \(index)", steamAppID: "\(1_000 + index)", genres: ["RPG", "Atmospheric"], native: index < 30 ? .perfect : .playable)
    } + (0..<20).map { game("Windows \($0)", genres: ["Action"], crossover: .playable) }

    @Test func staysTheSameForOneDay() {
        let first = request(day: 1).build(from: catalog(games))
        let sameDay = request(day: 1).build(from: catalog(games.reversed()))
        let nextDay = request(day: 2).build(from: catalog(games))
        #expect(first.featured == sameDay.featured)
        #expect(first.shelves == sameDay.shelves)
        #expect(first.featured != nextDay.featured)
    }

    @Test func showsEveryGameOnceAndOnlyWhereItBelongs() {
        let showcase = request().build(from: catalog(games))
        let shown = showcase.featured + showcase.shelves.flatMap(\.games)
        #expect(Set(shown.map(\.id)).count == shown.count)
        #expect(showcase.featured.count == DiscoveryShowcaseRequest.featuredCount)
        #expect(showcase.featured.allSatisfy { $0.bestRating == .perfect && $0.steamAppID != nil })
        // "Show all" must lead to a list that contains the games of the shelf.
        #expect(showcase.shelves.allSatisfy { shelf in shelf.games.allSatisfy(shelf.filters.matches) })
        #expect(showcase.shelves.map(\.kind).prefix(2) == [.native, .windows])
    }

    @Test func leavesOutOwnedGames() {
        let owned = Set(games.compactMap(\.steamAppID).prefix(50))
        let showcase = request(owned: owned).build(from: catalog(games))
        let shown = showcase.featured + showcase.shelves.flatMap(\.games)
        #expect(!shown.contains { $0.steamAppID.map(owned.contains) ?? false })
    }

    @Test func windowsShelfSkipsGamesWithAMacVersion() {
        let both = (0..<20).map { game("Both \($0)", native: .playable, crossover: .perfect) }
        let showcase = request().build(from: catalog(both + games))
        let shelf = showcase.shelves.first { $0.kind == .windows }
        #expect(shelf?.games.isEmpty == false)
        #expect(shelf?.games.contains(where: \.hasMacSupport) == false)
    }

    @Test func countsOnlyMainGenres() {
        let showcase = request().build(from: catalog(games))
        #expect(showcase.genres.map(\.name) == ["Action", "RPG"])
        #expect(showcase.genres.map(\.count) == [20, 60])
        #expect(showcase.genres.last?.cover != nil)
    }

    @Test func fillsThePageWithoutCommunityReports() {
        let steamOnly = (0..<10).map { game("Steam \($0)", steamAppID: "\($0)", macOSStoreSupport: true) }
        let showcase = request().build(from: catalog(steamOnly))
        #expect(showcase.featured.isEmpty)
        #expect(showcase.shelves.map(\.kind) == [.mac])
        #expect(request().build(from: catalog([])).shelves.isEmpty)
    }

    private func request(day: Int = 1, owned: Set<String> = []) -> DiscoveryShowcaseRequest {
        DiscoveryShowcaseRequest(day: day, catalogDate: .distantPast, steamOffset: nil, ownedSteamIDs: owned)
    }
}

private func catalog(_ games: [AppleGamingWikiGame]) -> AppleGamingWikiCatalog {
    AppleGamingWikiCatalog(games: games, fetchedAt: .distantPast)
}

private func game(
    _ title: String,
    steamAppID: String? = nil,
    genres: [String]? = nil,
    native: AppleGamingWikiRating = .unknown,
    rosetta2: AppleGamingWikiRating = .unknown,
    crossover: AppleGamingWikiRating = .unknown,
    wine: AppleGamingWikiRating = .unknown,
    parallels: AppleGamingWikiRating = .unknown,
    macOSStoreSupport: Bool? = nil
) -> AppleGamingWikiGame {
    AppleGamingWikiGame(
        title: title, pageURL: "https://example.com/\(title)", native: native, rosetta2: rosetta2,
        crossover: crossover, wine: wine, parallels: parallels, linuxARM: .unknown,
        steamAppID: steamAppID, genres: genres, macOSStoreSupport: macOSStoreSupport
    )
}
