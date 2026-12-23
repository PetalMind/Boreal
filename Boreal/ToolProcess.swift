import Darwin
import Foundation

/// Runs short-lived command-line tools and captures their output.
///
/// The pipe is drained while the tool runs. Waiting for the exit first can
/// deadlock: a tool that writes more than the pipe buffer (about 64 KB) blocks
/// until somebody reads, and never exits.
nonisolated enum ToolProcess {
    struct Output: Sendable {
        let exitCode: Int32
        let data: Data

        var text: String { String(decoding: data, as: UTF8.self) }
    }

    /// Blocks the calling thread until the tool exits.
    static func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        capturesStandardError: Bool = true
    ) throws -> Output {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = capturesStandardError ? pipe : FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Output(exitCode: process.terminationStatus, data: data)
    }

    /// Same as `run`, without occupying the caller's executor.
    static func runDetached(
        _ executable: URL,
        arguments: [String],
        capturesStandardError: Bool = true
    ) async throws -> Output {
        try await Task.detached(priority: .userInitiated) {
            try run(executable, arguments: arguments, capturesStandardError: capturesStandardError)
        }.value
    }
}

/// Archive tools shared by every mod manager.
nonisolated enum ArchiveTool {
    static func sevenZip() -> URL? {
        ["/opt/homebrew/bin/7z", "/opt/homebrew/bin/7zz", "/usr/local/bin/7z", "/usr/local/bin/7zz", "/usr/bin/7z"]
            .map(URL.init(fileURLWithPath:))
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func run(_ executable: URL, arguments: [String]) throws -> String {
        let output: ToolProcess.Output
        do {
            output = try ToolProcess.run(executable, arguments: arguments)
        } catch {
            throw ModManagerError.archiveToolFailed(error.localizedDescription)
        }
        guard output.exitCode == 0 else {
            throw ModManagerError.archiveToolFailed(output.text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return output.text
    }
}

/// The kind of file system entry at a path, without following a symbolic link.
///
/// `URL.resourceValues(forKeys:)` throws when nothing exists at the path, so it
/// cannot be used to ask whether an install destination is still free.
nonisolated enum FileEntryKind: Sendable, Equatable {
    case missing
    case regularFile
    case directory
    case symbolicLink
    case other

    static func inspect(_ url: URL) throws -> FileEntryKind {
        var information = stat()
        guard lstat(url.path, &information) == 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR { return .missing }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        switch information.st_mode & S_IFMT {
        case S_IFREG: return .regularFile
        case S_IFDIR: return .directory
        case S_IFLNK: return .symbolicLink
        default: return .other
        }
    }
}
