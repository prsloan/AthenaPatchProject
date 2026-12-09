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
    public static let version = "0.1.0"
    public static let supportFolderName = "AthenaPatch"
    public static let tagline = "A wise open-source patching tool for Windows games on Apple Silicon"
    /// Bundle identifier of the SwiftUI app (kept here so packaging and the app agree on one value).
    public static let bundleIdentifier = "com.prsloan.athena-patch-client"
    public static let repositorySlug = "prsloan/AthenaPatchProject"
    public static let releasesURL = URL(string: "https://github.com/\(repositorySlug)/releases")!
    public static let payloadIndexURL = URL(string: "https://github.com/\(repositorySlug)/releases/latest/download/payloads-manifest.json")!

    public static func homeDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let override = environment["ATHENA_PATCH_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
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
