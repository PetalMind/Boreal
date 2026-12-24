import Foundation

enum ModLibraryFilter: CaseIterable, Hashable {
    case all, enabled, disabled, conflicts
}

enum ModLibrarySort: CaseIterable, Hashable {
    case priority, name, recentlyInstalled
}

/// Search, filters and order chosen above the mod list.
struct ModLibraryQuery: Equatable {
    var text = ""
    var filter: ModLibraryFilter = .all
    var contentType: ModContentType?
    var sort: ModLibrarySort = .priority
}

/// A profile with everything the interface derives from it. Conflicts, validation and pending
/// changes read every file of every mod, so they are worked out once per profile change.
struct ModLibrarySnapshot {
    let state: ModGameState
    let validation: ModValidationReport
    let pendingChanges: Bool
    let conflictFileCount: Int
    private let conflictsByMod: [UUID: [ModConflict]]

    init(state: ModGameState) {
        self.state = state
        validation = state.validation
        pendingChanges = state.pendingChanges
        let conflicts = state.conflicts
        conflictFileCount = conflicts.count
        var conflictsByMod: [UUID: [ModConflict]] = [:]
        for conflict in conflicts {
            for id in Set(conflict.modIDs) { conflictsByMod[id, default: []].append(conflict) }
        }
        self.conflictsByMod = conflictsByMod
    }

    var conflictedModCount: Int { state.mods.filter { conflictsByMod[$0.id] != nil }.count }

    /// Content types present in the profile.
    var contentTypes: [ModContentType] {
        let present = Set(state.mods.map(\.contentType))
        return ModContentType.allCases.filter(present.contains)
    }

    func conflicts(of modID: UUID) -> [ModConflict] { conflictsByMod[modID] ?? [] }

    /// Only The Witcher 3 lets Boreal change mods that were not installed by it.
    func canChange(_ mod: InstalledMod) -> Bool {
        !mod.isExternallyDetected || state.adapter == .witcher3
    }

    func mods(matching query: ModLibraryQuery) -> [InstalledMod] {
        let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let mods = state.mods.filter { mod in
            matches(mod, query.filter)
                && (query.contentType == nil || mod.contentType == query.contentType)
                && (text.isEmpty || matches(mod, text: text))
        }
        switch query.sort {
        case .priority:
            return mods.sorted { $0.priority < $1.priority }
        case .name:
            return mods.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .recentlyInstalled:
            return mods.sorted { $0.installedAt > $1.installedAt }
        }
    }

    /// Mods the filter would leave, with the rest of the query unchanged.
    func count(of filter: ModLibraryFilter, in query: ModLibraryQuery) -> Int {
        var query = query
        query.filter = filter
        return mods(matching: query).count
    }

    private func matches(_ mod: InstalledMod, _ filter: ModLibraryFilter) -> Bool {
        switch filter {
        case .all: true
        case .enabled: mod.enabled
        case .disabled: !mod.enabled
        case .conflicts: conflictsByMod[mod.id] != nil
        }
    }

    private func matches(_ mod: InstalledMod, text: String) -> Bool {
        [
            mod.name,
            mod.contentType.displayName,
            String(localized: mod.contentType.localizedTitle),
            mod.deployStrategy.displayName,
            mod.version ?? "",
        ].contains { $0.localizedCaseInsensitiveContains(text) }
    }
}

/// Keeps the snapshot while only the interface changes, for example during a search.
final class ModLibrarySnapshotCache {
    private var latest: ModLibrarySnapshot?

    func snapshot(of state: ModGameState) -> ModLibrarySnapshot {
        if let latest, latest.state == state { return latest }
        let snapshot = ModLibrarySnapshot(state: state)
        latest = snapshot
        return snapshot
    }
}

/// A change of priority in terms of the whole profile, not of the rows on screen.
struct ModPriorityMove: Equatable {
    let offsets: IndexSet
    let destination: Int

    /// Rows dropped at `visibleDestination` of a list that may be filtered.
    init?(moving ids: Set<UUID>, to visibleDestination: Int, among visibleMods: [InstalledMod], in snapshot: ModLibrarySnapshot) {
        let ordered = snapshot.state.mods.sorted { $0.priority < $1.priority }
        guard !ids.isEmpty,
              ids.isSubset(of: visibleMods.map(\.id)),
              (0...visibleMods.count).contains(visibleDestination) else { return nil }
        let offsets = IndexSet(ordered.indices.filter { ids.contains(ordered[$0].id) })
        guard offsets.count == ids.count, offsets.allSatisfy({ snapshot.canChange(ordered[$0]) }) else { return nil }

        let destination: Int
        if visibleDestination < visibleMods.count {
            guard let index = ordered.firstIndex(where: { $0.id == visibleMods[visibleDestination].id }) else { return nil }
            destination = index
        } else {
            guard let last = visibleMods.last, let index = ordered.firstIndex(where: { $0.id == last.id }) else { return nil }
            destination = index + 1
        }
        self.offsets = offsets
        self.destination = destination
    }

    enum Step { case up, down, first, last }

    /// `nil` when the mod is already there or may not be moved.
    init?(_ step: Step, for mod: InstalledMod, in snapshot: ModLibrarySnapshot) {
        let ordered = snapshot.state.mods.sorted { $0.priority < $1.priority }
        guard snapshot.canChange(mod), let index = ordered.firstIndex(where: { $0.id == mod.id }) else { return nil }
        let isFirst = index == ordered.startIndex, isLast = index == ordered.endIndex - 1
        switch step {
        case .up where !isFirst: destination = index - 1
        case .down where !isLast: destination = index + 2
        case .first where !isFirst: destination = 0
        case .last where !isLast: destination = ordered.count
        default: return nil
        }
        offsets = IndexSet(integer: index)
    }
}

extension ModDeploymentHealth {
    /// Anything other than changes that simply wait to be deployed.
    var hasProblems: Bool {
        !externalChanges.isEmpty || !pluginsSynchronized || !vanillaFilesProtected || validation.isBlocking
    }
}

/// Whether the files in the game match the profile.
enum ModDeploymentStatus: Equatable {
    case checking, problem, pending, empty, current(Date)

    init(snapshot: ModLibrarySnapshot, health: ModDeploymentHealth?) {
        if health?.hasProblems == true {
            self = .problem
        } else if snapshot.pendingChanges {
            self = .pending
        } else if health == nil {
            self = .checking
        } else if let date = snapshot.state.deployment.deployedAt {
            self = .current(date)
        } else {
            self = .empty
        }
    }
}
