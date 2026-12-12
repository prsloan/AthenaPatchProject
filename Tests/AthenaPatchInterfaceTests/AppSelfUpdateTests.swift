// AthenaPatchInterfaceTests -- Unit tests for SemanticVersion, versioned payload fetching,
// AppInstallationInspector, AppSelfUpdater, and symlink-aware CLI root resolution.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import XCTest
@testable import AthenaPatchInterface

private final class RecordingDetachedLauncher: DetachedProcessLaunching, @unchecked Sendable {
    var launches: [(executable: String, arguments: [String])] = []

    func launchDetached(executable: String, arguments: [String]) throws {
        launches.append((executable, arguments))
    }
}

private struct StubHTTPFetcher: HTTPFetching {
    let responses: [String: Data]

    func fetchData(from url: URL) async throws -> Data {
        guard let data = responses[url.absoluteString] else {
            throw PayloadRepositoryError.httpStatus(statusCode: 404, url: url.absoluteString)
        }
        return data
    }
}

private final class RecordingProcessRunner: ProcessRunning, @unchecked Sendable {
    var invocations: [(executable: String, arguments: [String])] = []
    let delegate: ProcessRunning?
    let fixedExitCode: Int32

    init(delegate: ProcessRunning? = nil, fixedExitCode: Int32 = 0) {
        self.delegate = delegate
        self.fixedExitCode = fixedExitCode
    }

    func run(executable: String, arguments: [String], environment: [String: String]) async -> ProcessResult {
        invocations.append((executable, arguments))
        if let delegate {
            return await delegate.run(executable: executable, arguments: arguments, environment: environment)
        }
        return ProcessResult(exitCode: fixedExitCode, output: "")
    }

    func launchDetached(
        executable: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: URL?
    ) throws {
        invocations.append((executable, arguments))
    }
}

/// Runs every program for real except `codesign`, whose arguments it records and whose verdict
/// the test chooses.
private final class CodesignStubRunner: ProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [[String]] = []
    let codesignExitCode: Int32
    private let system = SystemProcessRunner()

    init(codesignExitCode: Int32 = 0) {
        self.codesignExitCode = codesignExitCode
    }

    var codesignInvocations: [[String]] {
        lock.withLock { recorded }
    }

    func run(executable: String, arguments: [String], environment: [String: String]) async -> ProcessResult {
        guard executable == "/usr/bin/codesign" else {
            return await system.run(executable: executable, arguments: arguments, environment: environment)
        }
        lock.withLock { recorded.append(arguments) }
        return ProcessResult(exitCode: codesignExitCode, output: codesignExitCode == 0 ? "" : "test-requirement: code failed to satisfy specified code requirement(s)")
    }

    func launchDetached(
        executable: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: URL?
    ) throws {}
}

final class AppSelfUpdateTests: XCTestCase {
    private var tempRoot: URL!
    private var fakeHome: URL!
    private var fakeAppsDir: URL!
    private var fakeVolumesDir: URL!
    private var fakeCaskroomDir: URL!
    private var fakeBrewBin: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("AthenaSelfUpdateTests-\(UUID().uuidString)", isDirectory: true)
        fakeHome = tempRoot.appendingPathComponent("home", isDirectory: true)
        fakeAppsDir = tempRoot.appendingPathComponent("Applications", isDirectory: true)
        fakeVolumesDir = tempRoot.appendingPathComponent("Volumes", isDirectory: true)
        fakeCaskroomDir = tempRoot.appendingPathComponent("Caskroom", isDirectory: true)
        fakeBrewBin = tempRoot.appendingPathComponent("homebrew/bin/brew")

        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeAppsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeVolumesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeCaskroomDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    @discardableResult
    private func createFakeAppBundle(
        at bundleURL: URL,
        version: String,
        bundleId: String = AthenaIdentity.bundleIdentifier,
        includeGames: Bool = false
    ) throws -> URL {
        let contents = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleId,
            "CFBundleShortVersionString": version,
            "CFBundleVersion": version,
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contents.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\n".utf8).write(to: macOS.appendingPathComponent("AthenaPatchClient"))
        try Data("#!/bin/sh\n".utf8).write(to: macOS.appendingPathComponent("athena-patch"))
        if includeGames {
            let gamesDir = resources.appendingPathComponent("games", isDirectory: true)
            try FileManager.default.createDirectory(at: gamesDir, withIntermediateDirectories: true)
        }
        return bundleURL
    }

    // MARK: - SemanticVersion

    func testSemanticVersionOrderingAndPrereleases() {
        XCTAssertTrue(SemanticVersion.isNewer("0.3.0", than: "0.2.3"))
        XCTAssertTrue(SemanticVersion.isNewer("v0.3.1", than: "0.3.0"))
        XCTAssertTrue(SemanticVersion.isNewer("1.0.0", than: "0.9.9"))
        XCTAssertFalse(SemanticVersion.isNewer("0.3.0", than: "0.3.0"))
        XCTAssertFalse(SemanticVersion.isNewer("0.2.3", than: "0.3.0"))
        XCTAssertTrue(SemanticVersion.isNewer("0.3.0", than: "0.3.0-rc.1"))
        XCTAssertFalse(SemanticVersion.isNewer("0.3.0-rc.1", than: "0.3.0"))
        XCTAssertTrue(SemanticVersion.isNewer("0.3.0-rc.2", than: "0.3.0-rc.1"))
        XCTAssertNil(SemanticVersion("not-a-version"))
    }

    // MARK: - Versioned Payload Index & UpdateCheckReport

    func testPayloadRepositoryUsesVersionedIndexForSyncAndLatestIndexForCheckUpdates() async throws {
        let cacheDir = tempRoot.appendingPathComponent("cache", isDirectory: true)
        let latestURL = URL(string: "https://example.test/releases/latest/payloads-manifest.json")!
        let versionedURL = URL(string: "https://example.test/releases/v0.2.3/payloads-manifest.json")!

        let v023Bytes = Data("V023-DLL".utf8)
        let v030Bytes = Data("V030-DLL".utf8)
        let v030ZipHash = String(repeating: "a", count: 64)

        let versionedIndex = PayloadIndex(
            version: "0.2.3",
            releaseTag: "v0.2.3",
            artifacts: [
                "d3d12-fh6.dll": PayloadArtifact(
                    fileName: "d3d12-fh6.dll",
                    url: "https://example.test/v0.2.3/d3d12-fh6.dll",
                    sha256: PayloadRepository.sha256Hex(of: v023Bytes)
                ),
            ]
        )
        let latestIndex = PayloadIndex(
            version: "0.3.0",
            releaseTag: "v0.3.0",
            artifacts: [
                "d3d12-fh6.dll": PayloadArtifact(
                    fileName: "d3d12-fh6.dll",
                    url: "https://example.test/v0.3.0/d3d12-fh6.dll",
                    sha256: PayloadRepository.sha256Hex(of: v030Bytes)
                ),
            ],
            clientApp: PayloadArtifact(
                fileName: "AthenaPatchClient-v0.3.0.zip",
                url: "https://example.test/v0.3.0/AthenaPatchClient-v0.3.0.zip",
                sha256: v030ZipHash,
                sizeBytes: 1234
            )
        )

        let http = StubHTTPFetcher(responses: [
            versionedURL.absoluteString: try JSONEncoder().encode(versionedIndex),
            latestURL.absoluteString: try JSONEncoder().encode(latestIndex),
            "https://example.test/v0.2.3/d3d12-fh6.dll": v023Bytes,
        ])
        let repo = PayloadRepository(
            cacheDirectory: cacheDir,
            indexURL: latestURL,
            payloadIndexURL: versionedURL,
            currentAppVersion: "0.2.3",
            http: http
        )

        // Syncing payloads fetches the version-matched v0.2.3 DLL rather than v0.3.0.
        let synced = try await repo.syncPayloads(names: ["d3d12-fh6.dll"])
        XCTAssertEqual(synced.first?.action, .downloaded)
        XCTAssertEqual(try Data(contentsOf: cacheDir.appendingPathComponent("d3d12-fh6.dll")), v023Bytes)

        // Checking updates queries latestURL and reports the v0.2.3 -> v0.3.0 app update.
        let emptyBuildDir = tempRoot.appendingPathComponent("empty-build", isDirectory: true)
        let hookMgr = AthenaHookManager(runtimeBuildDirectory: emptyBuildDir, fallbackCacheDirectory: cacheDir, home: fakeHome)
        let report = try await repo.checkUpdates(entries: [], hookManager: hookMgr)
        XCTAssertTrue(report.hasAppUpdate)
        XCTAssertTrue(report.hasUpdates)
        XCTAssertEqual(report.appUpdate?.currentVersion, "0.2.3")
        XCTAssertEqual(report.appUpdate?.latestVersion, "0.3.0")
        XCTAssertEqual(report.appUpdate?.archive?.sha256, v030ZipHash)
    }

    func testPayloadRepositoryFallsBackToSHA256SUMSWhenClientAppOmitted() async throws {
        let indexURL = URL(string: "https://example.test/releases/latest/payloads-manifest.json")!
        let sumsURL = URL(string: "https://example.test/releases/latest/SHA256SUMS.txt")!
        let expectedHash = "57bcf4abdec886c00a9e6c60c21b457182d2af291a04f097d74e646b1bfd1ab1"
        let sumsText = """
        1111111111111111111111111111111111111111111111111111111111111111  athena-engine.dylib
        \(expectedHash)  AthenaPatchClient-v0.3.0.zip
        """
        let repo = PayloadRepository(
            cacheDirectory: tempRoot.appendingPathComponent("cache", isDirectory: true),
            indexURL: indexURL,
            http: StubHTTPFetcher(responses: [sumsURL.absoluteString: Data(sumsText.utf8)])
        )
        let update = AvailableAppUpdate(
            currentVersion: "0.2.3",
            latestVersion: "0.3.0",
            releaseTag: "v0.3.0",
            releaseURL: "https://github.com/prsloan/AthenaPatchProject/releases/tag/v0.3.0",
            archive: nil
        )
        let artifact = try await repo.resolveClientAppArtifact(for: update)
        XCTAssertEqual(artifact.fileName, "AthenaPatchClient-v0.3.0.zip")
        XCTAssertEqual(artifact.sha256, expectedHash)
    }

    func testMissingPayloadSourcesFlagsStaleCachedPinnedPayload() throws {
        let cacheDir = tempRoot.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir.appendingPathComponent("msfs2024"), withIntermediateDirectories: true)
        let oldBytes = Data("OLD-STACK-2".utf8)
        let newBytes = Data("NEW-STACK-4".utf8)
        try oldBytes.write(to: cacheDir.appendingPathComponent("msfs2024/d3d12core.dll"))

        let manifest = GameManifest(
            id: "msfs-2024",
            title: "MSFS 2024",
            steamAppId: 2537590,
            executable: "FlightSimulator2024.exe",
            supportTier: .playable,
            graphicsBackend: "vkd3d-proton",
            summary: "test",
            strategy: .runnerStack,
            payloads: [
                FilePayload(
                    source: "msfs2024/d3d12core.dll",
                    destination: "lib/aarch64/d3d12core.dll",
                    sha256: PayloadRepository.sha256Hex(of: newBytes)
                ),
            ]
        )
        let repo = PayloadRepository(cacheDirectory: cacheDir)
        XCTAssertEqual(repo.missingPayloadSources(for: manifest), ["msfs2024/d3d12core.dll"])
    }

    // MARK: - AppInstallationInspector & Readiness

    func testInspectorDetectsDiskUpdateWaitingForRelaunchAndDuplicates() throws {
        let canonicalApp = fakeAppsDir.appendingPathComponent(AppInstallationInspector.appBundleName, isDirectory: true)
        try createFakeAppBundle(at: canonicalApp, version: "0.3.0")

        // Extra copy left in ~/Downloads and a mounted DMG volume
        let downloadsApp = fakeHome.appendingPathComponent("Downloads/\(AppInstallationInspector.appBundleName)", isDirectory: true)
        try createFakeAppBundle(at: downloadsApp, version: "0.2.3")
        let mountedApp = fakeVolumesDir.appendingPathComponent("Athena Patch Client/\(AppInstallationInspector.appBundleName)", isDirectory: true)
        try createFakeAppBundle(at: mountedApp, version: "0.2.3")

        // Homebrew Caskroom + brew present
        try FileManager.default.createDirectory(
            at: fakeCaskroomDir.appendingPathComponent("athena-patch-client/0.3.0", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(at: fakeBrewBin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: fakeBrewBin)

        // Simulate running 0.2.3 in memory while disk now holds 0.3.0
        let inspector = AppInstallationInspector(
            home: fakeHome,
            runningBundleURL: canonicalApp,
            runningVersion: "0.2.3",
            systemApplicationsDirectory: fakeAppsDir,
            volumesDirectory: fakeVolumesDir,
            caskroomDirectories: [fakeCaskroomDir],
            homebrewBinaries: [fakeBrewBin]
        )

        let report = inspector.inspect()
        XCTAssertEqual(report.origin, .homebrewCask)
        XCTAssertTrue(report.homebrewCaskInstalled)
        XCTAssertEqual(report.homebrewExecutablePath, fakeBrewBin.path)
        XCTAssertEqual(report.diskVersionAtRunningBundle, "0.3.0")
        XCTAssertTrue(report.needsRelaunchForDiskUpdate)
        XCTAssertEqual(report.duplicateBundles.count, 2)
        XCTAssertTrue(report.duplicateBundles.contains { $0.path == downloadsApp.standardizedFileURL.path && !$0.isMountedVolume })
        XCTAssertTrue(report.duplicateBundles.contains { $0.path == mountedApp.standardizedFileURL.path && $0.isMountedVolume })

        // Readiness check flags the pending relaunch
        let checker = SystemReadinessChecker(home: fakeHome, appInspector: inspector)
        let checks = checker.runChecks()
        XCTAssertNil(checks.first { $0.id == "thermal" })
        let appCheck = try XCTUnwrap(checks.first { $0.id == "app-installation" })
        XCTAssertEqual(appCheck.severity, .warning)
        XCTAssertEqual(appCheck.versionSummary, "Relaunch for v0.3.0")
    }

    func testResolveRootFollowsSymlinkedCLIIntoAppBundleResources() throws {
        let app = fakeAppsDir.appendingPathComponent(AppInstallationInspector.appBundleName, isDirectory: true)
        try createFakeAppBundle(at: app, version: "0.3.0", includeGames: true)

        let binDir = tempRoot.appendingPathComponent("homebrew/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let symlinkCLI = binDir.appendingPathComponent("athena-patch")
        let realCLI = app.appendingPathComponent("Contents/MacOS/athena-patch")
        try FileManager.default.createSymbolicLink(at: symlinkCLI, withDestinationURL: realCLI)

        let resolved = AthenaLocations.resolveRoot(
            environment: [:],
            bundleResourceURL: binDir,
            executableURL: symlinkCLI,
            currentDirectory: tempRoot,
            sharedDataDirectories: []
        )
        XCTAssertEqual(
            resolved.resolvingSymlinksInPath().standardizedFileURL.path,
            app.appendingPathComponent("Contents/Resources").resolvingSymlinksInPath().standardizedFileURL.path
        )
    }

    // MARK: - AppSelfUpdater

    func testSelfUpdaterSchedulesHomebrewUpgradeWhenManagedByCask() async throws {
        let canonicalApp = fakeAppsDir.appendingPathComponent(AppInstallationInspector.appBundleName, isDirectory: true)
        try createFakeAppBundle(at: canonicalApp, version: "0.2.3")
        try FileManager.default.createDirectory(
            at: fakeCaskroomDir.appendingPathComponent("athena-patch-client/0.2.3", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(at: fakeBrewBin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: fakeBrewBin)

        let inspector = AppInstallationInspector(
            home: fakeHome,
            runningBundleURL: canonicalApp,
            runningVersion: "0.2.3",
            systemApplicationsDirectory: fakeAppsDir,
            volumesDirectory: fakeVolumesDir,
            caskroomDirectories: [fakeCaskroomDir],
            homebrewBinaries: [fakeBrewBin]
        )
        let launcher = RecordingDetachedLauncher()
        let repo = PayloadRepository(cacheDirectory: tempRoot.appendingPathComponent("cache", isDirectory: true))
        let updater = AppSelfUpdater(
            home: fakeHome,
            payloadRepository: repo,
            inspector: inspector,
            detachedLauncher: launcher
        )

        let update = AvailableAppUpdate(
            currentVersion: "0.2.3",
            latestVersion: "0.3.0",
            releaseTag: "v0.3.0",
            releaseURL: "https://github.com/prsloan/AthenaPatchProject/releases/tag/v0.3.0"
        )
        let plan = try await updater.scheduleUpdate(to: update, currentPID: 4242)
        XCTAssertEqual(plan.method, .homebrewCask)
        XCTAssertEqual(launcher.launches.count, 1)
        XCTAssertEqual(launcher.launches[0].executable, "/bin/sh")
        XCTAssertEqual(launcher.launches[0].arguments, [plan.helperScriptPath])

        let script = try String(contentsOfFile: plan.helperScriptPath, encoding: .utf8)
        XCTAssertTrue(script.contains("kill -0 4242"))
        XCTAssertTrue(script.contains("upgrade --cask"))
        XCTAssertTrue(script.contains(AppInstallationInspector.homebrewCaskToken))
        XCTAssertTrue(script.contains("'/usr/bin/open' -n"))
    }

    func testSelfUpdaterVerifiesDirectZipAndGeneratesAtomicSwapScript() async throws {
        // Build a real zip archive containing a valid v0.3.0 app bundle using ditto.
        let stagingBuildDir = tempRoot.appendingPathComponent("release-build", isDirectory: true)
        let newApp = stagingBuildDir.appendingPathComponent(AppInstallationInspector.appBundleName, isDirectory: true)
        try createFakeAppBundle(at: newApp, version: "0.3.0")

        let zipPath = tempRoot.appendingPathComponent("AthenaPatchClient-v0.3.0.zip")
        let dittoZip = await SystemProcessRunner().run(
            executable: "/usr/bin/ditto",
            arguments: ["-c", "-k", "--keepParent", newApp.path, zipPath.path],
            environment: [:]
        )
        XCTAssertEqual(dittoZip.exitCode, 0, dittoZip.output)
        let zipData = try Data(contentsOf: zipPath)
        let zipHash = PayloadRepository.sha256Hex(of: zipData)

        // Installed v0.2.3 direct bundle in /Applications (no Homebrew Cask)
        let installedApp = fakeAppsDir.appendingPathComponent(AppInstallationInspector.appBundleName, isDirectory: true)
        try createFakeAppBundle(at: installedApp, version: "0.2.3")

        let zipURL = "https://example.test/AthenaPatchClient-v0.3.0.zip"
        let http = StubHTTPFetcher(responses: [zipURL: zipData])
        let repo = PayloadRepository(
            cacheDirectory: tempRoot.appendingPathComponent("cache", isDirectory: true),
            http: http
        )
        let inspector = AppInstallationInspector(
            home: fakeHome,
            runningBundleURL: installedApp,
            runningVersion: "0.2.3",
            systemApplicationsDirectory: fakeAppsDir,
            volumesDirectory: fakeVolumesDir,
            caskroomDirectories: [fakeCaskroomDir],
            homebrewBinaries: []
        )
        let launcher = RecordingDetachedLauncher()
        let updater = AppSelfUpdater(
            home: fakeHome,
            payloadRepository: repo,
            inspector: inspector,
            http: http,
            detachedLauncher: launcher,
            verifyCodeSignature: false
        )

        let update = AvailableAppUpdate(
            currentVersion: "0.2.3",
            latestVersion: "0.3.0",
            releaseTag: "v0.3.0",
            releaseURL: "https://github.com/prsloan/AthenaPatchProject/releases/tag/v0.3.0",
            archive: PayloadArtifact(fileName: "AthenaPatchClient-v0.3.0.zip", url: zipURL, sha256: zipHash)
        )

        let plan = try await updater.scheduleUpdate(to: update, currentPID: 9999)
        XCTAssertEqual(plan.method, .directArchiveSwap)
        XCTAssertEqual(launcher.launches.count, 1)
        let script = try String(contentsOfFile: plan.helperScriptPath, encoding: .utf8)
        XCTAssertTrue(script.contains("kill -0 9999"))
        XCTAssertTrue(script.contains(".athena-old.$$"))
        XCTAssertTrue(script.contains("'/usr/bin/open' -n"))

        // Tampered SHA-256 must be rejected before extraction.
        let badUpdate = AvailableAppUpdate(
            currentVersion: "0.2.3",
            latestVersion: "0.3.0",
            releaseTag: "v0.3.0",
            releaseURL: "https://github.com/prsloan/AthenaPatchProject/releases/tag/v0.3.0",
            archive: PayloadArtifact(
                fileName: "AthenaPatchClient-v0.3.0.zip",
                url: zipURL,
                sha256: String(repeating: "0", count: 64)
            )
        )
        do {
            _ = try await updater.scheduleUpdate(to: badUpdate, currentPID: 9999)
            XCTFail("Expected checksum mismatch rejection")
        } catch let error as PayloadRepositoryError {
            guard case .checksumMismatch = error else {
                return XCTFail("Unexpected PayloadRepositoryError: \(error)")
            }
        }
    }

    func testSelfUpdaterRejectsDevBuildAndDiskImageAndEjectsMountedDuplicate() async throws {
        let repo = PayloadRepository(cacheDirectory: tempRoot.appendingPathComponent("cache", isDirectory: true))
        let devInspector = AppInstallationInspector(
            home: fakeHome,
            runningBundleURL: nil,
            runningVersion: "0.2.3",
            systemApplicationsDirectory: fakeAppsDir,
            volumesDirectory: fakeVolumesDir,
            caskroomDirectories: [fakeCaskroomDir],
            homebrewBinaries: []
        )
        let runner = RecordingProcessRunner(fixedExitCode: 0)
        let updater = AppSelfUpdater(
            home: fakeHome,
            payloadRepository: repo,
            inspector: devInspector,
            processRunner: runner,
            detachedLauncher: RecordingDetachedLauncher()
        )
        let update = AvailableAppUpdate(
            currentVersion: "0.2.3",
            latestVersion: "0.3.0",
            releaseTag: "v0.3.0",
            releaseURL: "https://github.com/prsloan/AthenaPatchProject/releases/tag/v0.3.0"
        )
        do {
            _ = try await updater.scheduleUpdate(to: update)
            XCTFail("Expected devBuild rejection")
        } catch let err as AppSelfUpdateError {
            guard case .unsupportedInstallOrigin(.devBuild, _) = err else {
                return XCTFail("Unexpected error: \(err)")
            }
        }

        // Cleanup of a mounted DMG duplicate calls `diskutil eject` on the volume path.
        let mountedDuplicate = DiscoveredAppBundle(
            path: "/Volumes/Athena Patch Client/Athena Patch Client.app",
            version: "0.2.3",
            isRunningBundle: false,
            isCanonical: false,
            isMountedVolume: true
        )
        let cleanupRes = try await updater.cleanupDuplicateBundle(mountedDuplicate)
        XCTAssertTrue(cleanupRes.succeeded)
        XCTAssertEqual(runner.invocations.first?.executable, "/usr/sbin/diskutil")
        XCTAssertEqual(runner.invocations.first?.arguments, ["eject", "/Volumes/Athena Patch Client"])
    }

    // MARK: - Helper scripts, run for real

    /// A PID above macOS's maximum, so the helpers' wait loop ends at once.
    private static let exitedPID: Int32 = 999_999

    private var relaunchMarker: URL { tempRoot.appendingPathComponent("relaunched.txt") }

    /// Stands in for `/usr/bin/open`: records its arguments instead of opening anything.
    private func makeRelaunchStub() throws -> String {
        let stub = tempRoot.appendingPathComponent("open-stub.sh")
        try Data("#!/bin/sh\nprintf '%s\\n' \"$*\" >> '\(relaunchMarker.path)'\n".utf8).write(to: stub)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: stub.path)
        return stub.path
    }

    private func update(to version: String, archive: PayloadArtifact? = nil) -> AvailableAppUpdate {
        AvailableAppUpdate(
            currentVersion: "0.2.3",
            latestVersion: version,
            releaseTag: "v\(version)",
            releaseURL: "https://github.com/prsloan/AthenaPatchProject/releases/tag/v\(version)",
            archive: archive
        )
    }

    /// v0.2.3 installed as a direct bundle, with a real v0.3.0 zip on offer.
    private func makeDirectSwapFixture(
        processRunner: ProcessRunning = SystemProcessRunner(),
        verifyCodeSignature: Bool = false,
        runningTeamIdentifier: @escaping @Sendable () -> String? = { nil }
    ) async throws -> (updater: AppSelfUpdater, update: AvailableAppUpdate, installedApp: URL, launcher: RecordingDetachedLauncher) {
        let newApp = tempRoot.appendingPathComponent("release-build/\(AppInstallationInspector.appBundleName)", isDirectory: true)
        try createFakeAppBundle(at: newApp, version: "0.3.0")
        let zipPath = tempRoot.appendingPathComponent("AthenaPatchClient-v0.3.0.zip")
        let zipped = await SystemProcessRunner().run(
            executable: "/usr/bin/ditto",
            arguments: ["-c", "-k", "--keepParent", newApp.path, zipPath.path],
            environment: [:]
        )
        XCTAssertEqual(zipped.exitCode, 0, zipped.output)
        let zipData = try Data(contentsOf: zipPath)

        let installedApp = fakeAppsDir.appendingPathComponent(AppInstallationInspector.appBundleName, isDirectory: true)
        try createFakeAppBundle(at: installedApp, version: "0.2.3")

        let zipURL = "https://example.test/AthenaPatchClient-v0.3.0.zip"
        let http = StubHTTPFetcher(responses: [zipURL: zipData])
        let inspector = AppInstallationInspector(
            home: fakeHome,
            runningBundleURL: installedApp,
            runningVersion: "0.2.3",
            systemApplicationsDirectory: fakeAppsDir,
            volumesDirectory: fakeVolumesDir,
            caskroomDirectories: [fakeCaskroomDir],
            homebrewBinaries: []
        )
        let launcher = RecordingDetachedLauncher()
        let updater = AppSelfUpdater(
            home: fakeHome,
            payloadRepository: PayloadRepository(
                cacheDirectory: tempRoot.appendingPathComponent("cache", isDirectory: true),
                http: http
            ),
            inspector: inspector,
            http: http,
            processRunner: processRunner,
            detachedLauncher: launcher,
            verifyCodeSignature: verifyCodeSignature,
            runningTeamIdentifier: runningTeamIdentifier,
            relaunchExecutable: try makeRelaunchStub()
        )
        let archive = PayloadArtifact(
            fileName: "AthenaPatchClient-v0.3.0.zip",
            url: zipURL,
            sha256: PayloadRepository.sha256Hex(of: zipData)
        )
        return (updater, update(to: "0.3.0", archive: archive), installedApp, launcher)
    }

    private func runHelper(_ plan: AppSelfUpdatePlan) async -> ProcessResult {
        await SystemProcessRunner().run(executable: "/bin/sh", arguments: [plan.helperScriptPath], environment: [:])
    }

    private func installedVersion(of app: URL) -> String? {
        AppInstallationInspector(home: fakeHome).readBundleVersion(at: app)
    }

    func testDirectSwapHelperInstallsTheNewBundleAndReportsSuccess() async throws {
        let (updater, update, installedApp, _) = try await makeDirectSwapFixture()
        let plan = try await updater.scheduleUpdate(to: update, currentPID: Self.exitedPID)

        let run = await runHelper(plan)
        XCTAssertEqual(run.exitCode, 0, run.output)
        XCTAssertEqual(installedVersion(of: installedApp), "0.3.0")
        XCTAssertEqual(
            try String(contentsOf: relaunchMarker, encoding: .utf8),
            "-n \(installedApp.path)\n"
        )
        // Nothing is left beside the installed app, and the helper cleaned up after itself.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fakeAppsDir.path), [AppInstallationInspector.appBundleName])
        XCTAssertFalse(FileManager.default.fileExists(atPath: plan.helperScriptPath))
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: updater.updatesDirectory.path).sorted(),
            ["pending-update.json", "update-result.txt"]
        )

        XCTAssertEqual(updater.consumeUpdateOutcome(runningVersion: "0.3.0"), .succeeded(version: "0.3.0"))
        XCTAssertNil(updater.consumeUpdateOutcome(runningVersion: "0.3.0"), "An outcome is reported once")
    }

    func testDirectSwapHelperReopensTheInstalledAppWhenItCannotBeReplaced() async throws {
        let (updater, update, installedApp, _) = try await makeDirectSwapFixture()
        let plan = try await updater.scheduleUpdate(to: update, currentPID: Self.exitedPID)

        // The folder becomes read-only between the in-app check and the helper running, which is
        // also what a macOS App Management refusal looks like to `mv`.
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o555)], ofItemAtPath: fakeAppsDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: fakeAppsDir.path)
        }

        let run = await runHelper(plan)
        XCTAssertEqual(run.exitCode, 1, run.output)
        XCTAssertEqual(installedVersion(of: installedApp), "0.2.3")
        XCTAssertEqual(
            try String(contentsOf: relaunchMarker, encoding: .utf8),
            "-n \(installedApp.path)\n",
            "The installed version must be reopened when the swap fails"
        )

        guard case .failed(let target, let method, let reason, let logPath) = updater.consumeUpdateOutcome(runningVersion: "0.2.3") else {
            return XCTFail("Expected a failed outcome")
        }
        XCTAssertEqual(target, "0.3.0")
        XCTAssertEqual(method, .directArchiveSwap)
        XCTAssertTrue(reason.contains("did not allow"), reason)
        XCTAssertEqual(logPath, updater.updateLogURL.path)
        XCTAssertTrue(try String(contentsOf: updater.updateLogURL, encoding: .utf8).contains("Failed to move existing app bundle aside"))
    }

    func testDirectSwapIsRefusedWhileTheAppIsStillOpenWhenItsFolderIsNotWritable() async throws {
        let (updater, update, _, launcher) = try await makeDirectSwapFixture()
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o555)], ofItemAtPath: fakeAppsDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: fakeAppsDir.path)
        }

        do {
            _ = try await updater.scheduleUpdate(to: update, currentPID: Self.exitedPID)
            XCTFail("Expected the update to be refused")
        } catch let error as AppSelfUpdateError {
            XCTAssertEqual(error, .destinationNotWritable(directory: fakeAppsDir.path))
        }
        XCTAssertTrue(launcher.launches.isEmpty)
        XCTAssertNil(updater.consumeUpdateOutcome(runningVersion: "0.2.3"))
    }

    func testOutcomeWaitsForAHelperThatMayStillBeRunning() async throws {
        let (updater, update, _, _) = try await makeDirectSwapFixture()
        _ = try await updater.scheduleUpdate(to: update, currentPID: Self.exitedPID)

        // The user reopened the old version while the helper is still working: say nothing yet.
        XCTAssertNil(updater.consumeUpdateOutcome(runningVersion: "0.2.3"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: updater.pendingUpdateURL.path))

        let later = Date().addingTimeInterval(AppSelfUpdater.helperGracePeriod + 60)
        guard case .failed(_, _, let reason, _) = updater.consumeUpdateOutcome(runningVersion: "0.2.3", now: later) else {
            return XCTFail("Expected a failed outcome once the helper is overdue")
        }
        XCTAssertTrue(reason.contains("never finished"), reason)
        XCTAssertFalse(FileManager.default.fileExists(atPath: updater.pendingUpdateURL.path))
    }

    /// A cask install whose `brew` is `brewScript`.
    private func makeHomebrewFixture(brewScript: String) throws -> (updater: AppSelfUpdater, installedApp: URL) {
        let installedApp = fakeAppsDir.appendingPathComponent(AppInstallationInspector.appBundleName, isDirectory: true)
        try createFakeAppBundle(at: installedApp, version: "0.2.3")
        try FileManager.default.createDirectory(
            at: fakeCaskroomDir.appendingPathComponent("athena-patch-client/0.2.3", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(at: fakeBrewBin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(brewScript.utf8).write(to: fakeBrewBin)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: fakeBrewBin.path)

        let inspector = AppInstallationInspector(
            home: fakeHome,
            runningBundleURL: installedApp,
            runningVersion: "0.2.3",
            systemApplicationsDirectory: fakeAppsDir,
            volumesDirectory: fakeVolumesDir,
            caskroomDirectories: [fakeCaskroomDir],
            homebrewBinaries: [fakeBrewBin]
        )
        let updater = AppSelfUpdater(
            home: fakeHome,
            payloadRepository: PayloadRepository(cacheDirectory: tempRoot.appendingPathComponent("cache", isDirectory: true)),
            inspector: inspector,
            detachedLauncher: RecordingDetachedLauncher(),
            relaunchExecutable: try makeRelaunchStub()
        )
        return (updater, installedApp)
    }

    func testHomebrewHelperThatUpgradesNothingIsReportedAsAFailedUpdate() async throws {
        // `brew upgrade` exits 0 without installing anything, as it does before the tap lists the release.
        let (updater, installedApp) = try makeHomebrewFixture(brewScript: "#!/bin/sh\nexit 0\n")
        let plan = try await updater.scheduleUpdate(to: update(to: "0.3.0"), currentPID: Self.exitedPID)

        let run = await runHelper(plan)
        XCTAssertEqual(run.exitCode, 0, run.output)
        XCTAssertEqual(try String(contentsOf: relaunchMarker, encoding: .utf8), "-n \(installedApp.path)\n")

        guard case .failed(let target, let method, let reason, _) = updater.consumeUpdateOutcome(runningVersion: "0.2.3") else {
            return XCTFail("Expected a failed outcome: the version did not change")
        }
        XCTAssertEqual(target, "0.3.0")
        XCTAssertEqual(method, .homebrewCask)
        XCTAssertTrue(reason.contains("tap may not list"), reason)
    }

    func testHomebrewHelperReportsBrewsExitStatusAndStillReopensTheApp() async throws {
        let brew = "#!/bin/sh\nif [ \"$1\" = upgrade ]; then echo 'Error: cask is broken'; exit 3; fi\nexit 0\n"
        let (updater, installedApp) = try makeHomebrewFixture(brewScript: brew)
        let plan = try await updater.scheduleUpdate(to: update(to: "0.3.0"), currentPID: Self.exitedPID)

        let run = await runHelper(plan)
        XCTAssertEqual(run.exitCode, 3, run.output)
        XCTAssertEqual(try String(contentsOf: relaunchMarker, encoding: .utf8), "-n \(installedApp.path)\n")

        guard case .failed(_, _, let reason, let logPath) = updater.consumeUpdateOutcome(runningVersion: "0.2.3") else {
            return XCTFail("Expected a failed outcome")
        }
        XCTAssertTrue(reason.contains("exit status 3"), reason)
        XCTAssertTrue(try String(contentsOfFile: logPath, encoding: .utf8).contains("Error: cask is broken"))
    }

    // MARK: - Signer pinning

    func testUpdateSignatureMustComeFromTheRunningAppsTeam() async throws {
        let runner = CodesignStubRunner()
        let (updater, update, _, launcher) = try await makeDirectSwapFixture(
            processRunner: runner,
            verifyCodeSignature: true,
            runningTeamIdentifier: { "ABCDE12345" }
        )
        _ = try await updater.scheduleUpdate(to: update, currentPID: Self.exitedPID)

        let requirement = "=anchor apple generic and certificate leaf[subject.OU] = \"ABCDE12345\""
        // The bundle and the embedded CLI are both checked against the same signer.
        XCTAssertEqual(runner.codesignInvocations.count, 2)
        for arguments in runner.codesignInvocations {
            XCTAssertEqual(Array(arguments.dropLast()), ["--verify", "--strict", "-R", requirement])
        }
        XCTAssertEqual(launcher.launches.count, 1)
    }

    func testUpdateFromAnotherSignerIsRejectedBeforeAnythingIsScheduled() async throws {
        let (updater, update, _, launcher) = try await makeDirectSwapFixture(
            processRunner: CodesignStubRunner(codesignExitCode: 3),
            verifyCodeSignature: true,
            runningTeamIdentifier: { "ABCDE12345" }
        )
        do {
            _ = try await updater.scheduleUpdate(to: update, currentPID: Self.exitedPID)
            XCTFail("Expected the signature check to reject the update")
        } catch let error as AppSelfUpdateError {
            guard case .bundleVerificationFailed = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertTrue(launcher.launches.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: updater.pendingUpdateURL.path))
    }

    func testAnAdHocSignedBuildVerifiesWithoutASignerRequirement() async throws {
        let runner = CodesignStubRunner()
        let (updater, update, _, _) = try await makeDirectSwapFixture(
            processRunner: runner,
            verifyCodeSignature: true,
            runningTeamIdentifier: { nil }
        )
        _ = try await updater.scheduleUpdate(to: update, currentPID: Self.exitedPID)
        XCTAssertFalse(runner.codesignInvocations.isEmpty)
        for arguments in runner.codesignInvocations {
            XCTAssertEqual(Array(arguments.dropLast()), ["--verify", "--strict"])
        }
    }

    func testSigningRequirementRejectsAnythingThatIsNotATeamIdentifier() {
        XCTAssertEqual(
            AppSelfUpdater.signingRequirement(teamIdentifier: "ABCDE12345"),
            "anchor apple generic and certificate leaf[subject.OU] = \"ABCDE12345\""
        )
        XCTAssertNil(AppSelfUpdater.signingRequirement(teamIdentifier: ""))
        XCTAssertNil(AppSelfUpdater.signingRequirement(teamIdentifier: "ABC\" or anchor apple"))
    }

    // MARK: - Payload updates while an app update is pending

    func testPayloadUpdatesAreComparedWithTheRunningVersionsReleaseWhileAnAppUpdateIsPending() async throws {
        let cacheDir = tempRoot.appendingPathComponent("cache", isDirectory: true)
        let latestURL = URL(string: "https://example.test/releases/latest/payloads-manifest.json")!
        let versionedURL = URL(string: "https://example.test/releases/v0.2.3/payloads-manifest.json")!
        let v023Hook = Data("V023-HOOK".utf8)
        let v030Hook = Data("V030-HOOK".utf8)
        func index(_ version: String, hook: Data) -> PayloadIndex {
            PayloadIndex(
                version: version,
                releaseTag: "v\(version)",
                artifacts: [
                    AthenaHookManager.dylibName: PayloadArtifact(
                        fileName: AthenaHookManager.dylibName,
                        url: "https://example.test/v\(version)/\(AthenaHookManager.dylibName)",
                        sha256: PayloadRepository.sha256Hex(of: hook)
                    ),
                ]
            )
        }
        let repo = PayloadRepository(
            cacheDirectory: cacheDir,
            indexURL: latestURL,
            payloadIndexURL: versionedURL,
            currentAppVersion: "0.2.3",
            http: StubHTTPFetcher(responses: [
                versionedURL.absoluteString: try JSONEncoder().encode(index("0.2.3", hook: v023Hook)),
                latestURL.absoluteString: try JSONEncoder().encode(index("0.3.0", hook: v030Hook)),
            ])
        )
        let hookManager = AthenaHookManager(
            runtimeBuildDirectory: tempRoot.appendingPathComponent("empty-build", isDirectory: true),
            fallbackCacheDirectory: cacheDir,
            home: fakeHome
        )
        try FileManager.default.createDirectory(at: hookManager.pluginsDirectory, withIntermediateDirectories: true)

        // The installed hook is the one this app version ships: v0.3.0's hook is not on offer
        // until the app itself is updated, so it must not be listed.
        try v023Hook.write(to: hookManager.installedDylibURL)
        let current = try await repo.checkUpdates(entries: [], hookManager: hookManager)
        XCTAssertEqual(current.appUpdate?.latestVersion, "0.3.0")
        XCTAssertEqual(current.updates, [])

        // An installed hook older than this app version's own release is still reported, and
        // names the release it can actually be downloaded from.
        try Data("ANCIENT-HOOK".utf8).write(to: hookManager.installedDylibURL)
        let stale = try await repo.checkUpdates(entries: [], hookManager: hookManager)
        XCTAssertEqual(stale.updates.map(\.targetId), ["athena-engine-hook"])
        XCTAssertEqual(stale.updates.first?.releaseTag, "v0.2.3")
        XCTAssertEqual(stale.updates.first?.latestSha256Prefix, String(PayloadRepository.sha256Hex(of: v023Hook).prefix(8)))
    }

    // MARK: - Source provenance & local dev build reconciliation

    func testCheckUpdatesIgnoresTimestampOnlyRebuildWithMatchingSourceSha256() async throws {
        let cacheDir = tempRoot.appendingPathComponent("cache", isDirectory: true)
        let v1Bytes = Data("SIGNED-HOOK-RUN-1".utf8)
        let v2Bytes = Data("SIGNED-HOOK-RUN-2-DIFFERENT-TIMESTAMP".utf8)
        let unchangedSourceHash = String(repeating: "c", count: 64)
        let changedSourceHash = String(repeating: "d", count: 64)

        let v1URL = URL(string: "https://example.test/releases/v0.3.0/payloads-manifest.json")!
        let v2URL = URL(string: "https://example.test/releases/v0.3.1/payloads-manifest.json")!
        let v3URL = URL(string: "https://example.test/releases/v0.3.2/payloads-manifest.json")!
        let v1BinURL = "https://example.test/v0.3.0/\(AthenaHookManager.dylibName)"

        let v1Index = PayloadIndex(
            version: "0.3.0",
            releaseTag: "v0.3.0",
            artifacts: [
                AthenaHookManager.dylibName: PayloadArtifact(
                    fileName: AthenaHookManager.dylibName,
                    url: v1BinURL,
                    sha256: PayloadRepository.sha256Hex(of: v1Bytes),
                    sourceSha256: unchangedSourceHash
                ),
            ]
        )
        let v2Index = PayloadIndex(
            version: "0.3.1",
            releaseTag: "v0.3.1",
            artifacts: [
                AthenaHookManager.dylibName: PayloadArtifact(
                    fileName: AthenaHookManager.dylibName,
                    url: "https://example.test/v0.3.1/\(AthenaHookManager.dylibName)",
                    sha256: PayloadRepository.sha256Hex(of: v2Bytes),
                    sourceSha256: unchangedSourceHash
                ),
            ]
        )
        let v3Index = PayloadIndex(
            version: "0.3.2",
            releaseTag: "v0.3.2",
            artifacts: [
                AthenaHookManager.dylibName: PayloadArtifact(
                    fileName: AthenaHookManager.dylibName,
                    url: "https://example.test/v0.3.2/\(AthenaHookManager.dylibName)",
                    sha256: PayloadRepository.sha256Hex(of: v2Bytes),
                    sourceSha256: changedSourceHash
                ),
            ]
        )

        let http = StubHTTPFetcher(responses: [
            v1URL.absoluteString: try JSONEncoder().encode(v1Index),
            v2URL.absoluteString: try JSONEncoder().encode(v2Index),
            v3URL.absoluteString: try JSONEncoder().encode(v3Index),
            v1BinURL: v1Bytes,
        ])

        // 1. Download v0.3.0 hook (records provenance: v1Bytes -> unchangedSourceHash) and deploy it.
        let repoV1 = PayloadRepository(cacheDirectory: cacheDir, indexURL: v1URL, currentAppVersion: "0.3.0", http: http)
        _ = try await repoV1.syncPayloads(names: [AthenaHookManager.dylibName])

        let hookManager = AthenaHookManager(
            runtimeBuildDirectory: tempRoot.appendingPathComponent("empty-build", isDirectory: true),
            fallbackCacheDirectory: cacheDir,
            home: fakeHome
        )
        try FileManager.default.createDirectory(at: hookManager.pluginsDirectory, withIntermediateDirectories: true)
        try v1Bytes.write(to: hookManager.installedDylibURL)

        // 2. Under v0.3.1 (different binary bytes due to signing timestamp, identical sourceSha256):
        //    must NOT be reported as an update.
        let repoV2 = PayloadRepository(cacheDirectory: cacheDir, indexURL: v2URL, currentAppVersion: "0.3.1", http: http)
        let reportV2 = try await repoV2.checkUpdates(entries: [], hookManager: hookManager)
        XCTAssertEqual(reportV2.updates, [])

        // 3. Under v0.3.2 (sourceSha256 actually changed): MUST be reported as an update.
        let repoV3 = PayloadRepository(cacheDirectory: cacheDir, indexURL: v3URL, currentAppVersion: "0.3.2", http: http)
        let reportV3 = try await repoV3.checkUpdates(entries: [], hookManager: hookManager)
        XCTAssertEqual(reportV3.updates.map(\.targetId), ["athena-engine-hook"])
        XCTAssertEqual(reportV3.updates.first?.isLocalDevBuild, false)
    }

    func testCheckUpdatesFlagsLocalDevBuildAndApplyReleasePayloadsRestoresCanonicalBinary() async throws {
        let root = tempRoot.appendingPathComponent("checkout", isDirectory: true)
        let localBuildDir = root.appendingPathComponent("runtime/build", isDirectory: true)
        let cacheDir = tempRoot.appendingPathComponent("cache", isDirectory: true)
        let gameDir = tempRoot.appendingPathComponent("game", isDirectory: true)
        try FileManager.default.createDirectory(at: localBuildDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: gameDir, withIntermediateDirectories: true)

        let devBytes = Data("LOCAL-DEV-D3D12-BROKEN-EXPERIMENT".utf8)
        let canonicalBytes = Data("CANONICAL-RELEASE-D3D12-V030".utf8)
        try devBytes.write(to: localBuildDir.appendingPathComponent("d3d12-fh6.dll"))
        try devBytes.write(to: gameDir.appendingPathComponent("d3d12.dll"))

        let indexURL = URL(string: "https://example.test/releases/v0.3.0/payloads-manifest.json")!
        let binURL = "https://example.test/releases/v0.3.0/d3d12-fh6.dll"
        let index = PayloadIndex(
            version: "0.3.0",
            releaseTag: "v0.3.0",
            artifacts: [
                "d3d12-fh6.dll": PayloadArtifact(
                    fileName: "d3d12-fh6.dll",
                    url: binURL,
                    sha256: PayloadRepository.sha256Hex(of: canonicalBytes)
                ),
            ]
        )
        let http = StubHTTPFetcher(responses: [
            indexURL.absoluteString: try JSONEncoder().encode(index),
            binURL: canonicalBytes,
        ])

        let manifest = GameManifest(
            id: "forza-horizon-6",
            title: "Forza Horizon 6",
            steamAppId: 2483190,
            executable: "ForzaHorizon6.exe",
            supportTier: .verified,
            graphicsBackend: "D3DMetal 4",
            summary: "FH6",
            strategy: .declarative,
            payloads: [FilePayload(source: "d3d12-fh6.dll", destination: "d3d12.dll")]
        )
        let installation = InstalledGame(steamAppId: 2483190, name: "Forza Horizon 6", installDirectory: gameDir)
        let entry = LibraryEntry(
            manifest: manifest,
            installation: installation,
            fixStatus: .installed,
            activeProfile: nil,
            recommendedProfile: HardwarePresetResolver.Resolution(profile: GameProfile(appId: 2483190), appliedRuleIds: [])
        )

        let repo = PayloadRepository(
            localBuildDirectory: localBuildDir,
            cacheDirectory: cacheDir,
            indexURL: indexURL,
            currentAppVersion: "0.3.0",
            http: http
        )
        let hookMgr = AthenaHookManager(runtimeBuildDirectory: localBuildDir, fallbackCacheDirectory: cacheDir, home: fakeHome)

        // Deployed file matches runtime/build/ -> flagged with isLocalDevBuild = true
        let before = try await repo.checkUpdates(entries: [entry], hookManager: hookMgr)
        XCTAssertEqual(before.updates.count, 1)
        XCTAssertEqual(before.updates.first?.targetId, "forza-horizon-6")
        XCTAssertEqual(before.updates.first?.isLocalDevBuild, true)

        // applyReleasePayloads bypasses runtime/build/ and restores the canonical release binary
        let locations = AthenaLocations(root: root, payloadCacheDirectory: cacheDir)
        let runnerStack = RunnerStackStrategy(runtimeDirectory: localBuildDir, fallbackRuntimeDirectory: cacheDir)
        let coordinator = InstallCoordinator(strategies: [
            .declarative: DeclarativeManifestStrategy(runtimeDirectory: localBuildDir, fallbackRuntimeDirectory: cacheDir),
            .runnerStack: runnerStack,
        ])
        let services = AthenaServices(
            locations: locations,
            engine: AthenaEngine(
                catalog: GameCatalog(manifests: [manifest]),
                discovery: SteamLibraryScanner(steamRoots: []),
                profileStore: ProfileStore(profilesDirectory: AthenaIdentity.profilesDirectory(home: fakeHome)),
                coordinator: coordinator,
                hookManager: hookMgr
            ),
            steamConfig: SteamConfigManager(steamRoot: fakeHome),
            hookManager: hookMgr,
            payloadRepository: repo,
            updateAgent: UpdateAgentManager(home: fakeHome),
            runnerStack: runnerStack,
            readinessChecker: SystemReadinessChecker(home: fakeHome),
            home: fakeHome
        )

        let result = try await services.applyReleasePayloads(for: entry)
        XCTAssertTrue(result.succeeded, result.message)
        XCTAssertEqual(try Data(contentsOf: gameDir.appendingPathComponent("d3d12.dll")), canonicalBytes)

        // Now that the canonical release binary is installed, checkUpdates reports zero differences!
        let after = try await repo.checkUpdates(entries: [entry], hookManager: hookMgr)
        XCTAssertEqual(after.updates, [])
    }

    func testAvailableUpdateItemDecodesLegacyJSONWithoutIsLocalDevBuild() throws {
        let legacyJSON = """
        {
          "fileName": "d3d12-fh6.dll",
          "installedSha256Prefix": "11629fcb",
          "latestSha256Prefix": "7ca0ed8b",
          "releaseTag": "v0.3.0",
          "targetId": "forza-horizon-6",
          "targetTitle": "Forza Horizon 6"
        }
        """
        let decoded = try JSONDecoder().decode(AvailableUpdateItem.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.targetId, "forza-horizon-6")
        XCTAssertFalse(decoded.isLocalDevBuild)
    }
}
