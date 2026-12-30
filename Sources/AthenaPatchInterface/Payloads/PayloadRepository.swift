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
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        return URLSession(configuration: config)
    }()

    public init() {}

    public func fetchData(from url: URL) async throws -> Data {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            throw PayloadRepositoryError.invalidDownloadURL(url.absoluteString)
        }
        var req = URLRequest(url: url)
        req.setValue("\(AthenaIdentity.cliName)/\(AthenaIdentity.version)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await Self.session.data(for: req)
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
    /// Optional SHA-256 of the source files + build script that produced this artifact.
    /// Allows `checkUpdates` to distinguish real code changes from signing/timestamp-only rebuilds.
    public let sourceSha256: String?

    public init(
        fileName: String,
        url: String,
        sha256: String,
        sizeBytes: Int? = nil,
        sourceSha256: String? = nil
    ) {
        self.fileName = fileName
        self.url = url
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
        self.sourceSha256 = sourceSha256
    }
}

public struct PayloadIndex: Codable, Equatable, Sendable {
    public let version: String
    public let releaseTag: String
    public let generatedAt: String?
    public let artifacts: [String: PayloadArtifact]
    /// Optional metadata for `AthenaPatchClient-<releaseTag>.zip` used by the in-app self-updater.
    /// Absent in releases prior to v0.3.1, where the updater falls back to `SHA256SUMS.txt`.
    public let clientApp: PayloadArtifact?

    public init(
        version: String,
        releaseTag: String,
        generatedAt: String? = nil,
        artifacts: [String: PayloadArtifact],
        clientApp: PayloadArtifact? = nil
    ) {
        self.version = version
        self.releaseTag = releaseTag
        self.generatedAt = generatedAt
        self.artifacts = artifacts
        self.clientApp = clientApp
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
    /// `true` when the deployed file matches a locally built binary in `runtime/build/` that
    /// differs from the canonical release build (useful for developers wanting a quick revert).
    public let isLocalDevBuild: Bool

    public init(
        targetId: String,
        targetTitle: String,
        fileName: String,
        installedSha256Prefix: String?,
        latestSha256Prefix: String,
        releaseTag: String,
        isLocalDevBuild: Bool = false
    ) {
        self.targetId = targetId
        self.targetTitle = targetTitle
        self.fileName = fileName
        self.installedSha256Prefix = installedSha256Prefix
        self.latestSha256Prefix = latestSha256Prefix
        self.releaseTag = releaseTag
        self.isLocalDevBuild = isLocalDevBuild
    }

    private enum CodingKeys: String, CodingKey {
        case targetId
        case targetTitle
        case fileName
        case installedSha256Prefix
        case latestSha256Prefix
        case releaseTag
        case isLocalDevBuild
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        targetId = try container.decode(String.self, forKey: .targetId)
        targetTitle = try container.decode(String.self, forKey: .targetTitle)
        fileName = try container.decode(String.self, forKey: .fileName)
        installedSha256Prefix = try container.decodeIfPresent(String.self, forKey: .installedSha256Prefix)
        latestSha256Prefix = try container.decode(String.self, forKey: .latestSha256Prefix)
        releaseTag = try container.decode(String.self, forKey: .releaseTag)
        isLocalDevBuild = try container.decodeIfPresent(Bool.self, forKey: .isLocalDevBuild) ?? false
    }
}

public struct AvailableAppUpdate: Codable, Equatable, Sendable {
    public let currentVersion: String
    public let latestVersion: String
    public let releaseTag: String
    public let releaseURL: String
    public let archive: PayloadArtifact?

    public init(
        currentVersion: String,
        latestVersion: String,
        releaseTag: String,
        releaseURL: String,
        archive: PayloadArtifact? = nil
    ) {
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.releaseTag = releaseTag
        self.releaseURL = releaseURL
        self.archive = archive
    }
}

public struct UpdateCheckReport: Codable, Equatable, Sendable {
    public let checkedAt: String
    public let releaseTag: String
    public let releaseVersion: String
    public let updates: [AvailableUpdateItem]
    public let appUpdate: AvailableAppUpdate?

    public var hasAppUpdate: Bool { appUpdate != nil }
    public var hasUpdates: Bool { appUpdate != nil || !updates.isEmpty }

    public init(
        checkedAt: String,
        releaseTag: String,
        releaseVersion: String,
        updates: [AvailableUpdateItem],
        appUpdate: AvailableAppUpdate? = nil
    ) {
        self.checkedAt = checkedAt
        self.releaseTag = releaseTag
        self.releaseVersion = releaseVersion
        self.updates = updates
        self.appUpdate = appUpdate
    }
}

public enum PayloadRepositoryError: Error, Equatable, Sendable, LocalizedError {
    case httpStatus(statusCode: Int, url: String)
    case invalidDownloadURL(String)
    case artifactNotFound(String)
    case checksumMismatch(fileName: String, expected: String, actual: String)
    case appUpdateRequired(currentVersion: String, latestVersion: String, releaseTag: String, fileName: String)
    case archiveExtractionFailed(fileName: String, detail: String)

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
        case .appUpdateRequired(let currentVersion, _, let releaseTag, let fileName):
            return "Athena Patch \(releaseTag) is available (you are running v\(currentVersion)), and '\(fileName)' changed in that release. Update Athena Patch Client first, then retry."
        case .archiveExtractionFailed(let name, let detail):
            return "Failed to extract verified payload archive '\(name)': \(detail)"
        }
    }
}

/// Manages local-build + cached remote payload resolution, SHA-256 verified downloads, and update checks.
public struct PayloadRepository: Sendable {
    public let localBuildDirectory: URL?
    public let cacheDirectory: URL
    /// Latest-release manifest URL used by `checkUpdates` to discover new releases.
    public let indexURL: URL
    /// Version-matched manifest URL used when downloading payloads for the running app version
    /// so bundled game manifests and pinned checksums always align with the downloaded archives.
    public let payloadIndexURL: URL
    public let currentAppVersion: String
    private let fs: FileSystemProtocol
    private let http: HTTPFetching
    private let processRunner: ProcessRunning

    public init(
        localBuildDirectory: URL? = nil,
        cacheDirectory: URL = AthenaIdentity.payloadsDirectory(),
        indexURL: URL? = nil,
        payloadIndexURL: URL? = nil,
        currentAppVersion: String = AthenaIdentity.version,
        fs: FileSystemProtocol = LocalFileSystem(),
        http: HTTPFetching = URLSessionHTTPFetcher(),
        processRunner: ProcessRunning = SystemProcessRunner()
    ) {
        let resolvedLatest = indexURL ?? PayloadRepository.defaultIndexURL()
        let resolvedPayload: URL
        if let explicitPayloadURL = payloadIndexURL {
            resolvedPayload = explicitPayloadURL
        } else if indexURL != nil {
            // Explicit custom indexURL (e.g. tests or ATHENA_PATCH_RELEASE_URL) serves both roles.
            resolvedPayload = resolvedLatest
        } else {
            resolvedPayload = PayloadRepository.defaultPayloadIndexURL(forVersion: currentAppVersion)
        }
        self.localBuildDirectory = localBuildDirectory
        self.cacheDirectory = cacheDirectory
        self.indexURL = resolvedLatest
        self.payloadIndexURL = resolvedPayload
        self.currentAppVersion = currentAppVersion
        self.fs = fs
        self.http = http
        self.processRunner = processRunner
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

    public static func defaultPayloadIndexURL(
        forVersion version: String = AthenaIdentity.version,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = environment["ATHENA_PATCH_RELEASE_URL"],
           !override.isEmpty,
           let url = URL(string: override) {
            return url
        }
        return AthenaIdentity.payloadIndexURL(forVersion: version)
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

    /// Fetches the latest-release `payloads-manifest.json` (used for update checks).
    public func fetchIndex() async throws -> PayloadIndex {
        let data = try await http.fetchData(from: indexURL)
        return try JSONDecoder().decode(PayloadIndex.self, from: data)
    }

    /// Fetches the `payloads-manifest.json` matching the running app version (used for payload downloads).
    /// Falls back to `indexURL` only if the versioned release tag does not exist yet (404, e.g. local dev builds).
    public func fetchPayloadIndex() async throws -> PayloadIndex {
        do {
            let data = try await http.fetchData(from: payloadIndexURL)
            return try JSONDecoder().decode(PayloadIndex.self, from: data)
        } catch let error as PayloadRepositoryError {
            if case .httpStatus(404, _) = error, payloadIndexURL != indexURL {
                return try await fetchIndex()
            }
            throw error
        }
    }

    /// Resolves the `AthenaPatchClient-<releaseTag>.zip` artifact for an app update, using the
    /// manifest's `clientApp` entry when available or falling back to `SHA256SUMS.txt` on the release.
    public func resolveClientAppArtifact(for update: AvailableAppUpdate) async throws -> PayloadArtifact {
        if let archive = update.archive {
            return archive
        }
        let zipName = "AthenaPatchClient-\(update.releaseTag).zip"
        let sumsURL = Self.releaseAssetURL(relativeTo: indexURL, tag: update.releaseTag, fileName: "SHA256SUMS.txt")
        let data = try await http.fetchData(from: sumsURL)
        guard let text = String(data: data, encoding: .utf8),
              let sha256 = Self.parseChecksum(for: zipName, in: text) else {
            throw PayloadRepositoryError.artifactNotFound(zipName)
        }
        let zipURL = Self.releaseAssetURL(relativeTo: indexURL, tag: update.releaseTag, fileName: zipName)
        return PayloadArtifact(fileName: zipName, url: zipURL.absoluteString, sha256: sha256)
    }

    /// Looks up `fileName` in a plain-text `SHA256SUMS.txt` (`<hex>  <fileName>`).
    /// Actual digest calculation uses `CryptoKit.SHA256` (`sha256Hex(of:)`).
    public static func parseChecksum(for fileName: String, in checksumText: String) -> String? {
        let expectedHexLength = SHA256.byteCount * 2
        return checksumText.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let parts = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { return nil }
            let hash = parts[0]
            let name = parts[1].drop { $0.isWhitespace || $0 == "*" }
            guard name == fileName, hash.count == expectedHexLength, hash.allSatisfy(\.isHexDigit) else {
                return nil
            }
            return hash.lowercased()
        }.first
    }

    private static func releaseAssetURL(relativeTo indexURL: URL, tag: String, fileName: String) -> URL {
        // Preserve custom hosts/paths in tests while targeting standard GitHub Release URLs in production.
        if indexURL.host == "github.com" {
            return AthenaIdentity.releaseAssetURL(tag: tag, fileName: fileName)
        }
        return indexURL.deletingLastPathComponent().appendingPathComponent(fileName)
    }

    /// Downloads `fileName` listed in `index`, verifies its SHA-256 BEFORE touching disk,
    /// and writes it atomically into `cacheDirectory`.
    @discardableResult
    public func downloadPayload(named fileName: String, from index: PayloadIndex) async throws -> URL {
        guard let artifact = index.artifacts[fileName] else {
            throw PayloadRepositoryError.artifactNotFound(fileName)
        }
        guard !fileName.isEmpty,
              !fileName.hasPrefix("/"),
              !fileName.contains("\\"),
              !fileName.split(separator: "/").contains("..") else {
            throw PayloadRepositoryError.invalidDownloadURL(fileName)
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
        recordSyncedVersion(for: fileName, sha256: actualHash)
        if let sourceSha256 = artifact.sourceSha256 {
            recordSourceProvenance(binarySha256: actualHash, sourceSha256: sourceSha256)
        }
        return destination
    }

    private struct SyncedVersionStamp: Codable, Equatable {
        let appVersion: String
        let sha256: String
    }

    private var syncedVersionsURL: URL {
        cacheDirectory.appendingPathComponent(".synced-versions.json")
    }

    private func loadSyncedVersions() -> [String: SyncedVersionStamp] {
        guard fs.fileExists(at: syncedVersionsURL),
              let data = try? fs.readData(at: syncedVersionsURL),
              let map = try? JSONDecoder().decode([String: SyncedVersionStamp].self, from: data) else {
            return [:]
        }
        return map
    }

    private func recordSyncedVersion(for fileName: String, sha256: String) {
        var map = loadSyncedVersions()
        let stamp = SyncedVersionStamp(appVersion: currentAppVersion, sha256: sha256.lowercased())
        guard map[fileName] != stamp else { return }
        map[fileName] = stamp
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let encoded = try? encoder.encode(map) {
            try? fs.createDirectory(at: cacheDirectory)
            try? fs.writeDataAtomically(encoded, to: syncedVersionsURL)
        }
    }

    /// Returns `true` when `fileName` exists in `cacheDirectory` and its exact SHA-256 was already
    /// downloaded or verified against this `currentAppVersion`'s release manifest.
    public func isCachedPayloadVerifiedForCurrentVersion(_ fileName: String) -> Bool {
        let cachedURL = cacheDirectory.appendingPathComponent(fileName)
        guard fs.fileExists(at: cachedURL),
              let stamp = loadSyncedVersions()[fileName],
              stamp.appVersion == currentAppVersion,
              let actualHash = try? fs.sha256Hex(at: cachedURL) else {
            return false
        }
        return actualHash.lowercased() == stamp.sha256.lowercased()
    }

    private var sourceProvenanceURL: URL {
        cacheDirectory.appendingPathComponent(".source-provenance.json")
    }

    private func loadSourceProvenance() -> [String: String] {
        guard fs.fileExists(at: sourceProvenanceURL),
              let data = try? fs.readData(at: sourceProvenanceURL),
              let map = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return map
    }

    private func recordSourceProvenance(binarySha256: String, sourceSha256: String) {
        var map = loadSourceProvenance()
        let key = binarySha256.lowercased()
        let val = sourceSha256.lowercased()
        guard map[key] != val else { return }
        map[key] = val
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let encoded = try? encoder.encode(map) {
            try? fs.createDirectory(at: cacheDirectory)
            try? fs.writeDataAtomically(encoded, to: sourceProvenanceURL)
        }
    }

    private func matchesLocalDevBuild(fileName: String, installedHash: String) -> Bool {
        guard let localDir = localBuildDirectory else { return false }
        let localURL = localDir.appendingPathComponent(fileName)
        guard fs.fileExists(at: localURL),
              let localHash = try? fs.sha256Hex(at: localURL) else {
            return false
        }
        return localHash.lowercased() == installedHash.lowercased()
    }

    /// Downloads a `.tar.gz` payload bundle listed in `index`, verifies the archive SHA-256 BEFORE
    /// extracting into an isolated staging directory, rejects path-traversal entries, verifies any
    /// manifest-pinned per-file SHA-256 checksums, and atomically installs extracted files into `cacheDirectory`.
    @discardableResult
    public func downloadAndExtractArchive(
        named archiveName: String,
        expectedPayloads: [FilePayload] = [],
        from index: PayloadIndex
    ) async throws -> [PayloadSyncItem] {
        guard let artifact = index.artifacts[archiveName] else {
            throw PayloadRepositoryError.artifactNotFound(archiveName)
        }
        guard !archiveName.isEmpty,
              !archiveName.contains("/"),
              !archiveName.contains("\\"),
              !archiveName.contains("..") else {
            throw PayloadRepositoryError.archiveExtractionFailed(
                fileName: archiveName,
                detail: "Invalid archive filename."
            )
        }
        guard let url = URL(string: artifact.url) else {
            throw PayloadRepositoryError.invalidDownloadURL(artifact.url)
        }

        let data = try await http.fetchData(from: url)
        let actualHash = Self.sha256Hex(of: data).lowercased()
        let expectedHash = artifact.sha256.lowercased()
        guard actualHash == expectedHash else {
            throw PayloadRepositoryError.checksumMismatch(
                fileName: archiveName,
                expected: expectedHash,
                actual: actualHash
            )
        }

        try fs.createDirectory(at: cacheDirectory)
        let stagingDir = cacheDirectory.appendingPathComponent(".extract-\(UUID().uuidString)", isDirectory: true)
        try fs.createDirectory(at: stagingDir)
        defer { try? fs.removeItem(at: stagingDir) }

        let archiveURL = stagingDir.appendingPathComponent(archiveName)
        try fs.writeDataAtomically(data, to: archiveURL)

        // Inspect archive entries first to block absolute paths, `..` traversal, and symlink/hardlink entries.
        let listRes = await processRunner.run(
            executable: "/usr/bin/tar",
            arguments: ["-tzf", archiveURL.path],
            environment: [:]
        )
        guard listRes.exitCode == 0 else {
            throw PayloadRepositoryError.archiveExtractionFailed(fileName: archiveName, detail: listRes.output)
        }
        let entries = listRes.output
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        for entry in entries {
            if entry.hasPrefix("/") || entry.split(separator: "/").contains("..") {
                throw PayloadRepositoryError.archiveExtractionFailed(
                    fileName: archiveName,
                    detail: "Unsafe archive path '\(entry)' rejected."
                )
            }
        }

        let verboseListRes = await processRunner.run(
            executable: "/usr/bin/tar",
            arguments: ["-tvzf", archiveURL.path],
            environment: [:]
        )
        guard verboseListRes.exitCode == 0 else {
            throw PayloadRepositoryError.archiveExtractionFailed(fileName: archiveName, detail: verboseListRes.output)
        }
        for rawLine in verboseListRes.output.split(whereSeparator: \.isNewline) {
            guard let modeChar = rawLine.trimmingCharacters(in: .whitespaces).first else { continue }
            if modeChar != "-" && modeChar != "d" {
                throw PayloadRepositoryError.archiveExtractionFailed(
                    fileName: archiveName,
                    detail: "Unsafe non-regular tar entry rejected: \(rawLine)"
                )
            }
        }

        let unpackedDir = stagingDir.appendingPathComponent("unpacked", isDirectory: true)
        try fs.createDirectory(at: unpackedDir)
        let extractRes = await processRunner.run(
            executable: "/usr/bin/tar",
            arguments: ["-xzf", archiveURL.path, "-C", unpackedDir.path],
            environment: [:]
        )
        guard extractRes.exitCode == 0 else {
            throw PayloadRepositoryError.archiveExtractionFailed(fileName: archiveName, detail: extractRes.output)
        }

        let resolvedUnpackedRoot = unpackedDir.resolvingSymlinksInPath().standardizedFileURL.path

        // Verify expected payloads if provided.
        let uniqueSources = Dictionary(grouping: expectedPayloads, by: \.source).compactMapValues(\.first)
        if !uniqueSources.isEmpty {
            var items: [PayloadSyncItem] = []
            for source in uniqueSources.keys.sorted() {
                guard !source.isEmpty,
                      !source.hasPrefix("/"),
                      !source.contains("\\"),
                      !source.split(separator: "/").contains("..") else {
                    throw PayloadRepositoryError.archiveExtractionFailed(
                        fileName: archiveName,
                        detail: "Unsafe payload source path '\(source)' rejected."
                    )
                }
                let payload = uniqueSources[source]!
                let extractedFile = unpackedDir.appendingPathComponent(source)
                guard fs.fileExists(at: extractedFile) else {
                    throw PayloadRepositoryError.archiveExtractionFailed(
                        fileName: archiveName,
                        detail: "Archive missing expected payload '\(source)'."
                    )
                }
                let resolvedFile = extractedFile.resolvingSymlinksInPath().standardizedFileURL.path
                guard resolvedFile.hasPrefix(resolvedUnpackedRoot + "/") else {
                    throw PayloadRepositoryError.archiveExtractionFailed(
                        fileName: archiveName,
                        detail: "Extracted payload '\(source)' escapes staging directory."
                    )
                }
                let fileHash = try fs.sha256Hex(at: extractedFile).lowercased()
                if let pinned = payload.sha256, !payload.matchesPinnedChecksum(fileHash) {
                    if SemanticVersion.isNewer(index.version, than: currentAppVersion) {
                        throw PayloadRepositoryError.appUpdateRequired(
                            currentVersion: currentAppVersion,
                            latestVersion: index.version,
                            releaseTag: index.releaseTag,
                            fileName: source
                        )
                    }
                    throw PayloadRepositoryError.checksumMismatch(
                        fileName: source,
                        expected: pinned.lowercased(),
                        actual: fileHash
                    )
                }
                let finalURL = cacheDirectory.appendingPathComponent(source)
                try fs.copyItem(from: extractedFile, to: finalURL)
                items.append(PayloadSyncItem(
                    fileName: source,
                    action: .downloaded,
                    sha256Prefix: String(fileHash.prefix(8)),
                    localPath: finalURL.path
                ))
            }
            return items
        }

        return [PayloadSyncItem(
            fileName: archiveName,
            action: .downloaded,
            sha256Prefix: String(actualHash.prefix(8)),
            localPath: cacheDirectory.path
        )]
    }

    /// Syncs all payloads required by `manifest`: prefers atomic `payloadArchive` download/extraction
    /// when declared (including any per-variant runner archive), otherwise falls back to individual downloads.
    public func syncManifestPayloads(
        for manifest: GameManifest,
        using preloadedIndex: PayloadIndex? = nil
    ) async throws -> [PayloadSyncItem] {
        let variants = manifest.runnerStack?.runnerVariants ?? []
        let primaryPayloads = manifest.payloads + variants.filter { $0.payloadArchive == nil }.flatMap(\.payloads)
        let separateArchiveVariants = variants.filter { $0.payloadArchive != nil }

        var allResults: [PayloadSyncItem] = []

        if let archiveName = manifest.payloadArchive {
            let index: PayloadIndex
            if let preloadedIndex {
                index = preloadedIndex
            } else {
                index = try await fetchPayloadIndex()
            }
            allResults.append(contentsOf: try await syncArchive(
                named: archiveName,
                expectedPayloads: primaryPayloads,
                from: index
            ))
            for variant in separateArchiveVariants {
                if let variantArchive = variant.payloadArchive, !variant.payloads.isEmpty {
                    allResults.append(contentsOf: try await syncArchive(
                        named: variantArchive,
                        expectedPayloads: variant.payloads,
                        from: index
                    ))
                }
            }
            return allResults
        }
        return try await syncPayloads(names: manifest.allPayloads.map(\.source), using: preloadedIndex)
    }

    private func syncArchive(
        named archiveName: String,
        expectedPayloads: [FilePayload],
        from index: PayloadIndex
    ) async throws -> [PayloadSyncItem] {
        guard index.artifacts[archiveName] != nil else {
            return [PayloadSyncItem(fileName: archiveName, action: .missingFromIndex)]
        }
        let uniqueSources = Dictionary(grouping: expectedPayloads, by: \.source).compactMapValues(\.first)
        var cachedHashes: [String: String] = [:]
        let allPresent = !uniqueSources.isEmpty && uniqueSources.allSatisfy { source, payload in
            let cached = cacheDirectory.appendingPathComponent(source)
            guard fs.fileExists(at: cached),
                  let hash = try? fs.sha256Hex(at: cached).lowercased() else {
                return false
            }
            if let pinned = payload.sha256, hash != pinned.lowercased() {
                return false
            }
            cachedHashes[source] = hash
            return true
        }
        if allPresent {
            return uniqueSources.keys.sorted().map { source in
                let cached = cacheDirectory.appendingPathComponent(source)
                let hash = cachedHashes[source].map { String($0.prefix(8)) }
                return PayloadSyncItem(fileName: source, action: .alreadyUpToDate, sha256Prefix: hash, localPath: cached.path)
            }
        }
        return try await downloadAndExtractArchive(named: archiveName, expectedPayloads: expectedPayloads, from: index)
    }

    /// The payload files `manifest` needs that are not on this Mac yet (or whose cached copy
    /// no longer matches a manifest-pinned SHA-256 after an app update).
    public func missingPayloadSources(for manifest: GameManifest) -> [String] {
        let uniqueBySource = Dictionary(grouping: manifest.allPayloads, by: \.source).compactMapValues(\.first)
        return uniqueBySource.keys.sorted().filter { source in
            guard let resolved = resolvePayload(named: source) else { return true }
            // Never invalidate a local developer build in `runtime/build/`.
            if let localDir = localBuildDirectory,
               resolved.standardizedFileURL.path.hasPrefix(localDir.standardizedFileURL.path + "/") {
                return false
            }
            if let pinned = uniqueBySource[source]?.sha256?.lowercased(),
               let cachedHash = try? fs.sha256Hex(at: resolved).lowercased(),
               cachedHash != pinned {
                return true
            }
            return false
        }
    }

    /// Downloads the payloads `manifest` needs that are not on this Mac yet, and nothing else.
    ///
    /// Returns an empty list without touching the network when every payload already resolves, so
    /// a fix can still be applied offline once its payloads are here. Payloads that are present are
    /// left alone even when the release has a newer build; `syncManifestPayloads` is the update.
    public func fetchMissingPayloads(for manifest: GameManifest) async throws -> [PayloadSyncItem] {
        let missing = missingPayloadSources(for: manifest)
        guard !missing.isEmpty else { return [] }
        if manifest.payloadArchive != nil {
            // An archive is downloaded and verified as a whole.
            return try await syncManifestPayloads(for: manifest)
        }
        return try await syncPayloads(names: missing)
    }

    /// Ensures every requested payload filename is present and up-to-date in `cacheDirectory`.
    public func syncPayloads(
        names: [String],
        using preloadedIndex: PayloadIndex? = nil
    ) async throws -> [PayloadSyncItem] {
        let index: PayloadIndex
        if let preloadedIndex {
            index = preloadedIndex
        } else {
            index = try await fetchPayloadIndex()
        }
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
                recordSyncedVersion(for: name, sha256: existingHash)
                if let sourceSha256 = artifact.sourceSha256 {
                    recordSourceProvenance(binarySha256: existingHash, sourceSha256: sourceSha256)
                }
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

    /// Compares the running app version against the latest release, and the locally deployed game
    /// payloads and installed NotProton engine hook against the manifest this app version downloads
    /// from, to report available updates.
    ///
    /// The two manifests differ only while an app update is pending. Payloads are then compared
    /// with the running version's own release, because that is all `syncPayloads` will fetch:
    /// listing the newer release's payloads would offer updates this app cannot install.
    public func checkUpdates(
        entries: [LibraryEntry],
        hookManager: AthenaHookManager,
        currentAppVersion: String? = nil
    ) async throws -> UpdateCheckReport {
        let index = try await fetchIndex()
        let runningVersion = currentAppVersion ?? self.currentAppVersion
        let appUpdate: AvailableAppUpdate?
        if SemanticVersion.isNewer(index.version, than: runningVersion) {
            appUpdate = AvailableAppUpdate(
                currentVersion: runningVersion,
                latestVersion: index.version,
                releaseTag: index.releaseTag,
                releaseURL: AthenaIdentity.releasePageURL(tag: index.releaseTag).absoluteString,
                archive: index.clientApp
            )
        } else {
            appUpdate = nil
        }

        let payloadIndex: PayloadIndex
        if appUpdate != nil, payloadIndexURL != indexURL {
            // The app update is still worth reporting when this second fetch fails.
            payloadIndex = (try? await fetchPayloadIndex())
                ?? PayloadIndex(version: runningVersion, releaseTag: index.releaseTag, artifacts: [:])
        } else {
            payloadIndex = index
        }

        var updates: [AvailableUpdateItem] = []
        let provenance = loadSourceProvenance()

        // 1. Check installed games' declarative & runner-stack payloads
        let launchersDir = hookManager.notProtonDirectory.appendingPathComponent("launchers", isDirectory: true)
        for entry in entries {
            guard let installation = entry.installation else { continue }
            let payloadsToCheck: [FilePayload]
            if entry.manifest.strategy == .runnerStack, let appId = entry.manifest.steamAppId {
                let runnerStrategy = RunnerStackStrategy(
                    runtimeDirectory: localBuildDirectory ?? cacheDirectory,
                    fallbackRuntimeDirectory: cacheDirectory,
                    notProtonLaunchersDirectory: launchersDir
                )
                let sharedName = runnerStrategy.sharedRunnerName(for: appId)
                switch entry.manifest.runnerPayloads(forSharedRunnerName: sharedName) {
                case .supported(_, let resolved):
                    payloadsToCheck = resolved
                case .unsupported:
                    continue
                }
            } else {
                payloadsToCheck = entry.manifest.allPayloads
            }
            for payload in payloadsToCheck {
                guard let artifact = payloadIndex.artifacts[payload.source] else { continue }
                guard let dst = RunnerStackStrategy.destinationURL(
                    for: payload,
                    manifest: entry.manifest,
                    installation: installation,
                    notProtonLaunchersDirectory: launchersDir,
                    notProtonPluginsDirectory: hookManager.pluginsDirectory
                ) else { continue }
                guard fs.fileExists(at: dst),
                      let installedHash = try? fs.sha256Hex(at: dst) else {
                    continue
                }
                let normalizedInstalled = installedHash.lowercased()
                if normalizedInstalled == artifact.sha256.lowercased() {
                    if let sourceSha256 = artifact.sourceSha256 {
                        recordSourceProvenance(binarySha256: normalizedInstalled, sourceSha256: sourceSha256)
                    }
                    continue
                }
                if let artifactSource = artifact.sourceSha256?.lowercased(),
                   provenance[normalizedInstalled] == artifactSource {
                    // Installed binary came from a prior release built from identical source
                    // (e.g. only signing/PE timestamp differed); do not report as an update.
                    continue
                }
                updates.append(AvailableUpdateItem(
                    targetId: entry.id,
                    targetTitle: entry.manifest.title,
                    fileName: payload.source,
                    installedSha256Prefix: String(normalizedInstalled.prefix(8)),
                    latestSha256Prefix: String(artifact.sha256.prefix(8)),
                    releaseTag: payloadIndex.releaseTag,
                    isLocalDevBuild: matchesLocalDevBuild(fileName: payload.source, installedHash: normalizedInstalled)
                ))
            }
        }

        // 2. Check installed NotProton Athena engine hook
        if let hookArtifact = payloadIndex.artifacts[AthenaHookManager.dylibName] {
            let hookURL = hookManager.installedDylibURL
            if fs.fileExists(at: hookURL),
               let installedHash = try? fs.sha256Hex(at: hookURL) {
                let normalizedInstalled = installedHash.lowercased()
                if normalizedInstalled == hookArtifact.sha256.lowercased() {
                    if let sourceSha256 = hookArtifact.sourceSha256 {
                        recordSourceProvenance(binarySha256: normalizedInstalled, sourceSha256: sourceSha256)
                    }
                } else if let artifactSource = hookArtifact.sourceSha256?.lowercased(),
                          provenance[normalizedInstalled] == artifactSource {
                    // Same C source, only Apple signing timestamp changed across releases.
                } else {
                    updates.append(AvailableUpdateItem(
                        targetId: "athena-engine-hook",
                        targetTitle: "Athena Runtime Profile Hook",
                        fileName: AthenaHookManager.dylibName,
                        installedSha256Prefix: String(normalizedInstalled.prefix(8)),
                        latestSha256Prefix: String(hookArtifact.sha256.prefix(8)),
                        releaseTag: payloadIndex.releaseTag,
                        isLocalDevBuild: matchesLocalDevBuild(fileName: AthenaHookManager.dylibName, installedHash: normalizedInstalled)
                    ))
                }
            }
        }

        let formatter = ISO8601DateFormatter()
        return UpdateCheckReport(
            checkedAt: formatter.string(from: Date()),
            releaseTag: index.releaseTag,
            releaseVersion: index.version,
            updates: updates,
            appUpdate: appUpdate
        )
    }

    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
