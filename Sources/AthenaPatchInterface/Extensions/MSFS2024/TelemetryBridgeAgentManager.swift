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
        isDaemonRunning: @escaping @Sendable () -> Bool = { TelemetryBridgeAgentManager.isDaemonProcessRunning() }
    ) {
        self.home = home
        self.agent = LaunchAgentController(
            label: Self.label,
            home: home,
            fs: fs,
            runner: runner,
            userID: userID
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
