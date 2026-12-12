// AthenaPatchClient -- Title, support tier, and the one state-driven action for a game (apply, sync, update, repair, restore).
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct GameHeroCard: View {
    let entry: LibraryEntry
    let viewModel: AthenaClientViewModel

    @State private var confirmingRestore = false

    var body: some View {
        let setupIssues = viewModel.setupIssues(for: entry)
        let remoteUpdates = viewModel.remoteUpdates(for: entry)
        let isLocalDevBuild = !remoteUpdates.isEmpty && remoteUpdates.allSatisfy(\.isLocalDevBuild)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(entry.manifest.title)
                            .font(.title.bold())
                            .foregroundStyle(.white)
                        SupportTierBadge(tier: entry.manifest.supportTier)
                        StatusBadge(
                            status: entry.fixStatus,
                            needsSetup: !setupIssues.isEmpty,
                            hasUpdate: !remoteUpdates.isEmpty,
                            isLocalDevBuild: isLocalDevBuild
                        )
                    }
                    HStack(spacing: 12) {
                        Label(entry.manifest.graphicsBackend, systemImage: "cube.transparent")
                        if let appId = entry.manifest.steamAppId {
                            Label("Steam AppID \(String(appId))", systemImage: "gamecontroller")
                        }
                        Label(entry.manifest.strategy.rawValue, systemImage: "wrench.and.screwdriver")
                    }
                    .font(.caption)
                    .foregroundStyle(AthenaTheme.muted)
                }
                Spacer()
            }

            Text(entry.manifest.summary)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)

            if !entry.recommendedProfile.appliedRuleIds.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "wand.and.stars")
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.gold)
                    Text("Matched rules for your \(viewModel.hardware.chipBrand):")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AthenaTheme.muted)
                    ForEach(entry.recommendedProfile.appliedRuleIds, id: \.self) { ruleId in
                        Text(ruleId)
                            .font(.caption2.monospaced())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .foregroundStyle(AthenaTheme.gold)
                            .background(Capsule().fill(AthenaTheme.gold.opacity(0.15)))
                    }
                }
            }

            if entry.isOwnedAndInstalled {
                if !setupIssues.isEmpty {
                    setupIncompleteCallout(issues: setupIssues)
                }
                actionBar(setupIssues: setupIssues, remoteUpdates: remoteUpdates, isLocalDevBuild: isLocalDevBuild)
            }
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AthenaTheme.heroGradient)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(AthenaTheme.gold.opacity(0.35), lineWidth: 1)
        )
    }

    private func setupIncompleteCallout(issues: [GameSetupIssue]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Setup incomplete before launching", systemImage: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AthenaTheme.amber)
            ForEach(issues, id: \.id) { issue in
                Text("• \(issue.summary)")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AthenaTheme.amber.opacity(0.14))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(AthenaTheme.amber.opacity(0.4), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func actionBar(
        setupIssues: [GameSetupIssue],
        remoteUpdates: [AvailableUpdateItem],
        isLocalDevBuild: Bool
    ) -> some View {
        let remoteDetail = remoteUpdates.map { item in
            "\(item.fileName): \(item.installedSha256Prefix ?? "none") → \(item.latestSha256Prefix) (\(item.releaseTag))"
        }.joined(separator: ", ")

        HStack(spacing: 10) {
            switch entry.patchState {
            case .notPatched:
                Button {
                    Task { await viewModel.applyRecommended(for: entry) }
                } label: {
                    Label("Apply Latest Patch", systemImage: "sparkles")
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(AthenaTheme.violet)
                .disabled(viewModel.isBusy)

            case .upToDate:
                if !remoteUpdates.isEmpty {
                    Button {
                        Task { await viewModel.applyReleasePayloads(for: entry) }
                    } label: {
                        Label(
                            isLocalDevBuild ? "Restore Release Patch" : "Update Patch",
                            systemImage: isLocalDevBuild ? "arrow.counterclockwise.circle.fill" : "arrow.down.circle.fill"
                        )
                        .font(.callout.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isLocalDevBuild ? AthenaTheme.gold : AthenaTheme.amber)
                    .foregroundStyle(.black)
                    .disabled(viewModel.isBusy)
                    .help(
                        isLocalDevBuild
                            ? "Deployed files match a local dev build that differs from canonical release: \(remoteDetail)"
                            : "Update available in canonical release: \(remoteDetail)"
                    )
                } else if setupIssues.isEmpty {
                    // With setup left over, the Finish Setup button below takes this badge's place.
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(AthenaTheme.emerald)
                        Text("Up to Date")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(AthenaTheme.emerald)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(AthenaTheme.emerald.opacity(0.15))
                    )
                }

            case .profileDrifted(let changedKeys):
                Button {
                    Task { await viewModel.applyRecommended(for: entry, resetProfileToDefaults: true) }
                } label: {
                    Label("Sync Standard Profile (\(changedKeys.count))", systemImage: "arrow.triangle.2.circlepath")
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(AthenaTheme.gold)
                .foregroundStyle(.black)
                .disabled(viewModel.isBusy)
                .help("Differs from standard defaults on: \(changedKeys.joined(separator: ", "))")

                if !remoteUpdates.isEmpty {
                    Button {
                        Task { await viewModel.applyReleasePayloads(for: entry) }
                    } label: {
                        Label(
                            isLocalDevBuild ? "Restore Release Patch" : "Update Patch",
                            systemImage: isLocalDevBuild ? "arrow.counterclockwise.circle.fill" : "arrow.down.circle.fill"
                        )
                        .font(.callout.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.isBusy)
                    .help(remoteDetail)
                }

            case .updateAvailable(let reason):
                Button {
                    Task { await viewModel.applyRecommended(for: entry) }
                } label: {
                    Label("Update Available", systemImage: "arrow.down.circle.fill")
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(AthenaTheme.amber)
                .foregroundStyle(.black)
                .disabled(viewModel.isBusy)
                .help(reason)

            case .error(let msg):
                Button {
                    Task { await viewModel.applyRecommended(for: entry) }
                } label: {
                    Label("Repair Fix", systemImage: "wrench.and.screwdriver.fill")
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(AthenaTheme.crimson)
                .disabled(viewModel.isBusy)
                .help(msg)

            case .unowned:
                EmptyView()
            }

            // Offered in every patched state, since the callout above tells the user to click it.
            // Hidden when the only thing left is something Athena cannot do, like updating NotProton.
            if setupIssues.contains(where: \.canBeFinishedAutomatically) {
                Button {
                    Task { await viewModel.finishSetup(for: entry) }
                } label: {
                    Label("Finish Setup", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(AthenaTheme.amber)
                .foregroundStyle(.black)
                .disabled(viewModel.isBusy)
            }

            if entry.fixStatus != .notInstalled {
                Button(role: .destructive) {
                    confirmingRestore = true
                } label: {
                    Label("Restore Stock", systemImage: "arrow.uturn.backward")
                        .font(.callout)
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isBusy)
                // Restoring removes the fix and deletes the saved profile, so ask first.
                .confirmationDialog(
                    "Restore \(entry.manifest.title) to stock?",
                    isPresented: $confirmingRestore
                ) {
                    Button("Restore Stock and Delete Profile", role: .destructive) {
                        Task { await viewModel.restore(for: entry, deleteProfile: true) }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This removes the installed fix files and deletes this game's saved .env profile. You can apply the patch again at any time.")
                }
            }

            Spacer()

            if let dir = entry.installation?.installDirectory {
                Button {
                    Finder.reveal(dir)
                } label: {
                    Label("Reveal Folder", systemImage: "folder")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
            }
        }
    }
}
