// AthenaPatchClient -- Collapsible MSFS 2024 online flying panel: SimConnect TCP, VATSIM Mode, and vPilot.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSATCPanelCard: View {
    let entry: LibraryEntry
    @ObservedObject var viewModel: MSFS2024DetailViewModel
    @State private var isExpanded: Bool = false
    @State private var vatsimExpanded: Bool = true

    var body: some View {
        let simConnect = viewModel.simConnectState
        let vp = viewModel.vPilotState
        let userCfg = viewModel.userCfgState

        VStack(alignment: .leading, spacing: 12) {
            // Outer collapsible header
            Button {
                let willExpand = !isExpanded
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded = willExpand
                }
                if willExpand {
                    viewModel.refreshATCStatus(for: entry)
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AthenaTheme.muted)
                        .frame(width: 12)
                    Label("SimConnect & ATC", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("SimConnect · VATSIM")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AthenaTheme.gold)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(AthenaTheme.gold.opacity(0.16)))
                    Spacer()
                    headerSummaryBadge(vp: vp, simConnect: simConnect)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider().overlay(AthenaTheme.border)

                // 1. SimConnect TCP Bridge
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("SimConnect TCP Bridge", systemImage: "cable.connector")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Spacer()
                        simConnectStatusBadge(simConnect: simConnect)
                        Button {
                            viewModel.refreshATCStatus(for: entry)
                        } label: {
                            Label("Refresh SimConnect and vPilot status", systemImage: "arrow.clockwise")
                                .labelStyle(.iconOnly)
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .help("Refresh SimConnect and vPilot status")
                    }

                    Text("Enables SimConnect over TCP for companion apps, trackers, and ATC clients like vPilot.")
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)

                    HStack(spacing: 16) {
                        Toggle("Enable Local TCP (127.0.0.1:\(simConnect.port))", isOn: Binding(
                            get: { simConnect.localEnabled },
                            set: { enabled in
                                Task { await viewModel.setSimConnect(enabled: enabled, allowLAN: simConnect.lanEnabled, for: entry) }
                            }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .disabled(viewModel.isBusy)

                        if simConnect.localEnabled {
                            Toggle("Allow LAN Devices (0.0.0.0)", isOn: Binding(
                                get: { simConnect.lanEnabled },
                                set: { lan in
                                    Task { await viewModel.setSimConnect(enabled: true, allowLAN: lan, for: entry) }
                                }
                            ))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AthenaTheme.muted)
                            .help("Allow phone/tablet companion apps on your local network to connect to MSFS 2024 on port \(simConnect.port).")
                            .disabled(viewModel.isBusy)
                        }

                        Spacer()

                        if simConnect.exists {
                            Button {
                                Finder.reveal(path: simConnect.filePath)
                            } label: {
                                Label("Reveal SimConnect.xml", systemImage: "doc.text")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(AthenaTheme.canvas.opacity(0.55))
                )

                // 2. Collapsible VATSIM (vPilot) Subsection
                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            vatsimExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: vatsimExpanded ? "chevron.down" : "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(AthenaTheme.muted)
                                .frame(width: 10)
                            Label("VATSIM · vPilot (Built-in Audio for VATSIM)", systemImage: "headphones")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            if vp.isInstalled, let ver = vp.installedVersion {
                                Text("v\(ver)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(AthenaTheme.emerald)
                            } else {
                                Text("Not installed")
                                    .font(.caption)
                                    .foregroundStyle(AthenaTheme.muted)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if vatsimExpanded {
                        // One-button VATSIM Mode toggle (preserves independent SimConnect if already enabled)
                        let vatsimModeActive = viewModel.atcStatus.isVATSIMModeActive
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Label("VATSIM Mode", systemImage: vatsimModeActive ? "checkmark.shield.fill" : "shield")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(vatsimModeActive ? AthenaTheme.emerald : .white)
                                    Text(vatsimModeActive ? "Active" : "Off")
                                        .font(.caption2.monospaced().weight(.semibold))
                                        .foregroundStyle(vatsimModeActive ? AthenaTheme.emerald : AthenaTheme.muted)
                                }
                                Text("Turns off simulated air/parked traffic & ensures SimConnect TCP is on. Restoring keeps SimConnect ON if you enabled it independently.")
                                    .font(.caption2)
                                    .foregroundStyle(AthenaTheme.muted)
                            }
                            Spacer()
                            if vatsimModeActive {
                                Button {
                                    Task { await viewModel.setVATSIMMode(enabled: false, for: entry) }
                                } label: {
                                    Label("Restore Defaults", systemImage: "arrow.uturn.backward")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(viewModel.isBusy)
                            } else {
                                Button {
                                    Task { await viewModel.setVATSIMMode(enabled: true, for: entry) }
                                } label: {
                                    Label("Enable VATSIM Mode", systemImage: "airplane.departure")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(AthenaTheme.gold)
                                .foregroundStyle(.black)
                                .controlSize(.small)
                                .disabled(viewModel.isBusy)
                            }
                        }
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(vatsimModeActive ? AthenaTheme.emerald.opacity(0.10) : AthenaTheme.surfaceElevated.opacity(0.65))
                        )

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
                        }

                        Divider().overlay(AthenaTheme.border.opacity(0.6))

                        // Simulated Air Traffic toggle + In-Sim VATSIM Checklist
                        HStack(spacing: 12) {
                            Toggle("Simulated Air & Parked Traffic (UserCfg.opt)", isOn: Binding(
                                get: { userCfg.simulatedAirTrafficEnabled },
                                set: { enabled in
                                    Task { await viewModel.setSimulatedAirTraffic(enabled: enabled, for: entry) }
                                }
                            ))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                            .disabled(viewModel.isBusy || !userCfg.exists)
                            Spacer()
                            Text("Recommended: Off on VATSIM")
                                .font(.caption2)
                                .foregroundStyle(AthenaTheme.muted)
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
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(AthenaTheme.canvas.opacity(0.55))
                )

                // Room for future ATC networks (IVAO, etc.) + Attribution / Non-affiliation
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "globe")
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.muted)
                        Text("Additional ATC networks (IVAO Altitude) will appear here as collapsible sections.")
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.muted)
                    }
                    HStack(spacing: 4) {
                        Text("vPilot is created by Ross Carlson")
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.muted.opacity(0.85))
                        if let url = URL(string: "https://vpilot.rosscarlson.dev") {
                            Link("(vpilot.rosscarlson.dev)", destination: url)
                                .font(.caption2)
                        }
                        Text("· Athena Patch has no affiliation with vPilot or VATSIM.")
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.muted.opacity(0.85))
                    }
                }
            }
        }
        .athenaCard()
    }

    @ViewBuilder
    private func headerSummaryBadge(vp: VPilotState, simConnect: SimConnectState) -> some View {
        if vp.isRunning {
            Text("vPilot Running")
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(AthenaTheme.emerald)
        } else if vp.isInstalled {
            Text(viewModel.simConnectListening ? "vPilot Ready · SimConnect Live" : "vPilot Ready")
                .font(.caption.monospaced())
                .foregroundStyle(viewModel.simConnectListening ? AthenaTheme.emerald : AthenaTheme.muted)
        } else if simConnect.localEnabled {
            Text("SimConnect Ready")
                .font(.caption.monospaced())
                .foregroundStyle(AthenaTheme.muted)
        } else {
            Text("Optional")
                .font(.caption)
                .foregroundStyle(AthenaTheme.muted)
        }
    }

    @ViewBuilder
    private func simConnectStatusBadge(simConnect: SimConnectState) -> some View {
        if viewModel.simConnectListening {
            Label("Listening on :\(simConnect.port)", systemImage: "checkmark.circle.fill")
                .font(.caption2.monospaced().weight(.semibold))
                .foregroundStyle(AthenaTheme.emerald)
        } else if simConnect.localEnabled {
            Text("Configured · :\(simConnect.port)")
                .font(.caption2.monospaced())
                .foregroundStyle(AthenaTheme.gold)
        } else {
            Text("Disabled")
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)
        }
    }
}
