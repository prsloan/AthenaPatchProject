// AthenaPatchClient -- Open/Closed UI extension seam with DI host contract.
// Each extension owns its own @MainActor @Observable ViewModel rather than growing
// AthenaClientViewModel into a monolith.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

/// What a feature-specific extension view model may ask of the app shell.
///
/// The host exposes intents and shared presentation state only. It deliberately hands out no
/// services: an extension gets the one library service it presents (for example `MSFS2024Service`)
/// through its initializer, and anything that needs several services belongs in `AthenaPatchInterface`.
@MainActor
protocol GameExtensionHost: AnyObject {
    /// Whether any user-initiated operation is running. Extensions disable their controls while it is.
    var isBusy: Bool { get }
    /// The Mac's hardware summary, for "recommended for your Mac" hints.
    var hardware: HardwareProfile { get }

    func setStatus(_ message: String?)
    func setError(_ message: String?)
    func copyText(_ text: CopyText) -> String
    func copyToClipboard(_ text: String, label: String)
    func scrollToSection(_ sectionId: String)
    func refreshLibrary() async
    func setProfileValue(_ value: String?, forKey key: String, appId: UInt32) async
    /// Refreshes the Athena runtime hook from this app version's release if needed (e.g. before
    /// switching to a graphics backend that relies on fixes in the latest `athena-engine.dylib`).
    func ensureRuntimeHookUpToDate(for manifest: GameManifest) async -> FixOperationResult?

    /// Runs one user-initiated operation with the shared busy indicator on.
    /// A returned message replaces the status banner and clears the error banner; a thrown error
    /// is shown in the error banner.
    func perform(_ operation: @MainActor () async throws -> String?) async
}

/// Protocol implemented by per-game or per-engine UI extensions in `AthenaPatchClient`.
@MainActor
protocol GameDetailExtension {
    /// Matches `GameManifest.uiExtensionId` (case-insensitive), e.g. `"msfs-2024"` or `"forzatech"`.
    var extensionId: String { get }

    /// Optional daily-use / quick-launch cards rendered immediately below `GameHeroCard`.
    func topSections(for entry: LibraryEntry) -> AnyView?

    /// When `true` and the game's setup is completely healthy (patched, compat tool configured,
    /// payloads deployed, launch options up to date), one-time setup cards collapse under a green
    /// summary disclosure so daily flight/game tools stay front and center.
    var prefersCollapsedSetupWhenHealthy: Bool { get }

    /// Optional extra quick toggles rendered inside the `.env` profile card.
    func quickToggles(for entry: LibraryEntry) -> AnyView?

    /// Optional full cards rendered in `GameDetailView` for owned/installed titles.
    func detailSections(for entry: LibraryEntry) -> AnyView?

    /// Optional extra action buttons rendered in the contextual diagnostics header.
    func diagnosticActions(for entry: LibraryEntry) -> AnyView?

    /// Optional extra diagnostic result panel rendered inside the contextual diagnostics card.
    func diagnosticResultView(for entry: LibraryEntry) -> AnyView?
}

extension GameDetailExtension {
    func topSections(for entry: LibraryEntry) -> AnyView? { nil }
    var prefersCollapsedSetupWhenHealthy: Bool { false }
    func quickToggles(for entry: LibraryEntry) -> AnyView? { nil }
    func detailSections(for entry: LibraryEntry) -> AnyView? { nil }
    func diagnosticActions(for entry: LibraryEntry) -> AnyView? { nil }
    func diagnosticResultView(for entry: LibraryEntry) -> AnyView? { nil }
}

/// Registry resolving `GameManifest.uiExtensionId` to its registered `GameDetailExtension`.
@MainActor
final class GameDetailExtensionRegistry {
    private let extensionsById: [String: any GameDetailExtension]

    init(extensions: [any GameDetailExtension]) {
        var map: [String: any GameDetailExtension] = [:]
        for ext in extensions {
            map[ext.extensionId.lowercased()] = ext
        }
        self.extensionsById = map
    }

    static func `default`(
        host: any GameExtensionHost,
        services: AthenaServices
    ) -> GameDetailExtensionRegistry {
        let forzaVM = ForzaTechDetailViewModel(host: host)
        let msfsVM = MSFS2024DetailViewModel(host: host, service: services.msfs2024)
        return GameDetailExtensionRegistry(extensions: [
            ForzaTechDetailExtension(viewModel: forzaVM),
            MSFS2024DetailExtension(viewModel: msfsVM),
        ])
    }

    func extensionFor(manifest: GameManifest) -> (any GameDetailExtension)? {
        guard let id = manifest.uiExtensionId, !id.isEmpty else { return nil }
        return extensionsById[id.lowercased()]
    }
}
