// AthenaPatchInterface -- Strategy for pure NotProton plugin fixes (`strategy == .notProtonPlugin`).
// Installs, verifies, and cleanly removes per-game `.conf` descriptors (such as `winegstreamer.dll`
// in-memory byte-patches for Unreal Engine videos) in NotProton's plugins directory without touching
// the Steam game folder or colliding with third-party plugins.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct NotProtonPluginStrategy: FixStrategy, Sendable {
    private let home: URL
    private let fs: FileSystemProtocol

    public init(
        home: URL = AthenaIdentity.homeDirectory(),
        fs: FileSystemProtocol = LocalFileSystem()
    ) {
        self.home = home
        self.fs = fs
    }

    public var notProtonDirectory: URL {
        home.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
    }

    public var pluginsDirectory: URL {
        notProtonDirectory.appendingPathComponent("plugins", isDirectory: true)
    }

    public var pluginHostURL: URL {
        notProtonDirectory.appendingPathComponent("plugin-host.dylib")
    }

    public func installedConfURL(for config: NotProtonPluginConfig) -> URL {
        pluginsDirectory.appendingPathComponent(config.fileName)
    }

    /// Renders a deterministic, NotProton-schema-valid `.conf` descriptor for `manifest`.
    public static func renderConf(for manifest: GameManifest, config: NotProtonPluginConfig) -> String {
        var lines: [String] = [
            "# Managed by Athena Patch Interface for \(manifest.title). Do not edit manually.",
            "[\(config.pluginId)]",
            "label = \(config.label)",
            "group = \(config.group)",
            "description = \(config.description)",
        ]

        if let appId = manifest.steamAppId {
            if config.scopeToAppId ?? true {
                lines.append("apps = \(appId)")
            }
            if let needed = config.neededFor, !needed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("needed_for = \(appId) \(needed)")
            } else if let improves = config.improves, !improves.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("improves = \(appId) \(improves)")
            }
        }

        for tool in config.tools where !tool.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("tools = \(tool)")
        }

        lines.append("on = 1")

        if config.injectAthenaEngine ?? false {
            lines.append("inject = 1")
            lines.append("requires = Library/Application Support/notproton/plugins/\(AthenaHookManager.dylibName)")
        }

        if let overrides = config.overrides, !overrides.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("overrides = \(overrides)")
        }

        for key in config.env.keys.sorted() {
            if let value = config.env[key] {
                lines.append("env = \(key)=\(value)")
            }
        }

        for patch in config.patches where !patch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("patch = \(patch)")
        }

        return lines.joined(separator: "\n") + "\n"
    }

    public func status(for manifest: GameManifest, installation: InstalledGame) async -> FixStatus {
        guard let config = manifest.notProtonPlugin else {
            return .error("Manifest \(manifest.id) is missing its notProtonPlugin configuration.")
        }
        guard fs.directoryExists(at: notProtonDirectory) && fs.fileExists(at: pluginHostURL) else {
            return .error("NotProton plugin-host.dylib not found in \(notProtonDirectory.path). Install or update NotProton first.")
        }

        let confURL = installedConfURL(for: config)
        guard fs.fileExists(at: confURL) else {
            return .notInstalled
        }

        let expected = Self.renderConf(for: manifest, config: config)
        if let data = try? fs.readData(at: confURL),
           let actual = String(data: data, encoding: .utf8),
           actual == expected {
            return .installed
        }
        return .partiallyInstalled(reason: "\(config.fileName) differs from the current manifest")
    }

    public func install(manifest: GameManifest, installation: InstalledGame) async -> FixOperationResult {
        guard let config = manifest.notProtonPlugin else {
            return FixOperationResult(
                succeeded: false,
                message: "Manifest \(manifest.id) is missing its notProtonPlugin configuration."
            )
        }
        guard fs.directoryExists(at: notProtonDirectory) && fs.fileExists(at: pluginHostURL) else {
            return FixOperationResult(
                succeeded: false,
                message: "NotProton plugin-host.dylib was not found in \(notProtonDirectory.path). Install or update NotProton first."
            )
        }

        do {
            try fs.createDirectory(at: pluginsDirectory)
            let content = Self.renderConf(for: manifest, config: config)
            let dst = installedConfURL(for: config)
            try fs.writeDataAtomically(Data(content.utf8), to: dst)
            return FixOperationResult(
                succeeded: true,
                message: "Installed NotProton plugin \(config.fileName). Enable '\(config.label)' in Steam → Properties → Compatibility (or add \(config.pluginId)=1 %command% to Launch Options)."
            )
        } catch {
            return FixOperationResult(
                succeeded: false,
                message: "Failed to install NotProton plugin \(config.fileName): \(error.localizedDescription)"
            )
        }
    }

    public func restore(manifest: GameManifest, installation: InstalledGame) async -> FixOperationResult {
        guard let config = manifest.notProtonPlugin else {
            return FixOperationResult(
                succeeded: false,
                message: "Manifest \(manifest.id) is missing its notProtonPlugin configuration."
            )
        }
        let dst = installedConfURL(for: config)
        guard fs.fileExists(at: dst) else {
            return FixOperationResult(
                succeeded: true,
                message: "NotProton plugin \(config.fileName) was not installed."
            )
        }
        do {
            try fs.removeItem(at: dst)
            return FixOperationResult(
                succeeded: true,
                message: "Removed NotProton plugin \(config.fileName) for \(manifest.title)."
            )
        } catch {
            return FixOperationResult(
                succeeded: false,
                message: "Failed to remove NotProton plugin \(config.fileName): \(error.localizedDescription)"
            )
        }
    }
}
