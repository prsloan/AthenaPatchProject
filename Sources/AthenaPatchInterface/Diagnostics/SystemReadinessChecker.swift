// AthenaPatchInterface -- Host environment readiness checker (CrossOver, NotProton, engine hook version).
// Strictly checks global host prerequisites; per-game payload checks live in game detail context.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct ReadinessCheck: Identifiable, Equatable, Sendable, Codable {
    public enum Severity: String, Equatable, Sendable, Codable {
        case ok
        case warning
        case missing
    }

    public let id: String
    public let title: String
    public let severity: Severity
    public let versionSummary: String?
    public let detail: String

    public var isHealthy: Bool { severity == .ok }

    public init(
        id: String,
        title: String,
        severity: Severity,
        versionSummary: String? = nil,
        detail: String
    ) {
        self.id = id
        self.title = title
        self.severity = severity
        self.versionSummary = versionSummary
        self.detail = detail
    }
}

public struct SystemReadinessChecker: Sendable {
    private let fs: FileSystemReading
    private let home: URL
    private let runtimeBuildDirectory: URL?

    public init(
        fs: FileSystemReading = LocalFileSystem(),
        home: URL = AthenaIdentity.homeDirectory(),
        runtimeBuildDirectory: URL? = nil
    ) {
        self.fs = fs
        self.home = home
        self.runtimeBuildDirectory = runtimeBuildDirectory
    }

    public func runChecks() -> [ReadinessCheck] {
        var checks: [ReadinessCheck] = []

        // 1. CrossOver app bundles & NotProton managed runners
        let crossoverApps = discoverCrossOverApps()
        let notProtonDir = home.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        let runnersDir = notProtonDir.appendingPathComponent("runners", isDirectory: true)
        let runners = discoverNotProtonRunners(in: runnersDir)

        if !crossoverApps.isEmpty || !runners.isEmpty {
            let parts = crossoverApps + runners.map { "NotProton runner: \($0)" }
            checks.append(ReadinessCheck(
                id: "crossover",
                title: "CrossOver / Wine Runners",
                severity: .ok,
                versionSummary: parts.first,
                detail: parts.joined(separator: " · ")
            ))
        } else {
            checks.append(ReadinessCheck(
                id: "crossover",
                title: "CrossOver / Wine Runners",
                severity: .missing,
                versionSummary: "Not found",
                detail: "Install CrossOver (or CrossOver Preview) and configure a NotProton runner."
            ))
        }

        // 2. NotProton core & plugin host
        let pluginHost = notProtonDir.appendingPathComponent("plugin-host.dylib")
        let npPresent = fs.directoryExists(at: notProtonDir) && fs.fileExists(at: pluginHost)
        let dylibVer = readTrimmedText(at: notProtonDir.appendingPathComponent("dylib.version"))
        checks.append(ReadinessCheck(
            id: "notproton",
            title: "NotProton Plugin Host",
            severity: npPresent ? .ok : .missing,
            versionSummary: dylibVer.map { "v\($0)" },
            detail: npPresent ? pluginHost.path : "Missing \(pluginHost.path)"
        ))

        // 3. Athena Runtime Engine Hook (mgf-engine.dylib) + up-to-date hash check vs local build
        let installedHook = notProtonDir.appendingPathComponent("plugins/mgf-engine.dylib")
        let hookInstalled = fs.fileExists(at: installedHook)
        if !hookInstalled {
            checks.append(ReadinessCheck(
                id: "engine-hook",
                title: "Athena Runtime Profile Hook",
                severity: .missing,
                versionSummary: "Not installed",
                detail: "Expected at \(installedHook.path)"
            ))
        } else if let buildDir = runtimeBuildDirectory {
            let builtHook = buildDir.appendingPathComponent("mgf-engine.dylib")
            if fs.fileExists(at: builtHook),
               let builtHash = try? fs.sha256Hex(at: builtHook),
               let installedHash = try? fs.sha256Hex(at: installedHook) {
                if builtHash == installedHash {
                    checks.append(ReadinessCheck(
                        id: "engine-hook",
                        title: "Athena Runtime Profile Hook",
                        severity: .ok,
                        versionSummary: "Up to date",
                        detail: "Installed hook matches local build (\(installedHash.prefix(8)))"
                    ))
                } else {
                    checks.append(ReadinessCheck(
                        id: "engine-hook",
                        title: "Athena Runtime Profile Hook",
                        severity: .warning,
                        versionSummary: "Update available",
                        detail: "Installed \(installedHash.prefix(8)) differs from built \(builtHash.prefix(8))"
                    ))
                }
            } else {
                checks.append(ReadinessCheck(
                    id: "engine-hook",
                    title: "Athena Runtime Profile Hook",
                    severity: .ok,
                    versionSummary: "Installed",
                    detail: installedHook.path
                ))
            }
        } else {
            checks.append(ReadinessCheck(
                id: "engine-hook",
                title: "Athena Runtime Profile Hook",
                severity: .ok,
                versionSummary: "Installed",
                detail: installedHook.path
            ))
        }

        // 4. NotProton plugin registration config
        let sharedConf = notProtonDir.appendingPathComponent("plugins/mgf-shared.conf")
        checks.append(ReadinessCheck(
            id: "plugin-conf",
            title: "NotProton Plugin Registration",
            severity: fs.fileExists(at: sharedConf) ? .ok : .missing,
            versionSummary: fs.fileExists(at: sharedConf) ? "Registered" : "Missing",
            detail: sharedConf.path
        ))

        // 5. AthenaPatch profiles directory
        let profilesDir = AthenaIdentity.profilesDirectory(home: home)
        let profilesExist = fs.directoryExists(at: profilesDir)
        checks.append(ReadinessCheck(
            id: "profiles-dir",
            title: "AthenaPatch Profiles Store",
            severity: profilesExist ? .ok : .warning,
            versionSummary: profilesExist ? "Ready" : "Will be created on first apply",
            detail: profilesDir.path
        ))

        return checks
    }

    private func discoverCrossOverApps() -> [String] {
        let roots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true),
        ]
        var found: [String] = []
        for dir in roots {
            guard fs.directoryExists(at: dir),
                  let items = try? fs.contentsOfDirectory(at: dir) else { continue }
            for app in items where app.pathExtension == "app" && app.lastPathComponent.lowercased().contains("crossover") {
                let plist = app.appendingPathComponent("Contents/Info.plist")
                let version = readBundleVersion(at: plist)
                let name = app.deletingPathExtension().lastPathComponent
                found.append(version.map { "\(name) \($0)" } ?? name)
            }
        }
        return found.sorted()
    }

    private func discoverNotProtonRunners(in dir: URL) -> [String] {
        guard fs.directoryExists(at: dir),
              let items = try? fs.contentsOfDirectory(at: dir) else { return [] }
        return items
            .filter { item in
                fs.directoryExists(at: item)
                    && fs.directoryExists(at: item.appendingPathComponent("CrossOver", isDirectory: true))
            }
            .map(\.lastPathComponent)
            .sorted()
    }

    private func readBundleVersion(at plistURL: URL) -> String? {
        guard let data = try? fs.readData(at: plistURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return dict["CFBundleShortVersionString"] as? String
    }

    private func readTrimmedText(at url: URL) -> String? {
        guard let data = try? fs.readData(at: url),
              let str = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
