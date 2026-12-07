// StryxApp -- Navigation sidebar with Library, "Show unowned" discovery toggle, and Hardware summary.
// SPDX-License-Identifier: GPL-3.0-or-later

import StryxCore
import SwiftUI

struct SidebarView: View {
    @ObservedObject var viewModel: StryxAppViewModel

    var body: some View {
        VStack(spacing: 0) {
            brandHeader
                .padding(.horizontal, 14)
                .padding(.top, 14)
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
                        HStack {
                            Text("Diagnostics & Readiness")
                            Spacer()
                            let missing = viewModel.doctorChecks.filter { !$0.isHealthy }.count
                            if missing > 0 {
                                Text("\(missing)")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .foregroundStyle(StryxTheme.amber)
                                    .background(Capsule().fill(StryxTheme.amber.opacity(0.18)))
                            }
                        }
                    } icon: {
                        Image(systemName: "stethoscope")
                            .foregroundStyle(StryxTheme.violet)
                    }
                    .tag(SidebarSelection.diagnostics)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)

            Divider()
                .overlay(StryxTheme.border)

            hardwareFooter
                .padding(12)
        }
        .background(StryxTheme.canvas)
    }

    private var brandHeader: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [StryxTheme.violet.opacity(0.35), StryxTheme.surfaceElevated],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(Circle().strokeBorder(StryxTheme.gold.opacity(0.75), lineWidth: 1.25))
                Image(systemName: "bird.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(StryxTheme.gold)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 1) {
                Text(StryxIdentity.appName)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                Text("Apple Silicon Patcher")
                    .font(.caption2)
                    .foregroundStyle(StryxTheme.muted)
            }
            Spacer()
            Button {
                Task {
                    viewModel.refreshDoctor()
                    await viewModel.refreshLibrary()
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(StryxTheme.muted)
            }
            .buttonStyle(.plain)
            .help("Rescan Steam libraries and profiles")
        }
    }

    private var searchAndFilterBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(StryxTheme.muted)
                    .font(.caption)
                TextField("Filter games…", text: $viewModel.searchText)
                    .textFieldStyle(.plain)
                    .font(.callout)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(StryxTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(StryxTheme.border, lineWidth: 1)
            )

            Toggle(isOn: $viewModel.showUnowned) {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.caption)
                        .foregroundStyle(StryxTheme.gold)
                    Text("Show unowned")
                        .font(.caption.weight(.medium))
                }
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(StryxTheme.violet)
        }
    }

    private var hardwareFooter: some View {
        let hw = viewModel.engine.hardware
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "cpu")
                    .font(.caption)
                    .foregroundStyle(StryxTheme.gold)
                Text(hw.chipBrand)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Text("macOS \(hw.macOSMajor).\(hw.macOSMinor)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(StryxTheme.muted)
            }
            Text("\(hw.logicalCores) cores · \(hw.memoryGB) GB unified memory")
                .font(.caption2)
                .foregroundStyle(StryxTheme.muted)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(StryxTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(StryxTheme.border, lineWidth: 1)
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
                    .foregroundStyle(StryxTheme.muted)
                    .lineLimit(1)
                Spacer()
                SupportTierBadge(tier: entry.manifest.supportTier)
            }
        }
        .padding(.vertical, 4)
    }
}
