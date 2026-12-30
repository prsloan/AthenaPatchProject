// AthenaPatchInterface -- Managed BeyondATC companion installer, toolbar installer, and launcher for MSFS 2024.
// Runs BeyondATC in an isolated Rosetta 2 CrossOver Wine prefix (reusing NotProton's installed CrossOver runner)
// with zero redistribution of BeyondATC binaries: users download BeyondATCInstaller.exe and the toolbar from
// beyondatc.net and point Athena Patch at those files.
// Wires SimConnect.cfg (127.0.0.1:50500) and symlinks MSFS 2024's AppData so BeyondATC automatically discovers
// Community liveries (FSLTL / AIG / FS Traffic) and communicates with the in-sim toolbar over ws://127.0.0.1:41716.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum BeyondATC {
    public static let websiteURL = URL(string: "https://www.beyondatc.net")!
    public static let downloadURL = URL(string: "https://www.beyondatc.net/download")!
    public static let toolbarFolderName = "beyondatc-toolbar"
    /// What a folder must contain to be accepted as the toolbar package.
    public static let toolbarRequiredFiles = ["manifest.json"]
    public static let toolbarWebSocketPort: UInt16 = 41716
}

public struct BeyondATCInstallRecord: Codable, Equatable, Sendable {
    public let installedAt: String
    public let installerFileName: String
    public let installerSha256Prefix: String?

    public init(installedAt: String, installerFileName: String, installerSha256Prefix: String? = nil) {
        self.installedAt = installedAt
        self.installerFileName = installerFileName
        self.installerSha256Prefix = installerSha256Prefix
    }
}

public struct BeyondATCState: Equatable, Sendable {
    public let isInstalled: Bool
    public let hasSimConnectCfg: Bool
    public let hasMSFSAppDataLink: Bool
    public let hasToolbarInstalled: Bool
    public let toolbarVersion: String?
    public let runnerAvailable: Bool
    public let runnerName: String?
    public let isRunning: Bool
    public let prefixPath: String
    public let installDirectoryPath: String
    public let toolbarDirectoryPath: String

    public init(
        isInstalled: Bool,
        hasSimConnectCfg: Bool = false,
        hasMSFSAppDataLink: Bool = false,
        hasToolbarInstalled: Bool = false,
        toolbarVersion: String? = nil,
        runnerAvailable: Bool = false,
        runnerName: String? = nil,
        isRunning: Bool = false,
        prefixPath: String = "",
        installDirectoryPath: String = "",
        toolbarDirectoryPath: String = ""
    ) {
        self.isInstalled = isInstalled
        self.hasSimConnectCfg = hasSimConnectCfg
        self.hasMSFSAppDataLink = hasMSFSAppDataLink
        self.hasToolbarInstalled = hasToolbarInstalled
        self.toolbarVersion = toolbarVersion
        self.runnerAvailable = runnerAvailable
        self.runnerName = runnerName
        self.isRunning = isRunning
        self.prefixPath = prefixPath
        self.installDirectoryPath = installDirectoryPath
        self.toolbarDirectoryPath = toolbarDirectoryPath
    }
}

public enum BeyondATCError: Error, LocalizedError, Equatable, Sendable {
    case runnerNotFound
    case installerNotFound(String)
    case wineCommandFailed(step: String, exitCode: Int32, detail: String)
    case notInstalled
    case communityDirectoryNotFound
    case invalidToolbarSource(String)

    public var errorDescription: String? {
        switch self {
        case .runnerNotFound:
            return "No NotProton CrossOver runner with Rosetta 2 x86_64 Wine was found. Install NotProton and launch MSFS 2024 once first."
        case .installerNotFound(let path):
            return "BeyondATC installer was not found at '\(path)'. Download BeyondATCInstaller.exe from \(BeyondATC.downloadURL.absoluteString) and pass its path."
        case .wineCommandFailed(let step, let code, let detail):
            return "BeyondATC \(step) failed (exit \(code)): \(detail)"
        case .notInstalled:
            return "BeyondATC is not installed yet."
        case .communityDirectoryNotFound:
            return "MSFS 2024 Packages/Community directory was not found. Launch MSFS 2024 once from Steam first."
        case .invalidToolbarSource(let detail):
            return "Invalid BeyondATC Toolbar package: \(detail) Download it from \(BeyondATC.downloadURL.absoluteString) and pass the folder or .zip path."
        }
    }
}

public struct BeyondATCManager: Sendable {
    public let homeDirectory: URL
    public let prefixDirectory: URL
    private let fs: FileSystemProtocol
    private let processRunner: ProcessRunning
    private let simConnectManager: SimConnectManager
    private let communityPackages: MSFSCommunityPackages
    private let runningCheck: @Sendable () -> Bool

    public init(
        homeDirectory: URL = AthenaIdentity.homeDirectory(),
        prefixDirectory: URL? = nil,
        fs: FileSystemProtocol = LocalFileSystem(),
        processRunner: ProcessRunning = SystemProcessRunner(),
        simConnectManager: SimConnectManager? = nil,
        communityPackages: MSFSCommunityPackages? = nil,
        isBeyondATCRunning: @escaping @Sendable () -> Bool = { BeyondATCManager.isBeyondATCRunning() }
    ) {
        self.homeDirectory = homeDirectory
        self.prefixDirectory = prefixDirectory ?? AthenaIdentity.prefixesDirectory(home: homeDirectory).appendingPathComponent("beyondatc", isDirectory: true)
        self.fs = fs
        self.processRunner = processRunner
        let sc = simConnectManager ?? SimConnectManager(fs: fs)
        self.simConnectManager = sc
        self.communityPackages = communityPackages ?? MSFSCommunityPackages(fs: fs, simConnectManager: sc)
        self.runningCheck = isBeyondATCRunning
    }

    public var installDirectory: URL {
        prefixDirectory.appendingPathComponent("drive_c/BeyondATC", isDirectory: true)
    }

    public var executableURL: URL {
        installDirectory.appendingPathComponent("BeyondATC.exe")
    }

    public var simConnectCfgURL: URL {
        installDirectory.appendingPathComponent("SimConnect.cfg")
    }

    public var msfsAppDataLinkURL: URL {
        prefixDirectory.appendingPathComponent("drive_c/users/crossover/AppData/Roaming/Microsoft Flight Simulator 2024")
    }

    public var installRecordURL: URL {
        prefixDirectory.appendingPathComponent("athena-beyondatc.json")
    }

    public func findRosettaWineRunner() -> RosettaWineRunner? {
        RosettaWineRunner.find(homeDirectory: homeDirectory, fs: fs)
    }

    public func checkRunning() -> Bool {
        runningCheck()
    }

    public func inspect(msfsPrefix: URL?) -> BeyondATCState {
        let runner = findRosettaWineRunner()
        let installed = fs.fileExists(at: executableURL)
        let hasSimConnect = fs.fileExists(at: simConnectCfgURL)
        let hasAppDataLink = fs.directoryExists(at: msfsAppDataLinkURL)

        var toolbarInstalled = false
        var toolbarVersion: String?
        var toolbarDirPath = ""
        if let msfsPrefix, let community = communityPackages.communityDirectory(inPrefix: msfsPrefix) {
            let toolbarDir = communityPackages.packageDirectory(named: BeyondATC.toolbarFolderName, in: community)
            toolbarDirPath = toolbarDir.path
            toolbarInstalled = communityPackages.isPackage(at: toolbarDir, requiring: BeyondATC.toolbarRequiredFiles)
            if toolbarInstalled {
                toolbarVersion = communityPackages.packageVersion(at: toolbarDir)
            }
        }

        return BeyondATCState(
            isInstalled: installed,
            hasSimConnectCfg: hasSimConnect,
            hasMSFSAppDataLink: hasAppDataLink,
            hasToolbarInstalled: toolbarInstalled,
            toolbarVersion: toolbarVersion,
            runnerAvailable: runner != nil,
            runnerName: runner?.name,
            isRunning: installed ? runningCheck() : false,
            prefixPath: prefixDirectory.path,
            installDirectoryPath: installDirectory.path,
            toolbarDirectoryPath: toolbarDirPath
        )
    }

    /// Installs or updates BeyondATC from a user-supplied `BeyondATCInstaller.exe` into an isolated
    /// Rosetta 2 CrossOver Wine prefix, wiring `SimConnect.cfg` and MSFS 2024's AppData symlink.
    @discardableResult
    public func install(
        fromInstallerURL installerURL: URL,
        msfsPrefix: URL?,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> BeyondATCState {
        guard let runner = findRosettaWineRunner() else {
            throw BeyondATCError.runnerNotFound
        }
        guard fs.fileExists(at: installerURL) else {
            throw BeyondATCError.installerNotFound(installerURL.path)
        }

        let wineEnv = Self.wineEnvironment(for: runner, prefix: prefixDirectory)
        _ = await processRunner.run(executable: runner.wineServer.path, arguments: ["-k"], environment: wineEnv)

        if !fs.fileExists(at: prefixDirectory.appendingPathComponent("system.reg")) {
            progress?("Initializing isolated Rosetta 2 Wine prefix for BeyondATC...")
            try fs.createDirectory(at: prefixDirectory)
            let bootRes = await processRunner.run(
                executable: runner.wineLoader.path,
                arguments: ["wineboot", "--init"],
                environment: wineEnv
            )
            if bootRes.exitCode != 0 {
                throw BeyondATCError.wineCommandFailed(step: "prefix initialization", exitCode: bootRes.exitCode, detail: bootRes.output)
            }
            _ = await processRunner.run(executable: runner.wineServer.path, arguments: ["-w"], environment: wineEnv)
        }

        progress?("Running BeyondATC installer (this takes ~1 minute)...")
        let installRes = await processRunner.run(
            executable: runner.wineLoader.path,
            arguments: [
                installerURL.path,
                "/VERYSILENT",
                "/SUPPRESSMSGBOXES",
                "/NORESTART",
            ],
            environment: wineEnv
        )
        if installRes.exitCode != 0 {
            throw BeyondATCError.wineCommandFailed(step: "installer", exitCode: installRes.exitCode, detail: installRes.output)
        }
        _ = await processRunner.run(executable: runner.wineServer.path, arguments: ["-w"], environment: wineEnv)

        guard fs.fileExists(at: executableURL) else {
            throw BeyondATCError.wineCommandFailed(step: "installer verification", exitCode: 1, detail: "BeyondATC.exe was not found after installation.")
        }

        progress?("Wiring SimConnect.cfg and MSFS 2024 Community link...")
        try wireEnvironment(msfsPrefix: msfsPrefix)

        let shaPrefix = (try? fs.sha256Hex(at: installerURL)).map { String($0.prefix(12)) }
        let record = BeyondATCInstallRecord(
            installedAt: ISO8601DateFormatter().string(from: Date()),
            installerFileName: installerURL.lastPathComponent,
            installerSha256Prefix: shaPrefix
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try fs.writeDataAtomically(try encoder.encode(record), to: installRecordURL)

        return inspect(msfsPrefix: msfsPrefix)
    }

    /// Installs the BeyondATC in-sim toolbar package into MSFS 2024's `Packages/Community/beyondatc-toolbar`
    /// from either a downloaded `beyondatc-toolbar` folder or a `.zip` archive containing it.
    @discardableResult
    public func installToolbar(
        fromURL sourceURL: URL,
        msfsPrefix: URL
    ) async throws -> BeyondATCState {
        guard let community = communityPackages.communityDirectory(inPrefix: msfsPrefix) else {
            throw BeyondATCError.communityDirectoryNotFound
        }
        try fs.createDirectory(at: community)

        var tempExtractDir: URL?
        defer {
            if let tempExtractDir { try? fs.removeItem(at: tempExtractDir) }
        }

        let resolvedSourceDir: URL
        if fs.directoryExists(at: sourceURL) {
            guard let root = communityPackages.packageRoot(in: sourceURL, requiring: BeyondATC.toolbarRequiredFiles) else {
                throw BeyondATCError.invalidToolbarSource("Selected folder does not contain manifest.json.")
            }
            resolvedSourceDir = root
        } else if fs.fileExists(at: sourceURL), sourceURL.pathExtension.lowercased() == "zip" {
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("athena-batc-toolbar-\(UUID().uuidString)", isDirectory: true)
            try fs.createDirectory(at: tmp)
            tempExtractDir = tmp

            let res = await processRunner.run(
                executable: "/usr/bin/tar",
                arguments: ["-xf", sourceURL.path, "-C", tmp.path],
                environment: [:]
            )
            if res.exitCode != 0 {
                throw BeyondATCError.invalidToolbarSource("Failed to unpack zip archive (exit \(res.exitCode)): \(res.output)")
            }
            if let unsafeEntry = Self.firstUnsafeExtractedEntry(in: tmp) {
                throw BeyondATCError.invalidToolbarSource("Archive contains an unsafe symlink or escaping path: \(unsafeEntry)")
            }
            guard let root = communityPackages.packageRoot(in: tmp, requiring: BeyondATC.toolbarRequiredFiles) else {
                throw BeyondATCError.invalidToolbarSource("Archive does not contain a MSFS toolbar package (manifest.json missing).")
            }
            resolvedSourceDir = root
        } else {
            throw BeyondATCError.invalidToolbarSource("Select either the beyondatc-toolbar folder or its .zip archive.")
        }

        // Copy beside the installed toolbar, which is only replaced once the copy is complete and checked.
        let stageDir = communityPackages.stagingDirectory(forPackageNamed: BeyondATC.toolbarFolderName, in: community)
        try fs.removeItem(at: stageDir)
        defer { try? fs.removeItem(at: stageDir) }
        try fs.copyItem(from: resolvedSourceDir, to: stageDir)
        try communityPackages.replacePackage(
            named: BeyondATC.toolbarFolderName,
            withStagedPackageAt: stageDir,
            in: community,
            requiring: BeyondATC.toolbarRequiredFiles
        )

        return inspect(msfsPrefix: msfsPrefix)
    }

    /// Launches BeyondATC detached inside its isolated Rosetta 2 Wine prefix using DirectX 11 (`-force-d3d11`).
    public func launch(msfsPrefix: URL?) throws {
        guard let runner = findRosettaWineRunner() else {
            throw BeyondATCError.runnerNotFound
        }
        guard fs.fileExists(at: executableURL) else {
            throw BeyondATCError.notInstalled
        }

        try wireEnvironment(msfsPrefix: msfsPrefix)

        try processRunner.launchDetached(
            executable: runner.wineLoader.path,
            arguments: [executableURL.path, "-force-d3d11"],
            environment: Self.wineEnvironment(for: runner, prefix: prefixDirectory),
            currentDirectory: installDirectory
        )
    }

    /// Cleanly stops BeyondATC and its isolated `wineserver-x86` without touching MSFS 2024's prefix.
    public func stop() async {
        if let runner = findRosettaWineRunner() {
            let env = Self.wineEnvironment(for: runner, prefix: prefixDirectory)
            _ = await processRunner.run(executable: runner.wineServer.path, arguments: ["-k"], environment: env)
        }
        _ = await processRunner.run(executable: "/usr/bin/pkill", arguments: ["-9", "-f", "BeyondATC\\.exe"], environment: [:])
    }

    /// Keeps `SimConnect.cfg` and the MSFS 2024 AppData symlink fresh so BeyondATC finds the sim and Community models.
    public func wireEnvironment(msfsPrefix: URL?) throws {
        try simConnectManager.writeClientConfig(to: simConnectCfgURL)
        if let msfsPrefix {
            try? linkMSFSAppData(fromMSFSPrefix: msfsPrefix)
        }
    }

    public func linkMSFSAppData(fromMSFSPrefix msfsPrefix: URL) throws {
        try RosettaWineRunner.linkMSFSAppData(
            fromMSFSPrefix: msfsPrefix,
            intoPrefix: prefixDirectory,
            simConnectManager: simConnectManager,
            fs: fs
        )
    }

    public static func wineEnvironment(for runner: RosettaWineRunner, prefix: URL) -> [String: String] {
        RosettaWineRunner.baseWineEnvironment(for: runner, prefix: prefix)
    }

    public static func isBeyondATCRunning() -> Bool {
        SystemProcessRunner.isProcessRunning(matching: "BeyondATC\\.exe")
    }

    /// Rejects extracted symlinks or entries whose resolved path escapes `root`.
    static func firstUnsafeExtractedEntry(in root: URL) -> String? {
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            return nil
        }
        for case let item as URL in enumerator {
            if let values = try? item.resourceValues(forKeys: [.isSymbolicLinkKey]),
               values.isSymbolicLink == true {
                return item.lastPathComponent
            }
            let resolvedItem = item.resolvingSymlinksInPath().standardizedFileURL.path
            if resolvedItem != resolvedRoot && !resolvedItem.hasPrefix(resolvedRoot + "/") {
                return item.lastPathComponent
            }
        }
        return nil
    }
}
