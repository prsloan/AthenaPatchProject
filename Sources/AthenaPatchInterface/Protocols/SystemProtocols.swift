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

    public func sha256Hex(at url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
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

public protocol ProcessRunning: Sendable {
    func run(executable: String, arguments: [String], environment: [String: String]) async -> ProcessResult
}

public struct SystemProcessRunner: ProcessRunning {
    public init() {}

    public func run(executable: String, arguments: [String], environment: [String: String]) async -> ProcessResult {
        await withCheckedContinuation { cont in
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
