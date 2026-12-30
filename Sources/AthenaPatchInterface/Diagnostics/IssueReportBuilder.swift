// AthenaPatchInterface -- Privacy-safe GitHub issue report builder and diagnostic sanitizer.
// Redacts home directories, usernames, emails, Steam userdata IDs, and secret-looking env values
// before formatting Markdown or constructing a pre-filled GitHub Issue Form URL.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Per-game context included in a bug report when the user files an issue for a specific title.
public struct GameIssueContext: Equatable, Sendable {
    public let id: String
    public let title: String
    public let steamAppId: UInt32?
    public let fixStatus: FixStatus
    public let graphicsBackend: String
    public let compatToolSummary: String?
    public let activeProfile: [String: String]
    public let latestCrashDiagnosis: CrashDiagnosis?
    public let latestCrashFileName: String?
    public let diagnosticFiles: GameDiagnosticFiles?
    public let wineLogTail: String?

    public init(
        id: String,
        title: String,
        steamAppId: UInt32?,
        fixStatus: FixStatus,
        graphicsBackend: String,
        compatToolSummary: String? = nil,
        activeProfile: [String: String] = [:],
        latestCrashDiagnosis: CrashDiagnosis? = nil,
        latestCrashFileName: String? = nil,
        diagnosticFiles: GameDiagnosticFiles? = nil,
        wineLogTail: String? = nil
    ) {
        self.id = id
        self.title = title
        self.steamAppId = steamAppId
        self.fixStatus = fixStatus
        self.graphicsBackend = graphicsBackend
        self.compatToolSummary = compatToolSummary
        self.activeProfile = activeProfile
        self.latestCrashDiagnosis = latestCrashDiagnosis
        self.latestCrashFileName = latestCrashFileName
        self.diagnosticFiles = diagnosticFiles
        self.wineLogTail = wineLogTail
    }
}

/// Complete host + optional game context used to generate a privacy-safe issue report.
public struct IssueReportContext: Equatable, Sendable {
    public let appVersion: String
    public let hardware: HardwareProfile
    public let readinessChecks: [ReadinessCheck]
    public let selectedGame: GameIssueContext?
    public let homePath: String

    public init(
        appVersion: String = AthenaIdentity.version,
        hardware: HardwareProfile,
        readinessChecks: [ReadinessCheck] = [],
        selectedGame: GameIssueContext? = nil,
        homePath: String = AthenaIdentity.homeDirectory().path
    ) {
        self.appVersion = appVersion
        self.hardware = hardware
        self.readinessChecks = readinessChecks
        self.selectedGame = selectedGame
        self.homePath = homePath
    }
}

/// Options controlling which optional sections are embedded into the report.
public struct IssueReportOptions: Equatable, Sendable {
    public var includeProfile: Bool
    public var includeWineLogTail: Bool

    public init(includeProfile: Bool = true, includeWineLogTail: Bool = true) {
        self.includeProfile = includeProfile
        self.includeWineLogTail = includeWineLogTail
    }
}

/// Ready-to-preview and ready-to-open GitHub issue report payload.
public struct IssueReportDraft: Equatable, Sendable {
    public let suggestedTitle: String
    public let appVersionField: String
    public let hardwareField: String
    public let gameField: String
    public let diagnosticsMarkdown: String
    public let fullClipboardMarkdown: String
    public let githubURL: URL
    public let wasURLTruncated: Bool
    public let attachableFiles: [URL]

    public init(
        suggestedTitle: String,
        appVersionField: String,
        hardwareField: String,
        gameField: String,
        diagnosticsMarkdown: String,
        fullClipboardMarkdown: String,
        githubURL: URL,
        wasURLTruncated: Bool,
        attachableFiles: [URL]
    ) {
        self.suggestedTitle = suggestedTitle
        self.appVersionField = appVersionField
        self.hardwareField = hardwareField
        self.gameField = gameField
        self.diagnosticsMarkdown = diagnosticsMarkdown
        self.fullClipboardMarkdown = fullClipboardMarkdown
        self.githubURL = githubURL
        self.wasURLTruncated = wasURLTruncated
        self.attachableFiles = attachableFiles
    }
}

/// Formats privacy-safe diagnostics and pre-filled GitHub Issue Form URLs for bug reports.
public enum IssueReportBuilder {
    /// Conservative cap below GitHub's ~8 KB URL limit so opening the browser never hits HTTP 414.
    public static let defaultMaxURLLength = 6500
    public static let defaultWineLogTailLines = 40
    public static let defaultWineLogTailMaxBytes = 32_768

    private static let sensitiveKeyFragments = [
        "TOKEN", "SECRET", "PASSWORD", "PASSWD", "API_KEY", "APIKEY",
        "AUTH", "COOKIE", "CREDENTIAL", "EMAIL", "VATSIM_CID", "STEAM_ID",
        "PROXY", "PRIVATE_KEY", "JWT", "BEARER", "SESSION",
    ]

    private static let unixUsersRegex = try! NSRegularExpression(pattern: #"/Users/[^/\s"'<>|:,;)]+"#)
    private static let wineUsersRegex = try! NSRegularExpression(pattern: #"\\Users\\[^\\\s"'<>|:,;)]+"#)
    private static let emailRegex = try! NSRegularExpression(pattern: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#)
    private static let steamUserdataRegex = try! NSRegularExpression(pattern: #"([\\/])userdata\1[0-9]{4,}"#)
    private static let bearerTokenRegex = try! NSRegularExpression(
        pattern: #"(?i)\bBearer\s+[A-Za-z0-9._\-~+/]+=*"#
    )
    private static let urlCredentialsRegex = try! NSRegularExpression(
        pattern: #"(https?://)[^\s/@"'<>]+:[^\s/@"'<>]+@"#
    )

    /// Strips usernames, home paths, email addresses, credentials, and Steam userdata IDs from arbitrary text.
    public static func sanitize(_ text: String, homePath: String = AthenaIdentity.homeDirectory().path) -> String {
        var out = text
        let trimmedHome = homePath.hasSuffix("/") ? String(homePath.dropLast()) : homePath
        if !trimmedHome.isEmpty && trimmedHome != "/" {
            let escaped = NSRegularExpression.escapedPattern(for: trimmedHome)
            if let homeRegex = try? NSRegularExpression(pattern: "\(escaped)(?=$|[\\s/\\\\\"'<>|:,;)])") {
                out = replacing(in: out, regex: homeRegex, with: "~")
            }
        }
        // Catch any other macOS /Users/<name> or Wine \Users\<name> path.
        out = replacing(in: out, regex: unixUsersRegex, with: "~")
        out = replacing(in: out, regex: wineUsersRegex, with: #"\\Users\\<user>"#)
        // Redact credentials in URLs and Bearer headers before email redaction (so user:pass@host is caught cleanly).
        out = replacing(in: out, regex: urlCredentialsRegex, with: "$1<redacted>@")
        out = replacing(in: out, regex: bearerTokenRegex, with: "Bearer <redacted>")
        // Redact email addresses.
        out = replacing(in: out, regex: emailRegex, with: "<redacted-email>")
        // Redact numeric Steam userdata IDs in both POSIX and Wine paths.
        out = replacing(in: out, regex: steamUserdataRegex, with: "$1userdata$1<id>")
        return out
    }

    /// Reads the tail of a log file (up to `maxBytes` from the end, last `maxLines` lines) and sanitizes it.
    /// Seeks from the end on local files so multi-hundred-MB Wine logs never have to load into RAM.
    public static func readSanitizedLogTail(
        at url: URL,
        maxLines: Int = defaultWineLogTailLines,
        maxBytes: Int = defaultWineLogTailMaxBytes,
        homePath: String = AthenaIdentity.homeDirectory().path,
        fs: FileSystemReading = LocalFileSystem()
    ) -> String? {
        guard fs.fileExists(at: url), maxBytes > 0, maxLines > 0 else {
            return nil
        }

        let slice: Data
        var truncatedLeading = false
        if fs is LocalFileSystem, let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            guard let fileSize = try? handle.seekToEnd(), fileSize > 0 else {
                return nil
            }
            let cap = UInt64(maxBytes)
            if fileSize > cap {
                try? handle.seek(toOffset: fileSize - cap)
                truncatedLeading = true
            } else {
                try? handle.seek(toOffset: 0)
            }
            guard let chunk = try? handle.readToEnd(), !chunk.isEmpty else {
                return nil
            }
            slice = chunk
        } else {
            guard let data = try? fs.readData(at: url), !data.isEmpty else {
                return nil
            }
            if data.count > maxBytes {
                slice = Data(data.suffix(maxBytes))
                truncatedLeading = true
            } else {
                slice = data
            }
        }

        let raw = String(decoding: slice, as: UTF8.self)
        var lines = raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if truncatedLeading && lines.count > 1 {
            // Drop partial first line produced by mid-line byte seek.
            lines.removeFirst()
        }
        let tail = lines.suffix(maxLines).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tail.isEmpty else { return nil }
        return sanitize(tail, homePath: homePath)
    }

    /// Builds a complete privacy-safe draft and pre-filled GitHub Issue Form URL.
    public static func buildDraft(
        context: IssueReportContext,
        options: IssueReportOptions = IssueReportOptions(),
        baseIssueURL: URL = AthenaIdentity.newIssueURL,
        maxURLLength: Int = defaultMaxURLLength
    ) -> IssueReportDraft {
        let hw = context.hardware
        let appVersionField = context.appVersion
        let hardwareField = "\(hw.chipBrand) · \(hw.memoryGB) GB · macOS \(hw.macOSMajor).\(hw.macOSMinor)"

        let gameField: String
        let suggestedTitle: String
        if let game = context.selectedGame {
            var parts: [String] = []
            if let appId = game.steamAppId {
                parts.append("\(game.title) (AppID \(appId))")
            } else {
                parts.append(game.title)
            }
            if let compat = game.compatToolSummary, !compat.isEmpty {
                parts.append(compat)
            }
            if let backend = inferredBackendSummary(for: game) {
                parts.append(backend)
            }
            gameField = sanitize(parts.joined(separator: " · "), homePath: context.homePath)
            suggestedTitle = "[Bug]: \(game.title) — "
        } else {
            gameField = "General / Athena Patch Client"
            suggestedTitle = "[Bug]: "
        }

        let diagnosticsMarkdown = buildDiagnosticsMarkdown(context: context, options: options)
        let fullClipboardMarkdown = buildFullClipboardMarkdown(
            appVersion: appVersionField,
            hardware: hardwareField,
            game: gameField,
            diagnostics: diagnosticsMarkdown
        )

        let (githubURL, wasTruncated) = buildGitHubIssueURL(
            baseIssueURL: baseIssueURL,
            title: suggestedTitle,
            appVersion: appVersionField,
            hardware: hardwareField,
            game: gameField,
            diagnostics: diagnosticsMarkdown,
            maxURLLength: maxURLLength
        )

        return IssueReportDraft(
            suggestedTitle: suggestedTitle,
            appVersionField: appVersionField,
            hardwareField: hardwareField,
            gameField: gameField,
            diagnosticsMarkdown: diagnosticsMarkdown,
            fullClipboardMarkdown: fullClipboardMarkdown,
            githubURL: githubURL,
            wasURLTruncated: wasTruncated,
            attachableFiles: context.selectedGame?.diagnosticFiles?.attachableFiles ?? []
        )
    }

    /// Formats the diagnostics Markdown block (readiness, game profile, crash diagnosis, optional wine log tail).
    public static func buildDiagnosticsMarkdown(
        context: IssueReportContext,
        options: IssueReportOptions = IssueReportOptions()
    ) -> String {
        var sections: [String] = []

        if !context.readinessChecks.isEmpty {
            var lines = ["### Host Readiness"]
            for check in context.readinessChecks {
                let status = check.versionSummary ?? check.severity.rawValue
                let detail = sanitize(check.detail, homePath: context.homePath)
                lines.append("- **\(check.title):** \(status) — `\(detail)`")
            }
            sections.append(lines.joined(separator: "\n"))
        }

        if let game = context.selectedGame {
            var gameLines = [
                "### Game State",
                "- **Game:** \(game.title)\(game.steamAppId.map { " (AppID `\($0)`)" } ?? "")",
                "- **Patch Status:** `\(describeFixStatus(game.fixStatus, homePath: context.homePath))`",
                "- **Backend:** \(inferredBackendSummary(for: game) ?? game.graphicsBackend)",
            ]
            if let compat = game.compatToolSummary, !compat.isEmpty {
                gameLines.append("- **Compatibility Tool:** `\(sanitize(compat, homePath: context.homePath))`")
            }
            sections.append(gameLines.joined(separator: "\n"))

            if options.includeProfile && !game.activeProfile.isEmpty {
                var bodyLines: [String] = []
                for key in game.activeProfile.keys.sorted() {
                    let rawVal = game.activeProfile[key] ?? ""
                    let safeVal = isSensitiveEnvKey(key)
                        ? "<redacted>"
                        : sanitize(rawVal, homePath: context.homePath)
                    bodyLines.append("\(key)=\(safeVal)")
                }
                let envBody = bodyLines.joined(separator: "\n")
                sections.append("### Active `.env` Profile\n\(fencedCodeBlock(envBody, language: "dotenv"))")
            }

            if let crash = game.latestCrashDiagnosis {
                var crashLines = ["### Crash Diagnosis (\(crash.engineName))"]
                if let fileName = game.latestCrashFileName, !fileName.isEmpty {
                    crashLines.append("- **File:** `\(sanitize(fileName, homePath: context.homePath))`")
                }
                crashLines.append("- **Summary:** \(sanitize(crash.headline, homePath: context.homePath))")
                for key in crash.details.keys.sorted() {
                    let val = sanitize(crash.details[key] ?? "", homePath: context.homePath)
                    crashLines.append("- **\(key):** `\(val)`")
                }
                sections.append(crashLines.joined(separator: "\n"))
            }

            if options.includeWineLogTail, let tail = game.wineLogTail, !tail.isEmpty {
                let sanitizedTail = sanitize(tail, homePath: context.homePath)
                sections.append("### Recent `notproton-wine.log` Tail\n\(fencedCodeBlock(sanitizedTail, language: "text"))")
            }

            let attachable = game.diagnosticFiles?.attachableFiles ?? []
            if !attachable.isEmpty {
                let names = attachable.map { "`\($0.lastPathComponent)`" }.joined(separator: ", ")
                sections.append("_Available local logs to attach via Finder drag-and-drop: \(names)_")
            }
        }

        return sections.joined(separator: "\n\n")
    }

    private static func buildFullClipboardMarkdown(
        appVersion: String,
        hardware: String,
        game: String,
        diagnostics: String
    ) -> String {
        var lines = [
            "### Environment",
            "- **Athena Patch:** v\(appVersion)",
            "- **Mac & macOS:** \(hardware)",
            "- **Game:** \(game)",
        ]
        if !diagnostics.isEmpty {
            lines.append("")
            lines.append(diagnostics)
        }
        return lines.joined(separator: "\n")
    }

    private static func buildGitHubIssueURL(
        baseIssueURL: URL,
        title: String,
        appVersion: String,
        hardware: String,
        game: String,
        diagnostics: String,
        maxURLLength: Int
    ) -> (URL, Bool) {
        func makeURL(diagnosticsValue: String) -> URL {
            var comps = URLComponents(url: baseIssueURL, resolvingAgainstBaseURL: false) ?? URLComponents()
            comps.queryItems = [
                URLQueryItem(name: "template", value: "bug_report.yml"),
                URLQueryItem(name: "labels", value: "bug"),
                URLQueryItem(name: "title", value: title),
                URLQueryItem(name: "app_version", value: appVersion),
                URLQueryItem(name: "macos_hardware", value: hardware),
                URLQueryItem(name: "game_info", value: game),
                URLQueryItem(name: "diagnostics", value: diagnosticsValue),
            ]
            return comps.url ?? baseIssueURL
        }

        let full = makeURL(diagnosticsValue: diagnostics)
        if full.absoluteString.count <= maxURLLength {
            return (full, false)
        }

        // Binary-search the longest prefix of `diagnostics` that fits cleanly under `maxURLLength`.
        let suffix = "\n\n_(Truncated to fit GitHub URL limit — use \"Copy Diagnostics\" in Athena Patch to paste the full log.)_"
        let chars = Array(diagnostics)
        var lo = 0
        var hi = chars.count
        var best = makeURL(diagnosticsValue: suffix.trimmingCharacters(in: .whitespacesAndNewlines))
        while lo <= hi {
            let mid = (lo + hi) / 2
            let prefix = String(chars[0..<mid])
            let closedPrefix = closingUnclosedCodeFence(in: prefix)
            let candidateText = closedPrefix + suffix
            let candidateURL = makeURL(diagnosticsValue: candidateText)
            if candidateURL.absoluteString.count <= maxURLLength {
                best = candidateURL
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return (best, true)
    }

    /// Formats `body` inside a Markdown fenced code block using a fence longer than any backtick run in `body`.
    private static func fencedCodeBlock(_ body: String, language: String) -> String {
        var maxRun = 0
        var currentRun = 0
        for ch in body {
            if ch == "`" {
                currentRun += 1
                if currentRun > maxRun { maxRun = currentRun }
            } else {
                currentRun = 0
            }
        }
        let fence = String(repeating: "`", count: max(3, maxRun + 1))
        return "\(fence)\(language)\n\(body)\n\(fence)"
    }

    /// If `markdown` was truncated inside an open fenced code block, appends the matching closing fence.
    private static func closingUnclosedCodeFence(in markdown: String) -> String {
        var openFenceLength: Int?
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("```") else { continue }
            let run = trimmed.prefix { $0 == "`" }.count
            if let open = openFenceLength {
                if run >= open && trimmed.dropFirst(run).trimmingCharacters(in: .whitespaces).isEmpty {
                    openFenceLength = nil
                }
            } else {
                openFenceLength = run
            }
        }
        guard let open = openFenceLength else { return markdown }
        let closing = String(repeating: "`", count: open)
        return markdown.hasSuffix("\n") ? "\(markdown)\(closing)" : "\(markdown)\n\(closing)"
    }

    private static func describeFixStatus(_ status: FixStatus, homePath: String) -> String {
        switch status {
        case .installed:
            return "installed"
        case .partiallyInstalled(let reason):
            return "partiallyInstalled (\(sanitize(reason, homePath: homePath)))"
        case .notInstalled:
            return "notInstalled"
        case .unowned:
            return "unowned"
        case .error(let message):
            return "error (\(sanitize(message, homePath: homePath)))"
        }
    }

    private static func inferredBackendSummary(for game: GameIssueContext) -> String? {
        if let cx = game.activeProfile["CX_GRAPHICS_BACKEND"]?.lowercased() {
            if cx == "d3dmetal" {
                let mfx = game.activeProfile["D3DM_ENABLE_METALFX"] == "1" ? " + MetalFX" : ""
                return "D3DMetal\(mfx)"
            }
            if cx == "wined3d" {
                return "vkd3d-proton + MoltenVK"
            }
        }
        return game.graphicsBackend.isEmpty ? nil : game.graphicsBackend
    }

    private static func isSensitiveEnvKey(_ key: String) -> Bool {
        let upper = key.uppercased()
        return sensitiveKeyFragments.contains { upper.contains($0) }
    }

    private static func replacing(in text: String, regex: NSRegularExpression, with template: String) -> String {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}
