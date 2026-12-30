// AthenaPatchClient -- VATSIM / vPilot (with Audio for VATSIM resampler proxy) setup & launcher subview.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSVPilotSection: View {
    let entry: LibraryEntry
    let viewModel: MSFS2024DetailViewModel
    @Binding var isExpanded: Bool
    @Environment(\.copy) private var copy

    var body: some View {
        let vp = viewModel.vPilotState

        MSFSCollapsibleAddOnSection(
            title: copy(Copy.msfs2024.vPilot.title),
            systemImage: "headphones",
            isExpanded: $isExpanded
        ) {
            if vp.isRunning {
                Text(copy(Copy.common.status.running))
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(AthenaTheme.emerald)
            } else if vp.isInstalled, let ver = vp.installedVersion {
                Text("v\(ver)")
                    .font(.caption.monospaced())
                    .foregroundStyle(AthenaTheme.emerald)
            } else {
                Text(copy(Copy.common.status.notInstalled))
                    .font(.caption)
                    .foregroundStyle(AthenaTheme.muted)
            }
        } content: {
            Text(copy(Copy.msfs2024.vPilot.description))
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)

            HStack(spacing: 10) {
                AthenaStatusPill(
                    title: copy(Copy.msfs2024.vPilot.pill.clientTitle),
                    value: vp.isInstalled
                        ? copy(Copy.msfs2024.vPilot.pill.clientInstalled(version: vp.installedVersion ?? "")).trimmingCharacters(in: .whitespaces)
                        : copy(Copy.msfs2024.vPilot.pill.clientNotInstalled),
                    tint: vp.isInstalled ? AthenaTheme.emerald : AthenaTheme.muted
                )
                AthenaStatusPill(
                    title: copy(Copy.msfs2024.vPilot.pill.audioProxyTitle),
                    value: vp.hasResamplerProxy ? copy(Copy.msfs2024.vPilot.pill.audioProxyOK) : copy(Copy.msfs2024.vPilot.pill.audioProxyAuto),
                    tint: vp.hasResamplerProxy ? AthenaTheme.emerald : AthenaTheme.muted
                )
                AthenaStatusPill(
                    title: copy(Copy.msfs2024.vPilot.pill.settingsTitle),
                    value: vp.hasUserConfig ? copy(Copy.msfs2024.vPilot.pill.settingsSaved) : copy(Copy.msfs2024.vPilot.pill.settingsFirstRun),
                    tint: vp.hasUserConfig ? AthenaTheme.emerald : AthenaTheme.muted
                )
                AthenaStatusPill(
                    title: copy(Copy.common.label.status),
                    value: vp.isRunning ? copy(Copy.common.status.running) : copy(Copy.common.status.stopped),
                    tint: vp.isRunning ? AthenaTheme.emerald : AthenaTheme.muted
                )
            }

            if !vp.runnerAvailable {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(AthenaTheme.amber)
                    Text(copy(Copy.msfs2024.shared.warning.noRunner))
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.amber)
                }
            }

            if let progress = viewModel.vPilotProgress {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(progress)
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.gold)
                }
            }

            HStack(spacing: 10) {
                if !vp.isInstalled {
                    Button {
                        Task { await viewModel.installVPilot(for: entry) }
                    } label: {
                        Label(copy(Copy.msfs2024.vPilot.button.install), systemImage: "arrow.down.circle.fill")
                            .font(.callout.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AthenaTheme.gold)
                    .foregroundStyle(.black)
                    .disabled(viewModel.isBusy || !vp.runnerAvailable)
                } else {
                    Button {
                        Task { await viewModel.launchVPilot(for: entry) }
                    } label: {
                        Label(copy(Copy.msfs2024.vPilot.button.launch), systemImage: "play.fill")
                            .font(.callout.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AthenaTheme.gold)
                    .foregroundStyle(.black)
                    .disabled(viewModel.isBusy || viewModel.isLaunchingVPilot || vp.isRunning || !vp.runnerAvailable)

                    if vp.isRunning {
                        Button {
                            Task { await viewModel.stopVPilot(for: entry) }
                        } label: {
                            Label(copy(Copy.msfs2024.vPilot.button.stop), systemImage: "stop.fill")
                                .font(.callout.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .disabled(viewModel.isBusy)
                    }

                    Button {
                        Task { await viewModel.installVPilot(for: entry) }
                    } label: {
                        Label(copy(Copy.msfs2024.vPilot.button.repair), systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.isBusy || viewModel.isLaunchingVPilot || vp.isRunning || !vp.runnerAvailable)
                    .help(copy(Copy.msfs2024.vPilot.button.repairHelp))

                    Button {
                        Finder.reveal(path: vp.vPilotDirectoryPath)
                    } label: {
                        Label(copy(Copy.common.action.openFolder), systemImage: "folder")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                if let vpilotURL = URL(string: "https://vpilot.rosscarlson.dev") {
                    Link(destination: vpilotURL) {
                        Label(copy(Copy.msfs2024.vPilot.button.docs), systemImage: "arrow.up.right.square")
                            .font(.caption)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(copy(Copy.msfs2024.vPilot.checklist.title))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AthenaTheme.gold)
                Text(copy(Copy.msfs2024.vPilot.checklist.sound))
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)
                Text(copy(Copy.msfs2024.vPilot.checklist.assistance))
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)
                Text(copy(Copy.msfs2024.vPilot.checklist.ptt))
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(AthenaTheme.surfaceElevated.opacity(0.75))
            )
        }
    }
}
