// AthenaPatchInterfaceTests -- MSFS2024Service: the frontend-neutral VATSIM Mode, flight mode, and
// SimConnect use cases that the CLI and the SwiftUI client both call.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

final class MSFS2024ServiceTests: XCTestCase {
    private var tmpDir: URL!
    private var home: URL!
    private var prefix: URL!
    private var userCfgURL: URL!
    private var simConnectXMLURL: URL!
    private var services: AthenaServices!
    private var game: GameManifest!

    private static let sampleUserCfg = """
    Version 66
    {Video
    \tResolution 1512 866
    }
    {Graphics
    \tVersion 2.1.0
    \tPreset High
    \t{Traffic
    \t\tAircraftTrafficQuantity 3
    \t\tParkedAircraftQuantity 2
    \t}
    }
    """

    override func setUpWithError() throws {
        let fm = FileManager.default
        tmpDir = fm.temporaryDirectory.appendingPathComponent("athena-msfs-service-tests-\(UUID().uuidString)", isDirectory: true)
        home = tmpDir.appendingPathComponent("home", isDirectory: true)
        prefix = tmpDir.appendingPathComponent("pfx", isDirectory: true)
        let appData = prefix.appendingPathComponent(
            "drive_c/users/steamuser/AppData/Roaming/Microsoft Flight Simulator 2024",
            isDirectory: true
        )
        try fm.createDirectory(at: appData, withIntermediateDirectories: true)
        let notProton = home.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        try fm.createDirectory(at: notProton, withIntermediateDirectories: true)
        try Data("host".utf8).write(to: notProton.appendingPathComponent("plugin-host.dylib"))
        try Data("1.3.0\n".utf8).write(to: notProton.appendingPathComponent("dylib.version"))
        userCfgURL = MSFSUserCfgManager.userCfgURL(for: prefix)
        simConnectXMLURL = appData.appendingPathComponent("SimConnect.xml")
        try Data(Self.sampleUserCfg.utf8).write(to: userCfgURL)

        game = GameManifest(
            id: MSFS2024.gameId,
            title: "Microsoft Flight Simulator 2024",
            steamAppId: MSFS2024.steamAppId,
            executable: "FlightSimulator2024.exe",
            supportTier: SupportTier.allCases[0],
            graphicsBackend: "DXVK",
            summary: "test",
            strategy: .runnerStack,
            defaultEnv: ["MVK_CONFIG_LOG_LEVEL": "2", "HB_MVK_LENIENT_INTERFACES": "1"]
        )
        services = AthenaServices(
            locations: AthenaLocations(
                root: tmpDir.appendingPathComponent("root", isDirectory: true),
                payloadCacheDirectory: tmpDir.appendingPathComponent("cache", isDirectory: true)
            ),
            catalog: GameCatalog(manifests: [game]),
            home: home
        )
    }

    override func tearDownWithError() throws {
        if let tmpDir {
            try? FileManager.default.removeItem(at: tmpDir)
        }
    }

    private func entry(installed: Bool = true) -> LibraryEntry {
        let hardware = HardwareProfile(
            chipBrand: "Apple M4", chipFamily: .m4, macOSMajor: 15, macOSMinor: 0, logicalCores: 10, memoryGB: 32
        )
        return LibraryEntry(
            manifest: game,
            installation: installed
                ? InstalledGame(
                    steamAppId: MSFS2024.steamAppId,
                    name: game.title,
                    installDirectory: tmpDir,
                    compatDataPrefix: prefix
                )
                : nil,
            fixStatus: installed ? .installed : .unowned,
            activeProfile: nil,
            recommendedProfile: HardwarePresetResolver().resolve(for: game, hardware: hardware)
        )
    }

    // MARK: - VATSIM Mode

    func testVATSIMModeRoundTripRestoresTrafficAndTheSimConnectItEnabled() throws {
        let msfs = services.msfs2024
        XCTAssertNil(msfs.vatsimModeRecord())
        XCTAssertFalse(msfs.atcStatus(for: entry()).isVATSIMModeActive)

        let on = try msfs.setVATSIMMode(enabled: true, for: entry())
        XCTAssertTrue(on.changedSimConnect)
        XCTAssertTrue(on.simConnect.localEnabled)
        XCTAssertFalse(on.userCfg.simulatedAirTrafficEnabled)
        XCTAssertTrue(msfs.atcStatus(for: entry()).isVATSIMModeActive)
        XCTAssertEqual(
            msfs.vatsimModeRecord(),
            MSFSVATSIMModeRecord(savedAirTrafficQuantity: 3, savedParkedAircraftQuantity: 2, enabledSimConnect: true)
        )
        // The record lives under Application Support, where every frontend can read it.
        XCTAssertTrue(msfs.vatsimRecordURL.path.hasPrefix(AthenaIdentity.supportDirectory(home: home).path))

        // Switching on a second time must not overwrite the saved quantities with -1, nor forget
        // that this mode is what enabled SimConnect.
        try msfs.setVATSIMMode(enabled: true, for: entry())
        XCTAssertEqual(
            msfs.vatsimModeRecord(),
            MSFSVATSIMModeRecord(savedAirTrafficQuantity: 3, savedParkedAircraftQuantity: 2, enabledSimConnect: true)
        )

        let off = try msfs.setVATSIMMode(enabled: false, for: entry())
        XCTAssertTrue(off.changedSimConnect)
        XCTAssertFalse(off.simConnect.localEnabled)
        XCTAssertEqual(off.userCfg.airTrafficQuantity, 3)
        XCTAssertEqual(off.userCfg.parkedAircraftQuantity, 2)
        XCTAssertNil(msfs.vatsimModeRecord())
        XCTAssertFalse(FileManager.default.fileExists(atPath: simConnectXMLURL.path))
    }

    func testVATSIMModeLeavesIndependentlyEnabledSimConnectOn() throws {
        let msfs = services.msfs2024
        try msfs.setSimConnect(enabled: true, allowLAN: true, for: entry())

        let on = try msfs.setVATSIMMode(enabled: true, for: entry())
        XCTAssertFalse(on.changedSimConnect)
        XCTAssertEqual(msfs.vatsimModeRecord()?.enabledSimConnect, false)

        let off = try msfs.setVATSIMMode(enabled: false, for: entry())
        XCTAssertFalse(off.changedSimConnect)
        XCTAssertTrue(off.simConnect.localEnabled, "SimConnect the user enabled themselves must survive")
        XCTAssertTrue(off.simConnect.lanEnabled)
        XCTAssertEqual(off.userCfg.airTrafficQuantity, 3)
    }

    func testVATSIMModeDefaultsOffWhenUserCfgDoesNotExistYet() throws {
        let msfs = services.msfs2024
        try FileManager.default.removeItem(at: userCfgURL)
        try msfs.setSimConnect(enabled: true, allowLAN: false, for: entry())

        let status = msfs.atcStatus(for: entry())
        XCTAssertTrue(status.simConnect.localEnabled)
        XCTAssertFalse(status.userCfg.exists)
        XCTAssertFalse(
            status.isVATSIMModeActive,
            "SimConnect enabled alone before MSFS creates UserCfg.opt must not report External ATC Mode as active"
        )
    }

    func testVATSIMModeRefusesToSwitchOnBeforeUserCfgExists() throws {
        let msfs = services.msfs2024
        try FileManager.default.removeItem(at: userCfgURL)

        XCTAssertThrowsError(try msfs.setVATSIMMode(enabled: true, for: entry())) { error in
            XCTAssertEqual(
                error as? MSFS2024Error,
                .userCfgNotFound(gameTitle: "Microsoft Flight Simulator 2024")
            )
        }
        // Nothing may be half-applied: the mode would read as off with no way to undo it in the app.
        XCTAssertNil(msfs.vatsimModeRecord())
        XCTAssertFalse(FileManager.default.fileExists(atPath: simConnectXMLURL.path))
    }

    func testSimConnectStaysOnWhileTheTelemetryDaemonIsEnabled() async throws {
        let msfs = services.msfs2024
        // VATSIM Mode is what switches SimConnect on here, so switching it off would normally undo that.
        let on = try msfs.setVATSIMMode(enabled: true, for: entry())
        XCTAssertTrue(on.changedSimConnect)
        _ = try await msfs.telemetryAgent.enable(
            cliExecutablePath: "/opt/homebrew/bin/athena-patch",
            loadWithLaunchctl: false
        )

        let off = try msfs.setVATSIMMode(enabled: false, for: entry())
        XCTAssertFalse(off.changedSimConnect)
        XCTAssertTrue(off.simConnect.localEnabled, "the daemon only wakes when MSFS opens SimConnect")
        XCTAssertEqual(off.userCfg.airTrafficQuantity, 3)

        XCTAssertThrowsError(try msfs.setSimConnect(enabled: false, for: entry())) { error in
            XCTAssertEqual(error as? MSFS2024Error, .simConnectRequiredByTelemetryDaemon)
        }
        XCTAssertTrue(msfs.simConnectState(for: entry()).localEnabled)

        _ = try await msfs.telemetryAgent.disable(unloadWithLaunchctl: false)
        XCTAssertFalse(try msfs.setSimConnect(enabled: false, for: entry()).localEnabled)
    }

    func testLivePollResultIsMergedIntoNewerStatusWithoutUndoingIt() throws {
        let msfs = services.msfs2024
        let beforeAction = msfs.atcStatus(for: entry())
        XCTAssertFalse(beforeAction.simConnect.localEnabled)

        // A poll starts from the old status, then an action lands before the poll returns.
        let live = MSFSATCLiveState(
            isVPilotRunning: true,
            isBeyondATCRunning: true,
            telemetryDaemon: TelemetryBridgeAgentStatus(isEnabled: true, isRunning: true),
            isSimConnectListening: true
        )
        try msfs.setSimConnect(enabled: true, for: entry())
        try msfs.applyGraphicsPreset(MSFSGraphicsPreset.allCases[0], for: entry())
        let afterAction = msfs.atcStatus(for: entry())

        let merged = afterAction.applying(live)
        XCTAssertEqual(merged.simConnect, afterAction.simConnect, "file state must come from the newer status")
        XCTAssertEqual(merged.userCfg, afterAction.userCfg)
        XCTAssertEqual(merged.fsltl, afterAction.fsltl)
        XCTAssertTrue(merged.isSimConnectListening)
        XCTAssertEqual(merged.telemetryDaemon, live.telemetryDaemon)
        XCTAssertFalse(merged.vPilot.isRunning, "a companion that is not installed cannot be running")
        XCTAssertFalse(merged.beyondATC.isRunning)
    }

    func testOperationsThatNeedThePrefixFailClearlyBeforeFirstLaunch() {
        let msfs = services.msfs2024
        let notInstalled = entry(installed: false)
        XCTAssertThrowsError(try msfs.setVATSIMMode(enabled: true, for: notInstalled)) { error in
            XCTAssertEqual(error as? MSFS2024Error, .winePrefixNotFound(gameTitle: game.title))
        }
        XCTAssertThrowsError(try msfs.applyGraphicsPreset(.low, for: notInstalled))
        // Read-only inspection never throws: it reports "nothing there yet".
        XCTAssertFalse(msfs.userCfgState(for: notInstalled).exists)
        XCTAssertFalse(msfs.simConnectState(for: notInstalled).exists)
        XCTAssertNil(msfs.vatsimModeRecord(), "a failed enable must not leave an undo record behind")
    }

    // MARK: - Flight mode

    func testFlightModeUpdatesProfileAndPluginConfTogether() throws {
        let msfs = services.msfs2024
        XCTAssertEqual(msfs.flightMode(for: entry()), .clean)

        let diagnostic = try msfs.setFlightMode(.diagnostic, for: entry())
        for key in MSFSFlightMode.diagnosticKeys {
            XCTAssertEqual(diagnostic.values[key], "1")
        }
        let saved = try XCTUnwrap(services.engine.profileStore.loadProfile(for: MSFS2024.steamAppId))
        XCTAssertEqual(MSFSFlightMode.current(in: saved), .diagnostic)
        XCTAssertEqual(saved.values["HB_MVK_LENIENT_INTERFACES"], "1", "unrelated profile values are kept")
        let confURL = services.hookManager.installedProfileConfURL(for: MSFS2024.steamAppId)
        XCTAssertTrue(FileManager.default.fileExists(atPath: confURL.path))

        let clean = try msfs.setFlightMode(.clean, for: entry())
        for key in MSFSFlightMode.diagnosticKeys {
            XCTAssertNil(clean.values[key])
        }
        XCTAssertEqual(clean.values["MVK_CONFIG_LOG_LEVEL"], "1")
        XCTAssertEqual(MSFSFlightMode.current(in: clean), .clean)
    }

    // MARK: - Graphics and log

    func testGraphicsPresetAndRestoreGoThroughTheEntry() throws {
        let msfs = services.msfs2024
        let applied = try msfs.applyGraphicsPreset(.low, for: entry())
        XCTAssertEqual(applied.matchedAthenaPreset, .low)
        XCTAssertTrue(applied.hasBackup)

        try msfs.restoreUserCfgBackup(for: entry())
        XCTAssertEqual(try String(contentsOf: userCfgURL, encoding: .utf8), Self.sampleUserCfg)
    }

    func testWineLogIsReadFromTheInjectedHome() throws {
        let msfs = services.msfs2024
        let logURL = msfs.wineLogURL(for: entry())
        XCTAssertTrue(logURL.path.hasPrefix(home.path), "must not read the real user's log in tests")
        XCTAssertNil(msfs.analyzeWineLog(for: entry()))

        try FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("nothing of note\n".utf8).write(to: logURL)
        XCTAssertEqual(msfs.analyzeWineLog(for: entry())?.sourcePath, logURL.path)
    }

    func testSimBriefExportPathsResolveWindowsAndMacOSPaths() throws {
        let msfs = services.msfs2024
        XCTAssertNil(msfs.simBriefExportPaths(for: entry(installed: false)))

        // Default test setup creates drive_c/users/steamuser/AppData/Roaming/Microsoft Flight Simulator 2024.
        let steamUserPaths = try XCTUnwrap(msfs.simBriefExportPaths(for: entry()))
        XCTAssertTrue(steamUserPaths.exists)
        XCTAssertEqual(
            steamUserPaths.windowsPath,
            "C:\\users\\steamuser\\AppData\\Roaming\\Microsoft Flight Simulator 2024"
        )
        XCTAssertTrue(steamUserPaths.macOSPath.hasSuffix("drive_c/users/steamuser/AppData/Roaming/Microsoft Flight Simulator 2024"))

        // When only crossover exists (legacy CrossOver bottle without steamuser), fall back cleanly to crossover.
        let steamUsersDir = prefix.appendingPathComponent("drive_c/users/steamuser", isDirectory: true)
        try FileManager.default.removeItem(at: steamUsersDir)
        let crossoverDir = prefix.appendingPathComponent(
            "drive_c/users/crossover/AppData/Roaming/Microsoft Flight Simulator 2024",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: crossoverDir, withIntermediateDirectories: true)
        let crossoverPaths = try XCTUnwrap(msfs.simBriefExportPaths(for: entry()))
        XCTAssertTrue(crossoverPaths.exists)
        XCTAssertEqual(
            crossoverPaths.windowsPath,
            "C:\\users\\crossover\\AppData\\Roaming\\Microsoft Flight Simulator 2024"
        )
        XCTAssertEqual(crossoverPaths.macOSPath, crossoverDir.path)
    }

    func testSimBriefAndSimConnectAgreeOnActiveUserFolderWithUserCfg() throws {
        let msfs = services.msfs2024
        // Create an empty crossover folder alongside steamuser (which holds UserCfg.opt from setUp).
        let crossoverDir = prefix.appendingPathComponent(
            "drive_c/users/crossover/AppData/Roaming/Microsoft Flight Simulator 2024",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: crossoverDir, withIntermediateDirectories: true)

        let simConnectDir = try XCTUnwrap(msfs.simConnect.msfsAppDataDirectory(inPrefix: prefix))
        let simBrief = try XCTUnwrap(msfs.simBriefExportPaths(for: entry()))
        XCTAssertEqual(simBrief.macOSPath, simConnectDir.path)
        XCTAssertTrue(simBrief.macOSPath.contains("/steamuser/"), "folder containing UserCfg.opt must win")
    }

    func testSimConnectRefusesBeforeMSFSCreatesRoamingDirectory() throws {
        let msfs = services.msfs2024
        // Remove MSFS's Roaming folder while leaving drive_c/users/steamuser intact (booted prefix, sim never launched).
        let roamingDir = prefix.appendingPathComponent(
            "drive_c/users/steamuser/AppData/Roaming/Microsoft Flight Simulator 2024",
            isDirectory: true
        )
        try FileManager.default.removeItem(at: roamingDir)

        XCTAssertNil(msfs.simConnect.msfsAppDataDirectory(inPrefix: prefix))
        XCTAssertThrowsError(try msfs.setSimConnect(enabled: true, allowLAN: false, for: entry())) { error in
            guard case SimConnectError.appDataDirectoryNotFound = error else {
                XCTFail("Expected appDataDirectoryNotFound, got \(error)")
                return
            }
        }
        // SimBrief preview still resolves the expected path with exists == false.
        let preview = try XCTUnwrap(msfs.simBriefExportPaths(for: entry()))
        XCTAssertFalse(preview.exists)
        XCTAssertEqual(preview.macOSPath, roamingDir.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: roamingDir.path))
    }

    func testGameManifestDecodesOptionalTechnicalSummary() throws {
        let msfsURL = AthenaLocations.resolve().gamesDirectory.appendingPathComponent("msfs-2024.json")
        let msfsData = try Data(contentsOf: msfsURL)
        let decoded = try JSONDecoder().decode(GameManifest.self, from: msfsData)
        XCTAssertNotNil(decoded.technicalSummary)
        XCTAssertFalse(decoded.technicalSummary?.isEmpty ?? true)
        XCTAssertNotEqual(decoded.summary, decoded.technicalSummary)
        XCTAssertNil(game.technicalSummary)
    }

    func testSetGraphicsBackendSwitchesBetweenD3DMetalFXAndVkd3d() throws {
        let msfs = services.msfs2024
        XCTAssertEqual(msfs.graphicsBackend(for: entry()), .vkd3dMoltenVK)

        let d3dmProfile = try msfs.setGraphicsBackend(.d3dMetalFX, for: entry())
        XCTAssertEqual(MSFSGraphicsBackend.current(in: d3dmProfile), .d3dMetalFX)
        XCTAssertEqual(d3dmProfile.values["CX_GRAPHICS_BACKEND"], "d3dmetal")
        XCTAssertEqual(d3dmProfile.values["D3DM_ENABLE_METALFX"], "1")
        XCTAssertEqual(d3dmProfile.values["WINEDLLOVERRIDES"], MSFSGraphicsBackend.d3dMetalOverrides)
        XCTAssertNil(d3dmProfile.values["DXVK_RELAX_FEATURES"])

        let confText = AthenaHookManager.renderGameProfileConf(for: game, profile: d3dmProfile)
        XCTAssertTrue(confText.contains("env = CX_GRAPHICS_BACKEND=d3dmetal"))
        XCTAssertTrue(confText.contains("env = D3DM_ENABLE_METALFX=1"))
        XCTAssertTrue(confText.contains("overrides = \(MSFSGraphicsBackend.d3dMetalOverrides)"))

        let vkd3dProfile = try msfs.setGraphicsBackend(.vkd3dMoltenVK, for: entry())
        XCTAssertEqual(MSFSGraphicsBackend.current(in: vkd3dProfile), .vkd3dMoltenVK)
        XCTAssertEqual(vkd3dProfile.values["CX_GRAPHICS_BACKEND"], "wined3d")
        XCTAssertNil(vkd3dProfile.values["D3DM_ENABLE_METALFX"])
        XCTAssertEqual(vkd3dProfile.values["DXVK_RELAX_FEATURES"], "1")
        XCTAssertEqual(vkd3dProfile.values["WINEDLLOVERRIDES"], MSFSGraphicsBackend.vkd3dDefaultOverrides)
    }

    func testMergingDLLOverridesKeepsOnlyTheUsersOwnEntries() {
        let vkd3d = MSFSGraphicsBackend.vkd3dDefaultOverrides
        let d3dMetal = MSFSGraphicsBackend.d3dMetalOverrides
        func merged(_ current: String?, to target: String) -> String {
            MSFSGraphicsBackend.mergingDLLOverrides(current: current, standards: [vkd3d, d3dMetal], target: target)
        }

        // A profile with a backend's own value, or none, gets exactly the other backend's.
        XCTAssertEqual(merged(vkd3d, to: d3dMetal), d3dMetal)
        XCTAssertEqual(merged(d3dMetal, to: vkd3d), vkd3d)
        XCTAssertEqual(merged(nil, to: d3dMetal), d3dMetal)

        // What the user added, about DLLs neither backend names, goes with the switch both ways.
        let custom = vkd3d + ";winhttp=n,b; dinput8 = n "
        XCTAssertEqual(merged(custom, to: d3dMetal), d3dMetal + ";winhttp=n,b;dinput8 = n")
        XCTAssertEqual(merged(d3dMetal + ";winhttp=n,b", to: vkd3d), vkd3d + ";winhttp=n,b")

        // An entry the user edited that names a backend's DLL does not: on D3DMetal it would
        // force vkd3d's d3d12 back in.
        XCTAssertEqual(merged("d3d12,D3D11=n,b;winhttp=n,b;gameoverlayrenderer=n", to: d3dMetal), d3dMetal + ";winhttp=n,b")
        XCTAssertEqual(merged("winhttp=n,b", to: ""), "winhttp=n,b")
    }

    func testSetGraphicsBackendKeepsTheUsersOwnDLLOverridesAcrossARoundTrip() throws {
        let msfs = services.msfs2024
        var profile = try msfs.setGraphicsBackend(.vkd3dMoltenVK, for: entry())
        profile.values["WINEDLLOVERRIDES"] = MSFSGraphicsBackend.vkd3dDefaultOverrides + ";winhttp=n,b"
        profile.values["MY_OWN_SETTING"] = "1"
        try services.engine.profileStore.saveProfile(profile, headerComment: nil)

        let d3dm = try msfs.setGraphicsBackend(.d3dMetalFX, for: entry())
        XCTAssertEqual(d3dm.values["WINEDLLOVERRIDES"], MSFSGraphicsBackend.d3dMetalOverrides + ";winhttp=n,b")
        XCTAssertEqual(d3dm.values["MY_OWN_SETTING"], "1")
        XCTAssertNil(d3dm.values["DXVK_RELAX_FEATURES"])

        let back = try msfs.setGraphicsBackend(.vkd3dMoltenVK, for: entry())
        XCTAssertEqual(back.values["WINEDLLOVERRIDES"], MSFSGraphicsBackend.vkd3dDefaultOverrides + ";winhttp=n,b")
        XCTAssertEqual(back.values["MY_OWN_SETTING"], "1")
        XCTAssertNil(back.values["D3DM_ENABLE_METALFX"])
        XCTAssertEqual(back.values, profile.values)
    }

    func testSetUpscalingWritesNothingWhenUserCfgLacksASetting() throws {
        // The fixture's {Video} has a Resolution only.
        let before = try Data(contentsOf: userCfgURL)
        XCTAssertThrowsError(
            try services.msfs2024.setUpscaling(antiAliasing: "DLSS", dlssMode: "QUALITY", frameGeneration: "DLSSG", for: entry())
        ) { error in
            let message = error.localizedDescription
            XCTAssertTrue(message.contains("AntiAliasing, DLSSMode, FrameGeneration"), message)
            XCTAssertTrue(message.contains("nothing was written"), message)
        }
        XCTAssertEqual(try Data(contentsOf: userCfgURL), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: MSFSUserCfgManager.backupURL(for: userCfgURL).path))

        // One setting short is as much a refusal as three.
        let partial = "Version 66\n{Video\n\tAntiAliasing TAA\n\tDLSSMode AUTO\n}\n"
        try Data(partial.utf8).write(to: userCfgURL)
        XCTAssertThrowsError(
            try services.msfs2024.setUpscaling(antiAliasing: "DLSS", dlssMode: "DLAA", frameGeneration: "NONE", for: entry())
        ) { error in
            XCTAssertTrue(error.localizedDescription.contains("no FrameGeneration setting"), error.localizedDescription)
        }
        XCTAssertEqual(try String(contentsOf: userCfgURL, encoding: .utf8), partial)
    }

    func testSwitchingBackToVkd3dResetsDLSSAndFrameGenerationInUserCfg() throws {
        let cfg = "Version 66\n{Video\n\tAntiAliasing DLSS\n\tDLSSMode DLAA\n\tFSRMode BALANCED\n\tFrameGeneration DLSSG\n}\n"
        try Data(cfg.utf8).write(to: userCfgURL)
        let msfs = services.msfs2024

        let reset = try XCTUnwrap(try msfs.resetD3DMetalOnlyUpscaling(for: entry()))
        XCTAssertEqual(reset.antiAliasing, "TAA")
        XCTAssertEqual(reset.frameGeneration, "NONE")
        XCTAssertEqual(reset.dlssMode, "DLAA", "the DLSS quality is kept for a switch back to D3DMetal")
        XCTAssertTrue(reset.hasBackup)

        // With neither in use there is nothing to do, and no write.
        XCTAssertNil(try msfs.resetD3DMetalOnlyUpscaling(for: entry()))

        // Frame Generation alone is switched off, and another anti-aliasing is left as it is.
        try Data(cfg.replacingOccurrences(of: "AntiAliasing DLSS", with: "AntiAliasing FSR2").utf8).write(to: userCfgURL)
        let fgOnly = try XCTUnwrap(try msfs.resetD3DMetalOnlyUpscaling(for: entry()))
        XCTAssertEqual(fgOnly.antiAliasing, "FSR2")
        XCTAssertEqual(fgOnly.frameGeneration, "NONE")

        // A partial UserCfg.opt with AntiAliasing DLSS but no FrameGeneration line still resets cleanly.
        try Data("Version 66\n{Video\n\tAntiAliasing DLSS\n}\n".utf8).write(to: userCfgURL)
        let aaOnly = try XCTUnwrap(try msfs.resetD3DMetalOnlyUpscaling(for: entry()))
        XCTAssertEqual(aaOnly.antiAliasing, "TAA")
        XCTAssertNil(aaOnly.frameGeneration)

        // Nor before the simulator has written a UserCfg.opt.
        try FileManager.default.removeItem(at: userCfgURL)
        XCTAssertNil(try msfs.resetD3DMetalOnlyUpscaling(for: entry()))
    }

    func testSetUpscalingUpdatesDLSSAndFrameGenerationPreLaunch() throws {
        let cfgWithUpscaling = """
        Version 66
        {Video
        \tResolution 1512 982
        \tAntiAliasing TAA
        \tDLSSMode BALANCED
        \tFrameGeneration NONE
        \tVSync 0
        }
        {Graphics
        \tPreset High
        }
        """
        try Data(cfgWithUpscaling.utf8).write(to: userCfgURL)

        let msfs = services.msfs2024
        let initial = msfs.userCfgState(for: entry())
        XCTAssertEqual(initial.antiAliasing, "TAA")
        XCTAssertEqual(initial.dlssMode, "BALANCED")
        XCTAssertEqual(initial.frameGeneration, "NONE")
        XCTAssertFalse(initial.isDLSSFrameGenEnabled)

        let updated = try msfs.setUpscaling(
            antiAliasing: "DLSS",
            dlssMode: "QUALITY",
            frameGeneration: "DLSSG",
            for: entry()
        )
        XCTAssertEqual(updated.antiAliasing, "DLSS")
        XCTAssertEqual(updated.dlssMode, "QUALITY")
        XCTAssertEqual(updated.frameGeneration, "DLSSG")
        XCTAssertTrue(updated.isDLSSFrameGenEnabled)
        XCTAssertTrue(updated.hasBackup)
        XCTAssertEqual(updated.currentPreset, "High")

        let offState = try msfs.setUpscaling(
            antiAliasing: "DLSS",
            dlssMode: "DLAA",
            frameGeneration: "NONE",
            for: entry()
        )
        XCTAssertEqual(offState.dlssMode, "DLAA")
        XCTAssertEqual(offState.frameGeneration, "NONE")
        XCTAssertFalse(offState.isDLSSFrameGenEnabled)
    }

    func testD3DMetalBackendDoesNotTriggerProfileDriftWhenDeclaredInManifest() throws {
        let msfsURL = AthenaLocations.resolve().gamesDirectory.appendingPathComponent("msfs-2024.json")
        let manifest = try JSONDecoder().decode(GameManifest.self, from: Data(contentsOf: msfsURL))
        let hw = HardwareProfile(
            chipBrand: "Apple M5 Pro", chipFamily: .m5, macOSMajor: 27, macOSMinor: 3, logicalCores: 18, memoryGB: 48
        )
        let recommended = HardwarePresetResolver().resolve(for: manifest, hardware: hw)
        let installed = InstalledGame(
            steamAppId: MSFS2024.steamAppId,
            name: manifest.title,
            installDirectory: tmpDir,
            compatDataPrefix: prefix
        )
        let baseEntry = LibraryEntry(
            manifest: manifest,
            installation: installed,
            fixStatus: .installed,
            activeProfile: recommended.profile,
            recommendedProfile: recommended
        )
        XCTAssertEqual(baseEntry.patchState, .upToDate)

        let d3dmProfile = try services.msfs2024.setGraphicsBackend(.d3dMetalFX, for: baseEntry)
        let d3dmEntry = LibraryEntry(
            manifest: manifest,
            installation: installed,
            fixStatus: .installed,
            activeProfile: d3dmProfile,
            recommendedProfile: recommended
        )
        XCTAssertEqual(d3dmEntry.patchState, .upToDate)
        XCTAssertFalse(d3dmEntry.hasCustomProfileOverrides)
        XCTAssertNil(d3dmEntry.expectedProfileValues["DXVK_RELAX_FEATURES"])
        XCTAssertEqual(d3dmEntry.expectedProfileValues["D3DM_ENABLE_METALFX"], "1")
    }

    func testRunnerStackDetectsArm64D3DMetalCapabilityFromFilesOnDisk() throws {
        let fm = FileManager.default
        let launchers = tmpDir.appendingPathComponent("launchers", isDirectory: true)
        let sharedBase = tmpDir.appendingPathComponent("runners/crossover-future-preview/CrossOver", isDirectory: true)
        let sharedBin = sharedBase.appendingPathComponent("bin", isDirectory: true)
        try fm.createDirectory(at: sharedBin, withIntermediateDirectories: true)

        let runnerDir = launchers.appendingPathComponent("\(MSFS2024.steamAppId)/runner", isDirectory: true)
        try fm.createDirectory(at: runnerDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: runnerDir.appendingPathComponent("bin"), withDestinationURL: sharedBin)

        let strategy = RunnerStackStrategy(
            runtimeDirectory: tmpDir,
            notProtonLaunchersDirectory: launchers,
            darwinUserCacheDirectory: nil,
            isProcessRunning: { _ in false }
        )

        // Without native arm64 D3DMetal libraries on disk -> unsupported (regardless of runner name).
        let before = strategy.inspect(manifest: game, installation: nil)
        XCTAssertTrue(before.runnerCloneExists)
        XCTAssertFalse(before.supportsArm64D3DMetal)

        // With native arm64 d3d12.dll + nvngx.so present -> supported on any runner version/name.
        let d3d12 = sharedBase.appendingPathComponent("lib/apple_gptk/wine/aarch64-windows/d3d12.dll")
        let nvngx = sharedBase.appendingPathComponent("lib/apple_gptk/wine/aarch64-unix/nvngx.so")
        try fm.createDirectory(at: d3d12.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: nvngx.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("pe".utf8).write(to: d3d12)
        try Data("so".utf8).write(to: nvngx)

        let after = strategy.inspect(manifest: game, installation: nil)
        XCTAssertTrue(after.supportsArm64D3DMetal)
    }
}
