import Foundation

/// Decodes an array element by element. One record a build can't read must not
/// discard every other record in the document.
nonisolated struct LossyArray<Element: Decodable>: Decodable {
    let elements: [Element]
    let droppedCount: Int

    private struct Skipped: Decodable { init(from decoder: Decoder) throws {} }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var values: [Element] = []
        var dropped = 0
        while !container.isAtEnd {
            do {
                values.append(try container.decode(Element.self))
            } catch {
                // A failed decode doesn't advance the container.
                _ = try container.decode(Skipped.self)
                dropped += 1
            }
        }
        elements = values
        droppedCount = dropped
    }
}

nonisolated struct LossyDictionary<Value: Decodable>: Decodable {
    let values: [String: Value]
    let droppedCount: Int

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        var result: [String: Value] = [:]
        var dropped = 0
        for key in container.allKeys {
            if let value = try? container.decode(Value.self, forKey: key) { result[key.stringValue] = value } else { dropped += 1 }
        }
        values = result
        droppedCount = dropped
    }
}

nonisolated enum DocumentQuarantine {
    /// Sets a copy of a document aside before Boreal writes over it. Returns
    /// nil when that failed; the original must not be overwritten then.
    static func preserve(_ url: URL, fileManager: FileManager = .default) -> URL? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(url.deletingPathExtension().lastPathComponent).unreadable-\(formatter.string(from: .now))-\(UUID().uuidString.prefix(4)).\(url.pathExtension)"
        let copy = url.deletingLastPathComponent().appending(path: name)
        return (try? fileManager.copyItem(at: url, to: copy)) == nil ? nil : copy
    }
}
