// AthenaPatchInterface -- MSFS 2024 NotProton/MoltenVK diagnostic log analyzer & Asobo crash diagnoser.
// Parses hb-framestat, hb-memstat, pipeline failures, and AsoboReport crash files cleanly.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Parsed summary of `notproton-wine.log` when MSFS 2024 runs with Dev Mode counters enabled.
public struct MSFSLogSummary: Equatable, Sendable {
    public let sourcePath: String
    public let frameStatSamples: Int
    public let medianFps: Double?
    public let peakFps: Double?
    public let latestFps: Double?
    public let memStatSamples: Int
    public let peakDeviceMemMB: Double?
    public let peakBufPoolMB: Double?
    public let failedPipelineCount: Int
    public let athenaProfileLine: String?
    public let headline: String

    public init(
        sourcePath: String,
        frameStatSamples: Int,
        medianFps: Double?,
        peakFps: Double?,
        latestFps: Double?,
        memStatSamples: Int,
        peakDeviceMemMB: Double?,
        peakBufPoolMB: Double?,
        failedPipelineCount: Int,
        athenaProfileLine: String?,
        headline: String
    ) {
        self.sourcePath = sourcePath
        self.frameStatSamples = frameStatSamples
        self.medianFps = medianFps
        self.peakFps = peakFps
        self.latestFps = latestFps
        self.memStatSamples = memStatSamples
        self.peakDeviceMemMB = peakDeviceMemMB
        self.peakBufPoolMB = peakBufPoolMB
        self.failedPipelineCount = failedPipelineCount
        self.athenaProfileLine = athenaProfileLine
        self.headline = headline
    }
}

/// Parses MSFS 2024's `notproton-wine.log` for `hb-framestat:`, `hb-memstat:`, and pipeline/profile lines.
public enum MSFSLogAnalyzer {
    public static func defaultLogURL(
        appId: UInt32 = MSFS2024.steamAppId,
        launchersDirectory: URL = RunnerStackStrategy.defaultNotProtonLaunchersDirectory()
    ) -> URL {
        launchersDirectory
            .appendingPathComponent(String(appId), isDirectory: true)
            .appendingPathComponent("notproton-wine.log")
    }

    public static func analyze(at url: URL, fs: FileSystemReading = LocalFileSystem()) -> MSFSLogSummary? {
        guard fs.fileExists(at: url),
              let data = try? fs.readData(at: url) else {
            return nil
        }
        let text = String(decoding: data, as: UTF8.self)
        return parse(text, sourcePath: url.path)
    }

    public static func parse(_ text: String, sourcePath: String = "") -> MSFSLogSummary {
        var fpsSamples: [Double] = []
        var peakDevMemMB: Double?
        var peakBufPoolMB: Double?
        var memSamples = 0
        var failedPipelines = 0
        var profileLine: String?

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)

            if line.contains("loaded Athena Patch profile") {
                profileLine = line.trimmingCharacters(in: .whitespaces)
            }

            if line.contains("hb-framestat:") {
                if let fps = extractNumber(after: "fps=", in: line)
                    ?? extractNumberBefore(suffix: " fps", in: line) {
                    fpsSamples.append(fps)
                }
            }

            if line.contains("hb-memstat:") {
                memSamples += 1
                if let devMB = extractNumber(after: "devMem=", in: line)
                    ?? extractNumber(after: "VkDeviceMemory=", in: line) {
                    peakDevMemMB = max(peakDevMemMB ?? devMB, devMB)
                }
                if let bufMB = extractNumber(after: "bufPool=", in: line) {
                    peakBufPoolMB = max(peakBufPoolMB ?? bufMB, bufMB)
                }
            }

            if line.contains("Failed to create") && line.contains("pipeline") {
                failedPipelines += 1
            }
        }

        let sortedFps = fpsSamples.sorted()
        let medianFps: Double? = sortedFps.isEmpty ? nil : sortedFps[sortedFps.count / 2]
        let peakFps: Double? = sortedFps.last
        let latestFps: Double? = fpsSamples.last

        var parts: [String] = []
        if let med = medianFps, let peak = peakFps {
            parts.append(String(format: "%.1f fps median (%.1f peak across %d samples)", med, peak, fpsSamples.count))
        } else {
            parts.append("No hb-framestat samples yet (enable Dev Mode counters to log 1 s FPS & memory)")
        }
        if let dev = peakDevMemMB {
            parts.append(String(format: "peak VkDeviceMemory %.0f MB", dev))
        }
        if let buf = peakBufPoolMB {
            parts.append(String(format: "peak bufPool %.0f MB", buf))
        }
        if failedPipelines > 0 {
            parts.append("\(failedPipelines) pipeline build error(s)")
        }

        return MSFSLogSummary(
            sourcePath: sourcePath,
            frameStatSamples: fpsSamples.count,
            medianFps: medianFps,
            peakFps: peakFps,
            latestFps: latestFps,
            memStatSamples: memSamples,
            peakDeviceMemMB: peakDevMemMB,
            peakBufPoolMB: peakBufPoolMB,
            failedPipelineCount: failedPipelines,
            athenaProfileLine: profileLine,
            headline: parts.joined(separator: " • ")
        )
    }

    private static func extractNumber(after token: String, in line: String) -> Double? {
        guard let range = line.range(of: token) else { return nil }
        let tail = line[range.upperBound...]
        var numStr = ""
        for ch in tail {
            if ch.isNumber || ch == "." {
                numStr.append(ch)
            } else if !numStr.isEmpty {
                break
            } else {
                break
            }
        }
        return Double(numStr)
    }

    private static func extractNumberBefore(suffix: String, in line: String) -> Double? {
        guard let range = line.range(of: suffix) else { return nil }
        let prefix = line[..<range.lowerBound]
        var rev = ""
        for ch in prefix.reversed() {
            if ch.isNumber || ch == "." {
                rev.append(ch)
            } else if rev.isEmpty && ch.isWhitespace {
                continue
            } else {
                break
            }
        }
        return Double(String(rev.reversed()))
    }
}

/// Extensible `CrashDiagnosing` implementation for Asobo / MSFS 2024 crash reports and logs.
public struct AsoboCrashDiagnoser: CrashDiagnosing {
    public let engineName = "Asobo"

    public init() {}

    public func canDiagnose(fileName: String, content: String) -> Bool {
        let lower = fileName.lowercased()
        return lower.contains("asobo")
            || lower.contains("flightsimulator2024")
            || content.contains("FlightSimulator2024.exe")
            || content.contains("AsoboReport")
    }

    /// Highball `dxgi.dll` reading a null adapter (`+0x28`) at its `…7BB9` instruction, in lowercased
    /// text: Wine's page-fault line, or a backtrace frame that names the module and offset.
    private static let dxgiAdapterInitFaultPattern =
        #"page fault on read access to (0x)?0*28 at address (0x)?[0-9a-f]*7bb9\b"#
        + #"|\bdxgi(\.dll)? ?\(?\+0x[0-9a-f]*7bb9\b"#

    /// The game asking for Shader Model 6.7 and being offered 6.2, on one line or a two-line
    /// Windows dialog ("Shader Model 6.7 ...!\nMaximum Shader Model supported is 6.2").
    private static let stockShaderModelPattern =
        #"sha(der|red) model 6\.7[^\n]*(?:\r?\n[^\n]*maximum sha(?:der|red) model[^\n]*)?\b6\.2\b"#

    public func diagnose(_ content: String) -> CrashDiagnosis {
        var details: [String: String] = [:]
        let lower = content.lowercased()

        // These two rules each read one log line. A bare "7bb9", "dxgi" or "6.2" also turns up in
        // the module lists, addresses and version strings of crashes they have nothing to do with,
        // and they run ahead of the rules below.
        if lower.contains("failed to initialize dxvk")
            || lower.range(of: Self.dxgiAdapterInitFaultPattern, options: .regularExpression) != nil {
            details["cause"] = "DXVK_RELAX_FEATURES=1 not set before Wine started"
            return CrashDiagnosis(
                engineName: engineName,
                headline: "Highball dxgi.dll crashed during adapter init because DXVK_RELAX_FEATURES=1 was not exported. Quit Steam, confirm NOTPROTON_ATHENA_2537590=1 is in Steam Launch Options, and click Finish Setup / Apply Latest Patch.",
                details: details
            )
        }

        if lower.range(of: Self.stockShaderModelPattern, options: .regularExpression) != nil {
            details["cause"] = "Stock Wine vkd3d loaded instead of Athena's patched vkd3d-proton stack"
            return CrashDiagnosis(
                engineName: engineName,
                headline: "MSFS 2024 saw stock Wine vkd3d (Shader Model 6.2) instead of Athena's patched vkd3d-proton stack (6.7). Quit Steam, verify NOTPROTON_ATHENA_2537590=1 is in Steam Launch Options, and click Apply Latest Patch.",
                details: details
            )
        }

        if lower.contains("unimplemented function d3d12core.dll.d3d12getinterface") {
            details["cause"] = "Missing Wine builtin DLL marker on d3d12core.dll"
            return CrashDiagnosis(
                engineName: engineName,
                headline: "vkd3d-proton d3d12core.dll is missing Wine's builtin DLL marker. Re-apply the verified Athena MSFS 2024 runner stack.",
                details: details
            )
        }

        if lower.contains("createsteampipe failed") {
            details["cause"] = "Stock or un-detoured ntdll.dll"
            return CrashDiagnosis(
                engineName: engineName,
                headline: "Steam bridge failed ('CreateSteamPipe failed'). Ensure Athena's detoured ntdll.dll is deployed in the per-game runner clone.",
                details: details
            )
        }

        if lower.contains("float4") && lower.contains("r32uint") {
            details["cause"] = "MoltenVK strict shader interface mismatch"
            return CrashDiagnosis(
                engineName: engineName,
                headline: "MoltenVK R32Uint shader interface mismatch detected. Verify HB_MVK_LENIENT_INTERFACES=1 is active in your 2537590.env profile.",
                details: details
            )
        }

        if lower.contains("0xc0000005") || lower.contains("access_violation") {
            details["exception"] = "0xC0000005 (Access Violation)"
        }

        return CrashDiagnosis(
            engineName: engineName,
            headline: "Asobo / MSFS 2024 report parsed. Check runner stack status and notproton-wine.log (enable Dev Mode for 1 s frame & memory telemetry).",
            details: details
        )
    }
}
