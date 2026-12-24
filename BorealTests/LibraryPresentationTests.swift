import Foundation
import Testing
@testable import Boreal

@MainActor
struct LibraryPresentationTests {
    @Test func scopeSurvivesStorage() {
        let scopes: [LibraryScope] = [.all, .installed, .favorites, .hidden] + LibrarySourceFilter.allCases.map(LibraryScope.source)
        for scope in scopes {
            #expect(LibraryScope(rawValue: scope.rawValue) == scope)
        }
        #expect(Set(scopes.map(\.rawValue)).count == scopes.count)
        #expect(LibraryScope(rawValue: "source:unknown") == nil)
        #expect(LibraryScope(rawValue: "") == nil)
    }

    @Test func filterPreferenceReadsTheEarlierFormatAndIgnoresUnknownValues() {
        let stored = LibraryFilterPreference<LibrarySourceFilter>(rawValue: "steam,removedStore,gog")

        #expect(stored.values == [.steam, .gog])
        #expect(stored.rawValue == "gog,steam")
        #expect(LibraryFilterPreference<LibrarySourceFilter>(rawValue: "").values.isEmpty)
    }

    @Test func scopeLimitsTheProjectionBeforeRefinements() {
        let library = Library()

        #expect(library.names(LibraryProjectionRequest(scope: .all)) == ["Alpha", "Beta", "Gamma", "Mac Game"])
        #expect(library.names(LibraryProjectionRequest(scope: .installed)) == ["Alpha", "Gamma"])
        #expect(library.names(LibraryProjectionRequest(scope: .source(.steam))) == ["Alpha", "Beta"])
        #expect(library.names(LibraryProjectionRequest(scope: .favorites, favorites: ["Steam:2"])) == ["Beta"])
        #expect(
            library.names(
                LibraryProjectionRequest(scope: .source(.steam), refinements: LibraryRefinements(availability: [.notInstalled]))
            ) == ["Beta"]
        )
    }

    @Test func reversingASortKeepsMissingValuesLast() {
        let library = Library()

        #expect(library.names(LibraryProjectionRequest(sort: .playtime)) == ["Gamma", "Alpha", "Beta", "Mac Game"])
        #expect(library.names(LibraryProjectionRequest(sort: .playtime, reversed: true)) == ["Alpha", "Gamma", "Beta", "Mac Game"])
        #expect(library.names(LibraryProjectionRequest(sort: .nameAscending, reversed: true)) == ["Mac Game", "Gamma", "Beta", "Alpha"])
    }

    @Test func compatibilitySortPlacesNativeGamesFirst() {
        #expect(Library().names(LibraryProjectionRequest(sort: .compatibility)).prefix(2) == ["Mac Game", "Alpha"])
    }

    @Test func facetCountsMatchTheResultOfChoosingEachFilter() {
        let library = Library()
        let requests = [
            LibraryProjectionRequest(),
            LibraryProjectionRequest(scope: .source(.steam)),
            LibraryProjectionRequest(searchText: "a", refinements: LibraryRefinements(sources: [.steam, .gog])),
            LibraryProjectionRequest(refinements: LibraryRefinements(availability: [.installed], compatibility: [.good])),
        ]
        for request in requests {
            let facets = LibraryProjector.facets(library.items, request: request)
            for filter in LibraryAvailabilityFilter.allCases {
                var chosen = request
                chosen.refinements.availability = [filter]
                #expect(facets.availability[filter] ?? 0 == library.names(chosen).count)
            }
            for filter in LibraryCompatibilityFilter.allCases {
                var chosen = request
                chosen.refinements.compatibility = [filter]
                #expect(facets.compatibility[filter] ?? 0 == library.names(chosen).count)
            }
            for filter in LibrarySourceFilter.allCases {
                var chosen = request
                chosen.refinements.sources = [filter]
                #expect(facets.sources[filter] ?? 0 == library.names(chosen).count)
            }
            var cleared = request
            cleared.refinements.availability = []
            #expect(facets.anyAvailability == library.names(cleared).count)
        }
    }

    @Test func hiddenGamesLeaveEveryScopeExceptHidden() {
        let library = Library()
        let cache = LibraryProjectionCache()
        func names(_ scope: LibraryScope, hidden: Set<String>) -> [String] {
            cache.projectedItems(
                applications: [], storeGames: library.games, installations: library.installations, hiddenKeys: hidden,
                request: LibraryProjectionRequest(scope: scope)
            ).map(\.name)
        }

        #expect(names(.all, hidden: ["Steam:1"]) == ["Beta", "Gamma", "Mac Game"])
        #expect(names(.source(.steam), hidden: ["Steam:1"]) == ["Beta"])
        #expect(names(.hidden, hidden: ["Steam:1"]) == ["Alpha"])

        let counts = cache.counts(
            applications: [], storeGames: library.games, installations: library.installations, hiddenKeys: ["Steam:1"], favorites: ["Steam:1", "Steam:2"]
        )
        #expect(counts[.all] == 3)
        #expect(counts[.hidden] == 1)
        #expect(counts[.favorites] == 1)
        #expect(counts[.installed] == 1)
        #expect(counts[.source(.steam)] == 1)
        #expect(counts[.source(.boreal)] == 0)

        #expect(names(.all, hidden: []).count == 4)
        #expect(names(.hidden, hidden: []).isEmpty)
    }

    @Test func columnHeadersRoundTripWithTheLibrarySort() {
        for sort in LibrarySort.allCases {
            for reversed in [false, true] {
                let comparator = LibraryColumnComparator(sort: sort, reversed: reversed)
                let library = Library()
                let expected = library.names(LibraryProjectionRequest(sort: sort, reversed: reversed))

                #expect(library.names(LibraryProjectionRequest(sort: comparator.sort, reversed: comparator.isReversed)) == expected)
                #expect(library.items.sorted(using: comparator).map(\.name) == expected)
            }
        }
    }

    private struct Library {
        let games: [StoreLibraryGame]
        let installations: [GameInstallation]
        let items: [LibraryItem]

        init() {
            games = [
                StoreLibraryGame(
                    provider: .steam, externalID: "1", name: "Alpha", playtimeMinutes: 10, lastPlayed: .now,
                    compatibility: CommunityCompatibility(source: .protonDB, tier: .gold, reportCount: 3, fetchedAt: .now)
                ),
                StoreLibraryGame(provider: .steam, externalID: "2", name: "Beta"),
                StoreLibraryGame(provider: .epic, externalID: "3", name: "Gamma", playtimeMinutes: 90),
                StoreLibraryGame(provider: .gog, externalID: "4", name: "Mac Game", supportsNativeMacOS: true),
            ]
            installations = games.filter { ["Alpha", "Gamma"].contains($0.name) }.map {
                GameInstallation(gameID: $0.id, location: .external(path: "/Games/\($0.name)"), platform: .windows)
            }
            items = LibraryProjector.makeItems(applications: [], storeGames: games, installations: installations)
        }

        func names(_ request: LibraryProjectionRequest) -> [String] {
            LibraryProjector.project(items, request: request).map(\.name)
        }
    }
}
