// AthenaPatchInterfaceTests -- Unit tests for ForzaTech CrashReport.xml diagnostics parser.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

final class CrashReportParserTests: XCTestCase {
    func testDiagnosesResourcePoolExhaustion0x800705AA() {
        let xml = """
        <?xml version="1.0"?>
        <CrashReport>
            <REASON Value="Assertion"/>
            <REASON_INFO Value="FHE21 (0x800705AA)"/>
            <D3D_HR_ERROR Value="0x00000000"/>
            <STACK_HASH Value="abc12345"/>
            <LOCATION Value="Akihabara"/>
            <UPTIME Value="2045.5"/>
            <VRAM_USED Value="7549747200"/>
            <VRAM_BUDGET Value="40157945856"/>
            <UserConfig_RTReflectionQuality Value="Off"/>
            <THP_GPU0Description Value="NVIDIA GeForce RTX 4070"/>
        </CrashReport>
        """
        let summary = CrashReportParser.parseForzaXML(xml)
        XCTAssertEqual(summary.reasonInfo, "FHE21 (0x800705AA)")
        XCTAssertEqual(summary.d3dHrError, "0x00000000")
        XCTAssertEqual(summary.vramUsedMB, 7200)
        XCTAssertEqual(summary.vramBudgetMB, 38297)
        XCTAssertEqual(summary.uptimeSeconds, 2045.5)
        XCTAssertTrue(summary.diagnosis.contains("0x800705AA"))
    }

    func testDiagnosesRayTracingLockout() {
        let xml = """
        <CrashReport>
            <REASON_INFO Value="FHE21"/>
            <UserConfig_RTReflectionQuality Value="High"/>
        </CrashReport>
        """
        let summary = CrashReportParser.parseForzaXML(xml)
        XCTAssertTrue(summary.diagnosis.contains("Ray Tracing"))
        XCTAssertTrue(summary.diagnosis.contains("D3DM_SUPPORT_DXR=0"))
    }

    func testDiagnosesAppleSiliconStartup0x10AccessViolationWithoutNvidiaSpoof() {
        let xml = """
        <CrashReport>
            <EXCEPTION Value="ACCESS_VIOLATION_READ"/>
            <EXCEPTION_INFO Value="0x0000000000000010"/>
            <UserConfig_RTReflectionQuality Value="0"/>
            <THP_GPU0Description Value="Apple M4 Pro"/>
        </CrashReport>
        """
        let summary = CrashReportParser.parseForzaXML(xml)
        XCTAssertTrue(summary.diagnosis.contains("Apple Silicon"))
        XCTAssertTrue(summary.diagnosis.contains("RTX 4070"))
    }

    func testDiagnosesGenericD3DError() {
        let xml = """
        <CrashReport>
            <D3D_HR_ERROR Value="0x887A0005"/>
            <UserConfig_RTReflectionQuality Value="Off"/>
        </CrashReport>
        """
        let summary = CrashReportParser.parseForzaXML(xml)
        XCTAssertTrue(summary.diagnosis.contains("0x887A0005"))
    }

    func testDiagnosticEngineDispatchesForzaAndIgnoresUnknownLogs() throws {
        let engine = CrashDiagnosticEngine.default()
        let xml = """
        <CrashReport>
            <REASON_INFO Value="FHE21 (0x800705AA)"/>
            <D3D_HR_ERROR Value="0x00000000"/>
            <UserConfig_RTReflectionQuality Value="Off"/>
        </CrashReport>
        """
        let diag = try XCTUnwrap(engine.diagnose(fileName: "CrashReport.xml", content: xml))
        XCTAssertEqual(diag.engineName, "ForzaTech")
        XCTAssertTrue(diag.headline.contains("0x800705AA"))
        XCTAssertEqual(diag.details["reasonInfo"], "FHE21 (0x800705AA)")

        XCTAssertNil(engine.diagnose(fileName: "random.log", content: "nothing here"))
    }
}
