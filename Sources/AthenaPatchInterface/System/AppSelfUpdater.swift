// AthenaPatchInterface -- Verified in-app self-updater and relaunch scheduler.
// Supports both Homebrew Cask installs (quit -> brew update/upgrade -> relaunch) and
// direct `.app` bundles (download zip -> SHA-256 -> ditto -> codesign/Info.plist verify -> atomic swap -> relaunch).
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Security

public protocol DetachedProcessLaunching: Sendable {
    func launchDetached(executable: String, arguments: [String]) throws
}

public struct SystemDetachedProcessLauncher: DetachedProcessLaunching {
    public init() {}

    public func launchDetached(executable: String, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}

public enum AppSelfUpdateMethod: String, Equatable, Sendable, Codable {
    case homebrewCask
    case directArchiveSwap
    case relaunchOnly
}

public struct AppSelfUpdatePlan: Equatable, Sendable {
    public let targetVersion: String
    public let method: AppSelfUpdateMethod
    public let appBundlePath: String
    public let helperScriptPath: String
    public let logFilePath: String
    public let summary: String

    public init(
        targetVersion: String,
        method: AppSelfUpdateMethod,
        appBundlePath: String,
        helperScriptPath: String,
        logFilePath: String,
        summary: String
    ) {
        self.targetVersion = targetVersion
        self.method = method
        self.appBundlePath = appBundlePath
        self.helperScriptPath = helperScriptPath
        self.logFilePath = logFilePath
        self.summary = summary
    }
}

/// Written before the update helper starts, so the next launch can tell whether the update took.
public struct AppSelfUpdateAttempt: Codable, Equatable, Sendable {
    public let targetVersion: String
    public let fromVersion: String
    public let method: AppSelfUpdateMethod
    public let startedAt: Date
    public let logFilePath: String

    public init(
        targetVersion: String,
        fromVersion: String,
        method: AppSelfUpdateMethod,
        startedAt: Date,
        logFilePath: String
    ) {
        self.targetVersion = targetVersion
        self.fromVersion = fromVersion
        self.method = method
        self.startedAt = startedAt
        self.logFilePath = logFilePath
    }
}

/// What became of the last in-app update, read once at the next launch.
public enum AppSelfUpdateOutcome: Equatable, Sendable {
    case succeeded(version: String)
    /// `reason` is a full sentence written for the end user.
    case failed(targetVersion: String, method: AppSelfUpdateMethod, reason: String, logFilePath: String)
}

/// One-line codes the helper scripts leave in `AppSelfUpdater.updateResultURL`.
enum AppSelfUpdateResultCode {
    static let ok = "ok"
    static let swapMoveAsideFailed = "swap-move-aside-failed"
    static let swapInstallFailed = "swap-install-failed"
    static let brewFailedPrefix = "brew-failed"
}

public enum AppSelfUpdateError: Error, Equatable, Sendable, LocalizedError {
    case unsupportedInstallOrigin(AppInstallOrigin, detail: String)
    case homebrewNotFound
    case destinationNotWritable(directory: String)
    case extractionFailed(String)
    case bundleVerificationFailed(String)
    case helperLaunchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedInstallOrigin(_, let detail):
            return detail
        case .homebrewNotFound:
            return "This installation is managed by Homebrew Cask, but the `brew` executable was not found in /opt/homebrew/bin or /usr/local/bin. Run `brew upgrade --cask \(AppInstallationInspector.homebrewCaskToken)` in Terminal instead."
        case .destinationNotWritable(let directory):
            return "\(AthenaIdentity.clientName) cannot replace itself in \(directory) from this account. Download the new version from the release page, or update from an administrator account."
        case .extractionFailed(let detail):
            return "Could not unpack the downloaded app update: \(detail)"
        case .bundleVerificationFailed(let detail):
            return "Downloaded app update failed verification and was rejected: \(detail)"
        case .helperLaunchFailed(let detail):
            return "Could not launch the update helper: \(detail)"
        }
    }
}

public struct AppSelfUpdater: Sendable {
    private let home: URL
    private let payloadRepository: PayloadRepository
    private let inspector: AppInstallationInspector
    private let fs: FileSystemProtocol
    private let http: HTTPFetching
    private let processRunner: ProcessRunning
    private let detachedLauncher: DetachedProcessLaunching
    private let verifyCodeSignature: Bool
    private let runningTeamIdentifier: @Sendable () -> String?
    private let relaunchExecutable: String

    /// - Parameters:
    ///   - runningTeamIdentifier: The Team ID this process is signed with, or `nil` for an ad-hoc or
    ///     unsigned build. A downloaded update must be signed by the same team.
    ///   - relaunchExecutable: What the helper scripts run to reopen the app (tests substitute a stub).
    public init(
        home: URL = AthenaIdentity.homeDirectory(),
        payloadRepository: PayloadRepository,
        inspector: AppInstallationInspector = AppInstallationInspector(),
        fs: FileSystemProtocol = LocalFileSystem(),
        http: HTTPFetching = URLSessionHTTPFetcher(),
        processRunner: ProcessRunning = SystemProcessRunner(),
        detachedLauncher: DetachedProcessLaunching = SystemDetachedProcessLauncher(),
        verifyCodeSignature: Bool = true,
        runningTeamIdentifier: @escaping @Sendable () -> String? = { AppSelfUpdater.currentProcessTeamIdentifier() },
        relaunchExecutable: String = "/usr/bin/open"
    ) {
        self.runningTeamIdentifier = runningTeamIdentifier
        self.relaunchExecutable = relaunchExecutable
        self.home = home
        self.payloadRepository = payloadRepository
        self.inspector = inspector
        self.fs = fs
        self.http = http
        self.processRunner = processRunner
        self.detachedLauncher = detachedLauncher
        self.verifyCodeSignature = verifyCodeSignature
    }

    public var updatesDirectory: URL {
        AthenaIdentity.supportDirectory(home: home).appendingPathComponent("updates", isDirectory: true)
    }

    public var updateLogURL: URL {
        AthenaIdentity.logsDirectory(home: home).appendingPathComponent("self-update.log")
    }

    /// The attempt record written before a helper starts (see `consumeUpdateOutcome`).
    public var pendingUpdateURL: URL {
        updatesDirectory.appendingPathComponent("pending-update.json")
    }

    /// The one-line result a helper leaves when it finishes.
    public var updateResultURL: URL {
        updatesDirectory.appendingPathComponent("update-result.txt")
    }

    /// How long a helper may run before a missing result counts as a failure. `brew update` on a
    /// slow connection takes minutes, and the user may reopen the app while it is still working.
    static let helperGracePeriod: TimeInterval = 15 * 60

    // MARK: - Outcome of the last update

    /// Reports what became of the last in-app update and forgets it, so each attempt is reported
    /// once. Returns `nil` when no update was attempted, or when its helper may still be running.
    ///
    /// The running version is the evidence: a helper that reports success without the version
    /// changing (for example `brew upgrade` before the tap lists the release) still failed the user.
    public func consumeUpdateOutcome(
        runningVersion: String = AthenaIdentity.version,
        now: Date = Date()
    ) -> AppSelfUpdateOutcome? {
        guard fs.fileExists(at: pendingUpdateURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? fs.readData(at: pendingUpdateURL),
              let attempt = try? decoder.decode(AppSelfUpdateAttempt.self, from: data) else {
            clearUpdateRecords()
            return nil
        }

        if !SemanticVersion.isNewer(attempt.targetVersion, than: runningVersion) {
            clearUpdateRecords()
            return .succeeded(version: runningVersion)
        }

        let result = (try? fs.readData(at: updateResultURL))
            .flatMap { String(data: $0, encoding: .utf8) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let result, !result.isEmpty else {
            if now.timeIntervalSince(attempt.startedAt) < Self.helperGracePeriod {
                return nil
            }
            clearUpdateRecords()
            return .failed(
                targetVersion: attempt.targetVersion,
                method: attempt.method,
                reason: "The update helper never finished.",
                logFilePath: attempt.logFilePath
            )
        }

        clearUpdateRecords()
        return .failed(
            targetVersion: attempt.targetVersion,
            method: attempt.method,
            reason: Self.failureReason(resultCode: result, attempt: attempt, runningVersion: runningVersion),
            logFilePath: attempt.logFilePath
        )
    }

    static func failureReason(resultCode: String, attempt: AppSelfUpdateAttempt, runningVersion: String) -> String {
        if resultCode == AppSelfUpdateResultCode.swapMoveAsideFailed {
            return "macOS did not allow the installed app to be replaced, so v\(runningVersion) was reopened."
        }
        if resultCode == AppSelfUpdateResultCode.swapInstallFailed {
            return "The new version could not be moved into place, so v\(runningVersion) was restored."
        }
        if resultCode.hasPrefix(AppSelfUpdateResultCode.brewFailedPrefix) {
            let status = resultCode.dropFirst(AppSelfUpdateResultCode.brewFailedPrefix.count)
                .trimmingCharacters(in: .whitespaces)
            return "`brew upgrade` failed\(status.isEmpty ? "" : " with exit status \(status)")."
        }
        if resultCode == AppSelfUpdateResultCode.ok, attempt.method == .homebrewCask {
            return "Homebrew finished without installing v\(attempt.targetVersion). Its tap may not list that version yet; try again in a few minutes."
        }
        if resultCode == AppSelfUpdateResultCode.ok {
            return "The helper reported success, but v\(runningVersion) is still the version that opens."
        }
        return "The update helper reported '\(resultCode)'."
    }

    private func recordAttempt(targetVersion: String, fromVersion: String, method: AppSelfUpdateMethod) throws {
        let attempt = AppSelfUpdateAttempt(
            targetVersion: targetVersion,
            fromVersion: fromVersion,
            method: method,
            startedAt: Date(),
            logFilePath: updateLogURL.path
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // A result left by an earlier helper must not be read as this attempt's.
        try? fs.removeItem(at: updateResultURL)
        try fs.writeDataAtomically(try encoder.encode(attempt), to: pendingUpdateURL)
    }

    private func clearUpdateRecords() {
        try? fs.removeItem(at: pendingUpdateURL)
        try? fs.removeItem(at: updateResultURL)
    }

    // MARK: - Signer pinning

    /// The Team ID of the code signature this process runs under, or `nil` when it is ad-hoc
    /// signed or unsigned (a `swift build` binary, or a fork's unsigned package).
    public static func currentProcessTeamIdentifier() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &info
        ) == errSecSuccess,
            let dict = info as? [String: Any],
            let team = dict[kSecCodeInfoTeamIdentifier as String] as? String,
            !team.isEmpty else {
            return nil
        }
        return team
    }

    /// A code requirement satisfied only by code Apple issued a certificate for to `teamIdentifier`.
    /// `nil` when the identifier is not a plain Team ID, so nothing unexpected reaches `codesign`.
    public static func signingRequirement(teamIdentifier: String) -> String? {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        guard !teamIdentifier.isEmpty,
              teamIdentifier.unicodeScalars.allSatisfy(allowed.contains) else {
            return nil
        }
        return "anchor apple generic and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
    }

    /// Arguments for `codesign` that verify `path`, pinned to this app's own signer when it has one.
    private func codesignVerifyArguments(for path: String) throws -> [String] {
        var arguments = ["--verify", "--strict"]
        if let team = runningTeamIdentifier() {
            guard let requirement = Self.signingRequirement(teamIdentifier: team) else {
                throw AppSelfUpdateError.bundleVerificationFailed(
                    "This app's own Team ID ('\(team)') could not be used to check the update's signer."
                )
            }
            // A leading "=" tells codesign the requirement is source text, not a file path.
            arguments += ["-R", "=\(requirement)"]
        }
        arguments.append(path)
        return arguments
    }

    /// Cleans up a non-canonical duplicate app bundle: ejects a mounted disk image volume
    /// or moves an extra local `.app` copy to the macOS Trash. Never touches the running bundle.
    public func cleanupDuplicateBundle(_ bundle: DiscoveredAppBundle) async throws -> FixOperationResult {
        guard !bundle.isRunningBundle else {
            return FixOperationResult(
                succeeded: false,
                message: "Cannot remove the currently running app bundle (\(bundle.path))."
            )
        }
        guard !bundle.isCanonical else {
            return FixOperationResult(
                succeeded: false,
                message: "Refusing to remove the canonical installation at \(bundle.path)."
            )
        }
        if bundle.isMountedVolume {
            let volumeURL = URL(fileURLWithPath: bundle.path).deletingLastPathComponent()
            let res = await processRunner.run(
                executable: "/usr/sbin/diskutil",
                arguments: ["eject", volumeURL.path],
                environment: [:]
            )
            if res.exitCode == 0 {
                return FixOperationResult(
                    succeeded: true,
                    message: "Ejected disk image \(volumeURL.lastPathComponent)."
                )
            }
            return FixOperationResult(
                succeeded: false,
                message: "Could not eject \(volumeURL.lastPathComponent): \(res.output.trimmingCharacters(in: .whitespacesAndNewlines))"
            )
        }
        let targetURL = URL(fileURLWithPath: bundle.path)
        guard fs.directoryExists(at: targetURL) else {
            return FixOperationResult(succeeded: true, message: "\(bundle.path) was already removed.")
        }
        try FileManager.default.trashItem(at: targetURL, resultingItemURL: nil)
        return FixOperationResult(
            succeeded: true,
            message: "Moved extra app copy (\(bundle.path)) to the Trash."
        )
    }

    /// Schedules a clean relaunch of `appBundlePath` after `currentPID` exits (used when an update
    /// is already installed on disk, e.g. after a background `brew upgrade`).
    public func scheduleRelaunch(
        appBundlePath: String,
        targetVersion: String,
        currentPID: Int32 = ProcessInfo.processInfo.processIdentifier
    ) throws -> AppSelfUpdatePlan {
        try fs.createDirectory(at: updatesDirectory)
        try fs.createDirectory(at: AthenaIdentity.logsDirectory(home: home))
        let scriptURL = updatesDirectory.appendingPathComponent("relaunch-\(UUID().uuidString).sh")
        let script = Self.renderRelaunchScript(
            pid: currentPID,
            appBundlePath: appBundlePath,
            logPath: updateLogURL.path,
            scriptPath: scriptURL.path,
            relaunchExecutable: relaunchExecutable
        )
        try writeExecutableScript(script, to: scriptURL)
        do {
            try detachedLauncher.launchDetached(executable: "/bin/sh", arguments: [scriptURL.path])
        } catch {
            try? fs.removeItem(at: scriptURL)
            throw AppSelfUpdateError.helperLaunchFailed(error.localizedDescription)
        }
        return AppSelfUpdatePlan(
            targetVersion: targetVersion,
            method: .relaunchOnly,
            appBundlePath: appBundlePath,
            helperScriptPath: scriptURL.path,
            logFilePath: updateLogURL.path,
            summary: "Relaunching \(AthenaIdentity.clientName) v\(targetVersion)…"
        )
    }

    /// Prepares and schedules an in-app update to `update`, returning a plan whose helper is now
    /// waiting for `currentPID` to exit so the caller can quit cleanly.
    public func scheduleUpdate(
        to update: AvailableAppUpdate,
        inspection: AppInstallationReport? = nil,
        currentPID: Int32 = ProcessInfo.processInfo.processIdentifier
    ) async throws -> AppSelfUpdatePlan {
        let report = inspection ?? inspector.inspect()

        // If the target version (or newer) is already on disk at the running bundle, just relaunch.
        if let appPath = report.runningBundlePath,
           let diskVersion = report.diskVersionAtRunningBundle,
           !SemanticVersion.isNewer(update.latestVersion, than: diskVersion),
           SemanticVersion.isNewer(diskVersion, than: report.runningVersion) {
            return try scheduleRelaunch(appBundlePath: appPath, targetVersion: diskVersion, currentPID: currentPID)
        }

        switch report.origin {
        case .devBuild:
            throw AppSelfUpdateError.unsupportedInstallOrigin(
                .devBuild,
                detail: "Self-update is only available for packaged \(AthenaIdentity.clientName).app bundles. Pull the latest commits and rebuild with `swift build`."
            )
        case .diskImage:
            throw AppSelfUpdateError.unsupportedInstallOrigin(
                .diskImage,
                detail: "\(AthenaIdentity.clientName) is running from a mounted disk image. Drag it into /Applications, open it from there, and update again."
            )
        case .translocated:
            throw AppSelfUpdateError.unsupportedInstallOrigin(
                .translocated,
                detail: "\(AthenaIdentity.clientName) is running from a temporary macOS App Translocation mount. Move it into /Applications, open it from there, and update again."
            )
        case .otherLocation:
            throw AppSelfUpdateError.unsupportedInstallOrigin(
                .otherLocation,
                detail: "\(AthenaIdentity.clientName) is running from \(report.runningBundlePath ?? "a non-standard folder"). Move it into /Applications first so updates keep a single canonical installation."
            )
        case .homebrewCask:
            guard let appPath = report.runningBundlePath else {
                throw AppSelfUpdateError.unsupportedInstallOrigin(
                    .homebrewCask,
                    detail: "Could not locate the running app bundle path."
                )
            }
            guard let brewPath = report.homebrewExecutablePath else {
                throw AppSelfUpdateError.homebrewNotFound
            }
            return try scheduleHomebrewUpgrade(
                brewPath: brewPath,
                appBundlePath: appPath,
                targetVersion: update.latestVersion,
                fromVersion: report.runningVersion,
                currentPID: currentPID
            )
        case .directBundle:
            guard let appPath = report.runningBundlePath else {
                throw AppSelfUpdateError.unsupportedInstallOrigin(
                    .directBundle,
                    detail: "Could not locate the running app bundle path."
                )
            }
            return try await downloadVerifyAndScheduleDirectSwap(
                update: update,
                appBundlePath: appPath,
                fromVersion: report.runningVersion,
                currentPID: currentPID
            )
        }
    }

    private func scheduleHomebrewUpgrade(
        brewPath: String,
        appBundlePath: String,
        targetVersion: String,
        fromVersion: String,
        currentPID: Int32
    ) throws -> AppSelfUpdatePlan {
        try fs.createDirectory(at: updatesDirectory)
        try fs.createDirectory(at: AthenaIdentity.logsDirectory(home: home))
        let scriptURL = updatesDirectory.appendingPathComponent("update-homebrew-\(UUID().uuidString).sh")
        let script = Self.renderHomebrewUpgradeScript(
            pid: currentPID,
            brewPath: brewPath,
            caskToken: AppInstallationInspector.homebrewCaskToken,
            appBundlePath: appBundlePath,
            logPath: updateLogURL.path,
            resultPath: updateResultURL.path,
            scriptPath: scriptURL.path,
            relaunchExecutable: relaunchExecutable
        )
        try writeExecutableScript(script, to: scriptURL)
        try recordAttempt(targetVersion: targetVersion, fromVersion: fromVersion, method: .homebrewCask)
        do {
            try detachedLauncher.launchDetached(executable: "/bin/sh", arguments: [scriptURL.path])
        } catch {
            try? fs.removeItem(at: scriptURL)
            clearUpdateRecords()
            throw AppSelfUpdateError.helperLaunchFailed(error.localizedDescription)
        }
        return AppSelfUpdatePlan(
            targetVersion: targetVersion,
            method: .homebrewCask,
            appBundlePath: appBundlePath,
            helperScriptPath: scriptURL.path,
            logFilePath: updateLogURL.path,
            summary: "Updating \(AthenaIdentity.clientName) to v\(targetVersion) via Homebrew and relaunching…"
        )
    }

    private func downloadVerifyAndScheduleDirectSwap(
        update: AvailableAppUpdate,
        appBundlePath: String,
        fromVersion: String,
        currentPID: Int32
    ) async throws -> AppSelfUpdatePlan {
        // Replacing the bundle means renaming it inside its parent folder. Find out now, while the
        // app is still open to say so, rather than after it has quit.
        let installDirectory = URL(fileURLWithPath: appBundlePath).deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: installDirectory) else {
            throw AppSelfUpdateError.destinationNotWritable(directory: installDirectory)
        }

        let artifact = try await payloadRepository.resolveClientAppArtifact(for: update)
        guard let zipURL = URL(string: artifact.url) else {
            throw PayloadRepositoryError.invalidDownloadURL(artifact.url)
        }

        let zipData = try await http.fetchData(from: zipURL)
        let actualHash = PayloadRepository.sha256Hex(of: zipData).lowercased()
        let expectedHash = artifact.sha256.lowercased()
        guard actualHash == expectedHash else {
            throw PayloadRepositoryError.checksumMismatch(
                fileName: artifact.fileName,
                expected: expectedHash,
                actual: actualHash
            )
        }

        try fs.createDirectory(at: updatesDirectory)
        try fs.createDirectory(at: AthenaIdentity.logsDirectory(home: home))
        let stageDir = updatesDirectory.appendingPathComponent("stage-\(UUID().uuidString)", isDirectory: true)
        try fs.createDirectory(at: stageDir)

        var keepStageDir = false
        defer {
            if !keepStageDir {
                try? fs.removeItem(at: stageDir)
            }
        }

        let archivePath = stageDir.appendingPathComponent(artifact.fileName)
        try fs.writeDataAtomically(zipData, to: archivePath)

        let unpackedDir = stageDir.appendingPathComponent("unpacked", isDirectory: true)
        try fs.createDirectory(at: unpackedDir)

        let dittoRes = await processRunner.run(
            executable: "/usr/bin/ditto",
            arguments: ["-x", "-k", archivePath.path, unpackedDir.path],
            environment: [:]
        )
        guard dittoRes.exitCode == 0 else {
            throw AppSelfUpdateError.extractionFailed(dittoRes.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        let stagedApp = unpackedDir.appendingPathComponent(AppInstallationInspector.appBundleName, isDirectory: true)
        guard fs.directoryExists(at: stagedApp) else {
            throw AppSelfUpdateError.bundleVerificationFailed("Archive did not contain \(AppInstallationInspector.appBundleName).")
        }

        let bundleId = inspector.readBundleIdentifier(at: stagedApp)
        guard bundleId == AthenaIdentity.bundleIdentifier else {
            throw AppSelfUpdateError.bundleVerificationFailed(
                "Unexpected bundle identifier '\(bundleId ?? "missing")' (expected '\(AthenaIdentity.bundleIdentifier)')."
            )
        }

        let stagedVersion = inspector.readBundleVersion(at: stagedApp)
        guard stagedVersion == update.latestVersion else {
            throw AppSelfUpdateError.bundleVerificationFailed(
                "Archive version '\(stagedVersion ?? "missing")' did not match expected '\(update.latestVersion)'."
            )
        }

        if verifyCodeSignature {
            // `--verify` alone accepts any intact signature, including an ad-hoc one. The checksum
            // comes from the same release as the archive, so the signer is what ties the update to
            // whoever shipped the app that is running.
            let sigRes = await processRunner.run(
                executable: "/usr/bin/codesign",
                arguments: try codesignVerifyArguments(for: stagedApp.path),
                environment: [:]
            )
            guard sigRes.exitCode == 0 else {
                throw AppSelfUpdateError.bundleVerificationFailed(
                    "Code signature check failed: \(sigRes.output.trimmingCharacters(in: .whitespacesAndNewlines))"
                )
            }
            let embeddedCLI = stagedApp.appendingPathComponent("Contents/MacOS/\(AthenaIdentity.cliName)")
            if fs.fileExists(at: embeddedCLI) {
                let cliSigRes = await processRunner.run(
                    executable: "/usr/bin/codesign",
                    arguments: try codesignVerifyArguments(for: embeddedCLI.path),
                    environment: [:]
                )
                guard cliSigRes.exitCode == 0 else {
                    throw AppSelfUpdateError.bundleVerificationFailed(
                        "Embedded CLI signature check failed: \(cliSigRes.output.trimmingCharacters(in: .whitespacesAndNewlines))"
                    )
                }
            }
        }

        let scriptURL = updatesDirectory.appendingPathComponent("swap-\(UUID().uuidString).sh")
        let script = Self.renderDirectSwapScript(
            pid: currentPID,
            stagedAppPath: stagedApp.path,
            destinationAppPath: appBundlePath,
            stageDirPath: stageDir.path,
            logPath: updateLogURL.path,
            resultPath: updateResultURL.path,
            scriptPath: scriptURL.path,
            relaunchExecutable: relaunchExecutable
        )
        try writeExecutableScript(script, to: scriptURL)
        try recordAttempt(targetVersion: update.latestVersion, fromVersion: fromVersion, method: .directArchiveSwap)

        do {
            try detachedLauncher.launchDetached(executable: "/bin/sh", arguments: [scriptURL.path])
        } catch {
            try? fs.removeItem(at: scriptURL)
            clearUpdateRecords()
            throw AppSelfUpdateError.helperLaunchFailed(error.localizedDescription)
        }

        keepStageDir = true
        return AppSelfUpdatePlan(
            targetVersion: update.latestVersion,
            method: .directArchiveSwap,
            appBundlePath: appBundlePath,
            helperScriptPath: scriptURL.path,
            logFilePath: updateLogURL.path,
            summary: "Installing \(AthenaIdentity.clientName) v\(update.latestVersion) and relaunching…"
        )
    }

    private func writeExecutableScript(_ contents: String, to url: URL) throws {
        try fs.writeDataAtomically(Data(contents.utf8), to: url)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: url.path)
    }

    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func renderRelaunchScript(
        pid: Int32,
        appBundlePath: String,
        logPath: String,
        scriptPath: String,
        relaunchExecutable: String = "/usr/bin/open"
    ) -> String {
        """
        #!/bin/sh
        exec >> \(shellQuote(logPath)) 2>&1
        echo "[athena-self-update] $(date -u '+%Y-%m-%dT%H:%M:%SZ') Waiting for PID \(pid) to exit before relaunch..."
        i=0
        while kill -0 \(pid) 2>/dev/null && [ "$i" -lt 100 ]; do
            sleep 0.2
            i=$((i + 1))
        done
        if kill -0 \(pid) 2>/dev/null; then
            echo "[athena-self-update] Timed out waiting for PID \(pid) to exit; aborting relaunch."
            rm -f \(shellQuote(scriptPath))
            exit 1
        fi
        \(shellQuote(relaunchExecutable)) -n \(shellQuote(appBundlePath))
        rm -f \(shellQuote(scriptPath))
        """
    }

    public static func renderHomebrewUpgradeScript(
        pid: Int32,
        brewPath: String,
        caskToken: String,
        appBundlePath: String,
        logPath: String,
        resultPath: String,
        scriptPath: String,
        relaunchExecutable: String = "/usr/bin/open"
    ) -> String {
        """
        #!/bin/sh
        exec >> \(shellQuote(logPath)) 2>&1
        export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        echo "[athena-self-update] $(date -u '+%Y-%m-%dT%H:%M:%SZ') Waiting for PID \(pid) to exit before Homebrew upgrade..."
        i=0
        while kill -0 \(pid) 2>/dev/null && [ "$i" -lt 100 ]; do
            sleep 0.2
            i=$((i + 1))
        done
        if kill -0 \(pid) 2>/dev/null; then
            echo "[athena-self-update] Timed out waiting for PID \(pid) to exit; aborting Homebrew upgrade."
            printf '%s %s\\n' '\(AppSelfUpdateResultCode.brewFailedPrefix)' 'timeout' > \(shellQuote(resultPath))
            rm -f \(shellQuote(scriptPath))
            exit 1
        fi
        echo "[athena-self-update] Refreshing Homebrew tap and upgrading \(caskToken)..."
        \(shellQuote(brewPath)) update || true
        \(shellQuote(brewPath)) upgrade --cask \(shellQuote(caskToken))
        status=$?
        echo "[athena-self-update] brew upgrade exited with status $status"
        # The next launch compares this with the version that actually opens.
        if [ "$status" -eq 0 ]; then
            printf '%s\\n' '\(AppSelfUpdateResultCode.ok)' > \(shellQuote(resultPath))
        else
            printf '%s %s\\n' '\(AppSelfUpdateResultCode.brewFailedPrefix)' "$status" > \(shellQuote(resultPath))
        fi
        if [ -d \(shellQuote(appBundlePath)) ]; then
            \(shellQuote(relaunchExecutable)) -n \(shellQuote(appBundlePath))
        fi
        rm -f \(shellQuote(scriptPath))
        exit $status
        """
    }

    /// The helper that replaces the installed bundle with the verified one in `stagedAppPath`.
    ///
    /// Whatever happens, it leaves a result for the next launch and reopens whichever bundle is at
    /// `destinationAppPath`, so a failed swap never leaves the user without a running app.
    public static func renderDirectSwapScript(
        pid: Int32,
        stagedAppPath: String,
        destinationAppPath: String,
        stageDirPath: String,
        logPath: String,
        resultPath: String,
        scriptPath: String,
        relaunchExecutable: String = "/usr/bin/open"
    ) -> String {
        """
        #!/bin/sh
        exec >> \(shellQuote(logPath)) 2>&1
        echo "[athena-self-update] $(date -u '+%Y-%m-%dT%H:%M:%SZ') Waiting for PID \(pid) to exit before swapping app bundle..."
        i=0
        while kill -0 \(pid) 2>/dev/null && [ "$i" -lt 100 ]; do
            sleep 0.2
            i=$((i + 1))
        done
        if kill -0 \(pid) 2>/dev/null; then
            echo "[athena-self-update] Timed out waiting for PID \(pid) to exit; aborting bundle swap."
            printf '%s\\n' '\(AppSelfUpdateResultCode.swapMoveAsideFailed)' > \(shellQuote(resultPath))
            rm -rf \(shellQuote(stageDirPath))
            rm -f \(shellQuote(scriptPath))
            exit 1
        fi
        finish() {
            printf '%s\\n' "$1" > \(shellQuote(resultPath))
            if [ -d \(shellQuote(destinationAppPath)) ]; then
                \(shellQuote(relaunchExecutable)) -n \(shellQuote(destinationAppPath))
            fi
            rm -rf \(shellQuote(stageDirPath))
            rm -f \(shellQuote(scriptPath))
        }
        BACKUP=\(shellQuote(destinationAppPath)).athena-old.$$
        if [ -d \(shellQuote(destinationAppPath)) ]; then
            if ! mv \(shellQuote(destinationAppPath)) "$BACKUP"; then
                echo "[athena-self-update] Failed to move existing app bundle aside; reopening the installed version."
                finish '\(AppSelfUpdateResultCode.swapMoveAsideFailed)'
                exit 1
            fi
        fi
        if mv \(shellQuote(stagedAppPath)) \(shellQuote(destinationAppPath)); then
            rm -rf "$BACKUP"
            echo "[athena-self-update] Swapped app bundle successfully."
            finish '\(AppSelfUpdateResultCode.ok)'
        else
            echo "[athena-self-update] Swap failed; restoring previous app bundle."
            rm -rf \(shellQuote(destinationAppPath))
            if [ -d "$BACKUP" ]; then
                mv "$BACKUP" \(shellQuote(destinationAppPath))
            fi
            finish '\(AppSelfUpdateResultCode.swapInstallFailed)'
            exit 1
        fi
        """
    }
}
