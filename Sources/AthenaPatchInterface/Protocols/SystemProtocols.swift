// AthenaPatchInterface -- Core protocols enabling dependency injection and hermetic unit testing.
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation

// MARK: - Filesystem abstraction (ISP-segregated read/write seams)

public protocol FileSystemReading: Sendable {
    func fileExists(at url: URL) -> Bool
    func directoryExists(at url: URL) -> Bool
    func contentsOfDirectory(at url: URL) throws -> [URL]
    func readData(at url: URL) throws -> Data
    func sha256Hex(at url: URL) throws -> String
}

public protocol FileSystemWriting: Sendable {
    func createDirectory(at url: URL) throws
    func writeDataAtomically(_ data: Data, to url: URL) throws
    func copyItem(from src: URL, to dst: URL) throws
    func moveItem(from src: URL, to dst: URL) throws
    func removeItem(at url: URL) throws
}

public typealias FileSystemProtocol = FileSystemReading & FileSystemWriting

public struct LocalFileSystem: FileSystemProtocol {
    public init() {}

    public func fileExists(at url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
    }

    public func directoryExists(at url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    public func createDirectory(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    public func contentsOfDirectory(at url: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
    }

    public func readData(at url: URL) throws -> Data {
        try Data(contentsOf: url)
    }

    public func writeDataAtomically(_ data: Data, to url: URL) throws {
        let parent = url.deletingLastPathComponent()
        try createDirectory(at: parent)
        let tmp = parent.appendingPathComponent(".\(url.lastPathComponent).athena-tmp-\(UUID().uuidString)")
        try data.write(to: tmp, options: [])
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    public func copyItem(from src: URL, to dst: URL) throws {
        let parent = dst.deletingLastPathComponent()
        try createDirectory(at: parent)
        // Atomic install onto a new inode so running processes mapping an old DLL never SIGBUS.
        let tmp = parent.appendingPathComponent(".\(dst.lastPathComponent).athena-tmp-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: src, to: tmp)
        _ = try FileManager.default.replaceItemAt(dst, withItemAt: tmp)
    }

    public func moveItem(from src: URL, to dst: URL) throws {
        let parent = dst.deletingLastPathComponent()
        try createDirectory(at: parent)
        if FileManager.default.fileExists(atPath: dst.path) {
            _ = try FileManager.default.replaceItemAt(dst, withItemAt: src)
        } else {
            try FileManager.default.moveItem(at: src, to: dst)
        }
    }

    public func removeItem(at url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Hashes in 1 MiB chunks, so a multi-gigabyte runner archive never has to fit in memory.
    public func sha256Hex(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Subprocess abstraction

public struct ProcessResult: Equatable, Sendable {
    public let exitCode: Int32
    public let output: String

    public init(exitCode: Int32, output: String) {
        self.exitCode = exitCode
        self.output = output
    }
}

/// The one seam through which the library starts other programs, so tests can substitute a fake.
public protocol ProcessRunning: Sendable {
    /// Runs a program to completion and returns its exit code with stdout and stderr combined.
    ///
    /// - Parameter environment: Variables added on top of the current process environment.
    /// - Returns: Exit code `-1` with the error text as output when the program could not be started.
    func run(executable: String, arguments: [String], environment: [String: String]) async -> ProcessResult

    /// Starts a long-lived program and returns immediately. Its output is discarded.
    ///
    /// - Parameter environment: The complete environment for the new process. Unlike `run`, nothing
    ///   is inherited, so the caller can also remove variables.
    func launchDetached(
        executable: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: URL?
    ) throws
}

public struct SystemProcessRunner: ProcessRunning {
    public init() {}

    public func run(executable: String, arguments: [String], environment: [String: String]) async -> ProcessResult {
        await withCheckedContinuation { cont in
            // Waiting on a child blocks its thread. Do that on a Dispatch thread rather than one of
            // the few threads Swift concurrency shares between every task in the process.
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                var env = ProcessInfo.processInfo.environment
                for (k, v) in environment { env[k] = v }
                proc.environment = env

                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = pipe
                do {
                    try proc.run()
                    // Drain the pipe before waiting, or a chatty child fills it and never exits.
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    let text = String(decoding: data, as: UTF8.self)
                    cont.resume(returning: ProcessResult(exitCode: proc.terminationStatus, output: text))
                } catch {
                    cont.resume(returning: ProcessResult(exitCode: -1, output: error.localizedDescription))
                }
            }
        }
    }

    public func launchDetached(
        executable: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: URL?
    ) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = environment
        proc.currentDirectoryURL = currentDirectory
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    /// Whether any running process matches `pattern`, as reported by `pgrep`.
    ///
    /// The single implementation behind every "is Steam / the game / vPilot running?" check.
    /// Returns within a few milliseconds but does block, so GUIs should call it off the main thread.
    ///
    /// - Parameter fullCommandLine: `true` matches `pattern` as a regular expression against the whole
    ///   command line (`pgrep -f`). `false` requires the process name to equal `pattern` (`pgrep -x`).
    public static func isProcessRunning(matching pattern: String, fullCommandLine: Bool = true) -> Bool {
        guard !pattern.isEmpty else { return false }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        proc.arguments = [fullCommandLine ? "-f" : "-x", pattern]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }
}

// MARK: - Domain service protocols

public struct InstalledGame: Equatable, Sendable {
    public let steamAppId: UInt32
    public let name: String
    public let installDirectory: URL
    public let compatDataPrefix: URL?

    public init(steamAppId: UInt32, name: String, installDirectory: URL, compatDataPrefix: URL? = nil) {
        self.steamAppId = steamAppId
        self.name = name
        self.installDirectory = installDirectory
        self.compatDataPrefix = compatDataPrefix
    }
}

public protocol GameDiscovering: Sendable {
    func scanInstalledGames() throws -> [InstalledGame]
}

public protocol ProfileStoring: Sendable {
    func loadProfile(for appId: UInt32) throws -> GameProfile?
    func saveProfile(_ profile: GameProfile, headerComment: String?) throws
    func deleteProfile(for appId: UInt32) throws
    func profileURL(for appId: UInt32) -> URL
}

public enum FixStatus: Equatable, Sendable {
    case installed
    case partiallyInstalled(reason: String)
    case notInstalled
    case unowned
    case error(String)
}

public struct FixOperationResult: Equatable, Sendable {
    public let succeeded: Bool
    public let message: String

    public init(succeeded: Bool, message: String) {
        self.succeeded = succeeded
        self.message = message
    }
}

public protocol FixStrategy: Sendable {
    func status(for manifest: GameManifest, installation: InstalledGame) async -> FixStatus
    func install(manifest: GameManifest, installation: InstalledGame) async -> FixOperationResult
    func restore(manifest: GameManifest, installation: InstalledGame) async -> FixOperationResult
}
