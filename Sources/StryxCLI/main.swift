// StryxCLI -- Command-line frontend exercising StryxCore directly (status, apply, set, unset, restore, doctor).
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import StryxCore

@main
struct StryxCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first else {
            printUsage()
            exit(0)
        }

        do {
            let repoRoot = resolveRepoRoot()
            let catalog = try GameCatalog.load(from: repoRoot.appendingPathComponent("games", isDirectory: true))
            let runtimeDir = repoRoot.appendingPathComponent("runtime/build", isDirectory: true)
            let legacyDir = repoRoot.appendingPathComponent("legacy/fixes", isDirectory: true)

            let coordinator = InstallCoordinator(strategies: [
                .declarative: DeclarativeManifestStrategy(runtimeDirectory: runtimeDir),
                .legacyScript: LegacyScriptStrategy(scriptsDirectory: legacyDir),
            ])
            let engine = StryxEngine(
                catalog: catalog,
                discovery: SteamLibraryScanner(),
                profileStore: ProfileStore(),
                coordinator: coordinator
            )

            switch command {
            case "doctor":
                runDoctor(engine: engine, runtimeDir: runtimeDir)

            case "status":
                let includeUnowned = args.contains("--all")
                let entries = try await engine.loadLibrary(includeUnowned: includeUnowned)
                printHeader(engine: engine)
                if entries.isEmpty {
                    print("No supported games detected in Steam libraries. Try `stryx status --all` to browse unowned titles.")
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

            case "apply":
                guard args.count >= 2 else {
                    fputs("usage: stryx apply <game-id>\n", stderr)
                    exit(2)
                }
                let gameId = args[1]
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
                guard args.count >= 2 else {
                    fputs("usage: stryx restore <game-id> [--delete-profile]\n", stderr)
                    exit(2)
                }
                let gameId = args[1]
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
                guard args.count >= 2, let appId = UInt32(args[1]) else {
                    fputs("usage: stryx profile <steamAppId>\n", stderr)
                    exit(2)
                }
                let url = engine.profileStore.profileURL(for: appId)
                guard let profile = try engine.profileStore.loadProfile(for: appId) else {
                    print("No profile at \(url.path)")
                    exit(0)
                }
                print("# \(url.path)")
                print(profile.serializeEnv(), terminator: "")

            case "set":
                guard args.count >= 4, let appId = UInt32(args[1]) else {
                    fputs("usage: stryx set <steamAppId> <KEY> <VALUE>\n", stderr)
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
                    fputs("usage: stryx unset <steamAppId> <KEY>\n", stderr)
                    exit(2)
                }
                let key = args[2]
                let updated = try engine.setProfileValue(nil, forKey: key, appId: appId)
                print("Removed \(key) from \(engine.profileStore.profileURL(for: appId).path) (\(updated.values.count) remaining vars)")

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
        if let override = ProcessInfo.processInfo.environment["STRYX_ROOT"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    }

    private static func printHeader(engine: StryxEngine) {
        let hw = engine.hardware
        print("\(StryxIdentity.appName) — \(hw.chipBrand) (\(hw.chipFamily.rawValue.uppercased()), \(hw.logicalCores) cores, \(hw.memoryGB) GB, macOS \(hw.macOSMajor).\(hw.macOSMinor))")
    }

    private static func runDoctor(engine: StryxEngine, runtimeDir: URL) {
        printHeader(engine: engine)
        let fs = LocalFileSystem()
        let home = StryxIdentity.homeDirectory()
        let notProtonDir = home.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        let pluginHost = notProtonDir.appendingPathComponent("plugin-host.dylib")
        let engineDylib = notProtonDir.appendingPathComponent("plugins/mgf-engine.dylib")
        let sharedConf = notProtonDir.appendingPathComponent("plugins/mgf-shared.conf")
        let fh6Payload = runtimeDir.appendingPathComponent("d3d12-fh6.dll")

        func line(_ label: String, _ ok: Bool, _ detail: String) {
            print("  [\(ok ? "OK" : "MISSING")] \(label): \(detail)")
        }

        line("NotProton support dir", fs.directoryExists(at: notProtonDir), notProtonDir.path)
        line("NotProton plugin-host.dylib", fs.fileExists(at: pluginHost), pluginHost.path)
        line("NotProton mgf-engine.dylib", fs.fileExists(at: engineDylib), engineDylib.path)
        line("NotProton mgf-shared.conf", fs.fileExists(at: sharedConf), sharedConf.path)
        line("Built runtime d3d12-fh6.dll", fs.fileExists(at: fh6Payload), fh6Payload.path)
        line("Stryx profiles dir", fs.directoryExists(at: StryxIdentity.profilesDirectory()), StryxIdentity.profilesDirectory().path)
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
        \(StryxIdentity.appName) — \(StryxIdentity.tagline)

        Usage:
          stryx doctor
          stryx status [--all]
          stryx apply <game-id>
          stryx restore <game-id> [--delete-profile]
          stryx profile <steamAppId>
          stryx set <steamAppId> <KEY> <VALUE>
          stryx unset <steamAppId> <KEY>
        """)
    }
}
