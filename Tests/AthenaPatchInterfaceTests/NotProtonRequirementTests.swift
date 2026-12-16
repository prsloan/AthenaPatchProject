// AthenaPatchInterfaceTests -- Unit tests for NotProton >= 1.3.0 version parsing, probing and gating.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

/// A read-only file system held in memory, so the probe is tested without touching the disk.
private struct InMemoryFileSystem: FileSystemReading {
    struct NoSuchFile: Error {}

    var files: [String: Data] = [:]
    var directories: Set<String> = []

    func fileExists(at url: URL) -> Bool { files[url.path] != nil }
    func directoryExists(at url: URL) -> Bool { directories.contains(url.path) }
    func contentsOfDirectory(at url: URL) throws -> [URL] { [] }
    func sha256Hex(at url: URL) throws -> String { throw NoSuchFile() }

    func readData(at url: URL) throws -> Data {
        guard let data = files[url.path] else { throw NoSuchFile() }
        return data
    }
}

final class NotProtonRequirementTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/fake-home", isDirectory: true)
    private var npDir: URL { NotProtonRequirement.notProtonDirectory(home: home) }

    /// A NotProton support folder holding only what a case names. `nil` leaves a file out.
    private func fileSystem(
        directory: Bool = true,
        host: Bool = true,
        dylibVersion: String? = nil,
        installBuild: String? = nil
    ) -> InMemoryFileSystem {
        var fs = InMemoryFileSystem()
        if directory { fs.directories.insert(npDir.path) }
        if host { fs.files[npDir.appendingPathComponent("plugin-host.dylib").path] = Data("macho-host".utf8) }
        if let dylibVersion { fs.files[npDir.appendingPathComponent("dylib.version").path] = Data(dylibVersion.utf8) }
        if let installBuild { fs.files[npDir.appendingPathComponent("install-build.json").path] = Data(installBuild.utf8) }
        return fs
    }

    private func record(version: String) -> String {
        "{\"dylibHashes\":[\"0538acbd\"],\"builtAt\":1796613600,\"version\":\"\(version)\"}"
    }

    // MARK: - Plugins folder

    func testPluginsFolderAndDescriptorPathsShareOneLocation() {
        XCTAssertEqual(
            NotProtonRequirement.pluginsDirectory(home: home).path,
            "/fake-home/Library/Application Support/notproton/plugins"
        )
        XCTAssertEqual(
            NotProtonRequirement.pluginRelativePath(forFile: "athena-engine.dylib"),
            "Library/Application Support/notproton/plugins/athena-engine.dylib"
        )
        XCTAssertEqual(
            NotProtonRequirement.requiresLine(forPluginFile: "athena-engine.dylib"),
            "requires = Library/Application Support/notproton/plugins/athena-engine.dylib"
        )
        // The descriptor path is the plugins folder, written relative to the home directory.
        XCTAssertEqual(
            home.appendingPathComponent(NotProtonRequirement.pluginRelativePath(forFile: "x.conf")).path,
            NotProtonRequirement.pluginsDirectory(home: home).appendingPathComponent("x.conf").path
        )
    }

    // MARK: - Version parsing and ordering

    func testVersionParsingReadsTheLeadingDottedNumberAndIgnoresTheRest() {
        let parsed: [(String, [Int])] = [
            ("1.3.0", [1, 3, 0]),
            ("v1.3.0", [1, 3, 0]),
            ("V1.4.2\n", [1, 4, 2]),
            ("1.3", [1, 3]),
            ("2", [2]),
            ("1.3.0.1", [1, 3, 0, 1]),
            ("1.10.0", [1, 10, 0]),
            ("01.03.00", [1, 3, 0]),
            ("1.3.0-rc.1", [1, 3, 0]),
            ("1.3.0+build.42", [1, 3, 0]),
            ("1.3.0 (abc123)", [1, 3, 0]),
        ]
        for (raw, components) in parsed {
            XCTAssertEqual(NotProtonVersion(parsing: raw)?.components, components, raw)
        }

        for raw in ["", "   ", "dev", "invalid", "1.3.x", "1..3", "1.3.", ".3", "-1.3.0", "v", "99999999999999999999.0", "١.٣.٠"] {
            XCTAssertNil(NotProtonVersion(parsing: raw), raw)
        }
    }

    func testVersionOrderingIsNumericAndPadsMissingComponents() throws {
        func version(_ raw: String) throws -> NotProtonVersion { try XCTUnwrap(NotProtonVersion(parsing: raw), raw) }
        let minimum = NotProtonRequirement.minimum

        for older in ["1.2.9", "1.2.10", "1", "0.9.9", "1.2.99.9"] {
            XCTAssertLessThan(try version(older), minimum, older)
        }
        for sameOrNewer in ["1.3.0", "1.3", "1.3.0.0", "1.3.0.1", "1.3.1", "1.4.2", "1.10.0", "2", "2.0.0"] {
            XCTAssertGreaterThanOrEqual(try version(sameOrNewer), minimum, sameOrNewer)
        }
        XCTAssertEqual(try version("1.3"), try version("1.3.0"))
        XCTAssertEqual(NotProtonRequirement.minimumVersion, "1.3.0")
    }

    // MARK: - Probe

    func testProbeClassifiesEachInstallState() {
        struct Case {
            let name: String
            let fs: InMemoryFileSystem
            let expected: NotProtonInstallationStatus
        }
        let cases: [Case] = [
            Case(name: "no support folder",
                 fs: fileSystem(directory: false, host: false),
                 expected: .notInstalled),
            Case(name: "empty support folder",
                 fs: fileSystem(host: false),
                 expected: .notInstalled),
            Case(name: "unreadable version and no plugin host",
                 fs: fileSystem(host: false, dylibVersion: "garbage"),
                 expected: .notInstalled),

            Case(name: "stock 1.2.9, which has no plugin host",
                 fs: fileSystem(host: false, dylibVersion: "1.2.9\n"),
                 expected: .outdated(installedVersion: "1.2.9")),
            Case(name: "development build with a plugin host that still reports 1.2.9",
                 fs: fileSystem(dylibVersion: "1.2.9\n", installBuild: record(version: "1.2.9")),
                 expected: .outdated(installedVersion: "1.2.9")),

            Case(name: "1.3.0 with its plugin host removed",
                 fs: fileSystem(host: false, dylibVersion: "1.3.0\n"),
                 expected: .pluginHostMissing(version: "1.3.0")),

            Case(name: "source build: plugin host and no version file",
                 fs: fileSystem(),
                 expected: .unverified(rawVersion: nil)),
            Case(name: "unreadable dylib.version and no build record",
                 fs: fileSystem(dylibVersion: "garbage"),
                 expected: .unverified(rawVersion: "garbage")),
            Case(name: "build record that is not JSON",
                 fs: fileSystem(installBuild: "not json"),
                 expected: .unverified(rawVersion: nil)),
            Case(name: "build record without a version",
                 fs: fileSystem(installBuild: "{\"builtAt\":1796613600}"),
                 expected: .unverified(rawVersion: nil)),
            Case(name: "build record whose version is a number",
                 fs: fileSystem(installBuild: "{\"version\":13,\"builtAt\":1796613600}"),
                 expected: .unverified(rawVersion: nil)),

            Case(name: "release 1.3.0",
                 fs: fileSystem(dylibVersion: "1.3.0\n", installBuild: record(version: "1.3.0")),
                 expected: .supported(version: "1.3.0")),
            Case(name: "build record alone",
                 fs: fileSystem(installBuild: record(version: "1.3.0")),
                 expected: .supported(version: "1.3.0")),
            Case(name: "blank dylib.version falls back to the build record",
                 fs: fileSystem(dylibVersion: " \n", installBuild: record(version: "1.3.1")),
                 expected: .supported(version: "1.3.1")),
            Case(name: "unreadable dylib.version falls back to the build record",
                 fs: fileSystem(dylibVersion: "garbage", installBuild: record(version: "1.3.0")),
                 expected: .supported(version: "1.3.0")),
            Case(name: "dylib.version wins over a stale build record",
                 fs: fileSystem(dylibVersion: "1.3.2\n", installBuild: record(version: "1.2.9")),
                 expected: .supported(version: "1.3.2")),
            Case(name: "four-component version",
                 fs: fileSystem(dylibVersion: "1.3.0.1"),
                 expected: .supported(version: "1.3.0.1")),
            Case(name: "v-prefixed version",
                 fs: fileSystem(dylibVersion: "v1.4.0"),
                 expected: .supported(version: "1.4.0")),
            Case(name: "two-digit minor",
                 fs: fileSystem(dylibVersion: "1.10.0"),
                 expected: .supported(version: "1.10.0")),
            Case(name: "pre-release of the minimum",
                 fs: fileSystem(dylibVersion: "1.3.0-rc.1"),
                 expected: .supported(version: "1.3.0-rc.1")),
        ]

        for testCase in cases {
            let installation = NotProtonRequirement.probe(home: home, fs: testCase.fs)
            XCTAssertEqual(installation.status, testCase.expected, testCase.name)
            XCTAssertEqual(installation.directory, npDir, testCase.name)
            XCTAssertEqual(
                installation.pluginHostPresent,
                testCase.fs.fileExists(at: NotProtonRequirement.pluginHostURL(home: home)),
                testCase.name
            )
        }
    }

    func testOnlyAMissingBrokenOrOutdatedInstallBlocksPluginInstalls() throws {
        func installation(_ status: NotProtonInstallationStatus) -> NotProtonInstallation {
            NotProtonInstallation(directory: npDir, status: status, pluginHostPresent: true)
        }

        XCTAssertNil(installation(.supported(version: "1.3.0")).failureMessage)
        XCTAssertNil(installation(.supported(version: "1.3.0")).warningMessage)

        // Unverified is allowed, with a caution that names what was found.
        XCTAssertNil(installation(.unverified(rawVersion: nil)).failureMessage)
        XCTAssertTrue(try XCTUnwrap(installation(.unverified(rawVersion: nil)).warningMessage).contains("no version file"))
        XCTAssertTrue(try XCTUnwrap(installation(.unverified(rawVersion: "garbage")).warningMessage).contains("\"garbage\""))

        let missing = try XCTUnwrap(installation(.notInstalled).failureMessage)
        XCTAssertTrue(missing.contains("Install NotProton 1.3.0+"), missing)
        XCTAssertTrue(missing.contains(npDir.path), missing)

        let outdated = try XCTUnwrap(installation(.outdated(installedVersion: "1.2.9")).failureMessage)
        XCTAssertTrue(outdated.contains("NotProton 1.2.9 is installed"), outdated)
        XCTAssertTrue(outdated.contains("Update NotProton to 1.3.0+"), outdated)

        // A new enough install with the host gone needs a repair, not an update.
        let broken = try XCTUnwrap(installation(.pluginHostMissing(version: "1.3.0")).failureMessage)
        XCTAssertTrue(broken.contains("plugin-host.dylib is missing"), broken)
        XCTAssertTrue(broken.contains("Reinstall or repair"), broken)
        XCTAssertFalse(broken.contains("Update NotProton"), broken)
    }

    // MARK: - Fixes that rely on NotProton plugins

    private func manifest(
        strategy: FixStrategyKind,
        defaultEnv: [String: String] = [:],
        hardwareRules: [HardwareProfileRule] = []
    ) -> GameManifest {
        GameManifest(
            id: "game",
            title: "Game",
            steamAppId: 2537590,
            executable: "Game.exe",
            supportTier: SupportTier.allCases[0],
            graphicsBackend: "D3DMetal",
            summary: "test",
            strategy: strategy,
            defaultEnv: defaultEnv,
            hardwareRules: hardwareRules
        )
    }

    func testAManifestReliesOnNotProtonPluginsWhenItNeedsADescriptorOrShipsAProfile() {
        XCTAssertTrue(manifest(strategy: .notProtonPlugin).reliesOnNotProtonPlugins)
        XCTAssertTrue(manifest(strategy: .runnerStack).reliesOnNotProtonPlugins)
        XCTAssertTrue(manifest(strategy: .declarative, defaultEnv: ["WINEMSYNC": "1"]).reliesOnNotProtonPlugins)
        XCTAssertTrue(
            manifest(
                strategy: .declarative,
                hardwareRules: [HardwareProfileRule(id: "rule", reason: "test", env: ["A": "1"])]
            ).reliesOnNotProtonPlugins
        )

        // Files copied into the game folder work without any plugin.
        XCTAssertFalse(manifest(strategy: .declarative).reliesOnNotProtonPlugins)
        XCTAssertFalse(manifest(strategy: .legacyScript).reliesOnNotProtonPlugins)
    }

    func testPluginDependencyWarningOnlyAppearsWhenNotProtonBlocksPlugins() throws {
        func warning(_ fs: InMemoryFileSystem) -> String? {
            NotProtonRequirement.probe(home: home, fs: fs).pluginDependencyWarning(subject: "Game")
        }

        XCTAssertNil(warning(fileSystem(dylibVersion: "1.3.0\n")))
        // A source build is allowed, so an action on it is not nagged; `doctor` carries that caution.
        XCTAssertNil(warning(fileSystem()))

        let outdated = try XCTUnwrap(warning(fileSystem(dylibVersion: "1.2.9\n")))
        XCTAssertTrue(outdated.hasPrefix("Game relies on NotProton plugins"), outdated)
        XCTAssertTrue(outdated.contains("Update NotProton to 1.3.0+"), outdated)

        let absent = try XCTUnwrap(warning(fileSystem(directory: false, host: false)))
        XCTAssertTrue(absent.contains("Install NotProton 1.3.0+"), absent)

        let broken = try XCTUnwrap(warning(fileSystem(host: false, dylibVersion: "1.3.0\n")))
        XCTAssertTrue(broken.contains("Reinstall or repair"), broken)
    }

    // MARK: - Readiness check

    private func readinessCheck(_ fs: InMemoryFileSystem) throws -> ReadinessCheck {
        let checker = SystemReadinessChecker(fs: fs, home: home)
        return try XCTUnwrap(checker.runChecks().first { $0.id == "notproton" })
    }

    func testReadinessCheckReportsEachNotProtonState() throws {
        let supported = try readinessCheck(fileSystem(dylibVersion: "1.3.0\n"))
        XCTAssertEqual(supported.severity, .ok)
        XCTAssertEqual(supported.versionSummary, "v1.3.0")
        XCTAssertEqual(supported.detail, NotProtonRequirement.pluginHostURL(home: home).path)
        XCTAssertNil(supported.helpURL)

        let outdated = try readinessCheck(fileSystem(dylibVersion: "1.2.9\n"))
        XCTAssertEqual(outdated.severity, .missing)
        XCTAssertEqual(outdated.versionSummary, "v1.2.9 (requires 1.3.0+)")
        XCTAssertTrue(outdated.detail.contains("Update NotProton to 1.3.0+"), outdated.detail)
        XCTAssertEqual(outdated.helpURL, NotProtonRequirement.releasesURL)

        // A source build is usable, so it is a warning and not a blocker.
        let unverified = try readinessCheck(fileSystem())
        XCTAssertEqual(unverified.severity, .warning)
        XCTAssertEqual(unverified.versionSummary, "Version not verified (needs 1.3.0+)")
        XCTAssertTrue(unverified.detail.contains("no version file"), unverified.detail)
        XCTAssertEqual(unverified.helpURL, NotProtonRequirement.releasesURL)

        let broken = try readinessCheck(fileSystem(host: false, dylibVersion: "1.3.0\n"))
        XCTAssertEqual(broken.severity, .missing)
        XCTAssertEqual(broken.versionSummary, "v1.3.0, plugin host missing")
        XCTAssertTrue(broken.detail.contains("Reinstall or repair"), broken.detail)

        let absent = try readinessCheck(fileSystem(directory: false, host: false))
        XCTAssertEqual(absent.severity, .missing)
        XCTAssertEqual(absent.versionSummary, "Not found")
        XCTAssertTrue(absent.detail.contains("Install NotProton 1.3.0"), absent.detail)
        XCTAssertEqual(absent.helpURL, NotProtonRequirement.releasesURL)
    }
}
