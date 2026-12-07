// AthenaPatchInterface -- Per-game runtime profile (.env) model, serializer, and hardware preset resolver.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A resolved per-game runtime profile written to `profiles/<appId>.env` and read directly by
/// `runtime/common/profile_loader.h` inside `mgf-engine.dylib` before D3DMetal/Wine initializes,
/// removing the need to paste environment variables into Steam Launch Options.
public struct GameProfile: Equatable, Sendable {
    public let appId: UInt32
    public var values: [String: String]

    public init(appId: UInt32, values: [String: String] = [:]) {
        self.appId = appId
        self.values = values
    }

    /// Serializes to deterministic, sorted `KEY=VALUE` lines compatible with `profile_loader.h`.
    /// Values containing spaces, quotes, `#`, or backslashes are double-quoted with `\"` / `\\` escapes.
    public func serializeEnv(headerComment: String? = nil) -> String {
        var lines: [String] = []
        if let header = headerComment, !header.isEmpty {
            for line in header.split(separator: "\n", omittingEmptySubsequences: false) {
                lines.append("# \(line)")
            }
        }
        for key in values.keys.sorted() {
            guard Self.isValidEnvKey(key), let rawValue = values[key] else { continue }
            lines.append("\(key)=\(Self.encodeValue(rawValue))")
        }
        return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    }

    /// Parses a `.env` file produced by Athena Patch or edited by a user.
    public static func parseEnv(_ text: String, appId: UInt32) -> GameProfile {
        var dict: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard let eqIdx = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespaces)
            guard isValidEnvKey(key) else { continue }
            let rhs = String(trimmed[trimmed.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
            dict[key] = decodeValue(rhs)
        }
        return GameProfile(appId: appId, values: dict)
    }

    public static func isValidEnvKey(_ key: String) -> Bool {
        guard !key.isEmpty else { return false }
        for (idx, scalar) in key.unicodeScalars.enumerated() {
            let isLetter = (scalar >= "A" && scalar <= "Z") || (scalar >= "a" && scalar <= "z") || scalar == "_"
            let isDigit = scalar >= "0" && scalar <= "9"
            if idx == 0 {
                if !isLetter { return false }
            } else if !isLetter && !isDigit {
                return false
            }
        }
        return true
    }

    private static func encodeValue(_ value: String) -> String {
        let needsQuotes = value.isEmpty || value.contains(where: { ch in
            ch.isWhitespace || ch == "\"" || ch == "\\" || ch == "#" || ch == "'"
        })
        guard needsQuotes else { return value }
        var escaped = ""
        escaped.reserveCapacity(value.count + 2)
        escaped.append("\"")
        for ch in value {
            switch ch {
            case "\\": escaped.append("\\\\")
            case "\"": escaped.append("\\\"")
            case "\n": escaped.append("\\n")
            default: escaped.append(ch)
            }
        }
        escaped.append("\"")
        return escaped
    }

    private static func decodeValue(_ raw: String) -> String {
        if raw.count >= 2, raw.first == "\"", raw.last == "\"" {
            let inner = raw.dropFirst().dropLast()
            var out = ""
            out.reserveCapacity(inner.count)
            var escaping = false
            for ch in inner {
                if escaping {
                    switch ch {
                    case "n": out.append("\n")
                    case "\"": out.append("\"")
                    case "\\": out.append("\\")
                    default:
                        out.append("\\")
                        out.append(ch)
                    }
                    escaping = false
                } else if ch == "\\" {
                    escaping = true
                } else {
                    out.append(ch)
                }
            }
            if escaping { out.append("\\") }
            return out
        }
        // Strip inline `# comment` on unquoted values.
        if let hashIdx = raw.firstIndex(of: "#") {
            return raw[..<hashIdx].trimmingCharacters(in: .whitespaces)
        }
        return raw
    }
}

public struct ProfileResolution: Equatable, Sendable {
    public let profile: GameProfile
    public let appliedRuleIds: [String]

    public init(profile: GameProfile, appliedRuleIds: [String]) {
        self.profile = profile
        self.appliedRuleIds = appliedRuleIds
    }
}

/// Strategy protocol for resolving a game's hardware-tailored recommended runtime profile (DIP/OCP).
public protocol ProfileResolving: Sendable {
    func resolve(for manifest: GameManifest, hardware: HardwareProfile) -> ProfileResolution
}

/// Computes the hardware-aware recommended runtime profile for a game manifest.
public struct HardwarePresetResolver: ProfileResolving {
    public init() {}

    public typealias Resolution = ProfileResolution

    public func resolve(for manifest: GameManifest, hardware: HardwareProfile) -> ProfileResolution {
        var merged = manifest.defaultEnv
        var applied: [String] = []
        for rule in manifest.hardwareRules where rule.matches(hardware) {
            applied.append(rule.id)
            for (k, v) in rule.env {
                merged[k] = v
            }
        }
        let appId = manifest.steamAppId ?? 0
        return ProfileResolution(profile: GameProfile(appId: appId, values: merged), appliedRuleIds: applied)
    }
}
