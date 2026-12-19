// AthenaPatchInterface -- What still stops an installed fix from taking effect when the game launches.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A prerequisite outside the game folder that a patched game still lacks.
///
/// The fix's files can all be in place while the game launches unpatched in practice: its `.env`
/// profile only loads through the Athena runtime hook, and NotProton only loads that hook when
/// Steam's Launch Options switch it on. Frontends word these themselves.
public enum GameSetupIssue: Equatable, Sendable {
    /// NotProton is missing, incomplete or too old to load plugins. `reason` says which and what
    /// the user should do. Athena Patch cannot fix this one.
    case notProtonNotReady(reason: String)
    /// NotProton is ready but `athena-engine.dylib` is not in its plugins folder.
    case hookNotInstalled
    /// A `.runnerStack` game is missing its per-game NotProton plugin descriptor
    /// (`plugins/athena-<appId>.conf`) or prelaunch auto-heal script, so early FEX/DXVK env vars
    /// (such as `DXVK_RELAX_FEATURES=1`) and DLL overrides will not reach Wine.
    case gamePluginConfMissing(fileName: String)
    /// Steam's Launch Options lack `missingTokens`. `minimalLine` is the whole line the game needs.
    case launchOptionsMissing(missingTokens: [String], minimalLine: String)

    /// Whether `AthenaServices.finishSetup(for:)` can resolve this without the user doing anything
    /// outside Athena Patch (other than quitting Steam).
    public var canBeFinishedAutomatically: Bool {
        switch self {
        case .notProtonNotReady:
            return false
        case .hookNotInstalled, .gamePluginConfMissing, .launchOptionsMissing:
            return true
        }
    }
}
