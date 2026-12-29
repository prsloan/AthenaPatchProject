// AthenaPatchInterfaceTests -- Unit tests for diagnostic file discovery and privacy-safe issue reporting.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

final class IssueReportTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("athena-issue-report-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func makeMSFSManifest() -> GameManifest {
        GameManifest(
            id: "msfs-2024",
            title: "Microsoft Flight Simulator 2024",
            steamAppId: 2537590,
            executable: "FlightSimulator2024.exe",
            supportTier: .playable,
            graphicsBackend: "D3DMetal 4 + MetalFX 4 / vkd3d-proton + MoltenVK (ARM64EC)",
            summary: "test",
            strategy: .runnerStack,
            crashEngine: "Asobo",
            crashReportSubpath: "drive_c/users/steamuser/AppData/Roaming/Microsoft Flight Simulator 2024/AsoboReport-OldCrashes"
        )
    }

    func testSanitizeRedactsHomePathsUsernamesEmailsAndSteamUserdataIDs() {
        let raw = """
        Loaded /Users/alice/Library/Application Support/notproton/launchers/2537590/notproton-wine.log
        Other path: /Users/bob.smith/Desktop/crash.txt
        Steam config: /Users/alice/Library/Application Support/Steam/userdata/123456789/config/localconfig.vdf
        Contact: pilot.name+test@example.com
        """

        let clean = IssueReportBuilder.sanitize(raw, homePath: "/Users/alice")

        XCTAssertFalse(clean.contains("alice"))
        XCTAssertFalse(clean.contains("bob.smith"))
        XCTAssertFalse(clean.contains("pilot.name+test@example.com"))
        XCTAssertFalse(clean.contains("123456789"))
        XCTAssertTrue(clean.contains("~/Library/Application Support/notproton/launchers/2537590/notproton-wine.log"))
        XCTAssertTrue(clean.contains("~/Desktop/crash.txt"))
        XCTAssertTrue(clean.contains("/userdata/<id>/config/localconfig.vdf"))
        XCTAssertTrue(clean.contains("<redacted-email>"))
    }

    func testBuildDraftPreFillsGitHubIssueFormAndRedactsSensitiveEnvKeys() throws {
        let hw = HardwareProfile(chipBrand: "Apple M5 Max", chipFamily: .m5, macOSMajor: 27, macOSMinor: 2, logicalCores: 16, memoryGB: 36)
        let checks = [
            ReadinessCheck(
                id: "notproton",
                title: "NotProton Core & Plugin Host",
                severity: .ok,
                versionSummary: "v1.3.2",
                detail: "/Users/pilot/Library/Application Support/notproton/plugins/plugin-host.dylib"
            )
        ]
        let wineLog = tempDir.appendingPathComponent("notproton-wine.log")
        try "line1\nUnhandled page fault at /Users/pilot/game\n".write(to: wineLog, atomically: true, encoding: .utf8)

        let game = GameIssueContext(
            id: "msfs-2024",
            title: "Microsoft Flight Simulator 2024",
            steamAppId: 2537590,
            fixStatus: .installed,
            graphicsBackend: "D3DMetal 4",
            compatToolSummary: "crossover-27.0.0.41428-fex",
            activeProfile: [
                "CX_GRAPHICS_BACKEND": "d3dmetal",
                "D3DM_ENABLE_METALFX": "1",
                "MY_SECRET_TOKEN": "super-secret-value",
                "CUSTOM_EMAIL": "me@example.com",
            ],
            latestCrashDiagnosis: CrashDiagnosis(
                engineName: "Asobo",
                headline: "Unhandled page fault on read access to 0x0",
                details: ["file": "AsoboReport-Crashes.txt"]
            ),
            latestCrashFileName: "AsoboReport-Crashes.txt",
            diagnosticFiles: GameDiagnosticFiles(wineLog: wineLog),
            wineLogTail: IssueReportBuilder.readSanitizedLogTail(at: wineLog, homePath: "/Users/pilot")
        )
        let ctx = IssueReportContext(
            appVersion: "0.5.1",
            hardware: hw,
            readinessChecks: checks,
            selectedGame: game,
            homePath: "/Users/pilot"
        )

        let draft = IssueReportBuilder.buildDraft(context: ctx)

        XCTAssertEqual(draft.appVersionField, "0.5.1")
        XCTAssertEqual(draft.hardwareField, "Apple M5 Max · 36 GB · macOS 27.2")
        XCTAssertTrue(draft.gameField.contains("Microsoft Flight Simulator 2024 (AppID 2537590)"))
        XCTAssertTrue(draft.gameField.contains("D3DMetal + MetalFX"))
        XCTAssertTrue(draft.diagnosticsMarkdown.contains("CX_GRAPHICS_BACKEND=d3dmetal"))
        XCTAssertTrue(draft.diagnosticsMarkdown.contains("MY_SECRET_TOKEN=<redacted>"))
        XCTAssertTrue(draft.diagnosticsMarkdown.contains("CUSTOM_EMAIL=<redacted>"))
        XCTAssertFalse(draft.diagnosticsMarkdown.contains("super-secret-value"))
        XCTAssertFalse(draft.diagnosticsMarkdown.contains("me@example.com"))
        XCTAssertFalse(draft.diagnosticsMarkdown.contains("/Users/pilot"))
        XCTAssertFalse(draft.wasURLTruncated)
        XCTAssertEqual(draft.attachableFiles, [wineLog])

        let comps = try XCTUnwrap(URLComponents(url: draft.githubURL, resolvingAgainstBaseURL: false))
        let query = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["template"], "bug_report.yml")
        XCTAssertEqual(query["app_version"], "0.5.1")
        XCTAssertEqual(query["macos_hardware"], "Apple M5 Max · 36 GB · macOS 27.2")
        XCTAssertTrue((query["diagnostics"] ?? "").contains("Unhandled page fault"))
    }

    func testBuildDraftTruncatesGitHubURLWhenDiagnosticsExceedMaxLength() {
        let hw = HardwareProfile(chipBrand: "Apple M5 Pro", chipFamily: .m5, macOSMajor: 27, macOSMinor: 3, logicalCores: 18, memoryGB: 48)
        let hugeTail = String(repeating: "err:d3d12:something failed badly\n", count: 400)
        let game = GameIssueContext(
            id: "msfs-2024",
            title: "Microsoft Flight Simulator 2024",
            steamAppId: 2537590,
            fixStatus: .installed,
            graphicsBackend: "D3DMetal 4",
            wineLogTail: hugeTail
        )
        let ctx = IssueReportContext(hardware: hw, selectedGame: game, homePath: "/Users/pilot")

        let draft = IssueReportBuilder.buildDraft(context: ctx, maxURLLength: 1200)

        XCTAssertTrue(draft.wasURLTruncated)
        XCTAssertLessThanOrEqual(draft.githubURL.absoluteString.count, 1200)
        // Full clipboard text remains intact even when URL is trimmed.
        XCTAssertTrue(draft.fullClipboardMarkdown.count > 2000)
    }

    func testDiscoverDiagnosticFilesFindsAsoboParentCrashReportAndWineLogAndPickerDir() throws {
        let pfx = tempDir.appendingPathComponent("pfx", isDirectory: true)
        let msfsRoaming = pfx.appendingPathComponent("drive_c/users/steamuser/AppData/Roaming/Microsoft Flight Simulator 2024", isDirectory: true)
        let oldCrashes = msfsRoaming.appendingPathComponent("AsoboReport-OldCrashes", isDirectory: true)
        try FileManager.default.createDirectory(at: oldCrashes, withIntermediateDirectories: true)

        let olderCrash = oldCrashes.appendingPathComponent("AsoboReport-OldCrash-1.txt")
        try "AsoboReport older".write(to: olderCrash, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: olderCrash.path)

        let newerParentCrash = msfsRoaming.appendingPathComponent("AsoboReport-Crashes.txt")
        try "AsoboReport latest crash".write(to: newerParentCrash, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_800_000_000)], ofItemAtPath: newerParentCrash.path)

        let launchersDir = tempDir.appendingPathComponent("launchers", isDirectory: true)
        let gameLauncherDir = launchersDir.appendingPathComponent("2537590", isDirectory: true)
        try FileManager.default.createDirectory(at: gameLauncherDir, withIntermediateDirectories: true)
        let wineLog = gameLauncherDir.appendingPathComponent("notproton-wine.log")
        try "wine log".write(to: wineLog, atomically: true, encoding: .utf8)

        let profilesDir = tempDir.appendingPathComponent("profiles", isDirectory: true)
        try FileManager.default.createDirectory(at: profilesDir, withIntermediateDirectories: true)
        let profileEnv = profilesDir.appendingPathComponent("2537590.env")
        try "CX_GRAPHICS_BACKEND=d3dmetal\n".write(to: profileEnv, atomically: true, encoding: .utf8)

        let entry = LibraryEntry(
            manifest: makeMSFSManifest(),
            installation: InstalledGame(
                steamAppId: 2537590,
                name: "Microsoft Flight Simulator 2024",
                installDirectory: tempDir.appendingPathComponent("game", isDirectory: true),
                compatDataPrefix: pfx
            ),
            fixStatus: .installed,
            activeProfile: nil,
            recommendedProfile: HardwarePresetResolver.Resolution(profile: GameProfile(appId: 2537590), appliedRuleIds: [])
        )

        let files = CrashDiagnosticEngine.default().discoverDiagnosticFiles(
            for: entry,
            launchersDirectory: launchersDir,
            profilesDirectory: profilesDir
        )

        XCTAssertEqual(files.latestCrashReport?.standardizedFileURL, newerParentCrash.standardizedFileURL)
        XCTAssertEqual(files.crashReportDirectory?.standardizedFileURL, oldCrashes.standardizedFileURL)
        XCTAssertEqual(files.wineLog?.standardizedFileURL, wineLog.standardizedFileURL)
        XCTAssertEqual(files.profileEnv?.standardizedFileURL, profileEnv.standardizedFileURL)
        XCTAssertEqual(files.preferredPickerDirectory?.standardizedFileURL, msfsRoaming.standardizedFileURL)
        XCTAssertEqual(files.attachableFiles.map { $0.lastPathComponent }, ["AsoboReport-Crashes.txt", "notproton-wine.log"])
    }

    func testPreferredLogPickerFallsBackToNotProtonLauncherDirWhenNoCrashDirExists() throws {
        let launchersDir = tempDir.appendingPathComponent("launchers", isDirectory: true)
        let gameLauncherDir = launchersDir.appendingPathComponent("2537590", isDirectory: true)
        try FileManager.default.createDirectory(at: gameLauncherDir, withIntermediateDirectories: true)

        let entry = LibraryEntry(
            manifest: makeMSFSManifest(),
            installation: InstalledGame(
                steamAppId: 2537590,
                name: "Microsoft Flight Simulator 2024",
                installDirectory: tempDir.appendingPathComponent("missing-game", isDirectory: true),
                compatDataPrefix: nil
            ),
            fixStatus: .installed,
            activeProfile: nil,
            recommendedProfile: HardwarePresetResolver.Resolution(profile: GameProfile(appId: 2537590), appliedRuleIds: [])
        )

        let pickerDir = CrashDiagnosticEngine.default().preferredLogPickerDirectory(
            for: entry,
            launchersDirectory: launchersDir
        )
        XCTAssertEqual(pickerDir?.standardizedFileURL, gameLauncherDir.standardizedFileURL)
    }
}
