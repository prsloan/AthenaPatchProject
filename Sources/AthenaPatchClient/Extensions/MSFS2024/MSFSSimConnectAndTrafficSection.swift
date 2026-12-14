// AthenaPatchClient -- Shared SimConnect TCP & MSFS Built-In AI Traffic prerequisites subview.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSSimConnectAndTrafficSection: View {
    let entry: LibraryEntry
    let viewModel: MSFS2024DetailViewModel
    @Environment(\.copy) private var copy

    var body: some View {
        let simConnect = viewModel.simConnectState
        let userCfg = viewModel.userCfgState
        let port = String(simConnect.port)

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(copy(Copy.msfs2024.simConnect.title), systemImage: "cable.connector")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                simConnectStatusBadge(simConnect: simConnect)
                Button {
                    viewModel.refreshATCStatus(for: entry)
                } label: {
                    Label(copy(Copy.msfs2024.simConnect.refreshLabel), systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help(copy(Copy.msfs2024.simConnect.refreshHelp))
            }

            Text(copy(Copy.msfs2024.simConnect.description))
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)

            HStack(spacing: 16) {
                Toggle(copy(Copy.msfs2024.simConnect.toggleLocal(port: port)), isOn: Binding(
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
                    Toggle(copy(Copy.msfs2024.simConnect.toggleLAN), isOn: Binding(
                        get: { simConnect.lanEnabled },
                        set: { lan in
                            Task { await viewModel.setSimConnect(enabled: true, allowLAN: lan, for: entry) }
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AthenaTheme.muted)
                    .help(copy(Copy.msfs2024.simConnect.toggleLANHelp(port: port)))
                    .disabled(viewModel.isBusy)
                }

                Spacer()

                if simConnect.exists {
                    Button {
                        Finder.reveal(path: simConnect.filePath)
                    } label: {
                        Label(copy(Copy.msfs2024.simConnect.revealXML), systemImage: "doc.text")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            Divider().overlay(AthenaTheme.border.opacity(0.6))

            HStack(spacing: 12) {
                Toggle(copy(Copy.msfs2024.simConnect.toggleTraffic), isOn: Binding(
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
                Text(copy(Copy.msfs2024.simConnect.trafficHint))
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
            Label(copy(Copy.msfs2024.simConnect.statusListening(port: port)), systemImage: "checkmark.circle.fill")
                .font(.caption2.monospaced().weight(.semibold))
                .foregroundStyle(AthenaTheme.emerald)
        } else if simConnect.localEnabled {
            Text(copy(Copy.msfs2024.simConnect.statusConfigured(port: port)))
                .font(.caption2.monospaced())
                .foregroundStyle(AthenaTheme.gold)
        } else {
            Text(copy(Copy.msfs2024.simConnect.statusDisabled))
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)
        }
    }
}
