// AthenaPatchClient -- Cards that reconcile Steam's own settings with what a game needs: compatibility tool and launch options.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

/// Shows whether Steam is set to the compatibility tool the manifest recommends, and offers to fix a mismatch.
struct CompatToolCard: View {
    let entry: LibraryEntry
    let viewModel: AthenaClientViewModel

    @ViewBuilder
    var body: some View {
        let status = viewModel.detailSnapshot(for: entry).compatTool
        switch status {
        case .notApplicable:
            EmptyView()

        case .configured(let activeTool, let isInherited, let label):
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(AthenaTheme.emerald)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Compatibility Tool: \(label)")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("Steam is configured to \(activeTool)\(isInherited ? " (inherited global default)" : "").")
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.muted)
                }
                Spacer()
                ConfiguredBadge()
            }
            .athenaCard()

        case .mismatch(let activeTool, let isInherited, let targetTool, let label, let reason):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(AthenaTheme.amber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Recommended Compatibility Tool: \(label)")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("Currently: \(activeTool ?? "none")\(isInherited ? " (global default)" : "") → Recommended: \(targetTool)")
                            .font(.caption.monospaced())
                            .foregroundStyle(AthenaTheme.amber)
                    }
                    Spacer()
                    ConfigureInSteamButton(isDisabled: viewModel.isBusy) {
                        Task { await viewModel.applyRecommendedCompatTool(for: entry) }
                    }
                }
                Text("\(reason) (Quit Steam first so Steam doesn't overwrite config.vdf on exit.)")
                    .font(.caption)
                    .foregroundStyle(AthenaTheme.muted)
            }
            .athenaCard()

        case .toolMissing(let pattern, let label, let reason):
            HStack(spacing: 10) {
                Image(systemName: "xmark.octagon.fill")
                    .foregroundStyle(AthenaTheme.crimson)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Missing Compatibility Tool: \(label)")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("Expected \(pattern) in Steam compatibilitytools.d. \(reason)")
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.muted)
                }
                Spacer()
            }
            .athenaCard()
        }
    }
}

/// Offers to move in-process variables out of Steam Launch Options into the game's `.env` profile.
struct LaunchOptionsMigrationCard: View {
    let entry: LibraryEntry
    let inspection: LaunchOptionsInspection
    let viewModel: AthenaClientViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Legacy Steam Launch Options Detected", systemImage: "arrow.right.doc.on.clipboard")
                    .font(.headline)
                    .foregroundStyle(AthenaTheme.gold)
                Spacer()
                Button {
                    Task { await viewModel.migrateLegacyLaunchOptions(for: entry) }
                } label: {
                    Label("Migrate to Athena .env", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(AthenaTheme.gold)
                .foregroundStyle(.black)
                .disabled(viewModel.isBusy)
            }
            Text("Found \(inspection.migratableEnv.count) in-process variable(s) in Steam Launch Options (\(inspection.migratableEnv.keys.sorted().joined(separator: ", "))). Migrating moves them into your Athena .env profile and trims Steam Launch Options (quit Steam first).")
                .font(.caption)
                .foregroundStyle(AthenaTheme.muted)
        }
        .athenaCard(elevated: true)
    }
}

/// Shows the one line Steam Launch Options must hold, whether Steam already holds it, and offers to add it.
struct MinimalLaunchOptionsCard: View {
    let entry: LibraryEntry
    let launchLine: String
    let viewModel: AthenaClientViewModel

    var body: some View {
        // `nil` until Steam's config has been read; the card then shows the line without judging it.
        let status = viewModel.detailSnapshot(for: entry).launchOptionsReport?.status

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                statusIcon(for: status)
                Text("Minimal Steam Launch Options (One-Time)")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                switch status {
                case .configured?:
                    ConfiguredBadge()
                case .missingTokens?:
                    ConfigureInSteamButton(isDisabled: viewModel.isBusy) {
                        Task { await viewModel.applyMinimalLaunchOptions(for: entry) }
                    }
                case .notRequired?, nil:
                    EmptyView()
                }
                Button {
                    viewModel.copyToClipboard(launchLine, label: "Steam Launch Options")
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
            }
            Text(caption(for: status))
                .font(.caption)
                .foregroundStyle(AthenaTheme.muted)
            Text(launchLine)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(AthenaTheme.canvas)
                )
        }
        .athenaCard()
    }

    @ViewBuilder
    private func statusIcon(for status: LaunchOptionsStatus?) -> some View {
        switch status {
        case .configured?:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(AthenaTheme.emerald)
        case .missingTokens?:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(AthenaTheme.amber)
        case .notRequired?, nil:
            EmptyView()
        }
    }

    private func caption(for status: LaunchOptionsStatus?) -> String {
        switch status {
        case .configured?:
            return "Steam Launch Options include all required pre-Wine runner/overlay tokens; all GPU, D3DMetal, HUD, and proxy variables live in your Athena Patch .env profile."
        case .missingTokens(_, _, let missing)?:
            return "Steam Launch Options are missing \(missing.joined(separator: " ")). NotProton reads these before Wine starts, so they cannot come from the .env profile. Click Configure in Steam (quit Steam first), or paste the line below into Steam → Properties → Launch Options."
        case .notRequired?, nil:
            return "Only pre-Wine runner/overlay tokens stay in Steam; all GPU, D3DMetal, HUD, and proxy variables live in your Athena Patch .env profile."
        }
    }
}
