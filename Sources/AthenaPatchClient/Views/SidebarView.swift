// AthenaPatchClient -- Navigation sidebar with Library, "Show unowned" discovery toggle, and Hardware summary.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct SidebarView: View {
    @ObservedObject var viewModel: AthenaClientViewModel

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
                Section("Library (\(viewModel.filteredEntries.count))") {
                    ForEach(viewModel.filteredEntries) { entry in
                        LibraryRow(entry: entry)
                            .tag(SidebarSelection.game(entry.id))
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
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [AthenaTheme.violet.opacity(0.35), AthenaTheme.surfaceElevated],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(Circle().strokeBorder(AthenaTheme.gold.opacity(0.75), lineWidth: 1.25))
                Image(systemName: "bird.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AthenaTheme.gold)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 1) {
                Text("Athena Patch")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                Text("Apple Silicon Client")
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)
            }
            Spacer()
            Button {
                Task {
                    viewModel.refreshReadiness()
                    await viewModel.refreshLibrary()
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AthenaTheme.muted)
            }
            .buttonStyle(.plain)
            .help("Rescan Steam libraries, readiness, and profiles")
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
        let hw = viewModel.engine.hardware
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

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.manifest.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                StatusBadge(status: entry.fixStatus)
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
