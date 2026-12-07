// AthenaPatchClient -- MainActor ViewModel mediating between SwiftUI views and AthenaEngine.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation
import AthenaPatchInterface

enum SidebarSelection: Hashable {
    case game(String)
    case diagnostics
}

struct DoctorCheckItem: Identifiable, Equatable {
    let id: String
    let title: String
    let isHealthy: Bool
    let detail: String
}

@MainActor
final class AthenaClientViewModel: ObservableObject {
    @Published var entries: [LibraryEntry] = []
    @Published var selection: SidebarSelection?
    @Published var showUnowned: Bool = true {
        didSet {
            Task { await refreshLibrary() }
        }
    }
    @Published var searchText: String = ""
    @Published var isBusy: Bool = false
    @Published var statusBanner: String?
    @Published var lastError: String?
    @Published var doctorChecks: [DoctorCheckItem] = []
    @Published var crashDiagnosis: CrashDiagnosis?
    @Published var crashSourcePath: String?

    let engine: AthenaEngine
    let repoRoot: URL
    private let runtimeDir: URL

    init(repoRoot: URL? = nil) {
        let resolvedRoot = repoRoot ?? Self.detectRepoRoot()
        self.repoRoot = resolvedRoot
        self.runtimeDir = resolvedRoot.appendingPathComponent("runtime/build", isDirectory: true)
        let gamesDir = resolvedRoot.appendingPathComponent("games", isDirectory: true)
        let legacyDir = resolvedRoot.appendingPathComponent("legacy/fixes", isDirectory: true)

        let catalog = (try? GameCatalog.load(from: gamesDir)) ?? GameCatalog(manifests: [])
        let coordinator = InstallCoordinator(strategies: [
            .declarative: DeclarativeManifestStrategy(runtimeDirectory: runtimeDir),
            .legacyScript: LegacyScriptStrategy(scriptsDirectory: legacyDir),
        ])
        self.engine = AthenaEngine(
            catalog: catalog,
            discovery: SteamLibraryScanner(),
            profileStore: ProfileStore(),
            coordinator: coordinator
        )
    }

    var filteredEntries: [LibraryEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return entries }
        return entries.filter {
            $0.manifest.title.localizedCaseInsensitiveContains(query)
                || $0.manifest.id.localizedCaseInsensitiveContains(query)
                || $0.manifest.graphicsBackend.localizedCaseInsensitiveContains(query)
        }
    }

    var selectedEntry: LibraryEntry? {
        guard case .game(let id) = selection else { return nil }
        return entries.first { $0.id == id }
    }

    func bootstrap() async {
        refreshDoctor()
        await refreshLibrary()
        if selection == nil, let first = entries.first {
            selection = .game(first.id)
        }
    }

    func refreshLibrary() async {
        do {
            let loaded = try await engine.loadLibrary(includeUnowned: showUnowned)
            // Sort owned/installed games first, then alphabetically by title.
            entries = loaded.sorted { lhs, rhs in
                if lhs.isOwnedAndInstalled != rhs.isOwnedAndInstalled {
                    return lhs.isOwnedAndInstalled && !rhs.isOwnedAndInstalled
                }
                return lhs.manifest.title.localizedCaseInsensitiveCompare(rhs.manifest.title) == .orderedAscending
            }
            lastError = nil
        } catch {
            lastError = "Failed to scan Steam library: \(error.localizedDescription)"
        }
    }

    func applyRecommended(for entry: LibraryEntry) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let res = try await engine.applyRecommended(for: entry)
            if res.succeeded {
                statusBanner = res.message
                lastError = nil
            } else {
                lastError = res.message
            }
            await refreshLibrary()
            refreshDoctor()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func restore(for entry: LibraryEntry, deleteProfile: Bool) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let res = try await engine.restore(for: entry, deleteProfile: deleteProfile)
            if res.succeeded {
                statusBanner = res.message
                lastError = nil
            } else {
                lastError = res.message
            }
            await refreshLibrary()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func setProfileValue(_ value: String?, forKey key: String, appId: UInt32) async {
        do {
            _ = try engine.setProfileValue(value, forKey: key, appId: appId)
            statusBanner = value.map { "Updated \(key)=\($0) (applies on next launch — no Steam restart needed)." }
                ?? "Removed \(key) from profile."
            lastError = nil
            await refreshLibrary()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func copyToClipboard(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        statusBanner = "Copied \(label) to clipboard."
    }

    func openURL(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    func refreshDoctor() {
        let fs = LocalFileSystem()
        let home = AthenaIdentity.homeDirectory()
        let npDir = home.appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        let pluginHost = npDir.appendingPathComponent("plugin-host.dylib")
        let engineDylib = npDir.appendingPathComponent("plugins/mgf-engine.dylib")
        let sharedConf = npDir.appendingPathComponent("plugins/mgf-shared.conf")
        let fh6Payload = runtimeDir.appendingPathComponent("d3d12-fh6.dll")
        let profilesDir = AthenaIdentity.profilesDirectory()

        doctorChecks = [
            DoctorCheckItem(id: "notproton", title: "NotProton Support Directory", isHealthy: fs.directoryExists(at: npDir), detail: npDir.path),
            DoctorCheckItem(id: "plugin-host", title: "NotProton plugin-host.dylib", isHealthy: fs.fileExists(at: pluginHost), detail: pluginHost.path),
            DoctorCheckItem(id: "engine-dylib", title: "Runtime Engine Hook (mgf-engine.dylib)", isHealthy: fs.fileExists(at: engineDylib), detail: engineDylib.path),
            DoctorCheckItem(id: "shared-conf", title: "NotProton Plugin Config", isHealthy: fs.fileExists(at: sharedConf), detail: sharedConf.path),
            DoctorCheckItem(id: "fh6-dll", title: "Built FH6 D3D12 Proxy (runtime/build)", isHealthy: fs.fileExists(at: fh6Payload), detail: fh6Payload.path),
            DoctorCheckItem(id: "profiles", title: "Athena Patch Runtime Profiles Directory", isHealthy: fs.directoryExists(at: profilesDir), detail: profilesDir.path),
        ]
    }

    func inspectCrashFile(at url: URL) {
        do {
            let content = try String(contentsOf: url, encoding: .utf8)
            crashSourcePath = url.path
            crashDiagnosis = engine.diagnostics.diagnose(fileName: url.lastPathComponent, content: content)
                ?? CrashDiagnosis(
                    engineName: "Unknown",
                    headline: "No known crash signature matched \(url.lastPathComponent).",
                    details: ["file": url.lastPathComponent]
                )
            lastError = nil
        } catch {
            lastError = "Could not read \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    func scanLatestForzaCrashReport() {
        let base = AthenaIdentity.homeDirectory()
            .appendingPathComponent("Library/Application Support/Steam/steamapps/compatdata/2483190/pfx/drive_c/users/steamuser/AppData/Local/ForzaHorizon6", isDirectory: true)
        guard let dirs = try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            lastError = "No Forza Horizon 6 report directory found."
            return
        }
        let reports = dirs
            .filter { $0.lastPathComponent.hasPrefix("report_") }
            .map { $0.appendingPathComponent("CrashReport.xml") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da > db
            }
        guard let latest = reports.first else {
            statusBanner = "No Forza Horizon 6 CrashReport.xml found (clean sessions!)."
            return
        }
        inspectCrashFile(at: latest)
    }

    static func minimalSteamLaunchOptions(for manifest: GameManifest) -> String {
        var tokens: [String] = []
        if manifest.defaultEnv["STEAM_DYLD_INSERT_LIBRARIES"] == "" {
            tokens.append("STEAM_DYLD_INSERT_LIBRARIES=\"\"")
        }
        if manifest.defaultEnv["WINEMSYNC"] == "1" {
            tokens.append("WINEMSYNC=1")
        }
        if manifest.defaultEnv["NOTPROTON_MGF_ENGINE"] == "1" {
            tokens.append("NOTPROTON_MGF_ENGINE=1")
        }
        if manifest.defaultEnv["NOTPROTON_ROSETTA_TRAP_BOOST"] == "1" {
            tokens.append("NOTPROTON_ROSETTA_TRAP_BOOST=1")
        }
        tokens.append("%command%")
        return tokens.joined(separator: " ")
    }

    private static func detectRepoRoot() -> URL {
        if let override = ProcessInfo.processInfo.environment["ATHENA_PATCH_ROOT"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        if FileManager.default.fileExists(atPath: cwd.appendingPathComponent("games").path) {
            return cwd
        }
        // Fallback for `swift run` launched from another directory: walk up from source file.
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ViewModels
            .deletingLastPathComponent() // AthenaPatchClient
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // repo root
    }
}
