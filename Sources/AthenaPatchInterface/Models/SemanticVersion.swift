// AthenaPatchInterface -- Lightweight semantic version parser and comparator.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Parsed semantic version (`MAJOR.MINOR.PATCH` with optional `-prerelease` suffix).
/// Leading `v`/`V` and build metadata (`+...`) are ignored when comparing precedence.
public struct SemanticVersion: Comparable, Equatable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?

    public var description: String {
        let core = "\(major).\(minor).\(patch)"
        return prerelease.map { "\(core)-\($0)" } ?? core
    }

    public init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    public init?(_ raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else { return nil }

        // Strip SemVer build metadata (+...)
        let withoutBuild = trimmed.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let parts = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let coreParts = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(coreParts.count),
              let maj = Int(coreParts[0]), maj >= 0,
              let min = Int(coreParts[1]), min >= 0 else {
            return nil
        }
        let pat: Int
        if coreParts.count == 3 {
            guard let parsedPatch = Int(coreParts[2]), parsedPatch >= 0 else { return nil }
            pat = parsedPatch
        } else {
            pat = 0
        }
        let pre: String? = parts.count > 1 && !parts[1].isEmpty ? String(parts[1]) : nil
        self.init(major: maj, minor: min, patch: pat, prerelease: pre)
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (.some, nil):
            // A prerelease has lower precedence than the corresponding stable release.
            return true
        case (nil, .some):
            return false
        case (.some(let l), .some(let r)):
            return comparePrerelease(l, r) < 0
        }
    }

    /// Returns `true` when `candidate` parses as strictly newer than `current`.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let c = SemanticVersion(candidate), let cur = SemanticVersion(current) else {
            return false
        }
        return cur < c
    }

    private static func comparePrerelease(_ lhs: String, _ rhs: String) -> Int {
        let lIds = lhs.split(separator: ".")
        let rIds = rhs.split(separator: ".")
        for (l, r) in zip(lIds, rIds) {
            if l == r { continue }
            let lNum = Int(l)
            let rNum = Int(r)
            switch (lNum, rNum) {
            case (.some(let a), .some(let b)):
                return a < b ? -1 : 1
            case (.some, nil):
                return -1
            case (nil, .some):
                return 1
            case (nil, nil):
                return l < r ? -1 : 1
            }
        }
        if lIds.count != rIds.count {
            return lIds.count < rIds.count ? -1 : 1
        }
        return 0
    }
}
