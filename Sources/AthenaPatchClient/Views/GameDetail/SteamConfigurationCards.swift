// AthenaPatchClient -- Cards that reconcile Steam's own settings with what a game needs: compatibility tool and launch options.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

/// Shows whether Steam is set to the compatibility tool the manifest recommends, and offers to fix a mismatch.
struct CompatToolCard: View {
    @Environment(\.copy) private var copy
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
                    Text(copy(Copy.gamedetail.compatTool.configuredTitle(label: label)))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(copy(isInherited
                        ? Copy.gamedetail.compatTool.configuredDetailInherited(activeTool: activeTool)
                        : Copy.gamedetail.compatTool.configuredDetail(activeTool: activeTool)
                    ))
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.muted)
                }
                Spacer()
                ConfiguredBadge()
            }
            .athenaCard()

        case .mismatch(let activeTool, let isInherited, let targetTool, let label, let reason):
            let activeDisplay = activeTool ?? copy(Copy.common.label.none)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(AthenaTheme.amber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(copy(Copy.gamedetail.compatTool.mismatchTitle(label: label)))
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                        Text(copy(isInherited
                            ? Copy.gamedetail.compatTool.mismatchDetailInherited(activeTool: activeDisplay, targetTool: targetTool)
                            : Copy.gamedetail.compatTool.mismatchDetail(activeTool: activeDisplay, targetTool: targetTool)
                        ))
                            .font(.caption.monospaced())
                            .foregroundStyle(AthenaTheme.amber)
                    }
                    Spacer()
                    ConfigureInSteamButton(isDisabled: viewModel.isBusy) {
                        Task { await viewModel.applyRecommendedCompatTool(for: entry) }
                    }
                }
                Text(copy(Copy.gamedetail.compatTool.mismatchReason(reason: reason)))
                    .font(.caption)
                    .foregroundStyle(AthenaTheme.muted)
                if viewModel.isSteamRunning {
                    WarningBanner(text: copy(Copy.gamedetail.setup.steamOpenCardWarning))
                }
            }
            .athenaCard()

        case .toolMissing(let pattern, let label, let reason):
            HStack(spacing: 10) {
                Image(systemName: "xmark.octagon.fill")
                    .foregroundStyle(AthenaTheme.crimson)
                VStack(alignment: .leading, spacing: 2) {
                    Text(copy(Copy.gamedetail.compatTool.missingTitle(label: label)))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(copy(Copy.gamedetail.compatTool.missingDetail(pattern: pattern, reason: reason)))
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
    @Environment(\.copy) private var copy
    let entry: LibraryEntry
    let inspection: LaunchOptionsInspection
    let viewModel: AthenaClientViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(copy(Copy.gamedetail.launchOptions.migrationTitle), systemImage: "arrow.right.doc.on.clipboard")
                    .font(.headline)
                    .foregroundStyle(AthenaTheme.gold)
                Spacer()
                Button {
                    Task { await viewModel.migrateLegacyLaunchOptions(for: entry) }
                } label: {
                    Label(copy(Copy.gamedetail.launchOptions.migrationAction), systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(AthenaTheme.gold)
                .foregroundStyle(.black)
                .disabled(viewModel.isBusy)
            }
            Text(copy(Copy.gamedetail.launchOptions.migrationDetail(
                count: String(inspection.migratableEnv.count),
                keys: inspection.migratableEnv.keys.sorted().joined(separator: ", ")
            )))
                .font(.caption)
                .foregroundStyle(AthenaTheme.muted)
            if viewModel.isSteamRunning {
                WarningBanner(text: copy(Copy.gamedetail.setup.steamOpenCardWarning))
            }
        }
        .athenaCard(elevated: true)
    }
}

/// Shows the one line Steam Launch Options must hold, whether Steam already holds it, and offers to add it.
struct MinimalLaunchOptionsCard: View {
    @Environment(\.copy) private var copy
    let entry: LibraryEntry
    let launchLine: String
    let viewModel: AthenaClientViewModel

    var body: some View {
        // `nil` until Steam's config has been read; the card then shows the line without judging it.
        let status = viewModel.detailSnapshot(for: entry).launchOptionsReport?.status

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                statusIcon(for: status)
                Text(copy(Copy.gamedetail.launchOptions.minimalTitle))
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
                    viewModel.copyToClipboard(launchLine, label: copy(Copy.gamedetail.launchOptions.clipboardLabel))
                } label: {
                    Label(copy(Copy.common.action.copy), systemImage: "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
            }
            Text(caption(for: status))
                .font(.caption)
                .foregroundStyle(AthenaTheme.muted)
            if case .missingTokens = status, viewModel.isSteamRunning {
                WarningBanner(text: copy(Copy.gamedetail.setup.steamOpenCardWarning))
            }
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
            return copy(Copy.gamedetail.launchOptions.captionConfigured)
        case .missingTokens(_, _, let missing)?:
            return copy(Copy.gamedetail.launchOptions.captionMissing(missingTokens: missing.joined(separator: " ")))
        case .notRequired?, nil:
            return copy(Copy.gamedetail.launchOptions.captionDefault)
        }
    }
}
