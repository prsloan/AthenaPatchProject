// AthenaPatchInterfaceTests -- Unit tests for PayloadRepository (SHA-256 verification, cache fallback, update checks).
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

private struct MockHTTPFetcher: HTTPFetching {
    let responses: [String: Data]

    func fetchData(from url: URL) async throws -> Data {
        guard let data = responses[url.absoluteString] else {
            throw PayloadRepositoryError.httpStatus(statusCode: 404, url: url.absoluteString)
        }
        return data
    }
}

/// Serves canned responses and records every URL it is asked for.
private final class RecordingHTTPFetcher: HTTPFetching, @unchecked Sendable {
    private let lock = NSLock()
    private let responses: [String: Data]
    private var recorded: [String] = []

    init(responses: [String: Data]) {
        self.responses = responses
    }

    var requestedURLs: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func fetchData(from url: URL) async throws -> Data {
        lock.withLock { recorded.append(url.absoluteString) }
        guard let data = responses[url.absoluteString] else {
            throw PayloadRepositoryError.httpStatus(statusCode: 404, url: url.absoluteString)
        }
        return data
    }
}

final class PayloadRepositoryTests: XCTestCase {
    private var tmpDir: URL!
    private var localBuildDir: URL!
    private var cacheDir: URL!
    private var fakeHome: URL!
    private var gameDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("athena-payload-repo-tests-\(UUID().uuidString)", isDirectory: true)
        localBuildDir = tmpDir.appendingPathComponent("runtime-build", isDirectory: true)
        cacheDir = tmpDir.appendingPathComponent("payloads-cache", isDirectory: true)
        fakeHome = tmpDir.appendingPathComponent("home", isDirectory: true)
        gameDir = tmpDir.appendingPathComponent("ForzaHorizon6", isDirectory: true)
        try FileManager.default.createDirectory(at: localBuildDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: gameDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tmpDir {
            try? FileManager.default.removeItem(at: tmpDir)
        }
    }

    func testDownloadVerifiesSHA256RejectsTamperedPayloadAndSupportsCacheFallback() async throws {
        let goodBytes = Data("VERIFIED-FH6-PROXY-V2".utf8)
        let goodHash = PayloadRepository.sha256Hex(of: goodBytes)
        let badBytes = Data("TAMPERED-BYTES".utf8)

        let indexURL = URL(string: "https://example.test/releases/payloads-manifest.json")!
        let goodURL = "https://example.test/releases/d3d12-fh6.dll"
        let tamperedURL = "https://example.test/releases/tampered.dll"

        let index = PayloadIndex(
            version: "0.2.0",
            releaseTag: "v0.2.0",
            artifacts: [
                "d3d12-fh6.dll": PayloadArtifact(fileName: "d3d12-fh6.dll", url: goodURL, sha256: goodHash, sizeBytes: goodBytes.count),
                "tampered.dll": PayloadArtifact(fileName: "tampered.dll", url: tamperedURL, sha256: goodHash, sizeBytes: badBytes.count),
            ]
        )
        let indexData = try JSONEncoder().encode(index)
        let http = MockHTTPFetcher(responses: [
            indexURL.absoluteString: indexData,
            goodURL: goodBytes,
            tamperedURL: badBytes,
        ])

        let repo = PayloadRepository(
            localBuildDirectory: localBuildDir,
            cacheDirectory: cacheDir,
            indexURL: indexURL,
            http: http
        )

        // 1. Tampered artifact MUST be rejected before writing to disk
        do {
            _ = try await repo.downloadPayload(named: "tampered.dll", from: index)
            XCTFail("Expected checksumMismatch error")
        } catch let err as PayloadRepositoryError {
            if case .checksumMismatch(let name, _, _) = err {
                XCTAssertEqual(name, "tampered.dll")
            } else {
                XCTFail("Unexpected error: \(err)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheDir.appendingPathComponent("tampered.dll").path))

        // 2. Sync downloads verified payload into cache; second sync skips as alreadyUpToDate
        let firstSync = try await repo.syncPayloads(names: ["d3d12-fh6.dll", "nonexistent.dll"])
        XCTAssertEqual(firstSync.first { $0.fileName == "d3d12-fh6.dll" }?.action, .downloaded)
        XCTAssertEqual(firstSync.first { $0.fileName == "nonexistent.dll" }?.action, .missingFromIndex)

        let secondSync = try await repo.syncPayloads(names: ["d3d12-fh6.dll"])
        XCTAssertEqual(secondSync.first?.action, .alreadyUpToDate)

        // 3. Fallback resolution uses cache when localBuildDir is empty, and prefers localBuildDir when present
        XCTAssertEqual(repo.resolvePayload(named: "d3d12-fh6.dll")?.path, cacheDir.appendingPathComponent("d3d12-fh6.dll").path)

        let strategy = DeclarativeManifestStrategy(runtimeDirectory: localBuildDir, fallbackRuntimeDirectory: cacheDir)
        let manifest = GameManifest(
            id: "forza-horizon-6",
            title: "Forza Horizon 6",
            steamAppId: 2483190,
            executable: "forzahorizon6.exe",
            supportTier: .verified,
            graphicsBackend: "D3DMetal 4",
            summary: "FH6",
            strategy: .declarative,
            payloads: [FilePayload(source: "d3d12-fh6.dll", destination: "d3d12.dll")]
        )
        let install = InstalledGame(steamAppId: 2483190, name: "Forza Horizon 6", installDirectory: gameDir)
        let res = await strategy.install(manifest: manifest, installation: install)
        XCTAssertTrue(res.succeeded, res.message)
        XCTAssertEqual(try Data(contentsOf: gameDir.appendingPathComponent("d3d12.dll")), goodBytes)

        // Dev build overrides cached payload when present
        let devBytes = Data("LOCAL-DEV-BUILD".utf8)
        try devBytes.write(to: localBuildDir.appendingPathComponent("d3d12-fh6.dll"))
        XCTAssertEqual(repo.resolvePayload(named: "d3d12-fh6.dll")?.path, localBuildDir.appendingPathComponent("d3d12-fh6.dll").path)
    }

    func testFetchMissingPayloadsDownloadsOnlyWhatIsMissingAndThenStaysOffline() async throws {
        let base = "https://example.test/releases/"
        let indexURL = URL(string: base + "payloads-manifest.json")!
        let builtBytes = Data("LOCALLY-BUILT".utf8)
        let cachedOldBytes = Data("CACHED-OLDER-BUILD".utf8)
        let releaseBytes = Data("RELEASE-BUILD".utf8)
        let releaseHash = PayloadRepository.sha256Hex(of: releaseBytes)
        let names = ["built.dll", "cached.dll", "missing.dll"]

        let index = PayloadIndex(
            version: "0.2.1",
            releaseTag: "v0.2.1",
            artifacts: Dictionary(uniqueKeysWithValues: names.map {
                ($0, PayloadArtifact(fileName: $0, url: base + $0, sha256: releaseHash, sizeBytes: releaseBytes.count))
            })
        )
        var responses = [indexURL.absoluteString: try JSONEncoder().encode(index)]
        for name in names { responses[base + name] = releaseBytes }
        let http = RecordingHTTPFetcher(responses: responses)
        let repo = PayloadRepository(
            localBuildDirectory: localBuildDir,
            cacheDirectory: cacheDir,
            indexURL: indexURL,
            http: http
        )
        let manifest = GameManifest(
            id: "game", title: "Game", steamAppId: 1, executable: "g.exe", supportTier: .testing,
            graphicsBackend: "D3DMetal", summary: "s", strategy: .declarative,
            payloads: names.map { FilePayload(source: $0, destination: $0) }
                // The same source deployed twice is still one download.
                + [FilePayload(source: "missing.dll", destination: "copy/missing.dll")]
        )
        try builtBytes.write(to: localBuildDir.appendingPathComponent("built.dll"))
        try cachedOldBytes.write(to: cacheDir.appendingPathComponent("cached.dll"))

        XCTAssertEqual(repo.missingPayloadSources(for: manifest), ["missing.dll"])

        let fetched = try await repo.fetchMissingPayloads(for: manifest)
        XCTAssertEqual(fetched.map(\.fileName), ["missing.dll"])
        XCTAssertEqual(fetched.first?.action, .downloaded)
        XCTAssertEqual(http.requestedURLs, [indexURL.absoluteString, base + "missing.dll"])
        XCTAssertEqual(try Data(contentsOf: cacheDir.appendingPathComponent("missing.dll")), releaseBytes)
        // A local build is not shadowed, and a cached copy is not replaced by the newer release build.
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheDir.appendingPathComponent("built.dll").path))
        XCTAssertEqual(try Data(contentsOf: cacheDir.appendingPathComponent("cached.dll")), cachedOldBytes)

        // Everything resolves now, so nothing is requested, not even the index.
        XCTAssertEqual(repo.missingPayloadSources(for: manifest), [])
        let again = try await repo.fetchMissingPayloads(for: manifest)
        XCTAssertEqual(again, [])
        XCTAssertEqual(http.requestedURLs.count, 2)
    }

    func testCheckUpdatesDetectsOutdatedDeployedGamePayloadAndHook() async throws {
        let oldGameBytes = Data("OLD-FH6-V1".utf8)
        let newGameBytes = Data("NEW-FH6-V2".utf8)
        let oldHookBytes = Data("OLD-HOOK-V1".utf8)
        let newHookBytes = Data("NEW-HOOK-V2".utf8)

        try oldGameBytes.write(to: gameDir.appendingPathComponent("d3d12.dll"))
        let pluginsDir = fakeHome.appendingPathComponent("Library/Application Support/notproton/plugins", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        try oldHookBytes.write(to: pluginsDir.appendingPathComponent("athena-engine.dylib"))

        let indexURL = URL(string: "https://example.test/releases/payloads-manifest.json")!
        let index = PayloadIndex(
            version: "0.2.0",
            releaseTag: "v0.2.0",
            artifacts: [
                "d3d12-fh6.dll": PayloadArtifact(
                    fileName: "d3d12-fh6.dll",
                    url: "https://example.test/d3d12-fh6.dll",
                    sha256: PayloadRepository.sha256Hex(of: newGameBytes)
                ),
                "athena-engine.dylib": PayloadArtifact(
                    fileName: "athena-engine.dylib",
                    url: "https://example.test/athena-engine.dylib",
                    sha256: PayloadRepository.sha256Hex(of: newHookBytes)
                ),
            ]
        )
        let http = MockHTTPFetcher(responses: [indexURL.absoluteString: try JSONEncoder().encode(index)])
        let repo = PayloadRepository(localBuildDirectory: localBuildDir, cacheDirectory: cacheDir, indexURL: indexURL, http: http)
        let hookMgr = AthenaHookManager(runtimeBuildDirectory: localBuildDir, fallbackCacheDirectory: cacheDir, home: fakeHome)

        let manifest = GameManifest(
            id: "forza-horizon-6",
            title: "Forza Horizon 6",
            steamAppId: 2483190,
            executable: "forzahorizon6.exe",
            supportTier: .verified,
            graphicsBackend: "D3DMetal 4",
            summary: "FH6",
            strategy: .declarative,
            payloads: [FilePayload(source: "d3d12-fh6.dll", destination: "d3d12.dll")]
        )
        let entry = LibraryEntry(
            manifest: manifest,
            installation: InstalledGame(steamAppId: 2483190, name: "Forza Horizon 6", installDirectory: gameDir),
            fixStatus: .installed,
            activeProfile: nil,
            recommendedProfile: HardwarePresetResolver.Resolution(profile: GameProfile(appId: 2483190), appliedRuleIds: [])
        )

        let report = try await repo.checkUpdates(entries: [entry], hookManager: hookMgr)
        XCTAssertTrue(report.hasUpdates)
        XCTAssertEqual(report.updates.count, 2)
        XCTAssertTrue(report.updates.contains { $0.targetId == "forza-horizon-6" })
        XCTAssertTrue(report.updates.contains { $0.targetId == "athena-engine-hook" })
    }
}
