// AthenaPatchInterface -- Manages Athena Patch's own NotProton plugin (`athena-engine.dylib` + `athena.conf`).
// Coexists cleanly alongside any existing MacGameFix (`mgf-engine.dylib` / `mgf-shared.conf`) installation.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum AthenaHookStatus: Equatable, Sendable {
    /// NotProton is not installed, or its `plugin-host.dylib` is gone, so no plugin can load.
    case notProtonMissing
    /// NotProton is older than `NotProtonRequirement.minimumVersion`. `hookInstalled` says whether
    /// `athena-engine.dylib` is nevertheless in place and loadable (a plugin host is present), as on
    /// a NotProton development build that still reports the previous version.
    case notProtonOutdated(installedVersion: String, hookInstalled: Bool)
    case sourceMissing(expectedPath: String)
    case notInstalled(legacyMGFActive: Bool)
    case updateAvailable(installedPrefix: String?, availablePrefix: String, confNeedsUpdate: Bool)
    case upToDate(sha256Prefix: String)

    /// Whether `athena-engine.dylib` is in NotProton's plugins folder, whether or not it is current.
    /// The activation token is chosen from `AthenaHookManager.hookPresence()`, not from this.
    public var isInstalled: Bool {
        switch self {
        case .upToDate, .updateAvailable:
            return true
        case .notProtonOutdated(_, let hookInstalled):
            return hookInstalled
        case .notProtonMissing, .sourceMissing, .notInstalled:
            return false
        }
    }

    /// Whether the hook can be installed or updated automatically right now (NotProton is ready,
    /// and the hook is missing, uncached, or differs from the available build).
    ///
    /// `.updateAvailable` only means the installed file differs from the build on this Mac, not
    /// that the build is newer, so act on it only when the user asked for a change, as Apply does.
    public var needsInstallOrUpdate: Bool {
        switch self {
        case .notInstalled, .sourceMissing, .updateAvailable:
            return true
        case .upToDate, .notProtonMissing, .notProtonOutdated:
            return false
        }
    }

    /// Whether NotProton is ready and no Athena hook is installed at all. This is the only state
    /// in which the hook may be installed without the user asking: an installed hook is never
    /// replaced behind their back.
    public var needsFirstInstall: Bool {
        switch self {
        case .notInstalled, .sourceMissing:
            return true
        case .updateAvailable, .upToDate, .notProtonMissing, .notProtonOutdated:
            return false
        }
    }
}

/// Which runtime hooks are in NotProton's plugins folder.
///
/// NotProton switches a plugin on only when Steam's Launch Options set the variable named after
/// that plugin's own section, so `NOTPROTON_MGF_ENGINE=1` loads MacGameFix's engine and nothing
/// else. This decides which activation token Athena writes and which existing tokens count.
public struct RuntimeHookPresence: Equatable, Sendable {
    /// `athena-engine.dylib` is installed.
    public let athena: Bool
    /// MacGameFix's `mgf-engine.dylib` is installed.
    public let legacy: Bool

    public init(athena: Bool, legacy: Bool) {
        self.athena = athena
        self.legacy = legacy
    }

    /// Whether Launch Options should carry Athena's activation token: always, unless MacGameFix's
    /// engine is the only hook installed. With neither installed, Athena's is the one that is
    /// about to be.
    public var prefersAthenaToken: Bool {
        athena || !legacy
    }
}

public struct AthenaHookManager: Sendable {
    public static let dylibName = "athena-engine.dylib"
    public static let confName = "athena.conf"
    public static let envToken = "NOTPROTON_ATHENA_ENGINE"
    /// MacGameFix's engine hook and its activation token, which Athena still recognises when installed.
    public static let legacyDylibName = "mgf-engine.dylib"
    public static let legacyEnvToken = "NOTPROTON_MGF_ENGINE"

    /// Early FEX / Wine / Windows PE DLL (DXVK, vkd3d-proton) variables read before `npload.so`
    /// loads `athena-engine.dylib` on FEX runners (Windows PE DLLs read Wine's PEB snapshot of
    /// `environ`, which is created before `npload.so` runs; Mach-O `libMoltenVK.dylib` reads POSIX
    /// `getenv()` after `athena-engine.dylib` applies `2537590.env`).
    /// Exported directly via NotProton's per-game `plugins/athena-<appId>.conf` (`env =` lines, max 16)
    /// while `WINEDLLOVERRIDES` goes into `overrides =`.
    public static let earlyFEXEnvKeys: [String] = [
        "DXVK_RELAX_FEATURES",
        "VKD3D_CONFIG",
        "VKD3D_DISABLE_EXTENSIONS",
        "VKD3D_FEATURE_LEVEL",
        "VKD3D_SHADER_MODEL",
        "HB_VKD3D_GS_FASTFAIL",
        "FEX_DYNAMICL1CACHE",
        "HB_FEX_MAPJIT",
        "HB_FEX_SMC_DEFER_CALLRET",
        "HB_FEX_SMC_HOT_MAXINST",
        "HB_FEX_SMC_RETIRE",
        "HB_FEX_SMC_SKIP_SAME",
        "HB_FEX_VM_FASTPATH",
        "HB_FAULT_FASTPATH",
        "HB_LOCAL_TIMER",
        "MTL_HUD_ENABLED",
        "HB_FAULTSTAT",
    ]

    public static func profileConfToken(for appId: UInt32) -> String {
        "NOTPROTON_ATHENA_\(appId)"
    }

    public static func profileConfFileName(for appId: UInt32) -> String {
        "athena-\(appId).conf"
    }

    public static func prelaunchScriptFileName(for appId: UInt32) -> String {
        "athena-prelaunch-\(appId).sh"
    }

    private let fs: FileSystemProtocol
    private let home: URL
    private let runtimeBuildDirectory: URL
    private let fallbackCacheDirectory: URL?

    public init(
        runtimeBuildDirectory: URL,
        fallbackCacheDirectory: URL? = nil,
        home: URL = AthenaIdentity.homeDirectory(),
        fs: FileSystemProtocol = LocalFileSystem()
    ) {
        self.runtimeBuildDirectory = runtimeBuildDirectory
        self.fallbackCacheDirectory = fallbackCacheDirectory
        self.home = home
        self.fs = fs
    }

    public var notProtonDirectory: URL {
        NotProtonRequirement.notProtonDirectory(home: home)
    }

    public var pluginsDirectory: URL {
        notProtonDirectory.appendingPathComponent("plugins", isDirectory: true)
    }

    public var installedDylibURL: URL {
        pluginsDirectory.appendingPathComponent(Self.dylibName)
    }

    public var installedConfURL: URL {
        pluginsDirectory.appendingPathComponent(Self.confName)
    }

    public var builtDylibURL: URL {
        let primary = runtimeBuildDirectory.appendingPathComponent(Self.dylibName)
        if fs.fileExists(at: primary) { return primary }
        if let fallback = fallbackCacheDirectory {
            let cached = fallback.appendingPathComponent(Self.dylibName)
            if fs.fileExists(at: cached) { return cached }
        }
        let legacy = runtimeBuildDirectory.appendingPathComponent(Self.legacyDylibName)
        if fs.fileExists(at: legacy) { return legacy }
        return primary
    }

    /// Generates the canonical NotProton plugin descriptor for Athena Patch.
    /// Scoped to `tools = notproton-*` so all NotProton runners (CrossOver 26.3, Preview FEX, Preview Rosetta)
    /// can load per-game Athena `.env` profiles automatically.
    public static func renderPluginConf() -> String {
        """
        # Managed by Athena Patch Interface. Do not edit manually; reinstall or update from Athena Patch.
        [\(envToken)]
        label = Athena Patch Runtime & Engine Fixes
        group = Athena Patch / Runtime
        description = Loads per-game Athena Patch .env profiles before D3DMetal starts and arms Apple Silicon Wine/Rosetta fixes.
        improves = 2483190 Loads Athena Patch .env profile, fixes online sessions and timer thread spin.
        on = 1
        inject = 1
        requires = Library/Application Support/notproton/plugins/\(dylibName)
        tools = notproton-*

        """
    }

    /// Which runtime hooks are in NotProton's plugins folder. Checks two files and hashes nothing.
    public func hookPresence() -> RuntimeHookPresence {
        RuntimeHookPresence(
            athena: fs.fileExists(at: installedDylibURL),
            legacy: fs.fileExists(at: pluginsDirectory.appendingPathComponent(Self.legacyDylibName))
        )
    }

    /// Why NotProton cannot load Athena's plugins on this Mac, with what the user should do about
    /// it, or `nil` when it can.
    public var notProtonFailureMessage: String? {
        NotProtonRequirement.probe(home: home, fs: fs).failureMessage
    }

    /// Whether installing the hook is held up only by `athena-engine.dylib` not being on this Mac:
    /// NotProton can load it, but there is no local build and no downloaded copy.
    public var needsSourceDownload: Bool {
        NotProtonRequirement.probe(home: home, fs: fs).failureMessage == nil && !fs.fileExists(at: builtDylibURL)
    }

    public func status() -> AthenaHookStatus {
        let notProton = NotProtonRequirement.probe(home: home, fs: fs)
        switch notProton.status {
        case .notInstalled, .pluginHostMissing:
            return .notProtonMissing
        case .outdated(let installed):
            // Still report the hook, so the activation token frontends show and write stays the
            // one that works on this Mac.
            return .notProtonOutdated(
                installedVersion: installed,
                hookInstalled: notProton.pluginHostPresent && fs.fileExists(at: installedDylibURL)
            )
        case .supported, .unverified:
            break
        }

        let dylibInstalled = fs.fileExists(at: installedDylibURL)
        let confMatches = isConfUpToDate()
        let srcURL = builtDylibURL
        let srcExists = fs.fileExists(at: srcURL)

        if !dylibInstalled {
            if !srcExists {
                return .sourceMissing(expectedPath: srcURL.path)
            }
            let legacyPresent = fs.fileExists(at: pluginsDirectory.appendingPathComponent(Self.legacyDylibName))
            return .notInstalled(legacyMGFActive: legacyPresent)
        }

        let installedHash = try? fs.sha256Hex(at: installedDylibURL)
        if srcExists, let builtHash = try? fs.sha256Hex(at: srcURL) {
            let dylibMatches = installedHash?.lowercased() == builtHash.lowercased()
            if dylibMatches && confMatches {
                return .upToDate(sha256Prefix: String(builtHash.prefix(8)))
            }
            return .updateAvailable(
                installedPrefix: installedHash.map { String($0.prefix(8)) },
                availablePrefix: String(builtHash.prefix(8)),
                confNeedsUpdate: !confMatches
            )
        }

        if let installedHash, confMatches {
            return .upToDate(sha256Prefix: String(installedHash.prefix(8)))
        }
        return .updateAvailable(
            installedPrefix: installedHash.map { String($0.prefix(8)) },
            availablePrefix: installedHash.map { String($0.prefix(8)) } ?? "unknown",
            confNeedsUpdate: !confMatches
        )
    }

    /// Atomically installs or updates `athena-engine.dylib` and `athena.conf` in NotProton's plugins folder.
    /// Never modifies or deletes third-party plugins (such as MacGameFix's `mgf-engine.dylib` / `mgf-shared.conf`).
    public func installOrUpdate() throws -> FixOperationResult {
        if let failure = NotProtonRequirement.probe(home: home, fs: fs).failureMessage {
            return FixOperationResult(succeeded: false, message: failure)
        }

        let srcURL = builtDylibURL
        guard fs.fileExists(at: srcURL) else {
            return FixOperationResult(
                succeeded: false,
                message: "\(Self.dylibName) was not found at \(srcURL.path). Download the release payloads (`\(AthenaIdentity.cliName) fetch-payloads`) or build it with `bash scripts/build-engine.sh`."
            )
        }

        try fs.createDirectory(at: pluginsDirectory)
        try fs.copyItem(from: srcURL, to: installedDylibURL)

        let confData = Data(Self.renderPluginConf().utf8)
        try fs.writeDataAtomically(confData, to: installedConfURL)

        let hashPrefix = (try? fs.sha256Hex(at: installedDylibURL)).map { String($0.prefix(8)) } ?? "ok"
        return FixOperationResult(
            succeeded: true,
            message: "Installed \(Self.dylibName) (\(hashPrefix)) and registered \(Self.confName) in NotProton."
        )
    }

    /// A caution to show after saving a change for `manifest`, when its fix relies on NotProton
    /// plugins and NotProton is missing, broken or older than `NotProtonRequirement.minimumVersion`.
    /// `nil` when the game does not rely on plugins or NotProton is usable.
    public func notProtonPluginWarning(for manifest: GameManifest) -> String? {
        manifest.reliesOnNotProtonPlugins ? notProtonPluginWarning(subject: manifest.title) : nil
    }

    /// The same caution for a change that always relies on NotProton plugins, whatever the game:
    /// an `.env` profile is only ever applied by the runtime hook.
    public func notProtonPluginWarning(subject: String) -> String? {
        NotProtonRequirement.probe(home: home, fs: fs).pluginDependencyWarning(subject: subject)
    }

    public func installedProfileConfURL(for appId: UInt32) -> URL {
        pluginsDirectory.appendingPathComponent(Self.profileConfFileName(for: appId))
    }

    public func installedPrelaunchScriptURL(for appId: UInt32) -> URL {
        pluginsDirectory.appendingPathComponent(Self.prelaunchScriptFileName(for: appId))
    }

    /// Generates the executable NotProton `prelaunch` script that auto-heals a `.runnerStack` title's
    /// per-game runner clone after a NotProton update or compatibility-tool refresh wipes `runner/`.
    /// Refuses to modify any runner whose shared CrossOver directory name does not match the
    /// `RUNNER` entry recorded in `launchers/<appId>/athena-runner-stack.tsv`.
    public static func renderRunnerPrelaunchScript(appId: UInt32) -> String {
        """
        #!/bin/sh
        # Managed by Athena Patch Interface. Do not edit manually.
        # Auto-heals launchers/\(appId)/runner/ after a NotProton update refreshes the per-game clone.
        set -eu

        LAUNCHER_DIR="$HOME/Library/Application Support/notproton/launchers/\(appId)"
        MANIFEST="$LAUNCHER_DIR/athena-runner-stack.tsv"
        RUNNER_DIR="$LAUNCHER_DIR/runner"

        [ -f "$MANIFEST" ] || exit 0
        [ -d "$RUNNER_DIR" ] || exit 0
        [ -L "$RUNNER_DIR/bin" ] || exit 0

        LINK_TARGET=$(/usr/bin/readlink "$RUNNER_DIR/bin" 2>/dev/null || true)
        [ -n "$LINK_TARGET" ] || exit 0
        case "$LINK_TARGET" in
          /*) BIN_ABS="$LINK_TARGET" ;;
          *)  BIN_ABS="$RUNNER_DIR/$LINK_TARGET" ;;
        esac

        SHARED_ROOT=$(/usr/bin/dirname "$BIN_ABS")
        BASE_NAME=$(/usr/bin/basename "$SHARED_ROOT")
        case "$BASE_NAME" in
          [Cc]ross[Oo]ver)
            ACTIVE_RUNNER=$(/usr/bin/basename "$(/usr/bin/dirname "$SHARED_ROOT")")
            ;;
          *)
            ACTIVE_RUNNER="$BASE_NAME"
            ;;
        esac

        TAB=$(printf '\\t')
        EXPECTED_RUNNER=""
        while IFS="$TAB" read -r kind col1 _rest; do
          if [ "$kind" = "RUNNER" ]; then
            EXPECTED_RUNNER="$col1"
            break
          fi
        done < "$MANIFEST"

        if [ -z "$EXPECTED_RUNNER" ] || [ "$ACTIVE_RUNNER" != "$EXPECTED_RUNNER" ]; then
          echo "[athena-prelaunch] Skipping runner stack auto-heal for \(appId): active runner '$ACTIVE_RUNNER' != '$EXPECTED_RUNNER'"
          exit 0
        fi

        RESOLVED_RUNNER=$(cd -P "$RUNNER_DIR" 2>/dev/null && pwd -P)
        [ -n "$RESOLVED_RUNNER" ] || exit 0

        MATERIALIZED=0
        HEALED=0

        while IFS="$TAB" read -r kind col1 col2 col3; do
          case "$kind" in
            ""|\\#*|RUNNER)
              continue
              ;;
            MAT)
              rel="$col1"
              case "$rel" in
                ""|/*|..|../*|*/..|*/../*) continue ;;
              esac
              MAT_PATH="$RUNNER_DIR/$rel"
              if [ -L "$MAT_PATH" ]; then
                MAT_LINK=$(/usr/bin/readlink "$MAT_PATH" 2>/dev/null || true)
                [ -n "$MAT_LINK" ] || continue
                case "$MAT_LINK" in
                  /*) MAT_SRC="$MAT_LINK" ;;
                  *)  MAT_SRC="$(/usr/bin/dirname "$MAT_PATH")/$MAT_LINK" ;;
                esac
                BACKUP_LINK="${MAT_PATH}.shared-link"
                /bin/rm -f "$BACKUP_LINK"
                if /bin/mv "$MAT_PATH" "$BACKUP_LINK"; then
                  if /bin/cp -c -R "$MAT_SRC" "$MAT_PATH" 2>/dev/null || /bin/cp -R "$MAT_SRC" "$MAT_PATH"; then
                    MATERIALIZED=$((MATERIALIZED + 1))
                  else
                    /bin/mv "$BACKUP_LINK" "$MAT_PATH" 2>/dev/null || true
                    echo "[athena-prelaunch] Failed to materialize $rel for \(appId)"
                  fi
                fi
              fi
              ;;
            FILE)
              dest="$col1"
              src="$col2"
              want_sha="$col3"
              case "$dest" in
                ""|/*|..|../*|*/..|*/../*) continue ;;
              esac
              if [ ! -f "$src" ]; then
                echo "[athena-prelaunch] Missing cached payload for $dest: $src"
                continue
              fi
              DST="$RUNNER_DIR/$dest"
              DST_DIR=$(/usr/bin/dirname "$DST")
              [ -d "$DST_DIR" ] || continue
              RESOLVED_PARENT=$(cd -P "$DST_DIR" 2>/dev/null && pwd -P)
              case "$RESOLVED_PARENT" in
                "$RESOLVED_RUNNER"|"$RESOLVED_RUNNER"/*) ;;
                *)
                  echo "[athena-prelaunch] Refusing to write outside runner boundary: $dest"
                  continue
                  ;;
              esac
              if [ ! -L "$DST" ] && [ -f "$DST" ] && /usr/bin/cmp -s "$src" "$DST"; then
                continue
              fi
              if [ -n "$want_sha" ]; then
                ACTUAL_SHA=$(/usr/bin/shasum -a 256 "$src" | /usr/bin/awk '{print tolower($1)}')
                WANT_LOWER=$(printf '%s' "$want_sha" | /usr/bin/tr '[:upper:]' '[:lower:]')
                if [ "$ACTUAL_SHA" != "$WANT_LOWER" ]; then
                  echo "[athena-prelaunch] Skipping $dest: source SHA-256 mismatch"
                  continue
                fi
              fi
              TMP="${DST}.athena-prelaunch.$$"
              if /bin/cp -c "$src" "$TMP" 2>/dev/null || /bin/cp "$src" "$TMP"; then
                /bin/mv -f "$TMP" "$DST"
                HEALED=$((HEALED + 1))
              else
                /bin/rm -f "$TMP" 2>/dev/null || true
                echo "[athena-prelaunch] Failed to copy $dest"
              fi
              ;;
          esac
        done < "$MANIFEST"

        if [ "$MATERIALIZED" -gt 0 ] || [ "$HEALED" -gt 0 ]; then
          echo "[athena-prelaunch] Auto-healed \(appId) runner stack ($ACTIVE_RUNNER): materialized $MATERIALIZED dir(s), restored $HEALED file(s)"
        fi
        exit 0
        """
    }

    /// Renders a NotProton-schema-valid per-game plugin descriptor for `.runnerStack` (FEX) titles.
    /// Because FEX's Wine drops `DYLD_INSERT_LIBRARIES` and loads plugin dylibs later via `npload.so`,
    /// this descriptor passes `WINEDLLOVERRIDES` via `overrides =` and early FEX/Wine loader vars via
    /// `env =` BEFORE Wine starts, wires `prelaunch =` to auto-heal the runner clone after NotProton
    /// updates, and sets `inject = 1` to load `athena-engine.dylib` for the rest of `.env`.
    public static func renderGameProfileConf(for manifest: GameManifest, profile: GameProfile) -> String {
        let appId = manifest.steamAppId ?? profile.appId
        let token = profileConfToken(for: appId)
        let prelaunchRelPath = "Library/Application Support/notproton/plugins/\(prelaunchScriptFileName(for: appId))"
        var lines: [String] = [
            "# Managed by Athena Patch Interface from profiles/\(appId).env. Do not edit manually.",
            "[\(token)]",
            "label = Athena Patch Profile (\(manifest.title))",
            "group = Athena Patch / Game Profiles",
            "description = Exports early FEX/Wine settings and DLL overrides before Wine starts, auto-heals the runner stack after NotProton updates, and injects athena-engine.dylib for live .env toggles.",
            "apps = \(appId)",
            "tools = notproton-fex-*",
            "on = 1",
            "inject = 1",
            "requires = Library/Application Support/notproton/plugins/\(dylibName)",
            "prelaunch = \(prelaunchRelPath)",
        ]

        if let overrides = profile.values["WINEDLLOVERRIDES"], !overrides.isEmpty {
            lines.append("overrides = \(overrides)")
        }

        // NotProton allows up to 16 `env =` lines per plugin section.
        var emitted = 0
        for key in earlyFEXEnvKeys where emitted < 16 {
            if let value = profile.values[key], !value.isEmpty {
                lines.append("env = \(key)=\(value)")
                emitted += 1
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    /// Writes or updates `plugins/athena-<appId>.conf` and its executable `athena-prelaunch-<appId>.sh`
    /// auto-heal hook if a usable NotProton is installed on this Mac.
    /// No-op when NotProton is missing or older than `NotProtonRequirement.minimumVersion`: headless
    /// and test setups stay clean, and an older NotProton would refuse the descriptor's `group` key.
    /// The readiness check and `installOrUpdate()` are what tell the user to update.
    public func syncGameProfilePluginConf(for manifest: GameManifest, profile: GameProfile) throws {
        guard let appId = manifest.steamAppId, manifest.strategy == .runnerStack else { return }
        guard NotProtonRequirement.probe(home: home, fs: fs).failureMessage == nil else { return }
        try fs.createDirectory(at: pluginsDirectory)
        let scriptURL = installedPrelaunchScriptURL(for: appId)
        let scriptContent = Self.renderRunnerPrelaunchScript(appId: appId)
        try fs.writeDataAtomically(Data(scriptContent.utf8), to: scriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let content = Self.renderGameProfileConf(for: manifest, profile: profile)
        try fs.writeDataAtomically(Data(content.utf8), to: installedProfileConfURL(for: appId))
    }

    /// Removes `plugins/athena-<appId>.conf` and `plugins/athena-prelaunch-<appId>.sh` when restoring
    /// a `.runnerStack` title to stock.
    public func removeGameProfilePluginConf(for appId: UInt32) throws {
        let url = installedProfileConfURL(for: appId)
        if fs.fileExists(at: url) {
            try fs.removeItem(at: url)
        }
        let scriptURL = installedPrelaunchScriptURL(for: appId)
        if fs.fileExists(at: scriptURL) {
            try fs.removeItem(at: scriptURL)
        }
    }

    /// Removes only Athena Patch's own NotProton plugin files (`athena-engine.dylib` and `athena.conf`).
    public func uninstall() throws -> FixOperationResult {
        var removed: [String] = []
        if fs.fileExists(at: installedDylibURL) {
            try fs.removeItem(at: installedDylibURL)
            removed.append(Self.dylibName)
        }
        if fs.fileExists(at: installedConfURL) {
            try fs.removeItem(at: installedConfURL)
            removed.append(Self.confName)
        }
        return FixOperationResult(
            succeeded: true,
            message: removed.isEmpty
                ? "Athena Patch NotProton hook was not installed."
                : "Removed \(removed.joined(separator: ", ")) from NotProton plugins."
        )
    }

    private func isConfUpToDate() -> Bool {
        guard let data = try? fs.readData(at: installedConfURL),
              let existing = String(data: data, encoding: .utf8) else {
            return false
        }
        return existing == Self.renderPluginConf()
    }
}
