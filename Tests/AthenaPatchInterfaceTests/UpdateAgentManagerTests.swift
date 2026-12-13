// AthenaPatchInterfaceTests -- Unit tests for opt-in UpdateAgentManager launchd plist lifecycle.
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import XCTest
@testable import AthenaPatchInterface

final class UpdateAgentManagerTests: XCTestCase {
    private var tmpDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("athena-agent-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tmpDir {
            try? FileManager.default.removeItem(at: tmpDir)
        }
    }

    func testEnableStatusAndDisableLifecycleWithoutTouchingLiveLaunchd() async throws {
        let mgr = UpdateAgentManager(home: tmpDir)
        XCTAssertFalse(mgr.status().isEnabled)

        let enableRes = try await mgr.enable(
            cliExecutablePath: "/opt/homebrew/bin/athena-patch",
            repoRootPath: "/opt/homebrew/share/athena-patch",
            intervalSeconds: 43_200,
            loadWithLaunchctl: false
        )
        XCTAssertTrue(enableRes.succeeded, enableRes.message)

        let active = mgr.status()
        XCTAssertTrue(active.isEnabled)
        XCTAssertEqual(active.intervalSeconds, 43_200)

        let data = try Data(contentsOf: mgr.plistURL)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["Label"] as? String, UpdateAgentManager.label)
        XCTAssertEqual(plist["ProgramArguments"] as? [String], ["/opt/homebrew/bin/athena-patch", "check-updates", "--json"])

        let disableRes = try await mgr.disable(unloadWithLaunchctl: false)
        XCTAssertTrue(disableRes.succeeded)
        XCTAssertFalse(mgr.status().isEnabled)
    }

    // MARK: - launchctl and the last report

    private final class RecordingRunner: ProcessRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [[String]] = []
        private let exitCodes: @Sendable ([String]) -> Int32

        init(exitCodes: @escaping @Sendable ([String]) -> Int32 = { _ in 0 }) {
            self.exitCodes = exitCodes
        }

        var calls: [[String]] {
            lock.lock(); defer { lock.unlock() }
            return recorded
        }

        func run(executable: String, arguments: [String], environment: [String: String]) async -> ProcessResult {
            record([executable] + arguments)
            return ProcessResult(exitCode: exitCodes(arguments), output: "")
        }

        private func record(_ call: [String]) {
            lock.lock(); defer { lock.unlock() }
            recorded.append(call)
        }

        func launchDetached(executable: String, arguments: [String], environment: [String: String], currentDirectory: URL?) throws {}
    }

    func testEnableAndDisableRegisterInTheUsersGUIDomain() async throws {
        let runner = RecordingRunner()
        let mgr = UpdateAgentManager(home: tmpDir, runner: runner, userID: 501)

        let enabled = try await mgr.enable(cliExecutablePath: "/opt/homebrew/bin/athena-patch")
        XCTAssertTrue(enabled.succeeded, enabled.message)
        XCTAssertEqual(runner.calls, [
            ["/bin/launchctl", "bootout", "gui/501/\(UpdateAgentManager.label)"],
            ["/bin/launchctl", "bootstrap", "gui/501", mgr.plistURL.path],
        ])

        _ = try await mgr.disable()
        XCTAssertEqual(runner.calls.last, ["/bin/launchctl", "bootout", "gui/501/\(UpdateAgentManager.label)"])
        XCTAssertFalse(mgr.status().isEnabled)
    }

    func testEnableFallsBackToLegacyLoadAndReportsWhenBothFail() async throws {
        let bootstrapFails = RecordingRunner { $0.first == "bootstrap" ? 5 : 0 }
        let viaLegacy = try await UpdateAgentManager(home: tmpDir, runner: bootstrapFails, userID: 501)
            .enable(cliExecutablePath: "/opt/homebrew/bin/athena-patch")
        XCTAssertTrue(viaLegacy.succeeded)
        XCTAssertEqual(bootstrapFails.calls.last?.prefix(3), ["/bin/launchctl", "load", "-w"])

        let allFail = RecordingRunner { $0.first == "bootout" ? 0 : 5 }
        let failedMgr = UpdateAgentManager(home: tmpDir, runner: allFail, userID: 501)
        _ = try await failedMgr.disable(unloadWithLaunchctl: false)
        let failed = try await failedMgr.enable(cliExecutablePath: "/opt/homebrew/bin/athena-patch")
        XCTAssertFalse(failed.succeeded)
        XCTAssertTrue(failed.message.contains("bootstrap exit 5"), failed.message)
        XCTAssertFalse(failedMgr.status().isEnabled, "a failed first enable must clean up its plist")
    }

    func testFailedReEnableKeepsThePlistThatWasAlreadyInstalled() async throws {
        let working = UpdateAgentManager(home: tmpDir, runner: RecordingRunner(), userID: 501)
        _ = try await working.enable(cliExecutablePath: "/opt/homebrew/bin/athena-patch")
        XCTAssertTrue(working.status().isEnabled)

        // bootout succeeds but launchd refuses every load, as it can while the old job is still stopping.
        let allFail = RecordingRunner { $0.first == "bootout" ? 0 : 5 }
        let mgr = UpdateAgentManager(home: tmpDir, runner: allFail, userID: 501)
        let failed = try await mgr.enable(cliExecutablePath: "/opt/homebrew/bin/athena-patch")

        XCTAssertFalse(failed.succeeded)
        XCTAssertTrue(failed.message.contains("next login"), failed.message)
        XCTAssertTrue(mgr.status().isEnabled, "a job the user had enabled must not be dropped by a failed re-enable")
        XCTAssertEqual(
            allFail.calls.filter { $0.contains("bootstrap") }.count, 2,
            "bootstrap is retried once, because bootout can return before the old job is gone"
        )
    }

    func testDisableFallsBackToPlainUnloadWithoutAPersistentDisableOverride() async throws {
        let mgr = UpdateAgentManager(home: tmpDir, runner: RecordingRunner(), userID: 501)
        _ = try await mgr.enable(cliExecutablePath: "/opt/homebrew/bin/athena-patch")

        let bootoutFails = RecordingRunner { $0.first == "bootout" ? 3 : 0 }
        _ = try await UpdateAgentManager(home: tmpDir, runner: bootoutFails, userID: 501).disable()
        XCTAssertEqual(bootoutFails.calls.last, ["/bin/launchctl", "unload", mgr.plistURL.path])
    }

    func testScratchHomeWritesThePlistButNeverCallsLaunchctl() async throws {
        let runner = RecordingRunner()
        let mgr = UpdateAgentManager(home: tmpDir, runner: runner, userID: 501, registersWithLaunchd: false)

        let enabled = try await mgr.enable(cliExecutablePath: "/opt/homebrew/bin/athena-patch")
        XCTAssertTrue(enabled.succeeded, enabled.message)
        XCTAssertTrue(mgr.status().isEnabled)
        _ = try await mgr.disable()
        XCTAssertFalse(mgr.status().isEnabled)
        XCTAssertTrue(runner.calls.isEmpty, "a scratch home must leave the user's real launchd job alone")
    }

    func testLastReportRoundTripsAndIsKeptApartFromTheJobsStdout() throws {
        let mgr = UpdateAgentManager(home: tmpDir)
        XCTAssertNil(mgr.latestReport())

        let report = UpdateCheckReport(
            checkedAt: "2026-12-09T10:00:00Z",
            releaseTag: "v0.1.0",
            releaseVersion: "0.1.0",
            updates: []
        )
        try mgr.saveLastReport(report)
        XCTAssertEqual(mgr.latestReport(), report)
        XCTAssertTrue(mgr.status().hasLastReport)

        // launchd appends stdout on every run, so it must not be pointed at the JSON document.
        let plistData = try mgr.buildPlistData(cliExecutablePath: "/opt/homebrew/bin/athena-patch")
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any])
        XCTAssertEqual(plist["StandardOutPath"] as? String, mgr.outputLogURL.path)
        XCTAssertNotEqual(plist["StandardOutPath"] as? String, mgr.lastReportURL.path)
    }

    func testStreamingSHA256MatchesAKnownDigestAcrossChunkBoundaries() throws {
        let fs = LocalFileSystem()
        let empty = tmpDir.appendingPathComponent("empty.bin")
        try Data().write(to: empty)
        XCTAssertEqual(try fs.sha256Hex(at: empty), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")

        // 2.5 MiB of one byte: spans three 1 MiB reads.
        let large = tmpDir.appendingPathComponent("large.bin")
        let bytes = Data(repeating: 0x61, count: (5 << 20) / 2)
        try bytes.write(to: large)
        XCTAssertEqual(
            try fs.sha256Hex(at: large),
            SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        )
    }
}
