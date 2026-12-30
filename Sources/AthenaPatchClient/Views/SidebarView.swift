// AthenaPatchClient -- Navigation sidebar with Library, "Show unowned" discovery toggle, and Hardware summary.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct SidebarView: View {
    @Environment(\.copy) private var copy
    @Bindable var viewModel: AthenaClientViewModel

    var body: some View {
        let filteredEntries = viewModel.filteredEntries
        VStack(spacing: 0) {
            brandHeader
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 10)

            searchAndFilterBar
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

            List(selection: $viewModel.selection) {
                Section {
                    ForEach(filteredEntries) { entry in
                        let remoteUpdates = viewModel.remoteUpdates(for: entry)
                        LibraryRow(
                            entry: entry,
                            needsSetup: !viewModel.setupIssues(for: entry).isEmpty,
                            hasUpdate: !remoteUpdates.isEmpty,
                            isLocalDevBuild: !remoteUpdates.isEmpty && remoteUpdates.allSatisfy(\.isLocalDevBuild)
                        )
                            .tag(SidebarSelection.game(entry.id))
                    }
                } header: {
                    HStack(spacing: 4) {
                        Text(copy(Copy.app.sidebar.libraryHeader(count: String(filteredEntries.count))))
                        Button {
                            Task { await viewModel.rescanLibrary() }
                        } label: {
                            Text(copy(Copy.app.sidebar.rescanShortcut))
                                .foregroundStyle(AthenaTheme.muted)
                        }
                        .buttonStyle(.plain)
                        .disabled(viewModel.isBusy)
                        .help(copy(Copy.app.sidebar.rescanHelp))
                        Spacer(minLength: 0)
                    }
                }

                Section(copy(Copy.app.sidebar.systemSection)) {
                    Label {
                        HStack(spacing: 6) {
                            Text(copy(Copy.app.sidebar.systemReadiness))
                            Spacer()
                            readinessBlip
                        }
                    } icon: {
                        Image(systemName: "stethoscope")
                            .foregroundStyle(AthenaTheme.violet)
                    }
                    .tag(SidebarSelection.diagnostics)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)

            Divider()
                .overlay(AthenaTheme.border)

            VStack(spacing: 8) {
                hardwareFooter
                Button {
                    viewModel.openReportIssueSheet()
                } label: {
                    Label(copy(Copy.app.sidebar.reportIssue), systemImage: "exclamationmark.bubble")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(copy(Copy.app.sidebar.reportIssueHelp))
            }
            .padding(12)
        }
        .background(AthenaTheme.canvas)
    }

    @ViewBuilder
    private var readinessBlip: some View {
        let checks = viewModel.readinessChecks
        let missingCount = checks.filter { $0.severity == .missing }.count
        let warningCount = checks.filter { $0.severity == .warning }.count
        let attentionCount = missingCount + warningCount

        if checks.isEmpty {
            Circle()
                .fill(AthenaTheme.muted.opacity(0.5))
                .frame(width: 8, height: 8)
                .help(copy(Copy.app.sidebar.readiness.checking))
        } else if missingCount > 0 {
            HStack(spacing: 5) {
                Text("\(attentionCount)")
                    .font(.caption2.bold().monospacedDigit())
                    .foregroundStyle(AthenaTheme.crimson)
                statusDot(color: AthenaTheme.crimson)
            }
            .help(copy(Copy.app.sidebar.readiness.missingHelp(count: String(missingCount))))
        } else if warningCount > 0 {
            HStack(spacing: 5) {
                Text("\(warningCount)")
                    .font(.caption2.bold().monospacedDigit())
                    .foregroundStyle(AthenaTheme.amber)
                statusDot(color: AthenaTheme.amber)
            }
            .help(copy(Copy.app.sidebar.readiness.warningHelp(count: String(warningCount))))
        } else {
            statusDot(color: AthenaTheme.emerald)
                .help(copy(Copy.app.sidebar.readiness.allPassedHelp(count: String(checks.count))))
        }
    }

    private func statusDot(color: Color) -> some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .shadow(color: color.opacity(0.65), radius: 3)
    }

    private var brandHeader: some View {
        HStack(spacing: 10) {
            AthenaOwlMarkView(size: 36, withSquircleBackdrop: true)

            VStack(alignment: .leading, spacing: 1) {
                Text(copy(Copy.app.sidebar.brandTitle))
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                Text(copy(Copy.app.sidebar.versionBadge(version: AthenaIdentity.version)))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(AthenaTheme.muted)
            }
            Spacer()
        }
    }

    private var searchAndFilterBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(AthenaTheme.muted)
                    .font(.caption)
                TextField(copy(Copy.app.sidebar.filterPlaceholder), text: $viewModel.searchText)
                    .textFieldStyle(.plain)
                    .font(.callout)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(AthenaTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(AthenaTheme.border, lineWidth: 1)
            )

            Toggle(isOn: $viewModel.showUnowned) {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.gold)
                    Text(copy(Copy.app.sidebar.showUnowned))
                        .font(.caption.weight(.medium))
                }
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(AthenaTheme.violet)
        }
    }

    private var hardwareFooter: some View {
        let hw = viewModel.hardware
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "cpu")
                    .font(.caption)
                    .foregroundStyle(AthenaTheme.gold)
                Text(hw.chipBrand)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Text(copy(Copy.app.sidebar.hardwareOS(
                    major: String(hw.macOSMajor),
                    minor: String(hw.macOSMinor)
                )))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(AthenaTheme.muted)
            }
            Text(copy(Copy.app.sidebar.hardwareSummary(
                cores: String(hw.logicalCores),
                memoryGB: String(hw.memoryGB)
            )))
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(AthenaTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(AthenaTheme.border, lineWidth: 1)
        )
    }
}

private struct LibraryRow: View {
    let entry: LibraryEntry
    let needsSetup: Bool
    let hasUpdate: Bool
    let isLocalDevBuild: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.manifest.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                StatusBadge(
                    status: entry.fixStatus,
                    needsSetup: needsSetup,
                    hasUpdate: hasUpdate,
                    isLocalDevBuild: isLocalDevBuild
                )
            }
            HStack(spacing: 6) {
                Text(entry.manifest.graphicsBackend)
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)
                    .lineLimit(1)
                Spacer()
                SupportTierBadge(tier: entry.manifest.supportTier)
            }
        }
        .padding(.vertical, 4)
    }
}
