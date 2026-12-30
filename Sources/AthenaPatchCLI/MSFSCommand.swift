// AthenaPatchCLI -- `athena-patch msfs ...`: the Microsoft Flight Simulator 2024 helpers from the terminal.
// Every subcommand is one call into `MSFS2024Service`, the same calls the SwiftUI client makes.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import Foundation

private struct MSFSStatusPayload: Codable {
    let installed: Bool
    let flightMode: String
    let vatsimModeActive: Bool
    let simConnectLocalEnabled: Bool
    let simConnectLANEnabled: Bool
    let simConnectPort: UInt16
    let simConnectListening: Bool
    let simulatedAirTrafficEnabled: Bool?
    let graphicsPreset: String?
    let userCfgPath: String?
    let userCfgHasBackup: Bool
    let vPilotInstalled: Bool
    let vPilotVersion: String?
    let vPilotRunning: Bool
    let vPilotRunnerAvailable: Bool
    let fsltlInstalled: Bool
    let fsltlVersion: String?
    let beyondATCInstalled: Bool
    let beyondATCRunning: Bool
    let beyondATCToolbarInstalled: Bool
    let beyondATCToolbarVersion: String?
    let navigraphSimlinkInstalled: Bool
    let telemetrySimlinkEnabled: Bool
    let telemetryEFBUDPEnabled: Bool
    let telemetryGDL90Enabled: Bool
    let telemetryTargetHost: String
    let telemetryDaemonEnabled: Bool
    let telemetryDaemonRunning: Bool
}

enum MSFSCommand {
    static let usage = """
      \(AthenaIdentity.cliName) msfs status [--json]
      \(AthenaIdentity.cliName) msfs vatsim <on|off>
      \(AthenaIdentity.cliName) msfs simconnect <on|off> [--lan]
      \(AthenaIdentity.cliName) msfs traffic <on|off>
      \(AthenaIdentity.cliName) msfs preset <low|medium|high|restore>
      \(AthenaIdentity.cliName) msfs mode <clean|diagnostic>
      \(AthenaIdentity.cliName) msfs log [--json]
      \(AthenaIdentity.cliName) msfs fsltl <install [--force]|remove>
      \(AthenaIdentity.cliName) msfs beyondatc <install <installer.exe>|toolbar <path>|launch|stop>
      \(AthenaIdentity.cliName) msfs telemetry <run [--watch]|status|daemon <status|enable|disable>|config [--simlink on|off] [--efb on|off] [--gdl90 on|off] [--target <ipv4|broadcast>]>
      \(AthenaIdentity.cliName) msfs vpilot <install|launch|stop>
    """

    /// - Parameter args: Everything after `msfs`.
    static func run(args: [String], services: AthenaServices, wantsJSON: Bool) async throws {
        let positional = args.filter { !$0.hasPrefix("--") }
        guard let subcommand = positional.first else { failUsage() }
        let argument = positional.dropFirst().first

        guard let entry = try await services.engine.loadEntry(id: MSFS2024.gameId) else {
            fputs("error: no '\(MSFS2024.gameId)' manifest was found in \(services.locations.gamesDirectory.path)\n", stderr)
            exit(1)
        }
        let msfs = services.msfs2024

        switch subcommand {
        case "status":
            let status = msfs.atcStatus(for: entry)
            let mode = msfs.flightMode(for: entry)
            if wantsJSON {
                try printJSON(MSFSStatusPayload(
                    installed: entry.isOwnedAndInstalled,
                    flightMode: mode.rawValue,
                    vatsimModeActive: status.isVATSIMModeActive,
                    simConnectLocalEnabled: status.simConnect.localEnabled,
                    simConnectLANEnabled: status.simConnect.lanEnabled,
                    simConnectPort: status.simConnect.port,
                    simConnectListening: status.isSimConnectListening,
                    simulatedAirTrafficEnabled: status.userCfg.exists ? status.userCfg.simulatedAirTrafficEnabled : nil,
                    graphicsPreset: status.userCfg.currentPreset,
                    userCfgPath: status.userCfg.exists ? status.userCfg.filePath : nil,
                    userCfgHasBackup: status.userCfg.hasBackup,
                    vPilotInstalled: status.vPilot.isInstalled,
                    vPilotVersion: status.vPilot.installedVersion,
                    vPilotRunning: status.vPilot.isRunning,
                    vPilotRunnerAvailable: status.vPilot.runnerAvailable,
                    fsltlInstalled: status.fsltl.isInstalled,
                    fsltlVersion: status.fsltl.installedVersion,
                    beyondATCInstalled: status.beyondATC.isInstalled,
                    beyondATCRunning: status.beyondATC.isRunning,
                    beyondATCToolbarInstalled: status.beyondATC.hasToolbarInstalled,
                    beyondATCToolbarVersion: status.beyondATC.toolbarVersion,
                    navigraphSimlinkInstalled: status.telemetry.simlinkAppInstalled,
                    telemetrySimlinkEnabled: status.telemetry.config.simlinkEnabled,
                    telemetryEFBUDPEnabled: status.telemetry.config.efbUDPEnabled,
                    telemetryGDL90Enabled: status.telemetry.config.gdl90Enabled,
                    telemetryTargetHost: status.telemetry.config.targetHost,
                    telemetryDaemonEnabled: status.telemetryDaemon.isEnabled,
                    telemetryDaemonRunning: status.telemetryDaemon.isRunning
                ))
            } else {
                print("\(entry.manifest.title): \(entry.isOwnedAndInstalled ? "installed" : "not installed")")
                print("  Flight mode:        \(mode.rawValue)")
                print("  VATSIM Mode:        \(status.isVATSIMModeActive ? "active" : "off")")
                print("  SimConnect TCP:     \(describe(status.simConnect))\(status.isSimConnectListening ? " (listening)" : "")")
                print("  Simulated traffic:  \(status.userCfg.exists ? (status.userCfg.simulatedAirTrafficEnabled ? "on" : "off") : "unknown (no UserCfg.opt yet)")")
                print("  Graphics preset:    \(status.userCfg.currentPreset ?? "unknown")\(status.userCfg.hasBackup ? " (original backed up)" : "")")
                print("  FSLTL Base Models:  \(describe(status.fsltl))")
                print("  BeyondATC:          \(describe(status.beyondATC))")
                print("  Telemetry Bridge:   \(describe(status.telemetry))")
                print("  Telemetry Daemon:   \(describe(status.telemetryDaemon))")
                print("  vPilot:             \(describe(status.vPilot))")
            }

        case "vatsim":
            let enabled = parseSwitch(argument)
            let change = try msfs.setVATSIMMode(enabled: enabled, for: entry)
            if enabled {
                print("VATSIM Mode on: simulated traffic off, SimConnect TCP \(describe(change.simConnect)).")
                print("Set Character Volume to 0% once in the MSFS sound settings.")
            } else if change.changedSimConnect {
                print("VATSIM Mode off: simulated traffic restored and SimConnect.xml put back as it was.")
            } else {
                print("VATSIM Mode off: simulated traffic restored. SimConnect TCP left \(describe(change.simConnect)).")
            }

        case "simconnect":
            let enabled = parseSwitch(argument)
            let state = try msfs.setSimConnect(enabled: enabled, allowLAN: args.contains("--lan"), for: entry)
            print("SimConnect TCP \(describe(state)). Restart MSFS 2024 if it is running.")

        case "traffic":
            let enabled = parseSwitch(argument)
            try msfs.setSimulatedAirTraffic(enabled: enabled, for: entry)
            print("Simulated air and parked traffic \(enabled ? "on" : "off") in UserCfg.opt.")

        case "preset":
            if argument == "restore" {
                try msfs.restoreUserCfgBackup(for: entry)
                print("Restored the original UserCfg.opt.")
            } else if let argument, let preset = MSFSGraphicsPreset(rawValue: argument) {
                let state = try msfs.applyGraphicsPreset(preset, for: entry)
                print("Applied the \(preset.displayName) preset to \(state.filePath).")
                print("The original is kept at UserCfg.opt\(MSFSUserCfgManager.backupSuffix).")
            } else {
                failUsage()
            }

        case "mode":
            guard let argument, let mode = MSFSFlightMode(rawValue: argument) else { failUsage() }
            try msfs.setFlightMode(mode, for: entry)
            print("Flight mode set to \(mode.rawValue). It applies the next time MSFS 2024 starts.")
            AthenaPatchCLI.printWarning(services.hookManager.notProtonPluginWarning(for: entry.manifest))

        case "log":
            let url = msfs.wineLogURL(for: entry)
            guard let summary = msfs.analyzeWineLog(for: entry) else {
                fputs("No Wine log found yet at \(url.path)\n", stderr)
                exit(1)
            }
            if wantsJSON {
                try AthenaPatchCLI.printJSON(MSFSLogOutputPayload(
                    path: summary.sourcePath,
                    headline: summary.headline,
                    frameStatSamples: summary.frameStatSamples,
                    medianFps: summary.medianFps,
                    peakFps: summary.peakFps,
                    peakDeviceMemMB: summary.peakDeviceMemMB,
                    failedPipelineCount: summary.failedPipelineCount
                ))
            } else {
                print("# \(summary.sourcePath)")
                print(summary.headline)
                if let median = summary.medianFps {
                    print("  Median fps: \(String(format: "%.1f", median)) over \(summary.frameStatSamples) sample(s)")
                }
                if let peakMem = summary.peakDeviceMemMB {
                    print("  Peak device memory: \(String(format: "%.0f", peakMem)) MB")
                }
                print("  Failed pipelines: \(summary.failedPipelineCount)")
            }

        case "fsltl":
            switch argument {
            case "install":
                let result = try await msfs.installFSLTL(for: entry, force: args.contains("--force")) { step in
                    print("  \(step)")
                }
                switch result.outcome {
                case .alreadyUpToDate:
                    print("FSLTL Traffic Base Models \(result.releaseVersion) is already installed and is the latest release. Pass --force to download and reinstall it.")
                case .installed:
                    print("Installed FSLTL Traffic Base Models \(result.state.installedVersion ?? result.releaseVersion).")
                }
            case "remove":
                _ = try msfs.removeFSLTL(for: entry)
                print("Removed FSLTL Traffic Base Models from MSFS 2024 Community.")
            default:
                failUsage()
            }

        case "beyondatc":
            let extraPath = positional.dropFirst(2).first
            switch argument {
            case "install":
                guard let installerPath = extraPath else {
                    fputs("usage: \(AthenaIdentity.cliName) msfs beyondatc install </path/to/BeyondATCInstaller.exe>\n", stderr)
                    fputs("Download BeyondATCInstaller.exe from \(BeyondATC.downloadURL.absoluteString) first.\n", stderr)
                    exit(2)
                }
                let state = try await msfs.installBeyondATC(
                    fromInstallerURL: URL(fileURLWithPath: (installerPath as NSString).expandingTildeInPath),
                    for: entry
                ) { step in
                    print("  \(step)")
                }
                print("Installed BeyondATC into \(state.prefixPath).")
            case "toolbar":
                guard let toolbarPath = extraPath else {
                    fputs("usage: \(AthenaIdentity.cliName) msfs beyondatc toolbar </path/to/beyondatc-toolbar-or-zip>\n", stderr)
                    fputs("Download the BeyondATC Toolbar from \(BeyondATC.downloadURL.absoluteString) first.\n", stderr)
                    exit(2)
                }
                let state = try await msfs.installBeyondATCToolbar(
                    fromURL: URL(fileURLWithPath: (toolbarPath as NSString).expandingTildeInPath),
                    for: entry
                )
                print("Installed BeyondATC Toolbar \(state.toolbarVersion ?? "") into MSFS 2024 Community.")
            case "launch":
                try msfs.launchBeyondATC(for: entry)
                print("Started BeyondATC (-force-d3d11).")
            case "stop":
                await msfs.stopBeyondATC()
                print("Stopped BeyondATC.")
            default:
                failUsage()
            }

        case "telemetry":
            switch argument {
            case "status":
                let state = msfs.telemetryBridge.inspect()
                let daemon = msfs.telemetryDaemonStatus()
                if wantsJSON {
                    try printJSON(state.config)
                } else {
                    print("MSFS 2024 Telemetry & EFB Bridge:")
                    print("  Navigraph Simlink.app: \(state.simlinkAppInstalled ? "installed" : "not found in /Applications")")
                    print("  Simlink output:        \(state.config.simlinkEnabled ? "on (localhost:5917)" : "off")")
                    print("  EFB XGPS/XATT output:  \(state.config.efbUDPEnabled ? "on (UDP 49002)" : "off")")
                    print("  FAA GDL90 output:      \(state.config.gdl90Enabled ? "on (UDP 4000)" : "off")")
                    print("  UDP target:            \(state.config.targetHost.isEmpty ? "LAN broadcast" : state.config.targetHost)")
                    print("  Background daemon:     \(describe(daemon))")
                }

            case "daemon":
                let daemonAction = positional.dropFirst(2).first ?? "status"
                switch daemonAction {
                case "status":
                    let daemon = msfs.telemetryDaemonStatus()
                    if wantsJSON {
                        try printJSON(daemon)
                    } else {
                        print("MSFS 2024 Telemetry Bridge Daemon: \(describe(daemon))")
                        print("  Plist: \(daemon.plistPath)")
                        print("  Log:   \(daemon.logPath)")
                    }
                case "enable":
                    let res = try await msfs.enableTelemetryDaemon(for: entry)
                    print(res.message)
                    if !res.succeeded { exit(1) }
                case "disable":
                    let res = try await msfs.disableTelemetryDaemon()
                    print(res.message)
                    if !res.succeeded { exit(1) }
                default:
                    failUsage()
                }

            case "config":
                var cfg = msfs.telemetryBridgeConfig()
                var changed = false
                if let val = flagValue("--simlink", in: args) {
                    cfg.simlinkEnabled = parseSwitch(val)
                    changed = true
                }
                if let val = flagValue("--efb", in: args) {
                    cfg.efbUDPEnabled = parseSwitch(val)
                    changed = true
                }
                if let val = flagValue("--gdl90", in: args) {
                    cfg.gdl90Enabled = parseSwitch(val)
                    changed = true
                }
                if let val = flagValue("--target", in: args) {
                    cfg.targetHost = val.lowercased() == "broadcast" ? "" : val
                    changed = true
                }
                if !changed {
                    failUsage()
                }
                let saved = try msfs.saveTelemetryBridgeConfig(cfg)
                print("Saved telemetry bridge config: \(describe(TelemetryBridgeState(simlinkAppInstalled: NavigraphSimlinkClient.isSimlinkAppInstalled(), config: saved))).")

            case "run":
                let watchMode = args.contains("--watch")
                let cfg = msfs.telemetryBridgeConfig()
                let simPort = msfs.simConnectState(for: entry).port
                print("Starting MSFS 2024 Telemetry & EFB Bridge\(watchMode ? " [watch daemon mode]" : "") (SimConnect 127.0.0.1:\(simPort))...")
                print("  Outputs: \(describe(TelemetryBridgeState(simlinkAppInstalled: NavigraphSimlinkClient.isSimlinkAppInstalled(), config: cfg)))")
                if watchMode {
                    print("  Standby: waiting for MSFS 2024 SimConnect TCP on 127.0.0.1:\(simPort) before opening bridge sockets...")
                } else {
                    print("  Press Ctrl-C to stop.")
                }
                fflush(stdout)
                final class PrintTracker: @unchecked Sendable {
                    let lock = NSLock()
                    var simConnected = false
                    var simlinkConnected = false
                    var lastPrint = Date.distantPast
                }
                let tracker = PrintTracker()
                try await msfs.runTelemetryBridge(for: entry, waitForSimConnect: watchMode) { state in
                    tracker.lock.lock()
                    defer { tracker.lock.unlock() }
                    if state.simConnectConnected != tracker.simConnected {
                        tracker.simConnected = state.simConnectConnected
                        print(state.simConnectConnected
                            ? "  [SimConnect] Connected to \(state.simConnectAppName ?? "MSFS 2024")"
                            : "  [SimConnect] Waiting for MSFS 2024 on 127.0.0.1:\(simPort)...")
                        fflush(stdout)
                    }
                    if state.simlinkConnected != tracker.simlinkConnected {
                        tracker.simlinkConnected = state.simlinkConnected
                        print(state.simlinkConnected
                            ? "  [Simlink] Connected to native Navigraph Simlink (localhost:5917)"
                            : "  [Simlink] Disconnected (waiting for Navigraph Simlink.app)")
                        fflush(stdout)
                    }
                    let now = Date()
                    if let summary = state.lastTelemetrySummary, now.timeIntervalSince(tracker.lastPrint) >= 5.0 {
                        tracker.lastPrint = now
                        print("  [Live] \(summary) (simlink=\(state.simlinkPacketsSent), efb=\(state.efbPacketsSent))")
                        fflush(stdout)
                    }
                }

            default:
                failUsage()
            }

        case "vpilot":
            switch argument {
            case "install":
                let state = try await msfs.installVPilot(for: entry) { step in
                    print("  \(step)")
                }
                print("Installed vPilot \(state.installedVersion ?? "").")
            case "launch":
                try msfs.launchVPilot(for: entry)
                print("Started vPilot. Connect once you are loaded into an aircraft.")
            case "stop":
                await msfs.stopVPilot()
                print("Stopped vPilot.")
            default:
                failUsage()
            }

        default:
            failUsage()
        }
    }

    private static func parseSwitch(_ argument: String?) -> Bool {
        switch argument {
        case "on": return true
        case "off": return false
        default: failUsage()
        }
    }

    private static func failUsage() -> Never {
        fputs("usage:\n\(usage)\n", stderr)
        exit(2)
    }

    private static func describe(_ state: SimConnectState) -> String {
        guard state.localEnabled else { return "off" }
        return state.lanEnabled ? "on at 127.0.0.1 and LAN, port \(state.port)" : "on at 127.0.0.1:\(state.port)"
    }

    private static func describe(_ state: VPilotState) -> String {
        guard state.runnerAvailable else { return "unavailable (no Rosetta Wine runner found)" }
        guard state.isInstalled else { return "not installed" }
        return "\(state.installedVersion ?? "installed")\(state.isRunning ? ", running" : "")"
    }

    private static func describe(_ state: FSLTLBaseState) -> String {
        guard state.isInstalled else { return "not installed" }
        let ver = state.installedVersion.map { "v\($0)" } ?? "installed"
        return state.hasVMRRules ? "\(ver) (with vPilot .vmr rules)" : ver
    }

    private static func flagValue(_ flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private static func describe(_ state: TelemetryBridgeState) -> String {
        var outputs: [String] = []
        if state.config.simlinkEnabled {
            outputs.append(state.simlinkAppInstalled ? "Navigraph Simlink" : "Navigraph Simlink (app not installed)")
        }
        if state.config.efbUDPEnabled {
            outputs.append("XGPS/XATT :49002")
        }
        if state.config.gdl90Enabled {
            outputs.append("GDL90 :4000")
        }
        let target = state.config.targetHost.isEmpty ? "LAN broadcast" : state.config.targetHost
        if outputs.isEmpty { return "all outputs disabled" }
        return "\(outputs.joined(separator: ", ")) -> \(target)"
    }

    private static func describe(_ state: TelemetryBridgeAgentStatus) -> String {
        guard state.isEnabled else { return "disabled (opt-in)" }
        return state.isRunning ? "enabled, running (watching SimConnect)" : "enabled (launchd registered)"
    }

    private static func describe(_ state: BeyondATCState) -> String {
        guard state.runnerAvailable else { return "unavailable (no Rosetta Wine runner found)" }
        guard state.isInstalled else {
            return state.hasToolbarInstalled ? "not installed (toolbar \(state.toolbarVersion ?? "installed"))" : "not installed"
        }
        var parts = ["installed"]
        if state.isRunning { parts.append("running") }
        if state.hasToolbarInstalled {
            parts.append("toolbar \(state.toolbarVersion.map { "v\($0)" } ?? "ok")")
        }
        return parts.joined(separator: ", ")
    }

    private static func printJSON<T: Encodable>(_ value: T) throws {
        try AthenaPatchCLI.printJSON(value)
    }
}

private struct MSFSLogOutputPayload: Encodable {
    let path: String
    let headline: String
    let frameStatSamples: Int
    let medianFps: Double?
    let peakFps: Double?
    let peakDeviceMemMB: Double?
    let failedPipelineCount: Int
}
