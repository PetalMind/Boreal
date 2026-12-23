import Foundation

/// Carries a player's files from one Wine prefix to its replacement.
///
/// Only per-user data is copied. System folders, installed components and the
/// registry belong to the runtime that created the prefix.
nonisolated enum PrefixSaveMigrator {
    static let userDataFolders = [
        "Documents", "Saved Games", "AppData/Local", "AppData/LocalLow", "AppData/Roaming",
    ]
    /// Caches that are rebuilt and can be specific to a graphics backend.
    private static let skippedFolders: Set<String> = [
        "appdata/local/temp", "appdata/local/d3dscache", "appdata/local/crashdumps",
    ]

    /// Copies files that do not exist in the new prefix yet and returns how
    /// many were copied. Throws when any of them could not be copied: the
    /// caller must keep the old prefix in that case.
    @discardableResult
    static func migrate(
        from oldPrefix: URL,
        to newPrefix: URL,
        additionalRelativePaths: [String] = [],
        fileManager: FileManager = .default
    ) throws -> Int {
        var copied = 0
        for path in additionalRelativePaths {
            let components = path.split(separator: "/").map(String.init)
            guard components.count > 1, components[0].lowercased() == "drive_c", !components.contains("..") else { continue }
            let source = oldPrefix.appending(path: components.joined(separator: "/"))
            let target = newPrefix.appending(path: components.joined(separator: "/"))
            switch try FileEntryKind.inspect(source) {
            case .directory:
                copied += try merge(source, into: target, relativePath: path.lowercased(), fileManager: fileManager)
            case .regularFile where try FileEntryKind.inspect(target) == .missing:
                try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fileManager.copyItem(at: source, to: target)
                copied += 1
            default:
                continue
            }
        }
        let oldUsers = oldPrefix.appending(path: "drive_c/users", directoryHint: .isDirectory)
        guard fileManager.fileExists(atPath: oldUsers.path) else { return copied }
        for name in try fileManager.contentsOfDirectory(atPath: oldUsers.path).sorted() {
            let oldUser = oldUsers.appending(path: name, directoryHint: .isDirectory)
            guard try FileEntryKind.inspect(oldUser) == .directory else { continue }
            let newUser = newPrefix.appending(path: "drive_c/users", directoryHint: .isDirectory)
                .appending(path: userName(for: name, in: newPrefix, fileManager: fileManager), directoryHint: .isDirectory)
            for folder in userDataFolders {
                let source = oldUser.appending(path: folder, directoryHint: .isDirectory)
                // Wine can link "Documents" to the macOS folder. Its content is
                // not part of the prefix and survives without being copied.
                guard try FileEntryKind.inspect(source) == .directory else { continue }
                copied += try merge(
                    source, into: newUser.appending(path: folder, directoryHint: .isDirectory),
                    relativePath: folder.lowercased(), fileManager: fileManager
                )
            }
        }
        return copied
    }

    /// Runtimes name the Windows user differently ("crossover", the macOS
    /// account name, …). Maps a user of another prefix to the one used here.
    static func userName(for name: String, in prefix: URL, fileManager: FileManager = .default) -> String {
        let users = prefix.appending(path: "drive_c/users", directoryHint: .isDirectory)
        let existing = ((try? fileManager.contentsOfDirectory(atPath: users.path)) ?? []).filter {
            (try? FileEntryKind.inspect(users.appending(path: $0))) == .directory
        }
        if let match = existing.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { return match }
        let people = existing.filter { $0.caseInsensitiveCompare("Public") != .orderedSame && !$0.hasPrefix(".") }
        return people.count == 1 ? people[0] : name
    }

    private static func merge(
        _ source: URL, into destination: URL, relativePath: String, fileManager: FileManager
    ) throws -> Int {
        switch try FileEntryKind.inspect(destination) {
        case .missing:
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        case .directory:
            break
        case .symbolicLink:
            // Follow the new prefix's own folder link, for example to ~/Documents.
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: destination.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: destination.path])
            }
        case .regularFile, .other:
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: destination.path])
        }
        var copied = 0
        for name in try fileManager.contentsOfDirectory(atPath: source.path) {
            let child = source.appending(path: name)
            let target = destination.appending(path: name)
            let childPath = relativePath + "/" + name.lowercased()
            guard !skippedFolders.contains(childPath) else { continue }
            if try FileEntryKind.inspect(child) == .directory {
                copied += try merge(child, into: target, relativePath: childPath, fileManager: fileManager)
            } else if try FileEntryKind.inspect(target) == .missing {
                try fileManager.copyItem(at: child, to: target)
                copied += 1
            }
        }
        return copied
    }
}
