// AthenaPatchCLI -- Headless CLI frontend for Athena Patch Interface (`athena-patch`).
// Supports human-readable output and `--json` for portable scripting / external frontends.
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import Foundation

private struct DoctorOutputPayload: Codable {
    let hardware: HardwareProfile
    let checks: [ReadinessCheck]
}

private struct LibraryEntryPayload: Codable {
    let id: String
    let title: String
    let steamAppId: UInt32?
    let supportTier: String
    let graphicsBackend: String
    let strategy: String
    let status: String
    let installedPath: String?
    let steamStoreURL: String?
    let activeProfileCount: Int
    let recommendedRules: [String]
}

private struct StatusOutputPayload: Codable {
    let hardware: HardwareProfile
    let games: [LibraryEntryPayload]
}

private struct ProfileOutputPayload: Codable {
    let appId: UInt32
    let path: String
    let exists: Bool
    let values: [String: String]
}

@main
struct AthenaPatchCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first else {
            printUsage()
            exit(0)
        }
        let wantsJSON = args.contains("--json")

        // Answer these before touching the manifests so they work even when a manifest is broken.
        switch command {
        case "--version", "-v", "version":
            print("\(AthenaIdentity.cliName) \(AthenaIdentity.version) (\(AthenaIdentity.interfaceName))")
            exit(0)
        case "--help", "-h", "help":
            printUsage()
            exit(0)
        default:
            break
        }

        do {
            // One shared composition root (also used by the SwiftUI client) wires every service.
            let services = try AthenaServices.live()
            let engine = services.engine
            let catalog = engine.catalog

            switch command {
            case "doctor":
                runDoctor(services: services, asJSON: wantsJSON)

            case "status":
                let includeUnowned = args.contains("--all")
                let entries = try await engine.loadLibrary(includeUnowned: includeUnowned)
                if wantsJSON {
                    let payload = StatusOutputPayload(
                        hardware: engine.hardware,
                        games: entries.map { entry in
                            LibraryEntryPayload(
                                id: entry.id,
                                title: entry.manifest.title,
                                steamAppId: entry.manifest.steamAppId,
                                supportTier: entry.manifest.supportTier.rawValue,
                                graphicsBackend: entry.manifest.graphicsBackend,
                                strategy: entry.manifest.strategy.rawValue,
                                status: describe(entry.fixStatus),
                                installedPath: entry.installation?.installDirectory.path,
                                steamStoreURL: entry.manifest.steamWebStoreURL?.absoluteString,
                                activeProfileCount: entry.activeProfile?.values.count ?? 0,
                                recommendedRules: entry.recommendedProfile.appliedRuleIds
                            )
                        }
                    )
                    try printJSON(payload)
                } else {
                    printHeader(engine: engine)
                    if entries.isEmpty {
                        print("No supported games detected in Steam libraries. Try `\(AthenaIdentity.cliName) status --all` to browse unowned titles.")
                    } else {
                        for entry in entries {
                            let statusText = describe(entry.fixStatus)
                            let appIdStr = entry.manifest.steamAppId.map(String.init) ?? "n/a"
                            let profileTag = entry.activeProfile.map { "profile: \($0.values.count) vars" } ?? "profile: none"
                            print("[\(statusText)] \(entry.manifest.title) (\(entry.manifest.id), appId=\(appIdStr), tier=\(entry.manifest.supportTier.rawValue)) — \(profileTag)")
                            if let dir = entry.installation?.installDirectory {
                                print("    path: \(dir.path)")
                                let issues = services.setupIssues(for: entry)
                                for issue in issues {
                                    print("    setup needed: \(describeSetupIssue(issue))")
                                }
                            } else if let store = entry.manifest.steamWebStoreURL {
                                print("    store: \(store.absoluteString)")
                            }
                        }
                    }
                }

            case "apply":
                let positional = args.dropFirst().filter { !$0.hasPrefix("--") }
                guard let gameId = positional.first else {
                    fputs("usage: \(AthenaIdentity.cliName) apply <game-id>\n", stderr)
                    exit(2)
                }
                let entries = try await engine.loadLibrary(includeUnowned: true)
                guard let entry = entries.first(where: { $0.id == gameId }) else {
                    fputs("error: unknown game id '\(gameId)'\n", stderr)
                    exit(1)
                }
                let res = try await services.applyRecommended(for: entry)
                print(res.message)
                // Includes the NotProton caution when the game relies on plugins it cannot load yet.
                for warning in res.warnings {
                    printWarning(warning)
                }
                if res.succeeded, let appId = entry.manifest.steamAppId {
                    let url = engine.profileStore.profileURL(for: appId)
                    print("Profile written -> \(url.path)")
                    if !entry.recommendedProfile.appliedRuleIds.isEmpty {
                        print("Matched hardware rules: \(entry.recommendedProfile.appliedRuleIds.joined(separator: ", "))")
                    }
                }
                exit(res.succeeded ? 0 : 1)

            case "restore":
                let positional = args.dropFirst().filter { !$0.hasPrefix("--") }
                guard let gameId = positional.first else {
                    fputs("usage: \(AthenaIdentity.cliName) restore <game-id> [--delete-profile]\n", stderr)
                    exit(2)
                }
                let deleteProfile = args.contains("--delete-profile")
                let entries = try await engine.loadLibrary(includeUnowned: true)
                guard let entry = entries.first(where: { $0.id == gameId }) else {
                    fputs("error: unknown game id '\(gameId)'\n", stderr)
                    exit(1)
                }
                let res = try await engine.restore(for: entry, deleteProfile: deleteProfile)
                print(res.message)
                exit(res.succeeded ? 0 : 1)

            case "profile":
                let positional = args.dropFirst().filter { !$0.hasPrefix("--") }
                guard let appIdStr = positional.first, let appId = UInt32(appIdStr) else {
                    fputs("usage: \(AthenaIdentity.cliName) profile <steamAppId> [--json]\n", stderr)
                    exit(2)
                }
                let url = engine.profileStore.profileURL(for: appId)
                let profile = try engine.profileStore.loadProfile(for: appId)
                if wantsJSON {
                    try printJSON(ProfileOutputPayload(
                        appId: appId,
                        path: url.path,
                        exists: profile != nil,
                        values: profile?.values ?? [:]
                    ))
                } else if let profile {
                    print("# \(url.path)")
                    print(profile.serializeEnv(), terminator: "")
                } else {
                    print("No profile at \(url.path)")
                }

            case "set":
                guard args.count >= 4, let appId = UInt32(args[1]) else {
                    fputs("usage: \(AthenaIdentity.cliName) set <steamAppId> <KEY> <VALUE>\n", stderr)
                    exit(2)
                }
                let key = args[2]
                let value = args[3]
                guard GameProfile.isValidEnvKey(key) else {
                    fputs("error: invalid env key '\(key)'\n", stderr)
                    exit(2)
                }
                let updated = try engine.setProfileValue(value, forKey: key, appId: appId)
                print("Updated \(engine.profileStore.profileURL(for: appId).path): \(key)=\(value) (\(updated.values.count) total vars)")
                printWarning(services.hookManager.notProtonPluginWarning(subject: profileSubject(appId: appId, catalog: catalog)))

            case "unset":
                guard args.count >= 3, let appId = UInt32(args[1]) else {
                    fputs("usage: \(AthenaIdentity.cliName) unset <steamAppId> <KEY>\n", stderr)
                    exit(2)
                }
                let key = args[2]
                let updated = try engine.setProfileValue(nil, forKey: key, appId: appId)
                print("Removed \(key) from \(engine.profileStore.profileURL(for: appId).path) (\(updated.values.count) remaining vars)")
                printWarning(services.hookManager.notProtonPluginWarning(subject: profileSubject(appId: appId, catalog: catalog)))

            case "install-hook":
                let res = try await services.installOrUpdateHook(refreshFromRelease: true)
                print(res.message)
                for warning in res.warnings { printWarning(warning) }
                exit(res.succeeded ? 0 : 1)

            case "fetch-payloads":
                let positional = args.dropFirst().filter { !$0.hasPrefix("--") }
                let synced: [PayloadSyncItem]
                if let targetGameId = positional.first {
                    guard let manifest = catalog.manifests.first(where: { $0.id == targetGameId }) else {
                        fputs("error: unknown game id '\(targetGameId)'\n", stderr)
                        exit(1)
                    }
                    synced = try await services.payloadRepository.syncManifestPayloads(for: manifest)
                } else {
                    synced = try await services.syncAllPayloads()
                }
                if wantsJSON {
                    try printJSON(synced)
                } else {
                    for item in synced {
                        let hash = item.sha256Prefix.map { " (\($0))" } ?? ""
                        print("[\(item.action.rawValue)] \(item.fileName)\(hash)")
                    }
                }

            case "check-updates":
                let entries = try await engine.loadLibrary(includeUnowned: false)
                let report = try await services.checkForUpdates(entries: entries)
                if wantsJSON {
                    try printJSON(report)
                } else if !report.hasUpdates {
                    print("Athena Patch v\(AthenaIdentity.version) and all installed payloads are up to date (release \(report.releaseTag)).")
                } else {
                    if let appUpdate = report.appUpdate {
                        print("App update available: \(AthenaIdentity.clientName) v\(appUpdate.currentVersion) -> v\(appUpdate.latestVersion) (\(appUpdate.releaseTag))")
                        print("  Release: \(appUpdate.releaseURL)")
                        print("  Homebrew: brew upgrade --cask \(AppInstallationInspector.homebrewCaskToken)")
                    }
                    if !report.updates.isEmpty {
                        print("Payload updates available in \(report.updates.first?.releaseTag ?? report.releaseTag):")
                        for u in report.updates {
                            let cur = u.installedSha256Prefix ?? "none"
                            let tag = u.isLocalDevBuild ? " [local dev build]" : ""
                            print("  - \(u.targetTitle) (\(u.fileName)): \(cur) -> \(u.latestSha256Prefix)\(tag)")
                        }
                    }
                }

            case "update-agent":
                let action = args.dropFirst().first ?? "status"
                let agent = services.updateAgent
                switch action {
                case "status":
                    let st = agent.status()
                    if wantsJSON {
                        try printJSON(st)
                    } else {
                        print("Background update checker: \(st.isEnabled ? "ENABLED" : "DISABLED") (interval: \(st.intervalSeconds)s, plist: \(st.plistPath))")
                    }
                case "enable":
                    // Resolves this executable's absolute path; argv[0] may be a bare name found via PATH.
                    let res = try await services.enableBackgroundUpdateChecker()
                    print(res.message)
                    exit(res.succeeded ? 0 : 1)
                case "disable":
                    let res = try await agent.disable()
                    print(res.message)
                    exit(res.succeeded ? 0 : 1)
                default:
                    fputs("usage: \(AthenaIdentity.cliName) update-agent <status|enable|disable> [--json]\n", stderr)
                    exit(2)
                }

            case "set-compat":
                let positional = args.dropFirst().filter { !$0.hasPrefix("--") }
                guard let gameId = positional.first else {
                    fputs("usage: \(AthenaIdentity.cliName) set-compat <game-id>\n", stderr)
                    exit(2)
                }
                let entries = try await engine.loadLibrary(includeUnowned: true)
                guard let entry = entries.first(where: { $0.id == gameId }) else {
                    fputs("error: unknown game id '\(gameId)'\n", stderr)
                    exit(1)
                }
                switch try services.applyRecommendedCompatTool(for: entry.manifest) {
                case .notApplicable:
                    print("No compatibility tool recommendation declared for \(entry.manifest.title).")
                case .configured(let activeTool, _, _):
                    print("\(entry.manifest.title) is already configured to \(activeTool).")
                case .mismatch(_, _, let targetTool, _, _):
                    print("Configured Steam Compatibility Tool for \(entry.manifest.title) -> \(targetTool).")
                case .toolMissing(let pattern, let label, _):
                    fputs("error: no installed compatibility tool matches '\(pattern)' (\(label)).\n", stderr)
                    exit(1)
                }

            case "migrate-launch":
                let positional = args.dropFirst().filter { !$0.hasPrefix("--") }
                guard let gameId = positional.first else {
                    fputs("usage: \(AthenaIdentity.cliName) migrate-launch <game-id>\n", stderr)
                    exit(2)
                }
                let entries = try await engine.loadLibrary(includeUnowned: true)
                guard let entry = entries.first(where: { $0.id == gameId }) else {
                    fputs("error: unknown game id '\(gameId)'\n", stderr)
                    exit(1)
                }
                let res = try services.migrateLaunchOptions(for: entry)
                print("Migrated \(res.importedKeys.count) var(s) into Athena .env: \(res.importedKeys.joined(separator: ", "))")
                print("Trimmed Steam LaunchOptions -> \(res.trimmedLaunchOptions)")
                // The variables now live in the `.env` profile, which only the runtime hook applies.
                printWarning(services.hookManager.notProtonPluginWarning(subject: entry.manifest.title))

            case "msfs":
                try await MSFSCommand.run(args: Array(args.dropFirst()), services: services, wantsJSON: wantsJSON)

            default:
                fputs("error: unknown command '\(command)'\n", stderr)
                printUsage()
                exit(2)
            }
        } catch {
            fputs("error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    /// Prints a caution to stderr, leaving stdout (and any `--json` on it) and the exit code alone.
    static func printWarning(_ message: String?) {
        guard let message else { return }
        fputs("warning: \(message)\n", stderr)
    }

    /// What to call the owner of an `.env` profile: the game's title, or the app id when Athena
    /// has no manifest for it.
    private static func profileSubject(appId: UInt32, catalog: GameCatalog) -> String {
        catalog.manifest(forAppId: appId)?.title ?? "The profile for app \(appId)"
    }

    private static func printHeader(engine: AthenaEngine) {
        let hw = engine.hardware
        print("\(AthenaIdentity.interfaceName) — \(hw.chipBrand) (\(hw.chipFamily.rawValue.uppercased()), \(hw.logicalCores) cores, \(hw.memoryGB) GB, macOS \(hw.macOSMajor).\(hw.macOSMinor))")
    }

    private static func runDoctor(services: AthenaServices, asJSON: Bool) {
        let engine = services.engine
        let checks = services.readinessChecker.runChecks()

        if asJSON {
            try? printJSON(DoctorOutputPayload(hardware: engine.hardware, checks: checks))
            return
        }

        printHeader(engine: engine)
        for item in checks {
            let tag: String
            switch item.severity {
            case .ok: tag = "OK"
            case .warning: tag = "WARN"
            case .missing: tag = "MISSING"
            }
            let ver = item.versionSummary.map { " (\($0))" } ?? ""
            print("  [\(tag)] \(item.title)\(ver): \(item.detail)")
        }
    }

    private static func printJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        if let text = String(data: data, encoding: .utf8) {
            print(text)
        }
    }

    private static func describeSetupIssue(_ issue: GameSetupIssue) -> String {
        switch issue {
        case .notProtonNotReady(let reason):
            return "NotProton not ready — \(reason)"
        case .hookNotInstalled:
            return "Athena runtime hook not installed (run `\(AthenaIdentity.cliName) install-hook`)"
        case .gamePluginConfMissing(let fileName):
            return "Missing NotProton plugin descriptor '\(fileName)' (re-run `\(AthenaIdentity.cliName) apply`)"
        case .launchOptionsMissing(let missingTokens, let minimalLine):
            return "Steam Launch Options missing \(missingTokens.joined(separator: " ")) — set to: \(minimalLine)"
        }
    }

    private static func describe(_ status: FixStatus) -> String {
        switch status {
        case .installed: return "INSTALLED"
        case .partiallyInstalled(let reason): return "PARTIAL: \(reason)"
        case .notInstalled: return "NOT PATCHED"
        case .unowned: return "UNOWNED"
        case .error(let msg): return "ERROR: \(msg)"
        }
    }

    private static func printUsage() {
        print("""
        \(AthenaIdentity.interfaceName) (`\(AthenaIdentity.cliName)`) — \(AthenaIdentity.tagline)

        Usage:
          \(AthenaIdentity.cliName) doctor [--json]
          \(AthenaIdentity.cliName) status [--all] [--json]
          \(AthenaIdentity.cliName) apply <game-id>
          \(AthenaIdentity.cliName) restore <game-id> [--delete-profile]
          \(AthenaIdentity.cliName) profile <steamAppId> [--json]
          \(AthenaIdentity.cliName) set <steamAppId> <KEY> <VALUE>
          \(AthenaIdentity.cliName) unset <steamAppId> <KEY>
          \(AthenaIdentity.cliName) install-hook
          \(AthenaIdentity.cliName) fetch-payloads [<game-id>] [--json]
          \(AthenaIdentity.cliName) check-updates [--json]
          \(AthenaIdentity.cliName) update-agent <status|enable|disable> [--json]
          \(AthenaIdentity.cliName) set-compat <game-id>
          \(AthenaIdentity.cliName) migrate-launch <game-id>
          \(AthenaIdentity.cliName) --version

        Microsoft Flight Simulator 2024:
        \(MSFSCommand.usage)
        """)
    }
}
