// AthenaPatchClient -- Registers the MSFS 2024 cards with the game detail screen: runner stack and diagnostics, graphics presets, ATC and VATSIM.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

@MainActor
struct MSFS2024DetailExtension: GameDetailExtension {
    let extensionId = "msfs-2024"
    let viewModel: MSFS2024DetailViewModel

    func detailSections(for entry: LibraryEntry) -> AnyView? {
        AnyView(
            VStack(alignment: .leading, spacing: 18) {
                MSFSRunnerAndDevModeCard(entry: entry, viewModel: viewModel)
                MSFSGraphicsPresetCard(entry: entry, viewModel: viewModel)
                MSFSATCPanelCard(entry: entry, viewModel: viewModel)
            }
            // One load for all three cards. `entry` changes whenever the library is refreshed
            // (for example after a profile edit), which re-runs it.
            .task(id: entry) { [viewModel] in
                await viewModel.reload(for: entry)
            }
        )
    }

    func diagnosticActions(for entry: LibraryEntry) -> AnyView? {
        AnyView(
            Button("Analyze Wine Log") {
                Task { await viewModel.scanLatestLog(for: entry) }
            }
            .buttonStyle(.bordered)
        )
    }

    func diagnosticResultView(for entry: LibraryEntry) -> AnyView? {
        AnyView(MSFSLogResultContainer(entryId: entry.id, viewModel: viewModel))
    }
}

struct MSFSLogResultContainer: View {
    let entryId: String
    @ObservedObject var viewModel: MSFS2024DetailViewModel

    var body: some View {
        if let summary = viewModel.logResultsByGame[entryId] {
            MSFSLogSummaryView(summary: summary)
        }
    }
}
