// AthenaPatchInterface -- Declarative per-game manifest schema.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// How well a title has been validated on Apple Silicon.
public enum SupportTier: String, Codable, Equatable, Sendable, CaseIterable {
    case verified
    case playable
    case testing
    case experimental
}

/// How Athena Patch installs and manages fixes for a title.
public enum FixStrategyKind: String, Codable, Equatable, Sendable {
    /// Declarative manifest handled directly by Athena Patch Interface's native Swift InstallEngine.
    case declarative
    /// Per-game NotProton runner clone + Wine prefix binary stack (e.g., MSFS 2024 FEX ARM64EC stack).
    case runnerStack
    /// Adapter delegating to a legacy shell installer in `fixes/install-*.sh` until migrated.
    case legacyScript
    /// Managed exclusively via NotProton's plugin directory (no game-folder changes).
    case notProtonPlugin
}

/// Destination root for a deployed `FilePayload`.
public enum PayloadTargetScope: String, Codable, Equatable, Sendable {
    /// Relative to the Steam game's installation folder (default).
    case gameDirectory
    /// Relative to NotProton's per-game runner clone (`notproton/launchers/<appId>/runner/`).
    case notProtonRunner
    /// Relative to the game's Wine prefix `drive_c/` directory (`compatdata/<appId>/pfx/drive_c/`).
    case winePrefix
    /// Relative to NotProton's shared plugins directory (`Library/Application Support/notproton/plugins/`).
    case notProtonPlugin
}

/// A runner-build-specific payload overlay for a `.runnerStack` title (e.g., Wine/FEX binaries
/// built for CrossOver Preview `41303` vs `41428` vs CrossOver 27 Production), paired with the
/// build-independent graphics payloads in `GameManifest.payloads`.
public struct RunnerStackVariant: Codable, Equatable, Sendable {
    /// Glob/prefix pattern matched against the shared CrossOver runner folder name
    /// (e.g., `"crossover-27.0.0.41303-fex"` or `"crossover-27.0.*-fex"`).
    public let runnerPattern: String
    /// Human-friendly label shown in UI/CLI diagnostics (e.g., `"CrossOver Preview 41303 (FEX)"`).
    public let label: String
    /// Optional separate payload archive for this runner's Wine/FEX binaries
    /// (when `nil`, payloads are expected inside the manifest's primary `payloadArchive`).
    public let payloadArchive: String?
    /// Runner-build-specific payloads deployed alongside `GameManifest.payloads`.
    public let payloads: [FilePayload]

    public init(
        runnerPattern: String,
        label: String,
        payloadArchive: String? = nil,
        payloads: [FilePayload]
    ) {
        self.runnerPattern = runnerPattern
        self.label = label
        self.payloadArchive = payloadArchive
        self.payloads = payloads
    }

    /// Case-insensitive glob match (`*` wildcard) against a shared NotProton runner folder name.
    public func matches(runnerName: String) -> Bool {
        let pattern = runnerPattern.lowercased()
        let value = runnerName.lowercased()
        if !pattern.contains("*") {
            return value == pattern
        }
        let parts = pattern.split(separator: "*", omittingEmptySubsequences: false).map(String.init)
        var searchStart = value.startIndex
        for (idx, part) in parts.enumerated() {
            if part.isEmpty { continue }
            if idx == 0 {
                guard value.hasPrefix(part) else { return false }
                searchStart = value.index(value.startIndex, offsetBy: part.count)
            } else if idx == parts.count - 1 {
                guard value[searchStart...].hasSuffix(part) else { return false }
            } else {
                guard let range = value.range(of: part, range: searchStart..<value.endIndex) else {
                    return false
                }
                searchStart = range.upperBound
            }
        }
        return true
    }
}

/// Resolution result for a `.runnerStack` title's active shared CrossOver runner.
public enum RunnerPayloadResolution: Equatable, Sendable {
    /// Active runner matches a declared variant (or the manifest uses legacy single-runner payloads).
    case supported(variant: RunnerStackVariant?, payloads: [FilePayload])
    /// Active runner does not match any declared `runnerVariants` entry; refuse to mix Wine ABIs.
    case unsupported(activeRunnerName: String, supportedLabels: [String])
}

/// Optional configuration for `.runnerStack` titles (APFS materialization, MoltenVK cache preservation,
/// runner-keyed Wine/FEX variants, process guard).
public struct RunnerStackConfig: Codable, Equatable, Sendable {
    /// Runner subdirectories that NotProton symlinks to the shared runner and must be materialized
    /// via APFS clone before deploying payloads into them (e.g., `["lib/aarch64"]`).
    public let materializePaths: [String]
    /// MoltenVK pipeline cache format tag (e.g., `"hb5"`) preserved across stack switches.
    public let moltenVKCacheFormat: String?
    /// Subpath under `DARWIN_USER_CACHE_DIR` holding MoltenVK pipeline caches (e.g., `"highball/FlightSimulator2024.exe"`).
    public let moltenVKCacheSubpath: String?
    /// Optional regex/substring matched via `pgrep -f` to refuse modifying files while the game runs.
    public let runningProcessPattern: String?
    /// Optional per-runner Wine/FEX payload overlays paired with the build-independent `GameManifest.payloads`.
    /// When present, `RunnerStackStrategy` requires the active runner to match one variant before installing.
    public let runnerVariants: [RunnerStackVariant]?

    public init(
        materializePaths: [String] = [],
        moltenVKCacheFormat: String? = nil,
        moltenVKCacheSubpath: String? = nil,
        runningProcessPattern: String? = nil,
        runnerVariants: [RunnerStackVariant]? = nil
    ) {
        self.materializePaths = materializePaths
        self.moltenVKCacheFormat = moltenVKCacheFormat
        self.moltenVKCacheSubpath = moltenVKCacheSubpath
        self.runningProcessPattern = runningProcessPattern
        self.runnerVariants = runnerVariants
    }
}

/// Configuration for a declarative NotProton `.conf` plugin (`strategy == .notProtonPlugin`).
/// Installs a self-contained `.conf` file into `~/Library/Application Support/notproton/plugins/`
/// (for example, in-memory `patch =` rules executed by NotProton's `plugin-host.dylib`) without
/// modifying any files inside the Steam game directory.
public struct NotProtonPluginConfig: Codable, Equatable, Sendable {
    /// Filename written inside NotProton's `plugins/` folder (e.g., `"athena-4150720.conf"`).
    public let fileName: String
    /// NotProton plugin section identifier and launch-option switch token (e.g., `"NOTPROTON_ATHENA_4150720"`).
    public let pluginId: String
    /// Human-readable label shown in Steam's NotProton Compatibility page.
    public let label: String
    /// Group path shown in Steam's NotProton Compatibility page (e.g., `"Athena Patch / Game Fixes"`).
    public let group: String
    /// Plain-English description shown under the toggle in NotProton.
    public let description: String
    /// Optional short problem statement emitted as `needed_for = <appId> <sentence>`.
    public let neededFor: String?
    /// Optional short improvement statement emitted as `improves = <appId> <sentence>`.
    public let improves: String?
    /// Optional `tools = ...` glob patterns (empty means all NotProton runners).
    public let tools: [String]
    /// When `true` (the default) and `manifest.steamAppId != nil`, emits `apps = <steamAppId>`.
    public let scopeToAppId: Bool?
    /// In-memory module byte-patch rules (`patch = <module>/<arch>: <pattern>`).
    public let patches: [String]
    /// Optional `overrides = ...` line (Wine DLL overrides applied before Wine starts).
    public let overrides: String?
    /// Optional `env = KEY=VALUE` lines exported before Wine starts.
    public let env: [String: String]
    /// When `true`, also sets `inject = 1` with `athena-engine.dylib`.
    public let injectAthenaEngine: Bool?
    /// Optional Mach-O `.dylib` filename inside NotProton's `plugins/` folder to inject (`inject = 1` + `requires = ...`).
    /// Typically paired with a `FilePayload` using `targetScope == .notProtonPlugin`.
    public let injectDylib: String?

    /// The dylib this descriptor injects from NotProton's `plugins/` folder: `injectDylib`, or
    /// `athena-engine.dylib` when `injectAthenaEngine` is set. `nil` when it injects nothing.
    /// `GameManifest.validate()` rejects a descriptor that asks for both.
    public var injectedDylibName: String? {
        if let dylib = injectDylib, !dylib.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return dylib
        }
        return (injectAthenaEngine ?? false) ? AthenaHookManager.dylibName : nil
    }

    /// Whether `name` is a bare `.dylib` filename, with no directory part and no `..`, so it can
    /// only ever name a file directly inside NotProton's `plugins/` folder.
    public static func isPlainDylibFileName(_ name: String) -> Bool {
        name.hasSuffix(".dylib") && !name.contains("/") && !name.contains("..")
    }

    public init(
        fileName: String,
        pluginId: String,
        label: String,
        group: String = "Athena Patch / Game Fixes",
        description: String,
        neededFor: String? = nil,
        improves: String? = nil,
        tools: [String] = [],
        scopeToAppId: Bool? = true,
        patches: [String] = [],
        overrides: String? = nil,
        env: [String: String] = [:],
        injectAthenaEngine: Bool? = nil,
        injectDylib: String? = nil
    ) {
        self.fileName = fileName
        self.pluginId = pluginId
        self.label = label
        self.group = group
        self.description = description
        self.neededFor = neededFor
        self.improves = improves
        self.tools = tools
        self.scopeToAppId = scopeToAppId
        self.patches = patches
        self.overrides = overrides
        self.env = env
        self.injectAthenaEngine = injectAthenaEngine
        self.injectDylib = injectDylib
    }
}

/// A single file payload deployed by a declarative or runner-stack fix.
public struct FilePayload: Codable, Equatable, Sendable {
    /// Source file path relative to the runtime build directory (e.g., `d3d12-fh6.dll` or `msfs2024/ntdll.so`).
    public let source: String
    /// Destination path relative to `resolvedTargetScope` (e.g., `d3d12.dll` or `lib/aarch64/libMoltenVK.dylib`).
    public let destination: String
    /// Where `destination` is rooted (`nil` defaults to `.gameDirectory` for backwards compatibility).
    public let targetScope: PayloadTargetScope?
    /// Optional relative path where the game's original DLL must be preserved so a PE export-forwarder
    /// proxy can chain calls to it (e.g., `Buckshot Roulette_windows/steam_api64_real.dll`).
    public let forwardOriginalTo: String?
    /// Set `true` when replacing a game-shipped stock file in place without forwarding (backed up as
    /// `<destination>.athena-original`). Leave `nil`/`false` for drop-in proxies (e.g., FH6 `d3d12.dll`)
    /// where the stock game ships no file at `destination`.
    public let backupOriginal: Bool?
    /// Optional expected SHA-256 hex digest for integrity verification.
    public let sha256: String?

    /// Resolved target root (defaults to `.gameDirectory` when omitted in JSON).
    public var resolvedTargetScope: PayloadTargetScope {
        targetScope ?? .gameDirectory
    }

    /// Whether `hash` (a SHA-256 hex digest) is the one the manifest pins, ignoring letter case.
    /// A payload that pins nothing matches any hash.
    public func matchesPinnedChecksum(_ hash: String) -> Bool {
        guard let pinned = sha256 else { return true }
        return pinned.lowercased() == hash.lowercased()
    }

    /// Whether the stock game ships an original file at `destination` that must be preserved on install.
    public var replacesStockFile: Bool {
        forwardOriginalTo != nil || (backupOriginal ?? false) || resolvedTargetScope != .gameDirectory
    }

    public init(
        source: String,
        destination: String,
        targetScope: PayloadTargetScope? = nil,
        forwardOriginalTo: String? = nil,
        backupOriginal: Bool? = nil,
        sha256: String? = nil
    ) {
        self.source = source
        self.destination = destination
        self.targetScope = targetScope
        self.forwardOriginalTo = forwardOriginalTo
        self.backupOriginal = backupOriginal
        self.sha256 = sha256
    }
}

/// A conditional hardware rule that augments a game's recommended runtime profile.
public struct HardwareProfileRule: Codable, Equatable, Sendable {
    public let id: String
    public let reason: String
    /// Optional chip families this rule applies to (empty/nil = all chips).
    public let chipFamilies: [HardwareProfile.ChipFamily]?
    /// Optional minimum macOS major version (e.g., 27 for macOS 27 Metal quirks).
    public let minMacOSMajor: Int?
    /// Optional maximum logical core count (e.g., cap `WINENCPU` only on <= 12-core Macs).
    public let maxLogicalCores: Int?
    /// Optional minimum unified memory in GB (inclusive).
    public let minMemoryGB: Int?
    /// Optional maximum unified memory in GB (inclusive, e.g., cap MoltenVK heap budget on <= 24 GB Macs).
    public let maxMemoryGB: Int?
    /// Environment variables to merge into the recommended profile when matched.
    public let env: [String: String]

    public init(
        id: String,
        reason: String,
        chipFamilies: [HardwareProfile.ChipFamily]? = nil,
        minMacOSMajor: Int? = nil,
        maxLogicalCores: Int? = nil,
        minMemoryGB: Int? = nil,
        maxMemoryGB: Int? = nil,
        env: [String: String]
    ) {
        self.id = id
        self.reason = reason
        self.chipFamilies = chipFamilies
        self.minMacOSMajor = minMacOSMajor
        self.maxLogicalCores = maxLogicalCores
        self.minMemoryGB = minMemoryGB
        self.maxMemoryGB = maxMemoryGB
        self.env = env
    }

    public func matches(_ hardware: HardwareProfile) -> Bool {
        if let chips = chipFamilies, !chips.isEmpty, !chips.contains(hardware.chipFamily) {
            return false
        }
        if let minOS = minMacOSMajor, hardware.macOSMajor < minOS {
            return false
        }
        if let maxCores = maxLogicalCores, hardware.logicalCores > maxCores {
            return false
        }
        if let minMem = minMemoryGB, hardware.memoryGB < minMem {
            return false
        }
        if let maxMem = maxMemoryGB, hardware.memoryGB > maxMem {
            return false
        }
        return true
    }
}

/// Attribution entry for upstream researchers and contributors.
public struct CreditEntry: Codable, Equatable, Sendable {
    public let name: String
    public let url: String?
    public let note: String

    public init(name: String, url: String? = nil, note: String) {
        self.name = name
        self.url = url
        self.note = note
    }
}

/// Recommendation for which Steam/NotProton Compatibility Tool a game runs best under.
public struct CompatToolRecommendation: Codable, Equatable, Sendable {
    /// Glob/prefix pattern matched against folders in Steam's `compatibilitytools.d/`
    /// (e.g., `"notproton-fex-rosetta-*"` or `"notproton-26.*"`).
    public let pattern: String
    /// Human-friendly label shown in the client (e.g., `"NotProton CrossOver Preview (Rosetta)"`).
    public let label: String
    /// Plain-English explanation of why this compatibility tool is recommended.
    public let reason: String

    public init(pattern: String, label: String, reason: String) {
        self.pattern = pattern
        self.label = label
        self.reason = reason
    }
}

/// Single source of truth for a supported game, driving discovery, "Show unowned" catalog display,
/// Steam Store deep-links, recommended profile generation, and installation.
public struct GameManifest: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let steamAppId: UInt32?
    public let executable: String
    public let carrierDirectory: String?
    public let supportTier: SupportTier
    public let graphicsBackend: String
    public let summary: String
    /// Optional deep technical implementation notes rendered down in the Technical Details &
    /// Validated Hardware card instead of crowding the top Hero card.
    public let technicalSummary: String?
    public let testedHardware: [String]
    public let strategy: FixStrategyKind
    /// Relative path to legacy installer script when `strategy == .legacyScript`.
    public let legacyInstaller: String?
    /// File payloads when `strategy == .declarative`.
    public let payloads: [FilePayload]
    /// Baseline runtime profile environment variables (loaded by `profile_loader.h` without Steam pasting).
    public let defaultEnv: [String: String]
    /// Settings compiled into this game's patched binaries as their defaults (e.g. the MSFS 2024 runner
    /// stack's `d3d12core.dll` and `ntdll.so`). They are documentation and migration data, never
    /// exported: a saved profile value equal to one is redundant, so `applyRecommended` prunes it once
    /// the binaries that carry the default are installed. A different value in a profile is an override
    /// and is kept. A key may not also appear in `defaultEnv`.
    public let builtInEnv: [String: String]?
    /// Hardware-conditional profile additions evaluated at recommendation time.
    public let hardwareRules: [HardwareProfileRule]
    public let tips: [String]
    public let credits: [CreditEntry]
    /// Optional crash diagnostics engine identifier (e.g., `"ForzaTech"`), enabling a dynamic contextual widget in clients.
    public let crashEngine: String?
    /// Optional relative path inside a game's `compatdata/<appId>/pfx/` directory where crash reports are written.
    public let crashReportSubpath: String?
    /// Optional recommended Steam/NotProton Compatibility Tool for automatic configuration.
    public let recommendedCompatTool: CompatToolRecommendation?
    /// Optional release archive filename (e.g., `"msfs2024-fex-stack.tar.gz"`) bundling all payloads atomically.
    public let payloadArchive: String?
    /// Optional configuration when `strategy == .runnerStack`.
    public let runnerStack: RunnerStackConfig?
    /// Optional configuration when `strategy == .notProtonPlugin`.
    public let notProtonPlugin: NotProtonPluginConfig?
    /// Optional modular UI extension identifier (e.g., `"msfs-2024"`, `"forzatech"`) resolved via `GameDetailExtensionRegistry`.
    public let uiExtensionId: String?

    public init(
        id: String,
        title: String,
        steamAppId: UInt32?,
        executable: String,
        carrierDirectory: String? = nil,
        supportTier: SupportTier,
        graphicsBackend: String,
        summary: String,
        technicalSummary: String? = nil,
        testedHardware: [String] = [],
        strategy: FixStrategyKind,
        legacyInstaller: String? = nil,
        payloads: [FilePayload] = [],
        defaultEnv: [String: String] = [:],
        builtInEnv: [String: String]? = nil,
        hardwareRules: [HardwareProfileRule] = [],
        tips: [String] = [],
        credits: [CreditEntry] = [],
        crashEngine: String? = nil,
        crashReportSubpath: String? = nil,
        recommendedCompatTool: CompatToolRecommendation? = nil,
        payloadArchive: String? = nil,
        runnerStack: RunnerStackConfig? = nil,
        notProtonPlugin: NotProtonPluginConfig? = nil,
        uiExtensionId: String? = nil
    ) {
        self.id = id
        self.title = title
        self.steamAppId = steamAppId
        self.executable = executable
        self.carrierDirectory = carrierDirectory
        self.supportTier = supportTier
        self.graphicsBackend = graphicsBackend
        self.summary = summary
        self.technicalSummary = technicalSummary
        self.testedHardware = testedHardware
        self.strategy = strategy
        self.legacyInstaller = legacyInstaller
        self.payloads = payloads
        self.defaultEnv = defaultEnv
        self.builtInEnv = builtInEnv
        self.hardwareRules = hardwareRules
        self.tips = tips
        self.credits = credits
        self.crashEngine = crashEngine
        self.crashReportSubpath = crashReportSubpath
        self.recommendedCompatTool = recommendedCompatTool
        self.payloadArchive = payloadArchive
        self.runnerStack = runnerStack
        self.notProtonPlugin = notProtonPlugin
        self.uiExtensionId = uiExtensionId
    }

    /// Native Steam client deep-link for opening the game's store page directly.
    public var steamClientStoreURL: URL? {
        guard let appId = steamAppId else { return nil }
        return URL(string: "steam://store/\(appId)")
    }

    /// Web Steam Store URL fallback when Steam is not installed/running.
    public var steamWebStoreURL: URL? {
        guard let appId = steamAppId else { return nil }
        return URL(string: "https://store.steampowered.com/app/\(appId)/")
    }

    /// Enforces core invariants every supported game manifest must satisfy (Swift's value-type
    /// alternative to an abstract Game base class without requiring recompilation to add titles).
    /// All payloads declared by this manifest: common `payloads` plus every `runnerStack.runnerVariants`
    /// overlay (in declaration order).
    public var allPayloads: [FilePayload] {
        guard let variants = runnerStack?.runnerVariants, !variants.isEmpty else {
            return payloads
        }
        return payloads + variants.flatMap(\.payloads)
    }

    /// Resolves which payloads apply to `sharedRunnerName` (e.g., `"crossover-27.0.0.41303-fex"`).
    /// When `runnerStack.runnerVariants` is declared, an unmatched runner returns `.unsupported` so
    /// Athena Patch never overwrites an incompatible CrossOver build's Wine `ntdll`.
    public func runnerPayloads(forSharedRunnerName sharedRunnerName: String?) -> RunnerPayloadResolution {
        guard let variants = runnerStack?.runnerVariants, !variants.isEmpty else {
            return .supported(variant: nil, payloads: payloads)
        }
        guard let sharedRunnerName, !sharedRunnerName.isEmpty else {
            // Runner clone does not exist yet; report the primary/first variant for preview/readiness.
            return .supported(variant: variants.first, payloads: payloads + (variants.first?.payloads ?? []))
        }
        if let matched = variants.first(where: { $0.matches(runnerName: sharedRunnerName) }) {
            return .supported(variant: matched, payloads: payloads + matched.payloads)
        }
        return .unsupported(activeRunnerName: sharedRunnerName, supportedLabels: variants.map(\.label))
    }

    public func validate() throws {
        var issues: [String] = []
        let idValid = !id.isEmpty && id.unicodeScalars.allSatisfy { s in
            (s >= "a" && s <= "z") || (s >= "0" && s <= "9") || s == "-"
        }
        if !idValid { issues.append("id '\(id)' must match ^[a-z0-9-]+$") }
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { issues.append("title must not be empty") }
        if executable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { issues.append("executable must not be empty") }

        switch strategy {
        case .declarative:
            if payloads.isEmpty { issues.append("declarative strategy requires at least one payload") }
        case .runnerStack:
            if allPayloads.isEmpty { issues.append("runnerStack strategy requires at least one payload") }
            if steamAppId == nil { issues.append("runnerStack strategy requires a steamAppId") }
            if let variants = runnerStack?.runnerVariants {
                for (idx, variant) in variants.enumerated() {
                    if variant.runnerPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        issues.append("runnerVariants[\(idx)].runnerPattern must not be empty")
                    }
                    if variant.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        issues.append("runnerVariants[\(idx)].label must not be empty")
                    }
                }
            }
        case .legacyScript:
            if (legacyInstaller ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append("legacyScript strategy requires legacyInstaller")
            }
        case .notProtonPlugin:
            guard let plugin = notProtonPlugin else {
                issues.append("notProtonPlugin strategy requires a notProtonPlugin config block")
                break
            }
            if !plugin.fileName.hasSuffix(".conf") || plugin.fileName.contains("/") || plugin.fileName.contains("..") {
                issues.append("notProtonPlugin.fileName '\(plugin.fileName)' must be a plain .conf filename")
            }
            if !plugin.pluginId.hasPrefix("NOTPROTON_") || !GameProfile.isValidEnvKey(plugin.pluginId) {
                issues.append("notProtonPlugin.pluginId '\(plugin.pluginId)' must start with NOTPROTON_ and be a valid env key")
            }
            if plugin.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append("notProtonPlugin.label must not be empty")
            }
            if let dylib = plugin.injectDylib {
                if !NotProtonPluginConfig.isPlainDylibFileName(dylib) {
                    issues.append("notProtonPlugin.injectDylib '\(dylib)' must be a plain .dylib filename")
                }
                if plugin.injectAthenaEngine ?? false {
                    issues.append("notProtonPlugin must set only one of injectDylib or injectAthenaEngine")
                }
            }
            let hasEffect = !plugin.patches.isEmpty
                || !plugin.env.isEmpty
                || !(plugin.overrides ?? "").isEmpty
                || plugin.injectedDylibName != nil
            if !hasEffect {
                issues.append("notProtonPlugin must declare at least one patch, env, override, injectDylib, or injectAthenaEngine")
            }
            for key in plugin.env.keys where !GameProfile.isValidEnvKey(key) {
                issues.append("invalid env key '\(key)' in notProtonPlugin")
            }
        }

        for key in defaultEnv.keys where !GameProfile.isValidEnvKey(key) {
            issues.append("invalid defaultEnv key '\(key)'")
        }
        for key in (builtInEnv ?? [:]).keys.sorted() {
            if !GameProfile.isValidEnvKey(key) {
                issues.append("invalid builtInEnv key '\(key)'")
            }
            if defaultEnv[key] != nil {
                issues.append("'\(key)' is in both defaultEnv and builtInEnv")
            }
        }
        for rule in hardwareRules {
            for key in rule.env.keys where !GameProfile.isValidEnvKey(key) {
                issues.append("invalid env key '\(key)' in hardwareRule '\(rule.id)'")
            }
        }
        if !issues.isEmpty {
            throw ManifestValidationError(manifestId: id, issues: issues)
        }
    }
}

public struct ManifestValidationError: Error, Equatable, Sendable, LocalizedError {
    public let manifestId: String
    public let issues: [String]

    public var errorDescription: String? {
        "Invalid manifest '\(manifestId)': \(issues.joined(separator: "; "))"
    }
}
