// StryxCore -- Diagnostics parser for ForzaTech CrashReport.xml files.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct ForzaCrashSummary: Equatable, Sendable {
    public let reason: String?
    public let reasonInfo: String?
    public let d3dHrError: String?
    public let exception: String?
    public let exceptionInfo: String?
    public let stackHash: String?
    public let location: String?
    public let uptimeSeconds: Double?
    public let vramUsedMB: Int?
    public let vramBudgetMB: Int?
    public let rtReflectionQuality: String?
    public let gpuDescription: String?
    public let diagnosis: String

    public init(
        reason: String?,
        reasonInfo: String?,
        d3dHrError: String?,
        exception: String?,
        exceptionInfo: String?,
        stackHash: String?,
        location: String?,
        uptimeSeconds: Double?,
        vramUsedMB: Int?,
        vramBudgetMB: Int?,
        rtReflectionQuality: String?,
        gpuDescription: String?,
        diagnosis: String
    ) {
        self.reason = reason
        self.reasonInfo = reasonInfo
        self.d3dHrError = d3dHrError
        self.exception = exception
        self.exceptionInfo = exceptionInfo
        self.stackHash = stackHash
        self.location = location
        self.uptimeSeconds = uptimeSeconds
        self.vramUsedMB = vramUsedMB
        self.vramBudgetMB = vramBudgetMB
        self.rtReflectionQuality = rtReflectionQuality
        self.gpuDescription = gpuDescription
        self.diagnosis = diagnosis
    }
}

/// Parses ForzaTech `CrashReport.xml` attribute pairs (`<KEY Value="..."/>`) and surfaces
/// plain-English diagnoses for known macOS / D3DMetal failure signatures.
public enum CrashReportParser {
    public static func parseForzaXML(_ xml: String) -> ForzaCrashSummary {
        var fields: [String: String] = [:]
        // Each tag in ForzaTech CrashReport.xml has the shape: <TAG_NAME Value="..."/>
        for line in xml.split(whereSeparator: \.isNewline) {
            let s = line.trimmingCharacters(in: .whitespaces)
            guard s.hasPrefix("<"), !s.hasPrefix("</"), !s.hasPrefix("<?") else { continue }
            guard let spaceIdx = s.firstIndex(of: " "),
                  let valRange = s.range(of: "Value=\"") else { continue }
            let tag = String(s[s.index(after: s.startIndex)..<spaceIdx])
            let afterQuote = valRange.upperBound
            guard let endQuote = s[afterQuote...].firstIndex(of: "\"") else { continue }
            fields[tag] = String(s[afterQuote..<endQuote])
        }

        let reason = fields["REASON"]
        let reasonInfo = fields["REASON_INFO"]
        let d3dHr = fields["D3D_HR_ERROR"]
        let exc = fields["EXCEPTION"]
        let excInfo = fields["EXCEPTION_INFO"]
        let rtRefl = fields["UserConfig_RTReflectionQuality"]
        let vramUsed = fields["VRAM_USED"].flatMap(UInt64.init).map { Int($0 / (1024 * 1024)) }
        let vramBudget = fields["VRAM_BUDGET"].flatMap(UInt64.init).map { Int($0 / (1024 * 1024)) }
        let uptime = fields["UPTIME"].flatMap(Double.init)

        let diagnosis = classify(
            reasonInfo: reasonInfo,
            d3dHr: d3dHr,
            exception: exc,
            exceptionInfo: excInfo,
            rtReflectionQuality: rtRefl,
            gpuDescription: fields["THP_GPU0Description"]
        )

        return ForzaCrashSummary(
            reason: reason,
            reasonInfo: reasonInfo,
            d3dHrError: d3dHr,
            exception: exc,
            exceptionInfo: excInfo,
            stackHash: fields["STACK_HASH"],
            location: fields["LOCATION"],
            uptimeSeconds: uptime,
            vramUsedMB: vramUsed,
            vramBudgetMB: vramBudget,
            rtReflectionQuality: rtRefl,
            gpuDescription: fields["THP_GPU0Description"],
            diagnosis: diagnosis
        )
    }

    private static func classify(
        reasonInfo: String?,
        d3dHr: String?,
        exception: String?,
        exceptionInfo: String?,
        rtReflectionQuality: String?,
        gpuDescription: String?
    ) -> String {
        let infoLower = (reasonInfo ?? "").lowercased()
        let rtLower = (rtReflectionQuality ?? "").lowercased()
        let gpuLower = (gpuDescription ?? "").lowercased()

        if rtLower != "off" && !rtLower.isEmpty && rtLower != "0" {
            return "Ray Tracing is enabled (\(rtReflectionQuality ?? "")), which triggers FHE21 startup/loading crashes on D3DMetal 4. Disable Ray Tracing (`D3DM_SUPPORT_DXR=0`)."
        }
        if infoLower.contains("800705aa") {
            return "ForzaTech internal resource-pool exhaustion (0x800705AA / ERROR_NO_SYSTEM_RESOURCES, D3D_HR=\(d3dHr ?? "unknown")). Typically occurs after long high-density sessions."
        }
        if exception == "ACCESS_VIOLATION_READ" && exceptionInfo == "0x0000000000000010" && !gpuLower.contains("nvidia") {
            return "Known Apple M5 startup crash (FHE21 at 0x10) without NVIDIA GPU identity spoofing. Enable the RTX 4070 identity preset in the game's Stryx profile."
        }
        if let hr = d3dHr, hr != "0x00000000", !hr.isEmpty {
            return "D3D12 API failure (\(hr)). Check notproton-wine.log for D3DMetal/Metal errors."
        }
        return "Crash recorded (\(reasonInfo ?? exception ?? "unknown reason")). Inspect stack hash and notproton-wine.log for details."
    }
}
