// AthenaPatchInterfaceTests -- Unit tests for opt-in UpdateAgentManager launchd plist lifecycle.
// SPDX-License-Identifier: GPL-3.0-or-later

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
}
