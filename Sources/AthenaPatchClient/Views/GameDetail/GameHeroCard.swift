// AthenaPatchClient -- Title, support tier, and the one state-driven action for a game (apply, sync, update, repair, restore).
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct GameHeroCard: View {
    let entry: LibraryEntry
    @ObservedObject var viewModel: AthenaClientViewModel

    @State private var confirmingRestore = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(entry.manifest.title)
                            .font(.title.bold())
                            .foregroundStyle(.white)
                        SupportTierBadge(tier: entry.manifest.supportTier)
                        StatusBadge(status: entry.fixStatus)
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
                actionBar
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

    @ViewBuilder
    private var actionBar: some View {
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
