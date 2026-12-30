// AthenaPatchInterface -- Strategy for NotProton plugin fixes (`strategy == .notProtonPlugin`).
// Installs, verifies, and cleanly removes per-game `.conf` descriptors, a manifest's shared
// descriptors (`sharedPlugins`), and any companion Mach-O `.dylib` or Windows `.dll` payloads
// targeting `.notProtonPlugin`, inside NotProton's plugins directory, without colliding with
// third-party plugins. The game folder is touched only for the legacy files a descriptor names in
// `cleanupGameFiles`, which an install takes out when they carry the marker that identifies them.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct NotProtonPluginStrategy: FixStrategy, Sendable {
    private let home: URL
    private let sourceResolver: PayloadSourceResolver
    private let fs: FileSystemProtocol

    public init(
        home: URL = AthenaIdentity.homeDirectory(),
        runtimeDirectory: URL,
        fallbackRuntimeDirectory: URL? = nil,
        fs: FileSystemProtocol = LocalFileSystem()
    ) {
        self.home = home
        self.sourceResolver = PayloadSourceResolver(
            runtimeDirectory: runtimeDirectory,
            fallbackRuntimeDirectory: fallbackRuntimeDirectory,
            fs: fs
        )
        self.fs = fs
    }

    public var notProtonDirectory: URL {
        NotProtonRequirement.notProtonDirectory(home: home)
    }

    public var pluginsDirectory: URL {
        NotProtonRequirement.pluginsDirectory(home: home)
    }

    public func installedConfURL(for config: NotProtonPluginConfig) -> URL {
        pluginsDirectory.appendingPathComponent(config.fileName)
    }

    public func installedPayloadURL(for payload: FilePayload) -> URL {
        pluginsDirectory.appendingPathComponent(payload.destination)
    }

    private func pluginPayloads(in manifest: GameManifest) -> [FilePayload] {
        manifest.payloads.filter { $0.resolvedTargetScope == .notProtonPlugin }
    }

    private func allPluginConfigs(primary: NotProtonPluginConfig, in manifest: GameManifest) -> [NotProtonPluginConfig] {
        [primary] + (manifest.sharedPlugins ?? [])
    }

    private static func missingConfigMessage(for manifest: GameManifest) -> String {
        "Manifest \(manifest.id) is missing its notProtonPlugin configuration."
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

        if let libraryName = config.injectedLibraryName {
            lines.append("inject = 1")
            lines.append(NotProtonRequirement.requiresLine(forPluginFile: libraryName))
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
            return .error(Self.missingConfigMessage(for: manifest))
        }
        if let failure = NotProtonRequirement.probe(home: home, fs: fs).failureMessage {
            return .error(failure)
        }

        let payloads = pluginPayloads(in: manifest)
        let configs = allPluginConfigs(primary: config, in: manifest)
        let managedConfNames = Set(configs.map(\.fileName))
        guard fs.fileExists(at: installedConfURL(for: config)) else {
            let anyOwnedPayloadInstalled = payloads.contains { payload in
                fs.fileExists(at: installedPayloadURL(for: payload))
                    && !isRequiredByAnotherPlugin(payload.destination, excluding: managedConfNames)
            }
            return anyOwnedPayloadInstalled
                ? .partiallyInstalled(reason: "\(config.fileName) is missing")
                : .notInstalled
        }

        var issues: [String] = []
        for pluginConfig in configs {
            if !fs.fileExists(at: installedConfURL(for: pluginConfig)) {
                issues.append("\(pluginConfig.fileName) is missing")
            } else if !installedConfMatches(manifest, config: pluginConfig) {
                issues.append("\(pluginConfig.fileName) differs from the current manifest")
            }
        }
        issues += payloads.compactMap { installedPayloadIssue(for: $0) }
        for pluginConfig in configs {
            for legacy in pluginConfig.cleanupGameFiles ?? [] where isLegacyFilePresent(legacy, in: installation) {
                issues.append("legacy \(legacy.path) in game folder should be removed")
            }
        }
        return issues.isEmpty ? .installed : .partiallyInstalled(reason: issues.joined(separator: "; "))
    }

    /// Whether the file at `legacy.path` in the game folder is the old fix's own, by its marker.
    /// A file that is missing, unreadable or without the marker is not.
    private func isLegacyFilePresent(_ legacy: LegacyGameFile, in installation: InstalledGame) -> Bool {
        let url = installation.installDirectory.appendingPathComponent(legacy.path)
        guard fs.fileExists(at: url), let contents = try? fs.readData(at: url) else { return false }
        return legacy.identifies(contents)
    }

    /// Whether the descriptor on disk is exactly what `manifest` renders today.
    private func installedConfMatches(_ manifest: GameManifest, config: NotProtonPluginConfig) -> Bool {
        guard let data = try? fs.readData(at: installedConfURL(for: config)),
              let installedText = String(data: data, encoding: .utf8) else {
            return false
        }
        return installedText == Self.renderConf(for: manifest, config: config)
    }

    /// What is wrong with the installed copy of `payload`, or `nil` when it is current.
    private func installedPayloadIssue(for payload: FilePayload) -> String? {
        let payloadURL = installedPayloadURL(for: payload)
        guard fs.fileExists(at: payloadURL) else {
            return "\(payload.destination) is not installed"
        }
        guard let installedHash = try? fs.sha256Hex(at: payloadURL) else {
            return "\(payload.destination) could not be read"
        }
        if !payload.matchesPinnedChecksum(installedHash) {
            return "\(payload.destination) checksum differs from manifest"
        }
        if let sourceURL = sourceResolver.existingSourceURL(for: payload),
           let sourceHash = try? fs.sha256Hex(at: sourceURL),
           sourceHash != installedHash {
            return "\(payload.destination) differs from the available build"
        }
        return nil
    }

    public func install(manifest: GameManifest, installation: InstalledGame) async -> FixOperationResult {
        guard let config = manifest.notProtonPlugin else {
            return FixOperationResult(succeeded: false, message: Self.missingConfigMessage(for: manifest))
        }
        if let failure = NotProtonRequirement.probe(home: home, fs: fs).failureMessage {
            return FixOperationResult(succeeded: false, message: failure)
        }

        do {
            try fs.createDirectory(at: pluginsDirectory)
            for payload in pluginPayloads(in: manifest) {
                guard let sourceURL = sourceResolver.existingSourceURL(for: payload) else {
                    return FixOperationResult(
                        succeeded: false,
                        message: "Missing NotProton plugin payload '\(payload.source)'. Build or download payloads first."
                    )
                }
                if let pinnedHash = payload.sha256 {
                    let sourceHash = try fs.sha256Hex(at: sourceURL)
                    if !payload.matchesPinnedChecksum(sourceHash) {
                        return FixOperationResult(
                            succeeded: false,
                            message: "Checksum mismatch for \(payload.source) (expected \(pinnedHash.prefix(12)), got \(sourceHash.prefix(12)))."
                        )
                    }
                }
                try fs.copyItem(from: sourceURL, to: installedPayloadURL(for: payload))
            }

            let configs = allPluginConfigs(primary: config, in: manifest)
            for pluginConfig in configs {
                let confText = Self.renderConf(for: manifest, config: pluginConfig)
                try fs.writeDataAtomically(Data(confText.utf8), to: installedConfURL(for: pluginConfig))
            }

            // Only a file that carries its marker is the old fix's: whatever else is at that path
            // (the original a previous cleanup put back, another tool's file) stays as it is.
            var cleanedLegacyFiles: [String] = []
            for pluginConfig in configs {
                for legacy in pluginConfig.cleanupGameFiles ?? [] where isLegacyFilePresent(legacy, in: installation) {
                    let legacyURL = installation.installDirectory.appendingPathComponent(legacy.path)
                    let backupURL = URL(fileURLWithPath: legacyURL.path + DeclarativeManifestStrategy.backupSuffix)
                    if fs.fileExists(at: backupURL) {
                        try fs.moveItem(from: backupURL, to: legacyURL)
                        cleanedLegacyFiles.append("\(legacy.path) (restored original)")
                    } else {
                        try fs.removeItem(at: legacyURL)
                        cleanedLegacyFiles.append(legacy.path)
                    }
                }
            }

            let cleanupNote = cleanedLegacyFiles.isEmpty
                ? ""
                : " Cleaned up legacy game-folder file(s): \(cleanedLegacyFiles.joined(separator: ", "))."
            return FixOperationResult(
                succeeded: true,
                message: "Installed NotProton plugin \(config.fileName). Enable '\(config.label)' in Steam → Properties → Compatibility (or add \(config.pluginId)=1 %command% to Launch Options).\(cleanupNote)"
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
            return FixOperationResult(succeeded: false, message: Self.missingConfigMessage(for: manifest))
        }
        let configs = allPluginConfigs(primary: config, in: manifest)
        let managedConfNames = Set(configs.map(\.fileName))

        do {
            var removedConfCount = 0
            for pluginConfig in configs {
                let confURL = installedConfURL(for: pluginConfig)
                if fs.fileExists(at: confURL) {
                    try fs.removeItem(at: confURL)
                    removedConfCount += 1
                }
            }

            var removedPayloadCount = 0
            for payload in pluginPayloads(in: manifest) {
                let payloadURL = installedPayloadURL(for: payload)
                guard fs.fileExists(at: payloadURL),
                      !isRequiredByAnotherPlugin(payload.destination, excluding: managedConfNames) else {
                    continue
                }
                try fs.removeItem(at: payloadURL)
                removedPayloadCount += 1
            }

            if removedConfCount == 0 && removedPayloadCount == 0 {
                return FixOperationResult(
                    succeeded: true,
                    message: "NotProton plugin \(config.fileName) was not installed."
                )
            }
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

    /// Whether a descriptor outside `excludedConfNames` still names `fileName` in a `requires`
    /// line, in which case the file is shared and must stay.
    private func isRequiredByAnotherPlugin(_ fileName: String, excluding excludedConfNames: Set<String>) -> Bool {
        guard let entries = try? fs.contentsOfDirectory(at: pluginsDirectory) else { return false }
        for confURL in entries where confURL.pathExtension == "conf" && !excludedConfNames.contains(confURL.lastPathComponent) {
            guard let data = try? fs.readData(at: confURL),
                  let confText = String(data: data, encoding: .utf8) else { continue }
            for line in confText.split(whereSeparator: \.isNewline) {
                let keyAndValue = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard keyAndValue.count == 2,
                      keyAndValue[0].trimmingCharacters(in: .whitespaces).hasPrefix("requires") else { continue }
                let requiredPath = keyAndValue[1].trimmingCharacters(in: .whitespaces)
                if requiredPath == fileName || requiredPath.hasSuffix("/\(fileName)") {
                    return true
                }
            }
        }
        return false
    }
}
