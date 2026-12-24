import Foundation

/// Connects the list's sortable headers with the library sort shared by both layouts.
nonisolated struct LibraryColumnComparator: SortComparator, Hashable, Sendable {
    enum Column: Hashable, Sendable {
        case name, status, compatibility, lastUsed, playtime, rating, size
    }

    let column: Column
    var order: SortOrder

    /// The first click on a header shows names from A and every other value from its highest.
    init(_ column: Column) {
        self.column = column
        order = column == .name ? .forward : .reverse
    }

    init(sort: LibrarySort, reversed: Bool) {
        switch sort {
        case .nameAscending: self.init(.name)
        case .nameDescending:
            self.init(.name)
            order = .reverse
        case .lastUsed: self.init(.lastUsed)
        case .playtime: self.init(.playtime)
        case .rating: self.init(.rating)
        case .size: self.init(.size)
        case .compatibility: self.init(.compatibility)
        case .installedFirst: self.init(.status)
        }
        if reversed { order = order == .forward ? .reverse : .forward }
    }

    var sort: LibrarySort {
        switch column {
        case .name: order == .forward ? .nameAscending : .nameDescending
        case .status: .installedFirst
        case .compatibility: .compatibility
        case .lastUsed: .lastUsed
        case .playtime: .playtime
        case .rating: .rating
        case .size: .size
        }
    }

    var isReversed: Bool { column != .name && order == .forward }

    func compare(_ lhs: LibraryItem, _ rhs: LibraryItem) -> ComparisonResult {
        if LibraryProjector.ordered(lhs, before: rhs, by: sort, reversed: isReversed) { return .orderedAscending }
        if LibraryProjector.ordered(rhs, before: lhs, by: sort, reversed: isReversed) { return .orderedDescending }
        return .orderedSame
    }
}
