// AthenaPatchInterface -- Strategy pattern for installing, verifying, and restoring game fixes.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Native Swift installer for declarative `games/*.json` manifests.
/// Performs atomic inode-safe copies, preserves original game files with `.athena-original` backups,
/// and verifies payloads by SHA-256 so re-installing or restoring is idempotent and reversible.
public struct DeclarativeManifestStrategy: FixStrategy {
    private let runtimeDirectory: URL
    private let fs: FileSystemProtocol

    public static let backupSuffix = ".athena-original"

    public init(runtimeDirectory: URL, fs: FileSystemProtocol = LocalFileSystem()) {
        self.runtimeDirectory = runtimeDirectory
        self.fs = fs
    }

    public func status(for manifest: GameManifest, installation: InstalledGame) async -> FixStatus {
        guard !manifest.payloads.isEmpty else { return .notInstalled }
        var matched = 0
        var missingOrOutdated: [String] = []

        for payload in manifest.payloads {
            let src = runtimeDirectory.appendingPathComponent(payload.source)
            let dst = installation.installDirectory.appendingPathComponent(payload.destination)
            guard fs.fileExists(at: dst) else {
                missingOrOutdated.append("\(payload.destination) missing")
                continue
            }
            guard fs.fileExists(at: src) else {
                return .error("Payload source missing: \(payload.source)")
            }
            do {
                let expectedHash = try payload.sha256 ?? fs.sha256Hex(at: src)
                let actualHash = try fs.sha256Hex(at: dst)
                if actualHash.lowercased() == expectedHash.lowercased() {
                    matched += 1
                } else {
                    missingOrOutdated.append("\(payload.destination) differs")
                }
            } catch {
                return .error("Failed to hash \(payload.destination): \(error.localizedDescription)")
            }
        }

        if matched == manifest.payloads.count { return .installed }
        if matched == 0 { return .notInstalled }
        return .partiallyInstalled(reason: missingOrOutdated.joined(separator: "; "))
    }

    public func install(manifest: GameManifest, installation: InstalledGame) async -> FixOperationResult {
        guard !manifest.payloads.isEmpty else {
            return FixOperationResult(succeeded: false, message: "Manifest \(manifest.id) declares no payloads.")
        }
        var installedFiles: [String] = []
        for payload in manifest.payloads {
            let src = runtimeDirectory.appendingPathComponent(payload.source)
            let dst = installation.installDirectory.appendingPathComponent(payload.destination)
            let backup = URL(fileURLWithPath: dst.path + Self.backupSuffix)

            guard fs.fileExists(at: src) else {
                return FixOperationResult(succeeded: false, message: "Missing runtime payload: \(payload.source)")
            }
            do {
                let srcHash = try fs.sha256Hex(at: src)
                if let expected = payload.sha256, expected.lowercased() != srcHash.lowercased() {
                    return FixOperationResult(
                        succeeded: false,
                        message: "Checksum mismatch for \(payload.source): expected \(expected), got \(srcHash)"
                    )
                }
                // Only back up an existing file if no backup exists yet AND it isn't already our payload.
                if fs.fileExists(at: dst) && !fs.fileExists(at: backup) {
                    let existingHash = try fs.sha256Hex(at: dst)
                    if existingHash != srcHash {
                        try fs.copyItem(from: dst, to: backup)
                    }
                }
                try fs.copyItem(from: src, to: dst)
                installedFiles.append(payload.destination)
            } catch {
                return FixOperationResult(
                    succeeded: false,
                    message: "Failed to install \(payload.destination): \(error.localizedDescription)"
                )
            }
        }
        return FixOperationResult(
            succeeded: true,
            message: "Installed \(installedFiles.joined(separator: ", ")) for \(manifest.title)."
        )
    }

    public func restore(manifest: GameManifest, installation: InstalledGame) async -> FixOperationResult {
        var restored: [String] = []
        for payload in manifest.payloads {
            let dst = installation.installDirectory.appendingPathComponent(payload.destination)
            let backup = URL(fileURLWithPath: dst.path + Self.backupSuffix)
            do {
                if fs.fileExists(at: backup) {
                    try fs.moveItem(from: backup, to: dst)
                    restored.append("\(payload.destination) (restored backup)")
                } else if fs.fileExists(at: dst) {
                    try fs.removeItem(at: dst)
                    restored.append("\(payload.destination) (removed)")
                }
            } catch {
                return FixOperationResult(
                    succeeded: false,
                    message: "Failed to restore \(payload.destination): \(error.localizedDescription)"
                )
            }
        }
        return FixOperationResult(
            succeeded: true,
            message: restored.isEmpty
                ? "Nothing to restore for \(manifest.title)."
                : "Restored \(restored.joined(separator: ", "))."
        )
    }
}

/// Adapter strategy keeping all ~42 existing `fixes/install-*.sh` scripts working seamlessly
/// behind `FixStrategy` while titles are incrementally migrated to declarative manifests.
public struct LegacyScriptStrategy: FixStrategy {
    private let scriptsDirectory: URL
    private let runner: ProcessRunning

    public init(scriptsDirectory: URL, runner: ProcessRunning = SystemProcessRunner()) {
        self.scriptsDirectory = scriptsDirectory
        self.runner = runner
    }

    private func scriptEnv(for installation: InstalledGame) -> [String: String] {
        var env = ["MGVF_FRONTEND": "app"]
        if let pfx = installation.compatDataPrefix {
            env["MGVF_BOTTLE"] = pfx.path
        }
        return env
    }

    public func status(for manifest: GameManifest, installation: InstalledGame) async -> FixStatus {
        guard let script = manifest.legacyInstaller else {
            return .error("No legacyInstaller script configured for \(manifest.id)")
        }
        let path = scriptsDirectory.appendingPathComponent(script).path
        let res = await runner.run(
            executable: "/bin/bash",
            arguments: [path, installation.installDirectory.path, "--status"],
            environment: scriptEnv(for: installation)
        )
        let trimmed = res.output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if res.exitCode == 0 {
            if trimmed.contains("half") || trimmed.contains("partial") {
                return .partiallyInstalled(reason: res.output.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return .installed
        }
        if trimmed.contains("not installed") || res.exitCode == 1 {
            return .notInstalled
        }
        return .error(res.output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func install(manifest: GameManifest, installation: InstalledGame) async -> FixOperationResult {
        guard let script = manifest.legacyInstaller else {
            return FixOperationResult(succeeded: false, message: "No legacyInstaller configured for \(manifest.id)")
        }
        let path = scriptsDirectory.appendingPathComponent(script).path
        let res = await runner.run(
            executable: "/bin/bash",
            arguments: [path, installation.installDirectory.path],
            environment: scriptEnv(for: installation)
        )
        return FixOperationResult(succeeded: res.exitCode == 0, message: res.output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func restore(manifest: GameManifest, installation: InstalledGame) async -> FixOperationResult {
        guard let script = manifest.legacyInstaller else {
            return FixOperationResult(succeeded: false, message: "No legacyInstaller configured for \(manifest.id)")
        }
        let path = scriptsDirectory.appendingPathComponent(script).path
        let res = await runner.run(
            executable: "/bin/bash",
            arguments: [path, installation.installDirectory.path, "--restore"],
            environment: scriptEnv(for: installation)
        )
        return FixOperationResult(succeeded: res.exitCode == 0, message: res.output.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Dispatches operations to the appropriate `FixStrategy` implementation for a given `GameManifest`.
public struct InstallCoordinator: Sendable {
    private let strategies: [FixStrategyKind: FixStrategy]

    public init(strategies: [FixStrategyKind: FixStrategy]) {
        self.strategies = strategies
    }

    public func strategy(for kind: FixStrategyKind) -> FixStrategy? {
        strategies[kind]
    }

    public func status(for manifest: GameManifest, installation: InstalledGame?) async -> FixStatus {
        guard let installation else { return .unowned }
        guard let strategy = strategies[manifest.strategy] else {
            return .error("Unsupported strategy: \(manifest.strategy.rawValue)")
        }
        return await strategy.status(for: manifest, installation: installation)
    }

    public func install(manifest: GameManifest, installation: InstalledGame) async -> FixOperationResult {
        guard let strategy = strategies[manifest.strategy] else {
            return FixOperationResult(succeeded: false, message: "Unsupported strategy: \(manifest.strategy.rawValue)")
        }
        return await strategy.install(manifest: manifest, installation: installation)
    }

    public func restore(manifest: GameManifest, installation: InstalledGame) async -> FixOperationResult {
        guard let strategy = strategies[manifest.strategy] else {
            return FixOperationResult(succeeded: false, message: "Unsupported strategy: \(manifest.strategy.rawValue)")
        }
        return await strategy.restore(manifest: manifest, installation: installation)
    }
}
