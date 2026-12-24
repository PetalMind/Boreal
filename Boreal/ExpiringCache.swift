import Foundation

/// Remembers disk facts that views ask for many times while they draw. Entries
/// expire quickly, because other programs change the same files.
@MainActor
final class ExpiringCache<Key: Hashable, Value> {
    private let lifetime: TimeInterval
    private let limit: Int
    private var entries: [Key: (value: Value, expiresAt: Date)] = [:]

    init(lifetime: TimeInterval, limit: Int = 512) {
        self.lifetime = lifetime
        self.limit = limit
    }

    func value(for key: Key, now: Date = .now, make: () -> Value) -> Value {
        if let entry = entries[key], entry.expiresAt > now { return entry.value }
        let value = make()
        if entries.count >= limit { entries.removeAll() }
        entries[key] = (value, now.addingTimeInterval(lifetime))
        return value
    }
}
