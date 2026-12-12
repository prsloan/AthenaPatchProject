// AthenaPatchInterface -- Locates MSFS 2024's Packages/Community folder and installs, inspects, and removes
// add-on packages in it. Shared by every add-on that ships a Community package (FSLTL Base Models,
// the BeyondATC toolbar), so "where is Community" and "replace a package safely" are each decided once.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum MSFSCommunityPackageError: Error, LocalizedError, Equatable, Sendable {
    case notAPackage(String)

    public var errorDescription: String? {
        switch self {
        case .notAPackage(let detail):
            return "Not a Microsoft Flight Simulator package: \(detail)"
        }
    }
}

public struct MSFSCommunityPackages: Sendable {
    /// Files every MSFS package has at its root. The sim ignores a folder without them.
    public static let requiredPackageFiles = ["manifest.json", "layout.json"]

    private let fs: FileSystemProtocol
    private let simConnectManager: SimConnectManager
    private let userCfg: MSFSUserCfgManager

    public init(
        fs: FileSystemProtocol = LocalFileSystem(),
        simConnectManager: SimConnectManager? = nil,
        userCfg: MSFSUserCfgManager? = nil
    ) {
        self.fs = fs
        self.simConnectManager = simConnectManager ?? SimConnectManager(fs: fs)
        self.userCfg = userCfg ?? MSFSUserCfgManager(fs: fs)
    }

    // MARK: - Locating Community

    /// The folder holding `Community` and `Official`.
    ///
    /// MSFS records it as `InstalledPackagesPath` in `UserCfg.opt`, and a user can move it to another
    /// drive. That setting wins when it points at a folder that exists. Otherwise this is the default
    /// `Packages` folder beside `UserCfg.opt`, which is where the sim creates it on first launch.
    public func packagesDirectory(inPrefix msfsPrefix: URL) -> URL? {
        guard let appData = simConnectManager.msfsAppDataDirectory(inPrefix: msfsPrefix) else {
            return nil
        }
        let configured = userCfg.inspect(at: appData.appendingPathComponent("UserCfg.opt")).installedPackagesPath
        if let configured, !configured.isEmpty,
           let url = Self.urlInPrefix(forWindowsPath: configured, prefix: msfsPrefix, fs: fs),
           fs.directoryExists(at: url) {
            return url
        }
        let defaultPackages = appData.appendingPathComponent("Packages", isDirectory: true)
        return fs.directoryExists(at: defaultPackages) ? defaultPackages : nil
    }

    /// `Packages/Community`. The folder itself may not exist yet; its parent does.
    public func communityDirectory(inPrefix msfsPrefix: URL) -> URL? {
        packagesDirectory(inPrefix: msfsPrefix)?.appendingPathComponent("Community", isDirectory: true)
    }

    /// Maps a Windows path as the sim wrote it (`C:\users\…` or `D:/MSFS/Packages`) to the file it
    /// names on this Mac. `C:` is the prefix's `drive_c`; other letters are followed through
    /// `dosdevices`. Returns `nil` for a path with no drive letter or a letter Wine has not mapped.
    public static func urlInPrefix(forWindowsPath path: String, prefix: URL, fs: FileSystemReading) -> URL? {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let characters = Array(normalized)
        guard characters.count >= 2, characters[0].isLetter, characters[0].isASCII, characters[1] == ":" else {
            return nil
        }
        let letter = String(characters[0]).lowercased()
        let driveRoot: URL
        if letter == "c" {
            driveRoot = prefix.appendingPathComponent("drive_c", isDirectory: true)
        } else {
            let device = prefix.appendingPathComponent("dosdevices/\(letter):", isDirectory: true)
            guard fs.directoryExists(at: device) else { return nil }
            driveRoot = device.resolvingSymlinksInPath()
        }
        return normalized.dropFirst(2)
            .split(separator: "/", omittingEmptySubsequences: true)
            .reduce(driveRoot) { $0.appendingPathComponent(String($1), isDirectory: true) }
    }

    // MARK: - Inspecting a package

    public func packageDirectory(named name: String, in community: URL) -> URL {
        community.appendingPathComponent(name, isDirectory: true)
    }

    /// Whether `directory` has every file in `requiredFiles` at its root.
    public func isPackage(at directory: URL, requiring requiredFiles: [String] = requiredPackageFiles) -> Bool {
        requiredFiles.allSatisfy { fs.fileExists(at: directory.appendingPathComponent($0)) }
    }

    /// Finds the package inside something a user or an archive handed over: `directory` itself, or
    /// one folder down, because archives often wrap the package in a folder of the same name.
    public func packageRoot(in directory: URL, requiring requiredFiles: [String] = requiredPackageFiles) -> URL? {
        if isPackage(at: directory, requiring: requiredFiles) {
            return directory
        }
        guard let children = try? fs.contentsOfDirectory(at: directory) else {
            return nil
        }
        return children
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .first { fs.directoryExists(at: $0) && isPackage(at: $0, requiring: requiredFiles) }
    }

    /// Reads `"package_version"` from a package's `manifest.json`.
    public func packageVersion(at packageDirectory: URL) -> String? {
        Self.readPackageVersion(from: packageDirectory.appendingPathComponent("manifest.json"), fs: fs)
    }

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

    // MARK: - Installing and removing

    /// Where a package is unpacked or copied before it replaces the installed one. It sits inside
    /// `Community` so the final step is a rename on one volume, not a copy.
    public func stagingDirectory(forPackageNamed name: String, in community: URL) -> URL {
        community.appendingPathComponent(".\(name).athena-staging", isDirectory: true)
    }

    private func previousDirectory(forPackageNamed name: String, in community: URL) -> URL {
        community.appendingPathComponent(".\(name).athena-previous", isDirectory: true)
    }

    /// Makes `stagedPackage` the installed `Community/<name>`.
    ///
    /// The staged folder is checked first, and the installed package is only set aside, not deleted,
    /// until the new one is in place. So a bad archive or a failed move leaves the working install as it was.
    ///
    /// - Throws: `MSFSCommunityPackageError.notAPackage` when `stagedPackage` lacks `requiredFiles`.
    public func replacePackage(
        named name: String,
        withStagedPackageAt stagedPackage: URL,
        in community: URL,
        requiring requiredFiles: [String] = requiredPackageFiles
    ) throws {
        guard isPackage(at: stagedPackage, requiring: requiredFiles) else {
            throw MSFSCommunityPackageError.notAPackage(
                "\(requiredFiles.joined(separator: " and ")) not found at the top of '\(stagedPackage.lastPathComponent)'."
            )
        }
        let target = packageDirectory(named: name, in: community)
        let previous = previousDirectory(forPackageNamed: name, in: community)
        try fs.removeItem(at: previous)

        let hadPrevious = fs.directoryExists(at: target)
        if hadPrevious {
            try fs.moveItem(from: target, to: previous)
        }
        do {
            try fs.moveItem(from: stagedPackage, to: target)
        } catch {
            if hadPrevious {
                try? fs.moveItem(from: previous, to: target)
            }
            throw error
        }
        if hadPrevious {
            try? fs.removeItem(at: previous)
        }
    }

    public func removePackage(named name: String, in community: URL) throws {
        try fs.removeItem(at: packageDirectory(named: name, in: community))
    }
}
