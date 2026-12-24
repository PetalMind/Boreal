import Foundation

/// The part of the library chosen in the sidebar. Refinements such as search,
/// availability or compatibility narrow a scope without replacing it.
nonisolated enum LibraryScope: RawRepresentable, Hashable, Sendable {
    case all, installed, favorites, hidden
    case source(LibrarySourceFilter)

    private static let sourcePrefix = "source:"

    init?(rawValue: String) {
        switch rawValue {
        case "all": self = .all
        case "installed": self = .installed
        case "favorites": self = .favorites
        case "hidden": self = .hidden
        default:
            guard rawValue.hasPrefix(Self.sourcePrefix),
                let source = LibrarySourceFilter(rawValue: String(rawValue.dropFirst(Self.sourcePrefix.count)))
            else { return nil }
            self = .source(source)
        }
    }

    var rawValue: String {
        switch self {
        case .all: "all"
        case .installed: "installed"
        case .favorites: "favorites"
        case .hidden: "hidden"
        case .source(let source): Self.sourcePrefix + source.rawValue
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .all: .Navigation.allGamesTitle
        case .installed: .Navigation.installedTitle
        case .favorites: .Navigation.favoritesTitle
        case .hidden: .Navigation.hiddenTitle
        case .source(let source): source.title
        }
    }

    /// Availability filters that can still change the result inside this scope.
    var availabilityFilters: [LibraryAvailabilityFilter] {
        switch self {
        case .installed: [.readyToPlay, .recent, .neverUsed, .needsAttention]
        case .all, .favorites, .hidden, .source: LibraryAvailabilityFilter.allCases
        }
    }

    func contains(_ item: LibraryItem, favorites: Set<String>) -> Bool {
        switch self {
        // Hidden games are separated before projection, so both lists are complete.
        case .all, .hidden: true
        case .installed: item.installed
        case .favorites: favorites.contains(item.favoriteKey)
        case .source(let source): item.source == source
        }
    }
}

/// Optional filters the user applies on top of the current scope.
nonisolated struct LibraryRefinements: Equatable, Sendable {
    var sources: Set<LibrarySourceFilter> = []
    var availability: Set<LibraryAvailabilityFilter> = []
    var compatibility: Set<LibraryCompatibilityFilter> = []
    var producer = ""

    var isEmpty: Bool {
        sources.isEmpty && availability.isEmpty && compatibility.isEmpty && producer.isEmpty
    }
}

/// Stores a set of filters as a comma-separated preference, the format used by earlier versions.
nonisolated struct LibraryFilterPreference<Value>: RawRepresentable, Equatable, Sendable
where Value: RawRepresentable & Hashable & Sendable, Value.RawValue == String {
    var values: Set<Value>

    init(_ values: Set<Value> = []) { self.values = values }

    init(rawValue: String) {
        values = Set(rawValue.split(separator: ",").compactMap { Value(rawValue: String($0)) })
    }

    var rawValue: String { values.map(\.rawValue).sorted().joined(separator: ",") }
}

/// Number of games each filter would show with every other filter still applied.
nonisolated struct LibraryFacets: Equatable, Sendable {
    var scopeTotal = 0
    var sources: [LibrarySourceFilter: Int] = [:]
    var availability: [LibraryAvailabilityFilter: Int] = [:]
    var anyAvailability = 0
    var compatibility: [LibraryCompatibilityFilter: Int] = [:]
}

/// Totals displayed next to sidebar rows.
nonisolated struct LibraryCounts: Equatable, Sendable {
    var all = 0
    var installed = 0
    var favorites = 0
    var hidden = 0
    var sources: [LibrarySourceFilter: Int] = [:]

    subscript(scope: LibraryScope) -> Int {
        switch scope {
        case .all: all
        case .installed: installed
        case .favorites: favorites
        case .hidden: hidden
        case .source(let source): sources[source] ?? 0
        }
    }
}
