import Foundation

/// One value in a Wine prefix registry.
nonisolated struct WineRegistryValueID: Codable, Hashable, Sendable {
    let key: String
    let name: String

    static let retinaMode = Self(key: #"HKEY_CURRENT_USER\Software\Wine\Mac Driver"#, name: "RetinaMode")

    static func wineBus(_ name: String) -> Self {
        Self(key: #"HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\WineBus"#, name: name)
    }

    static func dllOverride(_ library: String) -> Self {
        Self(key: #"HKEY_CURRENT_USER\Software\Wine\DllOverrides"#, name: library)
    }
}

nonisolated enum WineRegistryData: Codable, Hashable, Sendable {
    case string(String)
    case dword(UInt32)
    /// A type Boreal never writes, kept in Wine's own notation so that a
    /// comparison with a Boreal value always fails.
    case other(String)
}

/// Writes a `.reg` file, so that one Wine process can apply every value.
nonisolated enum WineRegistryDocument {
    static func make(
        setting values: [WineRegistryValueID: WineRegistryData],
        deleting deletions: Set<WineRegistryValueID> = []
    ) -> String {
        let identifiers = Set(values.keys).union(deletions)
        var lines = ["REGEDIT4"]
        for key in Set(identifiers.map(\.key)).sorted() {
            lines += ["", "[\(key)]"]
            for identifier in identifiers.filter({ $0.key == key }).sorted(by: { $0.name < $1.name }) {
                let name = "\"\(escaped(identifier.name))\""
                switch values[identifier] {
                case .string(let value): lines.append("\(name)=\"\(escaped(value))\"")
                case .dword(let value): lines.append("\(name)=dword:\(hexadecimal(value))")
                case .other(let value): lines.append("\(name)=\(value)")
                case nil: lines.append("\(name)=-")
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func escaped(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func hexadecimal(_ value: UInt32) -> String {
        let digits = String(value, radix: 16)
        return String(repeating: "0", count: 8 - digits.count) + digits
    }
}

/// Reads single values straight from `user.reg` and `system.reg`. Wine writes
/// these files when a prefix goes idle, so they answer "is this already set?"
/// without starting Wine.
nonisolated struct WineRegistryFiles: Sendable {
    let prefixURL: URL

    func values(for identifiers: some Sequence<WineRegistryValueID>) -> [WineRegistryValueID: WineRegistryData] {
        var result: [WineRegistryValueID: WineRegistryData] = [:]
        let byHive = Dictionary(grouping: identifiers) { Self.location(of: $0.key)?.file }
        for (file, members) in byHive {
            guard let file,
                  let data = try? Data(contentsOf: prefixURL.appending(path: file), options: [.mappedIfSafe]) else { continue }
            let sections = Set(members.flatMap { Self.location(of: $0.key)?.sections ?? [] })
            let entries = Self.entries(in: data, sections: sections)
            for identifier in members {
                for section in Self.location(of: identifier.key)?.sections ?? [] {
                    if let value = entries[section]?[identifier.name.lowercased()] { result[identifier] = value }
                }
            }
        }
        return result
    }

    /// Whether the prefix reports the given Windows version, judged by the
    /// build number `winecfg /v` writes.
    func reports(windowsVersion: String) -> Bool {
        let build = WineRegistryValueID(
            key: #"HKEY_LOCAL_MACHINE\Software\Microsoft\Windows NT\CurrentVersion"#, name: "CurrentBuildNumber"
        )
        // A version stored here takes precedence over the build number.
        let override = WineRegistryValueID(key: #"HKEY_CURRENT_USER\Software\Wine"#, name: "Version")
        let stored = values(for: [build, override])
        guard stored[override] == nil || stored[override] == .string(windowsVersion),
              case .string(let text) = stored[build], let number = Int(text) else { return false }
        return switch windowsVersion {
        case "win11": number >= 22_000
        case "win10": (10_240..<22_000).contains(number)
        case "win81": number == 9_600
        case "win8": number == 9_200
        case "win7": number == 7_601
        case "winxp": number == 2_600 || number == 3_790
        default: false
        }
    }

    private static func location(of key: String) -> (file: String, sections: [String])? {
        let parts = key.split(separator: "\\", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let path = parts[1].lowercased()
        switch parts[0] {
        case "HKEY_CURRENT_USER": return ("user.reg", [path])
        case "HKEY_LOCAL_MACHINE":
            // Current Wine stores CurrentControlSet as a link to ControlSet001.
            let linked = path.replacingOccurrences(of: #"system\currentcontrolset\"#, with: #"system\controlset001\"#)
            return ("system.reg", linked == path ? [path] : [path, linked])
        default: return nil
        }
    }

    /// Collects the values of the requested sections. `system.reg` has tens of
    /// thousands of lines, so only matching sections are turned into text.
    private static func entries(in data: Data, sections: Set<String>) -> [String: [String: WineRegistryData]] {
        var result: [String: [String: WineRegistryData]] = [:]
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            let newline = UInt8(ascii: "\n")
            var current: String?
            var lineStart = 0
            while lineStart < bytes.count {
                var lineEnd = lineStart
                while lineEnd < bytes.count, bytes[lineEnd] != newline { lineEnd += 1 }
                defer { lineStart = lineEnd + 1 }
                guard lineEnd > lineStart else { continue }
                if bytes[lineStart] == UInt8(ascii: "[") {
                    let line = String(decoding: bytes[lineStart..<lineEnd], as: UTF8.self)
                    let name = line.dropFirst().prefix { $0 != "]" }
                        .replacingOccurrences(of: #"\\"#, with: #"\"#).lowercased()
                    current = sections.contains(name) ? name : nil
                } else if let section = current, bytes[lineStart] == UInt8(ascii: "\"") {
                    let line = String(decoding: bytes[lineStart..<lineEnd], as: UTF8.self)
                    if let (name, value) = entry(line) { result[section, default: [:]][name.lowercased()] = value }
                }
            }
        }
        return result
    }

    private static func entry(_ line: String) -> (String, WineRegistryData)? {
        guard let (name, rest) = quoted(line[...]), rest.first == "=" else { return nil }
        let value = rest.dropFirst()
        if let (text, remainder) = quoted(value), remainder.trimmingCharacters(in: .whitespaces).isEmpty {
            return (name, .string(text))
        }
        if value.hasPrefix("dword:"), let number = UInt32(value.dropFirst(6).trimmingCharacters(in: .whitespaces), radix: 16) {
            return (name, .dword(number))
        }
        return (name, .other(String(value)))
    }

    private static func quoted(_ text: Substring) -> (String, Substring)? {
        guard text.first == "\"" else { return nil }
        var result = ""
        var index = text.index(after: text.startIndex)
        while index < text.endIndex {
            let character = text[index]
            index = text.index(after: index)
            if character == "\"" { return (result, text[index...]) }
            if character == "\\", index < text.endIndex {
                result.append(text[index])
                index = text.index(after: index)
            } else {
                result.append(character)
            }
        }
        return nil
    }
}

/// What Boreal last wrote to a prefix registry. It is trusted only together
/// with the registry files: the record alone would miss a change made by
/// something else, and the files alone can lag behind a prefix that has not
/// gone idle yet.
nonisolated struct WineRegistryRecord: Codable, Equatable, Sendable {
    private static let fileName = ".boreal-registry.json"

    var runtime: String
    var windowsVersion: String
    var values: [WineRegistryValueID: WineRegistryData]

    static func load(from prefixURL: URL) -> Self? {
        guard let data = try? Data(contentsOf: prefixURL.appending(path: fileName)) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func save(to prefixURL: URL) {
        // Without a record the next launch applies everything again.
        guard let data = try? JSONEncoder().encode(self) else { return Self.discard(in: prefixURL) }
        do { try data.write(to: prefixURL.appending(path: Self.fileName), options: .atomic) } catch { Self.discard(in: prefixURL) }
    }

    static func discard(in prefixURL: URL) {
        try? FileManager.default.removeItem(at: prefixURL.appending(path: fileName))
    }
}
