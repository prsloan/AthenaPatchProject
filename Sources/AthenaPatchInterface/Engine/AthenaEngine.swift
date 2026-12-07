// AthenaPatchInterface -- Top-level OOP Engine facade coordinating Library, Profiles, and Fixes.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Represents a single entry in the user's Library (either installed locally or discoverable via "Show unowned").
public struct LibraryEntry: Equatable, Sendable, Identifiable {
    public var id: String { manifest.id }
    public let manifest: GameManifest
    public let installation: InstalledGame?
    public let fixStatus: FixStatus
    public let activeProfile: GameProfile?
    public let recommendedProfile: HardwarePresetResolver.Resolution

    public var isOwnedAndInstalled: Bool { installation != nil }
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
        if entry.manifest.steamAppId != nil {
            try profileStore.saveProfile(
                entry.recommendedProfile.profile,
                headerComment: "Recommended \(AthenaIdentity.clientName) profile for \(entry.manifest.title) on \(hardware.chipBrand) (macOS \(hardware.macOSMajor).\(hardware.macOSMinor))"
            )
        }
        return FixOperationResult(
            succeeded: true,
            message: "\(installResult.message) Applied recommended profile (\(entry.recommendedProfile.profile.values.count) settings)."
        )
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
}
