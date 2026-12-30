// AthenaPatchInterface -- Application identity, paths, and constants.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Central branding and filesystem roots for the Athena Patch Project.
/// All paths can be overridden via `ATHENA_PATCH_HOME` for hermetic unit/integration tests.
public enum AthenaIdentity {
    public static let projectName = "Athena Patch Project"
    /// Frontend-neutral product name. Use this for anything the library itself writes (profile
    /// headers, logs), since the caller may be the CLI or a third-party tool rather than the GUI.
    public static let productName = "Athena Patch"
    public static let interfaceName = "Athena Patch Interface"
    /// Display name of the SwiftUI app. Only the GUI frontend should present this.
    public static let clientName = "Athena Patch Client"
    public static let cliName = "athena-patch"
    public static let version = "0.5.1"
    public static let supportFolderName = "AthenaPatch"
    public static let tagline = "A wise open-source patching tool for Windows games on Apple Silicon"
    /// Bundle identifier of the SwiftUI app (kept here so packaging and the app agree on one value).
    public static let bundleIdentifier = "com.prsloan.athena-patch-client"
    public static let repositorySlug = "prsloan/AthenaPatchProject"
    public static let releasesURL = URL(string: "https://github.com/\(repositorySlug)/releases")!
    public static let issuesURL = URL(string: "https://github.com/\(repositorySlug)/issues")!
    public static let newIssueURL = URL(string: "https://github.com/\(repositorySlug)/issues/new")!
    /// Latest-release manifest URL used for update checks (`releases/latest`).
    public static let payloadIndexURL = URL(string: "https://github.com/\(repositorySlug)/releases/latest/download/payloads-manifest.json")!

    /// Version-pinned payload manifest URL for a specific app version (e.g. `v0.3.0`), ensuring
    /// downloaded payloads match the running app's bundled `games/*.json` manifests and checksums.
    public static func payloadIndexURL(forVersion version: String = AthenaIdentity.version) -> URL {
        let tag = version.hasPrefix("v") ? version : "v\(version)"
        return releaseAssetURL(tag: tag, fileName: "payloads-manifest.json")
    }

    public static func releaseAssetURL(tag: String, fileName: String) -> URL {
        releasesURL
            .appendingPathComponent("download")
            .appendingPathComponent(tag)
            .appendingPathComponent(fileName)
    }

    public static func releasePageURL(tag: String) -> URL {
        releasesURL
            .appendingPathComponent("tag")
            .appendingPathComponent(tag)
    }

    public static func homeDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let override = environment["ATHENA_PATCH_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// Folder used in place of the Darwin user cache folder when `home` is not the real home,
    /// relative to that home.
    public static let scratchDarwinUserCacheRelativePath = "Library/Caches/DarwinUserCache"

    /// The Darwin user cache folder for `home`. MoltenVK keeps its shader cache here.
    ///
    /// macOS gives each account one such folder (`getconf DARWIN_USER_CACHE_DIR`). It sits outside
    /// the home directory, so overriding the home does not move it. To keep a run against a scratch
    /// home from reading or writing the real shader cache, any `home` other than the real one gets
    /// a folder of its own under that home instead.
    ///
    /// - Parameters:
    ///   - home: The home directory the caller is working against.
    ///   - realHome: The account's actual home directory. Injectable for tests.
    ///   - systemDirectory: The real Darwin user cache folder. Injectable for tests.
    /// - Returns: `systemDirectory` when `home` is the real home (which may be `nil` if the system
    ///   cannot report it), otherwise `scratchDarwinUserCacheRelativePath` under `home`.
    public static func darwinUserCacheDirectory(
        home: URL = homeDirectory(),
        realHome: URL = FileManager.default.homeDirectoryForCurrentUser,
        systemDirectory: URL? = systemDarwinUserCacheDirectory()
    ) -> URL? {
        if home.standardizedFileURL.path == realHome.standardizedFileURL.path {
            return systemDirectory
        }
        return home.appendingPathComponent(scratchDarwinUserCacheRelativePath, isDirectory: true)
    }

    /// The account's real Darwin user cache folder, straight from the system. Prefer
    /// `darwinUserCacheDirectory(home:)`, which respects a scratch home.
    public static func systemDarwinUserCacheDirectory() -> URL? {
        #if canImport(Darwin)
        let length = confstr(_CS_DARWIN_USER_CACHE_DIR, nil, 0)
        guard length > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: length)
        guard confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, length) > 0 else { return nil }
        return URL(fileURLWithPath: String(cString: buffer), isDirectory: true)
        #else
        return nil
        #endif
    }

    public static func supportDirectory(home: URL = homeDirectory()) -> URL {
        home.appendingPathComponent("Library/Application Support/\(supportFolderName)", isDirectory: true)
    }

    public static func profilesDirectory(home: URL = homeDirectory()) -> URL {
        supportDirectory(home: home).appendingPathComponent("profiles", isDirectory: true)
    }

    public static func backupsDirectory(home: URL = homeDirectory()) -> URL {
        supportDirectory(home: home).appendingPathComponent("backups", isDirectory: true)
    }

    public static func logsDirectory(home: URL = homeDirectory()) -> URL {
        supportDirectory(home: home).appendingPathComponent("logs", isDirectory: true)
    }

    public static func payloadsDirectory(home: URL = homeDirectory()) -> URL {
        supportDirectory(home: home).appendingPathComponent("payloads", isDirectory: true)
    }

    public static func prefixesDirectory(home: URL = homeDirectory()) -> URL {
        supportDirectory(home: home).appendingPathComponent("prefixes", isDirectory: true)
    }

    /// Small JSON records the library needs to undo something later (for example what VATSIM Mode
    /// changed). Shared by every frontend, unlike a GUI's `UserDefaults`.
    public static func stateDirectory(home: URL = homeDirectory()) -> URL {
        supportDirectory(home: home).appendingPathComponent("state", isDirectory: true)
    }
}
