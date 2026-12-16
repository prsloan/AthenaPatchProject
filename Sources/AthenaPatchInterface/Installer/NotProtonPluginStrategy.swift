// AthenaPatchInterface -- Strategy for NotProton plugin fixes (`strategy == .notProtonPlugin`).
// Installs, verifies, and cleanly removes per-game `.conf` descriptors (and any companion Mach-O
// `.dylib` payloads targeting `.notProtonPlugin`) inside NotProton's plugins directory without
// modifying any files in the Steam game folder or colliding with third-party plugins.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct NotProtonPluginStrategy: FixStrategy, Sendable {
    private let home: URL
    private let runtimeDirectory: URL?
    private let fallbackRuntimeDirectory: URL?
    private let fs: FileSystemProtocol

    public init(
        home: URL = AthenaIdentity.homeDirectory(),
        runtimeDirectory: URL? = nil,
        fallbackRuntimeDirectory: URL? = nil,
        fs: FileSystemProtocol = LocalFileSystem()
    ) {
        self.home = home
        self.runtimeDirectory = runtimeDirectory
        self.fallbackRuntimeDirectory = fallbackRuntimeDirectory
        self.fs = fs
    }

    public var notProtonDirectory: URL {
        NotProtonRequirement.notProtonDirectory(home: home)
    }

    public var pluginsDirectory: URL {
        notProtonDirectory.appendingPathComponent("plugins", isDirectory: true)
    }

    public func installedConfURL(for config: NotProtonPluginConfig) -> URL {
        pluginsDirectory.appendingPathComponent(config.fileName)
    }

    public func installedPayloadURL(for payload: FilePayload) -> URL {
        pluginsDirectory.appendingPathComponent(payload.destination)
    }

    private func resolveSourceURL(for payload: FilePayload) -> URL? {
        if let primaryDir = runtimeDirectory {
            let primary = primaryDir.appendingPathComponent(payload.source)
            if fs.fileExists(at: primary) { return primary }
        }
        if let fallbackDir = fallbackRuntimeDirectory {
            let fallback = fallbackDir.appendingPathComponent(payload.source)
            if fs.fileExists(at: fallback) { return fallback }
        }
        return nil
    }

    private func pluginPayloads(in manifest: GameManifest) -> [FilePayload] {
        manifest.payloads.filter { $0.resolvedTargetScope == .notProtonPlugin }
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

        if let dylib = config.injectDylib, !dylib.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("inject = 1")
            lines.append("requires = Library/Application Support/notproton/plugins/\(dylib)")
        } else if config.injectAthenaEngine ?? false {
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
        if let failure = NotProtonRequirement.probe(home: home, fs: fs).failureMessage {
            return .error(failure)
        }

        let confURL = installedConfURL(for: config)
        let confExists = fs.fileExists(at: confURL)
        let payloads = pluginPayloads(in: manifest)

        var anyPayloadInstalled = false
        var payloadIssues: [String] = []
        for payload in payloads {
            let dst = installedPayloadURL(for: payload)
            guard fs.fileExists(at: dst) else {
                payloadIssues.append("\(payload.destination) is not installed")
                continue
            }
            anyPayloadInstalled = true
            if let expectedSha = payload.sha256,
               let actualSha = try? fs.sha256Hex(at: dst),
               actualSha.lowercased() != expectedSha.lowercased() {
                payloadIssues.append("\(payload.destination) checksum differs from manifest")
            } else if let src = resolveSourceURL(for: payload),
                      let srcSha = try? fs.sha256Hex(at: src),
                      let dstSha = try? fs.sha256Hex(at: dst),
                      srcSha != dstSha {
                payloadIssues.append("\(payload.destination) differs from the available build")
            }
        }

        if !confExists && !anyPayloadInstalled {
            return .notInstalled
        }
        if !confExists {
            return .partiallyInstalled(reason: "\(config.fileName) is missing")
        }

        let expected = Self.renderConf(for: manifest, config: config)
        let confMatches: Bool
        if let data = try? fs.readData(at: confURL),
           let actual = String(data: data, encoding: .utf8),
           actual == expected {
            confMatches = true
        } else {
            confMatches = false
        }

        if !confMatches {
            payloadIssues.insert("\(config.fileName) differs from the current manifest", at: 0)
        }
        if payloadIssues.isEmpty {
            return .installed
        }
        return .partiallyInstalled(reason: payloadIssues.joined(separator: "; "))
    }

    public func install(manifest: GameManifest, installation: InstalledGame) async -> FixOperationResult {
        guard let config = manifest.notProtonPlugin else {
            return FixOperationResult(
                succeeded: false,
                message: "Manifest \(manifest.id) is missing its notProtonPlugin configuration."
            )
        }
        if let failure = NotProtonRequirement.probe(home: home, fs: fs).failureMessage {
            return FixOperationResult(succeeded: false, message: failure)
        }

        let payloads = pluginPayloads(in: manifest)
        do {
            try fs.createDirectory(at: pluginsDirectory)
            for payload in payloads {
                guard let src = resolveSourceURL(for: payload) else {
                    return FixOperationResult(
                        succeeded: false,
                        message: "Missing NotProton plugin payload '\(payload.source)'. Build or download payloads first."
                    )
                }
                if let expectedSha = payload.sha256 {
                    let actualSha = try fs.sha256Hex(at: src)
                    if actualSha.lowercased() != expectedSha.lowercased() {
                        return FixOperationResult(
                            succeeded: false,
                            message: "Checksum mismatch for \(payload.source) (expected \(expectedSha.prefix(12)), got \(actualSha.prefix(12)))."
                        )
                    }
                }
                let dst = installedPayloadURL(for: payload)
                try fs.copyItem(from: src, to: dst)
            }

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
        let confURL = installedConfURL(for: config)
        let payloads = pluginPayloads(in: manifest)
        let hadConf = fs.fileExists(at: confURL)

        do {
            if hadConf {
                try fs.removeItem(at: confURL)
            }

            var removedPayloads = 0
            for payload in payloads {
                let dst = installedPayloadURL(for: payload)
                guard fs.fileExists(at: dst) else { continue }
                if !isPluginFileReferencedByOtherConf(payload.destination, ignoringConf: config.fileName) {
                    try fs.removeItem(at: dst)
                    removedPayloads += 1
                }
            }

            if !hadConf && removedPayloads == 0 {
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

    private func isPluginFileReferencedByOtherConf(_ fileName: String, ignoringConf ignoredName: String) -> Bool {
        guard let entries = try? fs.contentsOfDirectory(at: pluginsDirectory) else { return false }
        for url in entries where url.pathExtension == "conf" && url.lastPathComponent != ignoredName {
            guard let data = try? fs.readData(at: url),
                  let text = String(data: data, encoding: .utf8) else { continue }
            for rawLine in text.split(whereSeparator: \.isNewline) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard line.hasPrefix("requires") else { continue }
                if line.hasSuffix("/\(fileName)") || line.hasSuffix("= \(fileName)") || line.hasSuffix("=\(fileName)") {
                    return true
                }
            }
        }
        return false
    }
}
