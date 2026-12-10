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
      \(AthenaIdentity.cliName) msfs vpilot <install|launch|stop>
    """

    /// - Parameter args: Everything after `msfs`.
    static func run(args: [String], services: AthenaServices, wantsJSON: Bool) async throws {
        let positional = args.filter { !$0.hasPrefix("--") }
        guard let subcommand = positional.first else { failUsage() }
        let argument = positional.dropFirst().first

        let library = try await services.engine.loadLibrary(includeUnowned: true)
        guard let entry = library.first(where: { $0.id == MSFS2024.gameId }) else {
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
                    vPilotRunnerAvailable: status.vPilot.runnerAvailable
                ))
            } else {
                print("\(entry.manifest.title): \(entry.isOwnedAndInstalled ? "installed" : "not installed")")
                print("  Flight mode:        \(mode.rawValue)")
                print("  VATSIM Mode:        \(status.isVATSIMModeActive ? "active" : "off")")
                print("  SimConnect TCP:     \(describe(status.simConnect))\(status.isSimConnectListening ? " (listening)" : "")")
                print("  Simulated traffic:  \(status.userCfg.exists ? (status.userCfg.simulatedAirTrafficEnabled ? "on" : "off") : "unknown (no UserCfg.opt yet)")")
                print("  Graphics preset:    \(status.userCfg.currentPreset ?? "unknown")\(status.userCfg.hasBackup ? " (original backed up)" : "")")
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
                try printJSON([
                    "path": summary.sourcePath,
                    "headline": summary.headline,
                    "medianFps": summary.medianFps.map { String($0) } ?? "",
                    "peakFps": summary.peakFps.map { String($0) } ?? "",
                    "peakDeviceMemMB": summary.peakDeviceMemMB.map { String($0) } ?? "",
                    "failedPipelineCount": String(summary.failedPipelineCount),
                ])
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

    private static func printJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let text = String(data: try encoder.encode(value), encoding: .utf8) {
            print(text)
        }
    }
}
