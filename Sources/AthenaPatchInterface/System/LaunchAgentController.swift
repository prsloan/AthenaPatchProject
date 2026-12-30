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
    /// `false` keeps every `launchctl` call from running, whatever the caller asks for. launchd only
    /// reads the real `~/Library/LaunchAgents`, and labels are global to the user's session, so
    /// registering a plist written under a scratch home would replace the user's real job.
    var registersWithLaunchd: Bool = true
    /// How long to wait before the one `bootstrap` retry. `bootout` can return while launchd is
    /// still tearing a running job down, and a `bootstrap` in that window fails.
    var bootstrapRetryDelayNanoseconds: UInt64 = 500_000_000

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

    /// Whether the process was started with `ATHENA_PATCH_HOME`, the scratch-home override.
    static func isScratchHome(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        !(environment["ATHENA_PATCH_HOME"] ?? "").isEmpty
    }

    /// Writes `plistData` atomically and registers it with `launchd` when `loadWithLaunchctl` is true.
    ///
    /// When `launchctl` cannot load a plist this call created, the plist is removed again so
    /// `isInstalled` never reports enabled after a failed first install. A plist that was already
    /// there is kept (with the new contents): its job has been booted out, but launchd loads it
    /// again at the next login, which is better than silently dropping a job the user had enabled.
    func install(
        plistData: Data,
        loadWithLaunchctl: Bool,
        successMessage: String
    ) async throws -> FixOperationResult {
        let replacesExistingPlist = fs.fileExists(at: plistURL)
        try fs.createDirectory(at: launchAgentsDirectory)
        try fs.createDirectory(at: AthenaIdentity.logsDirectory(home: home))
        try fs.writeDataAtomically(plistData, to: plistURL)

        if loadWithLaunchctl && registersWithLaunchd {
            // Replace any previous registration, then register in the user's GUI domain.
            // `bootstrap`/`bootout` are the supported verbs; `load`/`unload` are legacy fallbacks.
            _ = await runner.run(executable: "/bin/launchctl", arguments: ["bootout", "\(launchdDomain)/\(label)"], environment: [:])
            var res = await runner.run(executable: "/bin/launchctl", arguments: ["bootstrap", launchdDomain, plistURL.path], environment: [:])
            if res.exitCode != 0 && replacesExistingPlist {
                // Only a job that existed can still be shutting down, so only then is a retry worth the wait.
                try? await Task.sleep(nanoseconds: bootstrapRetryDelayNanoseconds)
                res = await runner.run(executable: "/bin/launchctl", arguments: ["bootstrap", launchdDomain, plistURL.path], environment: [:])
            }
            if res.exitCode != 0 {
                let bootstrapFailure = res
                res = await runner.run(executable: "/bin/launchctl", arguments: ["load", "-w", plistURL.path], environment: [:])
                if res.exitCode != 0 {
                    let detail = bootstrapFailure.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    let suffix = detail.isEmpty ? "" : ": \(detail)"
                    let failure = "launchctl could not load \(plistURL.lastPathComponent) (bootstrap exit \(bootstrapFailure.exitCode)\(suffix))."
                    if replacesExistingPlist {
                        return FixOperationResult(
                            succeeded: false,
                            message: "\(failure) The job is not running now; launchd will load it again at your next login."
                        )
                    }
                    // Clean up the plist so status() does not falsely claim the agent is enabled.
                    try? fs.removeItem(at: plistURL)
                    return FixOperationResult(succeeded: false, message: failure)
                }
            }
        }
        return FixOperationResult(succeeded: true, message: successMessage)
    }

    /// Unloads (if loaded) and deletes the agent plist.
    func uninstall(
        unloadWithLaunchctl: Bool,
        successMessage: String
    ) async throws -> FixOperationResult {
        let hadPlist = fs.fileExists(at: plistURL)
        if unloadWithLaunchctl && registersWithLaunchd {
            let bootout = await runner.run(executable: "/bin/launchctl", arguments: ["bootout", "\(launchdDomain)/\(label)"], environment: [:])
            if bootout.exitCode != 0 && hadPlist {
                // No `-w`: that would leave a persistent "disabled" override for the label in
                // launchd's database, which makes a later `bootstrap` of the same label fail.
                _ = await runner.run(executable: "/bin/launchctl", arguments: ["unload", plistURL.path], environment: [:])
            }
        }
        if hadPlist {
            try fs.removeItem(at: plistURL)
        }
        return FixOperationResult(succeeded: true, message: successMessage)
    }
}
