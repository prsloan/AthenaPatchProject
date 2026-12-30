// AthenaPatchClient -- Per-game detail screen. Composes the cards in `Views/GameDetail/`; each card is its
// own view so a change in one (typing in the profile editor, expanding payloads) does not re-render the rest.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct GameDetailView: View {
    let entry: LibraryEntry
    let viewModel: AthenaClientViewModel

    private var detailExtension: (any GameDetailExtension)? {
        viewModel.detailExtensions.extensionFor(manifest: entry.manifest)
    }

    private func isSetupHealthy(snapshot: GameDetailSnapshot) -> Bool {
        guard snapshot.isLoaded,
              entry.fixStatus == .installed,
              snapshot.setupIssues.isEmpty,
              snapshot.launchOptions?.needsMigration != true else {
            return false
        }
        switch snapshot.compatTool {
        case .mismatch, .toolMissing:
            return false
        case .configured, .notApplicable:
            break
        }
        if case .missingTokens = snapshot.launchOptionsReport?.status {
            return false
        }
        if !entry.manifest.allPayloads.isEmpty {
            guard !snapshot.payloads.isEmpty else { return false }
            let allDeployed = snapshot.payloads.allSatisfy { item in
                if case .deployed = item.deploymentState { return true }
                return false
            }
            if !allDeployed { return false }
        }
        return true
    }

    var body: some View {
        let snapshot = viewModel.detailSnapshot(for: entry)
        let collapseSetup = (detailExtension?.prefersCollapsedSetupWhenHealthy == true)
            && isSetupHealthy(snapshot: snapshot)
        let launchOptionsMissing: Bool = {
            if case .missingTokens = snapshot.launchOptionsReport?.status { return true }
            return false
        }()

        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    GameHeroCard(entry: entry, viewModel: viewModel)

                if entry.isOwnedAndInstalled {
                    if let top = detailExtension?.topSections(for: entry) {
                        top
                    }

                    if collapseSetup {
                        HealthySetupDisclosureCard(entry: entry, snapshot: snapshot, viewModel: viewModel)
                    } else {
                        if launchOptionsMissing, let launchLine = viewModel.minimalLaunchOptions(for: entry) {
                            MinimalLaunchOptionsCard(entry: entry, launchLine: launchLine, viewModel: viewModel)
                        }
                        if entry.manifest.recommendedCompatTool != nil {
                            CompatToolCard(entry: entry, viewModel: viewModel)
                        }
                        if let legacy = snapshot.launchOptions, legacy.needsMigration {
                            LaunchOptionsMigrationCard(entry: entry, inspection: legacy, viewModel: viewModel)
                        }
                        if !entry.manifest.allPayloads.isEmpty {
                            PayloadReadinessCard(entry: entry, viewModel: viewModel)
                        }
                    }

                    if let sections = detailExtension?.detailSections(for: entry) {
                        sections
                    }

                    ProfileEditorCard(entry: entry, detailExtension: detailExtension, viewModel: viewModel)

                    if !collapseSetup, !launchOptionsMissing, let launchLine = viewModel.minimalLaunchOptions(for: entry) {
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

                if !(entry.manifest.technicalSummary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                    || !entry.manifest.testedHardware.isEmpty
                    || !entry.manifest.credits.isEmpty {
                    HardwareAndCreditsCard(entry: entry, viewModel: viewModel)
                }
            }
            .padding(24)
            }
            .background(AthenaTheme.canvas)
            .onChange(of: viewModel.scrollRequest?.id) { _, _ in
                guard let targetId = viewModel.scrollRequest?.targetId else { return }
                withAnimation(.easeInOut(duration: 0.35)) {
                    scrollProxy.scrollTo(targetId, anchor: .top)
                }
            }
        }
        // Steam config and payload hashes are read here, off the main thread, never from `body`.
        .task(id: entry.id) {
            await viewModel.loadDetailSnapshot(for: entry)
        }
    }
}

/// Compact green summary disclosure for one-time setup cards (compat tool, payloads, Steam launch options)
/// once a game is patched and healthy. Always expands automatically if any setup action is needed.
private struct HealthySetupDisclosureCard: View {
    @Environment(\.copy) private var copy
    let entry: LibraryEntry
    let snapshot: GameDetailSnapshot
    let viewModel: AthenaClientViewModel

    @State private var isExpanded: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AthenaTheme.muted)
                        .frame(width: 12)
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(AthenaTheme.emerald)
                    Text(copy(Copy.gamedetail.setup.title))
                        .font(.headline)
                        .foregroundStyle(.white)
                    Spacer()
                    HStack(spacing: 6) {
                        if case .configured(_, _, let label) = snapshot.compatTool {
                            summaryPill(label)
                        }
                        if !entry.manifest.allPayloads.isEmpty {
                            summaryPill(copy(Copy.gamedetail.setup.payloadsOK))
                        }
                        if case .configured = snapshot.launchOptionsReport?.status {
                            summaryPill(copy(Copy.gamedetail.setup.launchOptionsOK))
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 12) {
                    if entry.manifest.recommendedCompatTool != nil {
                        CompatToolCard(entry: entry, viewModel: viewModel)
                    }
                    if !entry.manifest.allPayloads.isEmpty {
                        PayloadReadinessCard(entry: entry, viewModel: viewModel)
                    }
                    if let launchLine = viewModel.minimalLaunchOptions(for: entry) {
                        MinimalLaunchOptionsCard(entry: entry, launchLine: launchLine, viewModel: viewModel)
                    }
                }
                .padding(.top, 2)
            }
        }
        .athenaCard()
    }

    private func summaryPill(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(AthenaTheme.emerald)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(AthenaTheme.emerald.opacity(0.14)))
    }
}
