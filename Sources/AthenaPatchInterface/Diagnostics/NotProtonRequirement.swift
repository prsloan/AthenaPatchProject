// AthenaPatchInterface -- Minimum NotProton version requirement & installation probe.
// Athena Patch relies on NotProton 1.3.0+'s plugin host (`plugin-host.dylib`) and plugin
// descriptor fields (`group`, `improves`, `needed_for`, `patch`) to integrate with Steam.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum NotProtonInstallationStatus: Equatable, Sendable {
    case missing
    case outdated(installedVersion: String?, minimumVersion: String)
    case supported(version: String)

    public var isSupported: Bool {
        if case .supported = self { return true }
        return false
    }
}

public struct NotProtonRequirement: Sendable {
    public static let minimumVersion = "1.3.0"
    public static let releasesURL = "https://github.com/NotProtonNot/NotProton/releases"
    public static let pluginHostFileName = "plugin-host.dylib"
    public static let dylibVersionFileName = "dylib.version"
    public static let installBuildFileName = "install-build.json"

    private struct InstallBuildRecord: Decodable {
        let version: String?
    }

    public struct SemanticVersion: Equatable, Comparable, Sendable {
        public let major: Int
        public let minor: Int
        public let patch: Int
        public let isPrerelease: Bool

        public init(major: Int, minor: Int, patch: Int, isPrerelease: Bool = false) {
            self.major = major
            self.minor = minor
            self.patch = patch
            self.isPrerelease = isPrerelease
        }

        public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
            if lhs.major != rhs.major { return lhs.major < rhs.major }
            if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
            if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
            return lhs.isPrerelease && !rhs.isPrerelease
        }

        public static func parse(_ raw: String) -> SemanticVersion? {
            var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
                trimmed.removeFirst()
            }
            guard !trimmed.isEmpty else { return nil }

            // Strip SemVer build metadata (`+...`) before inspecting pre-release (`-...`).
            let withoutBuild = trimmed.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? trimmed
            let preParts = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            let core = String(preParts[0])
            let isPrerelease = preParts.count > 1 && !preParts[1].isEmpty

            let components = core.split(separator: ".", omittingEmptySubsequences: false)
            guard (1...3).contains(components.count) else { return nil }

            var nums: [Int] = []
            nums.reserveCapacity(3)
            for part in components {
                guard !part.isEmpty, part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber),
                      let value = Int(part) else {
                    return nil
                }
                nums.append(value)
            }
            while nums.count < 3 { nums.append(0) }

            return SemanticVersion(major: nums[0], minor: nums[1], patch: nums[2], isPrerelease: isPrerelease)
        }
    }

    public static func notProtonDirectory(home: URL = AthenaIdentity.homeDirectory()) -> URL {
        home.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
    }

    public static func pluginHostURL(home: URL = AthenaIdentity.homeDirectory()) -> URL {
        notProtonDirectory(home: home).appendingPathComponent(pluginHostFileName)
    }

    public static func isVersion(_ installed: String, atLeast minimum: String = minimumVersion) -> Bool {
        guard let installedVer = SemanticVersion.parse(installed),
              let minimumVer = SemanticVersion.parse(minimum) else {
            return false
        }
        return installedVer >= minimumVer
    }

    /// Reads NotProton's deployed version string from `dylib.version`, falling back to `install-build.json`.
    public static func installedVersion(
        in notProtonDir: URL,
        fs: FileSystemReading = LocalFileSystem()
    ) -> String? {
        let dylibVersionURL = notProtonDir.appendingPathComponent(dylibVersionFileName)
        if let raw = readTrimmedText(at: dylibVersionURL, fs: fs) {
            return raw
        }

        let buildRecordURL = notProtonDir.appendingPathComponent(installBuildFileName)
        if let data = try? fs.readData(at: buildRecordURL),
           let record = try? JSONDecoder().decode(InstallBuildRecord.self, from: data),
           let version = record.version?.trimmingCharacters(in: .whitespacesAndNewlines),
           !version.isEmpty {
            return version
        }

        return nil
    }

    public static func evaluate(
        home: URL = AthenaIdentity.homeDirectory(),
        fs: FileSystemReading = LocalFileSystem()
    ) -> NotProtonInstallationStatus {
        let dir = notProtonDirectory(home: home)
        guard fs.directoryExists(at: dir) else {
            return .missing
        }

        let version = installedVersion(in: dir, fs: fs)
        let hostPresent = fs.fileExists(at: dir.appendingPathComponent(pluginHostFileName))

        if let version {
            if !isVersion(version, atLeast: minimumVersion) {
                return .outdated(installedVersion: version, minimumVersion: minimumVersion)
            }
            return hostPresent ? .supported(version: version) : .missing
        }

        return hostPresent
            ? .outdated(installedVersion: nil, minimumVersion: minimumVersion)
            : .missing
    }

    /// Consistent actionable error message when NotProton is missing or below the minimum version.
    public static func failureMessage(for status: NotProtonInstallationStatus, directory: URL) -> String? {
        switch status {
        case .supported:
            return nil
        case .missing:
            return "NotProton \(minimumVersion) or newer (with \(pluginHostFileName)) was not found in \(directory.path). Install NotProton \(minimumVersion)+ first."
        case .outdated(let installed, let minimum):
            if let installed {
                return "NotProton v\(installed) is installed, but Athena Patch requires NotProton \(minimum) or newer for its Steam plugin interface. Update NotProton to \(minimum)+ first."
            }
            return "Could not verify the installed NotProton version in \(directory.path). Athena Patch requires NotProton \(minimum) or newer for its Steam plugin interface."
        }
    }

    private static func readTrimmedText(at url: URL, fs: FileSystemReading) -> String? {
        guard let data = try? fs.readData(at: url),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
