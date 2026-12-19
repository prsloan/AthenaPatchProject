// AthenaPatchClient -- Title, support tier, and the one state-driven action for a game (apply, sync, update, repair, restore).
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct GameHeroCard: View {
    @Environment(\.copy) private var copy
    let entry: LibraryEntry
    let viewModel: AthenaClientViewModel

    @State private var confirmingRestore = false

    var body: some View {
        let snapshot = viewModel.detailSnapshot(for: entry)
        let setupIssues = snapshot.setupIssues
        let remoteUpdates = viewModel.remoteUpdates(for: entry)
        let isLocalDevBuild = !remoteUpdates.isEmpty && remoteUpdates.allSatisfy(\.isLocalDevBuild)
        let missingLaunchTokens: [String]? = {
            if case .missingTokens(_, _, let missing) = snapshot.launchOptionsReport?.status, !missing.isEmpty {
                return missing
            }
            return nil
        }()
        let needsSteamConfigWrite: Bool = {
            if missingLaunchTokens != nil { return true }
            if case .mismatch = snapshot.compatTool { return true }
            if snapshot.launchOptions?.needsMigration == true { return true }
            return false
        }()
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
                            Label(copy(Copy.gamedetail.hero.steamAppId(appId: String(appId))), systemImage: "gamecontroller")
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
                    Text(copy(Copy.gamedetail.hero.matchedRules(chipBrand: viewModel.hardware.chipBrand)))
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
                if viewModel.isSteamRunning && needsSteamConfigWrite {
                    steamRunningCallout(
                        missingTokens: missingLaunchTokens,
                        isBeforeFirstApply: entry.patchState == .notPatched
                    )
                }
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

    private func steamRunningCallout(missingTokens: [String]?, isBeforeFirstApply: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(AthenaTheme.amber)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(copy(Copy.gamedetail.setup.steamOpenWarningTitle))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AthenaTheme.amber)
                Text(copy(
                    isBeforeFirstApply && missingTokens != nil
                        ? Copy.gamedetail.setup.steamOpenWarningApply(missingTokens: (missingTokens ?? []).joined(separator: " "))
                        : Copy.gamedetail.setup.steamOpenWarningConfigure
                ))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button {
                Task { await viewModel.recheckSteamRunning() }
            } label: {
                Label(copy(Copy.gamedetail.setup.recheckSteam), systemImage: "arrow.clockwise")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(viewModel.isBusy)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AthenaTheme.amber.opacity(0.14))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(AthenaTheme.amber.opacity(0.45), lineWidth: 1)
        )
    }

    private func setupIncompleteCallout(issues: [GameSetupIssue]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(copy(Copy.gamedetail.setup.incompleteTitle), systemImage: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AthenaTheme.amber)
            ForEach(issues, id: \.id) { issue in
                Text("• \(copy(issue.copyText))")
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
            let installed = item.installedSha256Prefix ?? copy(Copy.common.label.none)
            return "\(item.fileName): \(installed) → \(item.latestSha256Prefix) (\(item.releaseTag))"
        }.joined(separator: ", ")

        HStack(spacing: 10) {
            switch entry.patchState {
            case .notPatched:
                Button {
                    Task { await viewModel.applyRecommended(for: entry) }
                } label: {
                    Label(copy(Copy.gamedetail.hero.applyLatestPatch), systemImage: "sparkles")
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
                            copy(isLocalDevBuild ? Copy.gamedetail.hero.restoreReleasePatch : Copy.gamedetail.hero.updatePatch),
                            systemImage: isLocalDevBuild ? "arrow.counterclockwise.circle.fill" : "arrow.down.circle.fill"
                        )
                        .font(.callout.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isLocalDevBuild ? AthenaTheme.gold : AthenaTheme.amber)
                    .foregroundStyle(.black)
                    .disabled(viewModel.isBusy)
                    .help(copy(
                        isLocalDevBuild
                            ? Copy.gamedetail.hero.helpLocalDevBuild(detail: remoteDetail)
                            : Copy.gamedetail.hero.helpReleaseUpdate(detail: remoteDetail)
                    ))
                } else if setupIssues.isEmpty {
                    // With setup left over, the Finish Setup button below takes this badge's place.
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(AthenaTheme.emerald)
                        Text(copy(Copy.gamedetail.hero.upToDate))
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
                    Label(
                        copy(Copy.gamedetail.hero.syncStandardProfile(count: String(changedKeys.count))),
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(AthenaTheme.gold)
                .foregroundStyle(.black)
                .disabled(viewModel.isBusy)
                .help(copy(Copy.gamedetail.hero.helpProfileDrifted(keys: changedKeys.joined(separator: ", "))))

                if !remoteUpdates.isEmpty {
                    Button {
                        Task { await viewModel.applyReleasePayloads(for: entry) }
                    } label: {
                        Label(
                            copy(isLocalDevBuild ? Copy.gamedetail.hero.restoreReleasePatch : Copy.gamedetail.hero.updatePatch),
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
                    Label(copy(Copy.gamedetail.hero.updateAvailable), systemImage: "arrow.down.circle.fill")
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
                    Label(copy(Copy.gamedetail.hero.repairFix), systemImage: "wrench.and.screwdriver.fill")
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
                    Label(copy(Copy.gamedetail.hero.finishSetup), systemImage: "exclamationmark.triangle.fill")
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
                    Label(copy(Copy.gamedetail.hero.restoreStock), systemImage: "arrow.uturn.backward")
                        .font(.callout)
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isBusy)
                // Restoring removes the fix and deletes the saved profile, so ask first.
                .confirmationDialog(
                    copy(Copy.gamedetail.hero.restoreDialogTitle(title: entry.manifest.title)),
                    isPresented: $confirmingRestore
                ) {
                    Button(copy(Copy.gamedetail.hero.restoreDialogConfirm), role: .destructive) {
                        Task { await viewModel.restore(for: entry, deleteProfile: true) }
                    }
                    Button(copy(Copy.common.action.cancel), role: .cancel) {}
                } message: {
                    Text(copy(Copy.gamedetail.hero.restoreDialogMessage))
                }
            }

            Spacer()

            if let dir = entry.installation?.installDirectory {
                Button {
                    Finder.reveal(dir)
                } label: {
                    Label(copy(Copy.gamedetail.hero.revealFolder), systemImage: "folder")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
            }
        }
    }
}
