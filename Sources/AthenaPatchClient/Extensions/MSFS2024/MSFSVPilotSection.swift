// AthenaPatchClient -- VATSIM / vPilot (with Audio for VATSIM resampler proxy) setup & launcher subview.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSVPilotSection: View {
    let entry: LibraryEntry
    let viewModel: MSFS2024DetailViewModel
    @Binding var isExpanded: Bool

    var body: some View {
        let vp = viewModel.vPilotState

        MSFSCollapsibleAddOnSection(
            title: "VATSIM · vPilot (Built-in Audio for VATSIM)",
            systemImage: "headphones",
            isExpanded: $isExpanded
        ) {
            if vp.isRunning {
                Text("Running")
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(AthenaTheme.emerald)
            } else if vp.isInstalled, let ver = vp.installedVersion {
                Text("v\(ver)")
                    .font(.caption.monospaced())
                    .foregroundStyle(AthenaTheme.emerald)
            } else {
                Text("Not installed")
                    .font(.caption)
                    .foregroundStyle(AthenaTheme.muted)
            }
        } content: {
                HStack(spacing: 10) {
                    AthenaStatusPill(
                        title: "Client",
                        value: vp.isInstalled ? "vPilot \(vp.installedVersion ?? "")" : "Not Installed",
                        tint: vp.isInstalled ? AthenaTheme.emerald : AthenaTheme.muted
                    )
                    AthenaStatusPill(
                        title: "Audio Proxy",
                        value: vp.hasResamplerProxy ? "resampledmo OK" : "Auto-installs",
                        tint: vp.hasResamplerProxy ? AthenaTheme.emerald : AthenaTheme.muted
                    )
                    AthenaStatusPill(
                        title: "Settings",
                        value: vp.hasUserConfig ? "Saved" : "First-run setup",
                        tint: vp.hasUserConfig ? AthenaTheme.emerald : AthenaTheme.muted
                    )
                    AthenaStatusPill(
                        title: "Status",
                        value: vp.isRunning ? "Running" : "Stopped",
                        tint: vp.isRunning ? AthenaTheme.emerald : AthenaTheme.muted
                    )
                }

                if !vp.runnerAvailable {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(AthenaTheme.amber)
                        Text("CrossOver Rosetta runner not found under NotProton yet. Launch MSFS 2024 once via Steam first.")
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
                            Label("One-Click Install vPilot", systemImage: "arrow.down.circle.fill")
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
                            Label("Launch vPilot", systemImage: "play.fill")
                                .font(.callout.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AthenaTheme.gold)
                        .foregroundStyle(.black)
                        .disabled(viewModel.isBusy || vp.isRunning || !vp.runnerAvailable)

                        if vp.isRunning {
                            Button {
                                Task { await viewModel.stopVPilot(for: entry) }
                            } label: {
                                Label("Stop vPilot", systemImage: "stop.fill")
                                    .font(.callout.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .tint(.red)
                            .disabled(viewModel.isBusy)
                        }

                        Button {
                            Task { await viewModel.installVPilot(for: entry) }
                        } label: {
                            Label("Repair / Update", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .disabled(viewModel.isBusy || vp.isRunning || !vp.runnerAvailable)
                        .help("Reinstalls vPilot and refreshes Athena's audio proxy while preserving your vPilotConfig.xml.")

                        Button {
                            Finder.reveal(path: vp.vPilotDirectoryPath)
                        } label: {
                            Label("Open Folder", systemImage: "folder")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                    }

                    Spacer()

                    if let vpilotURL = URL(string: "https://vpilot.rosscarlson.dev") {
                        Link(destination: vpilotURL) {
                            Label("vPilot Docs", systemImage: "arrow.up.right.square")
                                .font(.caption)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("In-Sim VATSIM Checklist (Stored in MSFS Cloud Profile)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AthenaTheme.gold)
                    Text("• Sound Settings → set Character Volume to 0% (silences built-in ATC voices; stored in MSFS's binary Steam Cloud profile, not UserCfg.opt).")
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)
                    Text("• Assistance / Online Settings → turn off AI Radio Communications (ATC), Live Traffic, and Multiplayer.")
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)
                    Text("• Bind Push-to-Talk in vPilot to a joystick/yoke/controller button so it transmits globally while MSFS 2024 has focus.")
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
