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

/// What Steam's Launch Options for one game currently provide.
public struct LaunchOptionsReport: Equatable, Sendable {
    /// Whether the manifest's minimal pre-Wine tokens are present.
    public let status: LaunchOptionsStatus
    /// Whether the line makes NotProton load the Athena runtime hook (or the legacy MacGameFix one).
    /// Without it, `.env` profiles and toggles such as the Metal HUD have no effect in-game.
    public let activatesRuntimeHook: Bool
}

public enum SteamConfigError: Error, Equatable, Sendable, LocalizedError {
    case steamIsRunning
    case configFileMissing(String)
    case sectionNotFound(String)
    case appEntryNotFound(UInt32)
    /// No Steam account on this Mac has a `localconfig.vdf` with an `apps` section to add a game to.
    case steamAccountNotFound
    /// Several Steam accounts could take a new game entry and Steam does not say which was used last.
    case steamAccountAmbiguous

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
        case .steamAccountNotFound:
            return "Steam has no signed-in account on this Mac yet. Open Steam, sign in, then quit it and try again."
        case .steamAccountAmbiguous:
            return "More than one Steam account is on this Mac and Steam does not record which was used last. Launch the game once from the right account, then quit Steam and try again."
        }
    }
}

/// Manages Steam's `CompatToolMapping` (`config/config.vdf`) and per-game `LaunchOptions`
/// (`userdata/<id>/config/localconfig.vdf`): the minimal pre-Wine line a game needs, and the migration
/// of legacy in-process variables into its `.env` profile. All host dependencies are injectable for
/// full testability.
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
        "NOTPROTON_ENV_JSC_useJIT",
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
    /// - Parameter useAthenaHook: Pass `RuntimeHookPresence.prefersAthenaToken`, so the line
    ///   activates Athena's own plugin unless MacGameFix's engine is the only hook installed.
    public static func minimalLaunchOptions(for manifest: GameManifest, useAthenaHook: Bool = false) -> String {
        let env = manifest.defaultEnv
        var tokens: [String] = []
        // Carries an on/off switch over as `KEY=1` when the manifest turns it on, once.
        func appendSwitchIfOn(_ key: String) {
            let token = "\(key)=1"
            if env[key] == "1", !tokens.contains(token) {
                tokens.append(token)
            }
        }
        if env["STEAM_DYLD_INSERT_LIBRARIES"] == "" {
            tokens.append("STEAM_DYLD_INSERT_LIBRARIES=\"\"")
        }
        appendSwitchIfOn("WINEMSYNC")
        appendSwitchIfOn("NOTPROTON_RETINA")
        if let winedebug = env["NOTPROTON_ENV_WINEDEBUG"], !winedebug.isEmpty {
            tokens.append("NOTPROTON_ENV_WINEDEBUG=\(winedebug)")
        }
        // Pass through any other pre-Wine NOTPROTON_ENV_* overrides declared in `defaultEnv`
        // (e.g. mixed-case Windows PE env vars like NOTPROTON_ENV_JSC_useJIT=false that
        // NotProton's uppercase-only plugin conf cannot carry).
        for key in env.keys.sorted()
            where key.hasPrefix("NOTPROTON_ENV_") && key != "NOTPROTON_ENV_WINEDEBUG" && preWineKeys.contains(key) {
            if let value = env[key], !value.isEmpty {
                let token = "\(key)=\(value)"
                if !tokens.contains(token) {
                    tokens.append(token)
                }
            }
        }
        if let plugin = manifest.notProtonPlugin {
            let token = "\(plugin.pluginId)=1"
            if !tokens.contains(token) {
                tokens.append(token)
            }
        }
        for shared in manifest.sharedPlugins ?? [] {
            let token = "\(shared.pluginId)=1"
            if !tokens.contains(token) {
                tokens.append(token)
            }
        }
        if let appId = manifest.steamAppId {
            appendSwitchIfOn(AthenaHookManager.profileConfToken(for: appId))
        }
        if env[AthenaHookManager.legacyEnvToken] == "1" || env[AthenaHookManager.envToken] == "1" {
            tokens.append(runtimeHookActivationToken(useAthenaHook: useAthenaHook))
        }
        appendSwitchIfOn("NOTPROTON_ROSETTA_TRAP_BOOST")
        tokens.append(launchCommandPlaceholder)
        return tokens.joined(separator: " ")
    }

    /// Steam's placeholder for the game's own command line inside Launch Options.
    public static let launchCommandPlaceholder = "%command%"

    /// The Launch Options token that makes NotProton load the runtime hook: Athena's own, or the
    /// legacy MacGameFix one. Pass `RuntimeHookPresence.prefersAthenaToken`: NotProton switches a
    /// plugin on only by the variable named after that plugin's section, so the legacy token is
    /// right only where MacGameFix's engine is the hook that is installed.
    public static func runtimeHookActivationToken(useAthenaHook: Bool) -> String {
        useAthenaHook ? athenaHookActivationToken : legacyHookActivationToken
    }

    private static let athenaHookActivationToken = "\(AthenaHookManager.envToken)=1"
    private static let legacyHookActivationToken = "\(AthenaHookManager.legacyEnvToken)=1"
    private static let launchOptionsKey = "LaunchOptions"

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
        let installed = installedCompatTools()
        let alternatives = recommendation.pattern
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for alt in alternatives {
            if let match = installed.first(where: { Self.matchesPattern($0, pattern: alt) }) {
                return match
            }
        }
        return nil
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

        try writeKeepingFirstBackup(updatedText, to: configVDFURL)
    }

    // MARK: - Minimal Steam Launch Options

    /// One game's `LaunchOptions` entry as found in a `localconfig.vdf`.
    private struct LocatedLaunchOptions {
        let localConfigURL: URL
        let text: String
        let appBlockRange: Range<String.Index>
        /// `""` when the key is present but empty; `nil` when the app block has no `LaunchOptions` key.
        let rawValue: String?
    }

    /// Finds the first `localconfig.vdf` holding a block for `appId`, or `nil` when none does.
    private func locateLaunchOptions(for appId: UInt32) -> LocatedLaunchOptions? {
        for url in localConfigFiles() {
            guard let text = readText(at: url),
                  let appBlockRange = Self.findAppBlockBodyRange(appId: appId, in: text) else {
                continue
            }
            return LocatedLaunchOptions(
                localConfigURL: url,
                text: text,
                appBlockRange: appBlockRange,
                rawValue: Self.extractKeyValue(key: Self.launchOptionsKey, in: String(text[appBlockRange]))
            )
        }
        return nil
    }

    /// Reports whether Steam's `LaunchOptions` hold `manifest`'s minimal pre-Wine tokens and whether
    /// they activate the runtime hook, reading `localconfig.vdf` once.
    ///
    /// - Parameter legacyHookInstalled: Whether MacGameFix's engine is installed. When it is not,
    ///   its `NOTPROTON_MGF_ENGINE=1` token loads nothing, so it neither meets the requirement
    ///   nor counts as activating a hook.
    public func launchOptionsReport(
        for manifest: GameManifest,
        useAthenaHook: Bool = false,
        legacyHookInstalled: Bool = true
    ) -> LaunchOptionsReport {
        guard let appId = manifest.steamAppId else {
            return LaunchOptionsReport(status: .notRequired, activatesRuntimeHook: false)
        }
        let current = locateLaunchOptions(for: appId)?.rawValue
        let currentTokens = Self.tokenizeShellLine(current ?? "")
        return LaunchOptionsReport(
            status: Self.launchOptionsStatus(
                minimalLine: Self.minimalLaunchOptions(for: manifest, useAthenaHook: useAthenaHook),
                current: current,
                currentTokens: currentTokens,
                appId: appId,
                legacyHookInstalled: legacyHookInstalled
            ),
            activatesRuntimeHook: currentTokens.contains {
                Self.activatesRuntimeHook($0, appId: appId, legacyHookInstalled: legacyHookInstalled)
            }
        )
    }

    /// Adds the tokens of `minimalLine` that Steam's `LaunchOptions` for `appId` lack, keeping the
    /// user's own tokens and arguments. Refuses if Steam is running; preserves a `.athena-backup`
    /// on first write and writes atomically.
    ///
    /// Steam only records a game in `localconfig.vdf` once it has been launched or configured, so
    /// a game with no entry yet gets one, holding just `minimalLine`, in the signed-in account's file.
    ///
    /// - Parameters:
    ///   - minimalLine: The line from `minimalLaunchOptions(for:useAthenaHook:)`.
    ///   - legacyHookInstalled: See `launchOptionsReport(for:useAthenaHook:legacyHookInstalled:)`.
    /// - Returns: The line Steam now holds.
    /// - Throws: `SteamConfigError.steamIsRunning`, or `.steamAccountNotFound` /
    ///   `.steamAccountAmbiguous` when the game has no entry and no account can safely take one.
    @discardableResult
    public func applyMinimalLaunchOptions(
        _ minimalLine: String,
        for appId: UInt32,
        legacyHookInstalled: Bool = true
    ) throws -> String {
        if steamRunningCheck() {
            throw SteamConfigError.steamIsRunning
        }
        guard minimalLine != Self.launchCommandPlaceholder else { return minimalLine }
        guard let located = locateLaunchOptions(for: appId) else {
            try createLaunchOptionsEntry(minimalLine, for: appId)
            return minimalLine
        }

        let current = (located.rawValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let currentTokens = Self.tokenizeShellLine(current)
        let missing = Self.missingLaunchTokens(
            from: minimalLine,
            in: currentTokens,
            appId: appId,
            legacyHookInstalled: legacyHookInstalled
        )
        if missing.isEmpty {
            return current
        }
        let mergedLine = current.isEmpty
            ? minimalLine
            : Self.insertingLaunchTokens(missing, beforeCommandIn: currentTokens)

        let updatedText = Self.upsertKeyValue(
            key: Self.launchOptionsKey,
            newValue: mergedLine,
            within: located.appBlockRange,
            of: located.text
        )
        try writeKeepingFirstBackup(updatedText, to: located.localConfigURL)
        return mergedLine
    }

    /// Adds a `"<appId>"` block holding `launchOptions` to the `apps` section of the Steam account
    /// that should own it: the only account on this Mac, or the one Steam used last.
    private func createLaunchOptionsEntry(_ launchOptions: String, for appId: UInt32) throws {
        let candidates: [(url: URL, text: String, appsRange: Range<String.Index>)] = localConfigFiles().compactMap { url in
            guard let text = readText(at: url), let appsRange = Self.findAppsBlockBodyRange(in: text) else {
                return nil
            }
            return (url, text, appsRange)
        }

        let target: (url: URL, text: String, appsRange: Range<String.Index>)
        switch candidates.count {
        case 0:
            throw SteamConfigError.steamAccountNotFound
        case 1:
            target = candidates[0]
        default:
            // `userdata/<account id>/config/localconfig.vdf`
            guard let accountId = mostRecentAccountId(),
                  let match = candidates.first(where: {
                      $0.url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == accountId
                  }) else {
                throw SteamConfigError.steamAccountAmbiguous
            }
            target = match
        }

        let updatedText = Self.insertingAppBlock(
            appId: appId,
            launchOptions: launchOptions,
            intoAppsBody: target.appsRange,
            of: target.text
        )
        try writeKeepingFirstBackup(updatedText, to: target.url)
    }

    /// The `userdata` folder name of the account Steam signed in to last, from
    /// `config/loginusers.vdf`, or `nil` when Steam does not say.
    private func mostRecentAccountId() -> String? {
        let url = steamRoot.appendingPathComponent("config/loginusers.vdf")
        guard let text = readText(at: url),
              let usersRange = Self.findChildBlockBodyRange(named: "users", in: text.startIndex..<text.endIndex, of: text) else {
            return nil
        }
        for user in Self.childBlocks(in: usersRange, of: text) {
            let body = String(text[user.body])
            let mostRecent = Self.extractKeyValue(key: "MostRecent", in: body)
                ?? Self.extractKeyValue(key: "mostrecent", in: body)
            // The block is keyed by SteamID64, whose low 32 bits are the account id `userdata` uses.
            if mostRecent == "1", let steamId = UInt64(user.key) {
                return String(steamId & 0xFFFF_FFFF)
            }
        }
        return nil
    }

    private static func launchOptionsStatus(
        minimalLine: String,
        current: String?,
        currentTokens: [String],
        appId: UInt32,
        legacyHookInstalled: Bool
    ) -> LaunchOptionsStatus {
        guard minimalLine != launchCommandPlaceholder else { return .notRequired }
        let missing = missingLaunchTokens(
            from: minimalLine,
            in: currentTokens,
            appId: appId,
            legacyHookInstalled: legacyHookInstalled
        )
        if missing.isEmpty, let current, !current.isEmpty {
            return .configured(current: current, recommended: minimalLine)
        }
        return .missingTokens(current: current, recommended: minimalLine, missing: missing)
    }

    /// The tokens of `minimalLine` that `currentTokens` do not already provide (`%command%` aside).
    private static func missingLaunchTokens(
        from minimalLine: String,
        in currentTokens: [String],
        appId: UInt32,
        legacyHookInstalled: Bool
    ) -> [String] {
        tokenizeShellLine(minimalLine).filter { required in
            required != launchCommandPlaceholder
                && !launchToken(
                    required,
                    isSatisfiedBy: currentTokens,
                    appId: appId,
                    legacyHookInstalled: legacyHookInstalled
                )
        }
    }

    /// Places `missing` just before `%command%`, or leads with them and appends `%command%` when
    /// the line has none.
    private static func insertingLaunchTokens(_ missing: [String], beforeCommandIn currentTokens: [String]) -> String {
        var tokens = currentTokens
        if let commandIndex = tokens.firstIndex(of: launchCommandPlaceholder) {
            tokens.insert(contentsOf: missing, at: commandIndex)
        } else {
            tokens.insert(contentsOf: missing, at: 0)
            tokens.append(launchCommandPlaceholder)
        }
        return tokens.joined(separator: " ")
    }

    /// Launch Options keys whose value is the user's to choose: a preference or tuning switch, not
    /// something that loads the fix. A line that sets one of these to any value meets the
    /// requirement, so a deliberate `NOTPROTON_ENV_WINEDEBUG=+seh` or `WINEMSYNC=0` is neither
    /// reported as missing nor overridden by a second copy of the key. The switches that load the
    /// hook and plugins, and the empty `STEAM_DYLD_INSERT_LIBRARIES`, still have to match.
    private static let userTunableLaunchKeys: Set<String> = [
        "WINEMSYNC",
        "NOTPROTON_RETINA",
        "NOTPROTON_ENV_WINEDEBUG",
        "NOTPROTON_ENV_JSC_useJIT",
        "NOTPROTON_ROSETTA_TRAP_BOOST",
    ]

    private static func launchToken(
        _ required: String,
        isSatisfiedBy existing: [String],
        appId: UInt32,
        legacyHookInstalled: Bool
    ) -> Bool {
        if existing.contains(required) { return true }
        // A tunable key the user has set themselves, to whatever value.
        if let equals = required.firstIndex(of: "="),
           userTunableLaunchKeys.contains(String(required[..<equals])) {
            let keyAndEquals = String(required[...equals])
            if existing.contains(where: { $0.hasPrefix(keyAndEquals) }) { return true }
        }
        // Accept either "" or '' quoting for empty-string tokens such as STEAM_DYLD_INSERT_LIBRARIES="".
        if required.hasSuffix("=\"\"") {
            let keyAndEquals = String(required.dropLast(2))
            if existing.contains(keyAndEquals + "''") { return true }
        }
        // Either engine token is met by any activation of a hook that is really there to load.
        if required == athenaHookActivationToken || required == legacyHookActivationToken {
            return existing.contains {
                activatesRuntimeHook($0, appId: appId, legacyHookInstalled: legacyHookInstalled)
            }
        }
        return false
    }

    /// Whether `token` makes NotProton load the Athena runtime hook, or the legacy MacGameFix one,
    /// for `appId`. NotProton switches a plugin on by the variable named after its own section, so
    /// the MacGameFix token loads a hook only where MacGameFix's engine is installed.
    private static func activatesRuntimeHook(_ token: String, appId: UInt32, legacyHookInstalled: Bool) -> Bool {
        if token == athenaHookActivationToken
            || token == "\(AthenaHookManager.profileConfToken(for: appId))=1" {
            return true
        }
        if token == legacyHookActivationToken {
            return legacyHookInstalled
        }
        return token.hasPrefix("NOTPROTON_PLUGIN_LIBS=")
            && (token.contains(AthenaHookManager.dylibName) || token.contains(AthenaHookManager.legacyDylibName))
    }

    // MARK: - Legacy Steam Launch Options Inspection & Migration

    /// Scans Steam `userdata/*/config/localconfig.vdf` for legacy in-process env vars in `LaunchOptions`
    /// that can be cleanly migrated into Athena's `.env` profile.
    public func inspectLaunchOptions(for appId: UInt32) -> LaunchOptionsInspection? {
        for url in localConfigFiles() {
            guard let text = readText(at: url),
                  let appRange = Self.findAppBlockBodyRange(appId: appId, in: text),
                  let raw = Self.extractKeyValue(key: Self.launchOptionsKey, in: String(text[appRange])),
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

        // Ensure any required activation token (e.g. NOTPROTON_ATHENA_2537590=1) is present before %command%.
        var finalLaunchOptions = inspection.keptLaunchOptions
        let existingTokens = Self.tokenizeShellLine(finalLaunchOptions)
        let missingTokens = requiredTokens.filter { !$0.isEmpty && !existingTokens.contains($0) }
        if !missingTokens.isEmpty {
            finalLaunchOptions = Self.insertingLaunchTokens(missingTokens, beforeCommandIn: existingTokens)
        }

        // 1. Validate & build the updated `localconfig.vdf` BEFORE saving `.env` so a VDF error never leaves partial state.
        guard let text = readText(at: inspection.localConfigURL),
              let appRange = Self.findAppBlockBodyRange(appId: appId, in: text),
              let updated = Self.replaceKeyValue(
                key: Self.launchOptionsKey,
                newValue: finalLaunchOptions,
                within: appRange,
                of: text
              ) else {
            throw SteamConfigError.appEntryNotFound(appId)
        }

        // 2. Merge extracted env vars into Athena's `.env` profile (preserving any existing values).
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

        try writeKeepingFirstBackup(updated, to: inspection.localConfigURL)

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
        let sorted = users
            .map { $0.appendingPathComponent("config/localconfig.vdf") }
            .filter { fs.fileExists(at: $0) }
            .sorted { $0.path < $1.path }
        guard sorted.count > 1, let recentId = mostRecentAccountId() else {
            return sorted
        }
        // Prefer the signed-in / most-recent Steam account when multiple userdata profiles exist.
        return sorted.sorted { lhs, rhs in
            let lhsIsRecent = lhs.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == recentId
            let rhsIsRecent = rhs.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == recentId
            if lhsIsRecent != rhsIsRecent { return lhsIsRecent }
            return lhs.path < rhs.path
        }
    }

    private func readText(at url: URL) -> String? {
        guard let data = try? fs.readData(at: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Saves `text` to `url` atomically, first keeping the file Steam wrote as `<name>.athena-backup`
    /// unless an earlier write already did.
    private func writeKeepingFirstBackup(_ text: String, to url: URL) throws {
        let backupURL = URL(fileURLWithPath: url.path + ".athena-backup")
        if !fs.fileExists(at: backupURL) {
            try fs.copyItem(from: url, to: backupURL)
        }
        try fs.writeDataAtomically(Data(text.utf8), to: url)
    }

    /// Simple glob matching supporting `*` wildcards (case-insensitive).
    public static func matchesPattern(_ value: String, pattern: String) -> Bool {
        let alternatives = pattern
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !alternatives.isEmpty else { return false }
        return alternatives.contains { alt in
            let escaped = NSRegularExpression.escapedPattern(for: alt)
                .replacingOccurrences(of: "\\*", with: ".*")
            let regex = try? NSRegularExpression(pattern: "^\(escaped)$", options: [.caseInsensitive])
            let range = NSRange(value.startIndex..<value.endIndex, in: value)
            return regex?.firstMatch(in: value, options: [], range: range) != nil
        }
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
        guard raw.count >= 2 else { return raw }
        if raw.hasPrefix("'") && raw.hasSuffix("'") {
            // Single-quoted shell strings are literal (no backslash unescaping).
            return String(raw.dropFirst().dropLast())
        }
        if raw.hasPrefix("\"") && raw.hasSuffix("\"") {
            let inner = raw.dropFirst().dropLast()
            var result = ""
            var escaped = false
            for ch in inner {
                if escaped {
                    if ch == "\"" || ch == "\\" {
                        result.append(ch)
                    } else {
                        result.append("\\")
                        result.append(ch)
                    }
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

    /// Locates the `"<appId>" { ... }` block inside Steam's `apps` section of `localconfig.vdf`.
    /// Prefers the strict `UserLocalConfigStore/Software/Valve/Steam/apps` path (handling both
    /// `apps` and `Apps`), falling back to a direct `"apps"` block for minimal VDF fragments, and
    /// never matching unrelated top-level blocks such as `Cloud` or `ShaderCache`.
    static func findAppBlockBodyRange(appId: UInt32, in text: String) -> Range<String.Index>? {
        if let appsRange = findAppsBlockBodyRange(in: text) {
            return findChildBlockBodyRange(named: String(appId), in: appsRange, of: text)
        }
        if let appsRange = findBlockBodyRange(named: "apps", in: text)
            ?? findBlockBodyRange(named: "Apps", in: text) {
            return findChildBlockBodyRange(named: String(appId), in: appsRange, of: text)
        }
        return nil
    }

    /// The blocks that are direct children of the block body `range`, in file order. Values and
    /// nested blocks are skipped whole, so a key of the same name deeper down is never mistaken
    /// for a child.
    static func childBlocks(
        in range: Range<String.Index>,
        of text: String
    ) -> [(key: String, body: Range<String.Index>)] {
        var blocks: [(key: String, body: Range<String.Index>)] = []
        var pendingKey: String?
        var idx = range.lowerBound
        while idx < range.upperBound {
            let ch = text[idx]
            if ch == "\"" {
                // A quoted string: a key when nothing is pending, otherwise that key's value.
                var scan = text.index(after: idx)
                var escaped = false
                while scan < range.upperBound {
                    let inner = text[scan]
                    if escaped {
                        escaped = false
                    } else if inner == "\\" {
                        escaped = true
                    } else if inner == "\"" {
                        break
                    }
                    scan = text.index(after: scan)
                }
                guard scan < range.upperBound else { return blocks }
                pendingKey = pendingKey == nil ? unescapeVDF(String(text[text.index(after: idx)..<scan])) : nil
                idx = text.index(after: scan)
            } else if ch == "{" {
                guard let close = findMatchingCloseBrace(openBraceIndex: idx, in: text), close <= range.upperBound else {
                    return blocks
                }
                if let key = pendingKey {
                    blocks.append((key, text.index(after: idx)..<close))
                }
                pendingKey = nil
                idx = text.index(after: close)
            } else {
                idx = text.index(after: idx)
            }
        }
        return blocks
    }

    /// The body of the block `key` that is a direct child of the block body `range`. Keys are
    /// compared without regard to case, since Steam has written both `apps` and `Apps`.
    static func findChildBlockBodyRange(
        named key: String,
        in range: Range<String.Index>,
        of text: String
    ) -> Range<String.Index>? {
        childBlocks(in: range, of: text).first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.body
    }

    /// The body of `UserLocalConfigStore/Software/Valve/Steam/apps`, where Steam keeps each game's
    /// `LaunchOptions`. Walks the exact path, so a new entry is never added to some other block
    /// that happens to be called `apps`.
    static func findAppsBlockBodyRange(in text: String) -> Range<String.Index>? {
        var range = text.startIndex..<text.endIndex
        for key in ["UserLocalConfigStore", "Software", "Valve", "Steam", "apps"] {
            guard let child = findChildBlockBodyRange(named: key, in: range, of: text) else { return nil }
            range = child
        }
        return range
    }

    /// Adds a `"<appId>"` block holding only `LaunchOptions` as the last entry of the `apps` body
    /// at `range`, indented the way Steam writes it.
    static func insertingAppBlock(
        appId: UInt32,
        launchOptions: String,
        intoAppsBody range: Range<String.Index>,
        of text: String
    ) -> String {
        let indent = String(appBlockKeyIndent.dropLast())
        let block = """
        \(indent)"\(appId)"
        \(indent){
        \(appBlockKeyIndent)"\(launchOptionsKey)"\t\t"\(escapeVDF(launchOptions))"
        \(indent)}

        """
        // Insert at the start of the line that holds the section's closing brace.
        var insertionPoint = range.upperBound
        while insertionPoint > range.lowerBound {
            let previous = text.index(before: insertionPoint)
            guard text[previous] == "\t" || text[previous] == " " else { break }
            insertionPoint = previous
        }
        let needsLeadingNewline = !text[..<insertionPoint].hasSuffix("\n")
        var copy = text
        copy.insert(contentsOf: (needsLeadingNewline ? "\n" : "") + block, at: insertionPoint)
        return copy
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

    /// Finds the inner range of the quoted value belonging to top-level `key` inside a VDF block
    /// body, skipping nested `{ ... }` sub-blocks and never mistaking a value for a key.
    private static func findQuotedValueRange(forKey key: String, in text: String) -> Range<String.Index>? {
        var pendingKey: String?
        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            if ch == "\"" {
                let contentStart = text.index(after: idx)
                var scan = contentStart
                var escaped = false
                while scan < text.endIndex {
                    let inner = text[scan]
                    if escaped {
                        escaped = false
                    } else if inner == "\\" {
                        escaped = true
                    } else if inner == "\"" {
                        break
                    }
                    scan = text.index(after: scan)
                }
                guard scan < text.endIndex else { return nil }
                if let currentKey = pendingKey {
                    if currentKey == key {
                        return contentStart..<scan
                    }
                    pendingKey = nil
                } else {
                    pendingKey = unescapeVDF(String(text[contentStart..<scan]))
                }
                idx = text.index(after: scan)
            } else if ch == "{" {
                guard let close = findMatchingCloseBrace(openBraceIndex: idx, in: text) else {
                    return nil
                }
                pendingKey = nil
                idx = text.index(after: close)
            } else {
                idx = text.index(after: idx)
            }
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

    /// Replaces `key`'s value inside the block body at `range`, or appends the key to that block
    /// when it has none.
    private static func upsertKeyValue(
        key: String,
        newValue: String,
        within range: Range<String.Index>,
        of text: String
    ) -> String {
        if let replaced = replaceKeyValue(key: key, newValue: newValue, within: range, of: text) {
            return replaced
        }
        var copy = text
        let insertionPoint = lineStartBeforeClosingBrace(of: range, in: copy)
        let needsLeadingNewline = !copy[..<insertionPoint].hasSuffix("\n")
        let line = "\(needsLeadingNewline ? "\n" : "")\(appBlockKeyIndent)\"\(key)\"\t\t\"\(escapeVDF(newValue))\"\n"
        copy.insert(contentsOf: line, at: insertionPoint)
        return copy
    }

    /// Walks backward from `range.upperBound` past any horizontal indentation preceding the closing `}`.
    private static func lineStartBeforeClosingBrace(
        of range: Range<String.Index>,
        in text: String
    ) -> String.Index {
        var insertionPoint = range.upperBound
        while insertionPoint > range.lowerBound {
            let previous = text.index(before: insertionPoint)
            guard text[previous] == "\t" || text[previous] == " " else { break }
            insertionPoint = previous
        }
        return insertionPoint
    }

    /// Indentation of a key inside `UserLocalConfigStore/Software/Valve/Steam/apps/<appId>`.
    private static let appBlockKeyIndent = String(repeating: "\t", count: 6)

    private static func upsertCompatToolEntry(
        in text: String,
        mappingBodyRange: Range<String.Index>,
        appId: UInt32,
        toolName: String
    ) throws -> String {
        if let absRange = findChildBlockBodyRange(named: String(appId), in: mappingBodyRange, of: text),
           let replaced = replaceKeyValue(key: "name", newValue: toolName, within: absRange, of: text) {
            return replaced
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
        let insertionPoint = lineStartBeforeClosingBrace(of: mappingBodyRange, in: copy)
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
                switch ch {
                case "n": result.append("\n")
                case "r": result.append("\r")
                case "t": result.append("\t")
                default: result.append(ch)
                }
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
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
    }
}
