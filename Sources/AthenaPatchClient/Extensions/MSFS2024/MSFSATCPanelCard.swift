// AthenaPatchClient -- Collapsible MSFS 2024 Supported Add-ons panel:
// Shared SimConnect TCP + Built-in AI Traffic prerequisites, FSLTL Traffic Base Models,
// BeyondATC (offline AI ATC & traffic), and VATSIM / vPilot (with Audio for VATSIM).
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AthenaPatchInterface
import SwiftUI
import UniformTypeIdentifiers

struct MSFSATCPanelCard: View {
    let entry: LibraryEntry
    let viewModel: MSFS2024DetailViewModel
    @State private var isExpanded: Bool = false
    @State private var fsltlExpanded: Bool = true
    @State private var beyondATCExpanded: Bool = true
    @State private var telemetryExpanded: Bool = true
    @State private var vatsimExpanded: Bool = false
    @State private var confirmFSLTLInstall: Bool = false
    @State private var confirmFSLTLRemove: Bool = false
    @State private var telemetryTargetDraft: String = ""

    var body: some View {
        let simConnect = viewModel.simConnectState
        let fsltl = viewModel.fsltlState
        let batc = viewModel.beyondATCState
        let telemetry = viewModel.telemetryState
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
                    Label("Supported Add-ons", systemImage: "puzzlepiece.extension")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("SimConnect · FSLTL · BeyondATC · Navigraph/EFB · VATSIM")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AthenaTheme.gold)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(AthenaTheme.gold.opacity(0.16)))
                    Spacer()
                    headerSummaryBadge(fsltl: fsltl, batc: batc, telemetry: telemetry, vp: vp, simConnect: simConnect)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider().overlay(AthenaTheme.border)

                // 1. Shared Prerequisites: SimConnect TCP Bridge + MSFS Built-In AI Traffic
                sharedPrerequisitesSection(simConnect: simConnect, userCfg: userCfg)

                // 2. Traffic & Liveries: FSLTL Traffic Base Models (native macOS installer)
                fsltlSection(fsltl: fsltl)

                // 3. ATC Companion: BeyondATC (Offline AI ATC & Traffic)
                beyondATCSection(batc: batc, fsltl: fsltl)

                // 4. Moving Map & EFB Bridge: Native Navigraph Simlink + Garmin Pilot / ForeFlight UDP
                telemetryBridgeSection(telemetry: telemetry, simConnect: simConnect)

                // 5. ATC Companion: VATSIM / vPilot (Online ATC + Audio for VATSIM)
                vatsimSection(vp: vp)

                // Footer: Extensibility note + Attribution / Non-affiliation
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "globe")
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.muted)
                        Text("Additional ATC companions and networks plug into this same SimConnect & Community layout.")
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.muted)
                    }
                    HStack(spacing: 4) {
                        Text("Third-party add-ons are downloaded directly from their official publishers:")
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.muted.opacity(0.85))
                        Link("FSLTL", destination: FSLTLBaseModels.websiteURL).font(.caption2)
                        Text("·").font(.caption2).foregroundStyle(AthenaTheme.muted.opacity(0.85))
                        Link("BeyondATC", destination: BeyondATC.websiteURL).font(.caption2)
                        Text("·").font(.caption2).foregroundStyle(AthenaTheme.muted.opacity(0.85))
                        Link("Navigraph", destination: TelemetryBridgeManager.navigraphDownloadURL).font(.caption2)
                        Text("·").font(.caption2).foregroundStyle(AthenaTheme.muted.opacity(0.85))
                        if let vpilotURL = URL(string: "https://vpilot.rosscarlson.dev") {
                            Link("vPilot", destination: vpilotURL).font(.caption2)
                        }
                        Text("· Athena Patch has no affiliation with any of them.")
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.muted.opacity(0.85))
                    }
                }
            }
        }
        .athenaCard()
    }

    // MARK: - Section 1: Shared Prerequisites

    @ViewBuilder
    private func sharedPrerequisitesSection(simConnect: SimConnectState, userCfg: MSFSUserCfgState) -> some View {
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
                .help("Refresh SimConnect, FSLTL, BeyondATC, and vPilot status")
            }

            Text("SimConnect TCP connects companion apps (BeyondATC, vPilot, trackers) to MSFS 2024; disabling built-in AI traffic avoids duplicate planes when an ATC add-on injects traffic.")
                .font(.caption2)
                .foregroundStyle(AthenaTheme.muted)

            HStack(spacing: 16) {
                Toggle("SimConnect TCP (127.0.0.1:\(simConnect.port))", isOn: Binding(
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
                Text("Recommended: Off for BeyondATC / VATSIM")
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

    // MARK: - Section 2: FSLTL Traffic Base Models

    @ViewBuilder
    private func fsltlSection(fsltl: FSLTLBaseState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    fsltlExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: fsltlExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AthenaTheme.muted)
                        .frame(width: 10)
                    Label("FSLTL Traffic Base Models (Shared AI Liveries)", systemImage: "airplane")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    if fsltl.isInstalled {
                        Text(fsltl.installedVersion.map { "v\($0)" } ?? "Installed")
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

            if fsltlExpanded {
                Text("Free airline aircraft & livery pack installed natively from official FSLTL GitHub Releases into MSFS 2024 Community (no FlyByWire Electron app needed). Powers BeyondATC traffic injection and vPilot VATSIM model matching.")
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)

                HStack(spacing: 10) {
                    AthenaStatusPill(
                        title: "Package",
                        value: fsltl.isInstalled ? (fsltl.installedVersion.map { "v\($0)" } ?? "Installed") : "Not Installed",
                        tint: fsltl.isInstalled ? AthenaTheme.emerald : AthenaTheme.muted
                    )
                    AthenaStatusPill(
                        title: "vPilot Rules",
                        value: fsltl.hasVMRRules ? ".vmr Included" : "Included on Install",
                        tint: fsltl.hasVMRRules ? AthenaTheme.emerald : AthenaTheme.muted
                    )
                    AthenaStatusPill(
                        title: "Size",
                        value: "~9.7 GB DL · ~56 GB",
                        tint: AthenaTheme.muted
                    )
                }

                if viewModel.isInstallingFSLTL {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(viewModel.fsltlProgress ?? "")
                            .font(.caption)
                            .foregroundStyle(AthenaTheme.gold)
                        Spacer()
                        Button("Cancel") {
                            viewModel.cancelFSLTLInstall()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Stops the download. Anything already installed is left as it is.")
                    }
                }

                HStack(spacing: 10) {
                    if !fsltl.isInstalled {
                        Button {
                            confirmFSLTLInstall = true
                        } label: {
                            Label("Install FSLTL Base Models", systemImage: "arrow.down.circle.fill")
                                .font(.callout.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AthenaTheme.gold)
                        .foregroundStyle(.black)
                        .disabled(viewModel.isBusy || viewModel.isInstallingFSLTL || entry.installation?.compatDataPrefix == nil)
                        .alert("Install FSLTL Traffic Base Models?", isPresented: $confirmFSLTLInstall) {
                            Button("Download & Install") {
                                viewModel.installFSLTL(for: entry)
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("This downloads ~9.7 GB from official FSLTL GitHub Releases and unpacks to ~56 GB in MSFS 2024's Community folder (about 66 GB of temporary free space is needed during installation). Verified parts are cached if your connection drops so retrying resumes where it left off.")
                        }
                    } else {
                        Button {
                            viewModel.installFSLTL(for: entry)
                        } label: {
                            Label("Check for Update", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .disabled(viewModel.isBusy || viewModel.isInstallingFSLTL)
                        .help("Downloads the latest release only if it is newer than the installed one. To repair an install, remove it and install again.")

                        Button {
                            Finder.reveal(path: fsltl.packageDirectoryPath)
                        } label: {
                            Label("Open Folder", systemImage: "folder")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            confirmFSLTLRemove = true
                        } label: {
                            Label("Remove", systemImage: "trash")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .disabled(viewModel.isBusy || viewModel.isInstallingFSLTL)
                        .alert("Remove FSLTL Traffic Base Models?", isPresented: $confirmFSLTLRemove) {
                            Button("Remove", role: .destructive) {
                                Task { await viewModel.removeFSLTL(for: entry) }
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("This permanently deletes the ~56 GB fsltl-traffic-base folder from MSFS 2024's Community directory. You can reinstall it later from GitHub Releases.")
                        }
                    }

                    Spacer()

                    Link(destination: FSLTLBaseModels.releasesPageURL) {
                        Label("FSLTL Releases", systemImage: "arrow.up.right.square")
                            .font(.caption)
                    }
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AthenaTheme.canvas.opacity(0.55))
        )
    }

    // MARK: - Section 3: BeyondATC

    @ViewBuilder
    private func beyondATCSection(batc: BeyondATCState, fsltl: FSLTLBaseState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    beyondATCExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: beyondATCExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AthenaTheme.muted)
                        .frame(width: 10)
                    Label("BeyondATC (Offline AI ATC & Traffic)", systemImage: "waveform")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    if batc.isRunning {
                        Text("Running")
                            .font(.caption.monospaced().weight(.semibold))
                            .foregroundStyle(AthenaTheme.emerald)
                    } else if batc.isInstalled {
                        Text(batc.hasToolbarInstalled ? "Installed · Toolbar OK" : "Installed")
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

            if beyondATCExpanded {
                Text("Runs BeyondATC in an isolated Rosetta 2 Wine prefix wired to MSFS 2024 via SimConnect TCP and the in-sim WebSocket toolbar (ws://127.0.0.1:41716). Download your licensed installer and optional toolbar from beyondatc.net, then select them below.")
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)

                HStack(spacing: 10) {
                    AthenaStatusPill(
                        title: "App",
                        value: batc.isInstalled ? "Installed" : "Not Installed",
                        tint: batc.isInstalled ? AthenaTheme.emerald : AthenaTheme.muted
                    )
                    AthenaStatusPill(
                        title: "In-Sim Toolbar",
                        value: batc.hasToolbarInstalled ? (batc.toolbarVersion.map { "v\($0)" } ?? "Installed") : "Optional",
                        tint: batc.hasToolbarInstalled ? AthenaTheme.emerald : AthenaTheme.muted
                    )
                    AthenaStatusPill(
                        title: "SimConnect",
                        value: batc.hasSimConnectCfg ? "Wired" : "Auto-wired",
                        tint: batc.hasSimConnectCfg ? AthenaTheme.emerald : AthenaTheme.muted
                    )
                    AthenaStatusPill(
                        title: "Status",
                        value: batc.isRunning ? "Running" : "Stopped",
                        tint: batc.isRunning ? AthenaTheme.emerald : AthenaTheme.muted
                    )
                }

                if !batc.runnerAvailable {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(AthenaTheme.amber)
                        Text("CrossOver Rosetta runner not found under NotProton yet. Launch MSFS 2024 once via Steam first.")
                            .font(.caption)
                            .foregroundStyle(AthenaTheme.amber)
                    }
                } else if !fsltl.isInstalled {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(AthenaTheme.gold)
                        Text("Tip: Install FSLTL Traffic Base Models above so BeyondATC can inject real airline liveries.")
                            .font(.caption2)
                            .foregroundStyle(AthenaTheme.muted)
                    }
                }

                if let progress = viewModel.beyondATCProgress {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(progress)
                            .font(.caption)
                            .foregroundStyle(AthenaTheme.gold)
                    }
                }

                HStack(spacing: 10) {
                    if !batc.isInstalled {
                        Button {
                            if let url = Self.pickBeyondATCInstaller() {
                                Task { await viewModel.installBeyondATC(fromInstallerURL: url, for: entry) }
                            }
                        } label: {
                            Label("Install from Installer…", systemImage: "doc.badge.plus")
                                .font(.callout.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AthenaTheme.gold)
                        .foregroundStyle(.black)
                        .disabled(viewModel.isBusy || !batc.runnerAvailable)
                    } else {
                        Button {
                            Task { await viewModel.launchBeyondATC(for: entry) }
                        } label: {
                            Label("Launch BeyondATC", systemImage: "play.fill")
                                .font(.callout.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AthenaTheme.gold)
                        .foregroundStyle(.black)
                        .disabled(viewModel.isBusy || batc.isRunning || !batc.runnerAvailable)

                        if batc.isRunning {
                            Button {
                                Task { await viewModel.stopBeyondATC(for: entry) }
                            } label: {
                                Label("Stop", systemImage: "stop.fill")
                                    .font(.callout.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .tint(.red)
                            .disabled(viewModel.isBusy)
                        }

                        Button {
                            if let url = Self.pickBeyondATCInstaller() {
                                Task { await viewModel.installBeyondATC(fromInstallerURL: url, for: entry) }
                            }
                        } label: {
                            Label("Update…", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .disabled(viewModel.isBusy || batc.isRunning || !batc.runnerAvailable)
                        .help("Select a newer BeyondATCInstaller.exe to update in place while keeping your login and settings.")

                        Button {
                            Finder.reveal(path: batc.installDirectoryPath)
                        } label: {
                            Label("Open Folder", systemImage: "folder")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                    }

                    Button {
                        if let url = Self.pickBeyondATCToolbar() {
                            Task { await viewModel.installBeyondATCToolbar(fromURL: url, for: entry) }
                        }
                    } label: {
                        Label(batc.hasToolbarInstalled ? "Update Toolbar…" : "Install Toolbar…", systemImage: "menubar.rectangle")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.isBusy || entry.installation?.compatDataPrefix == nil)
                    .help("Select the downloaded beyondatc-toolbar folder or .zip archive to install into MSFS 2024 Community.")

                    Spacer()

                    Link(destination: BeyondATC.downloadURL) {
                        Label("Get BeyondATC", systemImage: "arrow.up.right.square")
                            .font(.caption)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("In-Sim BeyondATC Checklist")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AthenaTheme.gold)
                    Text("• SimBrief Account → create a free SimBrief account (no subscription required) and link your Pilot ID in BeyondATC to load flight plans.")
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)
                    Text("• Sound Settings → set Character Volume to 0% (silences MSFS's built-in ATC voices; stored in MSFS's cloud profile).")
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)
                    Text("• Assistance / Online Settings → turn off AI Radio Communications (ATC), Live Traffic, and Multiplayer so BeyondATC controls traffic cleanly.")
                        .font(.caption2)
                        .foregroundStyle(AthenaTheme.muted)
                    Text("• Bind Push-to-Talk in BeyondATC to a joystick/yoke/controller button (or use the in-sim toolbar for click-to-respond) so it works while MSFS 2024 has focus.")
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
    }

    // MARK: - Section 4: Navigraph Simlink & EFB Telemetry Bridge

    @ViewBuilder
    private func telemetryBridgeSection(telemetry: TelemetryBridgeState, simConnect: SimConnectState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    telemetryExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: telemetryExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AthenaTheme.muted)
                        .frame(width: 10)
                    Label("Navigraph Simlink & EFB Bridge (Moving Maps)", systemImage: "location.north.line.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    if telemetry.isRunning {
                        Text(telemetry.simConnectConnected ? "Streaming" : "Waiting for Sim")
                            .font(.caption.monospaced().weight(.semibold))
                            .foregroundStyle(telemetry.simConnectConnected ? AthenaTheme.emerald : AthenaTheme.gold)
                    } else {
                        Text("Stopped")
                            .font(.caption)
                            .foregroundStyle(AthenaTheme.muted)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if telemetryExpanded {
                Text("Native macOS SimConnect bridge (zero Wine) that feeds live MSFS 2024 ownship telemetry directly into the native Apple Silicon Navigraph Simlink app (for Navigraph Charts) and broadcasts XGPS/XATT & FAA GDL90 over LAN UDP for Garmin Pilot, ForeFlight, SkyDemon, and FltPlan Go.")
                    .font(.caption2)
                    .foregroundStyle(AthenaTheme.muted)

                HStack(spacing: 10) {
                    AthenaStatusPill(
                        title: "SimConnect",
                        value: telemetry.simConnectConnected
                            ? (telemetry.simConnectAppName ?? "Connected")
                            : (telemetry.isRunning ? "Waiting" : (simConnect.localEnabled ? "Ready" : "Off")),
                        tint: telemetry.simConnectConnected ? AthenaTheme.emerald : (telemetry.isRunning ? AthenaTheme.gold : AthenaTheme.muted)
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
                    if telemetry.isRunning {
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
                            Label("Start Telemetry Bridge", systemImage: "play.circle.fill")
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
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AthenaTheme.canvas.opacity(0.55))
        )
    }

    // MARK: - Section 5: VATSIM (vPilot)

    @ViewBuilder
    private func vatsimSection(vp: VPilotState) -> some View {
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
    }

    // MARK: - Badges & Pickers

    @ViewBuilder
    private func headerSummaryBadge(
        fsltl: FSLTLBaseState,
        batc: BeyondATCState,
        telemetry: TelemetryBridgeState,
        vp: VPilotState,
        simConnect: SimConnectState
    ) -> some View {
        let running = [
            batc.isRunning ? "BeyondATC" : nil,
            telemetry.isRunning ? "Telemetry" : nil,
            vp.isRunning ? "vPilot" : nil,
        ].compactMap { $0 }
        let installedCount = [fsltl.isInstalled, batc.isInstalled, vp.isInstalled].filter { $0 }.count

        if !running.isEmpty {
            Text("\(running.joined(separator: " + ")) Running")
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(AthenaTheme.emerald)
        } else if installedCount > 0 {
            let suffix = viewModel.simConnectListening ? " · SimConnect Live" : ""
            Text("\(installedCount) Installed\(suffix)")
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

    @MainActor
    private static func pickBeyondATCInstaller() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Select BeyondATCInstaller.exe"
        panel.message = "Choose the BeyondATCInstaller.exe file downloaded from beyondatc.net."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let exeType = UTType(filenameExtension: "exe") {
            panel.allowedContentTypes = [exeType]
        }
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        return panel.runModal() == .OK ? panel.url : nil
    }

    @MainActor
    private static func pickBeyondATCToolbar() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Select BeyondATC Toolbar"
        panel.message = "Choose the downloaded beyondatc-toolbar folder or its .zip archive."
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip, .folder]
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        return panel.runModal() == .OK ? panel.url : nil
    }
}
