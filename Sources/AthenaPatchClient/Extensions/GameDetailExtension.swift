// AthenaPatchClient -- Open/Closed UI extension seam with DI host contract.
// Each extension owns its own @MainActor ObservableObject ViewModel rather than growing
// AthenaClientViewModel into a monolith.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

/// Slim, game-agnostic host interface injected into feature-specific extension ViewModels.
@MainActor
protocol GameExtensionHost: AnyObject {
    var engine: AthenaEngine { get }
    var hookManager: AthenaHookManager { get }
    var payloadRepository: PayloadRepository { get }
    var isBusy: Bool { get set }

    func setStatus(_ message: String?)
    func setError(_ message: String?)
    func refreshLibrary() async
    func setProfileValue(_ value: String?, forKey key: String, appId: UInt32) async
}

/// Protocol implemented by per-game or per-engine UI extensions in `AthenaPatchClient`.
@MainActor
protocol GameDetailExtension {
    /// Matches `GameManifest.uiExtensionId` (case-insensitive), e.g. `"msfs-2024"` or `"forzatech"`.
    var extensionId: String { get }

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
        runnerStackStrategy: RunnerStackStrategy
    ) -> GameDetailExtensionRegistry {
        let forzaVM = ForzaTechDetailViewModel(host: host)
        let msfsVM = MSFS2024DetailViewModel(
            host: host,
            runnerStackStrategy: runnerStackStrategy,
            userCfgManager: MSFSUserCfgManager()
        )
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
