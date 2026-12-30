// AthenaPatchClient -- Global System Readiness (CrossOver, NotProton, engine hook versions)
// and scoped "Revert Athena-Managed Patches" rollback action.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct DiagnosticsView: View {
    @Environment(\.copy) private var copy
    let viewModel: AthenaClientViewModel
    @State private var confirmRevert = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                readinessCard
                updatesAndPayloadsCard
                supportCard
                managedRollbackCard
            }
            .padding(24)
        }
        .background(AthenaTheme.canvas)
        .alert(copy(Copy.app.diagnostics.rollback.alertTitle), isPresented: $confirmRevert) {
            Button(copy(Copy.common.action.cancel), role: .cancel) {}
            Button(copy(Copy.app.diagnostics.rollback.alertConfirm), role: .destructive) {
                Task { await viewModel.revertManagedPatches() }
            }
        } message: {
            Text(copy(Copy.app.diagnostics.rollback.alertMessage))
        }
    }

    private var readinessCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label(copy(Copy.app.diagnostics.readiness.title), systemImage: "checkmark.shield.fill")
                        .font(.headline)
                        .foregroundStyle(AthenaTheme.gold)
                    Text(copy(Copy.app.diagnostics.readiness.description))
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
                    Label(copy(Copy.app.diagnostics.readiness.recheck), systemImage: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isBusy)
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
                                    Label(copy(Copy.common.action.relaunchNow), systemImage: "arrow.triangle.2.circlepath")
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
                                    Label(copy(Copy.app.diagnostics.readiness.download), systemImage: "arrow.up.right.square")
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
                                                    copy(extra.isMountedVolume ? Copy.app.diagnostics.readiness.ejectDMG : Copy.app.diagnostics.readiness.moveToTrash),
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
            return copy(remote.isLocalDevBuild
                ? Copy.app.diagnostics.readiness.restoreReleaseHook
                : Copy.app.diagnostics.readiness.updateHook)
        }
        switch viewModel.hookStatus {
        case .updateAvailable: return copy(Copy.app.diagnostics.readiness.updateHook)
        default: return copy(Copy.app.diagnostics.readiness.installHook)
        }
    }

    private var updatesAndPayloadsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label(copy(Copy.app.diagnostics.updates.title), systemImage: "arrow.down.to.line.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(copy(Copy.app.diagnostics.updates.description))
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.muted)
                }
                Spacer()
                if let appUpdate = viewModel.activeAppUpdate {
                    Button {
                        Task { await viewModel.installAppUpdate(appUpdate) }
                    } label: {
                        Label(
                            copy(Copy.app.diagnostics.updates.updateToVersion(version: appUpdate.latestVersion)),
                            systemImage: "arrow.down.circle.fill"
                        )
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
                    Label(copy(Copy.common.action.checkForUpdates), systemImage: "magnifyingglass")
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
                        Text(copy(Copy.app.diagnostics.updates.backgroundTitle))
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.white)
                        Text(copy(Copy.app.diagnostics.updates.backgroundDescription))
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
                            Text(copy(Copy.app.diagnostics.updates.appAvailable(
                                currentVersion: appUpdate.currentVersion,
                                latestVersion: appUpdate.latestVersion,
                                releaseTag: appUpdate.releaseTag
                            )))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AthenaTheme.gold)
                            Spacer()
                            if let url = URL(string: appUpdate.releaseURL) {
                                Button(copy(Copy.common.action.releaseNotes)) {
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
                            copy(Copy.app.diagnostics.updates.upToDate(
                                clientName: AthenaIdentity.clientName,
                                version: AthenaIdentity.version,
                                releaseTag: report.releaseTag
                            ))
                        } else if updateCount == 0 {
                            copy(Copy.app.diagnostics.updates.devBuildsOnly(
                                clientName: AthenaIdentity.clientName,
                                version: AthenaIdentity.version,
                                devCount: String(devCount),
                                releaseTag: report.releaseTag
                            ))
                        } else if devCount == 0 {
                            copy(Copy.app.diagnostics.updates.patchUpdatesOnly(
                                clientName: AthenaIdentity.clientName,
                                version: AthenaIdentity.version,
                                updateCount: String(updateCount),
                                releaseTag: report.releaseTag
                            ))
                        } else {
                            copy(Copy.app.diagnostics.updates.mixedUpdates(
                                clientName: AthenaIdentity.clientName,
                                version: AthenaIdentity.version,
                                updateCount: String(updateCount),
                                devCount: String(devCount),
                                releaseTag: report.releaseTag
                            ))
                        }
                        Text(headline)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(report.updates.isEmpty ? AthenaTheme.emerald : AthenaTheme.amber)
                    }
                    ForEach(report.updates, id: \.stableRowId) { item in
                        let suffix = item.isLocalDevBuild ? copy(Copy.app.diagnostics.updates.localDevSuffix) : ""
                        let installedHash = item.installedSha256Prefix ?? copy(Copy.common.label.none)
                        Text("• \(item.targetTitle) (\(item.fileName)): \(installedHash) → \(item.latestSha256Prefix)\(suffix)")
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

    private var supportCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(copy(Copy.app.diagnostics.support.title), systemImage: "exclamationmark.bubble.fill")
                    .font(.headline)
                    .foregroundStyle(AthenaTheme.gold)
                Spacer()
                Button {
                    viewModel.openReportIssueSheet()
                } label: {
                    Label(copy(Copy.app.diagnostics.support.button), systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.bordered)
            }

            Text(copy(Copy.app.diagnostics.support.description))
                .font(.caption)
                .foregroundStyle(AthenaTheme.muted)
        }
        .athenaCard()
    }

    private var managedRollbackCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(copy(Copy.app.diagnostics.rollback.title), systemImage: "arrow.uturn.backward.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Button(role: .destructive) {
                    confirmRevert = true
                } label: {
                    Label(copy(Copy.app.diagnostics.rollback.button), systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isBusy)
            }

            Text(copy(Copy.app.diagnostics.rollback.description))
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

private extension AvailableUpdateItem {
    var stableRowId: String { "\(targetId)/\(fileName)" }
}
