// AthenaPatchInterface -- Shared internal macOS launchd user-agent helper used by both
// `UpdateAgentManager` and `TelemetryBridgeAgentManager`.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Encapsulates macOS `LaunchAgents` plist paths, App Translocation detection, and
/// `launchctl` `bootout` / `bootstrap` (with legacy `load`/`unload` fallback) lifecycle.
struct LaunchAgentController: Sendable {
    let label: String
    let home: URL
    let fs: FileSystemProtocol
    let runner: ProcessRunning
    let userID: uid_t

    var launchdDomain: String { "gui/\(userID)" }

    var launchAgentsDirectory: URL {
        home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
    }

    var plistURL: URL {
        launchAgentsDirectory.appendingPathComponent("\(label).plist")
    }

    var isInstalled: Bool {
        fs.fileExists(at: plistURL)
    }

    /// Whether `path` lies inside a Gatekeeper App Translocation mount.
    static func isTranslocatedPath(_ path: String) -> Bool {
        path.contains("/AppTranslocation/")
    }

    static func hasTranslocatedPath(_ paths: [String]) -> Bool {
        paths.contains { isTranslocatedPath($0) }
    }

    /// Writes `plistData` atomically and registers it with `launchd` when `loadWithLaunchctl` is true.
    /// Removes the plist on `launchctl` failure so `isInstalled` never reports enabled after a failed install.
    func install(
        plistData: Data,
        loadWithLaunchctl: Bool,
        successMessage: String
    ) async throws -> FixOperationResult {
        try fs.createDirectory(at: launchAgentsDirectory)
        try fs.createDirectory(at: AthenaIdentity.logsDirectory(home: home))
        try fs.writeDataAtomically(plistData, to: plistURL)

        if loadWithLaunchctl {
            // Replace any previous registration, then register in the user's GUI domain.
            // `bootstrap`/`bootout` are the supported verbs; `load`/`unload` are legacy fallbacks.
            _ = await runner.run(executable: "/bin/launchctl", arguments: ["bootout", "\(launchdDomain)/\(label)"], environment: [:])
            var res = await runner.run(executable: "/bin/launchctl", arguments: ["bootstrap", launchdDomain, plistURL.path], environment: [:])
            if res.exitCode != 0 {
                let bootstrapFailure = res
                res = await runner.run(executable: "/bin/launchctl", arguments: ["load", "-w", plistURL.path], environment: [:])
                if res.exitCode != 0 {
                    // Clean up the plist so status() does not falsely claim the agent is enabled.
                    try? fs.removeItem(at: plistURL)
                    let detail = bootstrapFailure.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    let suffix = detail.isEmpty ? "" : ": \(detail)"
                    return FixOperationResult(
                        succeeded: false,
                        message: "launchctl could not load \(plistURL.lastPathComponent) (bootstrap exit \(bootstrapFailure.exitCode)\(suffix))."
                    )
                }
            }
        }
        return FixOperationResult(succeeded: true, message: successMessage)
    }

    /// Unloads (if present) and deletes the agent plist.
    func uninstall(
        unloadWithLaunchctl: Bool,
        successMessage: String
    ) async throws -> FixOperationResult {
        if unloadWithLaunchctl && fs.fileExists(at: plistURL) {
            let bootout = await runner.run(executable: "/bin/launchctl", arguments: ["bootout", "\(launchdDomain)/\(label)"], environment: [:])
            if bootout.exitCode != 0 {
                _ = await runner.run(executable: "/bin/launchctl", arguments: ["unload", "-w", plistURL.path], environment: [:])
            }
        }
        if fs.fileExists(at: plistURL) {
            try fs.removeItem(at: plistURL)
        }
        return FixOperationResult(succeeded: true, message: successMessage)
    }
}
