// AthenaPatchClient -- Cards that reconcile Steam's own settings with what a game needs: compatibility tool and launch options.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

/// Shows whether Steam is set to the compatibility tool the manifest recommends, and offers to fix a mismatch.
struct CompatToolCard: View {
    let entry: LibraryEntry
    @ObservedObject var viewModel: AthenaClientViewModel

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
                Text("Configured")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AthenaTheme.emerald)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(AthenaTheme.emerald.opacity(0.16)))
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
                    Button {
                        Task { await viewModel.applyRecommendedCompatTool(for: entry) }
                    } label: {
                        Label("Configure in Steam", systemImage: "wand.and.stars")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AthenaTheme.gold)
                    .foregroundStyle(.black)
                    .disabled(viewModel.isBusy)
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
    @ObservedObject var viewModel: AthenaClientViewModel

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
