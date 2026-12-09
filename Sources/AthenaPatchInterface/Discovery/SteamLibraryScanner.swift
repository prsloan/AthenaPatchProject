// AthenaPatchInterface -- Steam library discovery (VDF/ACF) and declarative GameCatalog loading.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Loads declarative `games/*.json` manifests from disk.
public struct GameCatalog: Equatable, Sendable {
    public let manifests: [GameManifest]

    public init(manifests: [GameManifest]) {
        self.manifests = manifests.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    public static func load(from directory: URL, fs: FileSystemReading = LocalFileSystem()) throws -> GameCatalog {
        guard fs.directoryExists(at: directory) else { return GameCatalog(manifests: []) }
        let decoder = JSONDecoder()
        let files = try fs.contentsOfDirectory(at: directory)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var loaded: [GameManifest] = []
        for file in files {
            let data = try fs.readData(at: file)
            let manifest = try decoder.decode(GameManifest.self, from: data)
            try manifest.validate()
            loaded.append(manifest)
        }
        return GameCatalog(manifests: loaded)
    }

    /// Loads every manifest that decodes and validates, and reports the ones that do not.
    ///
    /// Use this for interactive frontends, where one bad file should cost the user that one game
    /// rather than the whole library. `load(from:fs:)` stays strict for the CLI, CI, and tests.
    public static func loadSkippingInvalid(
        from directory: URL,
        fs: FileSystemReading = LocalFileSystem()
    ) -> CatalogLoadResult {
        guard fs.directoryExists(at: directory) else {
            return CatalogLoadResult(
                catalog: GameCatalog(manifests: []),
                issues: [CatalogLoadIssue(fileName: directory.path, reason: "Manifest directory does not exist.")]
            )
        }
        let files: [URL]
        do {
            files = try fs.contentsOfDirectory(at: directory)
                .filter { $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch {
            return CatalogLoadResult(
                catalog: GameCatalog(manifests: []),
                issues: [CatalogLoadIssue(fileName: directory.path, reason: error.localizedDescription)]
            )
        }
        let decoder = JSONDecoder()
        var loaded: [GameManifest] = []
        var issues: [CatalogLoadIssue] = []
        for file in files {
            do {
                let manifest = try decoder.decode(GameManifest.self, from: try fs.readData(at: file))
                try manifest.validate()
                loaded.append(manifest)
            } catch {
                issues.append(CatalogLoadIssue(fileName: file.lastPathComponent, reason: error.localizedDescription))
            }
        }
        return CatalogLoadResult(catalog: GameCatalog(manifests: loaded), issues: issues)
    }

    public func manifest(forAppId appId: UInt32) -> GameManifest? {
        manifests.first { $0.steamAppId == appId }
    }
}

/// One manifest (or the manifest directory itself) that could not be loaded.
public struct CatalogLoadIssue: Equatable, Sendable {
    /// The manifest's file name, or the directory path when the directory itself was unreadable.
    public let fileName: String
    public let reason: String

    public init(fileName: String, reason: String) {
        self.fileName = fileName
        self.reason = reason
    }
}

/// Outcome of `GameCatalog.loadSkippingInvalid`: the usable catalog plus everything that was skipped.
public struct CatalogLoadResult: Equatable, Sendable {
    public let catalog: GameCatalog
    public let issues: [CatalogLoadIssue]

    public init(catalog: GameCatalog, issues: [CatalogLoadIssue]) {
        self.catalog = catalog
        self.issues = issues
    }
}

/// Scans Steam's `libraryfolders.vdf` and `appmanifest_*.acf` files to find installed games
/// without requiring Steam to be running or launching subprocesses.
public struct SteamLibraryScanner: GameDiscovering {
    private let steamRoots: [URL]
    private let fs: FileSystemReading

    public init(
        steamRoots: [URL] = [
            AthenaIdentity.homeDirectory().appendingPathComponent("Library/Application Support/Steam", isDirectory: true),
        ],
        fs: FileSystemReading = LocalFileSystem()
    ) {
        self.steamRoots = steamRoots
        self.fs = fs
    }

    public func scanInstalledGames() throws -> [InstalledGame] {
        var libraryPaths: [URL] = []
        var seenLibraries = Set<String>()

        for root in steamRoots {
            let vdfURL = root.appendingPathComponent("steamapps/libraryfolders.vdf")
            if fs.fileExists(at: vdfURL), let text = String(data: try fs.readData(at: vdfURL), encoding: .utf8) {
                for path in Self.parseLibraryPaths(fromVDF: text) {
                    let url = URL(fileURLWithPath: path, isDirectory: true)
                    if seenLibraries.insert(url.standardizedFileURL.path).inserted {
                        libraryPaths.append(url)
                    }
                }
            }
            if seenLibraries.insert(root.standardizedFileURL.path).inserted {
                libraryPaths.append(root)
            }
        }

        var games: [InstalledGame] = []
        var seenAppIds = Set<UInt32>()

        for lib in libraryPaths {
            let steamapps = lib.appendingPathComponent("steamapps", isDirectory: true)
            guard fs.directoryExists(at: steamapps) else { continue }
            let entries = (try? fs.contentsOfDirectory(at: steamapps)) ?? []
            for file in entries where file.lastPathComponent.hasPrefix("appmanifest_") && file.pathExtension == "acf" {
                guard let data = try? fs.readData(at: file),
                      let text = String(data: data, encoding: .utf8),
                      let parsed = Self.parseAppManifest(acfText: text) else {
                    continue
                }
                guard seenAppIds.insert(parsed.appId).inserted else { continue }
                let installDir = steamapps
                    .appendingPathComponent("common", isDirectory: true)
                    .appendingPathComponent(parsed.installDir, isDirectory: true)
                let pfx = steamapps
                    .appendingPathComponent("compatdata/\(parsed.appId)/pfx", isDirectory: true)
                games.append(InstalledGame(
                    steamAppId: parsed.appId,
                    name: parsed.name,
                    installDirectory: installDir,
                    compatDataPrefix: fs.directoryExists(at: pfx) ? pfx : nil
                ))
            }
        }

        return games.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Extracts all `"path" "<dir>"` values from Steam's `libraryfolders.vdf`.
    public static func parseLibraryPaths(fromVDF text: String) -> [String] {
        var results: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let tokens = quotedTokens(in: String(line))
            if tokens.count >= 2 && tokens[0].lowercased() == "path" {
                results.append(tokens[1].replacingOccurrences(of: "\\\\", with: "\\"))
            }
        }
        return results
    }

    /// Extracts `appid`, `name`, and `installdir` from a Steam `appmanifest_*.acf` file.
    public static func parseAppManifest(acfText text: String) -> (appId: UInt32, name: String, installDir: String)? {
        var appId: UInt32?
        var name: String?
        var installDir: String?
        for line in text.split(whereSeparator: \.isNewline) {
            let tokens = quotedTokens(in: String(line))
            guard tokens.count >= 2 else { continue }
            switch tokens[0].lowercased() {
            case "appid": appId = UInt32(tokens[1])
            case "name": name = tokens[1]
            case "installdir": installDir = tokens[1]
            default: break
            }
        }
        guard let id = appId, let gameName = name, let dir = installDir, !dir.isEmpty else { return nil }
        return (id, gameName, dir)
    }

    private static func quotedTokens(in line: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        for ch in line {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\" && inQuotes {
                escaped = true
            } else if ch == "\"" {
                if inQuotes {
                    tokens.append(current)
                    current = ""
                    inQuotes = false
                } else {
                    inQuotes = true
                }
            } else if inQuotes {
                current.append(ch)
            }
        }
        return tokens
    }
}
