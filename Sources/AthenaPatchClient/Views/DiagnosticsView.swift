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
                        let preferRelease = viewModel.remoteHookUpdate != nil
                        Task { await viewModel.installOrUpdateAthenaHook(preferReleaseOverLocalBuild: preferRelease) }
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
                    VStack(alignment: .leading, spacing: 8) {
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
                                    .lineLimit(3)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            if item.id == "app-installation",
                               viewModel.installationReport?.needsRelaunchForDiskUpdate == true {
                                Button {
                                    Task { await viewModel.relaunchForDiskUpdate() }
                                } label: {
                                    Label("Relaunch Now", systemImage: "arrow.triangle.2.circlepath")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(AthenaTheme.gold)
                                .foregroundStyle(.black)
                                .disabled(viewModel.isBusy)
                            }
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

                        if item.id == "app-installation",
                           let duplicates = viewModel.installationReport?.duplicateBundles,
                           !duplicates.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(duplicates) { extra in
                                    HStack(spacing: 8) {
                                        Text("\(extra.path)\(extra.version.map { " (v\($0))" } ?? "")")
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(AthenaTheme.amber)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        if !extra.isRunningBundle {
                                            Button {
                                                Task { await viewModel.cleanupDuplicateBundle(extra) }
                                            } label: {
                                                Label(
                                                    extra.isMountedVolume ? "Eject DMG" : "Move to Trash",
                                                    systemImage: extra.isMountedVolume ? "eject.fill" : "trash"
                                                )
                                                .font(.caption2.weight(.semibold))
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            .disabled(viewModel.isBusy)
                                        }
                                    }
                                }
                            }
                            .padding(.leading, 26)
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
        case .upToDate:
            return viewModel.remoteHookUpdate != nil
        case .notProtonMissing, .notProtonOutdated:
            return false
        }
    }

    private var installHookButtonTitle: String {
        if let remote = viewModel.remoteHookUpdate {
            return remote.isLocalDevBuild ? "Restore Release Hook" : "Update Athena Hook"
        }
        switch viewModel.hookStatus {
        case .updateAvailable: return "Update Athena Hook"
        default: return "Install Athena Hook"
        }
    }

    private var updatesAndPayloadsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label("App Updates & Background Checks", systemImage: "arrow.down.to.line.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Check for newer Athena Patch releases (or use Check for Updates… in the app menu). Game patches are fetched automatically when you apply or update a game.")
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.muted)
                }
                Spacer()
                if let appUpdate = viewModel.activeAppUpdate {
                    Button {
                        Task { await viewModel.installAppUpdate(appUpdate) }
                    } label: {
                        Label("Update to v\(appUpdate.latestVersion)", systemImage: "arrow.down.circle.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AthenaTheme.gold)
                    .foregroundStyle(.black)
                    .disabled(viewModel.isBusy)
                }
                Button {
                    Task { await viewModel.checkForRemoteUpdates() }
                } label: {
                    Label("Check for Updates", systemImage: "magnifyingglass")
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
                let appUpdate = viewModel.activeAppUpdate
                VStack(alignment: .leading, spacing: 6) {
                    if let appUpdate {
                        HStack(spacing: 8) {
                            Text("App update available: v\(appUpdate.currentVersion) → v\(appUpdate.latestVersion) (\(appUpdate.releaseTag))")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AthenaTheme.gold)
                            Spacer()
                            if let url = URL(string: appUpdate.releaseURL) {
                                Button("Release Notes") {
                                    viewModel.openURL(url)
                                }
                                .buttonStyle(.plain)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(AthenaTheme.gold)
                            }
                        }
                    } else {
                        let devCount = report.updates.filter(\.isLocalDevBuild).count
                        let updateCount = report.updates.count - devCount
                        let headline: String = if report.updates.isEmpty {
                            "\(AthenaIdentity.clientName) v\(AthenaIdentity.version) is up to date with \(report.releaseTag)."
                        } else if updateCount == 0 {
                            "\(AthenaIdentity.clientName) v\(AthenaIdentity.version) is current; \(devCount) deployed local dev build(s) differ from \(report.releaseTag):"
                        } else if devCount == 0 {
                            "\(AthenaIdentity.clientName) v\(AthenaIdentity.version) is current; \(updateCount) optional game/hook patch update(s) in \(report.releaseTag):"
                        } else {
                            "\(AthenaIdentity.clientName) v\(AthenaIdentity.version) is current; \(updateCount) patch update(s) and \(devCount) local dev build(s) differ from \(report.releaseTag):"
                        }
                        Text(headline)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(report.updates.isEmpty ? AthenaTheme.emerald : AthenaTheme.amber)
                    }
                    ForEach(report.updates, id: \.fileName) { item in
                        let suffix = item.isLocalDevBuild ? " [local dev build]" : ""
                        Text("• \(item.targetTitle) (\(item.fileName)): \(item.installedSha256Prefix ?? "none") → \(item.latestSha256Prefix)\(suffix)")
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
