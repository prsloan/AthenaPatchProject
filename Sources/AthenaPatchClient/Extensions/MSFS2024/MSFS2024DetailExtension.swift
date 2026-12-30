// AthenaPatchClient -- Registers the MSFS 2024 cards with the game detail screen:
// daily Flight Tools bar at the top, collapsible healthy setup, ATC/Telemetry setup,
// supported add-on links, graphics presets, and runner stack / dev mode diagnostics.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AthenaPatchInterface
import SwiftUI

@MainActor
struct MSFS2024DetailExtension: GameDetailExtension {
    let extensionId = "msfs-2024"
    let viewModel: MSFS2024DetailViewModel

    var prefersCollapsedSetupWhenHealthy: Bool { true }

    func topSections(for entry: LibraryEntry) -> AnyView? {
        AnyView(
            MSFSFlightToolsBar(entry: entry, viewModel: viewModel)
                // Initial load + gentle 3s liveness polling ONLY while app is active in the foreground;
                // keyed on `entry.id` so `.env` toggles don't re-scan disk or restart polling.
                .task(id: entry.id) { [viewModel] in
                    await viewModel.reload(for: entry)
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        guard !Task.isCancelled else { break }
                        guard NSApplication.shared.isActive else { continue }
                        await viewModel.pollLiveATCStatus()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    viewModel.refreshATCStatusOnActivate(for: entry)
                }
        )
    }

    func detailSections(for entry: LibraryEntry) -> AnyView? {
        AnyView(
            VStack(alignment: .leading, spacing: 18) {
                MSFSATCPanelCard(entry: entry, viewModel: viewModel)
                MSFSSupportedAddOnLinksCard()
                MSFSGraphicsPresetCard(entry: entry, viewModel: viewModel)
                MSFSRunnerAndDevModeCard(entry: entry, viewModel: viewModel)
            }
        )
    }

    func diagnosticActions(for entry: LibraryEntry) -> AnyView? {
        AnyView(MSFSAnalyzeWineLogButton(entry: entry, viewModel: viewModel))
    }

    func diagnosticResultView(for entry: LibraryEntry) -> AnyView? {
        AnyView(MSFSLogResultContainer(entryId: entry.id, viewModel: viewModel))
    }
}

private struct MSFSAnalyzeWineLogButton: View {
    let entry: LibraryEntry
    let viewModel: MSFS2024DetailViewModel
    @Environment(\.copy) private var copy

    var body: some View {
        Button(copy(Copy.msfs2024.diagnostics.analyzeWineLog)) {
            Task { await viewModel.scanLatestLog(for: entry) }
        }
        .buttonStyle(.bordered)
    }
}

struct MSFSLogResultContainer: View {
    let entryId: String
    let viewModel: MSFS2024DetailViewModel

    var body: some View {
        if let summary = viewModel.logResultsByGame[entryId] {
            MSFSLogSummaryView(summary: summary)
        }
    }
}
