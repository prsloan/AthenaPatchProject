// AthenaPatchClient -- Top daily-flight quick-launch bar and copyable SimBrief export path
// for MSFS 2024's internal EFB.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

struct MSFSFlightToolsBar: View {
    let entry: LibraryEntry
    let viewModel: MSFS2024DetailViewModel
    @Environment(\.copy) private var copy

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
                Label(copy(Copy.msfs2024.flightTools.title), systemImage: "airplane.departure")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(copy(Copy.msfs2024.flightTools.badge))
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
                .help(copy(Copy.msfs2024.flightTools.refreshHelp))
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
                    Text(copy(Copy.msfs2024.flightTools.externalATC.title))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(copy(active ? Copy.msfs2024.flightTools.externalATC.badgeActive : Copy.msfs2024.flightTools.externalATC.badgeDefault))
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
                        ? copy(Copy.msfs2024.flightTools.externalATC.descriptionActive)
                        : (userCfgExists
                            ? copy(Copy.msfs2024.flightTools.externalATC.descriptionDefault)
                            : copy(Copy.msfs2024.flightTools.externalATC.descriptionMissingUserCfg))
                )
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(copy(Copy.msfs2024.flightTools.externalATC.title), isOn: Binding(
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
            title: copy(Copy.msfs2024.product.beyondATC),
            subtitle: batc.isRunning
                ? copy(Copy.msfs2024.flightTools.tile.runningSubtitle)
                : (batc.isInstalled ? copy(Copy.msfs2024.flightTools.tile.readySubtitle) : copy(Copy.msfs2024.flightTools.tile.notInstalledSubtitle)),
            icon: batc.isRunning ? "stop.circle.fill" : (batc.isInstalled ? "play.circle.fill" : "waveform"),
            iconColor: batc.isRunning ? AthenaTheme.emerald : (batc.isInstalled ? AthenaTheme.gold : AthenaTheme.muted),
            isHighlighted: batc.isRunning,
            isDisabled: viewModel.isBusy || viewModel.isLaunchingBeyondATC || (batc.isInstalled && !batc.runnerAvailable)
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
            title: copy(Copy.msfs2024.product.vPilot),
            subtitle: vp.isRunning
                ? copy(Copy.msfs2024.flightTools.tile.runningSubtitle)
                : (vp.isInstalled ? copy(Copy.msfs2024.flightTools.tile.readySubtitle) : copy(Copy.msfs2024.flightTools.tile.notInstalledSubtitle)),
            icon: vp.isRunning ? "stop.circle.fill" : (vp.isInstalled ? "play.circle.fill" : "headphones"),
            iconColor: vp.isRunning ? AthenaTheme.emerald : (vp.isInstalled ? AthenaTheme.gold : AthenaTheme.muted),
            isHighlighted: vp.isRunning,
            isDisabled: viewModel.isBusy || viewModel.isLaunchingVPilot || (vp.isInstalled && !vp.runnerAvailable)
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
            title: copy(Copy.msfs2024.flightTools.tile.telemetry.title),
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
                ? copy(Copy.msfs2024.flightTools.tile.telemetry.helpDaemonNotRunning)
                : copy(Copy.msfs2024.flightTools.tile.telemetry.helpDaemon))
            : copy(Copy.msfs2024.flightTools.tile.telemetry.helpManual))
    }

    private func telemetrySubtitle(telemetry: TelemetryBridgeState, daemonPhase: TelemetryBridgeDaemonPhase) -> String {
        switch daemonPhase {
        case .active: return copy(Copy.msfs2024.flightTools.tile.telemetry.daemonActive)
        case .standby: return copy(Copy.msfs2024.flightTools.tile.telemetry.daemonStandby)
        case .noOutputs: return copy(Copy.msfs2024.flightTools.tile.telemetry.daemonNoOutputs)
        case .notRunning: return copy(Copy.msfs2024.flightTools.tile.telemetry.daemonNotRunning)
        case .disabled: break
        }
        if telemetry.isRunning {
            return telemetry.simConnectConnected
                ? copy(Copy.msfs2024.flightTools.tile.telemetry.streaming)
                : copy(Copy.msfs2024.flightTools.tile.telemetry.waitingForSim)
        }
        return copy(Copy.msfs2024.flightTools.tile.telemetry.off)
    }

    // MARK: - SimBrief Export Path Strip

    private func simBriefPathStrip(paths: MSFSSimBriefPaths) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "lightbulb.fill")
                    .font(.caption)
                    .foregroundStyle(AthenaTheme.gold)
                Text(copy(Copy.msfs2024.flightTools.simBrief.title))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                if !paths.exists {
                    Text(copy(Copy.msfs2024.flightTools.simBrief.launchOnceHint))
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)
                }
            }
            Text(copy(Copy.msfs2024.flightTools.simBrief.description))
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
                    viewModel.copyToClipboard(
                        paths.macOSPath,
                        label: copy(Copy.msfs2024.flightTools.simBrief.copyPathClipboardLabel)
                    )
                } label: {
                    Label(copy(Copy.msfs2024.flightTools.simBrief.copyPath), systemImage: "doc.on.doc")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(AthenaTheme.gold)
                .foregroundStyle(.black)
                .controlSize(.small)

                Button {
                    viewModel.copyToClipboard(
                        paths.windowsPath,
                        label: copy(Copy.msfs2024.flightTools.simBrief.copyWindowsPathClipboardLabel)
                    )
                } label: {
                    Text(copy(Copy.msfs2024.flightTools.simBrief.copyWindowsPath))
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(copy(Copy.msfs2024.flightTools.simBrief.copyWindowsPathHelp(windowsPath: paths.windowsPath)))

                if paths.exists {
                    Button {
                        Finder.reveal(path: paths.macOSPath)
                    } label: {
                        Image(systemName: "folder")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(copy(Copy.msfs2024.flightTools.simBrief.revealFolderHelp))
                }
            }
        }
    }

    // MARK: - SimConnect Live Badge

    @ViewBuilder
    private func simConnectBadge(simConnect: SimConnectState) -> some View {
        let port = String(simConnect.port)
        if viewModel.simConnectListening {
            Label(copy(Copy.msfs2024.flightTools.simConnect.live(port: port)), systemImage: "dot.radiowaves.left.and.right")
                .font(.caption2.monospaced().weight(.semibold))
                .foregroundStyle(AthenaTheme.emerald)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(AthenaTheme.emerald.opacity(0.16)))
        } else if simConnect.localEnabled {
            Text(copy(Copy.msfs2024.flightTools.simConnect.ready(port: port)))
                .font(.caption2.monospaced().weight(.semibold))
                .foregroundStyle(AthenaTheme.gold)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(AthenaTheme.gold.opacity(0.14)))
        } else {
            Text(copy(Copy.msfs2024.flightTools.simConnect.off))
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
