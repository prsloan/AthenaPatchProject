// AthenaPatchInterface -- Per-game NotProton runner clone & Wine prefix stack strategy.
// Preserves all safety invariants from msfs2024-lab's stack.sh natively in Swift:
//   - refuses install/restore while the game executable is running
//   - never writes through symlinks into NotProton's shared runner
//   - APFS-clones symlinked runner directories (e.g., lib/aarch64) before patching
//   - verifies SHA-256 before and after atomic replacement
//   - preserves unknown replaced binaries and MoltenVK pipeline caches across stack changes
//   - restores stock binaries cleanly from NotProton's shared runner
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Diagnostic snapshot of a `.runnerStack` title's NotProton runner clone and MoltenVK cache state.
public struct RunnerStackInspection: Equatable, Sendable {
    public let runnerCloneExists: Bool
    public let runnerClonePath: String
    public let sharedRunnerPath: String?
    /// Maps each configured `materializePaths` entry (e.g. `"lib/aarch64"`) to `true` when
    /// materialized as an independent directory, or `false` when still symlinked/missing.
    public let materializedDirectories: [String: Bool]
    public let moltenVKCacheFormat: String?
    public let moltenVKCacheDirectory: String?
    public let activeCacheFileCount: Int
    public let savedCacheFileCount: Int
    public let isGameRunning: Bool
    /// Name of the active shared CrossOver runner directory (e.g., `"crossover-27.0.0.41303-fex"`).
    public let activeRunnerName: String?
    /// Matched `RunnerStackVariant.label`, if `runnerVariants` is configured and matched.
    public let matchedVariantLabel: String?
    /// `false` when `runnerVariants` is configured and `activeRunnerName` does not match any supported variant.
    public let isRunnerSupported: Bool
    /// `true` when the active shared CrossOver runner ships native ARM64EC D3DMetal + MetalFX libraries
    /// (`lib/apple_gptk/wine/aarch64-windows/d3d12.dll` and `lib/apple_gptk/wine/aarch64-unix/nvngx.so`).
    public let supportsArm64D3DMetal: Bool

    public init(
        runnerCloneExists: Bool,
        runnerClonePath: String,
        sharedRunnerPath: String?,
        materializedDirectories: [String: Bool],
        moltenVKCacheFormat: String?,
        moltenVKCacheDirectory: String?,
        activeCacheFileCount: Int,
        savedCacheFileCount: Int,
        isGameRunning: Bool,
        activeRunnerName: String? = nil,
        matchedVariantLabel: String? = nil,
        isRunnerSupported: Bool = true,
        supportsArm64D3DMetal: Bool = false
    ) {
        self.runnerCloneExists = runnerCloneExists
        self.runnerClonePath = runnerClonePath
        self.sharedRunnerPath = sharedRunnerPath
        self.materializedDirectories = materializedDirectories
        self.moltenVKCacheFormat = moltenVKCacheFormat
        self.moltenVKCacheDirectory = moltenVKCacheDirectory
        self.activeCacheFileCount = activeCacheFileCount
        self.savedCacheFileCount = savedCacheFileCount
        self.isGameRunning = isGameRunning
        self.activeRunnerName = activeRunnerName
        self.matchedVariantLabel = matchedVariantLabel
        self.isRunnerSupported = isRunnerSupported
        self.supportsArm64D3DMetal = supportsArm64D3DMetal
    }
}

/// Manages multi-binary per-game NotProton runner clone + Wine prefix stacks (e.g., MSFS 2024 FEX).
public struct RunnerStackStrategy: FixStrategy {
    private let sourceResolver: PayloadSourceResolver
    private let notProtonLaunchersDirectory: URL
    private let darwinUserCacheDirectory: URL?
    private let fs: FileSystemProtocol
    private let processRunner: ProcessRunning
    private let runningCheck: @Sendable (String) -> Bool

    public static func defaultNotProtonLaunchersDirectory(
        home: URL = AthenaIdentity.homeDirectory()
    ) -> URL {
        home.appendingPathComponent("Library/Application Support/notproton/launchers", isDirectory: true)
    }

    /// Where MoltenVK's shader cache lives for `home`. A scratch home gets its own folder, so the
    /// real cache is never read or written. See `AthenaIdentity.darwinUserCacheDirectory(home:)`.
    public static func defaultDarwinUserCacheDirectory(
        home: URL = AthenaIdentity.homeDirectory()
    ) -> URL? {
        AthenaIdentity.darwinUserCacheDirectory(home: home)
    }

    public static func defaultIsProcessRunning(pattern: String) -> Bool {
        SystemProcessRunner.isProcessRunning(matching: pattern)
    }

    public init(
        runtimeDirectory: URL,
        fallbackRuntimeDirectory: URL? = nil,
        notProtonLaunchersDirectory: URL = RunnerStackStrategy.defaultNotProtonLaunchersDirectory(),
        darwinUserCacheDirectory: URL? = RunnerStackStrategy.defaultDarwinUserCacheDirectory(),
        fs: FileSystemProtocol = LocalFileSystem(),
        processRunner: ProcessRunning = SystemProcessRunner(),
        isProcessRunning: @escaping @Sendable (String) -> Bool = { RunnerStackStrategy.defaultIsProcessRunning(pattern: $0) }
    ) {
        self.sourceResolver = PayloadSourceResolver(
            runtimeDirectory: runtimeDirectory,
            fallbackRuntimeDirectory: fallbackRuntimeDirectory,
            fs: fs
        )
        self.notProtonLaunchersDirectory = notProtonLaunchersDirectory
        self.darwinUserCacheDirectory = darwinUserCacheDirectory
        self.fs = fs
        self.processRunner = processRunner
        self.runningCheck = isProcessRunning
    }

    /// Resolves the live destination URL for any `FilePayload` across `.gameDirectory`, `.notProtonRunner`,
    /// `.winePrefix`, and `.notProtonPlugin`.
    ///
    /// Only `.notProtonPlugin` resolves without an `installation`: NotProton's plugins folder is
    /// shared, while every other scope belongs to one installed game.
    public static func destinationURL(
        for payload: FilePayload,
        manifest: GameManifest,
        installation: InstalledGame?,
        notProtonLaunchersDirectory: URL = RunnerStackStrategy.defaultNotProtonLaunchersDirectory(),
        notProtonPluginsDirectory: URL = NotProtonRequirement.pluginsDirectory()
    ) -> URL? {
        switch payload.resolvedTargetScope {
        case .gameDirectory:
            return installation?.installDirectory.appendingPathComponent(payload.destination)
        case .notProtonRunner:
            guard installation != nil, let appId = manifest.steamAppId else { return nil }
            return notProtonLaunchersDirectory
                .appendingPathComponent(String(appId), isDirectory: true)
                .appendingPathComponent("runner", isDirectory: true)
                .appendingPathComponent(payload.destination)
        case .winePrefix:
            guard let pfx = installation?.compatDataPrefix else { return nil }
            return pfx
                .appendingPathComponent("drive_c", isDirectory: true)
                .appendingPathComponent(payload.destination)
        case .notProtonPlugin:
            return notProtonPluginsDirectory.appendingPathComponent(payload.destination)
        }
    }

    public func resolveSourceURL(for payload: FilePayload) -> URL {
        sourceResolver.sourceURL(for: payload)
    }

    /// NotProton's shared plugins folder, the sibling of the launchers folder this strategy manages.
    private var notProtonPluginsDirectory: URL {
        notProtonLaunchersDirectory
            .deletingLastPathComponent()
            .appendingPathComponent(NotProtonRequirement.pluginsDirectoryName, isDirectory: true)
    }

    public func launcherDirectory(for appId: UInt32) -> URL {
        notProtonLaunchersDirectory.appendingPathComponent(String(appId), isDirectory: true)
    }

    public func runnerDirectory(for appId: UInt32) -> URL {
        launcherDirectory(for: appId).appendingPathComponent("runner", isDirectory: true)
    }

    public func savedDirectory(for appId: UInt32) -> URL {
        launcherDirectory(for: appId).appendingPathComponent("athena-saved", isDirectory: true)
    }

    /// Manifest file read by NotProton's `prelaunch` auto-heal hook after a runner refresh.
    public func prelaunchManifestURL(for appId: UInt32) -> URL {
        launcherDirectory(for: appId).appendingPathComponent("athena-runner-stack.tsv")
    }

    /// Resolves NotProton's shared CrossOver tree through `<launcher>/runner/bin` symlink.
    public func sharedRunnerRoot(for appId: UInt32) -> URL? {
        let runnerBin = runnerDirectory(for: appId).appendingPathComponent("bin")
        guard let linkTarget = try? FileManager.default.destinationOfSymbolicLink(atPath: runnerBin.path) else {
            return nil
        }
        let targetURL: URL
        if linkTarget.hasPrefix("/") {
            targetURL = URL(fileURLWithPath: linkTarget)
        } else {
            targetURL = runnerBin.deletingLastPathComponent().appendingPathComponent(linkTarget).standardizedFileURL
        }
        return targetURL.deletingLastPathComponent()
    }

    /// Extracts the shared CrossOver runner directory name (e.g., `"crossover-27.0.0.41303-fex"`)
    /// from `<launcher>/runner/bin -> .../runners/<runnerName>/CrossOver/bin`.
    public func sharedRunnerName(for appId: UInt32) -> String? {
        guard let shared = sharedRunnerRoot(for: appId) else { return nil }
        return Self.runnerName(fromSharedRoot: shared)
    }

    public static func runnerName(fromSharedRoot sharedRoot: URL) -> String {
        let last = sharedRoot.lastPathComponent
        if last.caseInsensitiveCompare("CrossOver") == .orderedSame {
            return sharedRoot.deletingLastPathComponent().lastPathComponent
        }
        return last
    }

    /// Inspects runner clone, APFS materialization, MoltenVK pipeline cache, and running state.
    public func inspect(manifest: GameManifest, installation: InstalledGame?) -> RunnerStackInspection {
        let appId = manifest.steamAppId ?? 0
        let runnerDir = runnerDirectory(for: appId)
        let shared = appId > 0 ? sharedRunnerRoot(for: appId) : nil
        let cloneExists = shared != nil && fs.directoryExists(at: runnerDir)

        var matMap: [String: Bool] = [:]
        for rel in manifest.runnerStack?.materializePaths ?? [] {
            let url = runnerDir.appendingPathComponent(rel)
            if isSymbolicLink(at: url) {
                matMap[rel] = false
            } else {
                matMap[rel] = fs.directoryExists(at: url)
            }
        }

        let cacheFmt = manifest.runnerStack?.moltenVKCacheFormat
        let cacheDir: URL? = manifest.runnerStack?.moltenVKCacheSubpath.flatMap { sub in
            darwinUserCacheDirectory?.appendingPathComponent(sub, isDirectory: true)
        }
        let activeCount = countMoltenVKCacheFiles(in: cacheDir, format: cacheFmt)
        let savedCacheDir = savedDirectory(for: appId).appendingPathComponent("mvk-cache", isDirectory: true)
        let savedCount = countMoltenVKCacheFiles(in: savedCacheDir, format: cacheFmt)

        let pattern = manifest.runnerStack?.runningProcessPattern ?? manifest.executable
        let running = runningCheck(pattern)

        let activeName = shared.map { Self.runnerName(fromSharedRoot: $0) }
        let matchedLabel: String?
        let isSupported: Bool
        switch manifest.runnerPayloads(forSharedRunnerName: activeName) {
        case .supported(let variant, _):
            matchedLabel = variant?.label
            isSupported = true
        case .unsupported:
            matchedLabel = nil
            isSupported = false
        }

        let supportsArm64D3DMetal: Bool = {
            guard let shared else { return false }
            let d3d12 = shared.appendingPathComponent("lib/apple_gptk/wine/aarch64-windows/d3d12.dll")
            let nvngx = shared.appendingPathComponent("lib/apple_gptk/wine/aarch64-unix/nvngx.so")
            return fs.fileExists(at: d3d12) && fs.fileExists(at: nvngx)
        }()

        return RunnerStackInspection(
            runnerCloneExists: cloneExists,
            runnerClonePath: runnerDir.path,
            sharedRunnerPath: shared?.path,
            materializedDirectories: matMap,
            moltenVKCacheFormat: cacheFmt,
            moltenVKCacheDirectory: cacheDir?.path,
            activeCacheFileCount: activeCount,
            savedCacheFileCount: savedCount,
            isGameRunning: running,
            activeRunnerName: activeName,
            matchedVariantLabel: matchedLabel,
            isRunnerSupported: isSupported,
            supportsArm64D3DMetal: supportsArm64D3DMetal
        )
    }

    // MARK: - FixStrategy

    public func status(for manifest: GameManifest, installation: InstalledGame) async -> FixStatus {
        guard let appId = manifest.steamAppId, !manifest.allPayloads.isEmpty else {
            return .notInstalled
        }
        let runnerDir = runnerDirectory(for: appId)
        guard fs.directoryExists(at: runnerDir) else {
            return .notInstalled
        }

        let shared = sharedRunnerRoot(for: appId)
        let activeName = shared.map { Self.runnerName(fromSharedRoot: $0) }
        let effectivePayloads: [FilePayload]
        switch manifest.runnerPayloads(forSharedRunnerName: activeName) {
        case .supported(_, let resolved):
            effectivePayloads = resolved
        case .unsupported(let active, let supportedLabels):
            return .error(Self.unsupportedRunnerMessage(
                title: manifest.title,
                activeRunnerName: active,
                supportedLabels: supportedLabels
            ))
        }

        var matched = 0
        var hasCustomOrOutdated = false
        var missingOrDiffers: [String] = []

        for payload in effectivePayloads {
            guard let dst = Self.destinationURL(
                for: payload,
                manifest: manifest,
                installation: installation,
                notProtonLaunchersDirectory: notProtonLaunchersDirectory,
                notProtonPluginsDirectory: notProtonPluginsDirectory
            ) else {
                missingOrDiffers.append("\(payload.destination) unavailable")
                continue
            }

            let expectedHash: String?
            if let pinned = payload.sha256 {
                expectedHash = pinned.lowercased()
            } else {
                let src = resolveSourceURL(for: payload)
                if fs.fileExists(at: src) {
                    expectedHash = try? fs.sha256Hex(at: src).lowercased()
                } else {
                    expectedHash = nil
                }
            }

            guard fs.fileExists(at: dst) else {
                missingOrDiffers.append("\(payload.destination) missing")
                continue
            }
            do {
                let actual = try fs.sha256Hex(at: dst).lowercased()
                if let expectedHash, actual == expectedHash {
                    matched += 1
                } else {
                    if let shared, let stockURL = stockPath(for: payload, sharedRunner: shared),
                       fs.fileExists(at: stockURL),
                       let stockHash = try? fs.sha256Hex(at: stockURL).lowercased(),
                       stockHash == actual {
                        // Stock NotProton file, not an outdated Athena deployment
                    } else {
                        hasCustomOrOutdated = true
                    }
                    // With no pinned hash and no downloaded payload there is nothing to compare
                    // with. That is not an error: applying the fix fetches the payload.
                    missingOrDiffers.append(
                        expectedHash == nil
                            ? DeclarativeManifestStrategy.cannotCheckReason(for: payload)
                            : "\(payload.destination) differs"
                    )
                }
            } catch {
                return .error("Failed to hash \(payload.destination): \(error.localizedDescription)")
            }
        }

        if matched == effectivePayloads.count { return .installed }
        if matched == 0 && !hasCustomOrOutdated { return .notInstalled }
        return .partiallyInstalled(reason: summarizeIssues(missingOrDiffers))
    }

    public func install(manifest: GameManifest, installation: InstalledGame) async -> FixOperationResult {
        guard let appId = manifest.steamAppId, !manifest.allPayloads.isEmpty else {
            return FixOperationResult(succeeded: false, message: "Manifest \(manifest.id) declares no runner-stack payloads.")
        }

        let pattern = manifest.runnerStack?.runningProcessPattern ?? manifest.executable
        if runningCheck(pattern) {
            return FixOperationResult(
                succeeded: false,
                message: "\(manifest.title) is currently running; quit the game before installing or updating the runner stack."
            )
        }

        let runnerDir = runnerDirectory(for: appId)
        guard let shared = sharedRunnerRoot(for: appId), fs.directoryExists(at: runnerDir) else {
            return FixOperationResult(
                succeeded: false,
                message: "NotProton per-game runner clone not found at \(runnerDir.path). Configure Steam to use \(manifest.recommendedCompatTool?.label ?? "NotProton FEX") and launch the game once so NotProton creates its runner clone, then retry."
            )
        }

        let activeName = Self.runnerName(fromSharedRoot: shared)
        let matchedVariant: RunnerStackVariant?
        let effectivePayloads: [FilePayload]
        switch manifest.runnerPayloads(forSharedRunnerName: activeName) {
        case .supported(let variant, let resolved):
            matchedVariant = variant
            effectivePayloads = resolved
        case .unsupported(let active, let supportedLabels):
            return FixOperationResult(
                succeeded: false,
                message: Self.unsupportedRunnerMessage(
                    title: manifest.title,
                    activeRunnerName: active,
                    supportedLabels: supportedLabels
                )
            )
        }

        // Verify all source binaries exist and match pinned SHA-256 BEFORE touching disk.
        var resolvedSources: [(payload: FilePayload, src: URL, srcHash: String)] = []
        var knownHashes: Set<String> = []
        for payload in effectivePayloads {
            let src = resolveSourceURL(for: payload)
            guard fs.fileExists(at: src) else {
                return FixOperationResult(
                    succeeded: false,
                    message: "Missing runtime payload '\(payload.source)'. Download the verified stack or run scripts/stage-msfs2024-stack.sh."
                )
            }
            do {
                let srcHash = try fs.sha256Hex(at: src).lowercased()
                if let expected = payload.sha256, !payload.matchesPinnedChecksum(srcHash) {
                    return FixOperationResult(
                        succeeded: false,
                        message: "Checksum mismatch for \(payload.source): expected \(expected.prefix(12)), got \(srcHash.prefix(12))."
                    )
                }
                knownHashes.insert(srcHash)
                resolvedSources.append((payload, src, srcHash))
            } catch {
                return FixOperationResult(succeeded: false, message: "Failed to hash \(payload.source): \(error.localizedDescription)")
            }
        }

        // 1. Materialize any symlinked runner subdirectories (e.g., lib/aarch64) via APFS clone.
        for rel in manifest.runnerStack?.materializePaths ?? [] {
            let matResult = await materializeRunnerSubdir(rel, in: runnerDir)
            if !matResult.succeeded {
                return matResult
            }
        }

        // 2. Preserve MoltenVK pipeline cache files before replacing binaries.
        await saveMoltenVKCache(manifest: manifest, appId: appId)

        // 3. Deploy every payload atomically with symlink/boundary guards and post-copy SHA-256 verification.
        var changedCount = 0
        let savedDir = savedDirectory(for: appId)
        for item in resolvedSources {
            let payload = item.payload
            guard let dst = Self.destinationURL(
                for: payload,
                manifest: manifest,
                installation: installation,
                notProtonLaunchersDirectory: notProtonLaunchersDirectory,
                notProtonPluginsDirectory: notProtonPluginsDirectory
            ) else {
                return FixOperationResult(
                    succeeded: false,
                    message: "Cannot resolve destination for \(payload.destination) (Wine prefix missing — launch the game once via Steam first)."
                )
            }

            let boundaryRoot = boundaryDirectory(for: payload.resolvedTargetScope, appId: appId, installation: installation)
            if let boundaryError = validateTarget(dst, inside: boundaryRoot) {
                return FixOperationResult(succeeded: false, message: boundaryError)
            }

            if fs.fileExists(at: dst),
               let currentHash = try? fs.sha256Hex(at: dst).lowercased() {
                if currentHash == item.srcHash {
                    continue
                }
                preserveUnknownFileIfNeeded(
                    at: dst,
                    currentHash: currentHash,
                    payload: payload,
                    knownHashes: knownHashes,
                    sharedRunner: shared,
                    savedDir: savedDir
                )
            }

            do {
                try fs.copyItem(from: item.src, to: dst)
                let verified = try fs.sha256Hex(at: dst).lowercased()
                guard verified == item.srcHash else {
                    return FixOperationResult(
                        succeeded: false,
                        message: "Post-copy verification failed for \(payload.destination)."
                    )
                }
                changedCount += 1
            } catch {
                return FixOperationResult(
                    succeeded: false,
                    message: "Failed to install \(payload.destination): \(error.localizedDescription)"
                )
            }
        }

        // 4. Restore matching MoltenVK pipeline cache files if absent.
        let restoredCache = await restoreMoltenVKCache(manifest: manifest, appId: appId)

        // 5. Record runner-scoped payloads + stock shared-runner hashes for NotProton's prelaunch
        // auto-heal hook so a NotProton update that refreshes `launchers/<appId>/runner/` restores
        // our verified stack automatically only while the underlying stock binaries still match.
        try? writePrelaunchManifest(
            appId: appId,
            activeRunnerName: activeName,
            sharedRunner: shared,
            materializePaths: manifest.runnerStack?.materializePaths ?? [],
            resolvedSources: resolvedSources
        )

        let cacheNote = restoredCache > 0 ? " Restored \(restoredCache) saved MoltenVK cache file(s)." : ""
        let variantNote = matchedVariant.map { " [\($0.label)]" } ?? ""
        return FixOperationResult(
            succeeded: true,
            message: "Installed \(manifest.title) runner stack\(variantNote) (\(changedCount) updated, \(effectivePayloads.count) verified).\(cacheNote)"
        )
    }

    public func restore(manifest: GameManifest, installation: InstalledGame) async -> FixOperationResult {
        guard let appId = manifest.steamAppId else {
            return FixOperationResult(succeeded: false, message: "Manifest \(manifest.id) has no steamAppId.")
        }

        let pattern = manifest.runnerStack?.runningProcessPattern ?? manifest.executable
        if runningCheck(pattern) {
            return FixOperationResult(
                succeeded: false,
                message: "\(manifest.title) is currently running; quit the game before restoring stock NotProton files."
            )
        }

        // Remove the prelaunch auto-heal manifest so NotProton does not re-apply our stack after restore.
        try? fs.removeItem(at: prelaunchManifestURL(for: appId))

        let runnerDir = runnerDirectory(for: appId)
        guard let shared = sharedRunnerRoot(for: appId), fs.directoryExists(at: runnerDir) else {
            return FixOperationResult(succeeded: true, message: "No NotProton runner clone found for \(manifest.title); nothing to restore.")
        }

        await saveMoltenVKCache(manifest: manifest, appId: appId)

        var restoredCount = 0
        let materializedSet = Set(manifest.runnerStack?.materializePaths ?? [])

        // Deduplicate by (scope, destination) across all declared variants so stock restore works
        // cleanly even if the user switched runners before restoring.
        var seenTargets: Set<String> = []
        let uniquePayloads = manifest.allPayloads.filter { payload in
            seenTargets.insert("\(payload.resolvedTargetScope.rawValue):\(payload.destination)").inserted
        }

        for payload in uniquePayloads {
            guard let dst = Self.destinationURL(
                for: payload,
                manifest: manifest,
                installation: installation,
                notProtonLaunchersDirectory: notProtonLaunchersDirectory,
                notProtonPluginsDirectory: notProtonPluginsDirectory
            ) else { continue }

            // If destination is inside a still-symlinked materialized dir, it is already stock.
            if payload.resolvedTargetScope == .notProtonRunner {
                let insideSymlinkedMat = materializedSet.contains { rel in
                    payload.destination.hasPrefix(rel + "/") && isSymbolicLink(at: runnerDir.appendingPathComponent(rel))
                }
                if insideSymlinkedMat { continue }
            }

            let boundaryRoot = boundaryDirectory(for: payload.resolvedTargetScope, appId: appId, installation: installation)
            if let boundaryError = validateTarget(dst, inside: boundaryRoot) {
                return FixOperationResult(succeeded: false, message: boundaryError)
            }

            guard let stock = stockPath(for: payload, sharedRunner: shared), fs.fileExists(at: stock) else {
                // Fall back to .athena-original backup if this wasn't a stock runner file.
                let backup = URL(fileURLWithPath: dst.path + DeclarativeManifestStrategy.backupSuffix)
                if fs.fileExists(at: backup) {
                    do {
                        try fs.moveItem(from: backup, to: dst)
                        restoredCount += 1
                    } catch {
                        return FixOperationResult(succeeded: false, message: "Failed to restore \(payload.destination): \(error.localizedDescription)")
                    }
                }
                continue
            }

            do {
                let wantHash = try fs.sha256Hex(at: stock).lowercased()
                if fs.fileExists(at: dst),
                   let curHash = try? fs.sha256Hex(at: dst).lowercased(),
                   curHash == wantHash {
                    continue
                }
                try fs.copyItem(from: stock, to: dst)
                restoredCount += 1
            } catch {
                return FixOperationResult(
                    succeeded: false,
                    message: "Failed to restore stock \(payload.destination): \(error.localizedDescription)"
                )
            }
        }

        return FixOperationResult(
            succeeded: true,
            message: restoredCount == 0
                ? "\(manifest.title) runner stack already matches stock NotProton."
                : "Restored \(restoredCount) stock NotProton file(s) for \(manifest.title)."
        )
    }

    // MARK: - Helpers

    private func stockPath(for payload: FilePayload, sharedRunner: URL) -> URL? {
        switch payload.resolvedTargetScope {
        case .notProtonRunner:
            return sharedRunner.appendingPathComponent(payload.destination)
        case .winePrefix:
            let base = URL(fileURLWithPath: payload.destination).lastPathComponent
            return sharedRunner
                .appendingPathComponent("lib/wine/aarch64-windows", isDirectory: true)
                .appendingPathComponent(base)
        case .gameDirectory, .notProtonPlugin:
            return nil
        }
    }

    private func boundaryDirectory(
        for scope: PayloadTargetScope,
        appId: UInt32,
        installation: InstalledGame
    ) -> URL? {
        switch scope {
        case .gameDirectory: return installation.installDirectory
        case .notProtonRunner: return runnerDirectory(for: appId)
        case .winePrefix: return installation.compatDataPrefix?.appendingPathComponent("drive_c", isDirectory: true)
        case .notProtonPlugin: return notProtonPluginsDirectory
        }
    }

    private func isSymbolicLink(at url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attrs[.type] as? FileAttributeType else {
            return false
        }
        return type == .typeSymbolicLink
    }

    private func validateTarget(_ target: URL, inside boundary: URL?) -> String? {
        guard let boundary else {
            return "Target boundary directory is missing for \(target.path)."
        }
        if isSymbolicLink(at: target) {
            return "Refusing to write through symlink at \(target.path)."
        }
        let parent = target.deletingLastPathComponent()
        guard fs.directoryExists(at: parent) else {
            return "Missing target directory \(parent.path)."
        }
        let resolvedParent = parent.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedBoundary = boundary.resolvingSymlinksInPath().standardizedFileURL.path
        if resolvedParent != resolvedBoundary && !resolvedParent.hasPrefix(resolvedBoundary + "/") {
            return "Refusing to write outside runner/prefix boundary: \(parent.path) resolves to \(resolvedParent)."
        }
        return nil
    }

    private func materializeRunnerSubdir(_ rel: String, in runnerDir: URL) async -> FixOperationResult {
        let dirURL = runnerDir.appendingPathComponent(rel)
        guard isSymbolicLink(at: dirURL) else {
            return FixOperationResult(succeeded: true, message: "Already materialized.")
        }
        guard let linkTarget = try? FileManager.default.destinationOfSymbolicLink(atPath: dirURL.path) else {
            return FixOperationResult(succeeded: false, message: "Cannot read symlink at \(dirURL.path).")
        }
        let resolvedSource: URL
        if linkTarget.hasPrefix("/") {
            resolvedSource = URL(fileURLWithPath: linkTarget)
        } else {
            resolvedSource = dirURL.deletingLastPathComponent().appendingPathComponent(linkTarget).standardizedFileURL
        }

        let backupLink = URL(fileURLWithPath: dirURL.path + ".shared-link")
        do {
            if isSymbolicLink(at: backupLink) || fs.fileExists(at: backupLink) {
                try FileManager.default.removeItem(at: backupLink)
            }
            try FileManager.default.moveItem(at: dirURL, to: backupLink)
        } catch {
            return FixOperationResult(succeeded: false, message: "Failed to move symlink \(dirURL.path): \(error.localizedDescription)")
        }

        let stagedDir = URL(fileURLWithPath: dirURL.path + ".athena-stage-\(UUID().uuidString)")
        try? FileManager.default.removeItem(at: stagedDir)

        // Prefer APFS clone (`cp -c -R`) into a sibling staging path, falling back to regular
        // recursive copy if not on APFS. Only swap into `dirURL` once the copy succeeds completely.
        let cloneRes = await processRunner.run(
            executable: "/bin/cp",
            arguments: ["-c", "-R", resolvedSource.path, stagedDir.path],
            environment: [:]
        )
        if cloneRes.exitCode != 0 {
            try? FileManager.default.removeItem(at: stagedDir)
            do {
                try FileManager.default.copyItem(at: resolvedSource, to: stagedDir)
            } catch {
                try? FileManager.default.removeItem(at: stagedDir)
                // Restore original symlink on failure so runner stays healthy.
                try? FileManager.default.moveItem(at: backupLink, to: dirURL)
                return FixOperationResult(
                    succeeded: false,
                    message: "Failed to materialize \(rel) into per-game runner clone: \(error.localizedDescription)"
                )
            }
        }
        do {
            try FileManager.default.moveItem(at: stagedDir, to: dirURL)
        } catch {
            try? FileManager.default.removeItem(at: stagedDir)
            try? FileManager.default.moveItem(at: backupLink, to: dirURL)
            return FixOperationResult(
                succeeded: false,
                message: "Failed to activate materialized \(rel) in per-game runner clone: \(error.localizedDescription)"
            )
        }
        return FixOperationResult(succeeded: true, message: "Materialized \(rel) via APFS clone.")
    }

    private func preserveUnknownFileIfNeeded(
        at dst: URL,
        currentHash: String,
        payload: FilePayload,
        knownHashes: Set<String>,
        sharedRunner: URL,
        savedDir: URL
    ) {
        if knownHashes.contains(currentHash) { return }
        if let stock = stockPath(for: payload, sharedRunner: sharedRunner),
           fs.fileExists(at: stock),
           let stockHash = try? fs.sha256Hex(at: stock).lowercased(),
           stockHash == currentHash {
            return
        }
        let savedName = "\(currentHash.prefix(8))-\(dst.lastPathComponent)"
        let savedPath = savedDir.appendingPathComponent(savedName)
        if !fs.fileExists(at: savedPath) {
            try? fs.copyItem(from: dst, to: savedPath)
        }
    }

    private func countMoltenVKCacheFiles(in directory: URL?, format: String?) -> Int {
        guard let directory, fs.directoryExists(at: directory),
              let files = try? fs.contentsOfDirectory(at: directory) else {
            return 0
        }
        return files.filter { url in
            let name = url.lastPathComponent
            guard name.hasPrefix("moltenvk-") && name.hasSuffix(".bin") else { return false }
            if let format, !format.isEmpty {
                return name.contains("-\(format)-")
            }
            return true
        }.count
    }

    private func saveMoltenVKCache(manifest: GameManifest, appId: UInt32) async {
        guard let subpath = manifest.runnerStack?.moltenVKCacheSubpath,
              let cacheDir = darwinUserCacheDirectory?.appendingPathComponent(subpath, isDirectory: true),
              fs.directoryExists(at: cacheDir),
              let items = try? fs.contentsOfDirectory(at: cacheDir) else {
            return
        }
        let savedCacheDir = savedDirectory(for: appId).appendingPathComponent("mvk-cache", isDirectory: true)
        try? fs.createDirectory(at: savedCacheDir)

        for item in items {
            let name = item.lastPathComponent
            guard name.hasPrefix("moltenvk-") && name.hasSuffix(".bin") else { continue }
            let dst = savedCacheDir.appendingPathComponent(name)
            try? fs.removeItem(at: dst)
            let res = await processRunner.run(
                executable: "/bin/cp",
                arguments: ["-c", "-p", item.path, dst.path],
                environment: [:]
            )
            if res.exitCode != 0 {
                try? fs.copyItem(from: item, to: dst)
            }
        }
    }

    private func restoreMoltenVKCache(manifest: GameManifest, appId: UInt32) async -> Int {
        guard let format = manifest.runnerStack?.moltenVKCacheFormat, !format.isEmpty,
              let subpath = manifest.runnerStack?.moltenVKCacheSubpath,
              let cacheDir = darwinUserCacheDirectory?.appendingPathComponent(subpath, isDirectory: true) else {
            return 0
        }
        let savedCacheDir = savedDirectory(for: appId).appendingPathComponent("mvk-cache", isDirectory: true)
        guard fs.directoryExists(at: savedCacheDir) else { return 0 }

        // If matching cache files already exist in active cache dir, nothing to restore.
        if countMoltenVKCacheFiles(in: cacheDir, format: format) > 0 {
            return 0
        }

        guard let savedItems = try? fs.contentsOfDirectory(at: savedCacheDir) else { return 0 }
        try? fs.createDirectory(at: cacheDir)
        var restored = 0
        for item in savedItems {
            let name = item.lastPathComponent
            guard name.hasPrefix("moltenvk-"), name.hasSuffix(".bin"), name.contains("-\(format)-") else {
                continue
            }
            let dst = cacheDir.appendingPathComponent(name)
            let res = await processRunner.run(
                executable: "/bin/cp",
                arguments: ["-c", "-p", item.path, dst.path],
                environment: [:]
            )
            if res.exitCode == 0 {
                restored += 1
            } else if (try? fs.copyItem(from: item, to: dst)) != nil {
                restored += 1
            }
        }
        return restored
    }

    private func writePrelaunchManifest(
        appId: UInt32,
        activeRunnerName: String,
        sharedRunner: URL,
        materializePaths: [String],
        resolvedSources: [(payload: FilePayload, src: URL, srcHash: String)]
    ) throws {
        var lines: [String] = [
            "# Athena Patch prelaunch runner-stack manifest (auto-generated; do not edit)",
            "RUNNER\t\(activeRunnerName)",
        ]
        for rel in materializePaths {
            lines.append("MAT\t\(rel)")
        }
        for item in resolvedSources where item.payload.resolvedTargetScope == .notProtonRunner {
            let stockHash: String
            if let stockURL = stockPath(for: item.payload, sharedRunner: sharedRunner),
               fs.fileExists(at: stockURL),
               let hash = try? fs.sha256Hex(at: stockURL).lowercased() {
                stockHash = hash
            } else {
                stockHash = "-"
            }
            lines.append("FILE\t\(item.payload.destination)\t\(item.src.path)\t\(item.srcHash)\t\(stockHash)")
        }
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        try fs.writeDataAtomically(data, to: prelaunchManifestURL(for: appId))
    }

    public static func unsupportedRunnerMessage(
        title: String,
        activeRunnerName: String,
        supportedLabels: [String]
    ) -> String {
        let supported = supportedLabels.joined(separator: ", ")
        return "\(title) is currently configured for NotProton runner '\(activeRunnerName)', which does not have a verified Wine/FEX overlay yet (supported: \(supported)). Switch Compatibility in Steam to a supported runner to avoid Wine protocol mismatches."
    }

    private func summarizeIssues(_ issues: [String]) -> String {
        if issues.count <= 3 {
            return issues.joined(separator: "; ")
        }
        let prefix = issues.prefix(3).joined(separator: "; ")
        return "\(prefix) (+\(issues.count - 3) more)"
    }
}
