// AthenaPatchInterfaceTests -- Unit tests for MSFS 2024 Supported Add-ons (FSLTLManager & BeyondATCManager).
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import XCTest
@testable import AthenaPatchInterface

private final class AddonsStubHTTP: HTTPFetching, @unchecked Sendable {
    var responses: [URL: Data] = [:]
    var errors: [URL: Error] = [:]
    func fetchData(from url: URL) async throws -> Data {
        if let error = errors[url] {
            throw error
        }
        guard let data = responses[url] else {
            throw URLError(.fileDoesNotExist)
        }
        return data
    }
}

private final class AddonsStubRunner: ProcessRunning, @unchecked Sendable {
    struct RecordedLaunch: Equatable {
        let executable: String
        let arguments: [String]
        let currentDirectory: URL?
    }

    var commands: [[String]] = []
    var detachedLaunches: [RecordedLaunch] = []
    var handler: ((String, [String], [String: String]) -> ProcessResult)?

    func run(executable: String, arguments: [String], environment: [String: String]) async -> ProcessResult {
        commands.append([executable] + arguments)
        if let handler {
            return handler(executable, arguments, environment)
        }
        return ProcessResult(exitCode: 0, output: "")
    }

    func launchDetached(
        executable: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: URL?
    ) throws {
        detachedLaunches.append(RecordedLaunch(
            executable: executable,
            arguments: arguments,
            currentDirectory: currentDirectory
        ))
    }
}

final class MSFS2024AddonsTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("athena-msfs-addons-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    private func makeMSFSPrefix() throws -> (prefix: URL, community: URL) {
        let prefix = tempRoot.appendingPathComponent("msfs-pfx", isDirectory: true)
        let community = prefix.appendingPathComponent(
            "drive_c/users/crossover/AppData/Roaming/Microsoft Flight Simulator 2024/Packages/Community",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: community, withIntermediateDirectories: true)
        return (prefix, community)
    }

    private func makeRosettaRunnerHome() throws -> URL {
        let home = tempRoot.appendingPathComponent("home", isDirectory: true)
        let cxRoot = home.appendingPathComponent(
            "Library/Application Support/notproton/runners/crossover-27.0.0.41303-fex/CrossOver",
            isDirectory: true
        )
        let wine = cxRoot.appendingPathComponent("lib/wine/x86_64-unix/wine")
        let server = cxRoot.appendingPathComponent("bin/wineserver-x86")
        try FileManager.default.createDirectory(at: wine.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: server.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("stub".utf8).write(to: wine)
        try Data("stub".utf8).write(to: server)
        return home
    }

    // MARK: - FSLTLManager

    func testFSLTLParseReleaseJSONSortsPartsNaturallyAndSumsSize() throws {
        let json = Data("""
        {
          "tag_name": "1.7.0",
          "assets": [
            {"name": "modules.json", "size": 1024, "browser_download_url": "https://example.invalid/modules.json"},
            {"name": "full.zip.sf-part10", "size": 100, "browser_download_url": "https://example.invalid/part10"},
            {"name": "full.zip.sf-part02", "size": 200, "browser_download_url": "https://example.invalid/part02"},
            {"name": "full.zip.sf-part01", "size": 300, "browser_download_url": "https://example.invalid/part01"},
            {"name": "Liveries.zip.sf-part01", "size": 999, "browser_download_url": "https://example.invalid/liv01"}
          ]
        }
        """.utf8)

        let info = try FSLTLManager.parseReleaseJSON(json)
        XCTAssertEqual(info.tagName, "1.7.0")
        XCTAssertEqual(info.parts.map(\.name), ["full.zip.sf-part01", "full.zip.sf-part02", "full.zip.sf-part10"])
        XCTAssertEqual(info.expectedTotalBytes, 600)
    }

    func testFSLTLParseReleaseJSONRejectsMissingParts() {
        let json = Data("""
        {"tag_name": "1.7.0", "assets": [{"name": "base.zip", "size": 10, "browser_download_url": "https://example.invalid/base.zip"}]}
        """.utf8)
        XCTAssertThrowsError(try FSLTLManager.parseReleaseJSON(json))
    }

    func testFSLTLInspectAndRemove() throws {
        let (prefix, community) = try makeMSFSPrefix()
        let mgr = FSLTLManager()

        XCTAssertFalse(mgr.inspect(msfsPrefix: prefix).isInstalled)

        let pkg = community.appendingPathComponent("fsltl-traffic-base", isDirectory: true)
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        try Data(#"{"package_version":"1.7.0"}"#.utf8).write(to: pkg.appendingPathComponent("manifest.json"))
        try Data("{}".utf8).write(to: pkg.appendingPathComponent("layout.json"))
        try Data("<ModelMatchRuleSet/>".utf8).write(to: pkg.appendingPathComponent("FSLTL_rules_Option1.vmr"))

        let installed = mgr.inspect(msfsPrefix: prefix)
        XCTAssertTrue(installed.isInstalled)
        XCTAssertEqual(installed.installedVersion, "1.7.0")
        XCTAssertTrue(installed.hasVMRRules)

        let afterRemove = try mgr.remove(msfsPrefix: prefix)
        XCTAssertFalse(afterRemove.isInstalled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pkg.path))
    }

    func testFSLTLInstallDownloadsAssemblesUnpacksAndVerifiesSize() async throws {
        let (prefix, _) = try makeMSFSPrefix()
        let apiURL = URL(string: "https://example.invalid/fsltl/latest")!
        let http = AddonsStubHTTP()
        http.responses[apiURL] = Data("""
        {
          "tag_name": "1.7.0",
          "assets": [
            {"name": "full.zip.sf-part01", "size": 5, "browser_download_url": "https://example.invalid/p1"},
            {"name": "full.zip.sf-part02", "size": 4, "browser_download_url": "https://example.invalid/p2"}
          ]
        }
        """.utf8)

        let runner = AddonsStubRunner()
        runner.handler = { executable, args, _ in
            if executable == "/usr/bin/curl", let outIdx = args.firstIndex(of: "-o"), outIdx + 1 < args.count {
                let outPath = args[outIdx + 1]
                let payload = outPath.hasSuffix("part01") ? Data("HELLO".utf8) : Data("1234".utf8)
                try? payload.write(to: URL(fileURLWithPath: outPath))
                return ProcessResult(exitCode: 0, output: "")
            }
            if executable == "/usr/bin/tar", let cIdx = args.firstIndex(of: "-C"), cIdx + 1 < args.count {
                let stageDir = URL(fileURLWithPath: args[cIdx + 1], isDirectory: true)
                try? Data(#"{"package_version":"1.7.0"}"#.utf8).write(to: stageDir.appendingPathComponent("manifest.json"))
                try? Data("{}".utf8).write(to: stageDir.appendingPathComponent("layout.json"))
                try? Data("<v/>".utf8).write(to: stageDir.appendingPathComponent("FSLTL_rules_Option1.vmr"))
                return ProcessResult(exitCode: 0, output: "")
            }
            return ProcessResult(exitCode: 0, output: "")
        }

        let mgr = FSLTLManager(http: http, processRunner: runner, releaseAPIURL: apiURL)
        let result = try await mgr.install(msfsPrefix: prefix, stagingRoot: tempRoot)
        XCTAssertEqual(result.outcome, .installed)
        XCTAssertEqual(result.releaseVersion, "1.7.0")
        XCTAssertTrue(result.state.isInstalled)
        XCTAssertEqual(result.state.installedVersion, "1.7.0")
        XCTAssertTrue(result.state.hasVMRRules)
    }

    // MARK: - FSLTLManager install safety

    private static let fsltlAPIURL = URL(string: "https://example.invalid/fsltl/latest")!

    /// A release with two parts whose bytes are "HELLO" and "1234".
    private func makeFSLTLHTTP(tag: String = "1.7.0", digests: (String, String)? = nil) -> AddonsStubHTTP {
        func digestField(_ value: String?) -> String {
            value.map { #", "digest": "sha256:\#($0)""# } ?? ""
        }
        let http = AddonsStubHTTP()
        http.responses[Self.fsltlAPIURL] = Data("""
        {
          "tag_name": "\(tag)",
          "assets": [
            {"name": "full.zip.sf-part01", "size": 5, "browser_download_url": "https://example.invalid/p1"\(digestField(digests?.0))},
            {"name": "full.zip.sf-part02", "size": 4, "browser_download_url": "https://example.invalid/p2"\(digestField(digests?.1))}
          ]
        }
        """.utf8)
        return http
    }

    /// A runner whose curl writes the two parts and whose tar "unpacks" by calling `unpack` with the staging folder.
    private func makeFSLTLRunner(
        part1: Data = Data("HELLO".utf8),
        part2: Data = Data("1234".utf8),
        unpack: @escaping (URL) -> Void
    ) -> AddonsStubRunner {
        let runner = AddonsStubRunner()
        runner.handler = { executable, args, _ in
            if executable == "/usr/bin/curl", let outIdx = args.firstIndex(of: "-o"), outIdx + 1 < args.count {
                let outPath = args[outIdx + 1]
                try? (outPath.hasSuffix("part01") ? part1 : part2).write(to: URL(fileURLWithPath: outPath))
            }
            if executable == "/usr/bin/tar", let cIdx = args.firstIndex(of: "-C"), cIdx + 1 < args.count {
                unpack(URL(fileURLWithPath: args[cIdx + 1], isDirectory: true))
            }
            return ProcessResult(exitCode: 0, output: "")
        }
        return runner
    }

    private func writePackage(at directory: URL, version: String, marker: String? = nil) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data(#"{"package_version":"\#(version)"}"#.utf8).write(to: directory.appendingPathComponent("manifest.json"))
        try? Data("{}".utf8).write(to: directory.appendingPathComponent("layout.json"))
        if let marker {
            try? Data(marker.utf8).write(to: directory.appendingPathComponent("marker.txt"))
        }
    }

    private func curlCount(_ runner: AddonsStubRunner) -> Int {
        runner.commands.filter { $0.first == "/usr/bin/curl" }.count
    }

    private func communityLeftovers(_ community: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: community.path)) ?? [])
            .filter { $0.hasPrefix(".") }
    }

    func testFSLTLInstallKeepsInstalledPackageWhenArchiveHasNoPackage() async throws {
        let (prefix, community) = try makeMSFSPrefix()
        let installedDir = community.appendingPathComponent("fsltl-traffic-base", isDirectory: true)
        writePackage(at: installedDir, version: "1.6.0", marker: "old")

        // The archive unpacks, but to something that is not a package.
        let runner = makeFSLTLRunner { stage in
            try? Data("readme".utf8).write(to: stage.appendingPathComponent("README.txt"))
        }
        let mgr = FSLTLManager(http: makeFSLTLHTTP(), processRunner: runner, releaseAPIURL: Self.fsltlAPIURL)

        do {
            _ = try await mgr.install(msfsPrefix: prefix, stagingRoot: tempRoot)
            XCTFail("Expected invalidArchive")
        } catch let error as FSLTLError {
            guard case .invalidArchive = error else { return XCTFail("Unexpected error \(error)") }
        }

        let state = mgr.inspect(msfsPrefix: prefix)
        XCTAssertTrue(state.isInstalled, "The working install must survive a bad archive")
        XCTAssertEqual(state.installedVersion, "1.6.0")
        XCTAssertEqual(try String(contentsOf: installedDir.appendingPathComponent("marker.txt"), encoding: .utf8), "old")
        XCTAssertEqual(communityLeftovers(community), [], "Staging must be cleaned up")
    }

    func testFSLTLInstallAcceptsArchiveThatWrapsThePackageInAFolder() async throws {
        let (prefix, community) = try makeMSFSPrefix()
        writePackage(at: community.appendingPathComponent("fsltl-traffic-base", isDirectory: true), version: "1.6.0", marker: "old")

        let runner = makeFSLTLRunner { [self] stage in
            writePackage(at: stage.appendingPathComponent("fsltl-traffic-base", isDirectory: true), version: "1.7.0", marker: "new")
        }
        let mgr = FSLTLManager(http: makeFSLTLHTTP(), processRunner: runner, releaseAPIURL: Self.fsltlAPIURL)

        let result = try await mgr.install(msfsPrefix: prefix, stagingRoot: tempRoot)
        XCTAssertEqual(result.outcome, .installed)
        XCTAssertEqual(result.state.installedVersion, "1.7.0")
        let marker = community.appendingPathComponent("fsltl-traffic-base/marker.txt")
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "new")
        XCTAssertEqual(communityLeftovers(community), [], "Staging and the set-aside copy must be cleaned up")
    }

    func testFSLTLInstallSkipsDownloadWhenAlreadyLatestUnlessForced() async throws {
        let (prefix, community) = try makeMSFSPrefix()
        writePackage(at: community.appendingPathComponent("fsltl-traffic-base", isDirectory: true), version: "1.7.0", marker: "old")

        let runner = makeFSLTLRunner { [self] stage in
            writePackage(at: stage, version: "1.7.0", marker: "new")
        }
        // The tag has a leading "v"; the manifest does not. They are still the same version.
        let mgr = FSLTLManager(http: makeFSLTLHTTP(tag: "v1.7.0"), processRunner: runner, releaseAPIURL: Self.fsltlAPIURL)

        let skipped = try await mgr.install(msfsPrefix: prefix, stagingRoot: tempRoot)
        XCTAssertEqual(skipped.outcome, .alreadyUpToDate)
        XCTAssertEqual(skipped.releaseVersion, "v1.7.0")
        XCTAssertTrue(runner.commands.isEmpty, "Nothing may be downloaded or unpacked")

        let forced = try await mgr.install(msfsPrefix: prefix, force: true, stagingRoot: tempRoot)
        XCTAssertEqual(forced.outcome, .installed)
        XCTAssertEqual(curlCount(runner), 2)
        let marker = community.appendingPathComponent("fsltl-traffic-base/marker.txt")
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "new")
    }

    func testFSLTLInstallVerifiesPartDigests() async throws {
        let (prefix, community) = try makeMSFSPrefix()
        let good = (
            PayloadRepository.sha256Hex(of: Data("HELLO".utf8)),
            PayloadRepository.sha256Hex(of: Data("1234".utf8))
        )

        // Matching digests install.
        let okRunner = makeFSLTLRunner { [self] stage in writePackage(at: stage, version: "1.7.0") }
        let okMgr = FSLTLManager(http: makeFSLTLHTTP(digests: good), processRunner: okRunner, releaseAPIURL: Self.fsltlAPIURL)
        let installed = try await okMgr.install(msfsPrefix: prefix, stagingRoot: tempRoot)
        XCTAssertEqual(installed.outcome, .installed)

        // The second part has the right size but the wrong bytes.
        let badRunner = makeFSLTLRunner(part2: Data("9999".utf8)) { [self] stage in
            writePackage(at: stage, version: "1.8.0")
        }
        let badMgr = FSLTLManager(http: makeFSLTLHTTP(tag: "1.8.0", digests: good), processRunner: badRunner, releaseAPIURL: Self.fsltlAPIURL)
        do {
            _ = try await badMgr.install(msfsPrefix: prefix, stagingRoot: tempRoot)
            XCTFail("Expected checksumMismatch")
        } catch let error as FSLTLError {
            guard case .checksumMismatch(let part, let expected, _) = error else { return XCTFail("Unexpected error \(error)") }
            XCTAssertEqual(part, "full.zip.sf-part02")
            XCTAssertEqual(expected, good.1)
        }
        XCTAssertFalse(badRunner.commands.contains { $0.first == "/usr/bin/tar" }, "A corrupt download must never be unpacked")
        XCTAssertEqual(badMgr.inspect(msfsPrefix: prefix).installedVersion, "1.7.0")
        XCTAssertEqual(communityLeftovers(community), [])
    }

    func testFSLTLInstallRejectsPartOfTheWrongSize() async throws {
        let (prefix, _) = try makeMSFSPrefix()
        let runner = makeFSLTLRunner(part1: Data("HELL".utf8)) { _ in }
        let mgr = FSLTLManager(http: makeFSLTLHTTP(), processRunner: runner, releaseAPIURL: Self.fsltlAPIURL)
        do {
            _ = try await mgr.install(msfsPrefix: prefix, stagingRoot: tempRoot)
            XCTFail("Expected sizeMismatch")
        } catch let error as FSLTLError {
            XCTAssertEqual(error, .sizeMismatch(part: "full.zip.sf-part01", expected: 5, actual: 4))
        }
        XCTAssertEqual(curlCount(runner), 1, "The install stops at the first bad part")
    }

    func testFSLTLInstallChecksFreeSpaceBeforeDownloading() async throws {
        let (prefix, community) = try makeMSFSPrefix()
        // 9 bytes to download with a 5-byte largest part, so staging needs 14. Unpacked estimate is 9 x 5.8 = 52.
        let stagingNeed: Int64 = 14
        let communityNeed = Int64(9 * FSLTLBaseModels.estimatedUnpackRatio)

        func install(_ space: @escaping @Sendable (URL) -> VolumeSpace?) async -> (Result<FSLTLInstallResult, Error>, AddonsStubRunner) {
            let runner = makeFSLTLRunner { [self] stage in writePackage(at: stage, version: "1.7.0") }
            let mgr = FSLTLManager(http: makeFSLTLHTTP(), processRunner: runner, releaseAPIURL: Self.fsltlAPIURL, volumeSpace: space)
            do {
                return (.success(try await mgr.install(msfsPrefix: prefix, force: true, stagingRoot: tempRoot)), runner)
            } catch {
                return (.failure(error), runner)
            }
        }
        func assertInsufficient(_ result: Result<FSLTLInstallResult, Error>, required: Int64, line: UInt = #line) {
            guard case .failure(let error as FSLTLError) = result,
                  case .insufficientDiskSpace(_, let requiredBytes, _) = error else {
                return XCTFail("Expected insufficientDiskSpace, got \(result)", line: line)
            }
            XCTAssertEqual(requiredBytes, required, line: line)
        }
        let communityPath = community.path

        // One volume has to hold the download and the unpacked package together.
        let (oneVolumeShort, shortRunner) = await install { _ in
            VolumeSpace(availableBytes: stagingNeed + communityNeed - 1, volumeIdentifier: "disk1")
        }
        assertInsufficient(oneVolumeShort, required: stagingNeed + communityNeed)
        XCTAssertTrue(shortRunner.commands.isEmpty, "Nothing may be downloaded when it will not fit")

        let (oneVolumeEnough, _) = await install { _ in
            VolumeSpace(availableBytes: stagingNeed + communityNeed, volumeIdentifier: "disk1")
        }
        XCTAssertEqual(try oneVolumeEnough.get().outcome, .installed)

        // Two volumes are each checked for their own share.
        let (gameVolumeShort, _) = await install { url in
            url.path == communityPath
                ? VolumeSpace(availableBytes: communityNeed - 1, volumeIdentifier: "game")
                : VolumeSpace(availableBytes: stagingNeed, volumeIdentifier: "boot")
        }
        assertInsufficient(gameVolumeShort, required: communityNeed)

        let (bootVolumeShort, _) = await install { url in
            url.path == communityPath
                ? VolumeSpace(availableBytes: communityNeed, volumeIdentifier: "game")
                : VolumeSpace(availableBytes: stagingNeed - 1, volumeIdentifier: "boot")
        }
        assertInsufficient(bootVolumeShort, required: stagingNeed)

        // A volume that cannot be measured does not block the install.
        let (unknown, _) = await install { _ in nil }
        XCTAssertEqual(try unknown.get().outcome, .installed)
    }

    func testFSLTLInstallCancelledMidDownloadLeavesInstalledPackage() async throws {
        let (prefix, community) = try makeMSFSPrefix()
        writePackage(at: community.appendingPathComponent("fsltl-traffic-base", isDirectory: true), version: "1.6.0", marker: "old")

        // The task is cancelled while the first part is downloading.
        let runner = AddonsStubRunner()
        runner.handler = { executable, _, _ in
            if executable == "/usr/bin/curl" {
                withUnsafeCurrentTask { $0?.cancel() }
                return ProcessResult(exitCode: 15, output: "terminated")
            }
            return ProcessResult(exitCode: 0, output: "")
        }
        let mgr = FSLTLManager(http: makeFSLTLHTTP(), processRunner: runner, releaseAPIURL: Self.fsltlAPIURL)
        let stagingRoot = tempRoot.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)

        do {
            _ = try await mgr.install(msfsPrefix: prefix, stagingRoot: stagingRoot)
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected: a cancelled download is not reported as a failed one.
        }

        XCTAssertEqual(curlCount(runner), 1)
        XCTAssertEqual(mgr.inspect(msfsPrefix: prefix).installedVersion, "1.6.0")
        XCTAssertEqual(communityLeftovers(community), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path), [], "Downloaded parts must be removed")
    }

    func testFSLTLParseReleaseJSONReadsSHA256Digests() throws {
        let hex = String(repeating: "ab", count: 32)
        let json = Data("""
        {
          "tag_name": "1.7.0",
          "assets": [
            {"name": "full.zip.sf-part01", "size": 1, "browser_download_url": "https://example.invalid/p1", "digest": "sha256:\(hex.uppercased())"},
            {"name": "full.zip.sf-part02", "size": 1, "browser_download_url": "https://example.invalid/p2", "digest": "sha512:\(hex)"},
            {"name": "full.zip.sf-part03", "size": 1, "browser_download_url": "https://example.invalid/p3", "digest": null},
            {"name": "full.zip.sf-part04", "size": 1, "browser_download_url": "https://example.invalid/p4"}
          ]
        }
        """.utf8)
        let info = try FSLTLManager.parseReleaseJSON(json)
        XCTAssertEqual(info.parts.map(\.sha256), [hex, nil, nil, nil])
    }

    func testFSLTLInstallResumesVerifiedCachedPartsAfterNetworkFailure() async throws {
        let (prefix, _) = try makeMSFSPrefix()
        let stagingRoot = tempRoot.appendingPathComponent("resume-cache", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)

        let digests = (
            PayloadRepository.sha256Hex(of: Data("HELLO".utf8)),
            PayloadRepository.sha256Hex(of: Data("1234".utf8))
        )
        let http = makeFSLTLHTTP(tag: "1.7.0", digests: digests)

        // First attempt: part01 succeeds and verifies, part02 drops offline.
        let failingRunner = AddonsStubRunner()
        failingRunner.handler = { executable, args, _ in
            guard executable == "/usr/bin/curl", let outIdx = args.firstIndex(of: "-o"), outIdx + 1 < args.count else {
                return ProcessResult(exitCode: 0, output: "")
            }
            let outPath = args[outIdx + 1]
            if outPath.hasSuffix("part01") {
                try? Data("HELLO".utf8).write(to: URL(fileURLWithPath: outPath))
                return ProcessResult(exitCode: 0, output: "")
            }
            return ProcessResult(exitCode: 28, output: "curl: (28) Operation too slow")
        }
        let mgr1 = FSLTLManager(http: http, processRunner: failingRunner, releaseAPIURL: Self.fsltlAPIURL)
        do {
            _ = try await mgr1.install(msfsPrefix: prefix, stagingRoot: stagingRoot)
            XCTFail("Expected downloadFailed")
        } catch let error as FSLTLError {
            guard case .downloadFailed(let part, let code, _) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(part, "full.zip.sf-part02")
            XCTAssertEqual(code, 28)
            XCTAssertTrue(error.localizedDescription.contains("resume"))
        }

        // Verify curl stall-protection flags were passed.
        let curlArgs = try XCTUnwrap(failingRunner.commands.first { $0.first == "/usr/bin/curl" })
        XCTAssertTrue(curlArgs.contains("--connect-timeout"))
        XCTAssertTrue(curlArgs.contains("--speed-limit"))
        XCTAssertTrue(curlArgs.contains("--speed-time"))

        // Second attempt: part01 is already verified on disk, so only part02 is downloaded,
        // and free-space check subtracts the 5 already-cached bytes (remaining 4 + largest 5 = 9).
        let retryRunner = makeFSLTLRunner { [self] stage in
            writePackage(at: stage, version: "1.7.0")
        }
        let remainingStagingNeed: Int64 = 4 + 5
        let communityNeed = Int64(9 * FSLTLBaseModels.estimatedUnpackRatio)
        let mgr2 = FSLTLManager(
            http: http,
            processRunner: retryRunner,
            releaseAPIURL: Self.fsltlAPIURL,
            volumeSpace: { _ in VolumeSpace(availableBytes: remainingStagingNeed + communityNeed, volumeIdentifier: "disk1") }
        )
        let resumed = try await mgr2.install(msfsPrefix: prefix, stagingRoot: stagingRoot)
        XCTAssertEqual(resumed.outcome, .installed)
        XCTAssertEqual(curlCount(retryRunner), 1, "Verified part01 must be reused without re-downloading")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path),
            [],
            "Cache directory must be removed after a successful install"
        )
    }

    func testFSLTLFetchLatestReleaseExplainsRateLimitAndOutage() async {
        let http = AddonsStubHTTP()
        http.errors[Self.fsltlAPIURL] = PayloadRepositoryError.httpStatus(
            statusCode: 403,
            url: Self.fsltlAPIURL.absoluteString
        )
        let mgr = FSLTLManager(http: http, releaseAPIURL: Self.fsltlAPIURL)
        do {
            _ = try await mgr.fetchLatestRelease()
            XCTFail("Expected releaseMetadataFailed")
        } catch let error as FSLTLError {
            guard case .releaseMetadataFailed(let detail) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertTrue(detail.contains("rate limit"), "Got: \(detail)")
        } catch {
            XCTFail("Unexpected error \(error)")
        }

        http.errors[Self.fsltlAPIURL] = PayloadRepositoryError.httpStatus(
            statusCode: 503,
            url: Self.fsltlAPIURL.absoluteString
        )
        do {
            _ = try await mgr.fetchLatestRelease()
            XCTFail("Expected releaseMetadataFailed")
        } catch let error as FSLTLError {
            guard case .releaseMetadataFailed(let detail) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertTrue(detail.contains("temporarily unavailable"), "Got: \(detail)")
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }

    // MARK: - MSFSCommunityPackages

    private func writeUserCfg(inPrefix prefix: URL, installedPackagesPath: String) throws {
        let appData = prefix.appendingPathComponent(
            "drive_c/users/crossover/AppData/Roaming/Microsoft Flight Simulator 2024", isDirectory: true
        )
        let content = "{Video\n\tVSync 0\n}\nInstalledPackagesPath \"\(installedPackagesPath)\"\n"
        try Data(content.utf8).write(to: appData.appendingPathComponent("UserCfg.opt"))
    }

    func testCommunityDirectoryFollowsInstalledPackagesPath() throws {
        let (prefix, defaultCommunity) = try makeMSFSPrefix()
        let packages = MSFSCommunityPackages()

        // No UserCfg.opt yet: the default beside it.
        XCTAssertEqual(packages.communityDirectory(inPrefix: prefix)?.path, defaultCommunity.path)

        // Moved elsewhere on C:.
        let moved = prefix.appendingPathComponent("drive_c/Sim/Packages", isDirectory: true)
        try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
        try writeUserCfg(inPrefix: prefix, installedPackagesPath: #"C:\Sim\Packages"#)
        XCTAssertEqual(packages.communityDirectory(inPrefix: prefix)?.path, moved.appendingPathComponent("Community").path)

        // Add-ons are then inspected where the sim reads them, not in the default folder.
        writePackage(at: defaultCommunity.appendingPathComponent("fsltl-traffic-base", isDirectory: true), version: "1.0.0")
        XCTAssertFalse(FSLTLManager().inspect(msfsPrefix: prefix).isInstalled)
        writePackage(at: moved.appendingPathComponent("Community/fsltl-traffic-base", isDirectory: true), version: "1.7.0")
        XCTAssertEqual(FSLTLManager().inspect(msfsPrefix: prefix).installedVersion, "1.7.0")

        // Moved to another drive, which Wine maps through dosdevices.
        let external = tempRoot.appendingPathComponent("external-drive", isDirectory: true)
        let externalPackages = external.appendingPathComponent("MSFS/Packages", isDirectory: true)
        try FileManager.default.createDirectory(at: externalPackages, withIntermediateDirectories: true)
        let dosdevices = prefix.appendingPathComponent("dosdevices", isDirectory: true)
        try FileManager.default.createDirectory(at: dosdevices, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: dosdevices.appendingPathComponent("d:"), withDestinationURL: external)
        try writeUserCfg(inPrefix: prefix, installedPackagesPath: "D:/MSFS/Packages")
        XCTAssertEqual(
            packages.communityDirectory(inPrefix: prefix)?.resolvingSymlinksInPath().path,
            externalPackages.appendingPathComponent("Community").resolvingSymlinksInPath().path
        )

        // A setting that points nowhere falls back to the default.
        try writeUserCfg(inPrefix: prefix, installedPackagesPath: #"Q:\Gone\Packages"#)
        XCTAssertEqual(packages.communityDirectory(inPrefix: prefix)?.path, defaultCommunity.path)
    }

    func testReplacePackageRefusesFolderThatIsNotAPackage() throws {
        let (_, community) = try makeMSFSPrefix()
        let packages = MSFSCommunityPackages()
        let installed = community.appendingPathComponent("some-addon", isDirectory: true)
        writePackage(at: installed, version: "1.0.0", marker: "old")

        let staged = packages.stagingDirectory(forPackageNamed: "some-addon", in: community)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: staged.appendingPathComponent("manifest.json"))  // layout.json missing

        XCTAssertThrowsError(try packages.replacePackage(named: "some-addon", withStagedPackageAt: staged, in: community)) { error in
            guard case MSFSCommunityPackageError.notAPackage = error else { return XCTFail("Unexpected error \(error)") }
        }
        XCTAssertEqual(packages.packageVersion(at: installed), "1.0.0")
        XCTAssertEqual(try String(contentsOf: installed.appendingPathComponent("marker.txt"), encoding: .utf8), "old")
    }

    // MARK: - System seams

    func testCancellingTheTaskTerminatesARunningProcess() async throws {
        let started = Date()
        let task = Task {
            await SystemProcessRunner().run(executable: "/bin/sleep", arguments: ["30"], environment: [:])
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        let result = await task.value
        XCTAssertNotEqual(result.exitCode, 0)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "sleep 30 must be stopped, not waited for")

        // A task that is already cancelled never starts the program.
        let marker = tempRoot.appendingPathComponent("should-not-exist")
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await SystemProcessRunner().run(executable: "/usr/bin/touch", arguments: [marker.path], environment: [:])
        }
        let skipped = await cancelled.value
        XCTAssertEqual(skipped.exitCode, -1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testVolumeSpaceReportsTheVolumeOfAPathThatDoesNotExistYet() throws {
        let existing = try XCTUnwrap(LocalFileSystem.volumeSpace(containing: tempRoot))
        let missing = try XCTUnwrap(LocalFileSystem.volumeSpace(containing: tempRoot.appendingPathComponent("a/b/c")))
        XCTAssertGreaterThan(existing.availableBytes, 0)
        XCTAssertEqual(existing.volumeIdentifier, missing.volumeIdentifier)
    }

    // MARK: - BeyondATCManager

    func testBeyondATCInstallToolbarAndLaunchEndToEnd() async throws {
        let home = try makeRosettaRunnerHome()
        let (msfsPrefix, community) = try makeMSFSPrefix()
        let batcPrefix = tempRoot.appendingPathComponent("batc-pfx", isDirectory: true)
        let installerFile = tempRoot.appendingPathComponent("BeyondATCInstaller.exe")
        try Data("fake-inno-installer".utf8).write(to: installerFile)

        let runner = AddonsStubRunner()
        runner.handler = { _, args, _ in
            if args.contains("/VERYSILENT") {
                let exeURL = batcPrefix.appendingPathComponent("drive_c/BeyondATC/BeyondATC.exe")
                try? FileManager.default.createDirectory(at: exeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? Data("PE".utf8).write(to: exeURL)
            }
            return ProcessResult(exitCode: 0, output: "")
        }

        let mgr = BeyondATCManager(
            homeDirectory: home,
            prefixDirectory: batcPrefix,
            processRunner: runner,
            isBeyondATCRunning: { false }
        )

        XCTAssertFalse(mgr.inspect(msfsPrefix: msfsPrefix).isInstalled)
        XCTAssertTrue(mgr.inspect(msfsPrefix: msfsPrefix).runnerAvailable)

        let installed = try await mgr.install(fromInstallerURL: installerFile, msfsPrefix: msfsPrefix)
        XCTAssertTrue(installed.isInstalled)
        XCTAssertTrue(installed.hasSimConnectCfg)
        XCTAssertTrue(installed.hasMSFSAppDataLink)
        XCTAssertTrue(FileManager.default.fileExists(atPath: mgr.simConnectCfgURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: mgr.installRecordURL.path))

        // Install toolbar from a folder
        let toolbarSrc = tempRoot.appendingPathComponent("beyondatc-toolbar", isDirectory: true)
        try FileManager.default.createDirectory(at: toolbarSrc, withIntermediateDirectories: true)
        try Data(#"{"package_version":"3.2.0"}"#.utf8).write(to: toolbarSrc.appendingPathComponent("manifest.json"))
        try Data("{}".utf8).write(to: toolbarSrc.appendingPathComponent("layout.json"))

        let withToolbar = try await mgr.installToolbar(fromURL: toolbarSrc, msfsPrefix: msfsPrefix)
        XCTAssertTrue(withToolbar.hasToolbarInstalled)
        XCTAssertEqual(withToolbar.toolbarVersion, "3.2.0")
        XCTAssertTrue(FileManager.default.fileExists(atPath: community.appendingPathComponent("beyondatc-toolbar/manifest.json").path))

        // Launch verifies -force-d3d11 and install working directory
        try mgr.launch(msfsPrefix: msfsPrefix)
        XCTAssertEqual(runner.detachedLaunches.count, 1)
        XCTAssertEqual(runner.detachedLaunches[0].arguments, [mgr.executableURL.path, "-force-d3d11"])
        XCTAssertEqual(runner.detachedLaunches[0].currentDirectory, mgr.installDirectory)

        // Reject invalid toolbar folder
        let badToolbar = tempRoot.appendingPathComponent("not-a-toolbar", isDirectory: true)
        try FileManager.default.createDirectory(at: badToolbar, withIntermediateDirectories: true)
        do {
            _ = try await mgr.installToolbar(fromURL: badToolbar, msfsPrefix: msfsPrefix)
            XCTFail("Expected invalidToolbarSource error")
        } catch is BeyondATCError {
            // Expected
        }
        // A rejected source leaves the installed toolbar alone.
        XCTAssertEqual(mgr.inspect(msfsPrefix: msfsPrefix).toolbarVersion, "3.2.0")
    }

    func testBeyondATCToolbarInstallsFromZipAndReplacesInstalledToolbar() async throws {
        let (msfsPrefix, community) = try makeMSFSPrefix()
        let installedToolbar = community.appendingPathComponent("beyondatc-toolbar", isDirectory: true)
        writePackage(at: installedToolbar, version: "3.1.0", marker: "old")

        // A real archive with the package wrapped in a folder, unpacked by the real tar.
        let source = tempRoot.appendingPathComponent("download/beyondatc-toolbar", isDirectory: true)
        writePackage(at: source, version: "3.2.0", marker: "new")
        let zip = tempRoot.appendingPathComponent("beyondatc-toolbar.zip")
        let zipped = await SystemProcessRunner().run(
            executable: "/usr/bin/ditto",
            arguments: ["-c", "-k", "--keepParent", source.path, zip.path],
            environment: [:]
        )
        XCTAssertEqual(zipped.exitCode, 0, zipped.output)

        let mgr = BeyondATCManager(
            homeDirectory: tempRoot.appendingPathComponent("home", isDirectory: true),
            prefixDirectory: tempRoot.appendingPathComponent("batc-pfx", isDirectory: true),
            isBeyondATCRunning: { false }
        )
        let state = try await mgr.installToolbar(fromURL: zip, msfsPrefix: msfsPrefix)
        XCTAssertTrue(state.hasToolbarInstalled)
        XCTAssertEqual(state.toolbarVersion, "3.2.0")
        XCTAssertEqual(try String(contentsOf: installedToolbar.appendingPathComponent("marker.txt"), encoding: .utf8), "new")
        XCTAssertEqual(communityLeftovers(community), [])
    }

    func testCompanionWineEnvironmentEnablesBackgroundControllerPTT() {
        let runner = RosettaWineRunner(
            name: "crossover-test",
            cxRoot: tempRoot.appendingPathComponent("CrossOver", isDirectory: true),
            wineLoader: tempRoot.appendingPathComponent("CrossOver/lib/wine/x86_64-unix/wine"),
            wineServer: tempRoot.appendingPathComponent("CrossOver/bin/wineserver-x86")
        )
        let prefix = tempRoot.appendingPathComponent("pfx", isDirectory: true)
        let batcEnv = BeyondATCManager.wineEnvironment(for: runner, prefix: prefix)
        let vpilotEnv = VPilotManager.wineEnvironment(for: runner, prefix: prefix)
        XCTAssertEqual(batcEnv["SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS"], "1")
        XCTAssertEqual(vpilotEnv["SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS"], "1")
    }
}
