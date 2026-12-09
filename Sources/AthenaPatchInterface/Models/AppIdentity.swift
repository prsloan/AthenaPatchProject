// AthenaPatchInterface -- Application identity, paths, and constants.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Central branding and filesystem roots for the Athena Patch Project.
/// All paths can be overridden via `ATHENA_PATCH_HOME` for hermetic unit/integration tests.
public enum AthenaIdentity {
    public static let projectName = "Athena Patch Project"
    public static let interfaceName = "Athena Patch Interface"
    public static let clientName = "Athena Patch Client"
    public static let cliName = "athena-patch"
    public static let version = "0.1.0"
    public static let supportFolderName = "AthenaPatch"
    public static let tagline = "A wise open-source patching tool for Windows games on Apple Silicon"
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
}
