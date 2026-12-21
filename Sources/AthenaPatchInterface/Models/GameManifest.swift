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
    /// Optional alternate `.env` overrides when the user selects D3DMetal 4 + MetalFX instead of the
    /// manifest's default backend. An empty string value removes that key from the expected profile.
    public let d3dMetalEnv: [String: String]?

    public init(
        materializePaths: [String] = [],
        moltenVKCacheFormat: String? = nil,
        moltenVKCacheSubpath: String? = nil,
        runningProcessPattern: String? = nil,
        runnerVariants: [RunnerStackVariant]? = nil,
        d3dMetalEnv: [String: String]? = nil
    ) {
        self.materializePaths = materializePaths
        self.moltenVKCacheFormat = moltenVKCacheFormat
        self.moltenVKCacheSubpath = moltenVKCacheSubpath
        self.runningProcessPattern = runningProcessPattern
        self.runnerVariants = runnerVariants
        self.d3dMetalEnv = d3dMetalEnv
    }

    /// Whether a profile's `values` select D3DMetal as the graphics backend.
    public static func selectsD3DMetal(_ values: [String: String]) -> Bool {
        values["CX_GRAPHICS_BACKEND"]?.lowercased() == "d3dmetal"
    }

    /// `values` with `d3dMetalEnv` laid over them: each of its keys set, or removed where its value
    /// is empty. `values` unchanged when the manifest declares no `d3dMetalEnv`.
    public func applyingD3DMetalEnv(to values: [String: String]) -> [String: String] {
        var result = values
        for (key, value) in d3dMetalEnv ?? [:] {
            if value.isEmpty {
                result.removeValue(forKey: key)
            } else {
                result[key] = value
            }
        }
        return result
    }
}

extension GameManifest {
    /// The standard `.env` values for the graphics backend a saved profile selects: `standard`
    /// itself, or with `runnerStack.d3dMetalEnv` laid over it once `saved` selects D3DMetal. So a
    /// backend switch reads as up to date, and patching adds no key that belongs to the other backend.
    public func standardProfileValues(_ standard: [String: String], forBackendOf saved: [String: String]?) -> [String: String] {
        guard let saved, RunnerStackConfig.selectsD3DMetal(saved), let runnerStack else { return standard }
        return runnerStack.applyingD3DMetalEnv(to: standard)
    }
}

/// Configuration for a declarative NotProton `.conf` plugin (`strategy == .notProtonPlugin`).
/// Installs a self-contained `.conf` file into `~/Library/Application Support/notproton/plugins/`
/// (for example, in-memory `patch =` rules executed by NotProton's `plugin-host.dylib`) without
/// modifying any files inside the Steam game directory.
/// A file that an older, game-folder version of a fix put into the game's folder, and how to tell
/// it from anything else at that path (the game's own file, another tool's, one the player put there).
public struct LegacyGameFile: Codable, Equatable, Sendable {
    /// Path relative to the game's installation folder.
    public let path: String
    /// Text that the legacy file contains and nothing else expected at `path` does, such as one of
    /// the old proxy's own log lines. A file without it is never changed or reported.
    public let marker: String

    /// Short enough markers would match files they were never meant for.
    public static let minimumMarkerLength = 16

    public init(path: String, marker: String) {
        self.path = path
        self.marker = marker
    }

    /// Whether `marker` is long enough to identify a file and is plain text that a compiler stores
    /// byte for byte.
    public static func isUsableMarker(_ marker: String) -> Bool {
        marker.utf8.count >= minimumMarkerLength && marker.utf8.allSatisfy { (0x20...0x7E).contains($0) }
    }

    /// Whether `contents` are those of the legacy file.
    public func identifies(_ contents: Data) -> Bool {
        contents.range(of: Data(marker.utf8)) != nil
    }
}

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
    /// Optional Windows PE `.dll` filename inside NotProton's `plugins/` folder to inject (`inject = 1` + `requires = ...`).
    /// NotProton (1.3.0 and later) loads the DLL into the game's process; nothing goes into the game folder.
    public let injectDll: String?
    /// Optional files an older, game-folder version of this fix left in the game folder, taken out
    /// on install when a title moves to a NotProton plugin. A file is touched only while it carries
    /// its `marker`; then its `.athena-original` backup is put back if there is one, and otherwise
    /// the file is removed.
    public let cleanupGameFiles: [LegacyGameFile]?

    /// The dylib this descriptor injects from NotProton's `plugins/` folder: `injectDylib`, or
    /// `athena-engine.dylib` when `injectAthenaEngine` is set. `nil` when it injects nothing
    /// (or injects a Windows `.dll` via `injectDll`).
    public var injectedDylibName: String? {
        if let dylib = injectDylib, !dylib.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return dylib
        }
        return (injectAthenaEngine ?? false) ? AthenaHookManager.dylibName : nil
    }

    /// The binary (Mach-O `.dylib` or Windows PE `.dll`) this descriptor injects from NotProton's
    /// `plugins/` folder: `injectDylib`, `injectDll`, or `athena-engine.dylib` when
    /// `injectAthenaEngine` is set. `nil` when it injects nothing.
    /// `GameManifest.validate()` rejects a descriptor that asks for more than one.
    public var injectedLibraryName: String? {
        if injectDylib?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true,
           let dll = injectDll, !dll.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return dll
        }
        return injectedDylibName
    }

    /// Whether `name` is a bare `.dylib` filename, with no directory part and no `..`, so it can
    /// only ever name a file directly inside NotProton's `plugins/` folder.
    public static func isPlainDylibFileName(_ name: String) -> Bool {
        name.hasSuffix(".dylib") && !name.contains("/") && !name.contains("..")
    }

    /// Whether `name` is a bare `.dll` filename, with no directory part and no `..`, so it can
    /// only ever name a file directly inside NotProton's `plugins/` folder.
    public static func isPlainDllFileName(_ name: String) -> Bool {
        name.hasSuffix(".dll") && !name.contains("/") && !name.contains("..")
    }

    /// Whether `path` is a safe relative file path inside a game's installation folder.
    public static func isSafeRelativeGameFile(_ path: String) -> Bool {
        !path.isEmpty
            && path.trimmingCharacters(in: .whitespacesAndNewlines) == path
            && !path.hasPrefix("/")
            && !path.contains("..")
            && !path.contains("\\")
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
        injectDylib: String? = nil,
        injectDll: String? = nil,
        cleanupGameFiles: [LegacyGameFile]? = nil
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
        self.injectDll = injectDll
        self.cleanupGameFiles = cleanupGameFiles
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
    /// Optional shared NotProton `.conf` plugins (e.g., `athena-pipeline-cache.conf`) installed
    /// alongside the game's primary fix and activated via their `pluginId=1` token in Launch Options.
    public let sharedPlugins: [NotProtonPluginConfig]?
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
        sharedPlugins: [NotProtonPluginConfig]? = nil,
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
        self.sharedPlugins = sharedPlugins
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
            Self.validatePluginConfig(plugin, prefix: "notProtonPlugin", issues: &issues)
        }

        let shared = sharedPlugins ?? []
        if !shared.isEmpty && strategy != .notProtonPlugin {
            // Only NotProtonPluginStrategy writes them; elsewhere their launch option would name a plugin nothing installed.
            issues.append("sharedPlugins requires the notProtonPlugin strategy")
        }
        for (index, plugin) in shared.enumerated() {
            Self.validatePluginConfig(plugin, prefix: "sharedPlugins[\(index)]", issues: &issues)
        }
        // Two descriptors with one file name overwrite each other (APFS ignores case), and NotProton
        // refuses a plugin id it has already read.
        var seenFileNames: Set<String> = [], seenPluginIds: Set<String> = []
        for plugin in [notProtonPlugin].compactMap({ $0 }) + shared {
            if !seenFileNames.insert(plugin.fileName.lowercased()).inserted {
                issues.append("plugin descriptor fileName '\(plugin.fileName)' is used more than once")
            }
            if !seenPluginIds.insert(plugin.pluginId).inserted {
                issues.append("pluginId '\(plugin.pluginId)' is used more than once")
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

    private static func validatePluginConfig(
        _ plugin: NotProtonPluginConfig,
        prefix: String,
        issues: inout [String]
    ) {
        if !plugin.fileName.hasSuffix(".conf") || plugin.fileName.contains("/") || plugin.fileName.contains("..") {
            issues.append("\(prefix).fileName '\(plugin.fileName)' must be a plain .conf filename")
        }
        if !plugin.pluginId.hasPrefix("NOTPROTON_") || !GameProfile.isValidEnvKey(plugin.pluginId) {
            issues.append("\(prefix).pluginId '\(plugin.pluginId)' must start with NOTPROTON_ and be a valid env key")
        }
        if plugin.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append("\(prefix).label must not be empty")
        }
        if let dylib = plugin.injectDylib {
            if !NotProtonPluginConfig.isPlainDylibFileName(dylib) {
                issues.append("\(prefix).injectDylib '\(dylib)' must be a plain .dylib filename")
            }
        }
        if let dll = plugin.injectDll {
            if !NotProtonPluginConfig.isPlainDllFileName(dll) {
                issues.append("\(prefix).injectDll '\(dll)' must be a plain .dll filename")
            }
        }
        let injectionKinds = (plugin.injectDylib != nil ? 1 : 0)
            + (plugin.injectDll != nil ? 1 : 0)
            + ((plugin.injectAthenaEngine ?? false) ? 1 : 0)
        if injectionKinds > 1 {
            if plugin.injectDll != nil {
                issues.append("\(prefix) must set only one of injectDll, injectDylib, or injectAthenaEngine")
            } else {
                issues.append("\(prefix) must set only one of injectDylib or injectAthenaEngine")
            }
        }
        for legacy in plugin.cleanupGameFiles ?? [] {
            if !NotProtonPluginConfig.isSafeRelativeGameFile(legacy.path) {
                issues.append("\(prefix).cleanupGameFiles path '\(legacy.path)' must be a relative path inside the game folder")
            }
            if !LegacyGameFile.isUsableMarker(legacy.marker) {
                issues.append("\(prefix).cleanupGameFiles marker for '\(legacy.path)' must be at least \(LegacyGameFile.minimumMarkerLength) printable ASCII characters")
            }
        }
        let hasEffect = !plugin.patches.isEmpty
            || !plugin.env.isEmpty
            || !(plugin.overrides ?? "").isEmpty
            || plugin.injectedLibraryName != nil
        if !hasEffect {
            issues.append("\(prefix) must declare at least one patch, env, override, injectDylib, injectDll, or injectAthenaEngine")
        }
        for key in plugin.env.keys where !GameProfile.isValidEnvKey(key) {
            issues.append("invalid env key '\(key)' in \(prefix)")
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
