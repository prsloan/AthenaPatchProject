// AthenaPatchInterface -- Minimum NotProton version requirement & installation probe.
// Athena Patch relies on NotProton 1.3.0+'s plugin host (`plugin-host.dylib`) and plugin
// descriptor fields (`group`, `improves`, `needed_for`, `patch`) to integrate with Steam.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// What Athena Patch found in NotProton's support folder, measured against the minimum version.
///
/// Only a version that was read *and* compares below the minimum is `.outdated`. A version that
/// cannot be read or parsed is `.unverified`, never "too old": NotProton built from source installs
/// `plugin-host.dylib` without writing any version file.
public enum NotProtonInstallationStatus: Equatable, Sendable {
    /// No NotProton support folder, or nothing recognisable inside it.
    case notInstalled
    /// The recorded version is new enough but `plugin-host.dylib` is gone, so the install needs repair.
    case pluginHostMissing(version: String)
    /// The recorded version is below the minimum.
    case outdated(installedVersion: String)
    /// `plugin-host.dylib` is present but no version could be read. `rawVersion` is the text that
    /// did not parse, or `nil` when no version file exists. Plugin installs are allowed.
    case unverified(rawVersion: String?)
    case supported(version: String)
}

/// The result of probing one NotProton support folder.
public struct NotProtonInstallation: Equatable, Sendable {
    public let directory: URL
    public let status: NotProtonInstallationStatus
    /// Whether `plugin-host.dylib` is in `directory`, whatever the version says.
    public let pluginHostPresent: Bool

    public init(directory: URL, status: NotProtonInstallationStatus, pluginHostPresent: Bool) {
        self.directory = directory
        self.status = status
        self.pluginHostPresent = pluginHostPresent
    }

    /// Why Athena Patch must not write plugins into this install, with what the user should do
    /// about it, or `nil` when plugin installs may go ahead (`.supported` and `.unverified`).
    public var failureMessage: String? {
        let minimum = NotProtonRequirement.minimumVersion
        switch status {
        case .supported, .unverified:
            return nil
        case .notInstalled:
            return "NotProton \(minimum) or newer was not found in \(directory.path). Install NotProton \(minimum)+ first."
        case .pluginHostMissing(let version):
            return "NotProton \(version) is installed, but \(NotProtonRequirement.pluginHostFileName) is missing from \(directory.path). Reinstall or repair NotProton from its app."
        case .outdated(let installed):
            return "NotProton \(installed) is installed, but Athena Patch requires NotProton \(minimum) or newer for its Steam plugin interface. Update NotProton to \(minimum)+ first."
        }
    }

    /// A caution for an install that is allowed but could not be confirmed as new enough.
    public var warningMessage: String? {
        guard case .unverified(let rawVersion) = status else { return nil }
        let minimum = NotProtonRequirement.minimumVersion
        let found = rawVersion.map { "its version reads \"\($0)\"" } ?? "it has no version file"
        return "\(NotProtonRequirement.pluginHostFileName) is installed in \(directory.path), but \(found), so Athena Patch cannot confirm it is NotProton \(minimum) or newer. If Athena's plugins do not appear in Steam, update NotProton."
    }

    /// A caution for after a change that only works through NotProton plugins was saved anyway,
    /// such as an `.env` profile edit: the change is on disk, but the game will not see it until
    /// NotProton is usable. `nil` when plugin installs are allowed.
    ///
    /// - Parameter subject: What relies on the plugins, usually the game's title.
    public func pluginDependencyWarning(subject: String) -> String? {
        guard let failureMessage else { return nil }
        return "\(subject) relies on NotProton plugins, so this will not take full effect in game yet. \(failureMessage)"
    }
}

public extension GameManifest {
    /// Whether this game's fix only takes full effect when NotProton loads Athena's plugins.
    ///
    /// True when the fix is itself a plugin descriptor, when it needs a per-game descriptor
    /// (`.runnerStack`), or when it ships `.env` settings, which the runtime hook, a NotProton
    /// plugin, applies at launch. A fix made only of files copied into the game folder does not.
    var reliesOnNotProtonPlugins: Bool {
        strategy == .notProtonPlugin
            || strategy == .runnerStack
            || !(sharedPlugins ?? []).isEmpty
            || !defaultEnv.isEmpty
            || !hardwareRules.isEmpty
    }
}

/// A NotProton version, compared number by number.
///
/// Deliberately tolerant: it reads the leading dotted number of whatever NotProton wrote and
/// ignores the rest, so `v1.3.0`, `1.3`, `1.3.0.1`, `1.3.0-rc.1` and `1.3.0 (abc123)` all parse.
struct NotProtonVersion: Equatable, Comparable, Sendable, CustomStringConvertible {
    let components: [Int]

    init(_ components: Int...) {
        self.components = components
    }

    /// `nil` unless `raw` starts (after an optional `v`) with dot-separated ASCII numbers.
    init?(parsing raw: String) {
        var text = Substring(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        if text.hasPrefix("v") || text.hasPrefix("V") {
            text = text.dropFirst()
        }
        // Stop at a pre-release (`-rc.1`), build metadata (`+42`) or trailing note (` (abc123)`).
        let core = text.prefix { $0 != "-" && $0 != "+" && !$0.isWhitespace }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty,
                  part.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
                  let value = Int(part) else {
                return nil
            }
            numbers.append(value)
        }
        guard !numbers.isEmpty else { return nil }
        components = numbers
    }

    var description: String {
        components.map(String.init).joined(separator: ".")
    }

    static func == (lhs: NotProtonVersion, rhs: NotProtonVersion) -> Bool {
        !(lhs < rhs) && !(rhs < lhs)
    }

    /// Missing trailing components count as zero, so `1.3` equals `1.3.0`.
    static func < (lhs: NotProtonVersion, rhs: NotProtonVersion) -> Bool {
        for index in 0..<max(lhs.components.count, rhs.components.count) {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right { return left < right }
        }
        return false
    }
}

public enum NotProtonRequirement {
    /// The first NotProton release with `plugin-host.dylib` and the plugin fields Athena writes.
    static let minimum = NotProtonVersion(1, 3, 0)
    public static let minimumVersion = minimum.description
    public static let releasesURL = "https://github.com/NotProtonNot/NotProton/releases"
    public static let pluginHostFileName = "plugin-host.dylib"
    static let dylibVersionFileName = "dylib.version"
    static let installBuildFileName = "install-build.json"

    private struct InstallBuildRecord: Decodable {
        let version: String?
    }

    /// NotProton's folder, relative to the user's home. NotProton resolves the paths in a plugin
    /// descriptor (`requires =`, `prelaunch =`) against the home directory, so they start with this.
    static let homeRelativePath = "Library/Application Support/notproton"
    static let pluginsDirectoryName = "plugins"

    public static func notProtonDirectory(home: URL = AthenaIdentity.homeDirectory()) -> URL {
        home.appendingPathComponent(homeRelativePath, isDirectory: true)
    }

    /// The shared folder NotProton loads plugin descriptors (`.conf`) and their dylibs from.
    public static func pluginsDirectory(home: URL = AthenaIdentity.homeDirectory()) -> URL {
        notProtonDirectory(home: home).appendingPathComponent(pluginsDirectoryName, isDirectory: true)
    }

    /// The home-relative path a plugin descriptor uses to name `fileName` in the plugins folder.
    public static func pluginRelativePath(forFile fileName: String) -> String {
        "\(homeRelativePath)/\(pluginsDirectoryName)/\(fileName)"
    }

    /// The descriptor line that makes a plugin depend on `fileName` in the plugins folder.
    public static func requiresLine(forPluginFile fileName: String) -> String {
        "requires = \(pluginRelativePath(forFile: fileName))"
    }

    public static func pluginHostURL(home: URL = AthenaIdentity.homeDirectory()) -> URL {
        notProtonDirectory(home: home).appendingPathComponent(pluginHostFileName)
    }

    /// Probes the NotProton install under `home` and measures it against `minimumVersion`.
    public static func probe(
        home: URL = AthenaIdentity.homeDirectory(),
        fs: FileSystemReading = LocalFileSystem()
    ) -> NotProtonInstallation {
        let directory = notProtonDirectory(home: home)
        guard fs.directoryExists(at: directory) else {
            return NotProtonInstallation(directory: directory, status: .notInstalled, pluginHostPresent: false)
        }

        let hostPresent = fs.fileExists(at: directory.appendingPathComponent(pluginHostFileName))
        let recorded = recordedVersions(in: directory, fs: fs)
        // Nothing parsed: either no version file (a source build) or text Athena cannot read.
        var status: NotProtonInstallationStatus = hostPresent ? .unverified(rawVersion: recorded.first) : .notInstalled

        // The first source that parses wins, so a damaged `dylib.version` does not mask a good record.
        for raw in recorded {
            guard let version = NotProtonVersion(parsing: raw) else { continue }
            let shown = displayVersion(raw)
            if version < minimum {
                status = .outdated(installedVersion: shown)
            } else {
                status = hostPresent ? .supported(version: shown) : .pluginHostMissing(version: shown)
            }
            break
        }

        return NotProtonInstallation(directory: directory, status: status, pluginHostPresent: hostPresent)
    }

    /// The version strings NotProton's installer recorded, most authoritative first: `dylib.version`,
    /// then `install-build.json`. Its app writes both from the same value; a source build writes neither.
    static func recordedVersions(in directory: URL, fs: FileSystemReading) -> [String] {
        var found: [String] = []
        if let text = trimmedText(at: directory.appendingPathComponent(dylibVersionFileName), fs: fs) {
            found.append(text)
        }
        if let data = try? fs.readData(at: directory.appendingPathComponent(installBuildFileName)),
           let record = try? JSONDecoder().decode(InstallBuildRecord.self, from: data),
           let version = record.version?.trimmingCharacters(in: .whitespacesAndNewlines),
           !version.isEmpty {
            found.append(version)
        }
        return found
    }

    /// The recorded text without a leading `v`, so callers can prefix their own.
    private static func displayVersion(_ raw: String) -> String {
        raw.hasPrefix("v") || raw.hasPrefix("V") ? String(raw.dropFirst()) : raw
    }

    private static func trimmedText(at url: URL, fs: FileSystemReading) -> String? {
        guard let data = try? fs.readData(at: url),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
