// AthenaPatchInterfaceTests -- Unit tests for CopyCatalog loading, single-pass placeholder
// interpolation, locale fallback/overlay, strict validation, and the generated typed keys.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

final class CopyCatalogTests: XCTestCase {
    private var tmpDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("athena-copy-catalog-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tmpDir {
            try? FileManager.default.removeItem(at: tmpDir)
        }
    }

    func testLoadsRepositoryEnglishCopyCatalog() throws {
        let locations = AthenaLocations.resolve()
        let catalog = try CopyCatalog.load(from: locations.localesDirectory)
        XCTAssertEqual(catalog.locale, "en")
        XCTAssertFalse(catalog.strings.isEmpty)
        XCTAssertNil(catalog.loadFailure)
        XCTAssertEqual(catalog.text(Copy.msfs2024.flightTools.title), "Flight Tools")
        XCTAssertEqual(
            catalog.text(Copy.msfs2024.flightTools.simConnect.ready(port: "50500")),
            "SimConnect Ready :50500"
        )
        XCTAssertEqual(catalog.text(Copy.common.action.openFolder), "Open Folder")
        XCTAssertEqual(catalog.text(Copy.app.sidebar.systemReadiness), "System Readiness")
        XCTAssertEqual(
            catalog.text(Copy.gamedetail.hero.steamAppId(appId: "2537590")),
            "Steam AppID 2537590"
        )
        XCTAssertEqual(
            catalog.text(Copy.forzatech.metric.msValue(ms: "12.5")),
            "12.5 ms"
        )

        // The generated keys carry the same English as the catalog they were generated from, and
        // a multi-placeholder key takes its arguments in the order the text uses them.
        let cache = Copy.msfs2024.runnerDiagnostics.pill.cacheValue(active: "3", saved: "7")
        XCTAssertEqual(catalog.strings[cache.key], cache.english)
        XCTAssertEqual(catalog.text(cache), "3 active / 7 saved")
    }

    /// These banners used to be glued together in Swift from optional fragments and a failure
    /// prefix. Each variant is now its own catalog entry and must read exactly as it did.
    func testStatusAndFailureVariantsReadAsTheAssembledMessagesDid() throws {
        let catalog = try CopyCatalog.load(from: AthenaLocations.resolve().localesDirectory)

        XCTAssertEqual(
            catalog.text(Copy.app.status.payloadSyncComplete(downloaded: "1", upToDate: "2")),
            "Payload sync complete: 1 downloaded, 2 already cached."
        )
        XCTAssertEqual(
            catalog.text(Copy.app.status.payloadSyncCompleteWithMissing(downloaded: "1", upToDate: "2", missing: "3")),
            "Payload sync complete: 1 downloaded, 2 already cached, 3 not in release index."
        )
        XCTAssertEqual(
            catalog.text(Copy.msfs2024.status.simConnect.enabledLocal(port: "500")),
            "Enabled MSFS 2024 SimConnect TCP (127.0.0.1:500). Restart MSFS 2024 if it was already running."
        )
        XCTAssertEqual(
            catalog.text(Copy.msfs2024.status.simConnect.enabledLAN(port: "500")),
            "Enabled MSFS 2024 SimConnect TCP (127.0.0.1 + LAN 0.0.0.0:500). Restart MSFS 2024 if it was already running."
        )
        XCTAssertEqual(
            catalog.text(Copy.msfs2024.status.beyondATC.toolbarInstalled),
            "Installed BeyondATC Toolbar into MSFS 2024 Community folder."
        )
        XCTAssertEqual(
            catalog.text(Copy.msfs2024.status.beyondATC.toolbarInstalledVersion(version: "1.2")),
            "Installed BeyondATC Toolbar v1.2 into MSFS 2024 Community folder."
        )

        // A failure key is passed around as a function and filled in with the error's description.
        let wrap: (String) -> CopyText = Copy.app.failure.payloadDownload
        XCTAssertEqual(catalog.text(wrap("disk full")), "Payload download failed: disk full")
        XCTAssertEqual(
            catalog.text(Copy.common.error.readFailed(fileName: "crash.ips", reason: "permission denied")),
            "Could not read crash.ips: permission denied"
        )
    }

    func testTypedKeyUsesCatalogTextAndFallsBackToCompiledEnglish() {
        let ready = Copy.msfs2024.flightTools.simConnect.ready(port: "500")
        XCTAssertEqual(ready.key, "msfs2024.flightTools.simConnect.ready")
        XCTAssertEqual(ready.englishText, "SimConnect Ready :500")

        // No catalog on disk: the key never reaches the screen, the compiled-in English does.
        XCTAssertEqual(CopyCatalog().text(ready), "SimConnect Ready :500")
        XCTAssertEqual(CopyCatalog().text(Copy.common.status.installed), "Installed")

        // A catalog entry wins over the compiled-in English, with the same arguments applied.
        let edited = CopyCatalog(strings: [ready.key: "Listening on {port}"])
        XCTAssertEqual(edited.text(ready), "Listening on 500")
    }

    func testLoadBestEffortReportsBrokenCatalogAndStillRendersEnglish() throws {
        let enDir = tmpDir.appendingPathComponent("en", isDirectory: true)
        try FileManager.default.createDirectory(at: enDir, withIntermediateDirectories: true)
        // A comma dropped between two entries while editing by hand.
        try Data(#"{"common.action.openFolder":"Show Folder" "common.action.remove":"Delete"}"#.utf8)
            .write(to: enDir.appendingPathComponent("common.json"))

        let catalog = CopyCatalog.loadBestEffort(from: tmpDir)
        XCTAssertTrue(catalog.strings.isEmpty)
        let failure = try XCTUnwrap(catalog.loadFailure)
        XCTAssertTrue(failure.contains("common.json"), failure)
        XCTAssertEqual(catalog.text(Copy.common.action.openFolder), "Open Folder")
    }

    func testSinglePassInterpolationNeverDoubleSubstitutesAndExtractsPlaceholders() {
        let catalog = CopyCatalog(strings: [
            "test.greeting": "Hello {name}, port={port}, literal={unknown}",
            "test.order": "{a} and {b}",
        ])

        XCTAssertEqual(
            catalog.text("test.greeting", args: ["name": "Pilot", "port": "50500"]),
            "Hello Pilot, port=50500, literal={unknown}"
        )
        // A replacement containing `{b}` must stay literal and not be re-expanded into `args["b"]`.
        XCTAssertEqual(
            catalog.text("test.order", args: ["a": "{b}", "b": "expanded"]),
            "{b} and expanded"
        )
        XCTAssertEqual(
            CopyCatalog.placeholders(in: "Hello {name}, port={port} {bad name} {123}"),
            ["name", "port"]
        )
        XCTAssertEqual(catalog.text("missing.key"), "missing.key")
        XCTAssertEqual(catalog.text("missing.key", default: "Fallback"), "Fallback")
    }

    func testLocaleOverlayFallsBackToEnglishForMissingKeys() throws {
        let enDir = tmpDir.appendingPathComponent("en", isDirectory: true)
        let deDir = tmpDir.appendingPathComponent("de", isDirectory: true)
        try FileManager.default.createDirectory(at: enDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: deDir, withIntermediateDirectories: true)

        try Data(#"{"app.title":"Athena Patch","app.welcome":"Welcome {user}"}"#.utf8)
            .write(to: enDir.appendingPathComponent("common.json"))
        try Data(#"{"app.welcome":"Willkommen {user}"}"#.utf8)
            .write(to: deDir.appendingPathComponent("common.json"))

        let german = try CopyCatalog.load(from: tmpDir, preferredLocales: ["de-DE", "en-US"])
        XCTAssertEqual(german.locale, "de")
        XCTAssertEqual(german.text("app.welcome", args: ["user": "Phil"]), "Willkommen Phil")
        XCTAssertEqual(german.text("app.title"), "Athena Patch", "untranslated keys must fall back to English")

        let frenchFallback = try CopyCatalog.load(from: tmpDir, preferredLocales: ["fr-FR"])
        XCTAssertEqual(frenchFallback.locale, "en")
        XCTAssertEqual(frenchFallback.text("app.welcome", args: ["user": "Phil"]), "Welcome Phil")
    }

    func testStrictValidationRejectsDuplicateInvalidAndEmptyKeys() throws {
        let enDir = tmpDir.appendingPathComponent("en", isDirectory: true)
        try FileManager.default.createDirectory(at: enDir, withIntermediateDirectories: true)

        // Invalid key (missing dot namespace)
        let aURL = enDir.appendingPathComponent("a.json")
        try Data(#"{"nodot":"Hello"}"#.utf8).write(to: aURL)
        XCTAssertThrowsError(try CopyCatalog.load(from: tmpDir)) { error in
            XCTAssertEqual(error as? CopyCatalogError, .invalidKey(key: "nodot", file: "a.json"))
        }

        // Empty value
        try Data(#"{"app.empty":"   "}"#.utf8).write(to: aURL)
        XCTAssertThrowsError(try CopyCatalog.load(from: tmpDir)) { error in
            XCTAssertEqual(error as? CopyCatalogError, .emptyValue(key: "app.empty", file: "a.json"))
        }

        // Duplicate key across two files in same locale
        try Data(#"{"app.title":"One"}"#.utf8).write(to: aURL)
        let bURL = enDir.appendingPathComponent("b.json")
        try Data(#"{"app.title":"Two"}"#.utf8).write(to: bURL)
        XCTAssertThrowsError(try CopyCatalog.load(from: tmpDir)) { error in
            XCTAssertEqual(error as? CopyCatalogError, .duplicateKey(key: "app.title", file: "b.json"))
        }
    }

    func testLoadBestEffortReturnsEmptyCatalogForScratchDirectory() {
        let missing = tmpDir.appendingPathComponent("does-not-exist", isDirectory: true)
        let catalog = CopyCatalog.loadBestEffort(from: missing)
        XCTAssertEqual(catalog.locale, "en")
        XCTAssertTrue(catalog.strings.isEmpty)
        XCTAssertNil(catalog.loadFailure, "a root without locales/ is not a failure")
    }
}
