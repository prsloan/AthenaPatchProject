// AthenaPatchInterface -- Strategy for NotProton plugin fixes (`strategy == .notProtonPlugin`).
// Installs, verifies, and cleanly removes per-game `.conf` descriptors (and any companion Mach-O
// `.dylib` payloads targeting `.notProtonPlugin`) inside NotProton's plugins directory without
// modifying any files in the Steam game folder or colliding with third-party plugins.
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

        if let dylibName = config.injectedDylibName {
            lines.append("inject = 1")
            lines.append(NotProtonRequirement.requiresLine(forPluginFile: dylibName))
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
        guard fs.fileExists(at: installedConfURL(for: config)) else {
            let anyPayloadInstalled = payloads.contains { fs.fileExists(at: installedPayloadURL(for: $0)) }
            return anyPayloadInstalled
                ? .partiallyInstalled(reason: "\(config.fileName) is missing")
                : .notInstalled
        }

        var issues: [String] = []
        if !installedConfMatches(manifest, config: config) {
            issues.append("\(config.fileName) differs from the current manifest")
        }
        issues += payloads.compactMap { installedPayloadIssue(for: $0) }
        return issues.isEmpty ? .installed : .partiallyInstalled(reason: issues.joined(separator: "; "))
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
            return nil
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

            let confText = Self.renderConf(for: manifest, config: config)
            try fs.writeDataAtomically(Data(confText.utf8), to: installedConfURL(for: config))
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
            return FixOperationResult(succeeded: false, message: Self.missingConfigMessage(for: manifest))
        }
        let confURL = installedConfURL(for: config)
        let confExists = fs.fileExists(at: confURL)

        do {
            if confExists {
                try fs.removeItem(at: confURL)
            }

            var removedPayloadCount = 0
            for payload in pluginPayloads(in: manifest) {
                let payloadURL = installedPayloadURL(for: payload)
                guard fs.fileExists(at: payloadURL),
                      !isRequiredByAnotherPlugin(payload.destination, excluding: config.fileName) else {
                    continue
                }
                try fs.removeItem(at: payloadURL)
                removedPayloadCount += 1
            }

            if !confExists && removedPayloadCount == 0 {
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

    /// Whether a descriptor other than `excludedConfName` still names `fileName` in a `requires`
    /// line, in which case the file is shared and must stay.
    private func isRequiredByAnotherPlugin(_ fileName: String, excluding excludedConfName: String) -> Bool {
        guard let entries = try? fs.contentsOfDirectory(at: pluginsDirectory) else { return false }
        for confURL in entries where confURL.pathExtension == "conf" && confURL.lastPathComponent != excludedConfName {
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
