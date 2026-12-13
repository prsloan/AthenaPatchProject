// AthenaPatchClient -- Top daily-flight quick-launch bar and copyable SimBrief export path
// for MSFS 2024's internal EFB.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSFlightToolsBar: View {
    let entry: LibraryEntry
    let viewModel: MSFS2024DetailViewModel

    var body: some View {
        let simConnect = viewModel.simConnectState
        let batc = viewModel.beyondATCState
        let vp = viewModel.vPilotState
        let telemetry = viewModel.telemetryState
        let daemon = viewModel.telemetryDaemonStatus
        let externalATCActive = viewModel.atcStatus.isVATSIMModeActive

        VStack(alignment: .leading, spacing: 12) {
            // Header + live SimConnect pill
            HStack(spacing: 8) {
                Label("Flight Tools", systemImage: "airplane.departure")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text("Daily Launch · VFR & IFR")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AthenaTheme.muted)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(AthenaTheme.surfaceElevated))
                Spacer()
                simConnectBadge(simConnect: simConnect)
                Button {
                    viewModel.refreshATCStatus(for: entry)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Refresh SimConnect, ATC tools, and telemetry daemon status")
            }

            // Full-width External ATC Mode switch row (off = Default MSFS ATC & AI traffic)
            externalATCModeRow(active: externalATCActive)

            // Daily quick-launch companion tools row (3 spacious tiles)
            HStack(spacing: 10) {
                beyondATCTile(batc: batc)
                vPilotTile(vp: vp)
                telemetryTile(telemetry: telemetry, daemon: daemon)
            }

            // Copyable SimBrief macOS absolute export path for MSFS's internal EFB
            if let paths = viewModel.simBriefPaths {
                Divider().overlay(AthenaTheme.border.opacity(0.7))
                simBriefPathStrip(paths: paths)
            }
        }
        .athenaCard(elevated: true)
    }

    // MARK: - External ATC Mode Row

    private func externalATCModeRow(active: Bool) -> some View {
        let userCfgExists = viewModel.userCfgState.exists
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: active ? "checkmark.shield.fill" : "shield")
                        .font(.caption)
                        .foregroundStyle(active ? AthenaTheme.emerald : AthenaTheme.muted)
                    Text("External ATC Mode")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(active ? "Active" : "Default MSFS")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(active ? AthenaTheme.emerald : AthenaTheme.muted)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(active ? AthenaTheme.emerald.opacity(0.16) : AthenaTheme.surfaceElevated)
                        )
                }
                Text(
                    active
                        ? "MSFS built-in air & parked traffic are off and SimConnect TCP is enabled for BeyondATC / VATSIM. Turn off to fly with default MSFS traffic & ATC."
                        : (userCfgExists
                            ? "Flying with default MSFS traffic & ATC. Turn on for BeyondATC or VATSIM to disable built-in air/parked traffic and enable SimConnect TCP."
                            : "Flying with default MSFS traffic & ATC. Launch MSFS 2024 once to create UserCfg.opt before switching on External ATC Mode.")
                )
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("External ATC Mode", isOn: Binding(
                get: { active },
                set: { enabled in
                    Task { await viewModel.setVATSIMMode(enabled: enabled, for: entry) }
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(viewModel.isBusy || (!active && !userCfgExists))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(active ? AthenaTheme.emerald.opacity(0.12) : AthenaTheme.canvas.opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(active ? AthenaTheme.emerald.opacity(0.6) : AthenaTheme.border, lineWidth: 1)
        )
    }

    // MARK: - Quick-Launch Tiles

    private func beyondATCTile(batc: BeyondATCState) -> some View {
        FlightToolTile(
            title: "BeyondATC",
            subtitle: batc.isRunning ? "Running · Click to stop" : (batc.isInstalled ? "Ready · Click to launch" : "Not installed · Set up →"),
            icon: batc.isRunning ? "stop.circle.fill" : (batc.isInstalled ? "play.circle.fill" : "waveform"),
            iconColor: batc.isRunning ? AthenaTheme.emerald : (batc.isInstalled ? AthenaTheme.gold : AthenaTheme.muted),
            isHighlighted: batc.isRunning,
            isDisabled: viewModel.isBusy || (batc.isInstalled && !batc.runnerAvailable)
        ) {
            if !batc.isInstalled {
                viewModel.openAddOnSetup(.beyondATC, for: entry)
            } else if batc.isRunning {
                Task { await viewModel.stopBeyondATC(for: entry) }
            } else {
                Task { await viewModel.launchBeyondATC(for: entry) }
            }
        }
    }

    private func vPilotTile(vp: VPilotState) -> some View {
        FlightToolTile(
            title: "vPilot",
            subtitle: vp.isRunning ? "Running · Click to stop" : (vp.isInstalled ? "Ready · Click to launch" : "Not installed · Set up →"),
            icon: vp.isRunning ? "stop.circle.fill" : (vp.isInstalled ? "play.circle.fill" : "headphones"),
            iconColor: vp.isRunning ? AthenaTheme.emerald : (vp.isInstalled ? AthenaTheme.gold : AthenaTheme.muted),
            isHighlighted: vp.isRunning,
            isDisabled: viewModel.isBusy || (vp.isInstalled && !vp.runnerAvailable)
        ) {
            if !vp.isInstalled {
                viewModel.openAddOnSetup(.vatsim, for: entry)
            } else if vp.isRunning {
                Task { await viewModel.stopVPilot(for: entry) }
            } else {
                Task { await viewModel.launchVPilot(for: entry) }
            }
        }
    }

    private func telemetryTile(telemetry: TelemetryBridgeState, daemon: TelemetryBridgeAgentStatus) -> some View {
        let isDaemon = daemon.isEnabled
        let daemonPhase = viewModel.telemetryDaemonPhase
        // A daemon that is installed but has no process, or has nothing to send, is not "on".
        let isHighlighted = isDaemon
            ? (daemonPhase == .active || daemonPhase == .standby)
            : telemetry.isRunning
        return FlightToolTile(
            title: "Telemetry Bridge",
            subtitle: telemetrySubtitle(telemetry: telemetry, daemonPhase: daemonPhase),
            icon: isDaemon
                ? (isHighlighted ? "bolt.badge.automatic.fill" : "exclamationmark.triangle.fill")
                : (telemetry.isRunning ? "stop.circle.fill" : "location.north.line.fill"),
            iconColor: isHighlighted ? AthenaTheme.emerald : AthenaTheme.gold,
            isHighlighted: isHighlighted,
            isDisabled: viewModel.isBusy
        ) {
            if isDaemon {
                viewModel.openAddOnSetup(.telemetry, for: entry)
            } else if telemetry.isRunning {
                viewModel.stopTelemetryBridge()
            } else if telemetry.config.hasAnyOutputEnabled {
                viewModel.startTelemetryBridge(for: entry)
            } else {
                viewModel.openAddOnSetup(.telemetry, for: entry)
            }
        }
        .help(isDaemon
            ? (daemonPhase == .notRunning
                ? "Background daemon is installed but its process is not running, so nothing is being bridged. Click to check its log or re-enable it."
                : "Background daemon is installed and auto-activates when MSFS SimConnect goes live. Click to configure.")
            : "Start or stop the native Simlink + LAN EFB telemetry bridge (or enable the opt-in background daemon in Add-ons Setup).")
    }

    private func telemetrySubtitle(telemetry: TelemetryBridgeState, daemonPhase: TelemetryBridgeDaemonPhase) -> String {
        switch daemonPhase {
        case .active: return "Daemon Active"
        case .standby: return "Daemon Standby · Configure"
        case .noOutputs: return "Daemon Idle · No outputs on"
        case .notRunning: return "Daemon Not Running · Check"
        case .disabled: break
        }
        if telemetry.isRunning {
            return telemetry.simConnectConnected ? "Streaming · Click to stop" : "Waiting for Sim · Stop"
        }
        return "Off · Click to start"
    }

    // MARK: - SimBrief Export Path Strip

    private func simBriefPathStrip(paths: MSFSSimBriefPaths) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "lightbulb.fill")
                    .font(.caption)
                    .foregroundStyle(AthenaTheme.gold)
                Text("SimBrief Downloader → MSFS 2024 Internal EFB Folder")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                if !paths.exists {
                    Text("Launch MSFS once to create")
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)
                }
            }
            Text("Paste this macOS path into the native SimBrief Downloader app (MSFS 2024 format) so downloaded .pln flight plans appear directly in MSFS 2024's internal EFB.")
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)

            HStack(spacing: 8) {
                Text(paths.macOSPath)
                    .font(.caption.monospaced())
                    .foregroundStyle(.white)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(AthenaTheme.canvas)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(AthenaTheme.border.opacity(0.8), lineWidth: 1)
                    )

                Button {
                    viewModel.copyToClipboard(paths.macOSPath, label: "SimBrief MSFS 2024 Folder Path")
                } label: {
                    Label("Copy Path", systemImage: "doc.on.doc")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(AthenaTheme.gold)
                .foregroundStyle(.black)
                .controlSize(.small)

                Button {
                    viewModel.copyToClipboard(paths.windowsPath, label: "Wine C:\\ Path")
                } label: {
                    Text("C:\\ Path")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Copy the equivalent Windows path inside the Wine bottle (\(paths.windowsPath)).")

                if paths.exists {
                    Button {
                        Finder.reveal(path: paths.macOSPath)
                    } label: {
                        Image(systemName: "folder")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Reveal MSFS 2024 Roaming folder in Finder")
                }
            }
        }
    }

    // MARK: - SimConnect Live Badge

    @ViewBuilder
    private func simConnectBadge(simConnect: SimConnectState) -> some View {
        let port = String(simConnect.port)
        if viewModel.simConnectListening {
            Label("Sim Live :\(port)", systemImage: "dot.radiowaves.left.and.right")
                .font(.caption2.monospaced().weight(.semibold))
                .foregroundStyle(AthenaTheme.emerald)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(AthenaTheme.emerald.opacity(0.16)))
        } else if simConnect.localEnabled {
            Text("SimConnect Ready :\(port)")
                .font(.caption2.monospaced().weight(.semibold))
                .foregroundStyle(AthenaTheme.gold)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(AthenaTheme.gold.opacity(0.14)))
        } else {
            Text("SimConnect Off")
                .font(.caption2.monospaced())
                .foregroundStyle(AthenaTheme.muted)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(AthenaTheme.surfaceElevated))
        }
    }
}

/// Shared quick-launch tile chrome for companion tools in `MSFSFlightToolsBar`.
private struct FlightToolTile: View {
    let title: String
    let subtitle: String
    let icon: String
    let iconColor: Color
    let isHighlighted: Bool
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: icon)
                        .font(.caption)
                        .foregroundStyle(iconColor)
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer()
                }
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(isHighlighted ? AthenaTheme.emerald : AthenaTheme.muted)
                    .lineLimit(1)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHighlighted ? AthenaTheme.emerald.opacity(0.14) : AthenaTheme.canvas.opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isHighlighted ? AthenaTheme.emerald.opacity(0.65) : AthenaTheme.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }
}
