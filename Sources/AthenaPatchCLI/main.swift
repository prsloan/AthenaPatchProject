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

        do {
            let repoRoot = resolveRepoRoot()
            let catalog = try GameCatalog.load(from: repoRoot.appendingPathComponent("games", isDirectory: true))
            let runtimeDir = repoRoot.appendingPathComponent("runtime/build", isDirectory: true)
            let legacyDir = repoRoot.appendingPathComponent("legacy/fixes", isDirectory: true)

            let coordinator = InstallCoordinator(strategies: [
                .declarative: DeclarativeManifestStrategy(runtimeDirectory: runtimeDir),
                .legacyScript: LegacyScriptStrategy(scriptsDirectory: legacyDir),
            ])
            let engine = AthenaEngine(
                catalog: catalog,
                discovery: SteamLibraryScanner(),
                profileStore: ProfileStore(),
                coordinator: coordinator
            )

            switch command {
            case "--version", "-v", "version":
                print("\(AthenaIdentity.cliName) 0.1.0 (\(AthenaIdentity.interfaceName))")

            case "--help", "-h", "help":
                printUsage()

            case "doctor":
                runDoctor(engine: engine, runtimeDir: runtimeDir, asJSON: wantsJSON)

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
                let res = try await engine.applyRecommended(for: entry)
                print(res.message)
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

            case "unset":
                guard args.count >= 3, let appId = UInt32(args[1]) else {
                    fputs("usage: \(AthenaIdentity.cliName) unset <steamAppId> <KEY>\n", stderr)
                    exit(2)
                }
                let key = args[2]
                let updated = try engine.setProfileValue(nil, forKey: key, appId: appId)
                print("Removed \(key) from \(engine.profileStore.profileURL(for: appId).path) (\(updated.values.count) remaining vars)")

            case "install-hook":
                let hookMgr = AthenaHookManager(runtimeBuildDirectory: runtimeDir)
                let res = try hookMgr.installOrUpdate()
                print(res.message)
                exit(res.succeeded ? 0 : 1)

            case "set-compat":
                let positional = args.dropFirst().filter { !$0.hasPrefix("--") }
                guard let gameId = positional.first else {
                    fputs("usage: \(AthenaIdentity.cliName) set-compat <game-id>\n", stderr)
                    exit(2)
                }
                let entries = try await engine.loadLibrary(includeUnowned: true)
                guard let entry = entries.first(where: { $0.id == gameId }),
                      let appId = entry.manifest.steamAppId else {
                    fputs("error: unknown game id '\(gameId)'\n", stderr)
                    exit(1)
                }
                let steamCfg = SteamConfigManager()
                switch steamCfg.compatToolStatus(for: entry.manifest) {
                case .notApplicable:
                    print("No compatibility tool recommendation declared for \(entry.manifest.title).")
                case .configured(let activeTool, _, _):
                    print("\(entry.manifest.title) is already configured to \(activeTool).")
                case .mismatch(_, _, let targetTool, _, _):
                    try steamCfg.setCompatTool(targetTool, for: appId)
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
                guard let entry = entries.first(where: { $0.id == gameId }),
                      let appId = entry.manifest.steamAppId else {
                    fputs("error: unknown game id '\(gameId)'\n", stderr)
                    exit(1)
                }
                let steamCfg = SteamConfigManager()
                let res = try steamCfg.migrateLaunchOptions(for: appId, into: engine.profileStore)
                print("Migrated \(res.importedKeys.count) var(s) into Athena .env: \(res.importedKeys.joined(separator: ", "))")
                print("Trimmed Steam LaunchOptions -> \(res.trimmedLaunchOptions)")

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

    private static func resolveRepoRoot() -> URL {
        if let override = ProcessInfo.processInfo.environment["ATHENA_PATCH_ROOT"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    }

    private static func printHeader(engine: AthenaEngine) {
        let hw = engine.hardware
        print("\(AthenaIdentity.interfaceName) — \(hw.chipBrand) (\(hw.chipFamily.rawValue.uppercased()), \(hw.logicalCores) cores, \(hw.memoryGB) GB, macOS \(hw.macOSMajor).\(hw.macOSMinor))")
    }

    private static func runDoctor(engine: AthenaEngine, runtimeDir: URL, asJSON: Bool) {
        let checker = SystemReadinessChecker(runtimeBuildDirectory: runtimeDir)
        let checks = checker.runChecks()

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
          \(AthenaIdentity.cliName) set-compat <game-id>
          \(AthenaIdentity.cliName) migrate-launch <game-id>
          \(AthenaIdentity.cliName) --version
        """)
    }
}
