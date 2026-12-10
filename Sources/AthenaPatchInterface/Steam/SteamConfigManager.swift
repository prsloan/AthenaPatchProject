// AthenaPatchInterface -- Steam config.vdf (CompatToolMapping) and localconfig.vdf (LaunchOptions) management.
// Safely inspects and updates Steam VDF files with a Steam-running guard and atomic writes.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum CompatToolStatus: Equatable, Sendable {
    /// Manifest declares no specific compatibility-tool recommendation.
    case notApplicable
    /// Steam is already configured to a compatibility tool matching the recommendation.
    case configured(activeTool: String, isInheritedDefault: Bool, recommendedLabel: String)
    /// A matching compatibility tool is installed locally, but Steam is set to a different tool (or unset).
    case mismatch(activeTool: String?, isInheritedDefault: Bool, targetTool: String, recommendedLabel: String, reason: String)
    /// No locally installed compatibility tool in `compatibilitytools.d/` matches the recommendation.
    case toolMissing(pattern: String, recommendedLabel: String, reason: String)
}

public struct LaunchOptionsInspection: Equatable, Sendable {
    public let localConfigURL: URL
    public let rawLaunchOptions: String
    /// Pre-Wine tokens that must stay in Steam Launch Options (plus `%command%` and trailing args).
    public let keptLaunchOptions: String
    /// In-process env vars extracted from Steam Launch Options that belong in Athena's `.env` profile.
    public let migratableEnv: [String: String]

    public var needsMigration: Bool { !migratableEnv.isEmpty }
}

public struct LaunchOptionsMigrationResult: Equatable, Sendable {
    public let importedKeys: [String]
    public let trimmedLaunchOptions: String
    public let localConfigPath: String
}

public enum LaunchOptionsStatus: Equatable, Sendable {
    /// Manifest declares no pre-Wine Launch Options tokens.
    case notRequired
    /// Steam's Launch Options already contain all required pre-Wine tokens.
    case configured(current: String, recommended: String)
    /// Steam's Launch Options are missing one or more required pre-Wine tokens.
    case missingTokens(current: String?, recommended: String, missing: [String])
}

public enum SteamConfigError: Error, Equatable, Sendable, LocalizedError {
    case steamIsRunning
    case configFileMissing(String)
    case sectionNotFound(String)
    case appEntryNotFound(UInt32)

    public var errorDescription: String? {
        switch self {
        case .steamIsRunning:
            return "Quit Steam completely before updating Steam's compatibility tool or Launch Options (Steam overwrites VDF files when it exits)."
        case .configFileMissing(let path):
            return "Steam config file not found at \(path)."
        case .sectionNotFound(let name):
            return "Could not locate '\(name)' block in Steam config file."
        case .appEntryNotFound(let appId):
            return "No Steam LaunchOptions entry found for AppID \(appId) in localconfig.vdf."
        }
    }
}

/// Manages Steam's `CompatToolMapping` (`config/config.vdf`) and legacy `LaunchOptions` migration
/// (`userdata/<id>/config/localconfig.vdf`). All host dependencies are injectable for full testability.
public struct SteamConfigManager: Sendable {
    private let steamRoot: URL
    private let fs: FileSystemProtocol
    private let steamRunningCheck: @Sendable () -> Bool

    /// Pre-Wine / runner-level variables that MUST remain in Steam Launch Options so NotProton
    /// sees them before launching Wine.
    public static let preWineKeys: Set<String> = [
        "STEAM_DYLD_INSERT_LIBRARIES",
        "WINEMSYNC",
        "WINEESYNC",
        "NOTPROTON_MGF_ENGINE",
        "NOTPROTON_ATHENA_ENGINE",
        "NOTPROTON_ROSETTA_TRAP_BOOST",
        "NOTPROTON_RETINA",
        "NOTPROTON_TCP_NOOPT",
        "NOTPROTON_RUNNER_VARIANT",
        "NOTPROTON_MGF_GAME_FIX",
        "NOTPROTON_MGF_SHADERS",
        "NOTPROTON_UNREAL_VIDEO",
        "NOTPROTON_GAME_MODE",
        "NOTPROTON_RAW_CONTROLLERS",
        "NOTPROTON_ENV_WINEDEBUG",
        "CX_GRAPHICS_BACKEND",
        "MGF_FANS",
    ]

    public static func isPreWineKey(_ key: String) -> Bool {
        preWineKeys.contains(key) || key.hasPrefix("NOTPROTON_ATHENA_")
    }

    /// The shortest Steam Launch Options line a game still needs once its `.env` profile is in place.
    ///
    /// Only tokens NotProton must see *before* Wine starts stay in Steam; everything else is loaded
    /// from the profile by the runtime hook. Returns just `"%command%"` when nothing is required,
    /// which callers can treat as "no launch options needed".
    ///
    /// - Parameter useAthenaHook: Pass `true` when `athena-engine.dylib` is installed, so the line
    ///   activates Athena's own plugin instead of the legacy MacGameFix engine token.
    public static func minimalLaunchOptions(for manifest: GameManifest, useAthenaHook: Bool = false) -> String {
        let env = manifest.defaultEnv
        var tokens: [String] = []
        if env["STEAM_DYLD_INSERT_LIBRARIES"] == "" {
            tokens.append("STEAM_DYLD_INSERT_LIBRARIES=\"\"")
        }
        if env["WINEMSYNC"] == "1" {
            tokens.append("WINEMSYNC=1")
        }
        if let winedebug = env["NOTPROTON_ENV_WINEDEBUG"], !winedebug.isEmpty {
            tokens.append("NOTPROTON_ENV_WINEDEBUG=\(winedebug)")
        }
        if let plugin = manifest.notProtonPlugin {
            let token = "\(plugin.pluginId)=1"
            if !tokens.contains(token) {
                tokens.append(token)
            }
        }
        if let appId = manifest.steamAppId {
            let perGameToken = AthenaHookManager.profileConfToken(for: appId)
            if env[perGameToken] == "1", !tokens.contains("\(perGameToken)=1") {
                tokens.append("\(perGameToken)=1")
            }
        }
        if env["NOTPROTON_MGF_ENGINE"] == "1" || env[AthenaHookManager.envToken] == "1" {
            tokens.append(useAthenaHook ? "\(AthenaHookManager.envToken)=1" : "NOTPROTON_MGF_ENGINE=1")
        }
        if env["NOTPROTON_ROSETTA_TRAP_BOOST"] == "1" {
            tokens.append("NOTPROTON_ROSETTA_TRAP_BOOST=1")
        }
        tokens.append(launchCommandPlaceholder)
        return tokens.joined(separator: " ")
    }

    /// Steam's placeholder for the game's own command line inside Launch Options.
    public static let launchCommandPlaceholder = "%command%"

    public init(
        steamRoot: URL = AthenaIdentity.homeDirectory()
            .appendingPathComponent("Library/Application Support/Steam", isDirectory: true),
        fs: FileSystemProtocol = LocalFileSystem(),
        isSteamRunning: @escaping @Sendable () -> Bool = { SteamConfigManager.defaultIsSteamRunning() }
    ) {
        self.steamRoot = steamRoot
        self.fs = fs
        self.steamRunningCheck = isSteamRunning
    }

    public var configVDFURL: URL {
        steamRoot.appendingPathComponent("config/config.vdf")
    }

    public var compatToolsDirectory: URL {
        steamRoot.appendingPathComponent("compatibilitytools.d", isDirectory: true)
    }

    public func isSteamCurrentlyRunning() -> Bool {
        steamRunningCheck()
    }

    public static func defaultIsSteamRunning() -> Bool {
        SystemProcessRunner.isProcessRunning(matching: "steam_osx", fullCommandLine: false)
    }

    // MARK: - Compatibility Tool Discovery & Mapping

    /// Lists installed Steam compatibility tool directory names (newest lexicographical version first).
    public func installedCompatTools() -> [String] {
        guard fs.directoryExists(at: compatToolsDirectory),
              let items = try? fs.contentsOfDirectory(at: compatToolsDirectory) else {
            return []
        }
        return items
            .filter { fs.directoryExists(at: $0) }
            .map(\.lastPathComponent)
            .sorted { $0.localizedStandardCompare($1) == .orderedDescending }
    }

    /// Matches a wildcard pattern (e.g., `"notproton-fex-rosetta-*"`) against locally installed tools,
    /// returning the newest version match if present.
    public func resolveRecommendedTool(for recommendation: CompatToolRecommendation) -> String? {
        installedCompatTools().first { Self.matchesPattern($0, pattern: recommendation.pattern) }
    }

    /// Reads the active compatibility tool for `appId` from `config/config.vdf`.
    /// Falls back to Steam's global `"0"` mapping if no per-app override is set.
    public func currentCompatTool(for appId: UInt32) -> (toolName: String?, isInheritedDefault: Bool) {
        guard let text = readText(at: configVDFURL),
              let mappingRange = Self.findBlockBodyRange(named: "CompatToolMapping", in: text) else {
            return (nil, false)
        }
        let body = String(text[mappingRange])
        if let appBlock = Self.findBlockBodyRange(named: String(appId), in: body),
           let name = Self.extractKeyValue(key: "name", in: String(body[appBlock])),
           !name.isEmpty {
            return (name, false)
        }
        if let globalBlock = Self.findBlockBodyRange(named: "0", in: body),
           let name = Self.extractKeyValue(key: "name", in: String(body[globalBlock])),
           !name.isEmpty {
            return (name, true)
        }
        return (nil, false)
    }

    /// Evaluates whether `manifest`'s recommended compatibility tool is configured in Steam.
    public func compatToolStatus(for manifest: GameManifest) -> CompatToolStatus {
        guard let rec = manifest.recommendedCompatTool, let appId = manifest.steamAppId else {
            return .notApplicable
        }
        let current = currentCompatTool(for: appId)
        if let active = current.toolName, Self.matchesPattern(active, pattern: rec.pattern) {
            return .configured(
                activeTool: active,
                isInheritedDefault: current.isInheritedDefault,
                recommendedLabel: rec.label
            )
        }
        if let target = resolveRecommendedTool(for: rec) {
            return .mismatch(
                activeTool: current.toolName,
                isInheritedDefault: current.isInheritedDefault,
                targetTool: target,
                recommendedLabel: rec.label,
                reason: rec.reason
            )
        }
        return .toolMissing(pattern: rec.pattern, recommendedLabel: rec.label, reason: rec.reason)
    }

    /// Writes or updates `"<appId>"` inside Steam's `config/config.vdf` `CompatToolMapping` block.
    /// Refuses if Steam is running; preserves a `.athena-backup` on first write and writes atomically.
    public func setCompatTool(_ toolName: String, for appId: UInt32) throws {
        if steamRunningCheck() {
            throw SteamConfigError.steamIsRunning
        }
        guard let text = readText(at: configVDFURL) else {
            throw SteamConfigError.configFileMissing(configVDFURL.path)
        }
        guard let mappingRange = Self.findBlockBodyRange(named: "CompatToolMapping", in: text) else {
            throw SteamConfigError.sectionNotFound("CompatToolMapping")
        }

        let updatedText = try Self.upsertCompatToolEntry(
            in: text,
            mappingBodyRange: mappingRange,
            appId: appId,
            toolName: toolName
        )

        let backupURL = URL(fileURLWithPath: configVDFURL.path + ".athena-backup")
        if !fs.fileExists(at: backupURL) {
            try fs.copyItem(from: configVDFURL, to: backupURL)
        }
        guard let data = updatedText.data(using: .utf8) else {
            throw SteamConfigError.sectionNotFound("UTF-8 encoding failed")
        }
        try fs.writeDataAtomically(data, to: configVDFURL)
    }

    // MARK: - Legacy Steam Launch Options Inspection & Migration

    /// Reads the raw `LaunchOptions` string for `appId` from `localconfig.vdf`, returning `""`
    /// when the key exists and is empty, or `nil` when no `localconfig.vdf` contains `appId`.
    public func rawLaunchOptions(for appId: UInt32) -> (url: URL, raw: String?)? {
        for url in localConfigFiles() {
            guard let text = readText(at: url),
                  let appRange = Self.findAppBlockBodyRange(appId: appId, in: text) else {
                continue
            }
            let raw = Self.extractKeyValue(key: "LaunchOptions", in: String(text[appRange]))
            return (url, raw)
        }
        return nil
    }

    /// Returns `true` when Steam's `LaunchOptions` for `appId` already activate `athena-engine.dylib`
    /// (or the legacy MacGameFix engine hook) so `.env` profiles and toggles like Metal HUD take effect.
    public func hasRuntimeHookActivation(for appId: UInt32) -> Bool {
        guard let entry = rawLaunchOptions(for: appId), let raw = entry.raw, !raw.isEmpty else {
            return false
        }
        let tokens = Self.tokenizeShellLine(raw)
        let perGameToken = "\(AthenaHookManager.profileConfToken(for: appId))=1"
        return tokens.contains { token in
            if token == "\(AthenaHookManager.envToken)=1"
                || token == perGameToken
                || token == "NOTPROTON_MGF_ENGINE=1" {
                return true
            }
            if token.hasPrefix("NOTPROTON_PLUGIN_LIBS="),
               token.contains(AthenaHookManager.dylibName) || token.contains("mgf-engine.dylib") {
                return true
            }
            return false
        }
    }

    /// Checks whether Steam's `LaunchOptions` already satisfy `manifest`'s minimal pre-Wine tokens.
    public func launchOptionsStatus(for manifest: GameManifest, useAthenaHook: Bool = false) -> LaunchOptionsStatus {
        guard let appId = manifest.steamAppId else { return .notRequired }
        let recommended = Self.minimalLaunchOptions(for: manifest, useAthenaHook: useAthenaHook)
        guard recommended != Self.launchCommandPlaceholder else { return .notRequired }

        let required = Self.tokenizeShellLine(recommended)
            .filter { $0 != Self.launchCommandPlaceholder }
        let current = rawLaunchOptions(for: appId)?.raw
        let existingTokens = Self.tokenizeShellLine(current ?? "")

        let missing = required.filter { req in
            !Self.launchToken(req, isSatisfiedBy: existingTokens, appId: appId)
        }
        if missing.isEmpty, let current, !current.isEmpty {
            return .configured(current: current, recommended: recommended)
        }
        return .missingTokens(current: current, recommended: recommended, missing: missing)
    }

    /// Writes or merges `manifest`'s required minimal pre-Wine tokens into Steam's `localconfig.vdf`,
    /// preserving any existing user tokens and arguments. Refuses while Steam is running.
    @discardableResult
    public func applyMinimalLaunchOptions(
        for manifest: GameManifest,
        useAthenaHook: Bool = false
    ) throws -> String {
        if steamRunningCheck() {
            throw SteamConfigError.steamIsRunning
        }
        guard let appId = manifest.steamAppId else {
            throw SteamConfigError.appEntryNotFound(0)
        }
        let recommended = Self.minimalLaunchOptions(for: manifest, useAthenaHook: useAthenaHook)
        guard recommended != Self.launchCommandPlaceholder else { return recommended }

        guard let found = rawLaunchOptions(for: appId),
              let text = readText(at: found.url),
              let appRange = Self.findAppBlockBodyRange(appId: appId, in: text) else {
            throw SteamConfigError.appEntryNotFound(appId)
        }

        let required = Self.tokenizeShellLine(recommended)
            .filter { $0 != Self.launchCommandPlaceholder }
        let current = (found.raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var finalLine: String
        if current.isEmpty {
            finalLine = recommended
        } else {
            var tokens = Self.tokenizeShellLine(current)
            let missing = required.filter { !Self.launchToken($0, isSatisfiedBy: tokens, appId: appId) }
            if missing.isEmpty {
                return current
            }
            if let cmdIdx = tokens.firstIndex(of: Self.launchCommandPlaceholder) {
                tokens.insert(contentsOf: missing, at: cmdIdx)
            } else {
                tokens.insert(contentsOf: missing, at: 0)
                tokens.append(Self.launchCommandPlaceholder)
            }
            finalLine = tokens.joined(separator: " ")
        }

        let updated: String
        if let replaced = Self.replaceKeyValue(
            key: "LaunchOptions",
            newValue: finalLine,
            within: appRange,
            of: text
        ) {
            updated = replaced
        } else {
            // Insert a new `"LaunchOptions"` key inside the existing app block.
            var copy = text
            let indent = "\t\t\t\t\t\t"
            let insertionPoint = appRange.upperBound
            let needsLeadingNewline = !copy[..<insertionPoint].hasSuffix("\n")
            let line = "\(needsLeadingNewline ? "\n" : "")\(indent)\"LaunchOptions\"\t\t\"\(Self.escapeVDF(finalLine))\"\n"
            copy.insert(contentsOf: line, at: insertionPoint)
            updated = copy
        }

        let backupURL = URL(fileURLWithPath: found.url.path + ".athena-backup")
        if !fs.fileExists(at: backupURL) {
            try fs.copyItem(from: found.url, to: backupURL)
        }
        guard let data = updated.data(using: .utf8) else {
            throw SteamConfigError.sectionNotFound("UTF-8 encoding failed")
        }
        try fs.writeDataAtomically(data, to: found.url)
        return finalLine
    }

    private static func launchToken(_ required: String, isSatisfiedBy existing: [String], appId: UInt32) -> Bool {
        if existing.contains(required) { return true }
        // Accept either "" or '' quoting for empty-string tokens such as STEAM_DYLD_INSERT_LIBRARIES="".
        if required.hasSuffix("=\"\"") {
            let prefix = String(required.dropLast(2))
            if existing.contains(prefix + "''") { return true }
        }
        // Accept any equivalent Athena/MGF engine hook activation for NOTPROTON_ATHENA_ENGINE=1.
        if required == "\(AthenaHookManager.envToken)=1" || required == "NOTPROTON_MGF_ENGINE=1" {
            let perGame = "\(AthenaHookManager.profileConfToken(for: appId))=1"
            return existing.contains { tok in
                tok == "\(AthenaHookManager.envToken)=1"
                    || tok == "NOTPROTON_MGF_ENGINE=1"
                    || tok == perGame
                    || (tok.hasPrefix("NOTPROTON_PLUGIN_LIBS=")
                        && (tok.contains(AthenaHookManager.dylibName) || tok.contains("mgf-engine.dylib")))
            }
        }
        return false
    }

    /// Scans Steam `userdata/*/config/localconfig.vdf` for legacy in-process env vars in `LaunchOptions`
    /// that can be cleanly migrated into Athena's `.env` profile.
    public func inspectLaunchOptions(for appId: UInt32) -> LaunchOptionsInspection? {
        for url in localConfigFiles() {
            guard let text = readText(at: url),
                  let appRange = Self.findAppBlockBodyRange(appId: appId, in: text),
                  let raw = Self.extractKeyValue(key: "LaunchOptions", in: String(text[appRange])),
                  !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            let parsed = Self.partitionLaunchOptions(raw)
            return LaunchOptionsInspection(
                localConfigURL: url,
                rawLaunchOptions: raw,
                keptLaunchOptions: parsed.kept,
                migratableEnv: parsed.migratable
            )
        }
        return nil
    }

    /// Migrates in-process environment variables out of Steam's `localconfig.vdf` into `profileStore`,
    /// trimming Steam's `LaunchOptions` down to pre-Wine tokens + `%command%`.
    public func migrateLaunchOptions(
        for appId: UInt32,
        into profileStore: ProfileStoring,
        requiredTokens: [String] = []
    ) throws -> LaunchOptionsMigrationResult {
        if steamRunningCheck() {
            throw SteamConfigError.steamIsRunning
        }
        guard let inspection = inspectLaunchOptions(for: appId) else {
            throw SteamConfigError.appEntryNotFound(appId)
        }

        // 1. Merge extracted env vars into Athena's `.env` profile (preserving any existing values).
        var profile = try profileStore.loadProfile(for: appId) ?? GameProfile(appId: appId)
        for (k, v) in inspection.migratableEnv {
            if profile.values[k] == nil {
                profile.values[k] = v
            }
        }
        try profileStore.saveProfile(
            profile,
            headerComment: "Migrated from Steam Launch Options by \(AthenaIdentity.productName)"
        )

        // Ensure any required activation token (e.g. NOTPROTON_ATHENA_2537590=1) is present before %command%.
        var finalLaunchOptions = inspection.keptLaunchOptions
        for reqToken in requiredTokens where !reqToken.isEmpty {
            let existingTokens = Self.tokenizeShellLine(finalLaunchOptions)
            if !existingTokens.contains(reqToken) {
                if let range = finalLaunchOptions.range(of: "%command%") {
                    finalLaunchOptions.insert(contentsOf: "\(reqToken) ", at: range.lowerBound)
                } else if finalLaunchOptions.isEmpty {
                    finalLaunchOptions = "\(reqToken) %command%"
                } else {
                    finalLaunchOptions = "\(reqToken) \(finalLaunchOptions)"
                }
            }
        }

        // 2. Surgically update `"LaunchOptions"` inside `localconfig.vdf`.
        guard let text = readText(at: inspection.localConfigURL),
              let appRange = Self.findAppBlockBodyRange(appId: appId, in: text),
              let updated = Self.replaceKeyValue(
                key: "LaunchOptions",
                newValue: finalLaunchOptions,
                within: appRange,
                of: text
              ) else {
            throw SteamConfigError.appEntryNotFound(appId)
        }

        let backupURL = URL(fileURLWithPath: inspection.localConfigURL.path + ".athena-backup")
        if !fs.fileExists(at: backupURL) {
            try fs.copyItem(from: inspection.localConfigURL, to: backupURL)
        }
        guard let data = updated.data(using: .utf8) else {
            throw SteamConfigError.sectionNotFound("UTF-8 encoding failed")
        }
        try fs.writeDataAtomically(data, to: inspection.localConfigURL)

        return LaunchOptionsMigrationResult(
            importedKeys: inspection.migratableEnv.keys.sorted(),
            trimmedLaunchOptions: finalLaunchOptions,
            localConfigPath: inspection.localConfigURL.path
        )
    }

    // MARK: - Helpers & Pure VDF Parsing

    private func localConfigFiles() -> [URL] {
        let userData = steamRoot.appendingPathComponent("userdata", isDirectory: true)
        guard fs.directoryExists(at: userData),
              let users = try? fs.contentsOfDirectory(at: userData) else {
            return []
        }
        return users
            .map { $0.appendingPathComponent("config/localconfig.vdf") }
            .filter { fs.fileExists(at: $0) }
            .sorted { $0.path < $1.path }
    }

    private func readText(at url: URL) -> String? {
        guard let data = try? fs.readData(at: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Simple glob matching supporting `*` wildcards (case-insensitive).
    public static func matchesPattern(_ value: String, pattern: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: pattern)
            .replacingOccurrences(of: "\\*", with: ".*")
        let regex = try? NSRegularExpression(pattern: "^\(escaped)$", options: [.caseInsensitive])
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex?.firstMatch(in: value, options: [], range: range) != nil
    }

    /// Splits a Steam LaunchOptions string into kept pre-Wine tokens + `%command%` + trailing args,
    /// versus migratable in-process `KEY=VALUE` variables (stripping `NOTPROTON_ENV_` prefixes).
    public static func partitionLaunchOptions(_ raw: String) -> (kept: String, migratable: [String: String]) {
        let tokens = tokenizeShellLine(raw)
        var keptTokens: [String] = []
        var migratable: [String: String] = [:]
        var seenCommand = false

        for token in tokens {
            if token == "%command%" {
                seenCommand = true
                keptTokens.append(token)
                continue
            }
            if seenCommand {
                keptTokens.append(token)
                continue
            }
            if let eqIdx = token.firstIndex(of: "=") {
                let rawKey = String(token[..<eqIdx])
                let rawVal = unquoteTokenValue(String(token[token.index(after: eqIdx)...]))
                if GameProfile.isValidEnvKey(rawKey) {
                    if isPreWineKey(rawKey) {
                        keptTokens.append(token)
                    } else if rawKey.hasPrefix("NOTPROTON_ENV_") {
                        let innerKey = String(rawKey.dropFirst("NOTPROTON_ENV_".count))
                        if isPreWineKey(innerKey) {
                            keptTokens.append(token)
                        } else if GameProfile.isValidEnvKey(innerKey) {
                            migratable[innerKey] = rawVal
                        } else {
                            keptTokens.append(token)
                        }
                    } else {
                        migratable[rawKey] = rawVal
                    }
                    continue
                }
            }
            keptTokens.append(token)
        }

        let keptLine = keptTokens.joined(separator: " ")
        return (keptLine == "%command%" ? "" : keptLine, migratable)
    }

    private static func tokenizeShellLine(_ input: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inDoubleQuotes = false
        var inSingleQuotes = false
        var escaped = false

        for ch in input {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && !inSingleQuotes {
                current.append(ch)
                escaped = true
                continue
            }
            if ch == "\"" && !inSingleQuotes {
                inDoubleQuotes.toggle()
                current.append(ch)
                continue
            }
            if ch == "'" && !inDoubleQuotes {
                inSingleQuotes.toggle()
                current.append(ch)
                continue
            }
            if ch.isWhitespace && !inDoubleQuotes && !inSingleQuotes {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func unquoteTokenValue(_ raw: String) -> String {
        if raw.count >= 2 && ((raw.hasPrefix("\"") && raw.hasSuffix("\"")) || (raw.hasPrefix("'") && raw.hasSuffix("'"))) {
            let inner = String(raw.dropFirst().dropLast())
            return inner.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
        }
        return raw
    }

    // MARK: - Brace-Depth-Aware VDF Block Scanners

    /// Finds the inner range (between `{` and its matching `}`) of a named VDF block.
    static func findBlockBodyRange(named key: String, in text: String) -> Range<String.Index>? {
        let needle = "\"\(key)\""
        var searchStart = text.startIndex
        while let keyRange = text.range(of: needle, range: searchStart..<text.endIndex) {
            // Confirm this occurrence is followed only by whitespace and `{`.
            var cursor = keyRange.upperBound
            while cursor < text.endIndex && text[cursor].isWhitespace {
                cursor = text.index(after: cursor)
            }
            if cursor < text.endIndex && text[cursor] == "{" {
                if let closeIdx = findMatchingCloseBrace(openBraceIndex: cursor, in: text) {
                    let bodyStart = text.index(after: cursor)
                    return bodyStart..<closeIdx
                }
            }
            searchStart = keyRange.upperBound
        }
        return nil
    }

    /// Locates the `"<appId>" { ... }` block inside `localconfig.vdf` that contains `"apps"` ancestor
    /// (falling back to the first block matching `appId` that holds `"LaunchOptions"` or `"LastPlayed"`).
    static func findAppBlockBodyRange(appId: UInt32, in text: String) -> Range<String.Index>? {
        if let appsRange = findBlockBodyRange(named: "apps", in: text) {
            let appsSlice = String(text[appsRange])
            if let relRange = findBlockBodyRange(named: String(appId), in: appsSlice) {
                let startOffset = appsSlice.distance(from: appsSlice.startIndex, to: relRange.lowerBound)
                let endOffset = appsSlice.distance(from: appsSlice.startIndex, to: relRange.upperBound)
                let absStart = text.index(appsRange.lowerBound, offsetBy: startOffset)
                let absEnd = text.index(appsRange.lowerBound, offsetBy: endOffset)
                return absStart..<absEnd
            }
        }
        return findBlockBodyRange(named: String(appId), in: text)
    }

    private static func findMatchingCloseBrace(openBraceIndex: String.Index, in text: String) -> String.Index? {
        var depth = 0
        var inQuotes = false
        var escaped = false
        var idx = openBraceIndex
        while idx < text.endIndex {
            let ch = text[idx]
            if escaped {
                escaped = false
            } else if ch == "\\" && inQuotes {
                escaped = true
            } else if ch == "\"" {
                inQuotes.toggle()
            } else if !inQuotes {
                if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 { return idx }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    static func extractKeyValue(key: String, in block: String) -> String? {
        guard let valueRange = findQuotedValueRange(forKey: key, in: block) else { return nil }
        return unescapeVDF(String(block[valueRange]))
    }

    private static func findQuotedValueRange(forKey key: String, in text: String) -> Range<String.Index>? {
        let needle = "\"\(key)\""
        var searchStart = text.startIndex
        while let keyRange = text.range(of: needle, range: searchStart..<text.endIndex) {
            var cursor = keyRange.upperBound
            while cursor < text.endIndex && (text[cursor] == " " || text[cursor] == "\t") {
                cursor = text.index(after: cursor)
            }
            if cursor < text.endIndex && text[cursor] == "\"" {
                let valStart = text.index(after: cursor)
                var scan = valStart
                var escaped = false
                while scan < text.endIndex {
                    let ch = text[scan]
                    if escaped {
                        escaped = false
                    } else if ch == "\\" {
                        escaped = true
                    } else if ch == "\"" {
                        return valStart..<scan
                    }
                    scan = text.index(after: scan)
                }
            }
            searchStart = keyRange.upperBound
        }
        return nil
    }

    private static func replaceKeyValue(
        key: String,
        newValue: String,
        within range: Range<String.Index>,
        of text: String
    ) -> String? {
        let slice = String(text[range])
        guard let relRange = findQuotedValueRange(forKey: key, in: slice) else { return nil }
        let startOffset = slice.distance(from: slice.startIndex, to: relRange.lowerBound)
        let endOffset = slice.distance(from: slice.startIndex, to: relRange.upperBound)
        let absStart = text.index(range.lowerBound, offsetBy: startOffset)
        let absEnd = text.index(range.lowerBound, offsetBy: endOffset)
        var copy = text
        copy.replaceSubrange(absStart..<absEnd, with: escapeVDF(newValue))
        return copy
    }

    private static func upsertCompatToolEntry(
        in text: String,
        mappingBodyRange: Range<String.Index>,
        appId: UInt32,
        toolName: String
    ) throws -> String {
        let body = String(text[mappingBodyRange])
        if let appRelRange = findBlockBodyRange(named: String(appId), in: body) {
            let startOffset = body.distance(from: body.startIndex, to: appRelRange.lowerBound)
            let endOffset = body.distance(from: body.startIndex, to: appRelRange.upperBound)
            let absRange = text.index(mappingBodyRange.lowerBound, offsetBy: startOffset)..<text.index(mappingBodyRange.lowerBound, offsetBy: endOffset)
            if let replaced = replaceKeyValue(key: "name", newValue: toolName, within: absRange, of: text) {
                return replaced
            }
        }

        // Insert a brand-new per-app block right before the closing `}` of CompatToolMapping.
        let indent = "\t\t\t\t\t"
        let innerIndent = indent + "\t"
        let newBlock = """
        \(indent)"\(appId)"
        \(indent){
        \(innerIndent)"name"\t\t"\(escapeVDF(toolName))"
        \(innerIndent)"config"\t\t""
        \(innerIndent)"priority"\t\t"250"
        \(indent)}

        """
        var copy = text
        let insertionPoint = mappingBodyRange.upperBound
        let prefix = copy[..<insertionPoint]
        let needsLeadingNewline = !prefix.hasSuffix("\n")
        copy.insert(contentsOf: (needsLeadingNewline ? "\n" : "") + newBlock, at: insertionPoint)
        return copy
    }

    private static func unescapeVDF(_ s: String) -> String {
        var result = ""
        var escaped = false
        for ch in s {
            if escaped {
                result.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else {
                result.append(ch)
            }
        }
        if escaped { result.append("\\") }
        return result
    }

    private static func escapeVDF(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
