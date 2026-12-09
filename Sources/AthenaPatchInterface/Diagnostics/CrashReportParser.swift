// AthenaPatchInterface -- Extensible crash diagnostics protocol and ForzaTech CrashReport.xml diagnoser.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Engine-agnostic crash diagnosis returned by any registered `CrashDiagnosing` implementation.
public struct CrashDiagnosis: Equatable, Sendable {
    public let engineName: String
    public let headline: String
    public let details: [String: String]

    public init(engineName: String, headline: String, details: [String: String] = [:]) {
        self.engineName = engineName
        self.headline = headline
        self.details = details
    }
}

/// Open/Closed extension seam for game-engine crash parsers (ForzaTech, UE5, Unity, RE Engine, etc.).
public protocol CrashDiagnosing: Sendable {
    var engineName: String { get }
    func canDiagnose(fileName: String, content: String) -> Bool
    func diagnose(_ content: String) -> CrashDiagnosis
}

/// Dispatches a crash log to the first matching `CrashDiagnosing` implementation.
public struct CrashDiagnosticEngine: Sendable {
    public let diagnosers: [CrashDiagnosing]

    public init(diagnosers: [CrashDiagnosing]) {
        self.diagnosers = diagnosers
    }

    public static func `default`() -> CrashDiagnosticEngine {
        CrashDiagnosticEngine(diagnosers: [ForzaCrashDiagnoser(), AsoboCrashDiagnoser()])
    }

    public func diagnose(fileName: String, content: String) -> CrashDiagnosis? {
        for diagnoser in diagnosers where diagnoser.canDiagnose(fileName: fileName, content: content) {
            return diagnoser.diagnose(content)
        }
        return nil
    }

    public func diagnoser(forEngine name: String) -> CrashDiagnosing? {
        diagnosers.first { $0.engineName.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Reads a crash or log file and diagnoses it in the context of `manifest`'s game.
    ///
    /// Prefers the diagnoser the manifest names in `crashEngine`, then any diagnoser that recognises
    /// the file, and finally returns a diagnosis saying nothing matched, so a frontend always has
    /// something to show.
    ///
    /// - Throws: When the file cannot be read as UTF-8 text.
    public func diagnoseFile(
        at url: URL,
        for manifest: GameManifest,
        fs: FileSystemReading = LocalFileSystem()
    ) throws -> CrashDiagnosis {
        let data = try fs.readData(at: url)
        guard let content = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding, userInfo: [NSFilePathErrorKey: url.path])
        }
        let fileName = url.lastPathComponent
        if let engineName = manifest.crashEngine,
           let specific = diagnoser(forEngine: engineName),
           specific.canDiagnose(fileName: fileName, content: content) {
            return specific.diagnose(content)
        }
        if let matched = diagnose(fileName: fileName, content: content) {
            return matched
        }
        return CrashDiagnosis(
            engineName: manifest.crashEngine ?? "Unknown",
            headline: "No known crash signature matched \(fileName).",
            details: ["file": fileName]
        )
    }

    /// Locates the newest crash report file for a specific `LibraryEntry` if its manifest declares
    /// `crashReportSubpath` and the game has a Wine prefix on disk.
    public func findLatestCrashReport(for entry: LibraryEntry) -> URL? {
        guard let subpath = entry.manifest.crashReportSubpath,
              let pfx = entry.installation?.compatDataPrefix else {
            return nil
        }
        let base = pfx.appendingPathComponent(subpath, isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: base,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else {
            return nil
        }

        let candidates: [URL] = items.compactMap { item in
            if item.lastPathComponent.hasPrefix("report_") {
                let xml = item.appendingPathComponent("CrashReport.xml")
                return FileManager.default.fileExists(atPath: xml.path) ? xml : nil
            }
            let lower = item.lastPathComponent.lowercased()
            if lower.contains("crashreport") || lower.contains("asoboreport") {
                return item
            }
            return nil
        }

        return candidates.max { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        }
    }
}

public struct ForzaCrashDiagnoser: CrashDiagnosing {
    public let engineName = "ForzaTech"

    public init() {}

    public func canDiagnose(fileName: String, content: String) -> Bool {
        fileName.lowercased().contains("crashreport") && content.contains("<CrashReport")
    }

    public func diagnose(_ content: String) -> CrashDiagnosis {
        let summary = CrashReportParser.parseForzaXML(content)
        var details: [String: String] = [:]
        if let reasonInfo = summary.reasonInfo { details["reasonInfo"] = reasonInfo }
        if let hr = summary.d3dHrError { details["d3dHrError"] = hr }
        if let exc = summary.exception { details["exception"] = exc }
        if let used = summary.vramUsedMB, let budget = summary.vramBudgetMB {
            details["vram"] = "\(used) / \(budget) MB"
        }
        return CrashDiagnosis(engineName: engineName, headline: summary.diagnosis, details: details)
    }
}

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
            return "ForzaTech CBV/SRV/UAV descriptor pool exhaustion (0x800705AA / ERROR_NO_SYSTEM_RESOURCES, D3D_HR=\(d3dHr ?? "unknown")). Enable HB_DESC_STRIDE=1 (24-to-32-byte descriptor stride translation) and update d3d12-fh6.dll."
        }
        if exception == "ACCESS_VIOLATION_READ" && exceptionInfo == "0x0000000000000010" && !gpuLower.contains("nvidia") {
            return "Known Apple Silicon startup crash (FHE21 at 0x10, observed on M4/M5) without NVIDIA GPU identity spoofing. Enable the RTX 4070 identity preset in the game's Athena Patch profile."
        }
        if let hr = d3dHr, hr != "0x00000000", !hr.isEmpty {
            return "D3D12 API failure (\(hr)). Check notproton-wine.log for D3DMetal/Metal errors."
        }
        return "Crash recorded (\(reasonInfo ?? exception ?? "unknown reason")). Inspect stack hash and notproton-wine.log for details."
    }
}
