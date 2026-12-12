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
        XCTAssertTrue(script.contains("/usr/bin/open -n"))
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
        XCTAssertTrue(script.contains("/usr/bin/open -n"))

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
}
