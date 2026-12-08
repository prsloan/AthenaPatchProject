// AthenaPatchInterface -- Top-level OOP Engine facade coordinating Library, Profiles, and Fixes.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// High-level state driving clear, honest client actions (`Apply Latest Patch`, `Up to Date`,
/// `Sync Default Profile`, `Update Available`, etc.).
public enum PatchHealthState: Equatable, Sendable {
    case unowned
    case notPatched
    case upToDate
    case profileDrifted(changedKeys: [String])
    case updateAvailable(reason: String)
    case error(String)
}

/// Live deployment status of a declarative payload inside a game's installation folder.
public enum PayloadDeploymentState: Equatable, Sendable {
    /// Installed in the game folder and matches the current payload SHA-256.
    case deployed(sha256Prefix: String, hasBackup: Bool)
    /// Not deployed in the game folder (no file at destination; stock state).
    case notDeployed
    /// A file is present at the destination whose SHA-256 differs from the current payload
    /// (an outdated Athena payload when `hasBackup` is true, or an unpatched stock/different file).
    case outdated(installedPrefix: String, availablePrefix: String, hasBackup: Bool)
    /// The local source payload binary has not been built or downloaded yet.
    case sourceMissing
}

/// Per-game payload status combining local source readiness and live game-folder deployment state.
public struct PayloadAvailability: Equatable, Sendable, Identifiable {
    public var id: String { payload.source + "->" + payload.destination }
    public let payload: FilePayload
    public let isAvailable: Bool
    public let sourcePath: String
    public let destinationPath: String?
    public let deploymentState: PayloadDeploymentState

    public init(
        payload: FilePayload,
        isAvailable: Bool,
        sourcePath: String,
        destinationPath: String? = nil,
        deploymentState: PayloadDeploymentState? = nil
    ) {
        self.payload = payload
        self.isAvailable = isAvailable
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.deploymentState = deploymentState ?? (isAvailable ? .notDeployed : .sourceMissing)
    }
}

/// Represents a single entry in the user's Library (either installed locally or discoverable via "Show unowned").
public struct LibraryEntry: Equatable, Sendable, Identifiable {
    public var id: String { manifest.id }
    public let manifest: GameManifest
    public let installation: InstalledGame?
    public let fixStatus: FixStatus
    public let activeProfile: GameProfile?
    public let recommendedProfile: HardwarePresetResolver.Resolution

    public var isOwnedAndInstalled: Bool { installation != nil }

    /// Computes whether the game is unpatched, fully up to date, has profile drift, or has an update available.
    public var patchState: PatchHealthState {
        switch fixStatus {
        case .unowned:
            return .unowned
        case .notInstalled:
            return .notPatched
        case .partiallyInstalled(let reason):
            return .updateAvailable(reason: reason)
        case .error(let msg):
            return .error(msg)
        case .installed:
            guard manifest.steamAppId != nil, !recommendedProfile.profile.values.isEmpty else {
                return .upToDate
            }
            guard let active = activeProfile else {
                return .profileDrifted(changedKeys: recommendedProfile.profile.values.keys.sorted())
            }
            var diffKeys: [String] = []
            for (k, expectedVal) in recommendedProfile.profile.values {
                if active.values[k] != expectedVal {
                    diffKeys.append(k)
                }
            }
            return diffKeys.isEmpty ? .upToDate : .profileDrifted(changedKeys: diffKeys.sorted())
        }
    }
}

/// Primary engine facade consumed by the SwiftUI app and CLI.
/// All external dependencies (filesystem, Steam discovery, profile store, installer strategies,
/// and hardware detection) are injected via protocols for complete testability.
public final class AthenaEngine: Sendable {
    public let catalog: GameCatalog
    public let discovery: GameDiscovering
    public let profileStore: ProfileStoring
    public let coordinator: InstallCoordinator
    public let hardware: HardwareProfile
    public let presetResolver: ProfileResolving
    public let diagnostics: CrashDiagnosticEngine

    public init(
        catalog: GameCatalog,
        discovery: GameDiscovering,
        profileStore: ProfileStoring,
        coordinator: InstallCoordinator,
        hardware: HardwareProfile = .current(),
        presetResolver: ProfileResolving = HardwarePresetResolver(),
        diagnostics: CrashDiagnosticEngine = .default()
    ) {
        self.catalog = catalog
        self.discovery = discovery
        self.profileStore = profileStore
        self.coordinator = coordinator
        self.hardware = hardware
        self.presetResolver = presetResolver
        self.diagnostics = diagnostics
    }

    /// Builds the library list. When `includeUnowned` is `false`, returns only locally installed
    /// titles; when `true`, includes every supported catalog title with Steam Store links.
    public func loadLibrary(includeUnowned: Bool) async throws -> [LibraryEntry] {
        let installed = try discovery.scanInstalledGames()
        let byAppId = Dictionary(uniqueKeysWithValues: installed.map { ($0.steamAppId, $0) })

        var entries: [LibraryEntry] = []
        for manifest in catalog.manifests {
            let match = manifest.steamAppId.flatMap { byAppId[$0] }
            if !includeUnowned && match == nil { continue }
            let status = await coordinator.status(for: manifest, installation: match)
            let savedProfile = try manifest.steamAppId.flatMap { try profileStore.loadProfile(for: $0) }
            let recommended = presetResolver.resolve(for: manifest, hardware: hardware)
            entries.append(LibraryEntry(
                manifest: manifest,
                installation: match,
                fixStatus: status,
                activeProfile: savedProfile,
                recommendedProfile: recommended
            ))
        }
        return entries
    }

    /// One-click action: installs the game's fix AND writes its hardware-recommended `.env` profile
    /// so the user never has to paste Launch Options into Steam.
    public func applyRecommended(for entry: LibraryEntry) async throws -> FixOperationResult {
        guard let installation = entry.installation else {
            return FixOperationResult(succeeded: false, message: "\(entry.manifest.title) is not installed.")
        }
        let installResult = await coordinator.install(manifest: entry.manifest, installation: installation)
        guard installResult.succeeded else { return installResult }
        let hasRecommendedEnv = !entry.recommendedProfile.profile.values.isEmpty
        if entry.manifest.steamAppId != nil && hasRecommendedEnv {
            try profileStore.saveProfile(
                entry.recommendedProfile.profile,
                headerComment: "Recommended \(AthenaIdentity.clientName) profile for \(entry.manifest.title) on \(hardware.chipBrand) (macOS \(hardware.macOSMajor).\(hardware.macOSMinor))"
            )
            return FixOperationResult(
                succeeded: true,
                message: "\(installResult.message) Applied profile (\(entry.recommendedProfile.profile.values.count) settings)."
            )
        }
        return installResult
    }

    /// Updates a single setting in a game's `.env` profile without requiring Steam to be closed.
    public func setProfileValue(_ value: String?, forKey key: String, appId: UInt32) throws -> GameProfile {
        var profile = try profileStore.loadProfile(for: appId) ?? GameProfile(appId: appId)
        if let value {
            profile.values[key] = value
        } else {
            profile.values.removeValue(forKey: key)
        }
        try profileStore.saveProfile(profile, headerComment: nil)
        return profile
    }

    public func restore(for entry: LibraryEntry, deleteProfile: Bool = false) async throws -> FixOperationResult {
        guard let installation = entry.installation else {
            return FixOperationResult(succeeded: false, message: "\(entry.manifest.title) is not installed.")
        }
        let res = await coordinator.restore(manifest: entry.manifest, installation: installation)
        if res.succeeded && deleteProfile, let appId = entry.manifest.steamAppId {
            try profileStore.deleteProfile(for: appId)
        }
        return res
    }

    /// Reverts only games currently managed/patched by Athena Patch Interface (restoring payloads and
    /// removing Athena `.env` profiles). Does not attempt to modify third-party tool installations.
    public func revertManagedPatches() async throws -> FixOperationResult {
        let entries = try await loadLibrary(includeUnowned: false)
        var reverted: [String] = []
        var failures: [String] = []

        for entry in entries {
            let hasPatch: Bool
            switch entry.fixStatus {
            case .installed, .partiallyInstalled: hasPatch = true
            default: hasPatch = false
            }
            guard hasPatch || entry.activeProfile != nil else { continue }
            let res = try await restore(for: entry, deleteProfile: true)
            if res.succeeded {
                reverted.append(entry.manifest.title)
            } else {
                failures.append("\(entry.manifest.title): \(res.message)")
            }
        }

        if !failures.isEmpty {
            return FixOperationResult(succeeded: false, message: "Errors reverting: \(failures.joined(separator: "; "))")
        }
        if reverted.isEmpty {
            return FixOperationResult(succeeded: true, message: "No Athena-managed patches or profiles were active.")
        }
        return FixOperationResult(
            succeeded: true,
            message: "Reverted Athena-managed patches for: \(reverted.joined(separator: ", "))."
        )
    }

    /// Checks both local source availability and live game-folder deployment state for a game's payloads.
    public func payloadReadiness(
        for manifest: GameManifest,
        installation: InstalledGame? = nil,
        runtimeDirectory: URL,
        fs: FileSystemReading = LocalFileSystem()
    ) -> [PayloadAvailability] {
        manifest.payloads.map { payload in
            let srcURL = runtimeDirectory.appendingPathComponent(payload.source)
            let srcExists = fs.fileExists(at: srcURL)
            let dstURL = installation?.installDirectory.appendingPathComponent(payload.destination)

            guard srcExists else {
                return PayloadAvailability(
                    payload: payload,
                    isAvailable: false,
                    sourcePath: srcURL.path,
                    destinationPath: dstURL?.path,
                    deploymentState: .sourceMissing
                )
            }

            guard let installation, let dstURL, fs.fileExists(at: dstURL) else {
                return PayloadAvailability(
                    payload: payload,
                    isAvailable: true,
                    sourcePath: srcURL.path,
                    destinationPath: dstURL?.path,
                    deploymentState: .notDeployed
                )
            }

            let backupURL = DeclarativeManifestStrategy.backupURL(for: payload, in: installation.installDirectory)
            let hasBackup = fs.fileExists(at: backupURL)

            let expectedHash = (payload.sha256 ?? (try? fs.sha256Hex(at: srcURL)))?.lowercased()
            let actualHash = (try? fs.sha256Hex(at: dstURL))?.lowercased()

            let state: PayloadDeploymentState
            if let expectedHash, let actualHash {
                if actualHash == expectedHash {
                    state = .deployed(sha256Prefix: String(actualHash.prefix(8)), hasBackup: hasBackup)
                } else {
                    state = .outdated(
                        installedPrefix: String(actualHash.prefix(8)),
                        availablePrefix: String(expectedHash.prefix(8)),
                        hasBackup: hasBackup
                    )
                }
            } else {
                state = .notDeployed
            }

            return PayloadAvailability(
                payload: payload,
                isAvailable: true,
                sourcePath: srcURL.path,
                destinationPath: dstURL.path,
                deploymentState: state
            )
        }
    }
}
