// AthenaPatchInterface -- Opt-in macOS launchd user agent running `athena-patch check-updates --json`
// periodically in the background with zero GUI memory footprint when the client app is closed.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct UpdateAgentStatus: Equatable, Sendable, Codable {
    public let isEnabled: Bool
    public let plistPath: String
    public let intervalSeconds: Int
    public let lastReportPath: String
    public let hasLastReport: Bool

    public init(
        isEnabled: Bool,
        plistPath: String,
        intervalSeconds: Int,
        lastReportPath: String,
        hasLastReport: Bool
    ) {
        self.isEnabled = isEnabled
        self.plistPath = plistPath
        self.intervalSeconds = intervalSeconds
        self.lastReportPath = lastReportPath
        self.hasLastReport = hasLastReport
    }
}

public struct UpdateAgentManager: Sendable {
    public static let label = "com.prsloan.athena-patch.update-checker"
    public static let defaultIntervalSeconds = 86_400 // daily

    private let home: URL
    private let fs: FileSystemProtocol
    private let runner: ProcessRunning
    private let userID: uid_t

    public init(
        home: URL = AthenaIdentity.homeDirectory(),
        fs: FileSystemProtocol = LocalFileSystem(),
        runner: ProcessRunning = SystemProcessRunner(),
        userID: uid_t = getuid()
    ) {
        self.home = home
        self.fs = fs
        self.runner = runner
        self.userID = userID
    }

    /// launchd domain of the logged-in user's GUI session, where per-user agents live.
    private var launchdDomain: String { "gui/\(userID)" }

    /// Whether `path` lies inside a Gatekeeper App Translocation mount.
    public static func isTranslocatedPath(_ path: String) -> Bool {
        path.contains("/AppTranslocation/")
    }

    public var launchAgentsDirectory: URL {
        home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
    }

    public var plistURL: URL {
        launchAgentsDirectory.appendingPathComponent("\(Self.label).plist")
    }

    public var lastReportURL: URL {
        AthenaIdentity.logsDirectory(home: home).appendingPathComponent("last-update-check.json")
    }

    public var errorLogURL: URL {
        AthenaIdentity.logsDirectory(home: home).appendingPathComponent("update-checker.err.log")
    }

    /// Where launchd sends the background job's stdout. Kept apart from `lastReportURL` because
    /// launchd appends to this file on every run, which would corrupt a JSON document.
    public var outputLogURL: URL {
        AthenaIdentity.logsDirectory(home: home).appendingPathComponent("update-checker.out.log")
    }

    /// Records the result of an update check, replacing the previous one atomically.
    public func saveLastReport(_ report: UpdateCheckReport) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try fs.createDirectory(at: lastReportURL.deletingLastPathComponent())
        try fs.writeDataAtomically(try encoder.encode(report), to: lastReportURL)
    }

    /// The most recent update check, whether it ran in the background or was requested by a frontend.
    /// `nil` when no check has completed yet or the file cannot be read.
    public func latestReport() -> UpdateCheckReport? {
        guard fs.fileExists(at: lastReportURL), let data = try? fs.readData(at: lastReportURL) else {
            return nil
        }
        return try? JSONDecoder().decode(UpdateCheckReport.self, from: data)
    }

    public func status() -> UpdateAgentStatus {
        let installed = fs.fileExists(at: plistURL)
        var interval = Self.defaultIntervalSeconds
        if installed,
           let data = try? fs.readData(at: plistURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let parsed = plist["StartInterval"] as? Int {
            interval = parsed
        }
        return UpdateAgentStatus(
            isEnabled: installed,
            plistPath: plistURL.path,
            intervalSeconds: interval,
            lastReportPath: lastReportURL.path,
            hasLastReport: fs.fileExists(at: lastReportURL)
        )
    }

    /// Generates the macOS LaunchAgent property list dictionary.
    public func buildPlistData(
        cliExecutablePath: String,
        repoRootPath: String? = nil,
        intervalSeconds: Int = UpdateAgentManager.defaultIntervalSeconds
    ) throws -> Data {
        var env: [String: String] = [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
        ]
        if let repoRootPath, !repoRootPath.isEmpty {
            env["ATHENA_PATCH_ROOT"] = repoRootPath
        }
        let dict: [String: Any] = [
            "Label": Self.label,
            "ProgramArguments": [cliExecutablePath, "check-updates", "--json"],
            "EnvironmentVariables": env,
            "StartInterval": max(300, intervalSeconds),
            "RunAtLoad": false,
            "ProcessType": "Background",
            "StandardOutPath": outputLogURL.path,
            "StandardErrorPath": errorLogURL.path,
        ]
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    /// Installs and loads the opt-in background update checker LaunchAgent.
    public func enable(
        cliExecutablePath: String,
        repoRootPath: String? = nil,
        intervalSeconds: Int = UpdateAgentManager.defaultIntervalSeconds,
        loadWithLaunchctl: Bool = true
    ) async throws -> FixOperationResult {
        // A quarantined app opened straight from Downloads runs from a randomized, read-only
        // "App Translocation" path that changes on every launch; a LaunchAgent pointing at it would
        // be dead by the next login.
        for path in [cliExecutablePath, repoRootPath ?? ""] where Self.isTranslocatedPath(path) {
            return FixOperationResult(
                succeeded: false,
                message: "The app is running from a temporary location macOS uses for unverified downloads. Move it to the Applications folder, open it from there, then enable the background update check again."
            )
        }
        try fs.createDirectory(at: launchAgentsDirectory)
        try fs.createDirectory(at: AthenaIdentity.logsDirectory(home: home))
        let plistData = try buildPlistData(
            cliExecutablePath: cliExecutablePath,
            repoRootPath: repoRootPath,
            intervalSeconds: intervalSeconds
        )
        try fs.writeDataAtomically(plistData, to: plistURL)

        if loadWithLaunchctl {
            // Replace any previous registration, then register in the user's GUI domain.
            // `bootstrap`/`bootout` are the supported verbs. `load`/`unload` are legacy and only
            // tried if bootstrap fails, so an older or unusual launchd still gets the job.
            _ = await runner.run(executable: "/bin/launchctl", arguments: ["bootout", "\(launchdDomain)/\(Self.label)"], environment: [:])
            var res = await runner.run(executable: "/bin/launchctl", arguments: ["bootstrap", launchdDomain, plistURL.path], environment: [:])
            if res.exitCode != 0 {
                let bootstrapFailure = res
                res = await runner.run(executable: "/bin/launchctl", arguments: ["load", "-w", plistURL.path], environment: [:])
                if res.exitCode != 0 {
                    return FixOperationResult(
                        succeeded: false,
                        message: "Wrote \(plistURL.path) but launchctl could not load it (bootstrap exit \(bootstrapFailure.exitCode): \(bootstrapFailure.output.trimmingCharacters(in: .whitespacesAndNewlines)))."
                    )
                }
            }
        }
        return FixOperationResult(
            succeeded: true,
            message: "Enabled daily background update checker (\(Self.label))."
        )
    }

    /// Unloads and deletes the background update checker LaunchAgent.
    public func disable(unloadWithLaunchctl: Bool = true) async throws -> FixOperationResult {
        if unloadWithLaunchctl && fs.fileExists(at: plistURL) {
            let res = await runner.run(executable: "/bin/launchctl", arguments: ["bootout", "\(launchdDomain)/\(Self.label)"], environment: [:])
            if res.exitCode != 0 {
                _ = await runner.run(executable: "/bin/launchctl", arguments: ["unload", plistURL.path], environment: [:])
            }
        }
        if fs.fileExists(at: plistURL) {
            try fs.removeItem(at: plistURL)
        }
        return FixOperationResult(
            succeeded: true,
            message: "Disabled background update checker (\(Self.label))."
        )
    }
}
