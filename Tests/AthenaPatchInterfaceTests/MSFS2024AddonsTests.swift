// AthenaPatchInterfaceTests -- Unit tests for MSFS 2024 Supported Add-ons (FSLTLManager & BeyondATCManager).
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import XCTest
@testable import AthenaPatchInterface

private final class AddonsStubHTTP: HTTPFetching, @unchecked Sendable {
    var responses: [URL: Data] = [:]
    func fetchData(from url: URL) async throws -> Data {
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
        let state = try await mgr.install(msfsPrefix: prefix, stagingRoot: tempRoot)
        XCTAssertTrue(state.isInstalled)
        XCTAssertEqual(state.installedVersion, "1.7.0")
        XCTAssertTrue(state.hasVMRRules)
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
    }
}
