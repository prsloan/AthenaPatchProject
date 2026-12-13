// AthenaPatchInterfaceTests -- Unit tests for opt-in TelemetryBridgeAgentManager launchd plist lifecycle
// and TelemetryBridgeManager SimConnect-triggered watch standby mode.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

final class TelemetryBridgeAgentManagerTests: XCTestCase {
    private var tmpDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("athena-telemetry-agent-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tmpDir {
            try? FileManager.default.removeItem(at: tmpDir)
        }
    }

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

    func testEnableStatusAndDisableLifecycleWithoutTouchingLiveLaunchd() async throws {
        let runner = RecordingRunner()
        let mgr = TelemetryBridgeAgentManager(
            home: tmpDir,
            runner: runner,
            userID: 501,
            isDaemonRunning: { true }
        )
        XCTAssertFalse(mgr.status().isEnabled)
        XCTAssertFalse(mgr.status().isRunning)

        let enableRes = try await mgr.enable(
            cliExecutablePath: "/opt/homebrew/bin/athena-patch",
            repoRootPath: "/opt/homebrew/share/athena-patch",
            loadWithLaunchctl: true
        )
        XCTAssertTrue(enableRes.succeeded, enableRes.message)
        XCTAssertEqual(runner.calls, [
            ["/bin/launchctl", "bootout", "gui/501/\(TelemetryBridgeAgentManager.label)"],
            ["/bin/launchctl", "bootstrap", "gui/501", mgr.plistURL.path],
        ])

        let active = mgr.status()
        XCTAssertTrue(active.isEnabled)
        XCTAssertTrue(active.isRunning)
        XCTAssertEqual(active.plistPath, mgr.plistURL.path)
        XCTAssertEqual(active.logPath, mgr.outputLogURL.path)

        let data = try Data(contentsOf: mgr.plistURL)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["Label"] as? String, TelemetryBridgeAgentManager.label)
        XCTAssertEqual(
            plist["ProgramArguments"] as? [String],
            ["/opt/homebrew/bin/athena-patch", "msfs", "telemetry", "run", "--watch"]
        )
        XCTAssertEqual(plist["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(plist["KeepAlive"] as? Bool, true)
        XCTAssertEqual(plist["ProcessType"] as? String, "Background")
        let env = try XCTUnwrap(plist["EnvironmentVariables"] as? [String: String])
        XCTAssertEqual(env["ATHENA_PATCH_ROOT"], "/opt/homebrew/share/athena-patch")

        let disableRes = try await mgr.disable(unloadWithLaunchctl: true)
        XCTAssertTrue(disableRes.succeeded)
        XCTAssertEqual(runner.calls.last, ["/bin/launchctl", "bootout", "gui/501/\(TelemetryBridgeAgentManager.label)"])
        XCTAssertFalse(mgr.status().isEnabled)
        XCTAssertFalse(mgr.status().isRunning)
    }

    func testEnableRefusesAppTranslocatedPaths() async throws {
        let runner = RecordingRunner()
        let mgr = TelemetryBridgeAgentManager(home: tmpDir, runner: runner, userID: 501, isDaemonRunning: { false })

        let res = try await mgr.enable(
            cliExecutablePath: "/private/var/folders/xx/abc/T/AppTranslocation/1234/d/Athena Patch Client.app/Contents/MacOS/athena-patch",
            loadWithLaunchctl: true
        )
        XCTAssertFalse(res.succeeded)
        XCTAssertTrue(res.message.contains("App Translocation"))
        XCTAssertTrue(runner.calls.isEmpty)
        XCTAssertFalse(mgr.status().isEnabled)
    }

    func testTelemetryWatchModeStaysDormantUntilSimConnectIsLive() async throws {
        let configURL = tmpDir.appendingPathComponent("telemetry.json")
        let manager = TelemetryBridgeManager(configURL: configURL)
        _ = try manager.saveConfig(TelemetryBridgeConfig(
            simlinkEnabled: true,
            efbUDPEnabled: false,
            gdl90Enabled: false,
            targetHost: ""
        ))

        final class StateCapture: @unchecked Sendable {
            private let lock = NSLock()
            private var states: [TelemetryBridgeState] = []
            private var probeCount = 0

            func recordProbe() {
                lock.lock(); defer { lock.unlock() }
                probeCount += 1
            }

            func recordState(_ state: TelemetryBridgeState) {
                lock.lock(); defer { lock.unlock() }
                states.append(state)
            }

            func snapshot() -> (probes: Int, states: [TelemetryBridgeState]) {
                lock.lock(); defer { lock.unlock() }
                return (probeCount, states)
            }
        }
        let capture = StateCapture()

        let task = Task {
            try await manager.run(
                simConnectPort: 50500,
                waitForSimConnect: true,
                simConnectPollIntervalNanoseconds: 25_000_000,
                simConnectProbe: { _ in
                    capture.recordProbe()
                    return false
                },
                onStateChange: { snapshot in
                    capture.recordState(snapshot)
                }
            )
        }

        try await Task.sleep(nanoseconds: 120_000_000)
        task.cancel()
        _ = try? await task.value

        let (probes, states) = capture.snapshot()

        XCTAssertGreaterThanOrEqual(probes, 2, "watch mode should poll SimConnect availability")
        XCTAssertTrue(states.contains(where: { $0.isRunning && !$0.simConnectConnected }))
        XCTAssertEqual(states.last?.isRunning, false, "watch mode should report stopped on cancellation")
        XCTAssertNil(states.last?.lastError)
    }

    func testWatchModeRunsTheStandbyHookWhileSimConnectIsDown() async throws {
        let manager = TelemetryBridgeManager(configURL: tmpDir.appendingPathComponent("telemetry.json"))
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.lock(); value += 1; lock.unlock() }
            var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        let standbyPolls = Counter()

        let task = Task {
            try await manager.run(
                simConnectPort: 50500,
                waitForSimConnect: true,
                simConnectPollIntervalNanoseconds: 25_000_000,
                simConnectProbe: { _ in false },
                onStandbyPoll: { standbyPolls.increment() }
            )
        }
        try await Task.sleep(nanoseconds: 120_000_000)
        task.cancel()
        _ = try? await task.value

        XCTAssertGreaterThanOrEqual(
            standbyPolls.count, 2,
            "the daemon must keep re-checking SimConnect setup, or it never wakes once SimConnect.xml is missing"
        )
    }

    func testDaemonPhaseOnlyReadsActiveWhenTheProcessRunsAndHasSomethingToSend() {
        let off = TelemetryBridgeAgentStatus(isEnabled: false, isRunning: false)
        let dead = TelemetryBridgeAgentStatus(isEnabled: true, isRunning: false)
        let alive = TelemetryBridgeAgentStatus(isEnabled: true, isRunning: true)

        XCTAssertEqual(TelemetryBridgeDaemonPhase(daemon: off, isSimConnectListening: true, hasAnyOutputEnabled: true), .disabled)
        XCTAssertEqual(
            TelemetryBridgeDaemonPhase(daemon: dead, isSimConnectListening: true, hasAnyOutputEnabled: true), .notRunning,
            "an installed plist with no process must not read as active just because MSFS is live"
        )
        XCTAssertEqual(TelemetryBridgeDaemonPhase(daemon: alive, isSimConnectListening: false, hasAnyOutputEnabled: true), .standby)
        XCTAssertEqual(TelemetryBridgeDaemonPhase(daemon: alive, isSimConnectListening: true, hasAnyOutputEnabled: false), .noOutputs)
        XCTAssertEqual(TelemetryBridgeDaemonPhase(daemon: alive, isSimConnectListening: true, hasAnyOutputEnabled: true), .active)
    }

    func testEnableCleansUpPlistWhenLaunchctlFails() async throws {
        let allFail = RecordingRunner { $0.first == "bootout" ? 0 : 5 }
        let mgr = TelemetryBridgeAgentManager(home: tmpDir, runner: allFail, userID: 501, isDaemonRunning: { false })

        let res = try await mgr.enable(
            cliExecutablePath: "/opt/homebrew/bin/athena-patch",
            loadWithLaunchctl: true
        )
        XCTAssertFalse(res.succeeded)
        XCTAssertTrue(res.message.contains("bootstrap exit 5"), res.message)
        XCTAssertFalse(
            mgr.status().isEnabled,
            "failed launchctl enable must remove the plist so status() does not falsely report enabled"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: mgr.plistURL.path))
    }

    func testScratchHomeWritesThePlistButNeverCallsLaunchctl() async throws {
        let runner = RecordingRunner()
        let mgr = TelemetryBridgeAgentManager(
            home: tmpDir, runner: runner, userID: 501, registersWithLaunchd: false, isDaemonRunning: { false }
        )

        let enabled = try await mgr.enable(cliExecutablePath: "/opt/homebrew/bin/athena-patch")
        XCTAssertTrue(enabled.succeeded, enabled.message)
        XCTAssertTrue(mgr.isEnabled)
        _ = try await mgr.disable()
        XCTAssertFalse(mgr.isEnabled)
        XCTAssertTrue(runner.calls.isEmpty, "a scratch home must leave the user's real launchd job alone")
    }

    func testTelemetryWatchModeStaysInStandbyWhenAllOutputsDisabled() async throws {
        let configURL = tmpDir.appendingPathComponent("telemetry-off.json")
        let manager = TelemetryBridgeManager(configURL: configURL)
        _ = try manager.saveConfig(TelemetryBridgeConfig(
            simlinkEnabled: false,
            efbUDPEnabled: false,
            gdl90Enabled: false,
            targetHost: ""
        ))

        let task = Task {
            try await manager.run(
                simConnectPort: 50500,
                waitForSimConnect: true,
                simConnectPollIntervalNanoseconds: 20_000_000,
                simConnectProbe: { _ in true }
            )
        }

        try await Task.sleep(nanoseconds: 80_000_000)
        task.cancel()
        // Must not throw TelemetryBridgeError.noOutputsEnabled (which would crash-loop under launchd).
        try await task.value
        XCTAssertFalse(manager.inspect().isRunning)
    }
}
