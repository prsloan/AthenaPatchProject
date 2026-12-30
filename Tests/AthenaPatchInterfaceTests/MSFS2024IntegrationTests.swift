// AthenaPatchInterfaceTests -- Unit tests for MSFS 2024 RunnerStackStrategy, archive extraction,
// optional UserCfg.opt presets, MSFSLogAnalyzer, and AsoboCrashDiagnoser.
// SPDX-License-Identifier: GPL-3.0-or-later

import Compression
import CryptoKit
import Foundation
import XCTest
@testable import AthenaPatchInterface

private struct StubVPilotProcessRunner: ProcessRunning {
    let prefixURL: URL

    func run(executable: String, arguments: [String], environment: [String: String]) async -> ProcessResult {
        let fm = FileManager.default
        if arguments.first == "wineboot" {
            let syswow = prefixURL.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)
            try? fm.createDirectory(at: syswow, withIntermediateDirectories: true)
            try? Data("stock-wine-resampledmo".utf8).write(to: syswow.appendingPathComponent("resampledmo.dll"))
            try? Data("WINE REGISTRY Version 2\n".utf8).write(to: prefixURL.appendingPathComponent("system.reg"))
        } else if arguments.contains("/S") {
            let vpDir = prefixURL.appendingPathComponent("drive_c/users/crossover/AppData/Local/vPilot", isDirectory: true)
            try? fm.createDirectory(at: vpDir, withIntermediateDirectories: true)
            try? Data("MZ-fake-vpilot".utf8).write(to: vpDir.appendingPathComponent("vPilot.exe"))
        }
        return ProcessResult(exitCode: 0, output: "ok")
    }

    func launchDetached(executable: String, arguments: [String], environment: [String: String], currentDirectory: URL?) throws {}
}

/// Wraps `StubVPilotProcessRunner` and records every command it is asked to run.
private final class RecordingVPilotProcessRunner: ProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private let stub: StubVPilotProcessRunner
    private var recorded: [[String]] = []

    init(prefixURL: URL) {
        stub = StubVPilotProcessRunner(prefixURL: prefixURL)
    }

    /// Executable followed by its arguments, one entry per command, in call order.
    var commands: [[String]] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    private func record(_ command: [String]) {
        lock.lock()
        defer { lock.unlock() }
        recorded.append(command)
    }

    func run(executable: String, arguments: [String], environment: [String: String]) async -> ProcessResult {
        record([executable] + arguments)
        return await stub.run(executable: executable, arguments: arguments, environment: environment)
    }

    func launchDetached(executable: String, arguments: [String], environment: [String: String], currentDirectory: URL?) throws {
        record([executable] + arguments)
    }
}

private struct StubArchiveFetcher: HTTPFetching {
    let responses: [URL: Data]

    func fetchData(from url: URL) async throws -> Data {
        guard let data = responses[url] else {
            throw PayloadRepositoryError.httpStatus(statusCode: 404, url: url.absoluteString)
        }
        return data
    }
}

final class MSFS2024IntegrationTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("athena-msfs2024-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - RunnerStackStrategy

    func testRunnerStackStatusTreatsAnUndownloadedPayloadAsNotPatchedRatherThanAnError() async throws {
        let fm = FileManager.default
        let appId: UInt32 = 2537590
        let launchersDir = tempRoot.appendingPathComponent("launchers", isDirectory: true)
        let sharedRunner = tempRoot.appendingPathComponent("shared-runner", isDirectory: true)
        let runnerDir = launchersDir.appendingPathComponent("\(appId)/runner", isDirectory: true)
        try fm.createDirectory(at: sharedRunner.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try fm.createDirectory(at: sharedRunner.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)
        try fm.createDirectory(at: runnerDir.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: runnerDir.appendingPathComponent("bin"),
            withDestinationURL: sharedRunner.appendingPathComponent("bin")
        )
        let stock = Data("stock-ntdll-so".utf8)
        let deployedURL = runnerDir.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so")
        try stock.write(to: sharedRunner.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so"))
        try stock.write(to: deployedURL)

        // No pinned SHA-256 and nothing staged or downloaded: there is nothing to compare with.
        let manifest = GameManifest(
            id: "msfs-2024",
            title: "Microsoft Flight Simulator 2024",
            steamAppId: appId,
            executable: "FlightSimulator2024.exe",
            supportTier: .playable,
            graphicsBackend: "vkd3d-proton + MoltenVK",
            summary: "Test MSFS stack",
            strategy: .runnerStack,
            payloads: [
                FilePayload(source: "msfs2024/ntdll.so", destination: "lib/wine/aarch64-unix/ntdll.so", targetScope: .notProtonRunner),
            ]
        )
        let installation = InstalledGame(
            steamAppId: appId, name: "MSFS 2024", installDirectory: tempRoot.appendingPathComponent("MSFS2024")
        )
        let strategy = RunnerStackStrategy(
            runtimeDirectory: tempRoot.appendingPathComponent("runtime", isDirectory: true),
            notProtonLaunchersDirectory: launchersDir,
            darwinUserCacheDirectory: tempRoot.appendingPathComponent("darwin-cache", isDirectory: true),
            isProcessRunning: { _ in false }
        )

        // NotProton's own file: nothing has been deployed.
        let stockStatus = await strategy.status(for: manifest, installation: installation)
        XCTAssertEqual(stockStatus, .notInstalled)

        // Anything else was put there by an earlier install and cannot be verified yet.
        try Data("deployed-earlier".utf8).write(to: deployedURL)
        let deployedStatus = await strategy.status(for: manifest, installation: installation)
        XCTAssertEqual(
            deployedStatus,
            .partiallyInstalled(reason: "lib/wine/aarch64-unix/ntdll.so cannot be checked until msfs2024/ntdll.so is downloaded")
        )
    }

    func testRunnerStackInstallMaterializesSymlinkPreservesCacheAndRestoresStock() async throws {
        let runtimeDir = tempRoot.appendingPathComponent("runtime", isDirectory: true)
        let launchersDir = tempRoot.appendingPathComponent("launchers", isDirectory: true)
        let sharedRunner = tempRoot.appendingPathComponent("shared-runner", isDirectory: true)
        let cacheRoot = tempRoot.appendingPathComponent("darwin-cache", isDirectory: true)
        let gameDir = tempRoot.appendingPathComponent("MSFS2024", isDirectory: true)
        let pfxDir = tempRoot.appendingPathComponent("pfx", isDirectory: true)

        let fm = FileManager.default
        let appId: UInt32 = 2537590
        let runnerDir = launchersDir.appendingPathComponent("\(appId)/runner", isDirectory: true)

        // Build mock NotProton shared runner
        try fm.createDirectory(at: sharedRunner.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try fm.createDirectory(at: sharedRunner.appendingPathComponent("lib/aarch64"), withIntermediateDirectories: true)
        try fm.createDirectory(at: sharedRunner.appendingPathComponent("lib/wine/aarch64-windows"), withIntermediateDirectories: true)
        try fm.createDirectory(at: sharedRunner.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)

        let stockMvk = Data("stock-moltenvk".utf8)
        let stockXta = Data("stock-xtajit".utf8)
        let stockNtdll = Data("stock-ntdll-so".utf8)
        try stockMvk.write(to: sharedRunner.appendingPathComponent("lib/aarch64/libMoltenVK.dylib"))
        try stockXta.write(to: sharedRunner.appendingPathComponent("lib/wine/aarch64-windows/xtajit64.dll"))
        try stockNtdll.write(to: sharedRunner.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so"))

        // Build per-game runner clone: bin and lib/aarch64 symlinked to sharedRunner, wine dirs local
        try fm.createDirectory(at: runnerDir.appendingPathComponent("lib/wine/aarch64-windows"), withIntermediateDirectories: true)
        try fm.createDirectory(at: runnerDir.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: runnerDir.appendingPathComponent("bin"),
            withDestinationURL: sharedRunner.appendingPathComponent("bin")
        )
        try fm.createSymbolicLink(
            at: runnerDir.appendingPathComponent("lib/aarch64"),
            withDestinationURL: sharedRunner.appendingPathComponent("lib/aarch64")
        )
        try stockXta.write(to: runnerDir.appendingPathComponent("lib/wine/aarch64-windows/xtajit64.dll"))
        // Put an unknown custom ntdll.so to verify preservation into athena-saved/
        let customOldNtdll = Data("unknown-custom-ntdll".utf8)
        try customOldNtdll.write(to: runnerDir.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so"))

        // Prefix system32 + game dir + existing MoltenVK hb5 cache
        try fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: pfxDir.appendingPathComponent("drive_c/windows/system32"), withIntermediateDirectories: true)
        try stockXta.write(to: pfxDir.appendingPathComponent("drive_c/windows/system32/xtajit64.dll"))

        let mvkCacheDir = cacheRoot.appendingPathComponent("highball/FlightSimulator2024.exe", isDirectory: true)
        try fm.createDirectory(at: mvkCacheDir, withIntermediateDirectories: true)
        try Data("hb5-pipeline-cache".utf8).write(to: mvkCacheDir.appendingPathComponent("moltenvk-test-hb5-01.bin"))

        // Staged patched payloads
        try fm.createDirectory(at: runtimeDir.appendingPathComponent("msfs2024"), withIntermediateDirectories: true)
        let patchedMvk = Data("patched-moltenvk-hb5".utf8)
        let patchedXta = Data("patched-xtajit-keepafp".utf8)
        let patchedNtdll = Data("patched-ntdll-localtimer".utf8)
        try patchedMvk.write(to: runtimeDir.appendingPathComponent("msfs2024/libMoltenVK.dylib"))
        try patchedXta.write(to: runtimeDir.appendingPathComponent("msfs2024/xtajit64.dll"))
        try patchedNtdll.write(to: runtimeDir.appendingPathComponent("msfs2024/ntdll.so"))

        let manifest = GameManifest(
            id: "msfs-2024",
            title: "Microsoft Flight Simulator 2024",
            steamAppId: appId,
            executable: "FlightSimulator2024.exe",
            supportTier: .playable,
            graphicsBackend: "vkd3d-proton + MoltenVK",
            summary: "Test MSFS stack",
            strategy: .runnerStack,
            payloads: [
                FilePayload(source: "msfs2024/libMoltenVK.dylib", destination: "lib/aarch64/libMoltenVK.dylib", targetScope: .notProtonRunner, sha256: sha256(patchedMvk)),
                FilePayload(source: "msfs2024/xtajit64.dll", destination: "lib/wine/aarch64-windows/xtajit64.dll", targetScope: .notProtonRunner, sha256: sha256(patchedXta)),
                FilePayload(source: "msfs2024/xtajit64.dll", destination: "windows/system32/xtajit64.dll", targetScope: .winePrefix, sha256: sha256(patchedXta)),
                FilePayload(source: "msfs2024/ntdll.so", destination: "lib/wine/aarch64-unix/ntdll.so", targetScope: .notProtonRunner, sha256: sha256(patchedNtdll)),
            ],
            runnerStack: RunnerStackConfig(
                materializePaths: ["lib/aarch64"],
                moltenVKCacheFormat: "hb5",
                moltenVKCacheSubpath: "highball/FlightSimulator2024.exe"
            )
        )
        let installation = InstalledGame(steamAppId: appId, name: "MSFS 2024", installDirectory: gameDir, compatDataPrefix: pfxDir)

        // 1. Refuse install while game is running
        let runningStrategy = RunnerStackStrategy(
            runtimeDirectory: runtimeDir,
            notProtonLaunchersDirectory: launchersDir,
            darwinUserCacheDirectory: cacheRoot,
            isProcessRunning: { _ in true }
        )
        let blocked = await runningStrategy.install(manifest: manifest, installation: installation)
        XCTAssertFalse(blocked.succeeded)
        XCTAssertTrue(blocked.message.contains("currently running"))

        // 2. Install cleanly when game is stopped
        let strategy = RunnerStackStrategy(
            runtimeDirectory: runtimeDir,
            notProtonLaunchersDirectory: launchersDir,
            darwinUserCacheDirectory: cacheRoot,
            isProcessRunning: { _ in false }
        )
        let preInspect = strategy.inspect(manifest: manifest, installation: installation)
        XCTAssertTrue(preInspect.runnerCloneExists)
        XCTAssertEqual(preInspect.materializedDirectories["lib/aarch64"], false)
        XCTAssertEqual(preInspect.activeCacheFileCount, 1)

        let installRes = await strategy.install(manifest: manifest, installation: installation)
        XCTAssertTrue(installRes.succeeded, installRes.message)

        // Shared runner MUST remain untouched!
        XCTAssertEqual(try Data(contentsOf: sharedRunner.appendingPathComponent("lib/aarch64/libMoltenVK.dylib")), stockMvk)
        // Per-game runner + prefix MUST have patched payloads
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/aarch64/libMoltenVK.dylib")), patchedMvk)
        XCTAssertEqual(try Data(contentsOf: pfxDir.appendingPathComponent("drive_c/windows/system32/xtajit64.dll")), patchedXta)
        // lib/aarch64.shared-link preserved and directory materialized
        let postInspect = strategy.inspect(manifest: manifest, installation: installation)
        XCTAssertEqual(postInspect.materializedDirectories["lib/aarch64"], true)
        XCTAssertEqual(postInspect.savedCacheFileCount, 1)

        // Unknown custom ntdll.so was preserved in athena-saved/
        let savedPrefix = String(sha256(customOldNtdll).prefix(8))
        let savedPath = launchersDir.appendingPathComponent("\(appId)/athena-saved/\(savedPrefix)-ntdll.so")
        XCTAssertTrue(fm.fileExists(atPath: savedPath.path))

        let statusAfterInstall = await strategy.status(for: manifest, installation: installation)
        XCTAssertEqual(statusAfterInstall, .installed)

        // 3. Restore stock from shared runner
        let restoreRes = await strategy.restore(manifest: manifest, installation: installation)
        XCTAssertTrue(restoreRes.succeeded, restoreRes.message)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/aarch64/libMoltenVK.dylib")), stockMvk)
        XCTAssertEqual(try Data(contentsOf: pfxDir.appendingPathComponent("drive_c/windows/system32/xtajit64.dll")), stockXta)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so")), stockNtdll)

        let statusAfterRestore = await strategy.status(for: manifest, installation: installation)
        XCTAssertEqual(statusAfterRestore, .notInstalled)
    }

    // MARK: - PayloadRepository Archive Extraction

    func testPayloadRepositorySyncManifestArchiveVerifiesAndExtracts() async throws {
        let srcStage = tempRoot.appendingPathComponent("src-stage/msfs2024", isDirectory: true)
        let cacheDir = tempRoot.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: srcStage, withIntermediateDirectories: true)

        let fileAData = Data("msfs-ntdll-binary".utf8)
        let fileBData = Data("msfs-mvk-binary".utf8)
        try fileAData.write(to: srcStage.appendingPathComponent("ntdll.so"))
        try fileBData.write(to: srcStage.appendingPathComponent("libMoltenVK.dylib"))

        let tarURL = tempRoot.appendingPathComponent("msfs2024-fex-stack.tar.gz")
        let runner = SystemProcessRunner()
        let tarRes = await runner.run(
            executable: "/usr/bin/tar",
            arguments: ["-czf", tarURL.path, "-C", tempRoot.appendingPathComponent("src-stage").path, "msfs2024"],
            environment: [:]
        )
        XCTAssertEqual(tarRes.exitCode, 0, tarRes.output)
        let archiveData = try Data(contentsOf: tarURL)

        let indexURL = URL(string: "https://example.invalid/payloads-manifest.json")!
        let archiveRemoteURL = URL(string: "https://example.invalid/msfs2024-fex-stack.tar.gz")!
        let index = PayloadIndex(
            version: "0.1.0",
            releaseTag: "v0.1.0",
            artifacts: [
                "msfs2024-fex-stack.tar.gz": PayloadArtifact(
                    fileName: "msfs2024-fex-stack.tar.gz",
                    url: archiveRemoteURL.absoluteString,
                    sha256: sha256(archiveData),
                    sizeBytes: archiveData.count
                )
            ]
        )
        let indexData = try JSONEncoder().encode(index)

        let repo = PayloadRepository(
            localBuildDirectory: nil,
            cacheDirectory: cacheDir,
            indexURL: indexURL,
            http: StubArchiveFetcher(responses: [
                indexURL: indexData,
                archiveRemoteURL: archiveData,
            ])
        )

        let manifest = GameManifest(
            id: "msfs-2024",
            title: "MSFS 2024",
            steamAppId: 2537590,
            executable: "FlightSimulator2024.exe",
            supportTier: .playable,
            graphicsBackend: "vkd3d-proton + MoltenVK",
            summary: "Archive test",
            strategy: .runnerStack,
            payloads: [
                FilePayload(source: "msfs2024/ntdll.so", destination: "lib/wine/aarch64-unix/ntdll.so", targetScope: .notProtonRunner, sha256: sha256(fileAData)),
                FilePayload(source: "msfs2024/libMoltenVK.dylib", destination: "lib/aarch64/libMoltenVK.dylib", targetScope: .notProtonRunner, sha256: sha256(fileBData)),
            ],
            payloadArchive: "msfs2024-fex-stack.tar.gz"
        )

        let firstSync = try await repo.syncManifestPayloads(for: manifest)
        XCTAssertEqual(firstSync.count, 2)
        XCTAssertTrue(firstSync.allSatisfy { $0.action == .downloaded })
        XCTAssertEqual(try Data(contentsOf: cacheDir.appendingPathComponent("msfs2024/ntdll.so")), fileAData)

        // Second sync sees cached SHA-256 matches and skips download
        let secondSync = try await repo.syncManifestPayloads(for: manifest)
        XCTAssertTrue(secondSync.allSatisfy { $0.action == .alreadyUpToDate })
    }

    // MARK: - MSFSUserCfgManager

    func testUserCfgPresetApplyPreservesDisplayAndPackagesAndRestoresBackup() throws {
        let sampleUserCfg = """
        Version 66
        {Video
        \tAdapter "Apple M5 Pro"
        \tResolution 1512 866
        \tAntiAliasing TAA
        \tFSRMode BALANCED
        \tVSync 1
        \tFrameLimiter 60
        }
        {Graphics
        \tVersion 2.1.0
        \tPreset High
        \t{Texture
        \t\tMaxAnisotropy 8
        \t\tQuality 1
        \t}
        \t{Terrain
        \t\tLoDFactor 1.000000
        \t}
        \t{ObjectsLoD
        \t\tLoDFactor 1.000000
        \t}
        \t{RaytracedShadows
        \t\tEnabled 1
        \t}
        \t{Shadows
        \t\tMaxSliceCount 4
        \t\tSize 1536
        \t}
        \t{Traffic
        \t\tAircraftTrafficQuantity 2
        \t\tParkedAircraftQuantity 2
        \t}
        }
        {GraphicsVR
        \tVersion 2.1.0
        \tPreset VRMedium
        \t{RaytracedShadows
        \t\tEnabled 0
        \t}
        }
        InstalledPackagesPath "C:\\users\\crossover\\AppData\\Roaming\\Microsoft Flight Simulator 2024\\Packages"
        """

        let cfgURL = tempRoot.appendingPathComponent("UserCfg.opt")
        try Data(sampleUserCfg.utf8).write(to: cfgURL)

        let manager = MSFSUserCfgManager()
        let initial = manager.inspect(at: cfgURL)
        XCTAssertTrue(initial.exists)
        XCTAssertFalse(initial.hasBackup)
        XCTAssertEqual(initial.currentPreset, "High")
        XCTAssertEqual(initial.raytracedShadows, true)
        XCTAssertEqual(initial.vsync, true)

        // Apply Medium preset
        let med = try manager.applyPreset(.medium, at: cfgURL)
        XCTAssertTrue(med.hasBackup)
        XCTAssertEqual(med.currentPreset, "Medium")
        XCTAssertEqual(med.matchedAthenaPreset, .medium)
        XCTAssertEqual(med.raytracedShadows, false)
        XCTAssertEqual(med.vsync, false)
        XCTAssertEqual(med.frameLimiter, 0)
        XCTAssertEqual(med.terrainLoD, 0.75)
        XCTAssertEqual(med.airTrafficQuantity, -1)
        XCTAssertEqual(med.parkedAircraftQuantity, -1)
        XCTAssertFalse(med.simulatedAirTrafficEnabled)
        // Display, AA/FSR, and Packages path MUST stay untouched
        XCTAssertEqual(med.antiAliasing, "TAA")
        XCTAssertEqual(med.fsrMode, "BALANCED")
        XCTAssertEqual(med.installedPackagesPath, "C:\\users\\crossover\\AppData\\Roaming\\Microsoft Flight Simulator 2024\\Packages")
        let medRaw = try String(contentsOf: cfgURL, encoding: .utf8)
        XCTAssertTrue(medRaw.contains("Adapter \"Apple M5 Pro\""))
        XCTAssertTrue(medRaw.contains("Resolution 1512 866"))
        XCTAssertTrue(medRaw.contains("Preset VRMedium"))

        // Apply Low preset (original backup must NOT be overwritten)
        let low = try manager.applyPreset(.low, at: cfgURL)
        XCTAssertEqual(low.currentPreset, "Low")
        XCTAssertEqual(low.terrainLoD, 0.5)

        // Restore original backup byte-for-byte
        let restored = try manager.restoreBackup(at: cfgURL)
        XCTAssertFalse(restored.hasBackup)
        XCTAssertEqual(try String(contentsOf: cfgURL, encoding: .utf8), sampleUserCfg)
    }

    // MARK: - MSFSLogAnalyzer & AsoboCrashDiagnoser

    func testMSFSLogAnalyzerAndAsoboCrashDiagnoser() {
        let sampleLog = """
        mgf-engine: app 2537590: loaded Athena Patch profile (28 env vars applied)
        hb-framestat: 31.4 fps (present=31.8ms)
        hb-framestat: 36.2 fps (present=27.6ms)
        hb-framestat: 41.0 fps (present=24.4ms)
        hb-memstat: VkDeviceMemory=9210.5 MB bufPool=160.2 MB
        """
        let summary = MSFSLogAnalyzer.parse(sampleLog, sourcePath: "/tmp/notproton-wine.log")
        XCTAssertEqual(summary.frameStatSamples, 3)
        XCTAssertEqual(summary.medianFps, 36.2)
        XCTAssertEqual(summary.peakFps, 41.0)
        XCTAssertEqual(summary.peakDeviceMemMB, 9210.5)
        XCTAssertEqual(summary.peakBufPoolMB, 160.2)
        XCTAssertEqual(summary.failedPipelineCount, 0)
        XCTAssertTrue(summary.athenaProfileLine?.contains("2537590") ?? false)

        let engine = CrashDiagnosticEngine.default()
        let diag = engine.diagnose(
            fileName: "AsoboReport-Crash.txt",
            content: "FlightSimulator2024.exe err: unimplemented function d3d12core.dll.D3D12GetInterface"
        )
        XCTAssertEqual(diag?.engineName, "Asobo")
        XCTAssertTrue(diag?.headline.contains("builtin DLL marker") ?? false)

        let dxvkDiag = engine.diagnose(
            fileName: "FlightSimulator2024.log",
            content: "Unhandled page fault on read access to 000028 at address 00006FFFFA167BB9"
        )
        XCTAssertEqual(dxvkDiag?.engineName, "Asobo")
        XCTAssertTrue(dxvkDiag?.headline.contains("DXVK_RELAX_FEATURES=1") ?? false)
        XCTAssertTrue(dxvkDiag?.headline.contains("NOTPROTON_ATHENA_2537590=1") ?? false)

        let smDiag = engine.diagnose(
            fileName: "FlightSimulator2024.log",
            content: "Shader Model 6.7 is not supported on this device, maximum shader model supported is 6.2"
        )
        XCTAssertEqual(smDiag?.engineName, "Asobo")
        XCTAssertTrue(smDiag?.headline.contains("Shader Model 6.2") ?? false)
        XCTAssertTrue(smDiag?.headline.contains("NOTPROTON_ATHENA_2537590=1") ?? false)

        let smTwoLineDiag = engine.diagnose(
            fileName: "FlightSimulator2024.log",
            content: """
            Shader Model 6.7 is not supported by this device!
            Maximum Shader Model supported is 6.2
            """
        )
        XCTAssertEqual(smTwoLineDiag?.engineName, "Asobo")
        XCTAssertTrue(smTwoLineDiag?.headline.contains("Shader Model 6.2") ?? false)

        let backtraceDiag = engine.diagnose(
            fileName: "FlightSimulator2024.log",
            content: "=>0 0x00006ffffa167bb9 in dxgi (+0x7bb9) (0x000000000011f6a0)"
        )
        XCTAssertTrue(backtraceDiag?.headline.contains("DXVK_RELAX_FEATURES=1") ?? false)
    }

    func testAsoboCrashDiagnoserIgnoresStrayFragmentsOfTheDxgiAndShaderModelCrashes() {
        let engine = CrashDiagnosticEngine.default()

        // An address that merely contains "7bb9" and a module list naming dxgi are in most logs.
        let markerDiag = engine.diagnose(
            fileName: "FlightSimulator2024.log",
            content: """
            Unimplemented function d3d12core.dll.D3D12GetInterface called at address 00006FFFFC17BB90
            PE-Wine 00006ffffa160000-00006ffffa1c8000 Deferred dxgi
            """
        )
        XCTAssertTrue(markerDiag?.headline.contains("builtin DLL marker") ?? false, markerDiag?.headline ?? "nil")

        // A page fault at that instruction that is not the null-adapter read is a different crash.
        let otherFaultDiag = engine.diagnose(
            fileName: "FlightSimulator2024.log",
            content: "Unhandled page fault on read access to 00007FFE12340000 at address 00006FFFFA167BB9"
        )
        XCTAssertFalse(otherFaultDiag?.headline.contains("DXVK_RELAX_FEATURES=1") ?? true, otherFaultDiag?.headline ?? "nil")

        // "6.2" inside an unrelated version string on another line does not make it Shader Model 6.2.
        let versionDiag = engine.diagnose(
            fileName: "FlightSimulator2024.log",
            content: """
            Shader Model 6.7 requested
            MoltenVK 1.26.2 loaded
            """
        )
        XCTAssertFalse(versionDiag?.headline.contains("Shader Model 6.2") ?? true, versionDiag?.headline ?? "nil")
    }

    // MARK: - Real Catalog Manifest Validation

    func testShippedMSFS2024ManifestValidates() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let catalog = try GameCatalog.load(from: repoRoot.appendingPathComponent("games", isDirectory: true))
        let msfs = try XCTUnwrap(catalog.manifest(forAppId: 2537590))
        XCTAssertEqual(msfs.id, "msfs-2024")
        XCTAssertEqual(msfs.steamAppId, 2537590)
        XCTAssertEqual(msfs.strategy, .runnerStack)
        XCTAssertEqual(msfs.uiExtensionId, "msfs-2024")
        XCTAssertEqual(msfs.payloads.count, 9)
        XCTAssertEqual(msfs.runnerStack?.runnerVariants?.count, 2)
        XCTAssertEqual(msfs.allPayloads.count, 49)
        if case .supported(let variant, let resolved) = msfs.runnerPayloads(forSharedRunnerName: "crossover-27.0.0.41303-fex") {
            XCTAssertEqual(variant?.label, "CrossOver Preview 41303 (ARM64)")
            XCTAssertEqual(resolved.count, 29)
        } else {
            XCTFail("Expected crossover-27.0.0.41303-fex to be supported")
        }
        if case .supported(let variant, let resolved) = msfs.runnerPayloads(forSharedRunnerName: "crossover-27.0.0.41428-fex") {
            XCTAssertEqual(variant?.label, "CrossOver Preview 41428 (ARM64)")
            XCTAssertEqual(variant?.payloadArchive, "msfs2024-fex-41428-stack.tar.gz")
            XCTAssertEqual(resolved.count, 29)
        } else {
            XCTFail("Expected crossover-27.0.0.41428-fex to be supported")
        }
        if case .unsupported(let active, let supportedLabels) = msfs.runnerPayloads(forSharedRunnerName: "crossover-27.0.0.99999-fex") {
            XCTAssertEqual(active, "crossover-27.0.0.99999-fex")
            XCTAssertEqual(supportedLabels, ["CrossOver Preview 41303 (ARM64)", "CrossOver Preview 41428 (ARM64)"])
        } else {
            XCTFail("Expected unknown runner crossover-27.0.0.99999-fex to be unsupported")
        }
        XCTAssertEqual(msfs.payloadArchive, "msfs2024-fex-stack.tar.gz")
        XCTAssertEqual(msfs.runnerStack?.moltenVKCacheFormat, "hb7")
        XCTAssertEqual(msfs.defaultEnv["NOTPROTON_ATHENA_2537590"], "1")
        XCTAssertEqual(msfs.defaultEnv["NOTPROTON_ENV_JSC_useJIT"], "false")
        XCTAssertEqual(msfs.defaultEnv["CX_GRAPHICS_BACKEND"], "wined3d")
        XCTAssertEqual(
            SteamConfigManager.minimalLaunchOptions(for: msfs, useAthenaHook: true),
            "WINEMSYNC=1 NOTPROTON_ENV_WINEDEBUG=-all NOTPROTON_ENV_JSC_useJIT=false NOTPROTON_ATHENA_2537590=1 %command%"
        )
        try msfs.validate()

        // Verify NotProton FEX per-game plugin conf rendering stays within NotProton's 16-env limit
        // and never emits mixed-case NOTPROTON_ENV_* keys (which NotProton's plugin envok() rejects).
        let profile = GameProfile(appId: 2537590, values: msfs.defaultEnv)
        let conf = AthenaHookManager.renderGameProfileConf(for: msfs, profile: profile)
        XCTAssertFalse(conf.contains("JSC_useJIT"))
        XCTAssertTrue(conf.contains("[NOTPROTON_ATHENA_2537590]"))
        XCTAssertTrue(conf.contains("apps = 2537590"))
        XCTAssertTrue(conf.contains("inject = 1"))
        XCTAssertTrue(conf.contains("prelaunch = Library/Application Support/notproton/plugins/athena-prelaunch-2537590.sh"))
        XCTAssertTrue(conf.contains("overrides = d3d12,d3d12core,dxgi,d3d11,d3d10core=n,b;gameoverlayrenderer64,gameoverlayrenderer=d"))
        XCTAssertTrue(conf.contains("env = CX_GRAPHICS_BACKEND=wined3d"))
        XCTAssertTrue(conf.contains("env = DXVK_RELAX_FEATURES=1"))
        XCTAssertTrue(conf.contains("env = HB_FEX_MAPJIT=1"))
        // Seven settings are the stack binaries' own defaults now (vkd3d-proton 0014, Wine 0015/0013),
        // so the recommended profile no longer spends an `env =` line on any of them.
        let builtIn = try XCTUnwrap(msfs.builtInEnv)
        XCTAssertEqual(builtIn, [
            "VKD3D_CONFIG": "force_native_fp16,no_staggered_submit",
            "VKD3D_DISABLE_EXTENSIONS": "VK_KHR_maintenance7",
            "VKD3D_FEATURE_LEVEL": "12_1",
            "VKD3D_SHADER_MODEL": "6_7",
            "HB_VKD3D_GS_FASTFAIL": "1",
            "HB_FAULT_FASTPATH": "1",
            "HB_LOCAL_TIMER": "1",
        ])
        for key in builtIn.keys {
            XCTAssertNil(msfs.defaultEnv[key], "\(key) is built in and must not also be a default")
            XCTAssertFalse(conf.contains("env = \(key)="), "\(key) is built in and must not be exported by default")
            XCTAssertTrue(AthenaHookManager.earlyFEXEnvKeys.contains(key), "an override of \(key) must still reach the DLL early")
        }
        // FEX reads HB_FEX_MAPJIT too, so it cannot become a built-in default of ntdll.so alone.
        XCTAssertEqual(msfs.defaultEnv["HB_FEX_MAPJIT"], "1")
        XCTAssertNil(builtIn["HB_FEX_MAPJIT"])
        func envLines(_ conf: String) -> [String] {
            conf.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("env = ") }.map(String.init)
        }
        XCTAssertEqual(envLines(conf).count, 9)

        // Dev Mode diagnostics fit beside the recommended profile.
        var devValues = msfs.defaultEnv
        for key in MSFSFlightMode.diagnosticKeys { devValues[key] = "1" }
        let devConf = AthenaHookManager.renderGameProfileConf(for: msfs, profile: GameProfile(appId: 2537590, values: devValues))
        XCTAssertTrue(devConf.contains("env = MTL_HUD_ENABLED=1"))
        XCTAssertTrue(devConf.contains("env = HB_FAULTSTAT=1"))
        XCTAssertEqual(envLines(devConf).count, 11)

        // A profile saved before the defaults moved into the binaries still exports them (the old
        // binaries may still be installed), and an override is exported like any other value.
        var legacyValues = msfs.defaultEnv.merging(builtIn) { current, _ in current }
        legacyValues["VKD3D_FEATURE_LEVEL"] = "12_2"
        let legacyConf = AthenaHookManager.renderGameProfileConf(for: msfs, profile: GameProfile(appId: 2537590, values: legacyValues))
        XCTAssertEqual(envLines(legacyConf).count, 16)
        XCTAssertTrue(legacyConf.contains("env = VKD3D_CONFIG=force_native_fp16,no_staggered_submit"))
        XCTAssertTrue(legacyConf.contains("env = VKD3D_FEATURE_LEVEL=12_2"))
        XCTAssertTrue(legacyConf.contains("env = HB_LOCAL_TIMER=1"))

        // With Dev Mode on as well, the diagnostics win and NotProton's limit of 16 still holds.
        for key in MSFSFlightMode.diagnosticKeys { legacyValues[key] = "1" }
        let legacyDevConf = AthenaHookManager.renderGameProfileConf(for: msfs, profile: GameProfile(appId: 2537590, values: legacyValues))
        XCTAssertEqual(envLines(legacyDevConf).count, 16)
        XCTAssertTrue(legacyDevConf.contains("env = MTL_HUD_ENABLED=1"))
        XCTAssertTrue(legacyDevConf.contains("env = HB_FAULTSTAT=1"))
        XCTAssertTrue(legacyDevConf.contains("env = HB_FEX_VM_FASTPATH=1"))

        // Verify MoltenVK default-ON flags were condensed out of defaultEnv and memory rules are wired
        XCTAssertNil(msfs.defaultEnv["HB_MVK_UNTRACKED"])
        XCTAssertNil(msfs.defaultEnv["HB_MVK_LENIENT_INTERFACES"])
        XCTAssertNil(msfs.defaultEnv["HB_MVK_AB_TAIL_ARRAY_LIMIT"])
        XCTAssertEqual(msfs.hardwareRules.count, 2)
        let resolver = HardwarePresetResolver()
        let mac24 = HardwareProfile(chipBrand: "Apple M4", chipFamily: .m4, macOSMajor: 27, macOSMinor: 0, logicalCores: 10, memoryGB: 24)
        let mac36 = HardwareProfile(chipBrand: "Apple M4 Pro", chipFamily: .m4, macOSMajor: 27, macOSMinor: 0, logicalCores: 14, memoryGB: 36)
        let mac48 = HardwareProfile(chipBrand: "Apple M5 Pro", chipFamily: .m5, macOSMajor: 27, macOSMinor: 3, logicalCores: 18, memoryGB: 48)
        XCTAssertEqual(resolver.resolve(for: msfs, hardware: mac24).profile.values["HB_MVK_DEVICE_MEMORY_PERCENT"], "55")
        XCTAssertEqual(resolver.resolve(for: msfs, hardware: mac36).profile.values["HB_MVK_DEVICE_MEMORY_PERCENT"], "65")
        XCTAssertNil(resolver.resolve(for: msfs, hardware: mac48).profile.values["HB_MVK_DEVICE_MEMORY_PERCENT"])
    }

    func testMemoryBandHardwareRulesAndPresetRecommendations() {
        let lowMemRule = HardwareProfileRule(
            id: "msfs-memory-cap-24gb",
            reason: "Cap MoltenVK heap on <=24 GB Macs",
            maxMemoryGB: 24,
            env: ["HB_MVK_DEVICE_MEMORY_PERCENT": "55"]
        )
        let midMemRule = HardwareProfileRule(
            id: "msfs-memory-cap-36gb",
            reason: "Cap MoltenVK heap on 25-36 GB Macs",
            minMemoryGB: 25,
            maxMemoryGB: 36,
            env: ["HB_MVK_DEVICE_MEMORY_PERCENT": "65"]
        )

        let mac16 = HardwareProfile(chipBrand: "Apple M3", chipFamily: .m3, macOSMajor: 27, macOSMinor: 0, logicalCores: 8, memoryGB: 16)
        let mac24 = HardwareProfile(chipBrand: "Apple M4", chipFamily: .m4, macOSMajor: 27, macOSMinor: 0, logicalCores: 10, memoryGB: 24)
        let mac36 = HardwareProfile(chipBrand: "Apple M4 Pro", chipFamily: .m4, macOSMajor: 27, macOSMinor: 0, logicalCores: 14, memoryGB: 36)
        let mac48 = HardwareProfile(chipBrand: "Apple M5 Pro", chipFamily: .m5, macOSMajor: 27, macOSMinor: 3, logicalCores: 18, memoryGB: 48)

        XCTAssertTrue(lowMemRule.matches(mac16))
        XCTAssertTrue(lowMemRule.matches(mac24))
        XCTAssertFalse(lowMemRule.matches(mac36))
        XCTAssertFalse(lowMemRule.matches(mac48))

        XCTAssertFalse(midMemRule.matches(mac24))
        XCTAssertTrue(midMemRule.matches(mac36))
        XCTAssertFalse(midMemRule.matches(mac48))

        XCTAssertEqual(MSFSGraphicsPreset.recommended(forMemoryGB: 16), .low)
        XCTAssertEqual(MSFSGraphicsPreset.recommended(forMemoryGB: 24), .low)
        XCTAssertEqual(MSFSGraphicsPreset.recommended(forMemoryGB: 36), .medium)
        XCTAssertEqual(MSFSGraphicsPreset.recommended(forMemoryGB: 48), .high)
    }

    // MARK: - SimConnectManager

    func testSimConnectManagerEnableBackupLANAndDisableRestore() throws {
        let fm = FileManager.default
        let pfx = tempRoot.appendingPathComponent("msfs-pfx", isDirectory: true)
        let appData = pfx.appendingPathComponent("drive_c/users/crossover/AppData/Roaming/Microsoft Flight Simulator 2024", isDirectory: true)
        try fm.createDirectory(at: appData, withIntermediateDirectories: true)

        let originalXML = "<SimBase.Document><!-- user original --></SimBase.Document>\n"
        let xmlURL = appData.appendingPathComponent("SimConnect.xml")
        try Data(originalXML.utf8).write(to: xmlURL)

        let mgr = SimConnectManager()
        let before = mgr.inspect(prefix: pfx)
        XCTAssertTrue(before.exists)
        XCTAssertFalse(before.isManagedByAthena)
        XCTAssertFalse(before.localEnabled)

        // Enable local-only first -> backs up original
        let localState = try mgr.enable(inPrefix: pfx, allowLAN: false)
        XCTAssertTrue(localState.isManagedByAthena)
        XCTAssertTrue(localState.localEnabled)
        XCTAssertFalse(localState.lanEnabled)
        XCTAssertEqual(localState.port, 50500)
        XCTAssertTrue(localState.hasBackup)

        // Enable LAN -> preserves original backup, adds 0.0.0.0
        let lanState = try mgr.enable(inPrefix: pfx, allowLAN: true)
        XCTAssertTrue(lanState.localEnabled)
        XCTAssertTrue(lanState.lanEnabled)
        XCTAssertTrue(lanState.hasBackup)

        // Write client SimConnect.cfg
        let cfgURL = tempRoot.appendingPathComponent("SimConnect.cfg")
        try mgr.writeClientConfig(to: cfgURL)
        let cfgText = try String(contentsOf: cfgURL, encoding: .utf8)
        XCTAssertTrue(cfgText.contains("Protocol=IPv4"))
        XCTAssertTrue(cfgText.contains("Address=127.0.0.1"))
        XCTAssertTrue(cfgText.contains("Port=50500"))

        // Disable -> restores user's original XML and removes backup
        let restored = try mgr.disable(inPrefix: pfx)
        XCTAssertTrue(restored.exists)
        XCTAssertFalse(restored.isManagedByAthena)
        XCTAssertFalse(restored.hasBackup)
        XCTAssertEqual(try String(contentsOf: xmlURL, encoding: .utf8), originalXML)

        // Verify parsePort ignores stock privileged port 500 when an explicit 127.0.0.1:50500 block exists
        let stockPlusUnpriv = """
        <SimBase.Document Type="SimConnect">
            <SimConnect.Comm><Protocol>IPv4</Protocol><Scope>local</Scope><Port>500</Port></SimConnect.Comm>
            <SimConnect.Comm><Protocol>IPv4</Protocol><Scope>local</Scope><Address>127.0.0.1</Address><Port>50500</Port></SimConnect.Comm>
        </SimBase.Document>
        """
        try Data(stockPlusUnpriv.utf8).write(to: xmlURL)
        let parsedStock = mgr.inspect(prefix: pfx)
        XCTAssertTrue(parsedStock.localEnabled)
        XCTAssertEqual(parsedStock.port, 50500)

        // Probe on an unused localhost port returns false cleanly
        XCTAssertFalse(SimConnectManager.probeListening(host: "127.0.0.1", port: 1, timeoutMs: 30))
    }

    // MARK: - VPilotManager & Costura Extractor

    func testVPilotRunnerDiscovery() throws {
        let fm = FileManager.default
        let fakeHome = tempRoot.appendingPathComponent("fake-home", isDirectory: true)
        let runners = fakeHome.appendingPathComponent("Library/Application Support/notproton/runners", isDirectory: true)
        let cx26 = runners.appendingPathComponent("crossover-26.3.0.39832/CrossOver", isDirectory: true)
        let cx27 = runners.appendingPathComponent("crossover-27.0.0.41303-fex/CrossOver", isDirectory: true)
        try fm.createDirectory(at: cx26.appendingPathComponent("lib/wine/x86_64-unix"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cx26.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try Data().write(to: cx26.appendingPathComponent("lib/wine/x86_64-unix/wine"))
        try Data().write(to: cx26.appendingPathComponent("bin/wineserver"))

        try fm.createDirectory(at: cx27.appendingPathComponent("lib/wine/x86_64-unix"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cx27.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try Data().write(to: cx27.appendingPathComponent("lib/wine/x86_64-unix/wine"))
        try Data().write(to: cx27.appendingPathComponent("bin/wineserver-x86"))

        let mgr = VPilotManager(homeDirectory: fakeHome)
        let runner = mgr.findRosettaWineRunner()
        XCTAssertEqual(runner?.name, "crossover-27.0.0.41303-fex")
        XCTAssertEqual(runner?.wineServer.lastPathComponent, "wineserver-x86")

        let env = VPilotManager.wineEnvironment(for: runner!, prefix: mgr.prefixDirectory)
        XCTAssertEqual(env["WINEDLLOVERRIDES"], "resampledmo=n")
        XCTAssertEqual(env["WINEMSYNC"], "1")
        XCTAssertEqual(env["WINEDEBUG"], "-all")
        XCTAssertNil(env["HTTP_PROXY"])
        XCTAssertNil(env["HTTPS_PROXY"])
    }

    /// A fake home with a Rosetta Wine runner, a fake MSFS prefix, a locally built audio proxy and a
    /// `VPilotManager` whose downloads come from a stub. `pinnedInstaller` and `pinnedSimConnect` are
    /// the bytes the manager is told to expect; `servedInstaller` and `servedSimConnect` are what the
    /// stub download returns.
    private struct VPilotInstallFixture {
        static let installerBytes = Data("MZ-fake-nsis-installer".utf8)
        static let simConnectBytes = Data("MZ-fake-simconnect-dll".utf8)
        static let proxyBytes = Data("ATHENA-RESAMPLEDMO-PE32".utf8)
        static let userConfigXML = "<vPilotConfig><NetworkCID>1234567</NetworkCID></vPilotConfig>\n"

        let manager: VPilotManager
        let repository: PayloadRepository
        let runner: RecordingVPilotProcessRunner
        let release: VPilotPinnedRelease
        let vpPrefix: URL
        let msfsPrefix: URL
        let msfsAppData: URL

        init(
            root: URL,
            servedInstaller: Data = installerBytes,
            servedSimConnect: Data = simConnectBytes,
            existingUserConfig: Bool
        ) throws {
            let fm = FileManager.default
            let fakeHome = root.appendingPathComponent("vp-home", isDirectory: true)
            let cx27 = fakeHome.appendingPathComponent("Library/Application Support/notproton/runners/crossover-27.0.0.41303-fex/CrossOver", isDirectory: true)
            try fm.createDirectory(at: cx27.appendingPathComponent("lib/wine/x86_64-unix"), withIntermediateDirectories: true)
            try fm.createDirectory(at: cx27.appendingPathComponent("bin"), withIntermediateDirectories: true)
            try Data().write(to: cx27.appendingPathComponent("lib/wine/x86_64-unix/wine"))
            try Data().write(to: cx27.appendingPathComponent("bin/wineserver-x86"))

            // Fake MSFS prefix
            msfsPrefix = root.appendingPathComponent("msfs-pfx", isDirectory: true)
            msfsAppData = msfsPrefix.appendingPathComponent("drive_c/users/crossover/AppData/Roaming/Microsoft Flight Simulator 2024", isDirectory: true)
            try fm.createDirectory(at: msfsAppData, withIntermediateDirectories: true)

            // Local runtime/build with resampledmo-x86.dll
            let runtimeBuild = root.appendingPathComponent("runtime-build", isDirectory: true)
            try fm.createDirectory(at: runtimeBuild, withIntermediateDirectories: true)
            try Self.proxyBytes.write(to: runtimeBuild.appendingPathComponent("resampledmo-x86.dll"))

            vpPrefix = AthenaIdentity.prefixesDirectory(home: fakeHome).appendingPathComponent("vpilot", isDirectory: true)
            if existingUserConfig {
                let existingVPDir = vpPrefix.appendingPathComponent("drive_c/users/crossover/AppData/Local/vPilot", isDirectory: true)
                try fm.createDirectory(at: existingVPDir, withIntermediateDirectories: true)
                try Data(Self.userConfigXML.utf8).write(to: existingVPDir.appendingPathComponent("vPilotConfig.xml"))
            }

            release = VPilotPinnedRelease(
                version: "9.9.9",
                installerURL: URL(string: "https://vpilot.example.invalid/vPilot-Setup-9.9.9.exe")!,
                installerSHA256: PayloadRepository.sha256Hex(of: Self.installerBytes),
                simConnectDLLURL: URL(string: "https://vpilot.example.invalid/SimConnect.dll")!,
                simConnectDLLSHA256: PayloadRepository.sha256Hex(of: Self.simConnectBytes)
            )
            // Only the two pinned URLs are served; a request for anything else fails.
            let fetcher = StubArchiveFetcher(responses: [
                release.installerURL: servedInstaller,
                release.simConnectDLLURL: servedSimConnect,
            ])
            repository = PayloadRepository(
                localBuildDirectory: runtimeBuild,
                cacheDirectory: root.appendingPathComponent("cache", isDirectory: true),
                http: fetcher
            )
            runner = RecordingVPilotProcessRunner(prefixURL: vpPrefix)
            manager = VPilotManager(
                homeDirectory: fakeHome,
                prefixDirectory: vpPrefix,
                pinnedRelease: release,
                http: fetcher,
                processRunner: runner,
                isVPilotRunning: { false }
            )
        }
    }

    func testVPilotInstallPreservesUserConfigAndInstallsAudioProxy() async throws {
        let fm = FileManager.default
        let fixture = try VPilotInstallFixture(root: tempRoot, existingUserConfig: true)
        let mgr = fixture.manager

        let state = try await mgr.install(msfsPrefix: fixture.msfsPrefix, payloadRepository: fixture.repository)
        XCTAssertTrue(state.isInstalled)
        XCTAssertEqual(state.installedVersion, "9.9.9")
        XCTAssertTrue(state.hasResamplerProxy)
        XCTAssertTrue(state.hasSimConnectDLL)
        XCTAssertTrue(state.hasSimConnectCfg)
        XCTAssertTrue(state.hasUserConfig)

        // Verify user's vPilotConfig.xml was preserved intact
        let afterCfg = try String(contentsOf: mgr.vPilotConfigURL, encoding: .utf8)
        XCTAssertEqual(afterCfg, VPilotInstallFixture.userConfigXML)
        // Verify resampledmo.dll replaced stock and kept .wine-orig backup
        XCTAssertEqual(try Data(contentsOf: mgr.syswow64ResampledmoURL), VPilotInstallFixture.proxyBytes)
        XCTAssertTrue(fm.fileExists(atPath: mgr.syswow64ResampledmoURL.path + ".wine-orig"))
        // Verify MSFS 2024 AppData symlink created for model matching
        let symlinkURL = fixture.vpPrefix.appendingPathComponent("drive_c/users/crossover/AppData/Roaming/Microsoft Flight Simulator 2024")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: symlinkURL.path), fixture.msfsAppData.path)
    }

    func testVPilotInstallRunsVerifiedInstallerAndRecordsFullHashes() async throws {
        let fixture = try VPilotInstallFixture(root: tempRoot, existingUserConfig: false)
        let mgr = fixture.manager

        try await mgr.install(msfsPrefix: nil, payloadRepository: fixture.repository)

        // The installer that ran is the verified download, and the verified SimConnect.dll was installed.
        let installerRuns = fixture.runner.commands.filter { $0.contains("/S") }
        XCTAssertEqual(installerRuns.count, 1)
        XCTAssertEqual(installerRuns.first?.dropFirst().first.map { URL(fileURLWithPath: $0).lastPathComponent }, "vPilot-Setup-9.9.9.exe")
        XCTAssertEqual(try Data(contentsOf: mgr.simConnectDLLURLInPrefix), VPilotInstallFixture.simConnectBytes)

        let record = try XCTUnwrap(mgr.loadInstallRecord())
        XCTAssertEqual(record.version, "9.9.9")
        XCTAssertEqual(record.installerURL, fixture.release.installerURL.absoluteString)
        XCTAssertEqual(record.installerSha256, sha256(VPilotInstallFixture.installerBytes))
        XCTAssertEqual(record.installerSha256?.count, 64)
        XCTAssertEqual(record.simConnectSha256, sha256(VPilotInstallFixture.simConnectBytes))
    }

    func testVPilotInstallRejectsTamperedInstallerBeforeRunningAnything() async throws {
        let fm = FileManager.default
        let tampered = Data("MZ-not-the-installer-we-pinned".utf8)
        let fixture = try VPilotInstallFixture(root: tempRoot, servedInstaller: tampered, existingUserConfig: false)
        let mgr = fixture.manager

        do {
            try await mgr.install(msfsPrefix: fixture.msfsPrefix, payloadRepository: fixture.repository)
            XCTFail("Install must fail when the installer does not match its pinned SHA-256.")
        } catch let VPilotError.integrityCheckFailed(fileName, expected, actual) {
            XCTAssertEqual(fileName, "vPilot-Setup-9.9.9.exe")
            XCTAssertEqual(expected, sha256(VPilotInstallFixture.installerBytes))
            XCTAssertEqual(actual, sha256(tampered))
        }

        // Nothing ran and nothing was written: not even the prefix directory or the staged installer.
        XCTAssertEqual(fixture.runner.commands, [])
        XCTAssertFalse(fm.fileExists(atPath: fixture.vpPrefix.path))
        XCTAssertNil(mgr.loadInstallRecord())
        XCTAssertFalse(mgr.inspect().isInstalled)
    }

    func testVPilotInstallRejectsTamperedSimConnectDLLAndLeavesExistingInstallAlone() async throws {
        let fm = FileManager.default
        let fixture = try VPilotInstallFixture(
            root: tempRoot,
            servedSimConnect: Data("MZ-not-the-simconnect-we-pinned".utf8),
            existingUserConfig: true
        )
        let mgr = fixture.manager
        let prefixContentsBefore = try fm.subpathsOfDirectory(atPath: fixture.vpPrefix.path).sorted()

        do {
            try await mgr.install(msfsPrefix: fixture.msfsPrefix, payloadRepository: fixture.repository)
            XCTFail("Install must fail when SimConnect.dll does not match its pinned SHA-256.")
        } catch let error as VPilotError {
            guard case .integrityCheckFailed(let fileName, _, _) = error else {
                return XCTFail("Expected integrityCheckFailed, got \(error).")
            }
            XCTAssertEqual(fileName, "SimConnect.dll")
            // Both frontends show `localizedDescription`: it must name the file and say nothing was installed.
            let message = error.localizedDescription
            XCTAssertTrue(message.contains("SimConnect.dll"), message)
            XCTAssertTrue(message.contains("vPilot was not installed"), message)
        }

        // A good installer is not run either when the DLL fails, and the existing prefix is untouched.
        XCTAssertEqual(fixture.runner.commands, [])
        XCTAssertEqual(try fm.subpathsOfDirectory(atPath: fixture.vpPrefix.path).sorted(), prefixContentsBefore)
        XCTAssertEqual(try String(contentsOf: mgr.vPilotConfigURL, encoding: .utf8), VPilotInstallFixture.userConfigXML)
    }

    func testVPilotPinnedReleaseAndOlderInstallRecords() throws {
        let pinned = VPilotPinnedRelease.current
        XCTAssertEqual(pinned.installerURL.host, "vpilot.rosscarlson.dev")
        XCTAssertEqual(pinned.simConnectDLLURL.host, "vpilot.rosscarlson.dev")
        XCTAssertTrue(pinned.installerURL.lastPathComponent.contains(pinned.version))
        for hash in [pinned.installerSHA256, pinned.simConnectDLLSHA256] {
            XCTAssertEqual(hash.count, 64)
            XCTAssertTrue(hash.allSatisfy { $0.isHexDigit && !$0.isUppercase }, hash)
        }
        XCTAssertEqual(VPilotManager(homeDirectory: tempRoot).pinnedRelease, pinned)

        // Records written before the hashes were stored still load.
        let olderRecord = Data("""
        {"version":"3.12.1","installerURL":"https://vpilot.rosscarlson.dev/x.exe","installedAt":"2026-01-01T00:00:00Z","extractedCosturaCount":3,"resampledmoSha256Prefix":"abcdef012345"}
        """.utf8)
        let decoded = try JSONDecoder().decode(VPilotInstallRecord.self, from: olderRecord)
        XCTAssertEqual(decoded.version, "3.12.1")
        XCTAssertNil(decoded.installerSha256)
        XCTAssertNil(decoded.simConnectSha256)
    }

    func testDotNetCosturaInflateRoundTrip() throws {
        let original = Data(String(repeating: "Athena Costura raw deflate payload! ", count: 64).utf8)
        let dstCap = original.count + 1024
        var compressed = Data(count: dstCap)
        let compLen: Int = compressed.withUnsafeMutableBytes { dstBuf in
            original.withUnsafeBytes { srcBuf in
                compression_encode_buffer(
                    dstBuf.bindMemory(to: UInt8.self).baseAddress!, dstCap,
                    srcBuf.bindMemory(to: UInt8.self).baseAddress!, original.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        XCTAssertGreaterThan(compLen, 0)
        compressed.count = compLen

        let inflated = try DotNetCosturaExtractor.inflateRawDeflate(compressed, resourceName: "test")
        XCTAssertEqual(inflated, original)

        // If a managed vPilot prefix is present locally, verify real-world Costura extraction.
        let realGeoVR = AthenaIdentity.prefixesDirectory()
            .appendingPathComponent("vpilot/drive_c/users/crossover/AppData/Local/vPilot/GeoVR.Client.dll")
        if FileManager.default.fileExists(atPath: realGeoVR.path) {
            let outDir = tempRoot.appendingPathComponent("costura-real", isDirectory: true)
            let names = try DotNetCosturaExtractor.extractCompressedDLLs(from: Data(contentsOf: realGeoVR), into: outDir)
            XCTAssertGreaterThanOrEqual(names.count, 30)
            XCTAssertTrue(names.contains("NLog.dll"))
            XCTAssertTrue(names.contains("NAudio.Wasapi.dll"))
            XCTAssertTrue(names.contains("Concentus.dll"))
        }
    }

    // MARK: - Multi-Runner Variants & NotProton Prelaunch Auto-Heal

    func testRunnerStackVariantPatternMatching() {
        let exact = RunnerStackVariant(runnerPattern: "crossover-27.0.0.41303-fex", label: "41303", payloads: [])
        XCTAssertTrue(exact.matches(runnerName: "crossover-27.0.0.41303-fex"))
        XCTAssertTrue(exact.matches(runnerName: "CrossOver-27.0.0.41303-FEX"))
        XCTAssertFalse(exact.matches(runnerName: "crossover-27.0.0.41428-fex"))

        let wildcard = RunnerStackVariant(runnerPattern: "crossover-27.0.*-fex", label: "27.0 FEX", payloads: [])
        XCTAssertTrue(wildcard.matches(runnerName: "crossover-27.0.0.41303-fex"))
        XCTAssertTrue(wildcard.matches(runnerName: "crossover-27.0.1-fex"))
        XCTAssertFalse(wildcard.matches(runnerName: "crossover-26.3.0-fex"))
        XCTAssertFalse(wildcard.matches(runnerName: "crossover-27.0.0.41303-rosetta"))
    }

    func testRunnerStackRefusesUnsupportedRunnerAndSelectsMatchingVariant() async throws {
        let fm = FileManager.default
        let appId: UInt32 = 2537590
        let runtimeDir = tempRoot.appendingPathComponent("runtime", isDirectory: true)
        let launchersDir = tempRoot.appendingPathComponent("launchers", isDirectory: true)
        let runnersDir = tempRoot.appendingPathComponent("runners", isDirectory: true)
        let runnerDir = launchersDir.appendingPathComponent("\(appId)/runner", isDirectory: true)

        func makeSharedRunner(name: String, stockNtdll: Data) throws -> URL {
            let cx = runnersDir.appendingPathComponent("\(name)/CrossOver", isDirectory: true)
            try fm.createDirectory(at: cx.appendingPathComponent("bin"), withIntermediateDirectories: true)
            try fm.createDirectory(at: cx.appendingPathComponent("lib/aarch64"), withIntermediateDirectories: true)
            try fm.createDirectory(at: cx.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)
            try Data("stock-mvk".utf8).write(to: cx.appendingPathComponent("lib/aarch64/libMoltenVK.dylib"))
            try stockNtdll.write(to: cx.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so"))
            return cx
        }

        let cx41303 = try makeSharedRunner(name: "crossover-27.0.0.41303-fex", stockNtdll: Data("stock-41303".utf8))
        let cx41428 = try makeSharedRunner(name: "crossover-27.0.0.41428-fex", stockNtdll: Data("stock-41428".utf8))
        let cx99999 = try makeSharedRunner(name: "crossover-27.0.0.99999-fex", stockNtdll: Data("stock-99999".utf8))

        // Prepare build-independent MoltenVK + two runner-specific ntdll.so payloads
        let patchedMvk = Data("patched-mvk-common".utf8)
        let patched41303 = Data("patched-ntdll-41303".utf8)
        let patched41428 = Data("patched-ntdll-41428".utf8)
        try fm.createDirectory(at: runtimeDir.appendingPathComponent("msfs2024"), withIntermediateDirectories: true)
        try fm.createDirectory(at: runtimeDir.appendingPathComponent("msfs2024-41428"), withIntermediateDirectories: true)
        try patchedMvk.write(to: runtimeDir.appendingPathComponent("msfs2024/libMoltenVK.dylib"))
        try patched41303.write(to: runtimeDir.appendingPathComponent("msfs2024/ntdll.so"))
        try patched41428.write(to: runtimeDir.appendingPathComponent("msfs2024-41428/ntdll.so"))

        let manifest = GameManifest(
            id: "msfs-2024",
            title: "Microsoft Flight Simulator 2024",
            steamAppId: appId,
            executable: "FlightSimulator2024.exe",
            supportTier: .playable,
            graphicsBackend: "vkd3d-proton + MoltenVK",
            summary: "Multi-runner test",
            strategy: .runnerStack,
            payloads: [
                FilePayload(
                    source: "msfs2024/libMoltenVK.dylib",
                    destination: "lib/aarch64/libMoltenVK.dylib",
                    targetScope: .notProtonRunner,
                    sha256: sha256(patchedMvk)
                ),
            ],
            runnerStack: RunnerStackConfig(
                materializePaths: ["lib/aarch64"],
                runnerVariants: [
                    RunnerStackVariant(
                        runnerPattern: "crossover-27.0.0.41303-fex",
                        label: "CrossOver Preview 41303 (FEX)",
                        payloads: [
                            FilePayload(
                                source: "msfs2024/ntdll.so",
                                destination: "lib/wine/aarch64-unix/ntdll.so",
                                targetScope: .notProtonRunner,
                                sha256: sha256(patched41303)
                            ),
                        ]
                    ),
                    RunnerStackVariant(
                        runnerPattern: "crossover-27.0.0.41428-fex",
                        label: "CrossOver Preview 41428 (FEX)",
                        payloadArchive: "msfs2024-fex-41428-stack.tar.gz",
                        payloads: [
                            FilePayload(
                                source: "msfs2024-41428/ntdll.so",
                                destination: "lib/wine/aarch64-unix/ntdll.so",
                                targetScope: .notProtonRunner,
                                sha256: sha256(patched41428)
                            ),
                        ]
                    ),
                ]
            )
        )

        let installation = InstalledGame(
            steamAppId: appId,
            name: "MSFS 2024",
            installDirectory: tempRoot.appendingPathComponent("MSFS2024")
        )
        let strategy = RunnerStackStrategy(
            runtimeDirectory: runtimeDir,
            notProtonLaunchersDirectory: launchersDir,
            darwinUserCacheDirectory: tempRoot.appendingPathComponent("darwin-cache", isDirectory: true),
            isProcessRunning: { _ in false }
        )

        func pointRunner(to cx: URL, stockNtdll: Data) throws {
            try? fm.removeItem(at: runnerDir)
            try fm.createDirectory(at: runnerDir.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: runnerDir.appendingPathComponent("bin"), withDestinationURL: cx.appendingPathComponent("bin"))
            try fm.createSymbolicLink(at: runnerDir.appendingPathComponent("lib/aarch64"), withDestinationURL: cx.appendingPathComponent("lib/aarch64"))
            try stockNtdll.write(to: runnerDir.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so"))
        }

        // 1. Unsupported runner (99999) is refused cleanly without modifying files.
        try pointRunner(to: cx99999, stockNtdll: Data("stock-99999".utf8))
        let unsupportedInspection = strategy.inspect(manifest: manifest, installation: installation)
        XCTAssertEqual(unsupportedInspection.activeRunnerName, "crossover-27.0.0.99999-fex")
        XCTAssertFalse(unsupportedInspection.isRunnerSupported)
        XCTAssertNil(unsupportedInspection.matchedVariantLabel)

        let unsupportedStatus = await strategy.status(for: manifest, installation: installation)
        if case .error(let msg) = unsupportedStatus {
            XCTAssertTrue(msg.contains("crossover-27.0.0.99999-fex"), msg)
            XCTAssertTrue(msg.contains("CrossOver Preview 41303 (FEX)"), msg)
        } else {
            XCTFail("Expected .error for unsupported runner, got \(unsupportedStatus)")
        }
        let refuseRes = await strategy.install(manifest: manifest, installation: installation)
        XCTAssertFalse(refuseRes.succeeded)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so")), Data("stock-99999".utf8))

        // 2. Supported runner 41303 installs 41303 variant + common MoltenVK.
        try pointRunner(to: cx41303, stockNtdll: Data("stock-41303".utf8))
        let res41303 = await strategy.install(manifest: manifest, installation: installation)
        XCTAssertTrue(res41303.succeeded, res41303.message)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so")), patched41303)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/aarch64/libMoltenVK.dylib")), patchedMvk)
        let status41303 = await strategy.status(for: manifest, installation: installation)
        XCTAssertEqual(status41303, .installed)

        // 3. Supported runner 41428 installs 41428 variant + common MoltenVK.
        try pointRunner(to: cx41428, stockNtdll: Data("stock-41428".utf8))
        let res41428 = await strategy.install(manifest: manifest, installation: installation)
        XCTAssertTrue(res41428.succeeded, res41428.message)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so")), patched41428)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/aarch64/libMoltenVK.dylib")), patchedMvk)
        let status41428 = await strategy.status(for: manifest, installation: installation)
        XCTAssertEqual(status41428, .installed)
    }

    func testPrelaunchScriptAutoHealsAfterNotProtonRefreshAndSkipsWrongRunner() async throws {
        let fm = FileManager.default
        let appId: UInt32 = 2537590
        let fakeHome = tempRoot.appendingPathComponent("fake-home", isDirectory: true)
        let runtimeDir = tempRoot.appendingPathComponent("runtime", isDirectory: true)
        let npDir = fakeHome.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        let pluginsDir = npDir.appendingPathComponent("plugins", isDirectory: true)
        let launchersDir = npDir.appendingPathComponent("launchers", isDirectory: true)
        let runnersDir = npDir.appendingPathComponent("runners", isDirectory: true)
        let runnerDir = launchersDir.appendingPathComponent("\(appId)/runner", isDirectory: true)

        try fm.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        try Data("host".utf8).write(to: npDir.appendingPathComponent("plugin-host.dylib"))
        try Data("1.3.1\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))

        // Mock shared 41303 and 41428 CrossOver trees
        let cx41303 = runnersDir.appendingPathComponent("crossover-27.0.0.41303-fex/CrossOver", isDirectory: true)
        let cx41428 = runnersDir.appendingPathComponent("crossover-27.0.0.41428-fex/CrossOver", isDirectory: true)
        for (cx, tag) in [(cx41303, "41303"), (cx41428, "41428")] {
            try fm.createDirectory(at: cx.appendingPathComponent("bin"), withIntermediateDirectories: true)
            try fm.createDirectory(at: cx.appendingPathComponent("lib/aarch64"), withIntermediateDirectories: true)
            try fm.createDirectory(at: cx.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)
            try Data("stock-mvk-\(tag)".utf8).write(to: cx.appendingPathComponent("lib/aarch64/libMoltenVK.dylib"))
            try Data("stock-ntdll-\(tag)".utf8).write(to: cx.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so"))
        }

        // Initial per-game runner clone pointing at 41303
        try fm.createDirectory(at: runnerDir.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: runnerDir.appendingPathComponent("bin"), withDestinationURL: cx41303.appendingPathComponent("bin"))
        try fm.createSymbolicLink(at: runnerDir.appendingPathComponent("lib/aarch64"), withDestinationURL: cx41303.appendingPathComponent("lib/aarch64"))
        try Data("stock-ntdll-41303".utf8).write(to: runnerDir.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so"))

        // Stage verified payloads
        let patchedMvk = Data("athena-patched-mvk".utf8)
        let patchedNtdll = Data("athena-patched-ntdll-41303".utf8)
        try fm.createDirectory(at: runtimeDir.appendingPathComponent("msfs2024"), withIntermediateDirectories: true)
        try patchedMvk.write(to: runtimeDir.appendingPathComponent("msfs2024/libMoltenVK.dylib"))
        try patchedNtdll.write(to: runtimeDir.appendingPathComponent("msfs2024/ntdll.so"))

        let manifest = GameManifest(
            id: "msfs-2024",
            title: "Microsoft Flight Simulator 2024",
            steamAppId: appId,
            executable: "FlightSimulator2024.exe",
            supportTier: .playable,
            graphicsBackend: "vkd3d-proton + MoltenVK",
            summary: "Prelaunch auto-heal test",
            strategy: .runnerStack,
            payloads: [
                FilePayload(
                    source: "msfs2024/libMoltenVK.dylib",
                    destination: "lib/aarch64/libMoltenVK.dylib",
                    targetScope: .notProtonRunner,
                    sha256: sha256(patchedMvk)
                ),
            ],
            runnerStack: RunnerStackConfig(
                materializePaths: ["lib/aarch64"],
                runnerVariants: [
                    RunnerStackVariant(
                        runnerPattern: "crossover-27.0.0.41303-fex",
                        label: "CrossOver Preview 41303 (FEX)",
                        payloads: [
                            FilePayload(
                                source: "msfs2024/ntdll.so",
                                destination: "lib/wine/aarch64-unix/ntdll.so",
                                targetScope: .notProtonRunner,
                                sha256: sha256(patchedNtdll)
                            ),
                        ]
                    ),
                ]
            )
        )

        let installation = InstalledGame(steamAppId: appId, name: "MSFS 2024", installDirectory: tempRoot.appendingPathComponent("MSFS2024"))
        let strategy = RunnerStackStrategy(
            runtimeDirectory: runtimeDir,
            notProtonLaunchersDirectory: launchersDir,
            darwinUserCacheDirectory: tempRoot.appendingPathComponent("darwin-cache", isDirectory: true),
            isProcessRunning: { _ in false }
        )

        // 1. Install runner stack + sync NotProton plugin conf & prelaunch script
        let installRes = await strategy.install(manifest: manifest, installation: installation)
        XCTAssertTrue(installRes.succeeded, installRes.message)
        XCTAssertTrue(fm.fileExists(atPath: strategy.prelaunchManifestURL(for: appId).path))

        let hookMgr = AthenaHookManager(runtimeBuildDirectory: runtimeDir, home: fakeHome)
        try hookMgr.syncGameProfilePluginConf(for: manifest, profile: GameProfile(appId: appId, values: [:]))
        let prelaunchScript = hookMgr.installedPrelaunchScriptURL(for: appId)
        XCTAssertTrue(fm.isExecutableFile(atPath: prelaunchScript.path))

        // 2. Simulate NotProton wiping and re-cloning runner/ on an update
        try fm.removeItem(at: runnerDir)
        try fm.createDirectory(at: runnerDir.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: runnerDir.appendingPathComponent("bin"), withDestinationURL: cx41303.appendingPathComponent("bin"))
        try fm.createSymbolicLink(at: runnerDir.appendingPathComponent("lib/aarch64"), withDestinationURL: cx41303.appendingPathComponent("lib/aarch64"))
        try Data("stock-ntdll-41303".utf8).write(to: runnerDir.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so"))

        // 3. Execute the prelaunch hook just as NotProton does before Wine launches
        let runner = SystemProcessRunner()
        let healRun = await runner.run(
            executable: prelaunchScript.path,
            arguments: ["prelaunch", "FlightSimulator2024.exe"],
            environment: ["HOME": fakeHome.path, "PATH": "/usr/bin:/bin"]
        )
        XCTAssertEqual(healRun.exitCode, 0, healRun.output)
        XCTAssertTrue(healRun.output.contains("Auto-healed 2537590 runner stack"), healRun.output)

        // Verify lib/aarch64 was re-materialized, patched files restored, and shared runner untouched
        let matAttrs = try fm.attributesOfItem(atPath: runnerDir.appendingPathComponent("lib/aarch64").path)
        XCTAssertNotEqual(matAttrs[.type] as? FileAttributeType, .typeSymbolicLink)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/aarch64/libMoltenVK.dylib")), patchedMvk)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so")), patchedNtdll)
        XCTAssertEqual(try Data(contentsOf: cx41303.appendingPathComponent("lib/aarch64/libMoltenVK.dylib")), Data("stock-mvk-41303".utf8))
        let healedStatus = await strategy.status(for: manifest, installation: installation)
        XCTAssertEqual(healedStatus, .installed)

        // 4. Second run when already healed is a clean no-op
        let noopRun = await runner.run(
            executable: prelaunchScript.path,
            arguments: ["prelaunch", "FlightSimulator2024.exe"],
            environment: ["HOME": fakeHome.path, "PATH": "/usr/bin:/bin"]
        )
        XCTAssertEqual(noopRun.exitCode, 0, noopRun.output)
        XCTAssertFalse(noopRun.output.contains("Auto-healed"), noopRun.output)

        // 5. Switch runner to 41428 -> prelaunch script MUST skip without touching 41428 files!
        try fm.removeItem(at: runnerDir)
        try fm.createDirectory(at: runnerDir.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: runnerDir.appendingPathComponent("bin"), withDestinationURL: cx41428.appendingPathComponent("bin"))
        try fm.createSymbolicLink(at: runnerDir.appendingPathComponent("lib/aarch64"), withDestinationURL: cx41428.appendingPathComponent("lib/aarch64"))
        try Data("stock-ntdll-41428".utf8).write(to: runnerDir.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so"))

        let skipRun = await runner.run(
            executable: prelaunchScript.path,
            arguments: ["prelaunch", "FlightSimulator2024.exe"],
            environment: ["HOME": fakeHome.path, "PATH": "/usr/bin:/bin"]
        )
        XCTAssertEqual(skipRun.exitCode, 0, skipRun.output)
        XCTAssertTrue(skipRun.output.contains("Skipping runner stack auto-heal"), skipRun.output)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so")), Data("stock-ntdll-41428".utf8))

        // 6. Restore removes the prelaunch manifest & hook cleanup removes conf + script
        let restoreRes = await strategy.restore(manifest: manifest, installation: installation)
        XCTAssertTrue(restoreRes.succeeded, restoreRes.message)
        XCTAssertFalse(fm.fileExists(atPath: strategy.prelaunchManifestURL(for: appId).path))
        try hookMgr.removeGameProfilePluginConf(for: appId)
        XCTAssertFalse(fm.fileExists(atPath: prelaunchScript.path))
        XCTAssertFalse(fm.fileExists(atPath: hookMgr.installedProfileConfURL(for: appId).path))
    }

    func testPrelaunchAbortsAtomicallyWhenAnyCachedPayloadIsMissingOrChanged() async throws {
        let fm = FileManager.default
        let appId: UInt32 = 2537590
        let fakeHome = tempRoot.appendingPathComponent("atomic-home", isDirectory: true)
        let runtimeDir = tempRoot.appendingPathComponent("atomic-runtime", isDirectory: true)
        let npDir = fakeHome.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        let pluginsDir = npDir.appendingPathComponent("plugins", isDirectory: true)
        let launchersDir = npDir.appendingPathComponent("launchers", isDirectory: true)
        let cx41303 = npDir.appendingPathComponent("runners/crossover-27.0.0.41303-fex/CrossOver", isDirectory: true)
        let runnerDir = launchersDir.appendingPathComponent("\(appId)/runner", isDirectory: true)

        try fm.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        try Data("host".utf8).write(to: npDir.appendingPathComponent("plugin-host.dylib"))
        try Data("1.3.1\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))

        try fm.createDirectory(at: cx41303.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cx41303.appendingPathComponent("lib/aarch64"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cx41303.appendingPathComponent("lib/wine/aarch64-windows"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cx41303.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)

        let stockMvk = Data("stock-mvk".utf8)
        let stockNtdllDll = Data("stock-ntdll-dll".utf8)
        let stockNtdllSo = Data("stock-ntdll-so".utf8)
        try stockMvk.write(to: cx41303.appendingPathComponent("lib/aarch64/libMoltenVK.dylib"))
        try stockNtdllDll.write(to: cx41303.appendingPathComponent("lib/wine/aarch64-windows/ntdll.dll"))
        try stockNtdllSo.write(to: cx41303.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so"))

        func simulateRefresh() throws {
            try? fm.removeItem(at: runnerDir)
            try fm.createDirectory(at: runnerDir.appendingPathComponent("lib/wine/aarch64-windows"), withIntermediateDirectories: true)
            try fm.createDirectory(at: runnerDir.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: runnerDir.appendingPathComponent("bin"), withDestinationURL: cx41303.appendingPathComponent("bin"))
            try fm.createSymbolicLink(at: runnerDir.appendingPathComponent("lib/aarch64"), withDestinationURL: cx41303.appendingPathComponent("lib/aarch64"))
            try Data(contentsOf: cx41303.appendingPathComponent("lib/wine/aarch64-windows/ntdll.dll"))
                .write(to: runnerDir.appendingPathComponent("lib/wine/aarch64-windows/ntdll.dll"))
            try Data(contentsOf: cx41303.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so"))
                .write(to: runnerDir.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so"))
        }

        try simulateRefresh()

        let patchedMvk = Data("patched-mvk".utf8)
        let patchedNtdllDll = Data("patched-ntdll-dll".utf8)
        let patchedNtdllSo = Data("patched-ntdll-so".utf8)
        try fm.createDirectory(at: runtimeDir.appendingPathComponent("msfs2024"), withIntermediateDirectories: true)
        try patchedMvk.write(to: runtimeDir.appendingPathComponent("msfs2024/libMoltenVK.dylib"))
        try patchedNtdllDll.write(to: runtimeDir.appendingPathComponent("msfs2024/ntdll.dll"))
        try patchedNtdllSo.write(to: runtimeDir.appendingPathComponent("msfs2024/ntdll.so"))

        let manifest = GameManifest(
            id: "msfs-2024",
            title: "Microsoft Flight Simulator 2024",
            steamAppId: appId,
            executable: "FlightSimulator2024.exe",
            supportTier: .playable,
            graphicsBackend: "vkd3d-proton + MoltenVK",
            summary: "Atomic prelaunch test",
            strategy: .runnerStack,
            payloads: [
                FilePayload(source: "msfs2024/libMoltenVK.dylib", destination: "lib/aarch64/libMoltenVK.dylib", targetScope: .notProtonRunner, sha256: sha256(patchedMvk)),
            ],
            runnerStack: RunnerStackConfig(
                materializePaths: ["lib/aarch64"],
                runnerVariants: [
                    RunnerStackVariant(
                        runnerPattern: "crossover-27.0.0.41303-fex",
                        label: "CrossOver Preview 41303 (FEX)",
                        payloads: [
                            FilePayload(source: "msfs2024/ntdll.dll", destination: "lib/wine/aarch64-windows/ntdll.dll", targetScope: .notProtonRunner, sha256: sha256(patchedNtdllDll)),
                            FilePayload(source: "msfs2024/ntdll.so", destination: "lib/wine/aarch64-unix/ntdll.so", targetScope: .notProtonRunner, sha256: sha256(patchedNtdllSo)),
                        ]
                    ),
                ]
            )
        )

        let installation = InstalledGame(steamAppId: appId, name: "MSFS 2024", installDirectory: tempRoot.appendingPathComponent("MSFS2024"))
        let strategy = RunnerStackStrategy(
            runtimeDirectory: runtimeDir,
            notProtonLaunchersDirectory: launchersDir,
            darwinUserCacheDirectory: tempRoot.appendingPathComponent("darwin-cache", isDirectory: true),
            isProcessRunning: { _ in false }
        )
        let installRes = await strategy.install(manifest: manifest, installation: installation)
        XCTAssertTrue(installRes.succeeded, installRes.message)

        let hookMgr = AthenaHookManager(runtimeBuildDirectory: runtimeDir, home: fakeHome)
        try hookMgr.syncGameProfilePluginConf(for: manifest, profile: GameProfile(appId: appId, values: [:]))
        let prelaunchScript = hookMgr.installedPrelaunchScriptURL(for: appId)
        let runner = SystemProcessRunner()

        // Case A: Cached ntdll.so was deleted while ntdll.dll and libMoltenVK remain cached.
        // Hook must abort completely without half-patching ntdll.dll or materializing lib/aarch64.
        try simulateRefresh()
        try fm.removeItem(at: runtimeDir.appendingPathComponent("msfs2024/ntdll.so"))

        let missingRun = await runner.run(
            executable: prelaunchScript.path,
            arguments: ["prelaunch", "FlightSimulator2024.exe"],
            environment: ["HOME": fakeHome.path, "PATH": "/usr/bin:/bin"]
        )
        XCTAssertEqual(missingRun.exitCode, 0, missingRun.output)
        XCTAssertTrue(missingRun.output.contains("Aborting runner stack auto-heal"), missingRun.output)
        XCTAssertTrue(missingRun.output.contains("missing cached payload"), missingRun.output)
        XCTAssertFalse(missingRun.output.contains("Auto-healed"), missingRun.output)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/wine/aarch64-windows/ntdll.dll")), stockNtdllDll)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so")), stockNtdllSo)
        let linkTypeA = try fm.attributesOfItem(atPath: runnerDir.appendingPathComponent("lib/aarch64").path)[.type] as? FileAttributeType
        XCTAssertEqual(linkTypeA, .typeSymbolicLink)

        // Case B: Cached ntdll.so was re-downloaded with a different SHA-256 (stale TSV).
        // Hook must abort completely without restoring ntdll.dll against mismatched ntdll.so.
        try Data("newer-redownloaded-ntdll-so".utf8).write(to: runtimeDir.appendingPathComponent("msfs2024/ntdll.so"))

        let mismatchRun = await runner.run(
            executable: prelaunchScript.path,
            arguments: ["prelaunch", "FlightSimulator2024.exe"],
            environment: ["HOME": fakeHome.path, "PATH": "/usr/bin:/bin"]
        )
        XCTAssertEqual(mismatchRun.exitCode, 0, mismatchRun.output)
        XCTAssertTrue(mismatchRun.output.contains("Aborting runner stack auto-heal"), mismatchRun.output)
        XCTAssertTrue(mismatchRun.output.contains("SHA-256 mismatch"), mismatchRun.output)
        XCTAssertFalse(mismatchRun.output.contains("Auto-healed"), mismatchRun.output)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/wine/aarch64-windows/ntdll.dll")), stockNtdllDll)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so")), stockNtdllSo)
        let linkTypeB = try fm.attributesOfItem(atPath: runnerDir.appendingPathComponent("lib/aarch64").path)[.type] as? FileAttributeType
        XCTAssertEqual(linkTypeB, .typeSymbolicLink)
    }

    func testPrelaunchAbortsWhenSharedRunnerBinaryChangesInPlaceUnderSameName() async throws {
        let fm = FileManager.default
        let appId: UInt32 = 2537590
        let fakeHome = tempRoot.appendingPathComponent("inplace-home", isDirectory: true)
        let runtimeDir = tempRoot.appendingPathComponent("inplace-runtime", isDirectory: true)
        let npDir = fakeHome.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        let pluginsDir = npDir.appendingPathComponent("plugins", isDirectory: true)
        let launchersDir = npDir.appendingPathComponent("launchers", isDirectory: true)
        let cx41303 = npDir.appendingPathComponent("runners/crossover-27.0.0.41303-fex/CrossOver", isDirectory: true)
        let runnerDir = launchersDir.appendingPathComponent("\(appId)/runner", isDirectory: true)

        try fm.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        try Data("host".utf8).write(to: npDir.appendingPathComponent("plugin-host.dylib"))
        try Data("1.3.1\n".utf8).write(to: npDir.appendingPathComponent("dylib.version"))

        try fm.createDirectory(at: cx41303.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cx41303.appendingPathComponent("lib/aarch64"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cx41303.appendingPathComponent("lib/wine/aarch64-windows"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cx41303.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)

        try Data("stock-mvk".utf8).write(to: cx41303.appendingPathComponent("lib/aarch64/libMoltenVK.dylib"))
        try Data("stock-ntdll-dll-v1".utf8).write(to: cx41303.appendingPathComponent("lib/wine/aarch64-windows/ntdll.dll"))
        try Data("stock-ntdll-so-v1".utf8).write(to: cx41303.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so"))
        try Data("lsteamclient-1.3.0".utf8).write(to: cx41303.appendingPathComponent("lib/wine/aarch64-unix/lsteamclient.so"))

        func simulateRefresh() throws {
            try? fm.removeItem(at: runnerDir)
            try fm.createDirectory(at: runnerDir.appendingPathComponent("lib/wine/aarch64-windows"), withIntermediateDirectories: true)
            try fm.createDirectory(at: runnerDir.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: runnerDir.appendingPathComponent("bin"), withDestinationURL: cx41303.appendingPathComponent("bin"))
            try fm.createSymbolicLink(at: runnerDir.appendingPathComponent("lib/aarch64"), withDestinationURL: cx41303.appendingPathComponent("lib/aarch64"))
            try Data(contentsOf: cx41303.appendingPathComponent("lib/wine/aarch64-windows/ntdll.dll"))
                .write(to: runnerDir.appendingPathComponent("lib/wine/aarch64-windows/ntdll.dll"))
            try Data(contentsOf: cx41303.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so"))
                .write(to: runnerDir.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so"))
        }

        try simulateRefresh()

        let patchedMvk = Data("patched-mvk".utf8)
        let patchedNtdllDll = Data("patched-ntdll-dll".utf8)
        let patchedNtdllSo = Data("patched-ntdll-so".utf8)
        try fm.createDirectory(at: runtimeDir.appendingPathComponent("msfs2024"), withIntermediateDirectories: true)
        try patchedMvk.write(to: runtimeDir.appendingPathComponent("msfs2024/libMoltenVK.dylib"))
        try patchedNtdllDll.write(to: runtimeDir.appendingPathComponent("msfs2024/ntdll.dll"))
        try patchedNtdllSo.write(to: runtimeDir.appendingPathComponent("msfs2024/ntdll.so"))

        let manifest = GameManifest(
            id: "msfs-2024",
            title: "Microsoft Flight Simulator 2024",
            steamAppId: appId,
            executable: "FlightSimulator2024.exe",
            supportTier: .playable,
            graphicsBackend: "vkd3d-proton + MoltenVK",
            summary: "In-place shared runner change test",
            strategy: .runnerStack,
            payloads: [
                FilePayload(source: "msfs2024/libMoltenVK.dylib", destination: "lib/aarch64/libMoltenVK.dylib", targetScope: .notProtonRunner, sha256: sha256(patchedMvk)),
            ],
            runnerStack: RunnerStackConfig(
                materializePaths: ["lib/aarch64"],
                runnerVariants: [
                    RunnerStackVariant(
                        runnerPattern: "crossover-27.0.0.41303-fex",
                        label: "CrossOver Preview 41303 (FEX)",
                        payloads: [
                            FilePayload(source: "msfs2024/ntdll.dll", destination: "lib/wine/aarch64-windows/ntdll.dll", targetScope: .notProtonRunner, sha256: sha256(patchedNtdllDll)),
                            FilePayload(source: "msfs2024/ntdll.so", destination: "lib/wine/aarch64-unix/ntdll.so", targetScope: .notProtonRunner, sha256: sha256(patchedNtdllSo)),
                        ]
                    ),
                ]
            )
        )

        let installation = InstalledGame(steamAppId: appId, name: "MSFS 2024", installDirectory: tempRoot.appendingPathComponent("MSFS2024"))
        let strategy = RunnerStackStrategy(
            runtimeDirectory: runtimeDir,
            notProtonLaunchersDirectory: launchersDir,
            darwinUserCacheDirectory: tempRoot.appendingPathComponent("darwin-cache", isDirectory: true),
            isProcessRunning: { _ in false }
        )
        let installRes = await strategy.install(manifest: manifest, installation: installation)
        XCTAssertTrue(installRes.succeeded, installRes.message)

        let hookMgr = AthenaHookManager(runtimeBuildDirectory: runtimeDir, home: fakeHome)
        try hookMgr.syncGameProfilePluginConf(for: manifest, profile: GameProfile(appId: appId, values: [:]))
        let prelaunchScript = hookMgr.installedPrelaunchScriptURL(for: appId)
        let runner = SystemProcessRunner()

        // 1. Unrelated file (lsteamclient.so) updated in place under the same runner folder triggers refresh:
        // all replaced stock binaries still match their recorded hashes, so auto-heal succeeds.
        try Data("lsteamclient-1.3.1".utf8).write(to: cx41303.appendingPathComponent("lib/wine/aarch64-unix/lsteamclient.so"))
        try simulateRefresh()
        let okHeal = await runner.run(
            executable: prelaunchScript.path,
            arguments: ["prelaunch", "FlightSimulator2024.exe"],
            environment: ["HOME": fakeHome.path, "PATH": "/usr/bin:/bin"]
        )
        XCTAssertEqual(okHeal.exitCode, 0, okHeal.output)
        XCTAssertTrue(okHeal.output.contains("Auto-healed 2537590 runner stack"), okHeal.output)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/wine/aarch64-windows/ntdll.dll")), patchedNtdllDll)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so")), patchedNtdllSo)

        // 2. Replaced file (ntdll.dll) updated in place under the SAME folder name (crossover-27.0.0.41303-fex):
        // stock hash no longer matches -> hook MUST abort cleanly without reinstating old patched build!
        let updatedStockNtdllDll = Data("stock-ntdll-dll-v2-in-place-update".utf8)
        try updatedStockNtdllDll.write(to: cx41303.appendingPathComponent("lib/wine/aarch64-windows/ntdll.dll"))
        try simulateRefresh()

        let blockedHeal = await runner.run(
            executable: prelaunchScript.path,
            arguments: ["prelaunch", "FlightSimulator2024.exe"],
            environment: ["HOME": fakeHome.path, "PATH": "/usr/bin:/bin"]
        )
        XCTAssertEqual(blockedHeal.exitCode, 0, blockedHeal.output)
        XCTAssertTrue(blockedHeal.output.contains("Aborting runner stack auto-heal"), blockedHeal.output)
        XCTAssertTrue(blockedHeal.output.contains("shared runner file 'lib/wine/aarch64-windows/ntdll.dll' changed since install"), blockedHeal.output)
        XCTAssertFalse(blockedHeal.output.contains("Auto-healed"), blockedHeal.output)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/wine/aarch64-windows/ntdll.dll")), updatedStockNtdllDll)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so")), Data("stock-ntdll-so-v1".utf8))
        let linkType = try fm.attributesOfItem(atPath: runnerDir.appendingPathComponent("lib/aarch64").path)[.type] as? FileAttributeType
        XCTAssertEqual(linkType, .typeSymbolicLink)
    }

    func testMaterializesSymlinkedAarch64WindowsDirOnInstallAndPrelaunchHeal() async throws {
        let fm = FileManager.default
        let appId: UInt32 = 2537590
        let fakeHome = tempRoot.appendingPathComponent("home-np132", isDirectory: true)
        let launchersDir = fakeHome.appendingPathComponent("Library/Application Support/notproton/launchers", isDirectory: true)
        let pluginsDir = fakeHome.appendingPathComponent("Library/Application Support/notproton/plugins", isDirectory: true)
        let notProtonDir = fakeHome.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        let cx41428 = fakeHome.appendingPathComponent("Library/Application Support/notproton/runners/crossover-27.0.0.41428-fex/CrossOver", isDirectory: true)

        try fm.createDirectory(at: cx41428.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cx41428.appendingPathComponent("lib/aarch64"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cx41428.appendingPathComponent("lib/wine/aarch64-windows"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cx41428.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)
        try fm.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        try Data("host".utf8).write(to: notProtonDir.appendingPathComponent("plugin-host.dylib"))
        try Data("1.3.2\n".utf8).write(to: notProtonDir.appendingPathComponent("dylib.version"))

        let stockXta = Data("stock-xtajit64-1.3.2".utf8)
        let stockMvk = Data("stock-mvk-1.3.2".utf8)
        try stockXta.write(to: cx41428.appendingPathComponent("lib/wine/aarch64-windows/xtajit64.dll"))
        try stockMvk.write(to: cx41428.appendingPathComponent("lib/aarch64/libMoltenVK.dylib"))

        let runnerDir = launchersDir.appendingPathComponent("\(appId)/runner", isDirectory: true)
        func simulateNotProton132Clone() throws {
            if fm.fileExists(atPath: runnerDir.path) { try fm.removeItem(at: runnerDir) }
            try fm.createDirectory(at: runnerDir.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: runnerDir.appendingPathComponent("bin"), withDestinationURL: cx41428.appendingPathComponent("bin"))
            try fm.createSymbolicLink(at: runnerDir.appendingPathComponent("lib/aarch64"), withDestinationURL: cx41428.appendingPathComponent("lib/aarch64"))
            // NotProton 1.3.2 symlinks lib/wine/aarch64-windows directly to the shared runner.
            try fm.createSymbolicLink(at: runnerDir.appendingPathComponent("lib/wine/aarch64-windows"), withDestinationURL: cx41428.appendingPathComponent("lib/wine/aarch64-windows"))
        }
        try simulateNotProton132Clone()

        let patchedXta = Data("patched-xtajit64-keepafp".utf8)
        let patchedMvk = Data("patched-mvk-b32".utf8)
        let runtimeDir = tempRoot.appendingPathComponent("runtime-np132", isDirectory: true)
        try fm.createDirectory(at: runtimeDir.appendingPathComponent("msfs2024"), withIntermediateDirectories: true)
        try patchedXta.write(to: runtimeDir.appendingPathComponent("msfs2024/xtajit64.dll"))
        try patchedMvk.write(to: runtimeDir.appendingPathComponent("msfs2024/libMoltenVK.dylib"))

        let prefixDir = tempRoot.appendingPathComponent("pfx-np132", isDirectory: true)
        try fm.createDirectory(at: prefixDir.appendingPathComponent("drive_c/windows/system32"), withIntermediateDirectories: true)

        let manifest = GameManifest(
            id: "msfs-2024",
            title: "Microsoft Flight Simulator 2024",
            steamAppId: appId,
            executable: "FlightSimulator2024.exe",
            supportTier: .playable,
            graphicsBackend: "D3DMetal 4 + MetalFX",
            summary: "test",
            strategy: .runnerStack,
            payloads: [
                FilePayload(source: "msfs2024/xtajit64.dll", destination: "lib/wine/aarch64-windows/xtajit64.dll", targetScope: .notProtonRunner, sha256: sha256(patchedXta)),
                FilePayload(source: "msfs2024/libMoltenVK.dylib", destination: "lib/aarch64/libMoltenVK.dylib", targetScope: .notProtonRunner, sha256: sha256(patchedMvk)),
            ],
            runnerStack: RunnerStackConfig(
                materializePaths: ["lib/aarch64", "lib/wine/aarch64-windows", "lib/wine/aarch64-unix"],
                moltenVKCacheFormat: "hb5",
                moltenVKCacheSubpath: "highball/FlightSimulator2024.exe",
                runningProcessPattern: "NeverRunningMSFSProcessXYZ"
            )
        )

        let install = InstalledGame(
            steamAppId: appId,
            name: manifest.title,
            installDirectory: tempRoot.appendingPathComponent("game-np132", isDirectory: true),
            compatDataPrefix: prefixDir
        )
        let strategy = RunnerStackStrategy(
            runtimeDirectory: runtimeDir,
            notProtonLaunchersDirectory: launchersDir,
            darwinUserCacheDirectory: tempRoot.appendingPathComponent("cache-np132", isDirectory: true),
            isProcessRunning: { _ in false }
        )

        // 1. Fresh install materializes BOTH lib/aarch64 and lib/wine/aarch64-windows without mutating shared runner.
        let res = await strategy.install(manifest: manifest, installation: install)
        XCTAssertTrue(res.succeeded, res.message)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/wine/aarch64-windows/xtajit64.dll")), patchedXta)
        XCTAssertEqual(try Data(contentsOf: cx41428.appendingPathComponent("lib/wine/aarch64-windows/xtajit64.dll")), stockXta)

        // 2. After NotProton 1.3.2 re-clones (re-symlinking lib/wine/aarch64-windows), prelaunch auto-heal succeeds!
        let hookMgr = AthenaHookManager(runtimeBuildDirectory: runtimeDir, home: fakeHome)
        try hookMgr.syncGameProfilePluginConf(for: manifest, profile: GameProfile(appId: appId, values: ["CX_GRAPHICS_BACKEND": "d3dmetal"]))
        try simulateNotProton132Clone()

        let heal = await SystemProcessRunner().run(
            executable: hookMgr.installedPrelaunchScriptURL(for: appId).path,
            arguments: ["prelaunch", "FlightSimulator2024.exe"],
            environment: ["HOME": fakeHome.path, "PATH": "/usr/bin:/bin"]
        )
        XCTAssertEqual(heal.exitCode, 0, heal.output)
        XCTAssertTrue(heal.output.contains("Auto-healed 2537590 runner stack"), heal.output)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/wine/aarch64-windows/xtajit64.dll")), patchedXta)
        XCTAssertEqual(try Data(contentsOf: runnerDir.appendingPathComponent("lib/aarch64/libMoltenVK.dylib")), patchedMvk)
        XCTAssertEqual(try Data(contentsOf: cx41428.appendingPathComponent("lib/wine/aarch64-windows/xtajit64.dll")), stockXta)
    }
}
