// AthenaPatchClient -- Navigraph Simlink & LAN EFB Telemetry Bridge config, manual runner,
// and opt-in background launchd daemon toggle.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSTelemetryBridgeSection: View {
    let entry: LibraryEntry
    let viewModel: MSFS2024DetailViewModel
    @Binding var isExpanded: Bool
    @Environment(\.copy) private var copy

    @State private var telemetryTargetDraft: String = ""

    var body: some View {
        let telemetry = viewModel.telemetryState
        let daemon = viewModel.telemetryDaemonStatus
        let daemonPhase = viewModel.telemetryDaemonPhase
        let simConnect = viewModel.simConnectState

        MSFSCollapsibleAddOnSection(
            title: copy(Copy.msfs2024.telemetry.title),
            systemImage: "location.north.line.fill",
            isExpanded: $isExpanded
        ) {
            if daemon.isEnabled {
                Text(daemonBadge(daemonPhase))
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(
                        (daemonPhase == .active || daemonPhase == .standby) ? AthenaTheme.emerald : AthenaTheme.gold
                    )
            } else if telemetry.isRunning {
                Text(telemetry.simConnectConnected ? copy(Copy.msfs2024.telemetry.statusStreaming) : copy(Copy.msfs2024.telemetry.statusWaitingForSim))
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(telemetry.simConnectConnected ? AthenaTheme.emerald : AthenaTheme.gold)
            } else {
                Text(copy(Copy.common.status.stopped))
                    .font(.caption)
                    .foregroundStyle(AthenaTheme.muted)
            }
        } content: {
            Text(copy(Copy.msfs2024.telemetry.description))
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)

            // Opt-in Background Daemon (launchd) control box
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Image(systemName: "bolt.badge.automatic.fill")
                                .font(.caption)
                                .foregroundStyle(daemon.isEnabled ? AthenaTheme.emerald : AthenaTheme.gold)
                            Text(copy(Copy.msfs2024.telemetry.daemon.title))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                        }
                        Text(copy(Copy.msfs2024.telemetry.daemon.description))
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.muted)
                    }
                    Spacer()
                    Toggle(copy(Copy.msfs2024.telemetry.daemon.title), isOn: Binding(
                        get: { daemon.isEnabled },
                        set: { enabled in
                            Task { await viewModel.setTelemetryDaemon(enabled: enabled, for: entry) }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(viewModel.isBusy || entry.installation?.compatDataPrefix == nil)
                }

                if daemon.isEnabled {
                    HStack(spacing: 8) {
                        Image(systemName: daemon.isRunning ? "checkmark.circle.fill" : "clock.fill")
                            .font(.caption2)
                            .foregroundStyle(daemon.isRunning ? AthenaTheme.emerald : AthenaTheme.gold)
                        Text(daemonDetail(daemonPhase, port: simConnect.port))
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.muted)
                        Spacer()
                        if !daemon.logPath.isEmpty {
                            Button {
                                Finder.reveal(path: daemon.logPath)
                            } label: {
                                Label(copy(Copy.msfs2024.telemetry.daemon.logButton), systemImage: "doc.text")
                                    .font(.caption2)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }
            }
            .padding(9)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(daemon.isEnabled ? AthenaTheme.emerald.opacity(0.10) : AthenaTheme.surfaceElevated.opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(daemon.isEnabled ? AthenaTheme.emerald.opacity(0.45) : AthenaTheme.border.opacity(0.6), lineWidth: 1)
            )

            HStack(spacing: 10) {
                AthenaStatusPill(
                    title: copy(Copy.msfs2024.product.simConnect),
                    value: telemetry.simConnectConnected
                        ? (telemetry.simConnectAppName ?? copy(Copy.msfs2024.telemetry.pill.simConnectConnected))
                        : (viewModel.simConnectListening
                            ? copy(Copy.msfs2024.telemetry.pill.simConnectLive(port: String(simConnect.port)))
                            : (telemetry.isRunning
                                ? copy(Copy.msfs2024.telemetry.pill.simConnectWaiting)
                                : (simConnect.localEnabled
                                    ? copy(Copy.common.status.ready)
                                    : copy(Copy.common.status.off)))),
                    tint: (telemetry.simConnectConnected || viewModel.simConnectListening) ? AthenaTheme.emerald : (telemetry.isRunning ? AthenaTheme.gold : AthenaTheme.muted)
                )
                AthenaStatusPill(
                    title: copy(Copy.msfs2024.telemetry.pill.simlinkTitle),
                    value: !telemetry.config.simlinkEnabled
                        ? copy(Copy.common.status.off)
                        : (telemetry.simlinkConnected
                            ? copy(Copy.msfs2024.telemetry.pill.simConnectConnected)
                            : (telemetry.simlinkAppInstalled
                                ? (telemetry.isRunning
                                    ? copy(Copy.msfs2024.telemetry.pill.simlinkWaitingForApp)
                                    : copy(Copy.common.status.installed))
                                : copy(Copy.msfs2024.telemetry.pill.simlinkNotInstalled))),
                    tint: telemetry.simlinkConnected ? AthenaTheme.emerald : (telemetry.simlinkAppInstalled ? AthenaTheme.muted : AthenaTheme.gold)
                )
                AthenaStatusPill(
                    title: copy(Copy.msfs2024.telemetry.pill.efbTitle),
                    value: (telemetry.config.efbUDPEnabled || telemetry.config.gdl90Enabled)
                        ? (telemetry.isRunning && telemetry.efbPacketsSent > 0
                            ? copy(Copy.msfs2024.telemetry.pill.efbBroadcasting)
                            : (telemetry.config.targetHost.isEmpty
                                ? copy(Copy.msfs2024.telemetry.pill.efbLanBroadcast)
                                : telemetry.config.targetHost))
                        : copy(Copy.common.status.off),
                    tint: (telemetry.isRunning && telemetry.efbPacketsSent > 0) ? AthenaTheme.emerald : AthenaTheme.muted
                )
            }

            if let summary = telemetry.lastTelemetrySummary, telemetry.isRunning {
                HStack(spacing: 6) {
                    Image(systemName: "airplane.departure")
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.emerald)
                    Text(summary)
                        .font(.caption.monospaced())
                        .foregroundStyle(.white)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Toggle(copy(Copy.msfs2024.telemetry.toggle.simlink), isOn: Binding(
                    get: { telemetry.config.simlinkEnabled },
                    set: { enabled in viewModel.updateTelemetryConfig { $0.simlinkEnabled = enabled } }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.caption)
                .foregroundStyle(.white)

                Toggle(copy(Copy.msfs2024.telemetry.toggle.xgps), isOn: Binding(
                    get: { telemetry.config.efbUDPEnabled },
                    set: { enabled in viewModel.updateTelemetryConfig { $0.efbUDPEnabled = enabled } }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.caption)
                .foregroundStyle(.white)

                Toggle(copy(Copy.msfs2024.telemetry.toggle.gdl90), isOn: Binding(
                    get: { telemetry.config.gdl90Enabled },
                    set: { enabled in viewModel.updateTelemetryConfig { $0.gdl90Enabled = enabled } }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.caption)
                .foregroundStyle(.white)

                HStack(spacing: 8) {
                    Text(copy(Copy.msfs2024.telemetry.targetIP.label))
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)
                    TextField(copy(Copy.msfs2024.telemetry.targetIP.placeholder), text: $telemetryTargetDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                        .frame(maxWidth: 260)
                        .onSubmit {
                            let trimmed = telemetryTargetDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard trimmed != telemetry.config.targetHost else { return }
                            viewModel.updateTelemetryConfig { $0.targetHost = telemetryTargetDraft }
                        }
                        .onAppear {
                            telemetryTargetDraft = telemetry.config.targetHost
                        }
                        .onChange(of: telemetry.config.targetHost) { _, newValue in
                            if telemetryTargetDraft != newValue {
                                telemetryTargetDraft = newValue
                            }
                        }
                    Button(copy(Copy.msfs2024.telemetry.targetIP.apply)) {
                        viewModel.updateTelemetryConfig { $0.targetHost = telemetryTargetDraft }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(telemetryTargetDraft.trimmingCharacters(in: .whitespacesAndNewlines) == telemetry.config.targetHost)
                }
            }

            HStack(spacing: 10) {
                if daemon.isEnabled {
                    Label(copy(Copy.msfs2024.telemetry.daemon.managedByLabel), systemImage: "checkmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(AthenaTheme.emerald)
                } else if telemetry.isRunning {
                    Button {
                        viewModel.stopTelemetryBridge()
                    } label: {
                        Label(copy(Copy.msfs2024.telemetry.button.stop), systemImage: "stop.circle.fill")
                            .font(.callout.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                } else {
                    Button {
                        viewModel.startTelemetryBridge(for: entry)
                    } label: {
                        Label(copy(Copy.msfs2024.telemetry.button.start), systemImage: "play.circle.fill")
                            .font(.callout.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AthenaTheme.emerald)
                    .foregroundStyle(.black)
                    .disabled(!telemetry.config.hasAnyOutputEnabled || entry.installation?.compatDataPrefix == nil)
                }

                Spacer()

                if !telemetry.simlinkAppInstalled {
                    Link(destination: TelemetryBridgeManager.navigraphDownloadURL) {
                        Label(copy(Copy.msfs2024.telemetry.button.getSimlink), systemImage: "arrow.up.right.square")
                            .font(.caption)
                    }
                }
            }

            if let err = telemetry.lastError, telemetry.isRunning {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.gold)
            }
        }
    }

    private func daemonBadge(_ phase: TelemetryBridgeDaemonPhase) -> String {
        switch phase {
        case .active: return copy(Copy.msfs2024.telemetry.daemon.badgeActive)
        case .standby: return copy(Copy.msfs2024.telemetry.daemon.badgeStandby)
        case .noOutputs: return copy(Copy.msfs2024.telemetry.daemon.badgeIdle)
        case .notRunning, .disabled: return copy(Copy.msfs2024.telemetry.daemon.badgeNotRunning)
        }
    }

    private func daemonDetail(_ phase: TelemetryBridgeDaemonPhase, port: UInt16) -> String {
        switch phase {
        case .active:
            return copy(Copy.msfs2024.telemetry.daemon.detailActive)
        case .standby:
            return copy(Copy.msfs2024.telemetry.daemon.detailStandby(port: String(port)))
        case .noOutputs:
            return copy(Copy.msfs2024.telemetry.daemon.detailNoOutputs)
        case .notRunning, .disabled:
            return copy(Copy.msfs2024.telemetry.daemon.detailNotRunning)
        }
    }
}
