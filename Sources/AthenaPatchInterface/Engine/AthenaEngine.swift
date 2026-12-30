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

    /// Returns a copy of this entry with an updated `.env` profile without re-scanning Steam.
    public func withActiveProfile(_ profile: GameProfile?) -> LibraryEntry {
        LibraryEntry(
            manifest: manifest,
            installation: installation,
            fixStatus: fixStatus,
            activeProfile: profile,
            recommendedProfile: recommendedProfile
        )
    }

    /// Effective standard `.env` values for the active graphics backend. When a `.runnerStack`
    /// manifest declares `d3dMetalEnv` and the user has selected `CX_GRAPHICS_BACKEND=d3dmetal`,
    /// those backend-specific overrides replace the default backend keys so switching backends is
    /// recognized as up-to-date rather than profile drift.
    public var expectedProfileValues: [String: String] {
        manifest.standardProfileValues(recommendedProfile.profile.values, forBackendOf: activeProfile?.values)
    }

    /// Returns `true` when an `.env` profile exists on disk and differs from the standard
    /// manifest/hardware defaults for the active backend (either modified standard keys or extra user-added variables).
    public var hasCustomProfileOverrides: Bool {
        guard let active = activeProfile else { return false }
        return active.values != expectedProfileValues
    }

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
            let expected = expectedProfileValues
            var diffKeys: [String] = []
            for (k, expectedVal) in expected {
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
    public let hookManager: AthenaHookManager?

    public init(
        catalog: GameCatalog,
        discovery: GameDiscovering,
        profileStore: ProfileStoring,
        coordinator: InstallCoordinator,
        hardware: HardwareProfile = .current(),
        presetResolver: ProfileResolving = HardwarePresetResolver(),
        diagnostics: CrashDiagnosticEngine = .default(),
        hookManager: AthenaHookManager? = nil
    ) {
        self.catalog = catalog
        self.discovery = discovery
        self.profileStore = profileStore
        self.coordinator = coordinator
        self.hardware = hardware
        self.presetResolver = presetResolver
        self.diagnostics = diagnostics
        self.hookManager = hookManager
    }

    /// Builds the library list. When `includeUnowned` is `false`, returns only locally installed
    /// titles; when `true`, includes every supported catalog title with Steam Store links.
    public func loadLibrary(includeUnowned: Bool) async throws -> [LibraryEntry] {
        let installed = try discovery.scanInstalledGames()
        let byAppId = Dictionary(installed.map { ($0.steamAppId, $0) }, uniquingKeysWith: { first, _ in first })

        var entries: [LibraryEntry] = []
        for manifest in catalog.manifests {
            let match = manifest.steamAppId.flatMap { byAppId[$0] }
            if !includeUnowned && match == nil { continue }
            entries.append(try await buildLibraryEntry(for: manifest, installation: match))
        }
        return entries
    }

    /// Loads a single catalog entry by game ID without hashing payloads for unrelated catalog titles.
    public func loadEntry(id gameId: String) async throws -> LibraryEntry? {
        guard let manifest = catalog.manifests.first(where: { $0.id == gameId }) else {
            return nil
        }
        let installed = try discovery.scanInstalledGames()
        let match = manifest.steamAppId.flatMap { appId in
            installed.first { $0.steamAppId == appId }
        }
        return try await buildLibraryEntry(for: manifest, installation: match)
    }

    private func buildLibraryEntry(
        for manifest: GameManifest,
        installation: InstalledGame?
    ) async throws -> LibraryEntry {
        let status = await coordinator.status(for: manifest, installation: installation)
        let savedProfile = try manifest.steamAppId.flatMap { try profileStore.loadProfile(for: $0) }
        let recommended = presetResolver.resolve(for: manifest, hardware: hardware)
        return LibraryEntry(
            manifest: manifest,
            installation: installation,
            fixStatus: status,
            activeProfile: savedProfile,
            recommendedProfile: recommended
        )
    }

    /// One-click action: installs/updates the game's fix AND writes/merges its `.env` profile
    /// so the user never has to paste Launch Options into Steam.
    ///
    /// By default (`resetProfileToDefaults == false`), existing user `.env` overrides are preserved
    /// and any newly introduced manifest defaults are merged in cleanly. Pass `resetProfileToDefaults: true`
    /// to overwrite the `.env` profile with exact standard defaults.
    public func applyRecommended(
        for entry: LibraryEntry,
        resetProfileToDefaults: Bool = false
    ) async throws -> FixOperationResult {
        guard let installation = entry.installation else {
            return FixOperationResult(succeeded: false, message: "\(entry.manifest.title) is not installed.")
        }
        let installResult = await coordinator.install(manifest: entry.manifest, installation: installation)
        guard installResult.succeeded else { return installResult }

        let standard = entry.recommendedProfile.profile
        guard let appId = entry.manifest.steamAppId else {
            return installResult
        }

        let existing = try profileStore.loadProfile(for: appId)
        if !resetProfileToDefaults, let existing {
            // Compute expected defaults for the user's currently selected backend so patching
            // never re-introduces keys belonging only to the other backend (e.g. DXVK_RELAX_FEATURES
            // when the user chose D3DMetal 4 + MetalFX).
            let expectedValues = entry.manifest.standardProfileValues(standard.values, forBackendOf: existing.values)
            // Preserve all existing user keys/values while filling in any new manifest defaults.
            var merged = existing.values
            var addedDefaults = 0
            for (k, v) in expectedValues where merged[k] == nil {
                merged[k] = v
                addedDefaults += 1
            }
            // The install above succeeded, so the binaries that carry `builtInEnv` as their defaults
            // are in place: a saved value equal to one is now redundant. An override (any other
            // value) and a key the recommended profile still sets are kept.
            var prunedBuiltIns = 0
            for (k, v) in entry.manifest.builtInEnv ?? [:] where standard.values[k] == nil && merged[k] == v {
                merged.removeValue(forKey: k)
                prunedBuiltIns += 1
            }
            if addedDefaults > 0 || prunedBuiltIns > 0 {
                let updatedProfile = GameProfile(appId: appId, values: merged)
                try profileStore.saveProfile(
                    updatedProfile,
                    headerComment: "Managed by \(AthenaIdentity.productName) for \(entry.manifest.title) on \(hardware.chipBrand) (macOS \(hardware.macOSMajor).\(hardware.macOSMinor))"
                )
                try hookManager?.syncGameProfilePluginConf(for: entry.manifest, profile: updatedProfile)
                var changes: [String] = []
                if addedDefaults > 0 {
                    changes.append("added \(addedDefaults) new default setting(s)")
                }
                if prunedBuiltIns > 0 {
                    changes.append("removed \(prunedBuiltIns) setting(s) that are now built into the patched files")
                }
                return FixOperationResult(
                    succeeded: true,
                    message: "\(installResult.message) Preserved custom profile and \(changes.joined(separator: " and ")).",
                    warnings: installResult.warnings
                )
            }
            try hookManager?.syncGameProfilePluginConf(for: entry.manifest, profile: existing)
            return FixOperationResult(
                succeeded: true,
                message: "\(installResult.message) Preserved existing .env profile.",
                warnings: installResult.warnings
            )
        }

        if !standard.values.isEmpty {
            try profileStore.saveProfile(
                standard,
                headerComment: "Recommended \(AthenaIdentity.productName) profile for \(entry.manifest.title) on \(hardware.chipBrand) (macOS \(hardware.macOSMajor).\(hardware.macOSMinor))"
            )
            try hookManager?.syncGameProfilePluginConf(for: entry.manifest, profile: standard)
            return FixOperationResult(
                succeeded: true,
                message: "\(installResult.message) Applied profile (\(standard.values.count) settings).",
                warnings: installResult.warnings
            )
        }
        return installResult
    }

    /// Resets a game's `.env` profile back to the exact standard defaults for this Mac
    /// (removing the `.env` file if the game requires no runtime variables).
    @discardableResult
    public func resetProfileToDefaults(for entry: LibraryEntry) throws -> GameProfile? {
        guard let appId = entry.manifest.steamAppId else { return nil }
        let standard = entry.recommendedProfile.profile
        if standard.values.isEmpty {
            try profileStore.deleteProfile(for: appId)
            try hookManager?.removeGameProfilePluginConf(for: appId)
            return nil
        }
        try profileStore.saveProfile(
            standard,
            headerComment: "Recommended \(AthenaIdentity.productName) profile for \(entry.manifest.title) on \(hardware.chipBrand) (macOS \(hardware.macOSMajor).\(hardware.macOSMinor))"
        )
        try hookManager?.syncGameProfilePluginConf(for: entry.manifest, profile: standard)
        return standard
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
        if let manifest = catalog.manifest(forAppId: appId) {
            try hookManager?.syncGameProfilePluginConf(for: manifest, profile: profile)
        }
        return profile
    }

    public func restore(for entry: LibraryEntry, deleteProfile: Bool = false) async throws -> FixOperationResult {
        guard let installation = entry.installation else {
            return FixOperationResult(succeeded: false, message: "\(entry.manifest.title) is not installed.")
        }
        let res = await coordinator.restore(manifest: entry.manifest, installation: installation)
        if res.succeeded && deleteProfile, let appId = entry.manifest.steamAppId {
            try profileStore.deleteProfile(for: appId)
            try hookManager?.removeGameProfilePluginConf(for: appId)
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

    /// Checks both local source availability and live destination deployment state for a game's payloads
    /// across game directories, NotProton runner clones, Wine prefixes, and NotProton plugins.
    public func payloadReadiness(
        for manifest: GameManifest,
        installation: InstalledGame? = nil,
        runtimeDirectory: URL,
        fallbackRuntimeDirectory: URL? = nil,
        notProtonLaunchersDirectory: URL = RunnerStackStrategy.defaultNotProtonLaunchersDirectory(),
        notProtonPluginsDirectory: URL = NotProtonRequirement.pluginsDirectory(),
        fs: FileSystemReading = LocalFileSystem()
    ) -> [PayloadAvailability] {
        let effectivePayloads: [FilePayload]
        if manifest.strategy == .runnerStack, let appId = manifest.steamAppId {
            let runnerStrategy = RunnerStackStrategy(
                runtimeDirectory: runtimeDirectory,
                fallbackRuntimeDirectory: fallbackRuntimeDirectory,
                notProtonLaunchersDirectory: notProtonLaunchersDirectory
            )
            let sharedName = runnerStrategy.sharedRunnerName(for: appId)
            switch manifest.runnerPayloads(forSharedRunnerName: sharedName) {
            case .supported(_, let resolved):
                effectivePayloads = resolved
            case .unsupported:
                effectivePayloads = manifest.payloads
            }
        } else {
            effectivePayloads = manifest.allPayloads
        }
        let sourceResolver = PayloadSourceResolver(
            runtimeDirectory: runtimeDirectory,
            fallbackRuntimeDirectory: fallbackRuntimeDirectory,
            fs: fs
        )
        return effectivePayloads.map { payload in
            let srcURL = sourceResolver.sourceURL(for: payload)
            let srcExists = fs.fileExists(at: srcURL)
            let dstURL = RunnerStackStrategy.destinationURL(
                for: payload,
                manifest: manifest,
                installation: installation,
                notProtonLaunchersDirectory: notProtonLaunchersDirectory,
                notProtonPluginsDirectory: notProtonPluginsDirectory
            )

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

            let hasBackup: Bool
            if payload.resolvedTargetScope == .gameDirectory {
                let backupURL = DeclarativeManifestStrategy.backupURL(for: payload, in: installation.installDirectory)
                hasBackup = fs.fileExists(at: backupURL)
            } else {
                hasBackup = true
            }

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
