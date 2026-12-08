// AthenaPatchInterface -- Parser for FH6/FH5 passive stall correlation probe logs (MGF_FH6_STALL_LOG=1).
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct StallLogSummary: Equatable, Sendable {
    public let thresholdMs: Int?
    public let pacerDuty: Int?
    public let uptimeSeconds: Double
    public let totalD3DCalls: Int64
    public let totalGapsAboveThreshold: Int64
    public let totalGapsAbove200ms: Int64
    public let worstD3DGapMs: Double
    public let worstD3DCallMs: Double
    public let worstRosettaStopMs: Double
    public let worstSchedStallMs: Double
    public let stallEventCount: Int
    public let countsByHint: [String: Int]
    public let headline: String

    public init(
        thresholdMs: Int?,
        pacerDuty: Int?,
        uptimeSeconds: Double,
        totalD3DCalls: Int64,
        totalGapsAboveThreshold: Int64,
        totalGapsAbove200ms: Int64,
        worstD3DGapMs: Double,
        worstD3DCallMs: Double,
        worstRosettaStopMs: Double,
        worstSchedStallMs: Double,
        stallEventCount: Int,
        countsByHint: [String: Int],
        headline: String
    ) {
        self.thresholdMs = thresholdMs
        self.pacerDuty = pacerDuty
        self.uptimeSeconds = uptimeSeconds
        self.totalD3DCalls = totalD3DCalls
        self.totalGapsAboveThreshold = totalGapsAboveThreshold
        self.totalGapsAbove200ms = totalGapsAbove200ms
        self.worstD3DGapMs = worstD3DGapMs
        self.worstD3DCallMs = worstD3DCallMs
        self.worstRosettaStopMs = worstRosettaStopMs
        self.worstSchedStallMs = worstSchedStallMs
        self.stallEventCount = stallEventCount
        self.countsByHint = countsByHint
        self.headline = headline
    }
}

/// Parses `C:\mgf\fh6-stalls-<pid>.log` emitted by `runtime/d3d12-proxy/fh6/stall_probe.h`.
public enum StallLogParser {
    public static func parse(_ content: String) -> StallLogSummary {
        var thresholdMs: Int?
        var pacerDuty: Int?
        var uptimeSeconds: Double = 0
        var totalD3DCalls: Int64 = 0
        var totalGapsAboveThreshold: Int64 = 0
        var totalGapsAbove200ms: Int64 = 0
        var worstD3DGapMs: Double = 0
        var worstD3DCallMs: Double = 0
        var worstRosettaStopMs: Double = 0
        var worstSchedStallMs: Double = 0
        var stallEventCount = 0
        var countsByHint: [String: Int] = [:]

        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            if line.hasPrefix("#") {
                if thresholdMs == nil, let value = extractInt(after: "threshold=", in: line) {
                    thresholdMs = value
                }
                if pacerDuty == nil, let value = extractInt(after: "pacer_duty=", in: line) {
                    pacerDuty = value
                }
                continue
            }

            let fields = line.split(whereSeparator: \.isWhitespace)
            guard let tag = fields.first else { continue }

            if tag == "SUMMARY", fields.count >= 13 {
                // SUMMARY uptime_ms d3d_calls gaps_thresh gaps_200ms max_gap_us max_call_us
                //         rosetta_max_us sched_max_us cached_max_us interp_calls_10s interp_bail_10s pacer_duty
                if let upMs = Double(fields[1]) {
                    uptimeSeconds = max(uptimeSeconds, upMs / 1000.0)
                }
                if let calls = Int64(fields[2]) {
                    totalD3DCalls += calls
                }
                if let gapsThresh = Int64(fields[3]) {
                    totalGapsAboveThreshold += gapsThresh
                }
                if let gaps200 = Int64(fields[4]) {
                    totalGapsAbove200ms += gaps200
                }
                if let maxGapUs = Double(fields[5]) {
                    worstD3DGapMs = max(worstD3DGapMs, maxGapUs / 1000.0)
                }
                if let maxCallUs = Double(fields[6]) {
                    worstD3DCallMs = max(worstD3DCallMs, maxCallUs / 1000.0)
                }
                if let rosettaMaxUs = Double(fields[7]) {
                    worstRosettaStopMs = max(worstRosettaStopMs, rosettaMaxUs / 1000.0)
                }
                if let schedMaxUs = Double(fields[8]) {
                    worstSchedStallMs = max(worstSchedStallMs, schedMaxUs / 1000.0)
                }
                if let duty = Int(fields[12]) {
                    pacerDuty = duty
                }
            } else if tag == "STALL", fields.count >= 11 {
                // STALL uptime_ms kind tid duration_us rosetta_us sched_us cached_us interp_calls interp_bail hint
                stallEventCount += 1
                if let upMs = Double(fields[1]) {
                    uptimeSeconds = max(uptimeSeconds, upMs / 1000.0)
                }
                let kind = String(fields[2])
                let durMs = (Double(fields[4]) ?? 0) / 1000.0
                let rosettaMs = (Double(fields[5]) ?? 0) / 1000.0
                let schedMs = (Double(fields[6]) ?? 0) / 1000.0
                let hint = String(fields[10])
                countsByHint[hint, default: 0] += 1

                switch kind {
                case "D3D_GAP":
                    worstD3DGapMs = max(worstD3DGapMs, durMs)
                case "D3D_CALL":
                    worstD3DCallMs = max(worstD3DCallMs, durMs)
                case "ROSETTA_STOP":
                    worstRosettaStopMs = max(worstRosettaStopMs, durMs)
                case "SCHED_STALL":
                    worstSchedStallMs = max(worstSchedStallMs, durMs)
                default:
                    break
                }
                worstRosettaStopMs = max(worstRosettaStopMs, rosettaMs)
                worstSchedStallMs = max(worstSchedStallMs, schedMs)
            }
        }

        let headline = buildHeadline(
            pacerDuty: pacerDuty,
            uptimeSeconds: uptimeSeconds,
            totalD3DCalls: totalD3DCalls,
            totalGapsAbove200ms: totalGapsAbove200ms,
            worstD3DGapMs: worstD3DGapMs,
            worstD3DCallMs: worstD3DCallMs,
            worstRosettaStopMs: worstRosettaStopMs,
            worstSchedStallMs: worstSchedStallMs,
            stallEventCount: stallEventCount,
            countsByHint: countsByHint
        )

        return StallLogSummary(
            thresholdMs: thresholdMs,
            pacerDuty: pacerDuty,
            uptimeSeconds: uptimeSeconds,
            totalD3DCalls: totalD3DCalls,
            totalGapsAboveThreshold: totalGapsAboveThreshold,
            totalGapsAbove200ms: totalGapsAbove200ms,
            worstD3DGapMs: worstD3DGapMs,
            worstD3DCallMs: worstD3DCallMs,
            worstRosettaStopMs: worstRosettaStopMs,
            worstSchedStallMs: worstSchedStallMs,
            stallEventCount: stallEventCount,
            countsByHint: countsByHint,
            headline: headline
        )
    }

    /// Finds the newest `fh6-stalls-*.log` file in `<compatDataPrefix>/drive_c/mgf/`.
    public static func findLatestStallLog(for entry: LibraryEntry) -> URL? {
        guard let pfx = entry.installation?.compatDataPrefix else { return nil }
        return findLatestStallLog(inPrefix: pfx)
    }

    public static func findLatestStallLog(inPrefix compatDataPrefix: URL) -> URL? {
        let mgfDir = compatDataPrefix.appendingPathComponent("drive_c/mgf", isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: mgfDir,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else {
            return nil
        }
        let candidates = items.filter {
            $0.lastPathComponent.hasPrefix("fh6-stalls-") && $0.pathExtension == "log"
        }
        return candidates.max { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        }
    }

    private static func extractInt(after marker: String, in text: String) -> Int? {
        guard let range = text.range(of: marker) else { return nil }
        let suffix = text[range.upperBound...]
        let digits = suffix.prefix { $0.isNumber }
        return digits.isEmpty ? nil : Int(digits)
    }

    private static func formatMs(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    private static func buildHeadline(
        pacerDuty: Int?,
        uptimeSeconds: Double,
        totalD3DCalls: Int64,
        totalGapsAbove200ms: Int64,
        worstD3DGapMs: Double,
        worstD3DCallMs: Double,
        worstRosettaStopMs: Double,
        worstSchedStallMs: Double,
        stallEventCount: Int,
        countsByHint: [String: Int]
    ) -> String {
        let schedCount = countsByHint["cpu-sched-or-thermal"] ?? 0
        let rosettaCount = countsByHint["rosetta-store-stop"] ?? 0
        let d3dCount = countsByHint["d3dmetal-submit-stall"] ?? 0

        if let duty = pacerDuty, duty > 0, schedCount > 0 {
            return "Rosetta pacer (duty=\(duty)) triggered \(schedCount) scheduler stall(s) (worst \(formatMs(worstSchedStallMs)) ms). Remove MGF_FH6_ROSETTA_PACER to eliminate artificial hitches."
        }
        if rosettaCount > 0 {
            return "Detected \(rosettaCount) Rosetta translation stop(s) (worst \(formatMs(worstRosettaStopMs)) ms) across \(Int(uptimeSeconds))s."
        }
        if schedCount > 0 {
            return "Detected \(schedCount) CPU scheduler or thermal stall(s) (worst \(formatMs(worstSchedStallMs)) ms). Check macOS thermal state or fan curve."
        }
        if d3dCount > 0 {
            return "Detected \(d3dCount) D3DMetal GPU submission stall(s) (worst \(formatMs(worstD3DCallMs)) ms)."
        }
        if stallEventCount == 0 && totalGapsAbove200ms == 0 {
            return "Clean session — 0 stall events across \(Int(uptimeSeconds))s (\(totalD3DCalls) D3D submissions, worst gap \(formatMs(worstD3DGapMs)) ms)."
        }
        return "Recorded \(stallEventCount) stall event(s) over \(Int(uptimeSeconds))s (worst D3D gap \(formatMs(worstD3DGapMs)) ms, \(totalGapsAbove200ms) gap(s) ≥ 200 ms)."
    }
}
