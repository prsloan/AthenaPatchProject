// AthenaPatchClient -- Navigation sidebar with Library, "Show unowned" discovery toggle, and Hardware summary.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct SidebarView: View {
    @Bindable var viewModel: AthenaClientViewModel

    var body: some View {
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
                    ForEach(viewModel.filteredEntries) { entry in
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
                        Text("Library (\(viewModel.filteredEntries.count))")
                        Button {
                            Task { await viewModel.rescanLibrary() }
                        } label: {
                            Text("(Rescan: ⌘R)")
                                .foregroundStyle(AthenaTheme.muted)
                        }
                        .buttonStyle(.plain)
                        .disabled(viewModel.isBusy)
                        .help("Rescan Steam libraries, readiness, and profiles (⌘R)")
                        Spacer(minLength: 0)
                    }
                }

                Section("System") {
                    Label {
                        HStack(spacing: 6) {
                            Text("System Readiness")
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

            hardwareFooter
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
                .help("Checking host readiness…")
        } else if missingCount > 0 {
            HStack(spacing: 5) {
                Text("\(attentionCount)")
                    .font(.caption2.bold().monospacedDigit())
                    .foregroundStyle(AthenaTheme.crimson)
                statusDot(color: AthenaTheme.crimson)
            }
            .help("\(missingCount) required component(s) missing — click to inspect")
        } else if warningCount > 0 {
            HStack(spacing: 5) {
                Text("\(warningCount)")
                    .font(.caption2.bold().monospacedDigit())
                    .foregroundStyle(AthenaTheme.amber)
                statusDot(color: AthenaTheme.amber)
            }
            .help("\(warningCount) readiness warning(s) — click to review")
        } else {
            statusDot(color: AthenaTheme.emerald)
                .help("All \(checks.count) host readiness checks passed")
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
                Text("Athena Patch")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                Text("v\(AthenaIdentity.version)")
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
                TextField("Filter games…", text: $viewModel.searchText)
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
                    Text("Show unowned")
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
                Text("macOS \(hw.macOSMajor).\(hw.macOSMinor)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(AthenaTheme.muted)
            }
            Text("\(hw.logicalCores) cores · \(hw.memoryGB) GB unified memory")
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
