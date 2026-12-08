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
    /// Adapter delegating to a legacy shell installer in `fixes/install-*.sh` until migrated.
    case legacyScript
    /// Managed exclusively via NotProton's plugin directory (no game-folder changes).
    case notProtonPlugin
}

/// A single file payload deployed by a declarative fix (e.g., a D3D12 or Steamworks proxy DLL).
public struct FilePayload: Codable, Equatable, Sendable {
    /// Source file path relative to the runtime build directory (e.g., `d3d12-fh6.dll`).
    public let source: String
    /// Destination path relative to the game's install folder (e.g., `d3d12.dll`).
    public let destination: String
    /// Optional relative path where the game's original DLL must be preserved so a PE export-forwarder
    /// proxy can chain calls to it (e.g., `Buckshot Roulette_windows/steam_api64_real.dll`).
    public let forwardOriginalTo: String?
    /// Set `true` when replacing a game-shipped stock file in place without forwarding (backed up as
    /// `<destination>.athena-original`). Leave `nil`/`false` for drop-in proxies (e.g., FH6 `d3d12.dll`)
    /// where the stock game ships no file at `destination`.
    public let backupOriginal: Bool?
    /// Optional expected SHA-256 hex digest for integrity verification.
    public let sha256: String?

    /// Whether the stock game ships an original file at `destination` that must be preserved on install.
    public var replacesStockFile: Bool {
        forwardOriginalTo != nil || (backupOriginal ?? false)
    }

    public init(
        source: String,
        destination: String,
        forwardOriginalTo: String? = nil,
        backupOriginal: Bool? = nil,
        sha256: String? = nil
    ) {
        self.source = source
        self.destination = destination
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
    /// Environment variables to merge into the recommended profile when matched.
    public let env: [String: String]

    public init(
        id: String,
        reason: String,
        chipFamilies: [HardwareProfile.ChipFamily]? = nil,
        minMacOSMajor: Int? = nil,
        maxLogicalCores: Int? = nil,
        env: [String: String]
    ) {
        self.id = id
        self.reason = reason
        self.chipFamilies = chipFamilies
        self.minMacOSMajor = minMacOSMajor
        self.maxLogicalCores = maxLogicalCores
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
    public let testedHardware: [String]
    public let strategy: FixStrategyKind
    /// Relative path to legacy installer script when `strategy == .legacyScript`.
    public let legacyInstaller: String?
    /// File payloads when `strategy == .declarative`.
    public let payloads: [FilePayload]
    /// Baseline runtime profile environment variables (loaded by `profile_loader.h` without Steam pasting).
    public let defaultEnv: [String: String]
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

    public init(
        id: String,
        title: String,
        steamAppId: UInt32?,
        executable: String,
        carrierDirectory: String? = nil,
        supportTier: SupportTier,
        graphicsBackend: String,
        summary: String,
        testedHardware: [String] = [],
        strategy: FixStrategyKind,
        legacyInstaller: String? = nil,
        payloads: [FilePayload] = [],
        defaultEnv: [String: String] = [:],
        hardwareRules: [HardwareProfileRule] = [],
        tips: [String] = [],
        credits: [CreditEntry] = [],
        crashEngine: String? = nil,
        crashReportSubpath: String? = nil,
        recommendedCompatTool: CompatToolRecommendation? = nil
    ) {
        self.id = id
        self.title = title
        self.steamAppId = steamAppId
        self.executable = executable
        self.carrierDirectory = carrierDirectory
        self.supportTier = supportTier
        self.graphicsBackend = graphicsBackend
        self.summary = summary
        self.testedHardware = testedHardware
        self.strategy = strategy
        self.legacyInstaller = legacyInstaller
        self.payloads = payloads
        self.defaultEnv = defaultEnv
        self.hardwareRules = hardwareRules
        self.tips = tips
        self.credits = credits
        self.crashEngine = crashEngine
        self.crashReportSubpath = crashReportSubpath
        self.recommendedCompatTool = recommendedCompatTool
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
        case .legacyScript:
            if (legacyInstaller ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append("legacyScript strategy requires legacyInstaller")
            }
        case .notProtonPlugin:
            break
        }

        for key in defaultEnv.keys where !GameProfile.isValidEnvKey(key) {
            issues.append("invalid defaultEnv key '\(key)'")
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
