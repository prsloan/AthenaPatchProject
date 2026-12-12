// AthenaPatchInterface -- Native macOS installer & inspector for FSLTL Traffic Base Models (MSFS 2024).
// Downloads the official split-ZIP release directly from github.com/FSLiveTrafficLiveries/base
// (the same public GitHub Releases source used by the FlyByWire Installer) and unpacks it straight into
// MSFS 2024's Packages/Community/fsltl-traffic-base folder — zero Wine or Electron required.
// Powers both BeyondATC traffic injection and vPilot VATSIM model matching (via included .vmr rules).
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum FSLTLBaseModels {
    public static let packageFolderName = "fsltl-traffic-base"
    public static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/FSLiveTrafficLiveries/base/releases/latest")!
    public static let releasesPageURL = URL(string: "https://github.com/FSLiveTrafficLiveries/base/releases/latest")!
    public static let websiteURL = URL(string: "https://fslivetrafficliveries.com")!
}

public struct FSLTLBaseState: Equatable, Sendable {
    public let isInstalled: Bool
    public let installedVersion: String?
    public let hasVMRRules: Bool
    public let packageDirectoryPath: String
    public let communityDirectoryPath: String
    public let manifestPath: String

    public init(
        isInstalled: Bool,
        installedVersion: String? = nil,
        hasVMRRules: Bool = false,
        packageDirectoryPath: String = "",
        communityDirectoryPath: String = "",
        manifestPath: String = ""
    ) {
        self.isInstalled = isInstalled
        self.installedVersion = installedVersion
        self.hasVMRRules = hasVMRRules
        self.packageDirectoryPath = packageDirectoryPath
        self.communityDirectoryPath = communityDirectoryPath
        self.manifestPath = manifestPath
    }
}

public struct FSLTLReleasePart: Equatable, Sendable {
    public let name: String
    public let downloadURL: URL
    public let sizeBytes: Int64

    public init(name: String, downloadURL: URL, sizeBytes: Int64) {
        self.name = name
        self.downloadURL = downloadURL
        self.sizeBytes = sizeBytes
    }
}

public struct FSLTLReleaseInfo: Equatable, Sendable {
    public let tagName: String
    public let parts: [FSLTLReleasePart]

    public var expectedTotalBytes: Int64 {
        parts.reduce(0) { $0 + $1.sizeBytes }
    }

    public init(tagName: String, parts: [FSLTLReleasePart]) {
        self.tagName = tagName
        self.parts = parts
    }
}

public enum FSLTLError: Error, LocalizedError, Equatable, Sendable {
    case communityDirectoryNotFound
    case releaseMetadataFailed(String)
    case downloadFailed(part: String, exitCode: Int32, detail: String)
    case sizeMismatch(expected: Int64, actual: Int64)
    case extractionFailed(exitCode: Int32, detail: String)

    public var errorDescription: String? {
        switch self {
        case .communityDirectoryNotFound:
            return "MSFS 2024 Packages/Community directory was not found. Launch MSFS 2024 once from Steam first."
        case .releaseMetadataFailed(let detail):
            return "Failed to fetch FSLTL Base Models release metadata from GitHub: \(detail)"
        case .downloadFailed(let part, let code, let detail):
            return "Failed to download FSLTL part '\(part)' (exit \(code)): \(detail)"
        case .sizeMismatch(let expected, let actual):
            return "Downloaded FSLTL archive size mismatch (expected \(expected) bytes, got \(actual) bytes)."
        case .extractionFailed(let code, let detail):
            return "Failed to unpack FSLTL Base Models archive (exit \(code)): \(detail)"
        }
    }
}

/// Manages native macOS installation, inspection, and removal of FSLTL Traffic Base Models in MSFS 2024's
/// `Packages/Community/fsltl-traffic-base` directory.
public struct FSLTLManager: Sendable {
    private let fs: FileSystemProtocol
    private let http: HTTPFetching
    private let processRunner: ProcessRunning
    private let simConnectManager: SimConnectManager
    private let releaseAPIURL: URL

    public init(
        fs: FileSystemProtocol = LocalFileSystem(),
        http: HTTPFetching = URLSessionHTTPFetcher(),
        processRunner: ProcessRunning = SystemProcessRunner(),
        simConnectManager: SimConnectManager? = nil,
        releaseAPIURL: URL = FSLTLBaseModels.latestReleaseAPIURL
    ) {
        self.fs = fs
        self.http = http
        self.processRunner = processRunner
        self.simConnectManager = simConnectManager ?? SimConnectManager(fs: fs)
        self.releaseAPIURL = releaseAPIURL
    }

    /// Resolves MSFS 2024's `Packages/Community` directory inside the Steam/NotProton Wine prefix.
    public func communityDirectory(inPrefix msfsPrefix: URL) -> URL? {
        guard let appData = simConnectManager.msfsAppDataDirectory(inPrefix: msfsPrefix) else {
            return nil
        }
        let packages = appData.appendingPathComponent("Packages", isDirectory: true)
        let community = packages.appendingPathComponent("Community", isDirectory: true)
        if fs.directoryExists(at: community) || fs.directoryExists(at: packages) {
            return community
        }
        return nil
    }

    /// Inspects whether `fsltl-traffic-base` is installed in MSFS 2024's Community directory.
    public func inspect(msfsPrefix: URL?) -> FSLTLBaseState {
        guard let msfsPrefix, let community = communityDirectory(inPrefix: msfsPrefix) else {
            return FSLTLBaseState(isInstalled: false)
        }
        let pkgDir = community.appendingPathComponent(FSLTLBaseModels.packageFolderName, isDirectory: true)
        let manifestURL = pkgDir.appendingPathComponent("manifest.json")
        let layoutURL = pkgDir.appendingPathComponent("layout.json")
        let installed = fs.fileExists(at: manifestURL) && fs.fileExists(at: layoutURL)
        let version = installed ? Self.readPackageVersion(from: manifestURL, fs: fs) : nil
        let hasVMR: Bool
        if installed, let entries = try? fs.contentsOfDirectory(at: pkgDir) {
            hasVMR = entries.contains { $0.pathExtension.lowercased() == "vmr" }
        } else {
            hasVMR = false
        }
        return FSLTLBaseState(
            isInstalled: installed,
            installedVersion: version,
            hasVMRRules: hasVMR,
            packageDirectoryPath: pkgDir.path,
            communityDirectoryPath: community.path,
            manifestPath: manifestURL.path
        )
    }

    /// Queries the latest GitHub release of `FSLiveTrafficLiveries/base` for its split `full.zip.sf-part*` parts.
    public func fetchLatestRelease() async throws -> FSLTLReleaseInfo {
        let data: Data
        do {
            data = try await http.fetchData(from: releaseAPIURL)
        } catch {
            throw FSLTLError.releaseMetadataFailed(error.localizedDescription)
        }
        return try Self.parseReleaseJSON(data)
    }

    /// Downloads all split ZIP parts of the latest FSLTL Base Models release, validates total size,
    /// unpacks via `/usr/bin/tar` (ZIP64-safe), and swaps the package into `Packages/Community/fsltl-traffic-base`.
    @discardableResult
    public func install(
        msfsPrefix: URL,
        stagingRoot: URL? = nil,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> FSLTLBaseState {
        guard let community = communityDirectory(inPrefix: msfsPrefix) else {
            throw FSLTLError.communityDirectoryNotFound
        }
        try fs.createDirectory(at: community)

        progress?("Checking latest FSLTL Base Models release on GitHub...")
        let release = try await fetchLatestRelease()
        let totalGiB = Double(release.expectedTotalBytes) / (1024.0 * 1024.0 * 1024.0)

        let workDir = (stagingRoot ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("athena-fsltl-\(UUID().uuidString)", isDirectory: true)
        try fs.createDirectory(at: workDir)
        defer { try? fs.removeItem(at: workDir) }

        // Download parts sequentially via curl (streaming directly to disk, resumable with retries)
        // to keep memory flat and provide clean progress updates.
        var downloadedParts: [URL] = []
        var totalDownloaded: Int64 = 0
        for (idx, part) in release.parts.enumerated() {
            progress?(String(
                format: "Downloading FSLTL v%@ part %d/%d (%.2f / %.2f GiB)...",
                release.tagName, idx + 1, release.parts.count,
                Double(totalDownloaded) / (1024.0 * 1024.0 * 1024.0), totalGiB
            ))
            let partFile = workDir.appendingPathComponent(part.name)
            let res = await processRunner.run(
                executable: "/usr/bin/curl",
                arguments: [
                    "--fail", "--location", "--silent", "--show-error",
                    "--retry", "4", "--retry-delay", "2",
                    "-C", "-",
                    "-o", partFile.path,
                    part.downloadURL.absoluteString,
                ],
                environment: [:]
            )
            if res.exitCode != 0 {
                throw FSLTLError.downloadFailed(part: part.name, exitCode: res.exitCode, detail: res.output)
            }
            let fileSize = (try? FileManager.default.attributesOfItem(atPath: partFile.path)[.size] as? NSNumber)?.int64Value ?? 0
            totalDownloaded += fileSize
            downloadedParts.append(partFile)
        }

        if release.expectedTotalBytes > 0 && totalDownloaded != release.expectedTotalBytes {
            throw FSLTLError.sizeMismatch(expected: release.expectedTotalBytes, actual: totalDownloaded)
        }

        // Combine split parts into full.zip, deleting each part as it is appended to reduce peak disk usage.
        progress?("Assembling FSLTL v\(release.tagName) archive...")
        let fullZipURL = workDir.appendingPathComponent("full.zip")
        FileManager.default.createFile(atPath: fullZipURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: fullZipURL)
        defer { try? outHandle.close() }
        for partFile in downloadedParts {
            let inHandle = try FileHandle(forReadingFrom: partFile)
            while let chunk = try inHandle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
                try outHandle.write(contentsOf: chunk)
            }
            try inHandle.close()
            try? fs.removeItem(at: partFile)
        }
        try outHandle.close()

        // Extract into a sibling staging folder inside Community, then swap atomically.
        progress?("Unpacking FSLTL v\(release.tagName) into MSFS 2024 Community folder...")
        let stageDir = community.appendingPathComponent(".\(FSLTLBaseModels.packageFolderName).athena-staging", isDirectory: true)
        try? fs.removeItem(at: stageDir)
        try fs.createDirectory(at: stageDir)
        let tarRes = await processRunner.run(
            executable: "/usr/bin/tar",
            arguments: ["-xf", fullZipURL.path, "-C", stageDir.path],
            environment: [:]
        )
        if tarRes.exitCode != 0 {
            try? fs.removeItem(at: stageDir)
            throw FSLTLError.extractionFailed(exitCode: tarRes.exitCode, detail: tarRes.output)
        }

        let targetDir = community.appendingPathComponent(FSLTLBaseModels.packageFolderName, isDirectory: true)
        if fs.directoryExists(at: targetDir) {
            try fs.removeItem(at: targetDir)
        }
        try fs.moveItem(from: stageDir, to: targetDir)
        return inspect(msfsPrefix: msfsPrefix)
    }

    /// Removes `Packages/Community/fsltl-traffic-base` cleanly.
    @discardableResult
    public func remove(msfsPrefix: URL) throws -> FSLTLBaseState {
        guard let community = communityDirectory(inPrefix: msfsPrefix) else {
            throw FSLTLError.communityDirectoryNotFound
        }
        let targetDir = community.appendingPathComponent(FSLTLBaseModels.packageFolderName, isDirectory: true)
        if fs.directoryExists(at: targetDir) {
            try fs.removeItem(at: targetDir)
        }
        return inspect(msfsPrefix: msfsPrefix)
    }

    // MARK: - Parsing helpers

    public static func parseReleaseJSON(_ data: Data) throws -> FSLTLReleaseInfo {
        struct GHAsset: Decodable {
            let name: String
            let size: Int64
            let browser_download_url: String
        }
        struct GHRelease: Decodable {
            let tag_name: String
            let assets: [GHAsset]
        }

        let decoded: GHRelease
        do {
            decoded = try JSONDecoder().decode(GHRelease.self, from: data)
        } catch {
            throw FSLTLError.releaseMetadataFailed("Invalid GitHub release JSON: \(error.localizedDescription)")
        }

        let partAssets = decoded.assets
            .filter { $0.name.hasPrefix("full.zip.sf-part") }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .compactMap { asset -> FSLTLReleasePart? in
                guard let url = URL(string: asset.browser_download_url) else { return nil }
                return FSLTLReleasePart(name: asset.name, downloadURL: url, sizeBytes: asset.size)
            }

        guard !partAssets.isEmpty else {
            throw FSLTLError.releaseMetadataFailed("No 'full.zip.sf-part*' assets found in release \(decoded.tag_name).")
        }

        return FSLTLReleaseInfo(tagName: decoded.tag_name, parts: partAssets)
    }

    /// Reads `"package_version"` from an MSFS Community package `manifest.json`.
    public static func readPackageVersion(from manifestURL: URL, fs: FileSystemReading) -> String? {
        guard fs.fileExists(at: manifestURL),
              let data = try? fs.readData(at: manifestURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ver = obj["package_version"] as? String,
              !ver.isEmpty else {
            return nil
        }
        return ver
    }
}
