// AthenaPatchClient -- Navigraph Simlink & LAN EFB Telemetry Bridge config, manual runner,
// and opt-in background launchd daemon toggle.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSTelemetryBridgeSection: View {
    let entry: LibraryEntry
    let viewModel: MSFS2024DetailViewModel
    @Binding var isExpanded: Bool

    @State private var telemetryTargetDraft: String = ""

    var body: some View {
        let telemetry = viewModel.telemetryState
        let daemon = viewModel.telemetryDaemonStatus
        let daemonPhase = viewModel.telemetryDaemonPhase
        let simConnect = viewModel.simConnectState

        MSFSCollapsibleAddOnSection(
            title: "Navigraph Simlink & EFB Bridge (Moving Maps)",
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
                Text(telemetry.simConnectConnected ? "Streaming" : "Waiting for Sim")
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(telemetry.simConnectConnected ? AthenaTheme.emerald : AthenaTheme.gold)
            } else {
                Text("Stopped")
                    .font(.caption)
                    .foregroundStyle(AthenaTheme.muted)
            }
        } content: {
                Text("Native macOS SimConnect bridge (zero Wine) that feeds live MSFS 2024 ownship telemetry directly into the native Apple Silicon Navigraph Simlink app (for Navigraph Charts) and broadcasts XGPS/XATT & FAA GDL90 over LAN UDP for Garmin Pilot, ForeFlight, SkyDemon, and FltPlan Go.")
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
                                Text("Background Daemon (launchd · Opt-In)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                            }
                            Text("Runs headless in standby and activates automatically whenever MSFS 2024 SimConnect goes live — no need to open Athena Patch Client before flying.")
                                .font(.caption2)
                                .foregroundStyle(AthenaTheme.muted)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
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
                                    Label("Log", systemImage: "doc.text")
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
                        title: "SimConnect",
                        value: telemetry.simConnectConnected
                            ? (telemetry.simConnectAppName ?? "Connected")
                            : (viewModel.simConnectListening ? "Live :\(String(simConnect.port))" : (telemetry.isRunning ? "Waiting" : (simConnect.localEnabled ? "Ready" : "Off"))),
                        tint: (telemetry.simConnectConnected || viewModel.simConnectListening) ? AthenaTheme.emerald : (telemetry.isRunning ? AthenaTheme.gold : AthenaTheme.muted)
                    )
                    AthenaStatusPill(
                        title: "Navigraph Simlink",
                        value: !telemetry.config.simlinkEnabled
                            ? "Off"
                            : (telemetry.simlinkConnected
                                ? "Connected"
                                : (telemetry.simlinkAppInstalled ? (telemetry.isRunning ? "Waiting for App" : "Installed") : "App Not Installed")),
                        tint: telemetry.simlinkConnected ? AthenaTheme.emerald : (telemetry.simlinkAppInstalled ? AthenaTheme.muted : AthenaTheme.gold)
                    )
                    AthenaStatusPill(
                        title: "EFB UDP",
                        value: (telemetry.config.efbUDPEnabled || telemetry.config.gdl90Enabled)
                            ? (telemetry.isRunning && telemetry.efbPacketsSent > 0 ? "Broadcasting" : (telemetry.config.targetHost.isEmpty ? "LAN Broadcast" : telemetry.config.targetHost))
                            : "Off",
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
                    Toggle("Feed native macOS Navigraph Simlink (localhost:5917)", isOn: Binding(
                        get: { telemetry.config.simlinkEnabled },
                        set: { enabled in viewModel.updateTelemetryConfig { $0.simlinkEnabled = enabled } }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.caption)
                    .foregroundStyle(.white)

                    Toggle("Broadcast XGPS / XATT on UDP 49002 (Garmin Pilot, ForeFlight, SkyDemon)", isOn: Binding(
                        get: { telemetry.config.efbUDPEnabled },
                        set: { enabled in viewModel.updateTelemetryConfig { $0.efbUDPEnabled = enabled } }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.caption)
                    .foregroundStyle(.white)

                    Toggle("Broadcast FAA GDL90 on UDP 4000 (Garmin Pilot Connext / Stratux mode)", isOn: Binding(
                        get: { telemetry.config.gdl90Enabled },
                        set: { enabled in viewModel.updateTelemetryConfig { $0.gdl90Enabled = enabled } }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.caption)
                    .foregroundStyle(.white)

                    HStack(spacing: 8) {
                        Text("EFB Target IP (optional):")
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.muted)
                        TextField("Blank = LAN Broadcast (e.g. 192.168.1.42)", text: $telemetryTargetDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption.monospaced())
                            .frame(maxWidth: 260)
                            .onAppear {
                                telemetryTargetDraft = telemetry.config.targetHost
                            }
                            .onChange(of: telemetry.config.targetHost) { _, newValue in
                                if telemetryTargetDraft != newValue {
                                    telemetryTargetDraft = newValue
                                }
                            }
                        Button("Apply") {
                            viewModel.updateTelemetryConfig { $0.targetHost = telemetryTargetDraft }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(telemetryTargetDraft.trimmingCharacters(in: .whitespacesAndNewlines) == telemetry.config.targetHost)
                    }
                }

                HStack(spacing: 10) {
                    if daemon.isEnabled {
                        Label("Managed automatically by Background Daemon", systemImage: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(AthenaTheme.emerald)
                    } else if telemetry.isRunning {
                        Button {
                            viewModel.stopTelemetryBridge()
                        } label: {
                            Label("Stop Telemetry Bridge", systemImage: "stop.circle.fill")
                                .font(.callout.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                    } else {
                        Button {
                            viewModel.startTelemetryBridge(for: entry)
                        } label: {
                            Label("Start In-App Telemetry Bridge", systemImage: "play.circle.fill")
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
                            Label("Get Mac Simlink", systemImage: "arrow.up.right.square")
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
        case .active: return "Daemon Active"
        case .standby: return "Daemon Standby"
        case .noOutputs: return "Daemon Idle"
        case .notRunning, .disabled: return "Daemon Not Running"
        }
    }

    private func daemonDetail(_ phase: TelemetryBridgeDaemonPhase, port: UInt16) -> String {
        switch phase {
        case .active:
            return "Daemon running — SimConnect live, telemetry bridging automatically."
        case .standby:
            return "Daemon running in standby — waiting for MSFS 2024 SimConnect on :\(String(port))."
        case .noOutputs:
            return "Daemon running and SimConnect is live, but every output below is off, so nothing is being sent."
        case .notRunning, .disabled:
            return "LaunchAgent is registered but the daemon process is not running, so nothing is being bridged. Check the log, or switch the daemon off and on again."
        }
    }
}
