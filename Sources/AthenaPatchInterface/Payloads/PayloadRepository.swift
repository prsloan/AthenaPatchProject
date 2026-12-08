// AthenaPatchInterface -- On-demand SHA-256 verified payload downloader & update checker.
// Resolves payloads from local developer `runtime/build/` first, then cached verified downloads in
// `~/Library/Application Support/AthenaPatch/payloads/` so end users never need a local compiler.
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation

public protocol HTTPFetching: Sendable {
    func fetchData(from url: URL) async throws -> Data
}

public struct URLSessionHTTPFetcher: HTTPFetching {
    public init() {}

    public func fetchData(from url: URL) async throws -> Data {
        var req = URLRequest(url: url)
        req.setValue("\(AthenaIdentity.cliName)/\(AthenaIdentity.version)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw PayloadRepositoryError.httpStatus(statusCode: http.statusCode, url: url.absoluteString)
        }
        return data
    }
}

public struct PayloadArtifact: Codable, Equatable, Sendable {
    public let fileName: String
    public let url: String
    public let sha256: String
    public let sizeBytes: Int?

    public init(fileName: String, url: String, sha256: String, sizeBytes: Int? = nil) {
        self.fileName = fileName
        self.url = url
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
    }
}

public struct PayloadIndex: Codable, Equatable, Sendable {
    public let version: String
    public let releaseTag: String
    public let generatedAt: String?
    public let artifacts: [String: PayloadArtifact]

    public init(
        version: String,
        releaseTag: String,
        generatedAt: String? = nil,
        artifacts: [String: PayloadArtifact]
    ) {
        self.version = version
        self.releaseTag = releaseTag
        self.generatedAt = generatedAt
        self.artifacts = artifacts
    }
}

public struct PayloadSyncItem: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Equatable, Sendable {
        case downloaded
        case alreadyUpToDate
        case missingFromIndex
    }

    public let fileName: String
    public let action: Action
    public let sha256Prefix: String?
    public let localPath: String?

    public init(fileName: String, action: Action, sha256Prefix: String? = nil, localPath: String? = nil) {
        self.fileName = fileName
        self.action = action
        self.sha256Prefix = sha256Prefix
        self.localPath = localPath
    }
}

public struct AvailableUpdateItem: Codable, Equatable, Sendable {
    public let targetId: String
    public let targetTitle: String
    public let fileName: String
    public let installedSha256Prefix: String?
    public let latestSha256Prefix: String
    public let releaseTag: String

    public init(
        targetId: String,
        targetTitle: String,
        fileName: String,
        installedSha256Prefix: String?,
        latestSha256Prefix: String,
        releaseTag: String
    ) {
        self.targetId = targetId
        self.targetTitle = targetTitle
        self.fileName = fileName
        self.installedSha256Prefix = installedSha256Prefix
        self.latestSha256Prefix = latestSha256Prefix
        self.releaseTag = releaseTag
    }
}

public struct UpdateCheckReport: Codable, Equatable, Sendable {
    public let checkedAt: String
    public let releaseTag: String
    public let releaseVersion: String
    public let updates: [AvailableUpdateItem]

    public var hasUpdates: Bool { !updates.isEmpty }

    public init(checkedAt: String, releaseTag: String, releaseVersion: String, updates: [AvailableUpdateItem]) {
        self.checkedAt = checkedAt
        self.releaseTag = releaseTag
        self.releaseVersion = releaseVersion
        self.updates = updates
    }
}

public enum PayloadRepositoryError: Error, Equatable, Sendable, LocalizedError {
    case httpStatus(statusCode: Int, url: String)
    case invalidDownloadURL(String)
    case artifactNotFound(String)
    case checksumMismatch(fileName: String, expected: String, actual: String)

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code, let url):
            return "Download failed with HTTP \(code) for \(url)."
        case .invalidDownloadURL(let raw):
            return "Invalid artifact download URL '\(raw)'."
        case .artifactNotFound(let name):
            return "Payload '\(name)' was not listed in the release payloads-manifest.json."
        case .checksumMismatch(let name, let expected, let actual):
            return "SHA-256 verification failed for '\(name)': expected \(expected.prefix(12)), got \(actual.prefix(12)). Download rejected."
        }
    }
}

/// Manages local-build + cached remote payload resolution, SHA-256 verified downloads, and update checks.
public struct PayloadRepository: Sendable {
    public let localBuildDirectory: URL?
    public let cacheDirectory: URL
    public let indexURL: URL
    private let fs: FileSystemProtocol
    private let http: HTTPFetching

    public init(
        localBuildDirectory: URL? = nil,
        cacheDirectory: URL = AthenaIdentity.payloadsDirectory(),
        indexURL: URL = PayloadRepository.defaultIndexURL(),
        fs: FileSystemProtocol = LocalFileSystem(),
        http: HTTPFetching = URLSessionHTTPFetcher()
    ) {
        self.localBuildDirectory = localBuildDirectory
        self.cacheDirectory = cacheDirectory
        self.indexURL = indexURL
        self.fs = fs
        self.http = http
    }

    public static func defaultIndexURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = environment["ATHENA_PATCH_RELEASE_URL"],
           !override.isEmpty,
           let url = URL(string: override) {
            return url
        }
        return AthenaIdentity.payloadIndexURL
    }

    /// Resolves a payload binary by name: prefers a local developer build (`runtime/build/<name>`)
    /// when present, falling back to the verified cache (`~/Library/Application Support/AthenaPatch/payloads/<name>`).
    public func resolvePayload(named fileName: String) -> URL? {
        if let localDir = localBuildDirectory {
            let localURL = localDir.appendingPathComponent(fileName)
            if fs.fileExists(at: localURL) { return localURL }
        }
        let cachedURL = cacheDirectory.appendingPathComponent(fileName)
        if fs.fileExists(at: cachedURL) { return cachedURL }
        return nil
    }

    public func fetchIndex() async throws -> PayloadIndex {
        let data = try await http.fetchData(from: indexURL)
        return try JSONDecoder().decode(PayloadIndex.self, from: data)
    }

    /// Downloads `fileName` listed in `index`, verifies its SHA-256 BEFORE touching disk,
    /// and writes it atomically into `cacheDirectory`.
    @discardableResult
    public func downloadPayload(named fileName: String, from index: PayloadIndex) async throws -> URL {
        guard let artifact = index.artifacts[fileName] else {
            throw PayloadRepositoryError.artifactNotFound(fileName)
        }
        guard let url = URL(string: artifact.url) else {
            throw PayloadRepositoryError.invalidDownloadURL(artifact.url)
        }

        let data = try await http.fetchData(from: url)
        let actualHash = Self.sha256Hex(of: data).lowercased()
        let expectedHash = artifact.sha256.lowercased()
        guard actualHash == expectedHash else {
            throw PayloadRepositoryError.checksumMismatch(
                fileName: fileName,
                expected: expectedHash,
                actual: actualHash
            )
        }

        let destination = cacheDirectory.appendingPathComponent(fileName)
        try fs.writeDataAtomically(data, to: destination)
        return destination
    }

    /// Ensures every requested payload filename is present and up-to-date in `cacheDirectory`.
    public func syncPayloads(names: [String]) async throws -> [PayloadSyncItem] {
        let index = try await fetchIndex()
        var results: [PayloadSyncItem] = []
        let uniqueNames = Array(Set(names)).sorted()

        for name in uniqueNames {
            guard let artifact = index.artifacts[name] else {
                results.append(PayloadSyncItem(fileName: name, action: .missingFromIndex))
                continue
            }
            let cachedURL = cacheDirectory.appendingPathComponent(name)
            if fs.fileExists(at: cachedURL),
               let existingHash = try? fs.sha256Hex(at: cachedURL),
               existingHash.lowercased() == artifact.sha256.lowercased() {
                results.append(PayloadSyncItem(
                    fileName: name,
                    action: .alreadyUpToDate,
                    sha256Prefix: String(existingHash.prefix(8)),
                    localPath: cachedURL.path
                ))
                continue
            }
            let savedURL = try await downloadPayload(named: name, from: index)
            results.append(PayloadSyncItem(
                fileName: name,
                action: .downloaded,
                sha256Prefix: String(artifact.sha256.prefix(8)),
                localPath: savedURL.path
            ))
        }
        return results
    }

    /// Compares locally deployed game payloads and the installed NotProton engine hook
    /// against the remote release index to report available updates.
    public func checkUpdates(
        entries: [LibraryEntry],
        hookManager: AthenaHookManager
    ) async throws -> UpdateCheckReport {
        let index = try await fetchIndex()
        var updates: [AvailableUpdateItem] = []

        // 1. Check installed games' declarative payloads
        for entry in entries {
            guard let installation = entry.installation else { continue }
            for payload in entry.manifest.payloads {
                guard let artifact = index.artifacts[payload.source] else { continue }
                let dst = installation.installDirectory.appendingPathComponent(payload.destination)
                guard fs.fileExists(at: dst),
                      let installedHash = try? fs.sha256Hex(at: dst) else {
                    continue
                }
                if installedHash.lowercased() != artifact.sha256.lowercased() {
                    updates.append(AvailableUpdateItem(
                        targetId: entry.id,
                        targetTitle: entry.manifest.title,
                        fileName: payload.source,
                        installedSha256Prefix: String(installedHash.prefix(8)),
                        latestSha256Prefix: String(artifact.sha256.prefix(8)),
                        releaseTag: index.releaseTag
                    ))
                }
            }
        }

        // 2. Check installed NotProton Athena engine hook
        if let hookArtifact = index.artifacts[AthenaHookManager.dylibName] {
            let hookURL = hookManager.installedDylibURL
            if fs.fileExists(at: hookURL),
               let installedHash = try? fs.sha256Hex(at: hookURL),
               installedHash.lowercased() != hookArtifact.sha256.lowercased() {
                updates.append(AvailableUpdateItem(
                    targetId: "athena-engine-hook",
                    targetTitle: "Athena Runtime Profile Hook",
                    fileName: AthenaHookManager.dylibName,
                    installedSha256Prefix: String(installedHash.prefix(8)),
                    latestSha256Prefix: String(hookArtifact.sha256.prefix(8)),
                    releaseTag: index.releaseTag
                ))
            }
        }

        let formatter = ISO8601DateFormatter()
        return UpdateCheckReport(
            checkedAt: formatter.string(from: Date()),
            releaseTag: index.releaseTag,
            releaseVersion: index.version,
            updates: updates
        )
    }

    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
