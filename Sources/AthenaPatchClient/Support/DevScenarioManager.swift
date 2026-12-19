// AthenaPatchClient -- Debug-only sandboxed UI scenarios for previewing install/setup/add-on states
// without touching the user's real Steam library, NotProton installation, Wine prefixes, or launchd.
// Completely compiled out of Release builds.
// SPDX-License-Identifier: GPL-3.0-or-later

#if DEBUG
import AthenaPatchInterface
import Foundation

/// Curated sandbox states for inspecting the UI without modifying live files on disk.
enum DevScenario: String, CaseIterable, Identifiable, Sendable {
    case msfsCleanNoAddons = "msfs-clean-no-addons"
    case msfsUnpatchedFresh = "msfs-unpatched-fresh"
    case msfsNeedsSetup = "msfs-needs-setup"
    case msfsSteamOpen = "msfs-steam-open"
    case msfsAddonsExternalATC = "msfs-addons-external-atc"
    case msfsLiveFlight = "msfs-live-flight"
    case notProtonMissing = "notproton-missing"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .msfsCleanNoAddons:
            return "MSFS Patched · No Add-ons (Default MSFS)"
        case .msfsUnpatchedFresh:
            return "MSFS Fresh Install · Unpatched"
        case .msfsNeedsSetup:
            return "MSFS Patched · Needs Finish Setup"
        case .msfsSteamOpen:
            return "MSFS Patched · Steam Open (Launch Options Missing)"
        case .msfsAddonsExternalATC:
            return "MSFS Patched · All Add-ons + External ATC"
        case .msfsLiveFlight:
            return "MSFS Live Flight · BeyondATC + Daemon"
        case .notProtonMissing:
            return "Fresh Mac · NotProton Missing"
        }
    }

    var shortDescription: String {
        switch self {
        case .msfsCleanNoAddons:
            return "NotProton + MSFS patched & healthy; no SimConnect, FSLTL, BeyondATC, vPilot, or daemon."
        case .msfsUnpatchedFresh:
            return "NotProton ready; MSFS installed in Steam, unpatched, never launched yet."
        case .msfsNeedsSetup:
            return "MSFS patched, but Steam compat tool mismatched and Launch Options missing."
        case .msfsSteamOpen:
            return "MSFS patched with missing Launch Options while Steam is simulated as running."
        case .msfsAddonsExternalATC:
            return "MSFS healthy with FSLTL, BeyondATC, vPilot, SimConnect, and External ATC Mode ON."
        case .msfsLiveFlight:
            return "All add-ons installed with BeyondATC running and Background Telemetry Daemon active."
        case .notProtonMissing:
            return "MSFS installed in Steam, but NotProton is not installed yet."
        }
    }

    /// Parses `--scenario <id>`, `--scenario=<id>`, or `ATHENA_DEV_SCENARIO=<id>` from launch args/env.
    static func fromProcessLaunch(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> DevScenario? {
        if let idx = arguments.firstIndex(of: "--scenario"), idx + 1 < arguments.count {
            return DevScenario(rawValue: arguments[idx + 1])
        }
        if let eqArg = arguments.first(where: { $0.hasPrefix("--scenario=") }) {
            let value = String(eqArg.dropFirst("--scenario=".count))
            return DevScenario(rawValue: value)
        }
        if let envVal = environment["ATHENA_DEV_SCENARIO"], !envVal.isEmpty {
            return DevScenario(rawValue: envVal)
        }
        return nil
    }
}

/// Active sandbox session owning a disposable temporary home directory.
final class DevScenarioSession {
    let scenario: DevScenario
    let sandboxHome: URL
    let services: AthenaServices
    let startupIssue: String?

    init(scenario: DevScenario, sandboxHome: URL, services: AthenaServices, startupIssue: String?) {
        self.scenario = scenario
        self.sandboxHome = sandboxHome
        self.services = services
        self.startupIssue = startupIssue
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: sandboxHome)
    }
}

/// No-op process runner injected into `UpdateAgentManager` and `TelemetryBridgeAgentManager` inside
/// dev scenarios so toggling launchd switches in the sandbox never invokes real `/bin/launchctl`.
private struct SandboxNoOpProcessRunner: ProcessRunning {
    func run(
        executable: String,
        arguments: [String],
        environment: [String: String]
    ) async -> ProcessResult {
        ProcessResult(exitCode: 0, output: "")
    }

    func launchDetached(
        executable: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: URL?
    ) throws {
        // Deliberate no-op in dev scenarios so sandbox clicks never spawn live processes.
    }
}

/// Builds isolated temporary `home` trees and wired `AthenaServices` instances for each `DevScenario`.
enum DevScenarioBuilder {
    private static let runnerFolderName = "crossover-27.0.0.41428-fex"
    private static let compatToolName = "notproton-fex-41428"
    private static let steamAccountId = "9000001"

    static func createSession(for scenario: DevScenario) throws -> DevScenarioSession {
        let fm = FileManager.default
        let realLocations = AthenaLocations.resolve()
        let sandboxHome = fm.temporaryDirectory
            .appendingPathComponent("athena-dev-scenarios", isDirectory: true)
            .appendingPathComponent("\(scenario.rawValue)-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: sandboxHome, withIntermediateDirectories: true)

        // Reuse the repo's real `games/` & `runtime/build/` (and real payload cache, read-only) so
        // SHA-256 verification and manifest loading behave identically to production.
        let locations = AthenaLocations(
            root: realLocations.root,
            payloadCacheDirectory: realLocations.payloadCacheDirectory
        )
        let loaded = GameCatalog.loadSkippingInvalid(from: locations.gamesDirectory)
        let catalog = loaded.catalog
        let startupIssue: String? = loaded.issues.isEmpty
            ? nil
            : "Manifest load issue(s): " + loaded.issues.map { "\($0.fileName): \($0.reason)" }.joined(separator: " · ")

        let steamRoot = sandboxHome.appendingPathComponent("Library/Application Support/Steam", isDirectory: true)
        let notProtonDir = sandboxHome.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        let runnersDir = notProtonDir.appendingPathComponent("runners", isDirectory: true)
        let launchersDir = notProtonDir.appendingPathComponent("launchers", isDirectory: true)
        let pluginsDir = NotProtonRequirement.pluginsDirectory(home: sandboxHome)
        let compatToolsDir = steamRoot.appendingPathComponent("compatibilitytools.d", isDirectory: true)
        let steamappsDir = steamRoot.appendingPathComponent("steamapps", isDirectory: true)
        let msfsInstallDir = steamappsDir.appendingPathComponent("common/MSFS2024", isDirectory: true)
        let msfsPrefix = steamappsDir.appendingPathComponent("compatdata/\(MSFS2024.steamAppId)/pfx", isDirectory: true)
        let msfsAppData = msfsPrefix.appendingPathComponent(
            "drive_c/users/steamuser/AppData/Roaming/Microsoft Flight Simulator 2024",
            isDirectory: true
        )

        // 1. Base Steam library with MSFS 2024 installed
        try fm.createDirectory(at: msfsInstallDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: msfsAppData.appendingPathComponent("Packages/Community", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: steamRoot.appendingPathComponent("config", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: steamRoot.appendingPathComponent("userdata/\(steamAccountId)/config", isDirectory: true), withIntermediateDirectories: true)
        try Data("stub".utf8).write(to: msfsInstallDir.appendingPathComponent("FlightSimulator2024.exe"))

        let appManifest = """
        "AppState"
        {
        \t"appid"\t\t"\(MSFS2024.steamAppId)"
        \t"name"\t\t"Microsoft Flight Simulator 2024"
        \t"installdir"\t\t"MSFS2024"
        \t"StateFlags"\t\t"4"
        }
        """
        try appManifest.write(
            to: steamappsDir.appendingPathComponent("appmanifest_\(MSFS2024.steamAppId).acf"),
            atomically: true,
            encoding: .utf8
        )

        let includeNotProton = scenario != .notProtonMissing
        let sharedRunnerCX = runnersDir.appendingPathComponent("\(runnerFolderName)/CrossOver", isDirectory: true)

        // 2. NotProton 1.3.1 + CrossOver Preview 41428 runner + Athena hook (unless testing NotProton Missing)
        if includeNotProton {
            try fm.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: compatToolsDir.appendingPathComponent(compatToolName, isDirectory: true), withIntermediateDirectories: true)
            try fm.createDirectory(at: sharedRunnerCX.appendingPathComponent("bin", isDirectory: true), withIntermediateDirectories: true)
            try fm.createDirectory(at: sharedRunnerCX.appendingPathComponent("lib/aarch64", isDirectory: true), withIntermediateDirectories: true)
            try fm.createDirectory(at: sharedRunnerCX.appendingPathComponent("lib/wine/x86_64-unix", isDirectory: true), withIntermediateDirectories: true)
            try fm.createDirectory(at: sharedRunnerCX.appendingPathComponent("lib/wine/aarch64-unix", isDirectory: true), withIntermediateDirectories: true)
            try fm.createDirectory(at: sharedRunnerCX.appendingPathComponent("lib/wine/aarch64-windows", isDirectory: true), withIntermediateDirectories: true)
            try Data("stub".utf8).write(to: sharedRunnerCX.appendingPathComponent("lib/wine/x86_64-unix/wine"))
            try Data("stub".utf8).write(to: sharedRunnerCX.appendingPathComponent("bin/wineserver-x86"))

            try Data("plugin-host".utf8).write(to: notProtonDir.appendingPathComponent("plugin-host.dylib"))
            try Data("1.3.1\n".utf8).write(to: notProtonDir.appendingPathComponent("dylib.version"))

            // Install Athena runtime hook matching the local build/cache so readiness is green.
            let hookMgr = AthenaHookManager(
                runtimeBuildDirectory: locations.runtimeBuildDirectory,
                fallbackCacheDirectory: locations.payloadCacheDirectory,
                home: sandboxHome
            )
            if !hookMgr.needsSourceDownload {
                _ = try? hookMgr.installOrUpdate()
            } else {
                try Data("stub-hook".utf8).write(to: pluginsDir.appendingPathComponent(AthenaHookManager.dylibName))
            }
        }

        // 3. Steam config.vdf & localconfig.vdf
        let msfsManifest = catalog.manifests.first { $0.id == MSFS2024.gameId }
        let compatToolForMSFS: String? = switch scenario {
        case .msfsCleanNoAddons, .msfsAddonsExternalATC, .msfsLiveFlight:
            compatToolName
        case .msfsNeedsSetup:
            "proton_experimental"
        case .msfsSteamOpen:
            compatToolName
        case .msfsUnpatchedFresh, .notProtonMissing:
            nil
        }
        try writeConfigVDF(at: steamRoot.appendingPathComponent("config/config.vdf"), msfsCompatTool: compatToolForMSFS)

        let launchOptionsForMSFS: String = switch scenario {
        case .msfsCleanNoAddons, .msfsAddonsExternalATC, .msfsLiveFlight:
            msfsManifest.map { SteamConfigManager.minimalLaunchOptions(for: $0, useAthenaHook: true) }
                ?? "NOTPROTON_ATHENA_ENGINE=1 %command%"
        case .msfsUnpatchedFresh, .msfsNeedsSetup, .msfsSteamOpen, .notProtonMissing:
            ""
        }
        try writeLocalConfigVDF(
            at: steamRoot.appendingPathComponent("userdata/\(steamAccountId)/config/localconfig.vdf"),
            launchOptions: launchOptionsForMSFS
        )

        // 4. Patched MSFS runner stack + .env profile
        let isPatched: Bool = switch scenario {
        case .msfsCleanNoAddons, .msfsNeedsSetup, .msfsSteamOpen, .msfsAddonsExternalATC, .msfsLiveFlight:
            true
        case .msfsUnpatchedFresh, .notProtonMissing:
            false
        }
        if isPatched, let msfsManifest {
            let runnerDir = launchersDir.appendingPathComponent("\(MSFS2024.steamAppId)/runner", isDirectory: true)
            try fm.createDirectory(at: runnerDir, withIntermediateDirectories: true)
            try fm.createSymbolicLink(
                at: runnerDir.appendingPathComponent("bin"),
                withDestinationURL: sharedRunnerCX.appendingPathComponent("bin", isDirectory: true)
            )
            try fm.createDirectory(at: runnerDir.appendingPathComponent("lib/aarch64", isDirectory: true), withIntermediateDirectories: true)

            let resolvedPayloads: [FilePayload]
            switch msfsManifest.runnerPayloads(forSharedRunnerName: runnerFolderName) {
            case .supported(_, let payloads):
                resolvedPayloads = payloads
            case .unsupported:
                resolvedPayloads = msfsManifest.payloads
            }

            let installation = InstalledGame(
                steamAppId: MSFS2024.steamAppId,
                name: msfsManifest.title,
                installDirectory: msfsInstallDir,
                compatDataPrefix: msfsPrefix
            )
            for payload in resolvedPayloads {
                guard let dst = RunnerStackStrategy.destinationURL(
                    for: payload,
                    manifest: msfsManifest,
                    installation: installation,
                    notProtonLaunchersDirectory: launchersDir
                ) else { continue }
                try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                let localSrc = locations.runtimeBuildDirectory.appendingPathComponent(payload.source)
                let cachedSrc = locations.payloadCacheDirectory.appendingPathComponent(payload.source)
                if fm.fileExists(atPath: localSrc.path) {
                    try fm.copyItem(at: localSrc, to: dst)
                } else if fm.fileExists(atPath: cachedSrc.path) {
                    try fm.copyItem(at: cachedSrc, to: dst)
                }
            }

            // Write recommended .env profile so patchState == .upToDate
            let hardware = HardwareProfile.current()
            let recommended = HardwarePresetResolver().resolve(for: msfsManifest, hardware: hardware).profile
            let profileStore = ProfileStore(profilesDirectory: AthenaIdentity.profilesDirectory(home: sandboxHome))
            try profileStore.saveProfile(recommended)
            let hookMgr = AthenaHookManager(
                runtimeBuildDirectory: locations.runtimeBuildDirectory,
                fallbackCacheDirectory: locations.payloadCacheDirectory,
                home: sandboxHome
            )
            try? hookMgr.syncGameProfilePluginConf(for: msfsManifest, profile: recommended)
        }

        // 5. UserCfg.opt (omitted in fresh unpatched / NotProton missing scenarios)
        switch scenario {
        case .msfsCleanNoAddons, .msfsNeedsSetup, .msfsSteamOpen:
            try writeUserCfg(at: msfsAppData.appendingPathComponent("UserCfg.opt"), aiTrafficEnabled: true)
        case .msfsAddonsExternalATC, .msfsLiveFlight:
            try writeUserCfg(at: msfsAppData.appendingPathComponent("UserCfg.opt"), aiTrafficEnabled: false)
        case .msfsUnpatchedFresh, .notProtonMissing:
            break
        }

        // 6. Add-ons (SimConnect, FSLTL, BeyondATC + Toolbar, vPilot, Telemetry daemon plist)
        if scenario == .msfsAddonsExternalATC || scenario == .msfsLiveFlight {
            _ = try SimConnectManager().enable(inPrefix: msfsPrefix, allowLAN: false)

            // FSLTL Base Models
            let communityDir = msfsAppData.appendingPathComponent("Packages/Community", isDirectory: true)
            let fsltlDir = communityDir.appendingPathComponent(FSLTLBaseModels.packageFolderName, isDirectory: true)
            try fm.createDirectory(at: fsltlDir, withIntermediateDirectories: true)
            try Data(#"{"package_version":"1.5.2","title":"FSLTL Traffic Base Models"}"#.utf8)
                .write(to: fsltlDir.appendingPathComponent("manifest.json"))
            try Data(#"{"content":[]}"#.utf8).write(to: fsltlDir.appendingPathComponent("layout.json"))
            try Data("<ModelMatchRuleSet/>".utf8).write(to: fsltlDir.appendingPathComponent("FSLTL_Rules.vmr"))

            // BeyondATC + Toolbar
            let batcPrefix = AthenaIdentity.prefixesDirectory(home: sandboxHome).appendingPathComponent("beyondatc", isDirectory: true)
            let batcInstall = batcPrefix.appendingPathComponent("drive_c/BeyondATC", isDirectory: true)
            try fm.createDirectory(at: batcInstall, withIntermediateDirectories: true)
            try Data("stub".utf8).write(to: batcInstall.appendingPathComponent("BeyondATC.exe"))
            try Data("[SimConnect]\nProtocol=IPv4\nAddress=127.0.0.1\nPort=50500\n".utf8)
                .write(to: batcInstall.appendingPathComponent("SimConnect.cfg"))
            try fm.createDirectory(
                at: batcPrefix.appendingPathComponent("drive_c/users/crossover/AppData/Roaming/Microsoft Flight Simulator 2024", isDirectory: true),
                withIntermediateDirectories: true
            )
            let toolbarDir = communityDir.appendingPathComponent(BeyondATC.toolbarFolderName, isDirectory: true)
            try fm.createDirectory(at: toolbarDir, withIntermediateDirectories: true)
            try Data(#"{"package_version":"1.4.0","title":"BeyondATC Toolbar"}"#.utf8)
                .write(to: toolbarDir.appendingPathComponent("manifest.json"))

            // vPilot
            let vpPrefix = AthenaIdentity.prefixesDirectory(home: sandboxHome).appendingPathComponent("vpilot", isDirectory: true)
            let vpDir = vpPrefix.appendingPathComponent("drive_c/users/crossover/AppData/Local/vPilot", isDirectory: true)
            let vpSysWow = vpPrefix.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)
            try fm.createDirectory(at: vpDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: vpSysWow, withIntermediateDirectories: true)
            for name in ["vPilot.exe", "NLog.dll", "NAudio.Wasapi.dll", "SimConnect.dll", "SimConnect.cfg", "vPilotConfig.xml"] {
                try Data("stub".utf8).write(to: vpDir.appendingPathComponent(name))
            }
            try Data("stub".utf8).write(to: vpSysWow.appendingPathComponent("resampledmo.dll"))
            try Data("stub".utf8).write(to: vpSysWow.appendingPathComponent("resampledmo.dll.wine-orig"))
            try Data(#"{"version":"3.8.1","installedAt":"2026-12-13T00:00:00Z"}"#.utf8)
                .write(to: vpPrefix.appendingPathComponent("athena-vpilot.json"))
        }

        if scenario == .msfsLiveFlight {
            let launchAgentsDir = sandboxHome.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            try fm.createDirectory(at: launchAgentsDir, withIntermediateDirectories: true)
            try Data("<plist/>".utf8).write(
                to: launchAgentsDir.appendingPathComponent("\(TelemetryBridgeAgentManager.label).plist")
            )
        }

        // 7. Wire isolated AthenaServices (no real launchctl, no real Steam running guard, no live process leakage)
        let services = buildSandboxedServices(
            scenario: scenario,
            locations: locations,
            catalog: catalog,
            sandboxHome: sandboxHome
        )
        return DevScenarioSession(
            scenario: scenario,
            sandboxHome: sandboxHome,
            services: services,
            startupIssue: startupIssue
        )
    }

    private static func buildSandboxedServices(
        scenario: DevScenario,
        locations: AthenaLocations,
        catalog: GameCatalog,
        sandboxHome: URL
    ) -> AthenaServices {
        let runtimeDir = locations.runtimeBuildDirectory
        let cacheDir = locations.payloadCacheDirectory
        let steamRoot = sandboxHome.appendingPathComponent("Library/Application Support/Steam", isDirectory: true)
        let noOpRunner = SandboxNoOpProcessRunner()

        let runnerStack = RunnerStackStrategy(
            runtimeDirectory: runtimeDir,
            fallbackRuntimeDirectory: cacheDir,
            notProtonLaunchersDirectory: RunnerStackStrategy.defaultNotProtonLaunchersDirectory(home: sandboxHome),
            darwinUserCacheDirectory: RunnerStackStrategy.defaultDarwinUserCacheDirectory(home: sandboxHome),
            isProcessRunning: { _ in false }
        )
        let coordinator = InstallCoordinator(strategies: [
            .declarative: DeclarativeManifestStrategy(
                runtimeDirectory: runtimeDir,
                fallbackRuntimeDirectory: cacheDir
            ),
            .runnerStack: runnerStack,
            .legacyScript: LegacyScriptStrategy(scriptsDirectory: locations.legacyScriptsDirectory),
            .notProtonPlugin: NotProtonPluginStrategy(
                home: sandboxHome,
                runtimeDirectory: runtimeDir,
                fallbackRuntimeDirectory: cacheDir
            ),
        ])
        let hookManager = AthenaHookManager(
            runtimeBuildDirectory: runtimeDir,
            fallbackCacheDirectory: cacheDir,
            home: sandboxHome
        )
        let profileStore = ProfileStore(profilesDirectory: AthenaIdentity.profilesDirectory(home: sandboxHome))
        let payloadRepository = PayloadRepository(localBuildDirectory: runtimeDir, cacheDirectory: cacheDir)
        let appInspector = AppInstallationInspector(home: sandboxHome)
        let engine = AthenaEngine(
            catalog: catalog,
            discovery: SteamLibraryScanner(steamRoots: [steamRoot]),
            profileStore: profileStore,
            coordinator: coordinator,
            hookManager: hookManager
        )

        let simulatedLiveFlight = (scenario == .msfsLiveFlight)
        let msfsService = MSFS2024Service(
            profileStore: profileStore,
            hookManager: hookManager,
            payloadRepository: payloadRepository,
            runnerStack: runnerStack,
            home: sandboxHome,
            vPilot: VPilotManager(
                homeDirectory: sandboxHome,
                processRunner: noOpRunner,
                isVPilotRunning: { false }
            ),
            beyondATC: BeyondATCManager(
                homeDirectory: sandboxHome,
                processRunner: noOpRunner,
                isBeyondATCRunning: { simulatedLiveFlight }
            ),
            telemetryAgent: TelemetryBridgeAgentManager(
                home: sandboxHome,
                runner: noOpRunner,
                isDaemonRunning: { simulatedLiveFlight }
            ),
            cliExecutableProvider: { locations.locateCLIExecutable() },
            repoRootPath: locations.root.path
        )

        let simulatedSteamRunning = (scenario == .msfsSteamOpen)
        return AthenaServices(
            locations: locations,
            engine: engine,
            steamConfig: SteamConfigManager(steamRoot: steamRoot, isSteamRunning: { simulatedSteamRunning }),
            hookManager: hookManager,
            payloadRepository: payloadRepository,
            updateAgent: UpdateAgentManager(home: sandboxHome, runner: noOpRunner),
            runnerStack: runnerStack,
            readinessChecker: SystemReadinessChecker(
                home: sandboxHome,
                runtimeBuildDirectory: runtimeDir,
                fallbackCacheDirectory: cacheDir,
                appInspector: appInspector
            ),
            appInspector: appInspector,
            msfs2024: msfsService,
            home: sandboxHome
        )
    }

    // MARK: - Fixture Writers

    private static func writeConfigVDF(at url: URL, msfsCompatTool: String?) throws {
        let msfsBlock: String
        if let msfsCompatTool {
            msfsBlock = """
            \t\t\t\t\t"\(MSFS2024.steamAppId)"
            \t\t\t\t\t{
            \t\t\t\t\t\t"name"\t\t"\(msfsCompatTool)"
            \t\t\t\t\t\t"config"\t\t""
            \t\t\t\t\t\t"priority"\t\t"250"
            \t\t\t\t\t}
            """
        } else {
            msfsBlock = ""
        }
        let vdf = """
        "InstallConfigStore"
        {
        \t"Software"
        \t{
        \t\t"Valve"
        \t\t{
        \t\t\t"Steam"
        \t\t\t{
        \t\t\t\t"CompatToolMapping"
        \t\t\t\t{
        \(msfsBlock)
        \t\t\t\t}
        \t\t\t}
        \t\t}
        \t}
        }
        """
        try vdf.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func writeLocalConfigVDF(at url: URL, launchOptions: String) throws {
        let escaped = launchOptions.replacingOccurrences(of: "\"", with: "\\\"")
        let vdf = """
        "UserLocalConfigStore"
        {
        \t"Software"
        \t{
        \t\t"Valve"
        \t\t{
        \t\t\t"Steam"
        \t\t\t{
        \t\t\t\t"apps"
        \t\t\t\t{
        \t\t\t\t\t"\(MSFS2024.steamAppId)"
        \t\t\t\t\t{
        \t\t\t\t\t\t"LastPlayed"\t\t"1796700370"
        \t\t\t\t\t\t"LaunchOptions"\t\t"\(escaped)"
        \t\t\t\t\t}
        \t\t\t\t}
        \t\t\t}
        \t\t}
        \t}
        }
        """
        try vdf.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func writeUserCfg(at url: URL, aiTrafficEnabled: Bool) throws {
        let qty = aiTrafficEnabled ? 2 : -1
        let cfg = """
        Version 66
        {Video
        \tResolution 1512 866
        }
        {Graphics
        \tVersion 2.1.0
        \tPreset High
        \t{Traffic
        \t\tAircraftTrafficQuantity \(qty)
        \t\tParkedAircraftQuantity \(qty)
        \t}
        }
        """
        try cfg.write(to: url, atomically: true, encoding: .utf8)
    }
}
#endif
