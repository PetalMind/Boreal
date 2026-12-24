import Foundation

// MARK: - Filters

nonisolated enum DiscoveryGenreFilter: Hashable, Sendable {
    case any
    case missing
    case named(String)
}

nonisolated enum DiscoveryCompatibilityFilter: Hashable, Sendable {
    case any
    /// Reported as excellent or good.
    case playable
    /// `.unknown` selects games without any report.
    case rating(AppleGamingWikiRating)
}

nonisolated enum DiscoveryStoreFilter: CaseIterable, Hashable, Sendable {
    case any
    case steam
    case other
}

nonisolated enum DiscoverySortOrder: CaseIterable, Hashable, Sendable {
    case recommended
    case nameAscending
    case nameDescending
}

// The immutable filter snapshot can be evaluated without blocking SwiftUI layout.
nonisolated struct DiscoveryFilters: Hashable, Sendable {
    var scope = DiscoveryScope.recommended
    /// One way to play within the Mac or Windows scope.
    var method = AppleGamingWikiPlatform.all
    var genre = DiscoveryGenreFilter.any
    var compatibility = DiscoveryCompatibilityFilter.any
    var storefront = DiscoveryStoreFilter.any
    var sortOrder = DiscoverySortOrder.recommended
    var hasCompatibilityReportOnly = false
    var query = ""

    /// The recommended page consists of picks and shelves, not of one list.
    var showsShowcase: Bool { scope == .recommended && query.isEmpty }

    var hasRefinements: Bool {
        method != .all || genre != .any || compatibility != .any || storefront != .any || hasCompatibilityReportOnly
    }

    /// The ways to play that the scope can be narrowed down to.
    var availableMethods: [AppleGamingWikiPlatform] {
        switch scope {
        case .recommended, .all: []
        case .mac: [.native, .rosetta2]
        case .windows: [.crossover, .wine, .parallels]
        }
    }

    /// The recommended page has nothing to refine, so returning to it starts over.
    mutating func select(_ scope: DiscoveryScope) {
        guard scope != .recommended else {
            self = DiscoveryFilters(query: query)
            return
        }
        self.scope = scope
        if !availableMethods.contains(method) { method = .all }
    }

    /// Refining the recommended page continues in the list of all games.
    mutating func refine(_ change: (inout DiscoveryFilters) -> Void) {
        change(&self)
        if scope == .recommended, hasRefinements { scope = .all }
    }

    mutating func clearRefinements() {
        self = DiscoveryFilters(scope: scope, sortOrder: sortOrder, query: query)
    }

    func project(_ catalog: AppleGamingWikiCatalog) -> DiscoveryProjection {
        var result = DiscoveryProjection()
        result.filters = self
        var genres = Set<String>()
        var entries: [(game: AppleGamingWikiGame, score: Int)] = []
        entries.reserveCapacity(catalog.games.count)
        for (index, game) in catalog.games.enumerated() {
            if index.isMultiple(of: 128), Task.isCancelled { return result }
            genres.formUnion(game.genres ?? [])
            if matches(game) {
                entries.append((game, sortOrder == .recommended ? recommendationScore(game) : 0))
            }
        }
        result.genres = genres.sorted()
        guard !Task.isCancelled else { return result }
        entries.sort { left, right in
            if sortOrder == .recommended {
                if left.score != right.score { return left.score > right.score }
                if (left.game.coverURL != nil) != (right.game.coverURL != nil) { return left.game.coverURL != nil }
            }
            let comparison = left.game.title.localizedStandardCompare(right.game.title)
            guard comparison != .orderedSame else { return left.game.id < right.game.id }
            return comparison == (sortOrder == .nameDescending ? .orderedDescending : .orderedAscending)
        }
        result.games = entries.map(\.game)
        return result
    }

    func matches(_ game: AppleGamingWikiGame) -> Bool {
        matchesScope(game)
            && matchesMethod(game)
            && (query.isEmpty || game.title.localizedCaseInsensitiveContains(query))
            && (!hasCompatibilityReportOnly || !reports(for: game).isEmpty)
            && matchesCompatibility(game)
            && matchesGenre(game)
            && matchesStorefront(game)
    }

    /// Community reports that belong to the current scope and way to play.
    func reports(for game: AppleGamingWikiGame) -> [AppleGamingWikiRatingEntry] {
        guard scope == .mac || scope == .windows else { return game.availableRatings }
        let methods = method == .all ? availableMethods : [method]
        return game.availableRatings.filter { entry in methods.contains { $0.reportTitle == entry.title } }
    }

    /// The best of these reports. The earlier way to play wins a tie.
    func bestReport(for game: AppleGamingWikiGame) -> AppleGamingWikiRatingEntry? {
        reports(for: game).min { $0.rating.rank < $1.rating.rank }
    }

    private func matchesScope(_ game: AppleGamingWikiGame) -> Bool {
        switch scope {
        case .recommended, .all: true
        case .mac: game.hasMacSupport
        case .windows: [game.crossover, game.wine, game.parallels].contains { $0 != .unknown && $0 != .notApplicable }
        }
    }

    private func matchesMethod(_ game: AppleGamingWikiGame) -> Bool {
        guard availableMethods.contains(method) else { return true }
        guard let report = game.rating(for: method) else { return false }
        return report != .unknown && report != .notApplicable
    }

    private func matchesCompatibility(_ game: AppleGamingWikiGame) -> Bool {
        switch compatibility {
        case .any: true
        case .playable: reports(for: game).contains { $0.rating.isPlayable }
        case .rating(.unknown): reports(for: game).isEmpty
        case .rating(let rating): reports(for: game).contains { $0.rating == rating }
        }
    }

    private func matchesGenre(_ game: AppleGamingWikiGame) -> Bool {
        switch genre {
        case .any: true
        case .missing: game.genres?.isEmpty != false
        case .named(let name): game.genres?.contains(name) == true
        }
    }

    private func matchesStorefront(_ game: AppleGamingWikiGame) -> Bool {
        switch storefront {
        case .any: true
        case .steam: game.steamAppID != nil
        case .other: game.steamAppID == nil
        }
    }

    private func recommendationScore(_ game: AppleGamingWikiGame) -> Int {
        guard let best = bestReport(for: game) else { return -AppleGamingWikiRating.unknown.rank }
        guard best.rating == .perfect else { return -best.rating.rank }
        // Earlier ways to play need less translation between the game and the Mac.
        let position = AppleGamingWikiPlatform.reported.firstIndex { $0.reportTitle == best.title } ?? 0
        return 100 - position * 5
    }
}

nonisolated extension AppleGamingWikiPlatform {
    static let reported: [Self] = [.native, .rosetta2, .crossover, .wine, .parallels]

    /// The name `AppleGamingWikiRatingEntry` uses for this way to play.
    var reportTitle: String? {
        switch self {
        case .all, .perfect: nil
        case .native: "Native"
        case .rosetta2: "Rosetta 2"
        case .crossover: "CrossOver"
        case .wine: "Wine"
        case .parallels: "Parallels"
        }
    }
}

nonisolated struct DiscoveryProjection: Sendable {
    var filters: DiscoveryFilters?
    var games: [AppleGamingWikiGame] = []
    var genres: [String] = []
}

nonisolated struct DiscoveryProjectionRequest: Hashable, Sendable {
    var revision: Int
    var filters: DiscoveryFilters
}

// MARK: - Recommended page

nonisolated struct DiscoveryShelf: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case native
        case windows
        case genre(String)
        case mac
    }

    let kind: Kind
    /// Opens the complete list behind the shelf.
    let filters: DiscoveryFilters
    let games: [AppleGamingWikiGame]

    var id: Kind { kind }
}

nonisolated struct DiscoveryGenreSummary: Identifiable, Hashable, Sendable {
    let name: String
    let count: Int
    let cover: AppleGamingWikiGame?

    var id: String { name }
}

nonisolated struct DiscoveryShowcase: Hashable, Sendable {
    var featured: [AppleGamingWikiGame] = []
    var shelves: [DiscoveryShelf] = []
    var genres: [DiscoveryGenreSummary] = []
}

/// Metadata that arrives while browsing changes the catalog constantly. The page
/// is only rebuilt for a new catalog, a new day or a changed library, so games
/// do not trade places under the pointer.
nonisolated struct DiscoveryShowcaseRequest: Hashable, Sendable {
    static let featuredCount = 5
    static let shelfLimit = 14
    static let shelfMinimum = 4
    static let genreShelfCount = 3

    /// Steam tags that describe a kind of game rather than a feature or mood.
    static let mainGenres = [
        "Action", "Adventure", "RPG", "Strategy", "Simulation", "Shooter", "Puzzle",
        "Platformer", "Racing", "Sports", "Horror", "Casual", "Indie"
    ]

    var day: Int
    var catalogDate: Date
    var steamOffset: Int?
    var ownedSteamIDs: Set<String>

    static func day(of date: Date, calendar: Calendar = .current) -> Int {
        calendar.ordinality(of: .day, in: .era, for: date) ?? 0
    }

    func build(from catalog: AppleGamingWikiCatalog) -> DiscoveryShowcase {
        var showcase = DiscoveryShowcase()
        let pool = dailyPool(of: catalog.games)
        guard !Task.isCancelled else { return showcase }

        // Wide artwork exists only for games known to Steam.
        let candidates = pool.filter { $0.steamAppID != nil && $0.bestRating.isPlayable }
        let excellent = candidates.filter { $0.bestRating == .perfect }
        let good = candidates.filter { $0.bestRating != .perfect }
        showcase.featured = Array((excellent + good).prefix(Self.featuredCount))

        var used = Set(showcase.featured.map(\.id))
        func addShelf(
            _ kind: DiscoveryShelf.Kind,
            _ filters: DiscoveryFilters,
            where isSuitable: @escaping (AppleGamingWikiGame) -> Bool = { _ in true }
        ) {
            let games = Array(
                pool.lazy.filter { !used.contains($0.id) && filters.matches($0) && isSuitable($0) }.prefix(Self.shelfLimit)
            )
            guard games.count >= Self.shelfMinimum else { return }
            used.formUnion(games.map(\.id))
            showcase.shelves.append(DiscoveryShelf(kind: kind, filters: filters, games: games))
        }

        addShelf(.native, DiscoveryFilters(scope: .mac, method: .native, compatibility: .playable))
        // A game with its own Mac version is no reason to use a Windows environment.
        addShelf(.windows, DiscoveryFilters(scope: .windows, compatibility: .playable)) { !$0.hasMacSupport }
        guard !Task.isCancelled else { return showcase }

        showcase.genres = genreSummaries(pool: pool, catalog: catalog)
        let genres = showcase.genres.map(\.name).sorted { dailyOrder($0) < dailyOrder($1) }
        for genre in genres {
            guard showcase.shelves.lazy.filter(\.isGenre).count < Self.genreShelfCount else { break }
            addShelf(.genre(genre), DiscoveryFilters(scope: .all, genre: .named(genre), compatibility: .playable))
        }
        // Without community reports, the Mac catalog of Steam still fills the page.
        if showcase.shelves.count < 2 { addShelf(.mac, DiscoveryFilters(scope: .mac)) }
        return showcase
    }

    /// Games the user does not own, in an order that changes every day.
    private func dailyPool(of games: [AppleGamingWikiGame]) -> [AppleGamingWikiGame] {
        var entries: [(game: AppleGamingWikiGame, order: UInt64)] = []
        entries.reserveCapacity(games.count)
        for game in games {
            if let steamAppID = game.steamAppID, ownedSteamIDs.contains(steamAppID) { continue }
            entries.append((game, dailyOrder(game.id)))
        }
        entries.sort { $0.order < $1.order }
        return entries.map(\.game)
    }

    private func genreSummaries(
        pool: [AppleGamingWikiGame],
        catalog: AppleGamingWikiCatalog
    ) -> [DiscoveryGenreSummary] {
        var counts: [String: Int] = [:]
        for game in catalog.games {
            for genre in Set(game.genres ?? []) { counts[genre, default: 0] += 1 }
        }
        var usedCovers = Set<String>()
        return Self.mainGenres.compactMap { name in
            guard let count = counts[name] else { return nil }
            let covers = pool.lazy.filter {
                $0.steamAppID != nil && $0.genres?.contains(name) == true && !usedCovers.contains($0.id)
            }
            let cover = covers.first { $0.bestRating.isPlayable } ?? covers.first
            if let cover { usedCovers.insert(cover.id) }
            return DiscoveryGenreSummary(name: name, count: count, cover: cover)
        }
    }

    /// FNV-1a with a final mix, so similar addresses do not stay neighbours.
    /// `Hasher` is seeded per launch and would reshuffle the page each time.
    private func dailyOrder(_ value: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in "\(day)|\(value)".utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        hash = (hash ^ (hash >> 33)) &* 0xff51_afd7_ed55_8ccd
        return hash ^ (hash >> 33)
    }
}

nonisolated private extension DiscoveryShelf {
    var isGenre: Bool {
        if case .genre = kind { return true }
        return false
    }
}
