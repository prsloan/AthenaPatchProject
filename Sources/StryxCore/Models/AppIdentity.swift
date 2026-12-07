// StryxCore -- Application identity, paths, and constants.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Central branding and filesystem roots for Stryx.
/// All paths can be overridden via `STRYX_HOME` for hermetic unit/integration tests.
public enum StryxIdentity {
    public static let appName = "Stryx"
    public static let tagline = "A wise open-source patching tool for Windows games on Apple Silicon"
    public static let bundleIdentifier = "com.prsloan.stryx"
    public static let repositorySlug = "prsloan/Stryx"
    public static let releasesURL = URL(string: "https://github.com/\(repositorySlug)/releases")!

    public static func homeDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let override = environment["STRYX_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    public static func supportDirectory(home: URL = homeDirectory()) -> URL {
        home.appendingPathComponent("Library/Application Support/\(appName)", isDirectory: true)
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
}
