// AthenaPatchInterface -- Inspects how Athena Patch Client is installed on macOS:
// canonical path vs DMG/translocation, Homebrew Cask vs direct bundle, duplicate copies,
// and whether an updated version is already on disk waiting for a relaunch.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum AppInstallOrigin: String, Equatable, Sendable, Codable {
    /// Managed by Homebrew Cask (`/opt/homebrew/Caskroom/athena-patch-client` or `/usr/local/Caskroom/...`).
    case homebrewCask
    /// Direct `.app` bundle installed in `/Applications` or `~/Applications`.
    case directBundle
    /// Running directly from a mounted disk image under `/Volumes/...`.
    case diskImage
    /// Running from a randomized Gatekeeper App Translocation path.
    case translocated
    /// Bare executable (e.g. `swift run AthenaPatchClient` or headless CLI) with no `.app` bundle.
    case devBuild
    /// `.app` bundle launched from a non-standard location (e.g. `~/Downloads` or `~/Desktop`).
    case otherLocation
}

public struct DiscoveredAppBundle: Equatable, Sendable, Codable, Identifiable {
    public var id: String { path }
    public let path: String
    public let version: String?
    public let isRunningBundle: Bool
    public let isCanonical: Bool
    public let isMountedVolume: Bool

    public init(
        path: String,
        version: String?,
        isRunningBundle: Bool,
        isCanonical: Bool,
        isMountedVolume: Bool
    ) {
        self.path = path
        self.version = version
        self.isRunningBundle = isRunningBundle
        self.isCanonical = isCanonical
        self.isMountedVolume = isMountedVolume
    }
}

public struct AppInstallationReport: Equatable, Sendable, Codable {
    public let runningVersion: String
    public let runningBundlePath: String?
    public let diskVersionAtRunningBundle: String?
    public let origin: AppInstallOrigin
    public let homebrewCaskInstalled: Bool
    public let homebrewExecutablePath: String?
    public let discoveredBundles: [DiscoveredAppBundle]
    public let duplicateBundles: [DiscoveredAppBundle]

    /// True when the bundle on disk at `runningBundlePath` has a strictly newer version than the
    /// running process (for example, after `brew upgrade` replaced the app while it was open).
    public var needsRelaunchForDiskUpdate: Bool {
        guard let diskVersion = diskVersionAtRunningBundle else { return false }
        return SemanticVersion.isNewer(diskVersion, than: runningVersion)
    }

    public init(
        runningVersion: String,
        runningBundlePath: String?,
        diskVersionAtRunningBundle: String?,
        origin: AppInstallOrigin,
        homebrewCaskInstalled: Bool,
        homebrewExecutablePath: String?,
        discoveredBundles: [DiscoveredAppBundle],
        duplicateBundles: [DiscoveredAppBundle]
    ) {
        self.runningVersion = runningVersion
        self.runningBundlePath = runningBundlePath
        self.diskVersionAtRunningBundle = diskVersionAtRunningBundle
        self.origin = origin
        self.homebrewCaskInstalled = homebrewCaskInstalled
        self.homebrewExecutablePath = homebrewExecutablePath
        self.discoveredBundles = discoveredBundles
        self.duplicateBundles = duplicateBundles
    }
}

public struct AppInstallationInspector: Sendable {
    public static let appBundleName = "Athena Patch Client.app"
    public static let canonicalAppPath = "/Applications/\(appBundleName)"
    public static let homebrewCaskToken = "prsloan/athena/athena-patch-client"
    public static let homebrewCaskName = "athena-patch-client"

    private let home: URL
    private let fs: FileSystemReading
    private let runningBundleURL: URL?
    private let runningVersion: String
    private let systemApplicationsDirectory: URL
    private let volumesDirectory: URL
    private let caskroomDirectories: [URL]
    private let homebrewBinaries: [URL]

    public init(
        home: URL = AthenaIdentity.homeDirectory(),
        fs: FileSystemReading = LocalFileSystem(),
        runningBundleURL: URL? = AppInstallationInspector.defaultRunningBundleURL(),
        runningVersion: String = AthenaIdentity.version,
        systemApplicationsDirectory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
        volumesDirectory: URL = URL(fileURLWithPath: "/Volumes", isDirectory: true),
        caskroomDirectories: [URL] = [
            URL(fileURLWithPath: "/opt/homebrew/Caskroom", isDirectory: true),
            URL(fileURLWithPath: "/usr/local/Caskroom", isDirectory: true),
        ],
        homebrewBinaries: [URL] = [
            URL(fileURLWithPath: "/opt/homebrew/bin/brew"),
            URL(fileURLWithPath: "/usr/local/bin/brew"),
        ]
    ) {
        self.home = home
        self.fs = fs
        self.runningBundleURL = runningBundleURL
        self.runningVersion = runningVersion
        self.systemApplicationsDirectory = systemApplicationsDirectory
        self.volumesDirectory = volumesDirectory
        self.caskroomDirectories = caskroomDirectories
        self.homebrewBinaries = homebrewBinaries
    }

    public static func defaultRunningBundleURL(bundle: Bundle = .main) -> URL? {
        let url = bundle.bundleURL
        guard url.pathExtension == "app" else { return nil }
        return url
    }

    public var canonicalBundleURL: URL {
        systemApplicationsDirectory.appendingPathComponent(Self.appBundleName, isDirectory: true)
    }

    public var userApplicationsBundleURL: URL {
        home.appendingPathComponent("Applications/\(Self.appBundleName)", isDirectory: true)
    }

    public func inspect() -> AppInstallationReport {
        let canonicalPath = canonicalBundleURL.standardizedFileURL.path
        let userAppsPath = userApplicationsBundleURL.standardizedFileURL.path
        let runningPath = runningBundleURL?.standardizedFileURL.path

        let caskDir = caskroomDirectories
            .map { $0.appendingPathComponent(Self.homebrewCaskName, isDirectory: true) }
            .first { fs.directoryExists(at: $0) }
        let caskInstalled = caskDir != nil
        let brewPath = homebrewBinaries.first { fs.fileExists(at: $0) }?.path

        let diskVersion: String? = runningBundleURL.flatMap { readBundleVersion(at: $0) }

        let origin: AppInstallOrigin
        if let runningPath {
            if UpdateAgentManager.isTranslocatedPath(runningPath) {
                origin = .translocated
            } else if runningPath.hasPrefix(volumesDirectory.standardizedFileURL.path + "/") {
                origin = .diskImage
            } else if caskInstalled && runningPath == canonicalPath {
                origin = .homebrewCask
            } else if runningPath == canonicalPath || runningPath == userAppsPath {
                origin = .directBundle
            } else {
                origin = .otherLocation
            }
        } else {
            origin = .devBuild
        }

        var candidateURLs: [URL] = [
            canonicalBundleURL,
            userApplicationsBundleURL,
            home.appendingPathComponent("Downloads/\(Self.appBundleName)", isDirectory: true),
            home.appendingPathComponent("Desktop/\(Self.appBundleName)", isDirectory: true),
        ]
        if fs.directoryExists(at: volumesDirectory),
           let volumes = try? fs.contentsOfDirectory(at: volumesDirectory) {
            for volume in volumes.sorted(by: { $0.path < $1.path }) {
                let candidate = volume.appendingPathComponent(Self.appBundleName, isDirectory: true)
                if fs.directoryExists(at: candidate) {
                    candidateURLs.append(candidate)
                }
            }
        }
        if let runningBundleURL {
            candidateURLs.append(runningBundleURL)
        }

        var seenRealPaths: Set<String> = []
        var discovered: [DiscoveredAppBundle] = []
        for url in candidateURLs {
            guard fs.directoryExists(at: url) else { continue }
            let standardized = url.standardizedFileURL.path
            let realPath = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard seenRealPaths.insert(realPath).inserted else { continue }
            let isMounted = standardized.hasPrefix(volumesDirectory.standardizedFileURL.path + "/")
            let isCanonical = standardized == canonicalPath
            let isRunning = runningPath.map {
                URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path == realPath
            } ?? false
            discovered.append(DiscoveredAppBundle(
                path: standardized,
                version: readBundleVersion(at: url),
                isRunningBundle: isRunning,
                isCanonical: isCanonical,
                isMountedVolume: isMounted
            ))
        }

        let hasCanonical = discovered.contains(where: \.isCanonical)
        let duplicates: [DiscoveredAppBundle]
        if discovered.count > 1 {
            if hasCanonical {
                duplicates = discovered.filter { !$0.isCanonical }
            } else if let runningPath {
                duplicates = discovered.filter { $0.path != runningPath }
            } else {
                duplicates = Array(discovered.dropFirst())
            }
        } else {
            duplicates = []
        }

        return AppInstallationReport(
            runningVersion: runningVersion,
            runningBundlePath: runningPath,
            diskVersionAtRunningBundle: diskVersion,
            origin: origin,
            homebrewCaskInstalled: caskInstalled,
            homebrewExecutablePath: brewPath,
            discoveredBundles: discovered,
            duplicateBundles: duplicates
        )
    }

    /// Reads `CFBundleShortVersionString` directly from `bundleURL/Contents/Info.plist`.
    public func readBundleVersion(at bundleURL: URL) -> String? {
        let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? fs.readData(at: plistURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return dict["CFBundleShortVersionString"] as? String
    }

    /// Reads `CFBundleIdentifier` directly from `bundleURL/Contents/Info.plist`.
    public func readBundleIdentifier(at bundleURL: URL) -> String? {
        let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? fs.readData(at: plistURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return dict["CFBundleIdentifier"] as? String
    }
}
