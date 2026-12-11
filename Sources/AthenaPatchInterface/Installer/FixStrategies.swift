// AthenaPatchInterface -- Strategy pattern for installing, verifying, and restoring game fixes.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Native Swift installer for declarative `games/*.json` manifests.
/// Performs atomic inode-safe copies, preserves original game files with `.athena-original` backups,
/// and verifies payloads by SHA-256 so re-installing or restoring is idempotent and reversible.
public struct DeclarativeManifestStrategy: FixStrategy {
    private let runtimeDirectory: URL
    private let fallbackRuntimeDirectory: URL?
    private let fs: FileSystemProtocol

    public static let backupSuffix = ".athena-original"

    public init(
        runtimeDirectory: URL,
        fallbackRuntimeDirectory: URL? = nil,
        fs: FileSystemProtocol = LocalFileSystem()
    ) {
        self.runtimeDirectory = runtimeDirectory
        self.fallbackRuntimeDirectory = fallbackRuntimeDirectory
        self.fs = fs
    }

    /// Resolves a payload's source URL, preferring `runtimeDirectory` (dev build) and falling back
    /// to `fallbackRuntimeDirectory` (downloaded verified payload cache).
    public func resolveSourceURL(for payload: FilePayload) -> URL {
        let primary = runtimeDirectory.appendingPathComponent(payload.source)
        if fs.fileExists(at: primary) { return primary }
        if let fallback = fallbackRuntimeDirectory {
            let cached = fallback.appendingPathComponent(payload.source)
            if fs.fileExists(at: cached) { return cached }
        }
        return primary
    }

    /// Resolves the backup path for a payload: either its explicit PE-forwarder target
    /// (`forwardOriginalTo`, e.g., `steam_api64_real.dll`) or `<destination>.athena-original`.
    public static func backupURL(for payload: FilePayload, in installDirectory: URL) -> URL {
        if let forward = payload.forwardOriginalTo {
            return installDirectory.appendingPathComponent(forward)
        }
        let dst = installDirectory.appendingPathComponent(payload.destination)
        return URL(fileURLWithPath: dst.path + Self.backupSuffix)
    }

    /// Why a deployed file could not be compared with its payload: the payload is not here yet.
    static func cannotCheckReason(for payload: FilePayload) -> String {
        "\(payload.destination) cannot be checked until \(payload.source) is downloaded"
    }

    public func status(for manifest: GameManifest, installation: InstalledGame) async -> FixStatus {
        guard !manifest.payloads.isEmpty else { return .notInstalled }
        var matched = 0
        var hasOutdatedDeployedPayload = false
        var missingOrOutdated: [String] = []

        for payload in manifest.payloads {
            let src = resolveSourceURL(for: payload)
            let dst = installation.installDirectory.appendingPathComponent(payload.destination)
            let backup = Self.backupURL(for: payload, in: installation.installDirectory)
            let backupExists = fs.fileExists(at: backup)

            guard fs.fileExists(at: dst) else {
                missingOrOutdated.append("\(payload.destination) missing")
                continue
            }
            guard payload.sha256 != nil || fs.fileExists(at: src) else {
                // Nothing to compare the file with until the payload is downloaded or built. That
                // is not an error: applying the fix fetches it. A backup, or a file where the game
                // ships none, means a payload was deployed here before.
                if !payload.replacesStockFile || backupExists {
                    hasOutdatedDeployedPayload = true
                }
                missingOrOutdated.append(Self.cannotCheckReason(for: payload))
                continue
            }
            do {
                let expectedHash = try payload.sha256 ?? fs.sha256Hex(at: src)
                let actualHash = try fs.sha256Hex(at: dst)
                if actualHash.lowercased() == expectedHash.lowercased() {
                    if let forward = payload.forwardOriginalTo, !backupExists {
                        missingOrOutdated.append("\(forward) missing (verify game files in Steam)")
                    } else {
                        matched += 1
                    }
                } else {
                    // For drop-in payloads (stock ships no file at destination), an existing differing file
                    // is an older deployed proxy. For stock-replacing payloads, a backup marks a prior patch.
                    if !payload.replacesStockFile || backupExists {
                        hasOutdatedDeployedPayload = true
                    }
                    missingOrOutdated.append("\(payload.destination) differs")
                }
            } catch {
                return .error("Failed to hash \(payload.destination): \(error.localizedDescription)")
            }
        }

        if matched == manifest.payloads.count { return .installed }
        if matched == 0 && !hasOutdatedDeployedPayload { return .notInstalled }
        return .partiallyInstalled(reason: missingOrOutdated.joined(separator: "; "))
    }

    public func install(manifest: GameManifest, installation: InstalledGame) async -> FixOperationResult {
        guard !manifest.payloads.isEmpty else {
            return FixOperationResult(succeeded: false, message: "Manifest \(manifest.id) declares no payloads.")
        }
        var installedFiles: [String] = []
        for payload in manifest.payloads {
            let src = resolveSourceURL(for: payload)
            let dst = installation.installDirectory.appendingPathComponent(payload.destination)
            let backup = Self.backupURL(for: payload, in: installation.installDirectory)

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

                // Forwarder proxies require the game's real original DLL to exist at `forwardOriginalTo`.
                if let forward = payload.forwardOriginalTo, !fs.fileExists(at: backup) {
                    guard fs.fileExists(at: dst) else {
                        return FixOperationResult(
                            succeeded: false,
                            message: "Cannot install forwarder proxy: \(payload.destination) is missing (verify game files in Steam)."
                        )
                    }
                    let existingHash = try fs.sha256Hex(at: dst)
                    if existingHash.lowercased() == srcHash.lowercased() {
                        return FixOperationResult(
                            succeeded: false,
                            message: "Cannot install forwarder proxy: \(payload.destination) is already patched but \(forward) is missing (verify game files in Steam)."
                        )
                    }
                    try fs.copyItem(from: dst, to: backup)
                } else if payload.replacesStockFile && fs.fileExists(at: dst) && !fs.fileExists(at: backup) {
                    // Explicit in-place stock replacement: preserve the original file once.
                    let existingHash = try fs.sha256Hex(at: dst)
                    if existingHash.lowercased() != srcHash.lowercased() {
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
            let backup = Self.backupURL(for: payload, in: installation.installDirectory)
            do {
                if fs.fileExists(at: backup) {
                    try fs.moveItem(from: backup, to: dst)
                    restored.append("\(payload.destination) (restored original)")
                } else if !payload.replacesStockFile && fs.fileExists(at: dst) {
                    // Drop-in proxy (stock ships no file): remove cleanly. Never delete a stock-replacing
                    // file if no backup exists.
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
    private let fs: FileSystemReading

    public init(
        scriptsDirectory: URL,
        runner: ProcessRunning = SystemProcessRunner(),
        fs: FileSystemReading = LocalFileSystem()
    ) {
        self.scriptsDirectory = scriptsDirectory
        self.runner = runner
        self.fs = fs
    }

    /// The installer script's path, or a message explaining why it cannot be run.
    ///
    /// Legacy installers are bash scripts that only exist in a source checkout. A packaged build
    /// does not carry them, and saying so is more useful than surfacing bash's "No such file".
    private func scriptPath(for manifest: GameManifest) -> Result<String, ScriptUnavailable> {
        guard let script = manifest.legacyInstaller else {
            return .failure(ScriptUnavailable(message: "No legacyInstaller script configured for \(manifest.id)"))
        }
        let url = scriptsDirectory.appendingPathComponent(script)
        guard fs.fileExists(at: url) else {
            return .failure(ScriptUnavailable(
                message: "\(manifest.title) uses a script-based fix (\(script)) that is not included in this build. Run \(AthenaIdentity.productName) from a source checkout to install or check it."
            ))
        }
        return .success(url.path)
    }

    private struct ScriptUnavailable: Error {
        let message: String
    }

    private func scriptEnv(for installation: InstalledGame) -> [String: String] {
        var env = ["MGVF_FRONTEND": "app"]
        if let pfx = installation.compatDataPrefix {
            env["MGVF_BOTTLE"] = pfx.path
        }
        return env
    }

    public func status(for manifest: GameManifest, installation: InstalledGame) async -> FixStatus {
        let path: String
        switch scriptPath(for: manifest) {
        case .success(let resolved): path = resolved
        case .failure(let unavailable): return .error(unavailable.message)
        }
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
        let path: String
        switch scriptPath(for: manifest) {
        case .success(let resolved): path = resolved
        case .failure(let unavailable): return FixOperationResult(succeeded: false, message: unavailable.message)
        }
        let res = await runner.run(
            executable: "/bin/bash",
            arguments: [path, installation.installDirectory.path],
            environment: scriptEnv(for: installation)
        )
        return FixOperationResult(succeeded: res.exitCode == 0, message: res.output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func restore(manifest: GameManifest, installation: InstalledGame) async -> FixOperationResult {
        let path: String
        switch scriptPath(for: manifest) {
        case .success(let resolved): path = resolved
        case .failure(let unavailable): return FixOperationResult(succeeded: false, message: unavailable.message)
        }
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
