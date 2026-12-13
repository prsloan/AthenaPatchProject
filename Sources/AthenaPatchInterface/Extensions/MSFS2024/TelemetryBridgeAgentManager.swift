// AthenaPatchInterface -- Opt-in macOS launchd user agent running `athena-patch msfs telemetry run --watch`
// in the background. Stays dormant until MSFS SimConnect TCP goes live, then automatically bridges
// telemetry to Navigraph Simlink and LAN EFB apps with zero GUI required.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct TelemetryBridgeAgentStatus: Equatable, Sendable, Codable {
    public let isEnabled: Bool
    public let isRunning: Bool
    public let plistPath: String
    public let logPath: String

    public init(
        isEnabled: Bool = false,
        isRunning: Bool = false,
        plistPath: String = "",
        logPath: String = ""
    ) {
        self.isEnabled = isEnabled
        self.isRunning = isRunning
        self.plistPath = plistPath
        self.logPath = logPath
    }
}

/// What the background daemon is doing, as far as a frontend can tell from outside its process.
public enum TelemetryBridgeDaemonPhase: Equatable, Sendable {
    /// No LaunchAgent is installed.
    case disabled
    /// The LaunchAgent is installed but no daemon process exists, for example because the
    /// executable it points at has moved. Nothing is being bridged.
    case notRunning
    /// The daemon is waiting for MSFS to open SimConnect.
    case standby
    /// MSFS is live, but every output is switched off, so the daemon has nothing to send.
    case noOutputs
    /// MSFS is live and the daemon is bridging telemetry.
    case active

    public init(daemon: TelemetryBridgeAgentStatus, isSimConnectListening: Bool, hasAnyOutputEnabled: Bool) {
        if !daemon.isEnabled {
            self = .disabled
        } else if !daemon.isRunning {
            self = .notRunning
        } else if !isSimConnectListening {
            self = .standby
        } else {
            self = hasAnyOutputEnabled ? .active : .noOutputs
        }
    }
}

public struct TelemetryBridgeAgentManager: Sendable {
    public static let label = "com.prsloan.athena-patch.telemetry-bridge"
    public static let processMatchPattern = "msfs telemetry run --watch"

    private let home: URL
    private let agent: LaunchAgentController
    private let runningCheck: @Sendable () -> Bool

    public init(
        home: URL = AthenaIdentity.homeDirectory(),
        fs: FileSystemProtocol = LocalFileSystem(),
        runner: ProcessRunning = SystemProcessRunner(),
        userID: uid_t = getuid(),
        registersWithLaunchd: Bool? = nil,
        isDaemonRunning: @escaping @Sendable () -> Bool = { TelemetryBridgeAgentManager.isDaemonProcessRunning() }
    ) {
        self.home = home
        self.agent = LaunchAgentController(
            label: Self.label,
            home: home,
            fs: fs,
            runner: runner,
            userID: userID,
            // Under the `ATHENA_PATCH_HOME` scratch override the plist is still written, so the
            // UI and CLI behave the same, but the user's real launchd job is left alone.
            registersWithLaunchd: registersWithLaunchd ?? !LaunchAgentController.isScratchHome()
        )
        self.runningCheck = isDaemonRunning
    }

    public var launchAgentsDirectory: URL { agent.launchAgentsDirectory }

    public var plistURL: URL { agent.plistURL }

    public var outputLogURL: URL {
        AthenaIdentity.logsDirectory(home: home).appendingPathComponent("telemetry-bridge.out.log")
    }

    public var errorLogURL: URL {
        AthenaIdentity.logsDirectory(home: home).appendingPathComponent("telemetry-bridge.err.log")
    }

    /// Whether the LaunchAgent plist is installed. Cheaper than `status()`, which also runs `pgrep`.
    public var isEnabled: Bool { agent.isInstalled }

    public func status() -> TelemetryBridgeAgentStatus {
        let installed = agent.isInstalled
        return TelemetryBridgeAgentStatus(
            isEnabled: installed,
            isRunning: installed ? runningCheck() : false,
            plistPath: plistURL.path,
            logPath: outputLogURL.path
        )
    }

    /// Generates the macOS LaunchAgent property list dictionary for background SimConnect watching.
    public func buildPlistData(
        cliExecutablePath: String,
        repoRootPath: String? = nil
    ) throws -> Data {
        var env: [String: String] = [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
        ]
        if let repoRootPath, !repoRootPath.isEmpty {
            env["ATHENA_PATCH_ROOT"] = repoRootPath
        }
        let dict: [String: Any] = [
            "Label": Self.label,
            "ProgramArguments": [cliExecutablePath, "msfs", "telemetry", "run", "--watch"],
            "EnvironmentVariables": env,
            "RunAtLoad": true,
            "KeepAlive": true,
            "ThrottleInterval": 5,
            "ProcessType": "Background",
            "StandardOutPath": outputLogURL.path,
            "StandardErrorPath": errorLogURL.path,
        ]
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    /// Installs and loads the opt-in background Telemetry Bridge LaunchAgent.
    public func enable(
        cliExecutablePath: String,
        repoRootPath: String? = nil,
        loadWithLaunchctl: Bool = true
    ) async throws -> FixOperationResult {
        if LaunchAgentController.hasTranslocatedPath([cliExecutablePath, repoRootPath ?? ""]) {
            return FixOperationResult(
                succeeded: false,
                message: "The app is running from a temporary App Translocation path. Move Athena Patch Client to /Applications, reopen it, and enable the background Telemetry Bridge again."
            )
        }
        let plistData = try buildPlistData(
            cliExecutablePath: cliExecutablePath,
            repoRootPath: repoRootPath
        )
        return try await agent.install(
            plistData: plistData,
            loadWithLaunchctl: loadWithLaunchctl,
            successMessage: "Enabled background Telemetry Bridge daemon (activates automatically whenever MSFS SimConnect goes live)."
        )
    }

    /// Unloads and removes the background Telemetry Bridge LaunchAgent.
    public func disable(unloadWithLaunchctl: Bool = true) async throws -> FixOperationResult {
        try await agent.uninstall(
            unloadWithLaunchctl: unloadWithLaunchctl,
            successMessage: "Disabled and removed background Telemetry Bridge daemon."
        )
    }

    public static func isDaemonProcessRunning() -> Bool {
        SystemProcessRunner.isProcessRunning(matching: processMatchPattern)
    }
}
