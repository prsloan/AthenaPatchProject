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
    /// Unpacked size divided by download size. Release 1.7.0 is 9.74 GB to download and 55.9 GB
    /// installed, which is 5.74. Used only to estimate the space an install needs before downloading.
    public static let estimatedUnpackRatio = 5.8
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
    /// Lowercase hexadecimal SHA-256 that GitHub publishes for the asset, or `nil` when the release
    /// predates asset digests. A part with a digest is verified against it after download.
    public let sha256: String?

    public init(name: String, downloadURL: URL, sizeBytes: Int64, sha256: String? = nil) {
        self.name = name
        self.downloadURL = downloadURL
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
    }
}

public struct FSLTLReleaseInfo: Equatable, Sendable {
    public let tagName: String
    public let parts: [FSLTLReleasePart]

    public var expectedTotalBytes: Int64 {
        parts.reduce(0) { $0 + $1.sizeBytes }
    }

    /// Roughly what the package occupies once unpacked. See `FSLTLBaseModels.estimatedUnpackRatio`.
    public var estimatedInstalledBytes: Int64 {
        Int64(Double(expectedTotalBytes) * FSLTLBaseModels.estimatedUnpackRatio)
    }

    public init(tagName: String, parts: [FSLTLReleasePart]) {
        self.tagName = tagName
        self.parts = parts
    }
}

/// What `FSLTLManager.install` did.
public struct FSLTLInstallResult: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        /// The release was downloaded and is now the installed package.
        case installed
        /// The installed package already is the latest release, so nothing was downloaded or changed.
        case alreadyUpToDate
    }

    public let outcome: Outcome
    /// The latest release on GitHub at the time of the call.
    public let releaseVersion: String
    public let state: FSLTLBaseState

    public init(outcome: Outcome, releaseVersion: String, state: FSLTLBaseState) {
        self.outcome = outcome
        self.releaseVersion = releaseVersion
        self.state = state
    }
}

public enum FSLTLError: Error, LocalizedError, Equatable, Sendable {
    case communityDirectoryNotFound
    case releaseMetadataFailed(String)
    case downloadFailed(part: String, exitCode: Int32, detail: String)
    case sizeMismatch(part: String, expected: Int64, actual: Int64)
    case checksumMismatch(part: String, expected: String, actual: String)
    case insufficientDiskSpace(path: String, requiredBytes: Int64, availableBytes: Int64)
    case extractionFailed(exitCode: Int32, detail: String)
    case invalidArchive(String)

    public var errorDescription: String? {
        switch self {
        case .communityDirectoryNotFound:
            return "MSFS 2024 Packages/Community directory was not found. Launch MSFS 2024 once from Steam first."
        case .releaseMetadataFailed(let detail):
            return "Failed to fetch FSLTL Base Models release metadata from GitHub: \(detail)"
        case .downloadFailed(let part, let code, let detail):
            return "Failed to download FSLTL part '\(part)' (exit \(code)): \(detail)"
        case .sizeMismatch(let part, let expected, let actual):
            return "Downloaded FSLTL part '\(part)' is the wrong size (expected \(expected) bytes, got \(actual) bytes)."
        case .checksumMismatch(let part, let expected, let actual):
            return "Downloaded FSLTL part '\(part)' failed its SHA-256 check (expected \(expected), got \(actual)). "
                + "The download may be corrupted. Nothing was installed."
        case .insufficientDiskSpace(let path, let required, let available):
            return "Not enough free space for FSLTL Base Models on the volume holding '\(path)': "
                + "about \(Self.gigabytes(required)) is needed and \(Self.gigabytes(available)) is free. "
                + "The download is unpacked beside any installed copy, which is only replaced once the new one is complete."
        case .extractionFailed(let code, let detail):
            return "Failed to unpack FSLTL Base Models archive (exit \(code)): \(detail)"
        case .invalidArchive(let detail):
            return "The FSLTL Base Models archive does not contain the expected package: \(detail) Nothing was changed."
        }
    }

    /// Decimal gigabytes, the unit Finder uses for free space.
    static func gigabytes(_ bytes: Int64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
    }
}

/// Manages native macOS installation, inspection, and removal of FSLTL Traffic Base Models in MSFS 2024's
/// `Packages/Community/fsltl-traffic-base` directory.
public struct FSLTLManager: Sendable {
    private let fs: FileSystemProtocol
    private let http: HTTPFetching
    private let processRunner: ProcessRunning
    private let communityPackages: MSFSCommunityPackages
    private let releaseAPIURL: URL
    private let volumeSpace: @Sendable (URL) -> VolumeSpace?

    /// - Parameter volumeSpace: How to read a volume's free space. Tests pass a constant.
    public init(
        fs: FileSystemProtocol = LocalFileSystem(),
        http: HTTPFetching = URLSessionHTTPFetcher(),
        processRunner: ProcessRunning = SystemProcessRunner(),
        communityPackages: MSFSCommunityPackages? = nil,
        releaseAPIURL: URL = FSLTLBaseModels.latestReleaseAPIURL,
        volumeSpace: @escaping @Sendable (URL) -> VolumeSpace? = { LocalFileSystem.volumeSpace(containing: $0) }
    ) {
        self.fs = fs
        self.http = http
        self.processRunner = processRunner
        self.communityPackages = communityPackages ?? MSFSCommunityPackages(fs: fs)
        self.releaseAPIURL = releaseAPIURL
        self.volumeSpace = volumeSpace
    }

    /// Inspects whether `fsltl-traffic-base` is installed in MSFS 2024's Community directory.
    public func inspect(msfsPrefix: URL?) -> FSLTLBaseState {
        guard let msfsPrefix, let community = communityPackages.communityDirectory(inPrefix: msfsPrefix) else {
            return FSLTLBaseState(isInstalled: false)
        }
        let pkgDir = communityPackages.packageDirectory(named: FSLTLBaseModels.packageFolderName, in: community)
        let manifestURL = pkgDir.appendingPathComponent("manifest.json")
        let installed = communityPackages.isPackage(at: pkgDir)
        let version = installed ? communityPackages.packageVersion(at: pkgDir) : nil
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

    /// Installs the latest FSLTL Base Models release into `Packages/Community/fsltl-traffic-base`.
    ///
    /// Nothing is downloaded when the installed package already is the latest release, unless `force`
    /// is set. Otherwise the split ZIP parts are downloaded and each is checked against the size and
    /// SHA-256 GitHub publishes, the archive is unpacked beside the installed package with
    /// `/usr/bin/tar` (ZIP64-safe), and only a complete package replaces the installed one.
    ///
    /// Cancelling the calling task stops the download or the unpacking and throws `CancellationError`.
    /// The installed package is untouched in that case, as it is after any other failure.
    ///
    /// - Parameters:
    ///   - force: Download and reinstall even when the installed version equals the latest release.
    ///   - stagingRoot: Where the parts are downloaded and joined. Defaults to the system temporary directory.
    @discardableResult
    public func install(
        msfsPrefix: URL,
        force: Bool = false,
        stagingRoot: URL? = nil,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> FSLTLInstallResult {
        guard let community = communityPackages.communityDirectory(inPrefix: msfsPrefix) else {
            throw FSLTLError.communityDirectoryNotFound
        }

        progress?("Checking latest FSLTL Base Models release on GitHub...")
        let release = try await fetchLatestRelease()

        let current = inspect(msfsPrefix: msfsPrefix)
        if !force, current.isInstalled, let installed = current.installedVersion,
           Self.sameVersion(installed, release.tagName) {
            return FSLTLInstallResult(outcome: .alreadyUpToDate, releaseVersion: release.tagName, state: current)
        }

        let stagingParent = stagingRoot ?? FileManager.default.temporaryDirectory
        try checkFreeSpace(for: release, stagingParent: stagingParent, community: community)
        try fs.createDirectory(at: community)

        let totalGiB = Self.gibibytes(release.expectedTotalBytes)
        progress?(String(
            format: "FSLTL %@ is a %.2f GiB download and about %.0f GiB once unpacked.",
            release.tagName, totalGiB, Self.gibibytes(release.estimatedInstalledBytes)
        ))

        let workDir = stagingParent.appendingPathComponent("athena-fsltl-\(UUID().uuidString)", isDirectory: true)
        try fs.createDirectory(at: workDir)
        defer { try? fs.removeItem(at: workDir) }

        // Download parts one at a time with curl, which streams to disk and resumes on its own retries,
        // so memory stays flat. Each part is verified before the next starts.
        var downloadedParts: [URL] = []
        var totalDownloaded: Int64 = 0
        for (idx, part) in release.parts.enumerated() {
            try Task.checkCancellation()
            progress?(String(
                format: "Downloading FSLTL %@ part %d/%d (%.2f / %.2f GiB)...",
                release.tagName, idx + 1, release.parts.count, Self.gibibytes(totalDownloaded), totalGiB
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
            try Task.checkCancellation()
            if res.exitCode != 0 {
                throw FSLTLError.downloadFailed(part: part.name, exitCode: res.exitCode, detail: res.output)
            }
            let fileSize = (try? FileManager.default.attributesOfItem(atPath: partFile.path)[.size] as? NSNumber)?.int64Value ?? 0
            if part.sizeBytes > 0, fileSize != part.sizeBytes {
                throw FSLTLError.sizeMismatch(part: part.name, expected: part.sizeBytes, actual: fileSize)
            }
            if let expected = part.sha256 {
                let actual = try fs.sha256Hex(at: partFile).lowercased()
                if actual != expected {
                    throw FSLTLError.checksumMismatch(part: part.name, expected: expected, actual: actual)
                }
            }
            totalDownloaded += fileSize
            downloadedParts.append(partFile)
        }

        // Combine split parts into full.zip, deleting each part as it is appended to reduce peak disk usage.
        progress?("Assembling FSLTL \(release.tagName) archive...")
        let fullZipURL = workDir.appendingPathComponent("full.zip")
        FileManager.default.createFile(atPath: fullZipURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: fullZipURL)
        defer { try? outHandle.close() }
        for partFile in downloadedParts {
            let inHandle = try FileHandle(forReadingFrom: partFile)
            defer { try? inHandle.close() }
            while let chunk = try inHandle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                try outHandle.write(contentsOf: chunk)
            }
            try? fs.removeItem(at: partFile)
        }
        try outHandle.close()

        // Unpack beside the installed package. The staging folder is removed on every exit but success,
        // where it has already been renamed into place.
        progress?("Unpacking FSLTL \(release.tagName) into MSFS 2024 Community folder...")
        let stageDir = communityPackages.stagingDirectory(forPackageNamed: FSLTLBaseModels.packageFolderName, in: community)
        try fs.removeItem(at: stageDir)
        try fs.createDirectory(at: stageDir)
        defer { try? fs.removeItem(at: stageDir) }

        let tarRes = await processRunner.run(
            executable: "/usr/bin/tar",
            arguments: ["-xf", fullZipURL.path, "-C", stageDir.path],
            environment: [:]
        )
        try Task.checkCancellation()
        if tarRes.exitCode != 0 {
            throw FSLTLError.extractionFailed(exitCode: tarRes.exitCode, detail: tarRes.output)
        }

        // Check what was unpacked before the installed package is touched.
        guard let packageRoot = communityPackages.packageRoot(in: stageDir) else {
            throw FSLTLError.invalidArchive(
                "manifest.json and layout.json were not found at the top of release \(release.tagName) or one folder down."
            )
        }
        try communityPackages.replacePackage(
            named: FSLTLBaseModels.packageFolderName,
            withStagedPackageAt: packageRoot,
            in: community
        )

        let state = inspect(msfsPrefix: msfsPrefix)
        guard state.isInstalled else {
            throw FSLTLError.invalidArchive("the package was not found in '\(state.packageDirectoryPath)' after installing.")
        }
        return FSLTLInstallResult(outcome: .installed, releaseVersion: release.tagName, state: state)
    }

    /// Removes `Packages/Community/fsltl-traffic-base` cleanly.
    @discardableResult
    public func remove(msfsPrefix: URL) throws -> FSLTLBaseState {
        guard let community = communityPackages.communityDirectory(inPrefix: msfsPrefix) else {
            throw FSLTLError.communityDirectoryNotFound
        }
        try communityPackages.removePackage(named: FSLTLBaseModels.packageFolderName, in: community)
        return inspect(msfsPrefix: msfsPrefix)
    }

    // MARK: - Install helpers

    /// Throws `insufficientDiskSpace` when the download or the unpacked package will not fit.
    ///
    /// The staging volume has to hold every part plus the archive being joined from them, which peaks
    /// at the download size plus one part because parts are deleted as they are appended. The volume
    /// holding `Community` has to hold the unpacked package beside any installed copy. When both are
    /// the same volume the two are added together. A volume whose free space cannot be read is not checked.
    private func checkFreeSpace(for release: FSLTLReleaseInfo, stagingParent: URL, community: URL) throws {
        let largestPart = release.parts.map(\.sizeBytes).max() ?? 0
        let stagingNeed = release.expectedTotalBytes + largestPart
        let communityNeed = release.estimatedInstalledBytes

        let stagingSpace = volumeSpace(stagingParent)
        let communitySpace = volumeSpace(community)

        if let stagingSpace, let communitySpace, stagingSpace.volumeIdentifier == communitySpace.volumeIdentifier {
            let need = stagingNeed + communityNeed
            if communitySpace.availableBytes < need {
                throw FSLTLError.insufficientDiskSpace(
                    path: community.path, requiredBytes: need, availableBytes: communitySpace.availableBytes
                )
            }
            return
        }
        if let stagingSpace, stagingSpace.availableBytes < stagingNeed {
            throw FSLTLError.insufficientDiskSpace(
                path: stagingParent.path, requiredBytes: stagingNeed, availableBytes: stagingSpace.availableBytes
            )
        }
        if let communitySpace, communitySpace.availableBytes < communityNeed {
            throw FSLTLError.insufficientDiskSpace(
                path: community.path, requiredBytes: communityNeed, availableBytes: communitySpace.availableBytes
            )
        }
    }

    /// Whether an installed `package_version` and a release tag name the same version.
    /// GitHub tags are sometimes written with a leading `v`; the manifest never is.
    static func sameVersion(_ installed: String, _ tag: String) -> Bool {
        func normalize(_ value: String) -> String {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return trimmed.hasPrefix("v") ? String(trimmed.dropFirst()) : trimmed
        }
        return normalize(installed) == normalize(tag)
    }

    private static func gibibytes(_ bytes: Int64) -> Double {
        Double(bytes) / (1024.0 * 1024.0 * 1024.0)
    }

    // MARK: - Parsing helpers

    public static func parseReleaseJSON(_ data: Data) throws -> FSLTLReleaseInfo {
        struct GHAsset: Decodable {
            let name: String
            let size: Int64
            let browser_download_url: String
            let digest: String?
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
                return FSLTLReleasePart(
                    name: asset.name,
                    downloadURL: url,
                    sizeBytes: asset.size,
                    sha256: sha256Hex(fromDigest: asset.digest)
                )
            }

        guard !partAssets.isEmpty else {
            throw FSLTLError.releaseMetadataFailed("No 'full.zip.sf-part*' assets found in release \(decoded.tag_name).")
        }

        return FSLTLReleaseInfo(tagName: decoded.tag_name, parts: partAssets)
    }

    /// Extracts the hash from a GitHub asset digest such as `sha256:2ce1…`. Any other algorithm, or
    /// a value that is not 64 hexadecimal digits, gives `nil` and the part is checked by size alone.
    static func sha256Hex(fromDigest digest: String?) -> String? {
        guard let digest else { return nil }
        let prefix = "sha256:"
        guard digest.lowercased().hasPrefix(prefix) else { return nil }
        let hex = digest.dropFirst(prefix.count).lowercased()
        guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { return nil }
        return hex
    }
}
