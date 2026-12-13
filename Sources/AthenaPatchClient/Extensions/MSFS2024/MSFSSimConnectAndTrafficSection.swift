// AthenaPatchClient -- Shared SimConnect TCP & MSFS Built-In AI Traffic prerequisites subview.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSSimConnectAndTrafficSection: View {
    let entry: LibraryEntry
    let viewModel: MSFS2024DetailViewModel

    var body: some View {
        let simConnect = viewModel.simConnectState
        let userCfg = viewModel.userCfgState

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Shared Add-on Prerequisites", systemImage: "cable.connector")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                simConnectStatusBadge(simConnect: simConnect)
                Button {
                    viewModel.refreshATCStatus(for: entry)
                } label: {
                    Label("Refresh add-on status", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Refresh SimConnect, FSLTL, BeyondATC, Telemetry, and vPilot status")
            }

            Text("SimConnect TCP connects companion apps (BeyondATC, vPilot, trackers) to MSFS 2024; disabling built-in AI traffic avoids duplicate planes when an ATC add-on injects traffic.")
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)

            HStack(spacing: 16) {
                Toggle("SimConnect TCP (127.0.0.1:\(String(simConnect.port)))", isOn: Binding(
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
                    Toggle("Allow LAN (0.0.0.0)", isOn: Binding(
                        get: { simConnect.lanEnabled },
                        set: { lan in
                            Task { await viewModel.setSimConnect(enabled: true, allowLAN: lan, for: entry) }
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AthenaTheme.muted)
                    .help("Allow phone/tablet companion apps on your local network to connect to MSFS 2024 on port \(String(simConnect.port)).")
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

            Divider().overlay(AthenaTheme.border.opacity(0.6))

            HStack(spacing: 12) {
                Toggle("MSFS Built-In Air & Parked Traffic (UserCfg.opt)", isOn: Binding(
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
                Text("Managed automatically by External ATC Mode above")
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AthenaTheme.canvas.opacity(0.55))
        )
    }

    @ViewBuilder
    private func simConnectStatusBadge(simConnect: SimConnectState) -> some View {
        let port = String(simConnect.port)
        if viewModel.simConnectListening {
            Label("Listening on :\(port)", systemImage: "checkmark.circle.fill")
                .font(.caption2.monospaced().weight(.semibold))
                .foregroundStyle(AthenaTheme.emerald)
        } else if simConnect.localEnabled {
            Text("Configured · :\(port)")
                .font(.caption2.monospaced())
                .foregroundStyle(AthenaTheme.gold)
        } else {
            Text("Disabled")
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)
        }
    }
}
