// AthenaPatchClient -- Per-game detail screen. Composes the cards in `Views/GameDetail/`; each card is its
// own view so a change in one (typing in the profile editor, expanding payloads) does not re-render the rest.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct GameDetailView: View {
    let entry: LibraryEntry
    @ObservedObject var viewModel: AthenaClientViewModel

    private var detailExtension: (any GameDetailExtension)? {
        viewModel.detailExtensions.extensionFor(manifest: entry.manifest)
    }

    var body: some View {
        let snapshot = viewModel.detailSnapshot(for: entry)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                GameHeroCard(entry: entry, viewModel: viewModel)

                if entry.isOwnedAndInstalled {
                    if entry.manifest.recommendedCompatTool != nil {
                        CompatToolCard(entry: entry, viewModel: viewModel)
                    }
                    if let legacy = snapshot.launchOptions, legacy.needsMigration {
                        LaunchOptionsMigrationCard(entry: entry, inspection: legacy, viewModel: viewModel)
                    }
                    if !entry.manifest.payloads.isEmpty {
                        PayloadReadinessCard(entry: entry, viewModel: viewModel)
                    }
                    if let sections = detailExtension?.detailSections(for: entry) {
                        sections
                    }
                    ProfileEditorCard(entry: entry, detailExtension: detailExtension, viewModel: viewModel)
                    if let launchLine = viewModel.minimalLaunchOptions(for: entry) {
                        MinimalLaunchOptionsCard(entry: entry, launchLine: launchLine, viewModel: viewModel)
                    }
                    if let crashEngine = entry.manifest.crashEngine, viewModel.hasCrashDiagnoser(for: entry) {
                        CrashDiagnosticsCard(
                            entry: entry,
                            engineName: crashEngine,
                            detailExtension: detailExtension,
                            viewModel: viewModel
                        )
                    }
                } else {
                    UnownedDiscoveryCard(entry: entry, viewModel: viewModel)
                }

                if !entry.manifest.tips.isEmpty {
                    GameTipsCard(entry: entry)
                }

                if !entry.manifest.testedHardware.isEmpty || !entry.manifest.credits.isEmpty {
                    HardwareAndCreditsCard(entry: entry, viewModel: viewModel)
                }
            }
            .padding(24)
        }
        .background(AthenaTheme.canvas)
        // Steam config and payload hashes are read here, off the main thread, never from `body`.
        .task(id: entry.id) {
            await viewModel.loadDetailSnapshot(for: entry)
        }
    }
}
