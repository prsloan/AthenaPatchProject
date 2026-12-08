// AthenaPatchInterface -- Manages Athena Patch's own NotProton plugin (`athena-engine.dylib` + `athena.conf`).
// Coexists cleanly alongside any existing MacGameFix (`mgf-engine.dylib` / `mgf-shared.conf`) installation.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum AthenaHookStatus: Equatable, Sendable {
    case notProtonMissing
    case sourceMissing(expectedPath: String)
    case notInstalled(legacyMGFActive: Bool)
    case updateAvailable(installedPrefix: String?, availablePrefix: String, confNeedsUpdate: Bool)
    case upToDate(sha256Prefix: String)
}

public struct AthenaHookManager: Sendable {
    public static let dylibName = "athena-engine.dylib"
    public static let confName = "athena.conf"
    public static let envToken = "NOTPROTON_ATHENA_ENGINE"

    private let fs: FileSystemProtocol
    private let home: URL
    private let runtimeBuildDirectory: URL
    private let fallbackCacheDirectory: URL?

    public init(
        runtimeBuildDirectory: URL,
        fallbackCacheDirectory: URL? = nil,
        home: URL = AthenaIdentity.homeDirectory(),
        fs: FileSystemProtocol = LocalFileSystem()
    ) {
        self.runtimeBuildDirectory = runtimeBuildDirectory
        self.fallbackCacheDirectory = fallbackCacheDirectory
        self.home = home
        self.fs = fs
    }

    public var notProtonDirectory: URL {
        home.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
    }

    public var pluginsDirectory: URL {
        notProtonDirectory.appendingPathComponent("plugins", isDirectory: true)
    }

    public var installedDylibURL: URL {
        pluginsDirectory.appendingPathComponent(Self.dylibName)
    }

    public var installedConfURL: URL {
        pluginsDirectory.appendingPathComponent(Self.confName)
    }

    public var builtDylibURL: URL {
        let primary = runtimeBuildDirectory.appendingPathComponent(Self.dylibName)
        if fs.fileExists(at: primary) { return primary }
        if let fallback = fallbackCacheDirectory {
            let cached = fallback.appendingPathComponent(Self.dylibName)
            if fs.fileExists(at: cached) { return cached }
        }
        let legacy = runtimeBuildDirectory.appendingPathComponent("mgf-engine.dylib")
        if fs.fileExists(at: legacy) { return legacy }
        return primary
    }

    /// Generates the canonical NotProton plugin descriptor for Athena Patch.
    /// Scoped to `tools = notproton-*` so all NotProton runners (CrossOver 26.3, Preview FEX, Preview Rosetta)
    /// can load per-game Athena `.env` profiles automatically.
    public static func renderPluginConf() -> String {
        """
        # Managed by Athena Patch Interface. Do not edit manually; reinstall or update from Athena Patch.
        [\(envToken)]
        label = Athena Patch Runtime & Engine Fixes
        group = Athena Patch / Runtime
        description = Loads per-game Athena Patch .env profiles before D3DMetal starts and arms Apple Silicon Wine/Rosetta fixes.
        improves = 2483190 Loads Athena Patch .env profile, fixes online sessions and timer thread spin.
        on = 1
        inject = 1
        requires = Library/Application Support/notproton/plugins/\(dylibName)
        tools = notproton-*

        """
    }

    public func status() -> AthenaHookStatus {
        let pluginHost = notProtonDirectory.appendingPathComponent("plugin-host.dylib")
        guard fs.directoryExists(at: notProtonDirectory) && fs.fileExists(at: pluginHost) else {
            return .notProtonMissing
        }

        let dylibInstalled = fs.fileExists(at: installedDylibURL)
        let confMatches = isConfUpToDate()
        let srcURL = builtDylibURL
        let srcExists = fs.fileExists(at: srcURL)

        if !dylibInstalled {
            if !srcExists {
                return .sourceMissing(expectedPath: srcURL.path)
            }
            let legacyPresent = fs.fileExists(at: pluginsDirectory.appendingPathComponent("mgf-engine.dylib"))
            return .notInstalled(legacyMGFActive: legacyPresent)
        }

        let installedHash = try? fs.sha256Hex(at: installedDylibURL)
        if srcExists, let builtHash = try? fs.sha256Hex(at: srcURL) {
            let dylibMatches = installedHash?.lowercased() == builtHash.lowercased()
            if dylibMatches && confMatches {
                return .upToDate(sha256Prefix: String(builtHash.prefix(8)))
            }
            return .updateAvailable(
                installedPrefix: installedHash.map { String($0.prefix(8)) },
                availablePrefix: String(builtHash.prefix(8)),
                confNeedsUpdate: !confMatches
            )
        }

        if let installedHash, confMatches {
            return .upToDate(sha256Prefix: String(installedHash.prefix(8)))
        }
        return .updateAvailable(
            installedPrefix: installedHash.map { String($0.prefix(8)) },
            availablePrefix: installedHash.map { String($0.prefix(8)) } ?? "unknown",
            confNeedsUpdate: !confMatches
        )
    }

    /// Atomically installs or updates `athena-engine.dylib` and `athena.conf` in NotProton's plugins folder.
    /// Never modifies or deletes third-party plugins (such as MacGameFix's `mgf-engine.dylib` / `mgf-shared.conf`).
    public func installOrUpdate() throws -> FixOperationResult {
        let pluginHost = notProtonDirectory.appendingPathComponent("plugin-host.dylib")
        guard fs.directoryExists(at: notProtonDirectory) && fs.fileExists(at: pluginHost) else {
            return FixOperationResult(
                succeeded: false,
                message: "NotProton plugin-host.dylib was not found in \(notProtonDirectory.path). Install NotProton first."
            )
        }

        let srcURL = builtDylibURL
        guard fs.fileExists(at: srcURL) else {
            return FixOperationResult(
                succeeded: false,
                message: "Built hook binary not found at \(srcURL.path). Run `bash scripts/build-engine.sh` first."
            )
        }

        try fs.createDirectory(at: pluginsDirectory)
        try fs.copyItem(from: srcURL, to: installedDylibURL)

        let confData = Data(Self.renderPluginConf().utf8)
        try fs.writeDataAtomically(confData, to: installedConfURL)

        let hashPrefix = (try? fs.sha256Hex(at: installedDylibURL)).map { String($0.prefix(8)) } ?? "ok"
        return FixOperationResult(
            succeeded: true,
            message: "Installed \(Self.dylibName) (\(hashPrefix)) and registered \(Self.confName) in NotProton."
        )
    }

    /// Removes only Athena Patch's own NotProton plugin files (`athena-engine.dylib` and `athena.conf`).
    public func uninstall() throws -> FixOperationResult {
        var removed: [String] = []
        if fs.fileExists(at: installedDylibURL) {
            try fs.removeItem(at: installedDylibURL)
            removed.append(Self.dylibName)
        }
        if fs.fileExists(at: installedConfURL) {
            try fs.removeItem(at: installedConfURL)
            removed.append(Self.confName)
        }
        return FixOperationResult(
            succeeded: true,
            message: removed.isEmpty
                ? "Athena Patch NotProton hook was not installed."
                : "Removed \(removed.joined(separator: ", ")) from NotProton plugins."
        )
    }

    private func isConfUpToDate() -> Bool {
        guard let data = try? fs.readData(at: installedConfURL),
              let existing = String(data: data, encoding: .utf8) else {
            return false
        }
        return existing == Self.renderPluginConf()
    }
}
