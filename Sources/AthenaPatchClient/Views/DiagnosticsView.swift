// AthenaPatchClient -- Global System Readiness (CrossOver, NotProton, engine hook versions)
// and scoped "Revert Athena-Managed Patches" rollback action.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct DiagnosticsView: View {
    let viewModel: AthenaClientViewModel
    @State private var confirmRevert = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                readinessCard
                updatesAndPayloadsCard
                managedRollbackCard
            }
            .padding(24)
        }
        .background(AthenaTheme.canvas)
        .alert("Revert Athena-Managed Patches?", isPresented: $confirmRevert) {
            Button("Cancel", role: .cancel) {}
            Button("Revert Managed Patches", role: .destructive) {
                Task { await viewModel.revertManagedPatches() }
            }
        } message: {
            Text("This removes game payloads and .env profiles applied by Athena Patch Interface. Patches installed by third-party tools (such as MacGameFix) are not modified.")
        }
    }

    private var readinessCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Host System Readiness", systemImage: "checkmark.shield.fill")
                        .font(.headline)
                        .foregroundStyle(AthenaTheme.gold)
                    Text("Checks installed CrossOver / NotProton runners and whether your Athena runtime hook is up to date.")
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.muted)
                }
                Spacer()
                if shouldShowInstallHookButton {
                    Button {
                        Task { await viewModel.installOrUpdateAthenaHook() }
                    } label: {
                        Label(installHookButtonTitle, systemImage: "arrow.down.circle.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AthenaTheme.gold)
                    .foregroundStyle(.black)
                    .disabled(viewModel.isBusy)
                }
                Button {
                    Task { await viewModel.refreshReadiness() }
                } label: {
                    Label("Re-check", systemImage: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
            }

            VStack(spacing: 8) {
                ForEach(viewModel.readinessChecks) { item in
                    HStack(spacing: 10) {
                        Image(systemName: iconName(for: item.severity))
                            .foregroundStyle(color(for: item.severity))
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text(item.title)
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(.white)
                                if let ver = item.versionSummary {
                                    Text(ver)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .foregroundStyle(color(for: item.severity))
                                        .background(Capsule().fill(color(for: item.severity).opacity(0.16)))
                                }
                            }
                            Text(item.detail)
                                .font(.caption2.monospaced())
                                .foregroundStyle(AthenaTheme.muted)
                                .lineLimit(2)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        if let urlStr = item.helpURL, let url = URL(string: urlStr) {
                            Button {
                                viewModel.openURL(url)
                            } label: {
                                Label("Download", systemImage: "arrow.up.right.square")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(AthenaTheme.canvas.opacity(0.65))
                    )
                }
            }
        }
        .athenaCard()
    }

    private var shouldShowInstallHookButton: Bool {
        switch viewModel.hookStatus {
        // `.sourceMissing` only means the hook has not been downloaded yet; installing fetches it.
        case .notInstalled, .updateAvailable, .sourceMissing:
            return true
        case .notProtonMissing, .notProtonOutdated, .upToDate:
            return false
        }
    }

    private var installHookButtonTitle: String {
        switch viewModel.hookStatus {
        case .updateAvailable: return "Update Athena Hook"
        default: return "Install Athena Hook"
        }
    }

    private var updatesAndPayloadsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Release Payloads & Background Updates", systemImage: "arrow.down.to.line.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Download SHA-256 verified release payloads without a local compiler, or enable an opt-in daily launchd update check.")
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.muted)
                }
                Spacer()
                Button {
                    Task { await viewModel.checkForRemoteUpdates() }
                } label: {
                    Label("Check Updates", systemImage: "magnifyingglass")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isBusy)

                Button {
                    Task { await viewModel.fetchPayloads() }
                } label: {
                    Label("Sync Payloads", systemImage: "arrow.down.circle")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isBusy)
            }

            Divider().overlay(AthenaTheme.border)

            HStack {
                Toggle(isOn: Binding(
                    get: { viewModel.updateAgentStatus.isEnabled },
                    set: { enabled in
                        Task { await viewModel.setBackgroundUpdateChecker(enabled: enabled) }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Daily Background Update Checker (launchd)")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.white)
                        Text("Runs headless `athena-patch check-updates --json` daily with zero GUI memory footprint when closed.")
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.muted)
                    }
                }
                .toggleStyle(.switch)
                .tint(AthenaTheme.gold)
                .disabled(viewModel.isBusy)
            }

            if let report = viewModel.lastUpdateReport {
                VStack(alignment: .leading, spacing: 4) {
                    Text(report.hasUpdates
                         ? "\(report.updates.count) update(s) available in \(report.releaseTag):"
                         : "Up to date with \(report.releaseTag).")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(report.hasUpdates ? AthenaTheme.amber : AthenaTheme.emerald)
                    ForEach(report.updates, id: \.fileName) { item in
                        Text("• \(item.targetTitle) (\(item.fileName)): \(item.installedSha256Prefix ?? "none") → \(item.latestSha256Prefix)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(AthenaTheme.muted)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(AthenaTheme.canvas.opacity(0.65))
                )
            }
        }
        .athenaCard()
    }

    private var managedRollbackCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Athena-Managed Cleanup", systemImage: "arrow.uturn.backward.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Button(role: .destructive) {
                    confirmRevert = true
                } label: {
                    Label("Revert Athena-Managed Patches", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isBusy)
            }

            Text("Restores backed-up files and deletes .env profiles for games patched by Athena Patch Interface. Third-party tools installed alongside Athena (such as MacGameFix) are left untouched.")
                .font(.caption)
                .foregroundStyle(AthenaTheme.muted)
        }
        .athenaCard()
    }

    private func iconName(for severity: ReadinessCheck.Severity) -> String {
        switch severity {
        case .ok: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .missing: return "xmark.octagon.fill"
        }
    }

    private func color(for severity: ReadinessCheck.Severity) -> Color {
        switch severity {
        case .ok: return AthenaTheme.emerald
        case .warning: return AthenaTheme.amber
        case .missing: return AthenaTheme.crimson
        }
    }
}
