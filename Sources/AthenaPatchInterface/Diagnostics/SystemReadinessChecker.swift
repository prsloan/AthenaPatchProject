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
    /// Optional external download/documentation URL surfaced as a guided onboarding button when missing.
    public let helpURL: String?

    public var isHealthy: Bool { severity == .ok }

    public init(
        id: String,
        title: String,
        severity: Severity,
        versionSummary: String? = nil,
        detail: String,
        helpURL: String? = nil
    ) {
        self.id = id
        self.title = title
        self.severity = severity
        self.versionSummary = versionSummary
        self.detail = detail
        self.helpURL = helpURL
    }
}

public struct SystemReadinessChecker: Sendable {
    private let fs: FileSystemReading
    private let home: URL
    private let runtimeBuildDirectory: URL?
    private let fallbackCacheDirectory: URL?
    private let appInspector: AppInstallationInspector

    public init(
        fs: FileSystemReading = LocalFileSystem(),
        home: URL = AthenaIdentity.homeDirectory(),
        runtimeBuildDirectory: URL? = nil,
        fallbackCacheDirectory: URL? = nil,
        appInspector: AppInstallationInspector? = nil
    ) {
        self.fs = fs
        self.home = home
        self.runtimeBuildDirectory = runtimeBuildDirectory
        self.fallbackCacheDirectory = fallbackCacheDirectory
        self.appInspector = appInspector ?? AppInstallationInspector(home: home, fs: fs)
    }

    public func runChecks() -> [ReadinessCheck] {
        var checks: [ReadinessCheck] = []

        // 1. CrossOver app bundles & NotProton managed runners
        let crossoverApps = discoverCrossOverApps()
        let notProtonDir = NotProtonRequirement.notProtonDirectory(home: home)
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
                detail: "Install CrossOver (or CrossOver Preview) and configure a NotProton runner.",
                helpURL: "https://www.codeweavers.com/crossover"
            ))
        }

        // 2. NotProton core & plugin host (requires NotProton 1.3.0+)
        checks.append(notProtonCheck(NotProtonRequirement.probe(home: home, fs: fs)))

        // 3. Athena Runtime Engine Hook (`athena-engine.dylib`, with graceful detection of legacy `mgf-engine.dylib`)
        let athenaHook = notProtonDir.appendingPathComponent("plugins/\(AthenaHookManager.dylibName)")
        let legacyHook = notProtonDir.appendingPathComponent("plugins/mgf-engine.dylib")
        let builtAthena = runtimeBuildDirectory?.appendingPathComponent(AthenaHookManager.dylibName)
        let cachedAthena = fallbackCacheDirectory?.appendingPathComponent(AthenaHookManager.dylibName)
        let builtLegacy = runtimeBuildDirectory?.appendingPathComponent("mgf-engine.dylib")
        let builtHook: URL? = {
            if let a = builtAthena, fs.fileExists(at: a) { return a }
            if let c = cachedAthena, fs.fileExists(at: c) { return c }
            if let l = builtLegacy, fs.fileExists(at: l) { return l }
            return nil
        }()

        if fs.fileExists(at: athenaHook) {
            if let builtHook,
               let builtHash = try? fs.sha256Hex(at: builtHook),
               let installedHash = try? fs.sha256Hex(at: athenaHook) {
                if builtHash == installedHash {
                    checks.append(ReadinessCheck(
                        id: "engine-hook",
                        title: "Athena Runtime Profile Hook",
                        severity: .ok,
                        versionSummary: "Up to date",
                        detail: "\(AthenaHookManager.dylibName) matches local build (\(installedHash.prefix(8)))"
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
                    detail: athenaHook.path
                ))
            }
        } else if fs.fileExists(at: legacyHook) {
            if let builtHook,
               let builtHash = try? fs.sha256Hex(at: builtHook),
               let installedHash = try? fs.sha256Hex(at: legacyHook),
               builtHash != installedHash {
                checks.append(ReadinessCheck(
                    id: "engine-hook",
                    title: "Athena Runtime Profile Hook",
                    severity: .warning,
                    versionSummary: "Update available",
                    detail: "Legacy mgf-engine.dylib (\(installedHash.prefix(8))) differs from built \(builtHash.prefix(8)) — install \(AthenaHookManager.dylibName) to upgrade."
                ))
            } else {
                checks.append(ReadinessCheck(
                    id: "engine-hook",
                    title: "Athena Runtime Profile Hook",
                    severity: .warning,
                    versionSummary: "Legacy hook active",
                    detail: "Using mgf-engine.dylib. Install the Athena hook to register the dedicated \(AthenaHookManager.dylibName)."
                ))
            }
        } else {
            checks.append(ReadinessCheck(
                id: "engine-hook",
                title: "Athena Runtime Profile Hook",
                severity: .missing,
                versionSummary: "Not installed",
                detail: "Install \(AthenaHookManager.dylibName) into NotProton plugins to enable live .env profiles."
            ))
        }

        // 4. NotProton plugin registration config (`athena.conf` or legacy `mgf-shared.conf`)
        let athenaConf = notProtonDir.appendingPathComponent("plugins/\(AthenaHookManager.confName)")
        let legacyConf = notProtonDir.appendingPathComponent("plugins/mgf-shared.conf")
        if fs.fileExists(at: athenaConf) {
            let confText = readTrimmedText(at: athenaConf)
            let expectedText = AthenaHookManager.renderPluginConf().trimmingCharacters(in: .whitespacesAndNewlines)
            let matches = confText == expectedText
            checks.append(ReadinessCheck(
                id: "plugin-conf",
                title: "NotProton Plugin Registration",
                severity: matches ? .ok : .warning,
                versionSummary: matches ? "Athena registered" : "Update available",
                detail: athenaConf.path
            ))
        } else if fs.fileExists(at: legacyConf) {
            checks.append(ReadinessCheck(
                id: "plugin-conf",
                title: "NotProton Plugin Registration",
                severity: .warning,
                versionSummary: "Legacy mgf-shared.conf",
                detail: "Install the Athena hook to register the dedicated \(AthenaHookManager.confName) across all NotProton runners."
            ))
        } else {
            checks.append(ReadinessCheck(
                id: "plugin-conf",
                title: "NotProton Plugin Registration",
                severity: .missing,
                versionSummary: "Missing",
                detail: athenaConf.path
            ))
        }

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

        // 6. Athena Patch Client installation hygiene (disk-vs-running version, DMG/translocation, duplicates)
        checks.append(appInstallationCheck(appInspector.inspect()))

        return checks
    }

    private func notProtonCheck(_ notProton: NotProtonInstallation) -> ReadinessCheck {
        let minimum = NotProtonRequirement.minimumVersion
        let severity: ReadinessCheck.Severity
        let summary: String
        let detail: String

        switch notProton.status {
        case .supported(let version):
            severity = .ok
            summary = "v\(version)"
            detail = notProton.directory.appendingPathComponent(NotProtonRequirement.pluginHostFileName).path
        case .unverified:
            // Allowed, because a NotProton built from source records no version; flagged, because
            // Athena cannot tell whether it has the 1.3.0 plugin fields.
            severity = .warning
            summary = "Version not verified (needs \(minimum)+)"
            detail = notProton.warningMessage ?? notProton.directory.path
        case .outdated(let installed):
            severity = .missing
            summary = "v\(installed) (requires \(minimum)+)"
            detail = notProton.failureMessage ?? notProton.directory.path
        case .pluginHostMissing(let version):
            severity = .missing
            summary = "v\(version), plugin host missing"
            detail = notProton.failureMessage ?? notProton.directory.path
        case .notInstalled:
            severity = .missing
            summary = "Not found"
            detail = "Install NotProton \(minimum) or newer so Athena Patch can load per-game .env profiles and Steam plugins automatically."
        }

        return ReadinessCheck(
            id: "notproton",
            title: "NotProton Plugin Host",
            severity: severity,
            versionSummary: summary,
            detail: detail,
            helpURL: severity == .ok ? nil : NotProtonRequirement.releasesURL
        )
    }

    private func appInstallationCheck(_ report: AppInstallationReport) -> ReadinessCheck {
        if report.needsRelaunchForDiskUpdate, let diskVer = report.diskVersionAtRunningBundle {
            return ReadinessCheck(
                id: "app-installation",
                title: AthenaIdentity.clientName,
                severity: .warning,
                versionSummary: "Relaunch for v\(diskVer)",
                detail: "v\(diskVer) is installed on disk at \(report.runningBundlePath ?? AppInstallationInspector.canonicalAppPath), but v\(report.runningVersion) is still running. Relaunch to finish updating."
            )
        }

        switch report.origin {
        case .diskImage:
            return ReadinessCheck(
                id: "app-installation",
                title: AthenaIdentity.clientName,
                severity: .warning,
                versionSummary: "Running from DMG",
                detail: "Move \(AppInstallationInspector.appBundleName) into /Applications, eject the disk image, and open it from /Applications."
            )
        case .translocated:
            return ReadinessCheck(
                id: "app-installation",
                title: AthenaIdentity.clientName,
                severity: .warning,
                versionSummary: "App Translocation",
                detail: "macOS is running the app from a temporary quarantine mount. Move \(AppInstallationInspector.appBundleName) into /Applications and reopen it."
            )
        case .otherLocation:
            return ReadinessCheck(
                id: "app-installation",
                title: AthenaIdentity.clientName,
                severity: .warning,
                versionSummary: "v\(report.runningVersion) (Non-standard folder)",
                detail: "Running from \(report.runningBundlePath ?? "an unexpected folder"). Move it into /Applications so updates keep one canonical copy."
            )
        case .homebrewCask, .directBundle, .devBuild:
            break
        }

        if !report.duplicateBundles.isEmpty {
            let extraList = report.duplicateBundles.map { bundle in
                let ver = bundle.version.map { " (v\($0))" } ?? ""
                return "\(bundle.path)\(ver)"
            }.joined(separator: ", ")
            return ReadinessCheck(
                id: "app-installation",
                title: AthenaIdentity.clientName,
                severity: .warning,
                versionSummary: "v\(report.runningVersion) · \(report.duplicateBundles.count) extra copy",
                detail: "Extra app copy detected: \(extraList). Remove extra copies or eject the installer DMG to avoid launching an older version."
            )
        }

        switch report.origin {
        case .homebrewCask:
            return ReadinessCheck(
                id: "app-installation",
                title: AthenaIdentity.clientName,
                severity: .ok,
                versionSummary: "v\(report.runningVersion) (Homebrew)",
                detail: report.runningBundlePath ?? AppInstallationInspector.canonicalAppPath
            )
        case .directBundle:
            return ReadinessCheck(
                id: "app-installation",
                title: AthenaIdentity.clientName,
                severity: .ok,
                versionSummary: "v\(report.runningVersion)",
                detail: report.runningBundlePath ?? AppInstallationInspector.canonicalAppPath
            )
        case .devBuild:
            return ReadinessCheck(
                id: "app-installation",
                title: AthenaIdentity.clientName,
                severity: .ok,
                versionSummary: "v\(report.runningVersion) (CLI / Dev)",
                detail: "Running outside a packaged .app bundle."
            )
        case .diskImage, .translocated, .otherLocation:
            // Handled above.
            return ReadinessCheck(
                id: "app-installation",
                title: AthenaIdentity.clientName,
                severity: .warning,
                versionSummary: "v\(report.runningVersion)",
                detail: report.runningBundlePath ?? AppInstallationInspector.canonicalAppPath
            )
        }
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
