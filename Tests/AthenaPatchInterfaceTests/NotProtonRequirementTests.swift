// AthenaPatchInterfaceTests -- Unit tests for NotProton >= 1.3.0 version parsing and gating.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

final class NotProtonRequirementTests: XCTestCase {
    private var tmpDir: URL!
    private var fakeHome: URL!
    private var npDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("athena-np-req-tests-\(UUID().uuidString)", isDirectory: true)
        fakeHome = tmpDir.appendingPathComponent("home", isDirectory: true)
        npDir = fakeHome.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tmpDir {
            try? FileManager.default.removeItem(at: tmpDir)
        }
    }

    func testSemanticVersionComparisonHandlesNumericAndPrereleaseOrder() {
        XCTAssertFalse(NotProtonRequirement.isVersion("1.2.9"))
        XCTAssertFalse(NotProtonRequirement.isVersion("1.2.10"))
        XCTAssertFalse(NotProtonRequirement.isVersion("1"))
        XCTAssertFalse(NotProtonRequirement.isVersion("0.9.9"))
        XCTAssertFalse(NotProtonRequirement.isVersion("1.3.0-rc.1"))
        XCTAssertFalse(NotProtonRequirement.isVersion(""))
        XCTAssertFalse(NotProtonRequirement.isVersion("invalid"))

        XCTAssertTrue(NotProtonRequirement.isVersion("1.3.0"))
        XCTAssertTrue(NotProtonRequirement.isVersion("v1.3.0"))
        XCTAssertTrue(NotProtonRequirement.isVersion("1.3"))
        XCTAssertTrue(NotProtonRequirement.isVersion("1.3.0+build.42"))
        XCTAssertTrue(NotProtonRequirement.isVersion("1.3.1-beta.1"))
        XCTAssertTrue(NotProtonRequirement.isVersion("1.4.2"))
        XCTAssertTrue(NotProtonRequirement.isVersion("1.10.0"))
        XCTAssertTrue(NotProtonRequirement.isVersion("2.0.0"))
    }

    func testEvaluateDistinguishesMissingOutdatedFallbackAndSupported() throws {
        // 1. Directory absent -> .missing
        XCTAssertEqual(NotProtonRequirement.evaluate(home: fakeHome), .missing)

        // 2. Stock NotProton 1.2.9 (has dylib.version=1.2.9, no plugin-host.dylib) -> .outdated
        try FileManager.default.createDirectory(at: npDir, withIntermediateDirectories: true)
        let versionFile = npDir.appendingPathComponent("dylib.version")
        try Data("1.2.9\n".utf8).write(to: versionFile)
        XCTAssertEqual(
            NotProtonRequirement.evaluate(home: fakeHome),
            .outdated(installedVersion: "1.2.9", minimumVersion: "1.3.0")
        )

        // 3. Pre-release plugin-pt3 build (has plugin-host.dylib, still reports 1.2.9) -> .outdated
        let pluginHost = npDir.appendingPathComponent("plugin-host.dylib")
        try Data("macho-host".utf8).write(to: pluginHost)
        XCTAssertEqual(
            NotProtonRequirement.evaluate(home: fakeHome),
            .outdated(installedVersion: "1.2.9", minimumVersion: "1.3.0")
        )

        // 4. plugin-host.dylib present with missing version metadata -> .outdated(nil)
        try FileManager.default.removeItem(at: versionFile)
        XCTAssertEqual(
            NotProtonRequirement.evaluate(home: fakeHome),
            .outdated(installedVersion: nil, minimumVersion: "1.3.0")
        )

        // 5. Fallback to install-build.json when dylib.version is absent
        let installBuild = npDir.appendingPathComponent("install-build.json")
        try Data("{\"version\":\"1.3.0\",\"builtAt\":1796613600}".utf8).write(to: installBuild)
        XCTAssertEqual(
            NotProtonRequirement.evaluate(home: fakeHome),
            .supported(version: "1.3.0")
        )

        // 6. dylib.version takes precedence and supports >= 1.3.0
        try Data("1.3.2\n".utf8).write(to: versionFile)
        XCTAssertEqual(
            NotProtonRequirement.evaluate(home: fakeHome),
            .supported(version: "1.3.2")
        )

        // 7. Version 1.3.0+ without plugin-host.dylib -> .missing
        try FileManager.default.removeItem(at: pluginHost)
        XCTAssertEqual(NotProtonRequirement.evaluate(home: fakeHome), .missing)
    }

    func testReadinessCheckerFlagsNotProtonBelow130AsMissingWithDownloadLink() throws {
        try FileManager.default.createDirectory(at: npDir, withIntermediateDirectories: true)
        try Data("macho-host".utf8).write(to: npDir.appendingPathComponent("plugin-host.dylib"))
        try Data("1.2.9\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))

        let checker = SystemReadinessChecker(home: fakeHome)
        let npCheck = try XCTUnwrap(checker.runChecks().first { $0.id == "notproton" })
        XCTAssertEqual(npCheck.severity, .missing)
        XCTAssertEqual(npCheck.versionSummary, "v1.2.9 (requires 1.3.0+)")
        XCTAssertTrue(npCheck.detail.contains("1.3.0"))
        XCTAssertEqual(npCheck.helpURL, NotProtonRequirement.releasesURL)

        // Upgrading to 1.3.0 resolves the check cleanly
        try Data("1.3.0\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))
        let okCheck = try XCTUnwrap(checker.runChecks().first { $0.id == "notproton" })
        XCTAssertEqual(okCheck.severity, .ok)
        XCTAssertEqual(okCheck.versionSummary, "v1.3.0")
        XCTAssertNil(okCheck.helpURL)
    }
}
