// AthenaPatchInterface -- Frontend-neutral facade for the Microsoft Flight Simulator 2024 helpers.
// Sequences UserCfg.opt, SimConnect.xml, the .env profile, the NotProton plugin conf, and vPilot so the
// CLI, the SwiftUI client, and third-party tools all get the same behaviour from one call.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Constants identifying Microsoft Flight Simulator 2024 across the library.
public enum MSFS2024 {
    /// Steam AppID of Microsoft Flight Simulator 2024.
    public static let steamAppId: UInt32 = 2537590
    /// `GameManifest.id` of the shipped manifest (`games/msfs-2024.json`).
    public static let gameId = "msfs-2024"
}

/// Which set of in-process diagnostics the MSFS 2024 `.env` profile carries.
public enum MSFSFlightMode: String, Codable, Equatable, Sendable, CaseIterable {
    /// No HUD and no per-second counters. The mode to fly in.
    case clean
    /// Metal HUD plus MoltenVK barrier and page-fault counters written to the Wine log.
    case diagnostic

    /// Profile keys that are set to `"1"` in diagnostic mode and removed in clean mode.
    public static let diagnosticKeys = ["MTL_HUD_ENABLED", "HB_MVK_BARRIERSTAT", "HB_FAULTSTAT"]

    /// The mode a saved profile is in: diagnostic as soon as any diagnostic key is switched on.
    public static func current(in profile: GameProfile) -> MSFSFlightMode {
        diagnosticKeys.contains { profile.values[$0] == "1" } ? .diagnostic : .clean
    }
}

/// Which Direct3D 12 graphics translation backend MSFS 2024 runs on.
public enum MSFSGraphicsBackend: String, Codable, Equatable, Sendable, CaseIterable, Identifiable {
    /// Patched vkd3d-proton 3.0.1 + MoltenVK 1.4.2 stack (works on CrossOver Preview 41303 & 41428).
    case vkd3dMoltenVK
    /// Native ARM64EC D3DMetal 4.0b4 + MetalFX 4 Temporal & Frame Interpolation (requires CrossOver Preview 41428+).
    case d3dMetalFX

    public var id: String { rawValue }

    /// DLL overrides used when D3DMetal handles D3D12/D3D11/DXGI natively (keeps Steam overlay disabled).
    public static let d3dMetalOverrides = "gameoverlayrenderer64,gameoverlayrenderer=d"
    /// Default DLL overrides for the patched vkd3d-proton + DXVK stack.
    public static let vkd3dDefaultOverrides =
        "d3d12,d3d12core,dxgi,d3d11,d3d10core=n,b;gameoverlayrenderer64,gameoverlayrenderer=d"

    /// What D3DMetal 4 + MetalFX sets in the `.env` profile when the manifest declares no
    /// `runnerStack.d3dMetalEnv`. An empty value: the key is not set.
    static let builtInD3DMetalEnv: [String: String] = [
        "CX_GRAPHICS_BACKEND": "d3dmetal",
        "D3DM_ENABLE_METALFX": "1",
        "WINEDLLOVERRIDES": d3dMetalOverrides,
        "DXVK_RELAX_FEATURES": "",
    ]
    /// What vkd3d-proton + MoltenVK sets for a key neither the recommended profile nor the manifest's
    /// `defaultEnv` has a value for.
    static let builtInVkd3dEnv: [String: String] = [
        "CX_GRAPHICS_BACKEND": "wined3d",
        "DXVK_RELAX_FEATURES": "1",
        "WINEDLLOVERRIDES": vkd3dDefaultOverrides,
    ]

    public static func current(in profile: GameProfile) -> MSFSGraphicsBackend {
        RunnerStackConfig.selectsD3DMetal(profile.values) ? .d3dMetalFX : .vkd3dMoltenVK
    }

    /// The `WINEDLLOVERRIDES` of a profile after a backend switch: `target`, the new backend's own,
    /// and after it the entries of `current` that are the user's. An entry (`a,b=n,b`, entries
    /// separated by `;`) is the user's when it names no DLL that `standards`, each backend's own
    /// value, or `target` names; an entry that does is dropped, as it would set one of the DLLs the
    /// switch is about.
    public static func mergingDLLOverrides(current: String?, standards: [String], target: String) -> String {
        func entries(_ value: String) -> [String] {
            value.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        func dllNames(_ entry: String) -> [String] {
            let list = entry.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            return list.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                .filter { !$0.isEmpty }
        }
        let managed = Set((standards + [target]).flatMap(entries).flatMap(dllNames))
        let usersOwn = entries(current ?? "").filter { entry in
            let names = dllNames(entry)
            return !names.isEmpty && managed.isDisjoint(with: names)
        }
        return ([target] + usersOwn).filter { !$0.isEmpty }.joined(separator: ";")
    }
}

/// What VATSIM Mode changed when it was switched on, so switching it off can undo exactly that.
///
/// Stored as JSON under Application Support so the CLI, the app, and any other tool built on the
/// library share one record (it used to live in the GUI's `UserDefaults`, invisible to everything else).
public struct MSFSVATSIMModeRecord: Codable, Equatable, Sendable {
    /// `AircraftTrafficQuantity` before VATSIM Mode turned simulated traffic off, if it was on.
    public var savedAirTrafficQuantity: Int?
    /// `ParkedAircraftQuantity` before VATSIM Mode turned simulated traffic off, if it was on.
    public var savedParkedAircraftQuantity: Int?
    /// `true` when VATSIM Mode itself switched SimConnect TCP on, so switching the mode off should
    /// switch it back off. `false` when the user had already enabled SimConnect independently.
    public var enabledSimConnect: Bool

    public init(
        savedAirTrafficQuantity: Int? = nil,
        savedParkedAircraftQuantity: Int? = nil,
        enabledSimConnect: Bool = false
    ) {
        self.savedAirTrafficQuantity = savedAirTrafficQuantity
        self.savedParkedAircraftQuantity = savedParkedAircraftQuantity
        self.enabledSimConnect = enabledSimConnect
    }
}

/// Outcome of switching VATSIM Mode on or off.
public struct MSFSVATSIMModeChange: Equatable, Sendable {
    /// The mode that was requested.
    public let isEnabled: Bool
    public let userCfg: MSFSUserCfgState
    public let simConnect: SimConnectState
    /// Whether this call changed `SimConnect.xml` (enabled it, or restored the user's original).
    public let changedSimConnect: Bool
}

/// Windows (`C:\...`) and native macOS paths to MSFS 2024's Roaming folder inside its Wine bottle,
/// used to configure SimBrief Downloader so flight plans load directly into MSFS's internal EFB.
public struct MSFSSimBriefPaths: Equatable, Sendable {
    public let windowsPath: String
    public let macOSPath: String
    public let exists: Bool

    public init(windowsPath: String, macOSPath: String, exists: Bool) {
        self.windowsPath = windowsPath
        self.macOSPath = macOSPath
        self.exists = exists
    }
}

/// One snapshot of everything the Supported Add-ons panel shows (SimConnect, AI traffic, FSLTL, BeyondATC, vPilot, Telemetry Bridge).
public struct MSFSATCStatus: Equatable, Sendable {
    public let vPilot: VPilotState
    public let beyondATC: BeyondATCState
    public let fsltl: FSLTLBaseState
    public let telemetry: TelemetryBridgeState
    public let telemetryDaemon: TelemetryBridgeAgentStatus
    public let simConnect: SimConnectState
    public let userCfg: MSFSUserCfgState
    /// Whether something is accepting TCP connections on the SimConnect port right now (MSFS is running).
    public let isSimConnectListening: Bool

    /// External ATC / VATSIM Mode counts as active only when SimConnect TCP is on locally and
    /// MSFS built-in simulated traffic has actually been turned off in `UserCfg.opt`.
    /// Derived from the files on disk, so it defaults to off on fresh installs and stays accurate if edited by hand.
    public var isVATSIMModeActive: Bool {
        simConnect.localEnabled && userCfg.exists && !userCfg.simulatedAirTrafficEnabled
    }

    public init(
        vPilot: VPilotState,
        beyondATC: BeyondATCState = BeyondATCState(isInstalled: false),
        fsltl: FSLTLBaseState = FSLTLBaseState(isInstalled: false),
        telemetry: TelemetryBridgeState = TelemetryBridgeState(),
        telemetryDaemon: TelemetryBridgeAgentStatus = TelemetryBridgeAgentStatus(),
        simConnect: SimConnectState,
        userCfg: MSFSUserCfgState,
        isSimConnectListening: Bool
    ) {
        self.vPilot = vPilot
        self.beyondATC = beyondATC
        self.fsltl = fsltl
        self.telemetry = telemetry
        self.telemetryDaemon = telemetryDaemon
        self.simConnect = simConnect
        self.userCfg = userCfg
        self.isSimConnectListening = isSimConnectListening
    }

    /// This status with only its volatile fields replaced by `live`. Everything read from disk
    /// (settings files, install state) is kept, so a slow liveness poll that started before a
    /// newer status was stored cannot put older file state back.
    public func applying(_ live: MSFSATCLiveState) -> MSFSATCStatus {
        MSFSATCStatus(
            vPilot: VPilotState(
                isInstalled: vPilot.isInstalled,
                installedVersion: vPilot.installedVersion,
                hasExtractedCosturaDLLs: vPilot.hasExtractedCosturaDLLs,
                hasResamplerProxy: vPilot.hasResamplerProxy,
                hasSimConnectDLL: vPilot.hasSimConnectDLL,
                hasSimConnectCfg: vPilot.hasSimConnectCfg,
                hasUserConfig: vPilot.hasUserConfig,
                runnerAvailable: vPilot.runnerAvailable,
                runnerName: vPilot.runnerName,
                isRunning: vPilot.isInstalled && live.isVPilotRunning,
                prefixPath: vPilot.prefixPath,
                vPilotDirectoryPath: vPilot.vPilotDirectoryPath,
                configFilePath: vPilot.configFilePath
            ),
            beyondATC: BeyondATCState(
                isInstalled: beyondATC.isInstalled,
                hasSimConnectCfg: beyondATC.hasSimConnectCfg,
                hasMSFSAppDataLink: beyondATC.hasMSFSAppDataLink,
                hasToolbarInstalled: beyondATC.hasToolbarInstalled,
                toolbarVersion: beyondATC.toolbarVersion,
                runnerAvailable: beyondATC.runnerAvailable,
                runnerName: beyondATC.runnerName,
                isRunning: beyondATC.isInstalled && live.isBeyondATCRunning,
                prefixPath: beyondATC.prefixPath,
                installDirectoryPath: beyondATC.installDirectoryPath,
                toolbarDirectoryPath: beyondATC.toolbarDirectoryPath
            ),
            fsltl: fsltl,
            telemetry: telemetry,
            telemetryDaemon: live.telemetryDaemon,
            simConnect: simConnect,
            userCfg: userCfg,
            isSimConnectListening: live.isSimConnectListening
        )
    }
}

/// The parts of `MSFSATCStatus` that change without any file changing: which companion processes
/// are running, whether the background daemon is alive, and whether MSFS is listening on SimConnect.
public struct MSFSATCLiveState: Equatable, Sendable {
    public let isVPilotRunning: Bool
    public let isBeyondATCRunning: Bool
    public let telemetryDaemon: TelemetryBridgeAgentStatus
    public let isSimConnectListening: Bool

    public init(
        isVPilotRunning: Bool,
        isBeyondATCRunning: Bool,
        telemetryDaemon: TelemetryBridgeAgentStatus,
        isSimConnectListening: Bool
    ) {
        self.isVPilotRunning = isVPilotRunning
        self.isBeyondATCRunning = isBeyondATCRunning
        self.telemetryDaemon = telemetryDaemon
        self.isSimConnectListening = isSimConnectListening
    }
}

public enum MSFS2024Error: Error, Equatable, Sendable, LocalizedError {
    /// Steam has not created the game's Wine prefix yet, so there are no settings files to manage.
    case winePrefixNotFound(gameTitle: String)
    /// The `athena-patch` CLI executable could not be located to register the background daemon.
    case cliExecutableNotFound
    /// MSFS has not written `UserCfg.opt` yet, so there is no simulated traffic to switch off.
    case userCfgNotFound(gameTitle: String)
    /// SimConnect TCP cannot be switched off while the background Telemetry Bridge daemon depends on it.
    case simConnectRequiredByTelemetryDaemon

    public var errorDescription: String? {
        switch self {
        case .winePrefixNotFound(let title):
            return "Wine prefix not found for \(title). Launch it once from Steam first."
        case .cliExecutableNotFound:
            return "Could not locate the athena-patch CLI executable to register the background Telemetry Bridge daemon. Build with `swift build` or install Athena Patch Client."
        case .userCfgNotFound(let title):
            return "\(title) has not created UserCfg.opt yet. Launch it once, then switch External ATC Mode on."
        case .simConnectRequiredByTelemetryDaemon:
            return "The background Telemetry Bridge daemon needs SimConnect TCP. Disable the daemon first, then switch SimConnect off."
        }
    }
}

/// Everything Athena Patch can do for Microsoft Flight Simulator 2024 beyond installing the fix.
///
/// Methods take the `LibraryEntry` returned by `AthenaEngine.loadLibrary`. Get an instance from
/// `AthenaServices.msfs2024`:
///
/// ```swift
/// let athena = try AthenaServices.live()
/// let library = try await athena.engine.loadLibrary(includeUnowned: false)
/// if let msfs = library.first(where: { $0.id == MSFS2024.gameId }) {
///     try athena.msfs2024.setVATSIMMode(enabled: true, for: msfs)
/// }
/// ```
///
/// Calls that read or write files are synchronous and should run off the main thread in a GUI.
public struct MSFS2024Service: Sendable {
    public let runnerStack: RunnerStackStrategy
    public let userCfg: MSFSUserCfgManager
    public let simConnect: SimConnectManager
    public let vPilot: VPilotManager
    public let beyondATC: BeyondATCManager
    public let fsltl: FSLTLManager
    public let telemetryBridge: TelemetryBridgeManager
    public let telemetryAgent: TelemetryBridgeAgentManager
    /// File holding the `MSFSVATSIMModeRecord` while VATSIM Mode is on.
    public let vatsimRecordURL: URL

    private let profileStore: ProfileStoring
    private let hookManager: AthenaHookManager
    private let payloadRepository: PayloadRepository
    private let notProtonLaunchersDirectory: URL
    private let cliExecutableProvider: (@Sendable () -> URL?)?
    private let repoRootPath: String?
    private let fs: FileSystemProtocol

    public init(
        profileStore: ProfileStoring,
        hookManager: AthenaHookManager,
        payloadRepository: PayloadRepository,
        runnerStack: RunnerStackStrategy,
        home: URL = AthenaIdentity.homeDirectory(),
        userCfg: MSFSUserCfgManager? = nil,
        simConnect: SimConnectManager? = nil,
        vPilot: VPilotManager? = nil,
        beyondATC: BeyondATCManager? = nil,
        fsltl: FSLTLManager? = nil,
        telemetryBridge: TelemetryBridgeManager? = nil,
        telemetryAgent: TelemetryBridgeAgentManager? = nil,
        cliExecutableProvider: (@Sendable () -> URL?)? = nil,
        repoRootPath: String? = nil,
        fs: FileSystemProtocol = LocalFileSystem()
    ) {
        self.profileStore = profileStore
        self.hookManager = hookManager
        self.payloadRepository = payloadRepository
        self.runnerStack = runnerStack
        let resolvedUserCfg = userCfg ?? MSFSUserCfgManager(fs: fs)
        let resolvedSimConnect = simConnect ?? SimConnectManager(fs: fs)
        // One resolver, so every add-on agrees on where MSFS keeps its Community folder.
        let communityPackages = MSFSCommunityPackages(fs: fs, simConnectManager: resolvedSimConnect, userCfg: resolvedUserCfg)
        let resolvedFSLTL = fsltl ?? FSLTLManager(fs: fs, communityPackages: communityPackages)
        self.userCfg = resolvedUserCfg
        self.simConnect = resolvedSimConnect
        self.vPilot = vPilot ?? VPilotManager(homeDirectory: home, fs: fs, simConnectManager: resolvedSimConnect)
        self.beyondATC = beyondATC ?? BeyondATCManager(homeDirectory: home, fs: fs, simConnectManager: resolvedSimConnect, communityPackages: communityPackages)
        self.fsltl = resolvedFSLTL
        let telemetryConfigURL = AthenaIdentity.stateDirectory(home: home)
            .appendingPathComponent("msfs2024-telemetry.json")
        self.telemetryBridge = telemetryBridge ?? TelemetryBridgeManager(fs: fs, configURL: telemetryConfigURL)
        self.telemetryAgent = telemetryAgent ?? TelemetryBridgeAgentManager(home: home, fs: fs)
        self.cliExecutableProvider = cliExecutableProvider
        self.repoRootPath = repoRootPath
        self.vatsimRecordURL = AthenaIdentity.stateDirectory(home: home)
            .appendingPathComponent("msfs2024-vatsim-mode.json")
        self.notProtonLaunchersDirectory = RunnerStackStrategy.defaultNotProtonLaunchersDirectory(home: home)
        self.fs = fs
    }

    // MARK: - Runner stack and graphics settings

    /// Deployed-versus-pinned state of the MoltenVK / Wine runner stack. Checks whether the game is running.
    public func runnerStackInspection(for entry: LibraryEntry) -> RunnerStackInspection {
        runnerStack.inspect(manifest: entry.manifest, installation: entry.installation)
    }

    /// Current `UserCfg.opt` settings, or a state with `exists == false` before the game's first launch.
    public func userCfgState(for entry: LibraryEntry) -> MSFSUserCfgState {
        guard let prefix = entry.installation?.compatDataPrefix else {
            return MSFSUserCfgState(exists: false, filePath: "", hasBackup: false)
        }
        return userCfg.inspect(prefix: prefix)
    }

    /// Rewrites the graphics keys of `UserCfg.opt` to a curated preset. The original is kept as
    /// `UserCfg.opt.athena-backup` the first time anything is changed.
    @discardableResult
    public func applyGraphicsPreset(_ preset: MSFSGraphicsPreset, for entry: LibraryEntry) throws -> MSFSUserCfgState {
        try userCfg.applyPreset(preset, inPrefix: try prefix(for: entry))
    }

    /// Puts back the `UserCfg.opt` that was saved before Athena Patch first changed it.
    @discardableResult
    public func restoreUserCfgBackup(for entry: LibraryEntry) throws -> MSFSUserCfgState {
        try userCfg.restoreBackup(inPrefix: try prefix(for: entry))
    }

    /// Switches simulated AI and parked aircraft on or off without touching any other setting.
    @discardableResult
    public func setSimulatedAirTraffic(enabled: Bool, for entry: LibraryEntry) throws -> MSFSUserCfgState {
        try userCfg.setSimulatedAirTraffic(enabled: enabled, inPrefix: try prefix(for: entry))
    }

    /// Updates MSFS 2024's upscaling (`AntiAliasing`, `DLSSMode`) and `FrameGeneration` (`DLSSG` / `NONE`)
    /// in `UserCfg.opt` before launching so Frame Generation initializes cleanly on a cold boot.
    @discardableResult
    public func setUpscaling(
        antiAliasing: String? = nil,
        dlssMode: String? = nil,
        frameGeneration: String? = nil,
        for entry: LibraryEntry
    ) throws -> MSFSUserCfgState {
        try userCfg.setUpscaling(
            antiAliasing: antiAliasing,
            dlssMode: dlssMode,
            frameGeneration: frameGeneration,
            inPrefix: try prefix(for: entry)
        )
    }

    /// Sets `UserCfg.opt` back to TAA and Frame Generation off where it asks for DLSS or DLSS Frame
    /// Generation, which only the D3DMetal 4 + MetalFX backend provides. Called after a switch to
    /// vkd3d-proton + MoltenVK.
    ///
    /// - Returns: The state as written, or `nil` when there was nothing to change (no `UserCfg.opt`
    ///   yet, or neither setting in use).
    @discardableResult
    public func resetD3DMetalOnlyUpscaling(for entry: LibraryEntry) throws -> MSFSUserCfgState? {
        let state = userCfgState(for: entry)
        let usesDLSS = state.antiAliasing?.uppercased() == "DLSS"
        let usesDLSSG = state.isDLSSFrameGenEnabled
        guard state.exists, usesDLSS || usesDLSSG else { return nil }
        return try setUpscaling(
            antiAliasing: usesDLSS ? "TAA" : nil,
            frameGeneration: usesDLSSG ? "NONE" : nil,
            for: entry
        )
    }

    // MARK: - Graphics backend & flight mode (.env profile)

    /// The graphics backend of the saved profile, or of the recommended profile when none is saved yet.
    public func graphicsBackend(for entry: LibraryEntry) -> MSFSGraphicsBackend {
        MSFSGraphicsBackend.current(in: entry.activeProfile ?? entry.recommendedProfile.profile)
    }

    /// Switches MSFS 2024 between the patched vkd3d-proton + MoltenVK stack and native D3DMetal 4 + MetalFX 4
    /// (CrossOver Preview 41428+), updating both `2537590.env` and `athena-2537590.conf`.
    @discardableResult
    public func setGraphicsBackend(_ backend: MSFSGraphicsBackend, for entry: LibraryEntry) throws -> GameProfile {
        guard let appId = entry.manifest.steamAppId else {
            throw AthenaServicesError.missingSteamAppId(gameId: entry.id)
        }
        var profile = try profileStore.loadProfile(for: appId) ?? entry.recommendedProfile.profile

        // What each backend sets. D3DMetal: the manifest's `d3dMetalEnv`. vkd3d: for each of those keys
        // the recommended profile's value, else the manifest's default, else the built-in one.
        let declared = entry.manifest.runnerStack?.d3dMetalEnv ?? [:]
        let d3dMetal = declared.isEmpty ? MSFSGraphicsBackend.builtInD3DMetalEnv : declared
        let vkd3dKeys = Set(d3dMetal.keys)
            .union(MSFSGraphicsBackend.builtInD3DMetalEnv.keys)
            .union(MSFSGraphicsBackend.builtInVkd3dEnv.keys)
        var vkd3d: [String: String] = [:]
        for key in vkd3dKeys {
            vkd3d[key] = entry.recommendedProfile.profile.values[key]
                ?? entry.manifest.defaultEnv[key]
                ?? MSFSGraphicsBackend.builtInVkd3dEnv[key]
        }

        let target = backend == .d3dMetalFX ? d3dMetal : vkd3d
        let overridesKey = "WINEDLLOVERRIDES"
        for key in backend == .d3dMetalFX ? Set(d3dMetal.keys) : vkd3dKeys {
            var value = target[key] ?? ""
            if key == overridesKey {
                // The backend's own overrides replace the other backend's; what the user added stays.
                value = MSFSGraphicsBackend.mergingDLLOverrides(
                    current: profile.values[key],
                    standards: [d3dMetal[key], vkd3d[key]].compactMap { $0 },
                    target: value
                )
            }
            if value.isEmpty {
                profile.values.removeValue(forKey: key)
            } else {
                profile.values[key] = value
            }
        }
        try profileStore.saveProfile(profile, headerComment: nil)
        try hookManager.syncGameProfilePluginConf(for: entry.manifest, profile: profile)
        return profile
    }

    /// The flight mode of the saved profile, or of the recommended profile when none is saved yet.
    public func flightMode(for entry: LibraryEntry) -> MSFSFlightMode {
        MSFSFlightMode.current(in: entry.activeProfile ?? entry.recommendedProfile.profile)
    }

    /// Switches the diagnostic HUD and counters on or off in the game's `.env` profile, and
    /// regenerates the NotProton plugin conf so the change applies on the next launch.
    ///
    /// - Returns: The profile as saved.
    @discardableResult
    public func setFlightMode(_ mode: MSFSFlightMode, for entry: LibraryEntry) throws -> GameProfile {
        guard let appId = entry.manifest.steamAppId else {
            throw AthenaServicesError.missingSteamAppId(gameId: entry.id)
        }
        var profile = try profileStore.loadProfile(for: appId) ?? entry.recommendedProfile.profile
        switch mode {
        case .diagnostic:
            for key in MSFSFlightMode.diagnosticKeys {
                profile.values[key] = "1"
            }
        case .clean:
            for key in MSFSFlightMode.diagnosticKeys {
                profile.values.removeValue(forKey: key)
            }
            // Keep MoltenVK at errors-only so the Wine log stays small on long flights.
            profile.values["MVK_CONFIG_LOG_LEVEL"] = "1"
        }
        try profileStore.saveProfile(profile, headerComment: nil)
        try hookManager.syncGameProfilePluginConf(for: entry.manifest, profile: profile)
        return profile
    }

    // MARK: - Wine log

    /// Where NotProton writes the game's Wine log.
    public func wineLogURL(for entry: LibraryEntry) -> URL {
        MSFSLogAnalyzer.defaultLogURL(
            appId: entry.manifest.steamAppId ?? MSFS2024.steamAppId,
            launchersDirectory: notProtonLaunchersDirectory
        )
    }

    /// Frame-rate, memory, and fault summary of the latest Wine log, or `nil` when there is no log yet.
    public func analyzeWineLog(for entry: LibraryEntry) -> MSFSLogSummary? {
        MSFSLogAnalyzer.analyze(at: wineLogURL(for: entry), fs: fs)
    }

    // MARK: - SimConnect

    /// Current `SimConnect.xml` state, or a state with `exists == false` before the game's first launch.
    public func simConnectState(for entry: LibraryEntry) -> SimConnectState {
        guard let prefix = entry.installation?.compatDataPrefix else {
            return SimConnectState(exists: false)
        }
        return simConnect.inspect(prefix: prefix)
    }

    /// Switches SimConnect TCP on (`127.0.0.1`, plus all interfaces when `allowLAN` is set) or off.
    /// MSFS reads the file at startup, so a running sim needs a restart to pick the change up.
    ///
    /// Switching it off is refused while the background Telemetry Bridge daemon is enabled: the
    /// daemon only wakes when MSFS opens this listener, so it would sit in standby for good.
    @discardableResult
    public func setSimConnect(enabled: Bool, allowLAN: Bool = false, for entry: LibraryEntry) throws -> SimConnectState {
        let prefix = try prefix(for: entry)
        if !enabled && telemetryAgent.isEnabled {
            throw MSFS2024Error.simConnectRequiredByTelemetryDaemon
        }
        return enabled
            ? try simConnect.enable(inPrefix: prefix, allowLAN: allowLAN)
            : try simConnect.disable(inPrefix: prefix)
    }

    // MARK: - SimBrief Flight Plan Paths

    /// Resolves both the Wine `C:\...` path and the native macOS path to MSFS 2024's Roaming folder
    /// inside the Steam Wine bottle so SimBrief Downloader can export `.pln` flight plans for the internal EFB.
    /// Shares `SimConnectManager.resolveMSFSAppData(inPrefix:)` so SimBrief and SimConnect always agree.
    public func simBriefExportPaths(for entry: LibraryEntry) -> MSFSSimBriefPaths? {
        guard let prefix = entry.installation?.compatDataPrefix else {
            return nil
        }
        let resolved = simConnect.resolveMSFSAppData(inPrefix: prefix)
        let windowsPath = "C:\\users\\\(resolved.username)\\AppData\\Roaming\\Microsoft Flight Simulator 2024"
        return MSFSSimBriefPaths(
            windowsPath: windowsPath,
            macOSPath: resolved.url.path,
            exists: resolved.exists
        )
    }

    // MARK: - ATC status

    /// Inspects vPilot, BeyondATC, FSLTL, SimConnect, and `UserCfg.opt`, and probes the SimConnect port.
    /// The probe can block for a short timeout, so call this off the main thread.
    public func atcStatus(for entry: LibraryEntry) -> MSFSATCStatus {
        let msfsPrefix = entry.installation?.compatDataPrefix
        let simConnectState = simConnectState(for: entry)
        return MSFSATCStatus(
            vPilot: vPilot.inspect(),
            beyondATC: beyondATC.inspect(msfsPrefix: msfsPrefix),
            fsltl: fsltl.inspect(msfsPrefix: msfsPrefix),
            telemetry: telemetryBridge.inspect(),
            telemetryDaemon: telemetryAgent.status(),
            simConnect: simConnectState,
            userCfg: userCfgState(for: entry),
            isSimConnectListening: SimConnectManager.probeListening(port: simConnectState.port)
        )
    }

    /// Lightweight liveness poll refreshing only volatile runtime states (running companion processes,
    /// background daemon liveness, and SimConnect TCP reachability) without re-parsing `UserCfg.opt`
    /// or scanning FSLTL/runner directories on every tick.
    public func pollLiveATCStatus(updating current: MSFSATCStatus) -> MSFSATCStatus {
        current.applying(liveATCState(for: current))
    }

    /// Reads only the volatile runtime state. `current` says which companions are installed and
    /// which port to probe, so nothing that is not installed costs a `pgrep`. Merge the result with
    /// `MSFSATCStatus.applying(_:)` into the status held *after* this returns, not into `current`.
    public func liveATCState(for current: MSFSATCStatus) -> MSFSATCLiveState {
        MSFSATCLiveState(
            isVPilotRunning: current.vPilot.isInstalled ? vPilot.checkRunning() : false,
            isBeyondATCRunning: current.beyondATC.isInstalled ? beyondATC.checkRunning() : false,
            telemetryDaemon: telemetryAgent.status(),
            isSimConnectListening: current.simConnect.localEnabled
                ? SimConnectManager.probeListening(port: current.simConnect.port)
                : false
        )
    }

    // MARK: - VATSIM Mode

    /// The undo record written when VATSIM Mode was switched on, or `nil` when it is off.
    public func vatsimModeRecord() -> MSFSVATSIMModeRecord? {
        guard fs.fileExists(at: vatsimRecordURL), let data = try? fs.readData(at: vatsimRecordURL) else {
            return nil
        }
        return try? JSONDecoder().decode(MSFSVATSIMModeRecord.self, from: data)
    }

    /// Saves an undo record. Public so a frontend can carry over state it kept elsewhere before
    /// this record existed. Normal callers never need it.
    public func saveVATSIMModeRecord(_ record: MSFSVATSIMModeRecord) throws {
        try fs.createDirectory(at: vatsimRecordURL.deletingLastPathComponent())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try fs.writeDataAtomically(try encoder.encode(record), to: vatsimRecordURL)
    }

    /// Prepares MSFS 2024 for online ATC in one step, or undoes exactly what that step changed.
    ///
    /// Switching on turns simulated air and parked traffic off (it would collide with live network
    /// traffic) and makes sure SimConnect TCP is on. Switching off restores the previous traffic
    /// quantities, and turns SimConnect back off only if VATSIM Mode was what turned it on.
    /// Switching on twice is safe: the original values recorded the first time are kept.
    @discardableResult
    public func setVATSIMMode(enabled: Bool, for entry: LibraryEntry) throws -> MSFSVATSIMModeChange {
        let prefix = try prefix(for: entry)
        return enabled
            ? try enableVATSIMMode(prefix: prefix, gameTitle: entry.manifest.title)
            : try disableVATSIMMode(prefix: prefix)
    }

    private func enableVATSIMMode(prefix: URL, gameTitle: String) throws -> MSFSVATSIMModeChange {
        var cfgState = userCfg.inspect(prefix: prefix)
        // `isVATSIMModeActive` needs UserCfg.opt, so without it this would change SimConnect and
        // save an undo record while every frontend kept reporting the mode as off.
        guard cfgState.exists else {
            throw MSFS2024Error.userCfgNotFound(gameTitle: gameTitle)
        }
        var record = vatsimModeRecord() ?? MSFSVATSIMModeRecord()

        // Only record quantities that are "on" (>= 0), so a second call cannot overwrite the
        // user's real values with the -1 this mode wrote the first time.
        if let air = cfgState.airTrafficQuantity, air >= 0 {
            record.savedAirTrafficQuantity = air
        }
        if let parked = cfgState.parkedAircraftQuantity, parked >= 0 {
            record.savedParkedAircraftQuantity = parked
        }

        var simConnectState = simConnect.inspect(prefix: prefix)
        let needsSimConnect = !simConnectState.localEnabled
        // Stays true across repeat calls once this mode has been the one to enable SimConnect.
        record.enabledSimConnect = record.enabledSimConnect || needsSimConnect

        // Persist the undo record before changing anything, so a failure part-way through is still reversible.
        try saveVATSIMModeRecord(record)

        cfgState = try userCfg.setSimulatedAirTraffic(enabled: false, inPrefix: prefix)
        if needsSimConnect {
            simConnectState = try simConnect.enable(inPrefix: prefix, allowLAN: simConnectState.lanEnabled)
        }
        return MSFSVATSIMModeChange(
            isEnabled: true,
            userCfg: cfgState,
            simConnect: simConnectState,
            changedSimConnect: needsSimConnect
        )
    }

    private func disableVATSIMMode(prefix: URL) throws -> MSFSVATSIMModeChange {
        let record = vatsimModeRecord() ?? MSFSVATSIMModeRecord()

        var simConnectState = simConnect.inspect(prefix: prefix)
        // The background Telemetry Bridge daemon only wakes when MSFS opens SimConnect, so while
        // it is enabled SimConnect stays on even if this mode was what switched it on.
        let restoresSimConnect = record.enabledSimConnect && !telemetryAgent.isEnabled
        if restoresSimConnect {
            simConnectState = try simConnect.disable(inPrefix: prefix)
        }
        var cfgState = userCfg.inspect(prefix: prefix)
        if cfgState.exists {
            cfgState = try userCfg.setTrafficQuantities(
                air: record.savedAirTrafficQuantity ?? 1,
                parked: record.savedParkedAircraftQuantity ?? 1,
                inPrefix: prefix
            )
        }
        if fs.fileExists(at: vatsimRecordURL) {
            try fs.removeItem(at: vatsimRecordURL)
        }
        return MSFSVATSIMModeChange(
            isEnabled: false,
            userCfg: cfgState,
            simConnect: simConnectState,
            changedSimConnect: restoresSimConnect
        )
    }

    // MARK: - vPilot

    /// Installs or repairs vPilot in its own Wine prefix, and makes sure SimConnect TCP is on so
    /// it can reach the sim. Downloads the vPilot installer from its publisher.
    ///
    /// - Parameter progress: Called with a short description as each step starts. May be called from any thread.
    @discardableResult
    public func installVPilot(
        for entry: LibraryEntry,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> VPilotState {
        ensureLocalSimConnect(for: entry)
        return try await vPilot.install(
            msfsPrefix: entry.installation?.compatDataPrefix,
            payloadRepository: payloadRepository,
            progress: progress
        )
    }

    /// Starts vPilot detached from the caller, first making sure SimConnect TCP is on.
    public func launchVPilot(for entry: LibraryEntry) throws {
        ensureLocalSimConnect(for: entry)
        try vPilot.launch(msfsPrefix: entry.installation?.compatDataPrefix, payloadRepository: payloadRepository)
    }

    /// Stops vPilot and its private Wine server. The game's own Wine prefix is not touched.
    public func stopVPilot() async {
        await vPilot.stop()
    }

    // MARK: - FSLTL Traffic Base Models

    /// Installs the latest FSLTL Traffic Base Models natively into MSFS 2024's Community folder.
    ///
    /// Does nothing when the installed package already is the latest release, unless `force` is set;
    /// the result's `outcome` says which happened. Cancelling the calling task stops the download and
    /// leaves any installed package as it was.
    @discardableResult
    public func installFSLTL(
        for entry: LibraryEntry,
        force: Bool = false,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> FSLTLInstallResult {
        try await fsltl.install(msfsPrefix: try prefix(for: entry), force: force, progress: progress)
    }

    /// Removes `fsltl-traffic-base` from MSFS 2024's Community folder.
    @discardableResult
    public func removeFSLTL(for entry: LibraryEntry) throws -> FSLTLBaseState {
        try fsltl.remove(msfsPrefix: try prefix(for: entry))
    }

    // MARK: - BeyondATC

    /// Installs or updates BeyondATC from a user-supplied `BeyondATCInstaller.exe`, ensuring SimConnect TCP is enabled.
    @discardableResult
    public func installBeyondATC(
        fromInstallerURL installerURL: URL,
        for entry: LibraryEntry,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> BeyondATCState {
        ensureLocalSimConnect(for: entry)
        return try await beyondATC.install(
            fromInstallerURL: installerURL,
            msfsPrefix: entry.installation?.compatDataPrefix,
            progress: progress
        )
    }

    /// Installs the BeyondATC in-sim toolbar folder or `.zip` archive into MSFS 2024's Community folder.
    @discardableResult
    public func installBeyondATCToolbar(
        fromURL sourceURL: URL,
        for entry: LibraryEntry
    ) async throws -> BeyondATCState {
        try await beyondATC.installToolbar(fromURL: sourceURL, msfsPrefix: try prefix(for: entry))
    }

    /// Launches BeyondATC detached in its isolated Rosetta 2 Wine prefix, ensuring SimConnect TCP is on.
    public func launchBeyondATC(for entry: LibraryEntry) throws {
        ensureLocalSimConnect(for: entry)
        try beyondATC.launch(msfsPrefix: entry.installation?.compatDataPrefix)
    }

    /// Stops BeyondATC and its private Wine server without touching MSFS 2024's prefix.
    public func stopBeyondATC() async {
        await beyondATC.stop()
    }

    // MARK: - Telemetry & EFB Bridge

    public func telemetryBridgeConfig() -> TelemetryBridgeConfig {
        telemetryBridge.loadConfig()
    }

    @discardableResult
    public func saveTelemetryBridgeConfig(_ config: TelemetryBridgeConfig) throws -> TelemetryBridgeConfig {
        try telemetryBridge.saveConfig(config)
    }

    /// Runs the native macOS SimConnect → Navigraph Simlink + EFB UDP bridge until cancelled,
    /// ensuring local SimConnect TCP is enabled for MSFS 2024.
    ///
    /// When `waitForSimConnect` is `true`, the bridge stays dormant until MSFS opens its SimConnect
    /// TCP listener, then activates for the flight and returns to standby when the sim closes.
    public func runTelemetryBridge(
        for entry: LibraryEntry,
        waitForSimConnect: Bool = false,
        onStateChange: (@Sendable (TelemetryBridgeState) -> Void)? = nil
    ) async throws {
        ensureLocalSimConnect(for: entry)
        let port = simConnectState(for: entry).port
        // The daemon can start before MSFS has ever run (no AppData folder to write SimConnect.xml
        // into yet), so in watch mode the standby loop keeps making sure SimConnect is configured.
        var onStandbyPoll: (@Sendable () -> Void)?
        if waitForSimConnect {
            onStandbyPoll = { [self] in ensureLocalSimConnect(for: entry) }
        }
        try await telemetryBridge.run(
            simConnectPort: port,
            waitForSimConnect: waitForSimConnect,
            onStandbyPoll: onStandbyPoll,
            onStateChange: onStateChange
        )
    }

    /// Current status of the opt-in background Telemetry Bridge `launchd` user agent.
    public func telemetryDaemonStatus() -> TelemetryBridgeAgentStatus {
        telemetryAgent.status()
    }

    /// Installs and starts the opt-in background Telemetry Bridge daemon (`launchd` user agent).
    /// Also ensures SimConnect TCP is enabled in MSFS 2024's `SimConnect.xml`.
    public func enableTelemetryDaemon(
        for entry: LibraryEntry,
        cliExecutable: URL? = nil,
        repoRootPath: String? = nil,
        loadWithLaunchctl: Bool = true
    ) async throws -> FixOperationResult {
        guard let cli = cliExecutable ?? cliExecutableProvider?() else {
            throw MSFS2024Error.cliExecutableNotFound
        }
        ensureLocalSimConnect(for: entry)
        return try await telemetryAgent.enable(
            cliExecutablePath: cli.path,
            repoRootPath: repoRootPath ?? self.repoRootPath,
            loadWithLaunchctl: loadWithLaunchctl
        )
    }

    /// Stops and removes the background Telemetry Bridge `launchd` user agent.
    public func disableTelemetryDaemon(unloadWithLaunchctl: Bool = true) async throws -> FixOperationResult {
        try await telemetryAgent.disable(unloadWithLaunchctl: unloadWithLaunchctl)
    }

    // MARK: - Helpers

    private func prefix(for entry: LibraryEntry) throws -> URL {
        guard let prefix = entry.installation?.compatDataPrefix else {
            throw MSFS2024Error.winePrefixNotFound(gameTitle: entry.manifest.title)
        }
        return prefix
    }

    /// Best effort: vPilot still installs and starts without it, and reports the missing connection itself.
    private func ensureLocalSimConnect(for entry: LibraryEntry) {
        guard let prefix = entry.installation?.compatDataPrefix,
              !simConnect.inspect(prefix: prefix).localEnabled else {
            return
        }
        _ = try? simConnect.enable(inPrefix: prefix, allowLAN: false)
    }
}
