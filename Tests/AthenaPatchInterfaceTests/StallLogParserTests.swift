// AthenaPatchInterfaceTests -- Unit tests for FH6/FH5 passive stall correlation log parser.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

final class StallLogParserTests: XCTestCase {
    func testParsesCleanRunSummary() {
        let log = """
        # Athena Patch FH6 stall probe (MGF_FH6_STALL_LOG=1, threshold=50 ms, pacer_duty=0)
        # STALL   uptime_ms kind tid duration_us rosetta_us sched_us cached_us interp_calls interp_bail hint
        # SUMMARY uptime_ms d3d_calls gaps_thresh gaps_200ms max_gap_us max_call_us rosetta_max_us sched_max_us cached_max_us interp_calls_10s interp_bail_10s pacer_duty
        SUMMARY 10000 1850 0 0 28400 1200 110 850 5 120 0 0
        SUMMARY 20000 1920 0 0 31500 1400 95 920 4 15 0 0
        """
        let summary = StallLogParser.parse(log)
        XCTAssertEqual(summary.thresholdMs, 50)
        XCTAssertEqual(summary.pacerDuty, 0)
        XCTAssertEqual(summary.uptimeSeconds, 20.0, accuracy: 0.01)
        XCTAssertEqual(summary.totalD3DCalls, 3770)
        XCTAssertEqual(summary.totalGapsAboveThreshold, 0)
        XCTAssertEqual(summary.totalGapsAbove200ms, 0)
        XCTAssertEqual(summary.worstD3DGapMs, 31.5, accuracy: 0.01)
        XCTAssertEqual(summary.worstD3DCallMs, 1.4, accuracy: 0.01)
        XCTAssertEqual(summary.stallEventCount, 0)
        XCTAssertTrue(summary.headline.contains("Clean session"))
    }

    func testDiagnosesPacerInducedSchedulerStalls() {
        let log = """
        # Athena Patch FH6 stall probe (MGF_FH6_STALL_LOG=1, threshold=50 ms, pacer_duty=50)
        STALL 12450 SCHED_STALL 1024 68400 120 68400 8 400 0 cpu-sched-or-thermal
        STALL 15200 D3D_GAP 1020 134000 110 72100 6 410 0 cpu-sched-or-thermal
        SUMMARY 20000 1400 5 0 134000 2200 240 72100 10 10 0 50
        """
        let summary = StallLogParser.parse(log)
        XCTAssertEqual(summary.pacerDuty, 50)
        XCTAssertEqual(summary.stallEventCount, 2)
        XCTAssertEqual(summary.countsByHint["cpu-sched-or-thermal"], 2)
        XCTAssertEqual(summary.worstSchedStallMs, 72.1, accuracy: 0.01)
        XCTAssertEqual(summary.worstD3DGapMs, 134.0, accuracy: 0.01)
        XCTAssertTrue(summary.headline.contains("Rosetta pacer"))
        XCTAssertTrue(summary.headline.contains("MGF_FH6_ROSETTA_PACER"))
    }

    func testDiagnosesRosettaTranslationStopAndFindsNewestLog() throws {
        let log = """
        # Athena Patch FH6 stall probe (MGF_FH6_STALL_LOG=1, threshold=50 ms, pacer_duty=0)
        STALL 45100 ROSETTA_STOP 2048 42500 42500 500 5 100 0 rosetta-store-stop
        """
        let summary = StallLogParser.parse(log)
        XCTAssertEqual(summary.stallEventCount, 1)
        XCTAssertEqual(summary.worstRosettaStopMs, 42.5, accuracy: 0.01)
        XCTAssertTrue(summary.headline.contains("Rosetta translation stop"))

        let tmpPrefix = FileManager.default.temporaryDirectory
            .appendingPathComponent("athena-stall-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpPrefix) }

        let mgfDir = tmpPrefix.appendingPathComponent("drive_c/mgf", isDirectory: true)
        try FileManager.default.createDirectory(at: mgfDir, withIntermediateDirectories: true)

        let older = mgfDir.appendingPathComponent("fh6-stalls-100.log")
        let newer = mgfDir.appendingPathComponent("fh6-stalls-200.log")
        try Data("old".utf8).write(to: older)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: older.path)
        try Data("new".utf8).write(to: newer)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_500)], ofItemAtPath: newer.path)

        let latest = try XCTUnwrap(StallLogParser.findLatestStallLog(inPrefix: tmpPrefix))
        XCTAssertEqual(latest.lastPathComponent, "fh6-stalls-200.log")
    }
}
