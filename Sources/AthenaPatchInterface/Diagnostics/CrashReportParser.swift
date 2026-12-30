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

/// Discovered crash reports, Wine logs, and directories for one installed game so frontends can
/// open file pickers in the right folder, reveal files in Finder, or attach them to bug reports.
public struct GameDiagnosticFiles: Equatable, Sendable {
    /// Newest engine crash report file found on disk (e.g. `CrashReport.xml` or `AsoboReport-Crashes.txt`).
    public let latestCrashReport: URL?
    /// Existing directory where the game writes crash reports, if present on disk.
    public let crashReportDirectory: URL?
    /// Existing NotProton `notproton-wine.log` for this game, if present on disk.
    public let wineLog: URL?
    /// Existing NotProton launcher directory (`.../launchers/<appId>`), if present on disk.
    public let wineLogDirectory: URL?
    /// Existing Athena `.env` profile file for this game, if present on disk.
    public let profileEnv: URL?
    /// Best starting directory for an "Inspect Log…" open panel so users land where logs actually live.
    public let preferredPickerDirectory: URL?

    public init(
        latestCrashReport: URL? = nil,
        crashReportDirectory: URL? = nil,
        wineLog: URL? = nil,
        wineLogDirectory: URL? = nil,
        profileEnv: URL? = nil,
        preferredPickerDirectory: URL? = nil
    ) {
        self.latestCrashReport = latestCrashReport
        self.crashReportDirectory = crashReportDirectory
        self.wineLog = wineLog
        self.wineLogDirectory = wineLogDirectory
        self.profileEnv = profileEnv
        self.preferredPickerDirectory = preferredPickerDirectory
    }

    /// Deduplicated list of concrete diagnostic files on disk that are useful to attach to a bug report.
    public var attachableFiles: [URL] {
        var result: [URL] = []
        var seen = Set<String>()
        for url in [latestCrashReport, wineLog].compactMap({ $0 }) {
            let key = url.standardizedFileURL.path
            if seen.insert(key).inserted {
                result.append(url)
            }
        }
        return result
    }

    /// Best single Finder target when the user asks to locate crash reports or logs for a game.
    public var primaryRevealTarget: URL? {
        latestCrashReport ?? crashReportDirectory ?? wineLog ?? wineLogDirectory ?? preferredPickerDirectory
    }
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
        let content: String =
            String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(decoding: data, as: UTF8.self)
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

    /// Resolves the expected crash-report directory inside a game's Wine prefix (whether or not it exists yet).
    public func crashReportDirectory(for entry: LibraryEntry) -> URL? {
        guard let subpath = entry.manifest.crashReportSubpath,
              let pfx = entry.installation?.compatDataPrefix else {
            return nil
        }
        return pfx.appendingPathComponent(subpath, isDirectory: true)
    }

    /// Resolves NotProton's per-game `notproton-wine.log` path for `entry`, if it has a Steam AppID.
    public func wineLogURL(
        for entry: LibraryEntry,
        launchersDirectory: URL = RunnerStackStrategy.defaultNotProtonLaunchersDirectory()
    ) -> URL? {
        guard let appId = entry.manifest.steamAppId else { return nil }
        return launchersDirectory
            .appendingPathComponent(String(appId), isDirectory: true)
            .appendingPathComponent("notproton-wine.log")
    }

    /// Locates the newest crash report file for a specific `LibraryEntry` if its manifest declares
    /// `crashReportSubpath` and the game has a Wine prefix on disk.
    public func findLatestCrashReport(
        for entry: LibraryEntry,
        fs: FileSystemReading = LocalFileSystem()
    ) -> URL? {
        guard let base = crashReportDirectory(for: entry) else {
            return nil
        }

        var candidates: [URL] = []
        if fs.directoryExists(at: base), let items = try? fs.contentsOfDirectory(at: base) {
            for item in items {
                if item.lastPathComponent.hasPrefix("report_") {
                    let xml = item.appendingPathComponent("CrashReport.xml")
                    if fs.fileExists(at: xml) {
                        candidates.append(xml)
                    }
                    continue
                }
                let lower = item.lastPathComponent.lowercased()
                if (lower.contains("crashreport") || lower.contains("asoboreport")),
                   fs.fileExists(at: item) {
                    candidates.append(item)
                }
            }
        }

        // Asobo (MSFS 2024) writes the active crash report (`AsoboReport-Crashes.txt` / `AsoboReport-Crash.txt`)
        // in the parent Roaming folder before rotating older ones into `AsoboReport-OldCrashes/`.
        let parent = base.deletingLastPathComponent()
        if base.lastPathComponent.lowercased().contains("oldcrashes"),
           fs.directoryExists(at: parent),
           let parentItems = try? fs.contentsOfDirectory(at: parent) {
            for item in parentItems {
                let lower = item.lastPathComponent.lowercased()
                if lower.contains("asoboreport"), lower.contains("crash"),
                   !fs.directoryExists(at: item), fs.fileExists(at: item) {
                    candidates.append(item)
                }
            }
        }

        return candidates.max { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if da != db { return da < db }
            return a.lastPathComponent < b.lastPathComponent
        }
    }

    /// Best existing directory to open an "Inspect Log…" file panel in for `entry`.
    public func preferredLogPickerDirectory(
        for entry: LibraryEntry,
        launchersDirectory: URL = RunnerStackStrategy.defaultNotProtonLaunchersDirectory(),
        fs: FileSystemReading = LocalFileSystem()
    ) -> URL? {
        preferredLogPickerDirectory(
            for: entry,
            latestCrash: findLatestCrashReport(for: entry, fs: fs),
            launchersDirectory: launchersDirectory,
            fs: fs
        )
    }

    private func preferredLogPickerDirectory(
        for entry: LibraryEntry,
        latestCrash: URL?,
        launchersDirectory: URL,
        fs: FileSystemReading
    ) -> URL? {
        if let latest = latestCrash {
            let dir = latest.deletingLastPathComponent()
            if fs.directoryExists(at: dir) { return dir }
        }
        if let crashDir = crashReportDirectory(for: entry) {
            if fs.directoryExists(at: crashDir) { return crashDir }
            let parent = crashDir.deletingLastPathComponent()
            if fs.directoryExists(at: parent) { return parent }
        }
        if let logURL = wineLogURL(for: entry, launchersDirectory: launchersDirectory) {
            let launcherDir = logURL.deletingLastPathComponent()
            if fs.directoryExists(at: launcherDir) { return launcherDir }
        }
        if let pfx = entry.installation?.compatDataPrefix {
            let driveC = pfx.appendingPathComponent("drive_c", isDirectory: true)
            if fs.directoryExists(at: driveC) { return driveC }
            if fs.directoryExists(at: pfx) { return pfx }
        }
        if let installDir = entry.installation?.installDirectory, fs.directoryExists(at: installDir) {
            return installDir
        }
        return nil
    }

    /// Discovers existing crash reports, Wine logs, and `.env` profile paths for `entry`.
    public func discoverDiagnosticFiles(
        for entry: LibraryEntry,
        launchersDirectory: URL = RunnerStackStrategy.defaultNotProtonLaunchersDirectory(),
        profilesDirectory: URL = AthenaIdentity.profilesDirectory(),
        fs: FileSystemReading = LocalFileSystem()
    ) -> GameDiagnosticFiles {
        let latestCrash = findLatestCrashReport(for: entry, fs: fs)
        let crashDir: URL? = {
            guard let dir = crashReportDirectory(for: entry) else { return nil }
            if fs.directoryExists(at: dir) { return dir }
            let parent = dir.deletingLastPathComponent()
            if dir.lastPathComponent.lowercased().contains("oldcrashes"), fs.directoryExists(at: parent) {
                return parent
            }
            return nil
        }()
        let rawWineLog = wineLogURL(for: entry, launchersDirectory: launchersDirectory)
        let wineLog = rawWineLog.flatMap { fs.fileExists(at: $0) ? $0 : nil }
        let wineLogDir = rawWineLog.map { $0.deletingLastPathComponent() }.flatMap { fs.directoryExists(at: $0) ? $0 : nil }
        let profileEnv: URL? = entry.manifest.steamAppId.flatMap { appId in
            let url = profilesDirectory.appendingPathComponent("\(appId).env")
            return fs.fileExists(at: url) ? url : nil
        }
        let pickerDir = preferredLogPickerDirectory(
            for: entry,
            latestCrash: latestCrash,
            launchersDirectory: launchersDirectory,
            fs: fs
        )

        return GameDiagnosticFiles(
            latestCrashReport: latestCrash,
            crashReportDirectory: crashDir,
            wineLog: wineLog,
            wineLogDirectory: wineLogDir,
            profileEnv: profileEnv,
            preferredPickerDirectory: pickerDir
        )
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
