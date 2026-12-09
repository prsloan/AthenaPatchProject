// AthenaPatchInterfaceTests -- Unit tests for MSFS 2024 RunnerStackStrategy, archive extraction,
// optional UserCfg.opt presets, MSFSLogAnalyzer, and AsoboCrashDiagnoser.
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation
import XCTest
@testable import AthenaPatchInterface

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
        XCTAssertEqual(msfs.payloads.count, 29)
        XCTAssertEqual(msfs.payloadArchive, "msfs2024-fex-stack.tar.gz")
        XCTAssertEqual(msfs.runnerStack?.moltenVKCacheFormat, "hb5")
        XCTAssertEqual(msfs.defaultEnv["NOTPROTON_ATHENA_2537590"], "1")
        try msfs.validate()

        // Verify NotProton FEX per-game plugin conf rendering stays within NotProton's 16-env limit
        let profile = GameProfile(appId: 2537590, values: msfs.defaultEnv)
        let conf = AthenaHookManager.renderGameProfileConf(for: msfs, profile: profile)
        XCTAssertTrue(conf.contains("[NOTPROTON_ATHENA_2537590]"))
        XCTAssertTrue(conf.contains("apps = 2537590"))
        XCTAssertTrue(conf.contains("inject = 1"))
        XCTAssertTrue(conf.contains("overrides = d3d12,d3d12core,dxgi,d3d11,d3d10core=n,b;gameoverlayrenderer64,gameoverlayrenderer=d"))
        XCTAssertTrue(conf.contains("env = DXVK_RELAX_FEATURES=1"))
        XCTAssertTrue(conf.contains("env = VKD3D_CONFIG=force_native_fp16,no_staggered_submit"))
        XCTAssertTrue(conf.contains("env = VKD3D_DISABLE_EXTENSIONS=VK_KHR_maintenance7"))
        XCTAssertTrue(conf.contains("env = VKD3D_FEATURE_LEVEL=12_1"))
        XCTAssertTrue(conf.contains("env = VKD3D_SHADER_MODEL=6_7"))
        XCTAssertTrue(conf.contains("env = HB_VKD3D_GS_FASTFAIL=1"))
        XCTAssertTrue(conf.contains("env = HB_FEX_MAPJIT=1"))
        XCTAssertTrue(conf.contains("env = HB_LOCAL_TIMER=1"))
        let envLineCount = conf.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("env = ") }.count
        XCTAssertEqual(envLineCount, 15)
        XCTAssertLessThanOrEqual(envLineCount, 16)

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
}
