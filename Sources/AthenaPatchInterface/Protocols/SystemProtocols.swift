// AthenaPatchInterface -- Core protocols enabling dependency injection and hermetic unit testing.
// Every service reaches the disk, the network, and other programs only through these seams, so a
// test (or a tool embedding the library) can substitute any of them.
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation

// MARK: - Filesystem abstraction (ISP-segregated read/write seams)

/// Read-only filesystem access. Services that only inspect state depend on this alone, which makes
/// it obvious from a type's initializer that it cannot modify anything.
public protocol FileSystemReading: Sendable {
    /// `true` only for a regular file. A directory at `url` returns `false`.
    func fileExists(at url: URL) -> Bool
    /// `true` only for a directory (following symlinks). A regular file at `url` returns `false`.
    func directoryExists(at url: URL) -> Bool
    /// The immediate children of a directory, in no particular order.
    func contentsOfDirectory(at url: URL) throws -> [URL]
    func readData(at url: URL) throws -> Data
    /// Lowercase hexadecimal SHA-256 of the file's contents.
    func sha256Hex(at url: URL) throws -> String
}

/// Filesystem mutations. Every write that replaces an existing file is atomic, because the files
/// involved (game DLLs, Steam's config, `.env` profiles) may be open in another process.
public protocol FileSystemWriting: Sendable {
    /// Creates the directory and any missing parents. Succeeds if it already exists.
    func createDirectory(at url: URL) throws
    /// Writes to a temporary sibling and renames it into place, creating parent directories as needed.
    func writeDataAtomically(_ data: Data, to url: URL) throws
    /// Copies `src` onto `dst`, replacing `dst` atomically if it exists.
    func copyItem(from src: URL, to dst: URL) throws
    /// Moves `src` to `dst`, replacing `dst` if it exists.
    func moveItem(from src: URL, to dst: URL) throws
    /// Deletes the item. Succeeds if nothing is there.
    func removeItem(at url: URL) throws
}

public typealias FileSystemProtocol = FileSystemReading & FileSystemWriting

/// The real filesystem, via `FileManager`.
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
        do {
            try data.write(to: tmp, options: [])
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }

    public func copyItem(from src: URL, to dst: URL) throws {
        let parent = dst.deletingLastPathComponent()
        try createDirectory(at: parent)
        // Atomic install onto a new inode so running processes mapping an old DLL never SIGBUS.
        let tmp = parent.appendingPathComponent(".\(dst.lastPathComponent).athena-tmp-\(UUID().uuidString)")
        do {
            try FileManager.default.copyItem(at: src, to: tmp)
            _ = try FileManager.default.replaceItemAt(dst, withItemAt: tmp)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }

    private func entryExistsIncludingBrokenSymlink(at url: URL) -> Bool {
        #if canImport(Darwin)
        var st = stat()
        return lstat(url.path, &st) == 0
        #else
        return FileManager.default.fileExists(atPath: url.path)
            || (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
        #endif
    }

    public func moveItem(from src: URL, to dst: URL) throws {
        let parent = dst.deletingLastPathComponent()
        try createDirectory(at: parent)
        if entryExistsIncludingBrokenSymlink(at: dst) {
            if !FileManager.default.fileExists(atPath: dst.path) {
                // `replaceItemAt` can fail when `dst` is a dangling symlink; remove it first.
                try FileManager.default.removeItem(at: dst)
                try FileManager.default.moveItem(at: src, to: dst)
            } else {
                _ = try FileManager.default.replaceItemAt(dst, withItemAt: src)
            }
        } else {
            try FileManager.default.moveItem(at: src, to: dst)
        }
    }

    public func removeItem(at url: URL) throws {
        guard entryExistsIncludingBrokenSymlink(at: url) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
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

// MARK: - Volume free space

/// Free space on the volume that holds a path, for checking a large install will fit before it starts.
public struct VolumeSpace: Equatable, Sendable {
    public let availableBytes: Int64
    /// The same for any two paths on one volume, so a caller can add up what it needs per volume.
    public let volumeIdentifier: String

    public init(availableBytes: Int64, volumeIdentifier: String) {
        self.availableBytes = availableBytes
        self.volumeIdentifier = volumeIdentifier
    }
}

extension LocalFileSystem {
    /// Free space on the volume holding `url`, or `nil` when it cannot be determined.
    /// `url` need not exist yet: the nearest existing parent is asked instead.
    public static func volumeSpace(containing url: URL) -> VolumeSpace? {
        var probe = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: probe.path), probe.path != "/" {
            probe = probe.deletingLastPathComponent()
        }
        guard let values = try? probe.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeUUIDStringKey,
            .volumeURLKey,
        ]) else {
            return nil
        }
        // "Important usage" counts space macOS can purge on demand. Volumes that are not APFS report 0 for it.
        let available: Int64
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            available = important
        } else if let plain = values.volumeAvailableCapacity {
            available = Int64(plain)
        } else {
            return nil
        }
        let identifier = values.volumeUUIDString ?? values.volume?.path ?? probe.path
        return VolumeSpace(availableBytes: available, volumeIdentifier: identifier)
    }
}

// MARK: - Subprocess abstraction

/// What a finished child process returned.
public struct ProcessResult: Equatable, Sendable {
    public let exitCode: Int32
    /// Standard output and standard error, interleaved as the process wrote them.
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
    ///
    /// Cancelling the calling task should stop the program. The result is then whatever a
    /// terminated program reports, so a caller that supports cancellation checks `Task.isCancelled`
    /// before reading a non-zero exit code as a failure.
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

/// Runs real programs with `Foundation.Process`.
public struct SystemProcessRunner: ProcessRunning {
    public init() {}

    public func run(executable: String, arguments: [String], environment: [String: String]) async -> ProcessResult {
        let child = CancellableChild()
        return await withTaskCancellationHandler {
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
                        guard try child.launch(proc) else {
                            cont.resume(returning: ProcessResult(exitCode: -1, output: "Cancelled before the program was started."))
                            return
                        }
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
        } onCancel: {
            child.cancel()
        }
    }

    /// Ties one child process to the task waiting on it, so cancelling the task terminates the child.
    /// The lock covers the gap between "cancelled" and "launched": `Process.terminate()` raises an
    /// Objective-C exception when called before `run()`.
    private final class CancellableChild: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var isCancelled = false

        /// Starts `proc` unless the task was already cancelled. Returns `false` in that case.
        func launch(_ proc: Process) throws -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if isCancelled { return false }
            try proc.run()
            process = proc
            return true
        }

        func cancel() {
            lock.lock()
            defer { lock.unlock() }
            isCancelled = true
            if let process, process.isRunning {
                process.terminate()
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
        proc.arguments = [fullCommandLine ? "-f" : "-x", "--", pattern]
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

/// One game found in a Steam library on this Mac.
public struct InstalledGame: Equatable, Sendable {
    public let steamAppId: UInt32
    /// The name Steam records in the game's `appmanifest_<id>.acf`.
    public let name: String
    /// `steamapps/common/<installdir>`, where the game's own files live.
    public let installDirectory: URL
    /// The game's Wine prefix (`steamapps/compatdata/<id>/pfx`), or `nil` until Steam has created
    /// it by launching the game once. Settings files inside the prefix cannot be managed before then.
    public let compatDataPrefix: URL?

    public init(steamAppId: UInt32, name: String, installDirectory: URL, compatDataPrefix: URL? = nil) {
        self.steamAppId = steamAppId
        self.name = name
        self.installDirectory = installDirectory
        self.compatDataPrefix = compatDataPrefix
    }
}

/// Finds the games installed on this Mac. `SteamLibraryScanner` is the shipped implementation; a
/// tool for another launcher would provide its own.
public protocol GameDiscovering: Sendable {
    func scanInstalledGames() throws -> [InstalledGame]
}

/// Persistence for per-game `.env` runtime profiles, keyed by Steam AppID.
public protocol ProfileStoring: Sendable {
    /// The saved profile, or `nil` when the game has none yet.
    func loadProfile(for appId: UInt32) throws -> GameProfile?
    /// Replaces the saved profile atomically.
    /// - Parameter headerComment: First comment line of the file. `nil` uses a standard "Managed by" line.
    func saveProfile(_ profile: GameProfile, headerComment: String?) throws
    /// Deletes the saved profile. Succeeds if there is none.
    func deleteProfile(for appId: UInt32) throws
    /// Where the profile for `appId` is (or would be) stored. The file need not exist.
    func profileURL(for appId: UInt32) -> URL
}

/// Whether a game's fix files are in place, as reported by its `FixStrategy`.
public enum FixStatus: Equatable, Sendable {
    /// Every payload is deployed and matches its source.
    case installed
    /// Some payloads are deployed and some are not, or a deployed file differs from its source.
    case partiallyInstalled(reason: String)
    /// The game is installed but nothing has been deployed.
    case notInstalled
    /// The game is in the catalog but not installed on this Mac.
    case unowned
    /// The status could not be determined. The message is suitable for showing to the user.
    case error(String)
}

/// Outcome of an operation that changes files. Operations report an expected failure (a missing
/// payload, the game still running) here rather than by throwing, so `message` is always worth showing.
public struct FixOperationResult: Equatable, Sendable {
    public let succeeded: Bool
    /// A sentence describing what happened, written for the end user.
    public let message: String
    /// Non-fatal follow-up actions the user still needs to complete (for example, closing Steam
    /// so Launch Options can be written, or updating NotProton before plugins can load).
    public let warnings: [String]

    public init(succeeded: Bool, message: String, warnings: [String] = []) {
        self.succeeded = succeeded
        self.message = message
        self.warnings = warnings
    }
}

/// One way of installing a game's fix. A manifest names its strategy in `strategy`, and
/// `InstallCoordinator` dispatches to the matching implementation.
///
/// Implementations must be idempotent (installing twice equals installing once) and reversible
/// (`restore` returns the game's files to stock).
public protocol FixStrategy: Sendable {
    /// Inspects the game without changing anything.
    func status(for manifest: GameManifest, installation: InstalledGame) async -> FixStatus
    /// Deploys or repairs the fix, keeping whatever is needed to undo it.
    func install(manifest: GameManifest, installation: InstalledGame) async -> FixOperationResult
    /// Removes the fix and puts back the files it replaced.
    func restore(manifest: GameManifest, installation: InstalledGame) async -> FixOperationResult
}
