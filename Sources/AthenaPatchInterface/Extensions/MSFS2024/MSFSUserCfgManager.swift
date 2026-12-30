// AthenaPatchInterface -- Optional, non-destructive MSFS 2024 UserCfg.opt preset manager.
// Never runs automatically during patch install; only modifies UserCfg.opt when the user explicitly
// selects High / Medium / Low, always keeping a UserCfg.opt.athena-backup and preserving display/VR/paths.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Curated Apple Silicon graphics presets for Microsoft Flight Simulator 2024.
/// `.high` matches the live-verified NYC High baseline; `.medium` and `.low` step down cleanly
/// without exposing dozens of granular knobs.
public enum MSFSGraphicsPreset: String, Codable, Equatable, Sendable, CaseIterable, Identifiable {
    case low
    case medium
    case high

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        }
    }

    public var subtitle: String {
        switch self {
        case .low: return "Lowest footprint & maximum smoothness (best for 16–24 GB Macs)"
        case .medium: return "Balanced visuals & 35–48 fps (~15–16 GB footprint)"
        case .high: return "Validated Apple Silicon High NYC baseline (~19–20 GB footprint)"
        }
    }

    public var userCfgPresetName: String {
        switch self {
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        }
    }

    /// Recommends an Apple Silicon graphics preset tier based on unified memory capacity.
    public static func recommended(forMemoryGB memoryGB: Int) -> MSFSGraphicsPreset {
        if memoryGB <= 24 { return .low }
        if memoryGB <= 36 { return .medium }
        return .high
    }
}

/// Read-only inspection snapshot of a game's `UserCfg.opt`.
public struct MSFSUserCfgState: Equatable, Sendable {
    public let exists: Bool
    public let filePath: String
    public let hasBackup: Bool
    public let currentPreset: String?
    public let antiAliasing: String?
    public let fsrMode: String?
    public let dlssMode: String?
    public let frameGeneration: String?
    public let vsync: Bool?
    public let frameLimiter: Int?
    public let raytracedShadows: Bool?
    public let terrainLoD: Double?
    public let objectsLoD: Double?
    public let airTrafficQuantity: Int?
    public let parkedAircraftQuantity: Int?
    public let installedPackagesPath: String?
    public let matchedAthenaPreset: MSFSGraphicsPreset?

    public var simulatedAirTrafficEnabled: Bool {
        (airTrafficQuantity ?? -1) >= 0 || (parkedAircraftQuantity ?? -1) >= 0
    }

    public var isDLSSFrameGenEnabled: Bool {
        frameGeneration?.uppercased() == "DLSSG"
    }

    public init(
        exists: Bool,
        filePath: String,
        hasBackup: Bool,
        currentPreset: String? = nil,
        antiAliasing: String? = nil,
        fsrMode: String? = nil,
        dlssMode: String? = nil,
        frameGeneration: String? = nil,
        vsync: Bool? = nil,
        frameLimiter: Int? = nil,
        raytracedShadows: Bool? = nil,
        terrainLoD: Double? = nil,
        objectsLoD: Double? = nil,
        airTrafficQuantity: Int? = nil,
        parkedAircraftQuantity: Int? = nil,
        installedPackagesPath: String? = nil,
        matchedAthenaPreset: MSFSGraphicsPreset? = nil
    ) {
        self.exists = exists
        self.filePath = filePath
        self.hasBackup = hasBackup
        self.currentPreset = currentPreset
        self.antiAliasing = antiAliasing
        self.fsrMode = fsrMode
        self.dlssMode = dlssMode
        self.frameGeneration = frameGeneration
        self.vsync = vsync
        self.frameLimiter = frameLimiter
        self.raytracedShadows = raytracedShadows
        self.terrainLoD = terrainLoD
        self.objectsLoD = objectsLoD
        self.airTrafficQuantity = airTrafficQuantity
        self.parkedAircraftQuantity = parkedAircraftQuantity
        self.installedPackagesPath = installedPackagesPath
        self.matchedAthenaPreset = matchedAthenaPreset
    }
}

/// Optional UserCfg.opt reader & surgical preset applier for MSFS 2024.
public struct MSFSUserCfgManager: Sendable {
    public static let relativePathInPrefix =
        "drive_c/users/steamuser/AppData/Roaming/Microsoft Flight Simulator 2024/UserCfg.opt"
    public static let backupSuffix = ".athena-backup"

    private let fs: FileSystemProtocol

    public init(fs: FileSystemProtocol = LocalFileSystem()) {
        self.fs = fs
    }

    public static func userCfgURL(for prefix: URL) -> URL {
        prefix.appendingPathComponent(relativePathInPrefix)
    }

    /// Resolves `UserCfg.opt` in whichever Wine user folder (`steamuser` or `crossover`) MSFS 2024
    /// actually uses inside `prefix`, matching `SimConnectManager.resolveMSFSAppData(inPrefix:)`.
    public func resolvedUserCfgURL(for prefix: URL) -> URL {
        SimConnectManager(fs: fs)
            .resolveMSFSAppData(inPrefix: prefix)
            .url
            .appendingPathComponent("UserCfg.opt")
    }

    public static func backupURL(for userCfgURL: URL) -> URL {
        URL(fileURLWithPath: userCfgURL.path + backupSuffix)
    }

    public func inspect(prefix: URL) -> MSFSUserCfgState {
        inspect(at: resolvedUserCfgURL(for: prefix))
    }

    public func inspect(at url: URL) -> MSFSUserCfgState {
        let backupExists = fs.fileExists(at: Self.backupURL(for: url))
        guard fs.fileExists(at: url),
              let data = try? fs.readData(at: url),
              let content = String(data: data, encoding: .utf8) else {
            return MSFSUserCfgState(exists: false, filePath: url.path, hasBackup: backupExists)
        }
        return Self.parse(content, filePath: url.path, hasBackup: backupExists)
    }

    /// Parses MSFS 2024's brace-delimited `UserCfg.opt` into a structured `MSFSUserCfgState`.
    public static func parse(_ content: String, filePath: String = "", hasBackup: Bool = false) -> MSFSUserCfgState {
        var stack: [String] = []
        var preset: String?
        var aa: String?
        var fsr: String?
        var dlss: String?
        var frameGen: String?
        var vsync: Bool?
        var frameLimiter: Int?
        var rtShadows: Bool?
        var terrainLoD: Double?
        var objectsLoD: Double?
        var airTrafficQty: Int?
        var parkedAircraftQty: Int?
        var packagesPath: String?

        for rawLine in content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("{") {
                let name = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
                stack.append(name)
                continue
            }
            if line == "}" {
                _ = stack.popLast()
                continue
            }

            let path = stack.joined(separator: ".")
            let (key, value) = splitKeyValue(line)

            if stack.isEmpty && key == "InstalledPackagesPath" {
                packagesPath = stripQuotes(value)
                continue
            }

            switch path {
            case "Video":
                if key == "AntiAliasing" { aa = value }
                else if key == "FSRMode" { fsr = value }
                else if key == "DLSSMode" { dlss = value }
                else if key == "FrameGeneration" { frameGen = value }
                else if key == "VSync" { vsync = (value == "1") }
                else if key == "FrameLimiter" { frameLimiter = Int(value) }
            case "Graphics":
                if key == "Preset" { preset = value }
            case "Graphics.Terrain":
                if key == "LoDFactor" { terrainLoD = Double(value) }
            case "Graphics.ObjectsLoD":
                if key == "LoDFactor" { objectsLoD = Double(value) }
            case "Graphics.RaytracedShadows":
                if key == "Enabled" { rtShadows = (value == "1") }
            case "Graphics.Traffic":
                if key == "AircraftTrafficQuantity" { airTrafficQty = Int(value) }
                else if key == "ParkedAircraftQuantity" { parkedAircraftQty = Int(value) }
            default:
                break
            }
        }

        let matched: MSFSGraphicsPreset?
        if let p = preset?.lowercased() {
            matched = MSFSGraphicsPreset.allCases.first { $0.userCfgPresetName.lowercased() == p }
        } else {
            matched = nil
        }

        return MSFSUserCfgState(
            exists: true,
            filePath: filePath,
            hasBackup: hasBackup,
            currentPreset: preset,
            antiAliasing: aa,
            fsrMode: fsr,
            dlssMode: dlss,
            frameGeneration: frameGen,
            vsync: vsync,
            frameLimiter: frameLimiter,
            raytracedShadows: rtShadows,
            terrainLoD: terrainLoD,
            objectsLoD: objectsLoD,
            airTrafficQuantity: airTrafficQty,
            parkedAircraftQuantity: parkedAircraftQty,
            installedPackagesPath: packagesPath,
            matchedAthenaPreset: matched
        )
    }

    /// Applies one of the 3 curated presets (`Low`, `Medium`, `High`) surgically to `UserCfg.opt`,
    /// preserving the user's display resolution, monitor, VR settings, upscaler choice, and Packages path.
    /// Always saves a one-time backup at `UserCfg.opt.athena-backup` before the first edit.
    @discardableResult
    public func applyPreset(_ preset: MSFSGraphicsPreset, inPrefix prefix: URL) throws -> MSFSUserCfgState {
        try applyPreset(preset, at: resolvedUserCfgURL(for: prefix))
    }

    @discardableResult
    public func applyPreset(_ preset: MSFSGraphicsPreset, at url: URL) throws -> MSFSUserCfgState {
        guard fs.fileExists(at: url) else {
            throw NSError(
                domain: "MSFSUserCfgManager",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "UserCfg.opt was not found at \(url.path). Launch MSFS 2024 once first."]
            )
        }
        let backup = Self.backupURL(for: url)
        if !fs.fileExists(at: backup) {
            try fs.copyItem(from: url, to: backup)
        }

        let original = String(decoding: try fs.readData(at: url), as: UTF8.self)
        let updated = Self.rewriting(original, with: preset)
        try fs.writeDataAtomically(Data(updated.utf8), to: url)
        return Self.parse(updated, filePath: url.path, hasBackup: true)
    }

    /// Restores the user's pre-Athena `UserCfg.opt` from `UserCfg.opt.athena-backup`.
    @discardableResult
    public func restoreBackup(inPrefix prefix: URL) throws -> MSFSUserCfgState {
        try restoreBackup(at: resolvedUserCfgURL(for: prefix))
    }

    @discardableResult
    public func restoreBackup(at url: URL) throws -> MSFSUserCfgState {
        let backup = Self.backupURL(for: url)
        guard fs.fileExists(at: backup) else {
            throw NSError(
                domain: "MSFSUserCfgManager",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "No UserCfg.opt backup exists to restore."]
            )
        }
        try fs.moveItem(from: backup, to: url)
        return inspect(at: url)
    }

    /// Toggles simulated AI aircraft & parked aircraft in `UserCfg.opt` without touching other graphics settings.
    /// Turning simulated air traffic off (`-1`) prevents AI planes from clashing with VATSIM/IVAO network traffic.
    @discardableResult
    public func setSimulatedAirTraffic(enabled: Bool, inPrefix prefix: URL) throws -> MSFSUserCfgState {
        try setSimulatedAirTraffic(enabled: enabled, at: resolvedUserCfgURL(for: prefix))
    }

    @discardableResult
    public func setSimulatedAirTraffic(enabled: Bool, at url: URL) throws -> MSFSUserCfgState {
        let qty = enabled ? 1 : -1
        return try setTrafficQuantities(air: qty, parked: qty, at: url)
    }

    @discardableResult
    public func setTrafficQuantities(air: Int, parked: Int, inPrefix prefix: URL) throws -> MSFSUserCfgState {
        try setTrafficQuantities(air: air, parked: parked, at: resolvedUserCfgURL(for: prefix))
    }

    @discardableResult
    public func setTrafficQuantities(air: Int, parked: Int, at url: URL) throws -> MSFSUserCfgState {
        guard fs.fileExists(at: url) else {
            throw NSError(
                domain: "MSFSUserCfgManager",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "UserCfg.opt was not found at \(url.path). Launch MSFS 2024 once first."]
            )
        }
        let backup = Self.backupURL(for: url)
        if !fs.fileExists(at: backup) {
            try fs.copyItem(from: url, to: backup)
        }
        let original = String(decoding: try fs.readData(at: url), as: UTF8.self)
        let updated = Self.rewriting(original, overrides: [
            "Graphics.Traffic.AircraftTrafficQuantity": String(air),
            "Graphics.Traffic.ParkedAircraftQuantity": String(parked),
        ])
        try fs.writeDataAtomically(Data(updated.utf8), to: url)
        return Self.parse(updated, filePath: url.path, hasBackup: true)
    }

    /// Surgically updates MSFS 2024's upscaling (`AntiAliasing`, `DLSSMode`) and `FrameGeneration`
    /// (`DLSSG` / `NONE`) in `UserCfg.opt` before launching the simulator so Frame Generation initializes
    /// cleanly on a cold boot without triggering the live Streamline swapchain-recreate crash.
    @discardableResult
    public func setUpscaling(
        antiAliasing: String? = nil,
        dlssMode: String? = nil,
        frameGeneration: String? = nil,
        inPrefix prefix: URL
    ) throws -> MSFSUserCfgState {
        try setUpscaling(
            antiAliasing: antiAliasing,
            dlssMode: dlssMode,
            frameGeneration: frameGeneration,
            at: resolvedUserCfgURL(for: prefix)
        )
    }

    @discardableResult
    public func setUpscaling(
        antiAliasing: String? = nil,
        dlssMode: String? = nil,
        frameGeneration: String? = nil,
        at url: URL
    ) throws -> MSFSUserCfgState {
        guard fs.fileExists(at: url) else {
            throw NSError(
                domain: "MSFSUserCfgManager",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "UserCfg.opt was not found at \(url.path). Launch MSFS 2024 once first."]
            )
        }
        let original = String(decoding: try fs.readData(at: url), as: UTF8.self)
        var overrides: [String: String] = [:]
        if let antiAliasing, !antiAliasing.isEmpty {
            overrides["Video.AntiAliasing"] = antiAliasing
        }
        if let frameGeneration, !frameGeneration.isEmpty {
            overrides["Video.FrameGeneration"] = frameGeneration
        }
        if let dlssMode, !dlssMode.isEmpty {
            overrides["Video.DLSSMode"] = dlssMode
        }
        let updated = Self.rewriting(original, overrides: overrides)
        let state = Self.parse(updated, filePath: url.path, hasBackup: true)

        // `rewriting` changes the value of a setting the file has, and adds none. A setting the file
        // lacks would be left as it was: say so, and write nothing, rather than report half a change.
        let written = [
            "Video.AntiAliasing": state.antiAliasing,
            "Video.FrameGeneration": state.frameGeneration,
            "Video.DLSSMode": state.dlssMode,
        ].compactMapValues { $0 }
        let missing = overrides.filter { written[$0.key] != $0.value }
            .map { String($0.key.dropFirst("Video.".count)) }
            .sorted()
        guard missing.isEmpty else {
            throw NSError(
                domain: "MSFSUserCfgManager",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "UserCfg.opt has no \(missing.joined(separator: ", ")) setting to change, so nothing was written. Launch MSFS 2024 once and quit so it writes its video settings, then try again."]
            )
        }
        let backup = Self.backupURL(for: url)
        if !fs.fileExists(at: backup) {
            try fs.copyItem(from: url, to: backup)
        }
        try fs.writeDataAtomically(Data(updated.utf8), to: url)
        return state
    }

    /// Pure text transform replacing only `{Graphics ...}` quality knobs and `{Video} VSync/FrameLimiter`.
    public static func rewriting(_ content: String, with preset: MSFSGraphicsPreset) -> String {
        rewriting(content, overrides: presetOverrides(for: preset))
    }

    /// Pure text transform replacing arbitrary `<SectionPath>.<Key>` values while preserving formatting & comments.
    public static func rewriting(_ content: String, overrides: [String: String]) -> String {
        var stack: [String] = []
        let hasCRLF = content.contains("\r\n")
        let newline = hasCRLF ? "\r\n" : "\n"
        let rawLines = content.components(separatedBy: hasCRLF ? "\r\n" : "\n")
        var output: [String] = []
        output.reserveCapacity(rawLines.count)

        for raw in rawLines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("{") {
                let name = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                stack.append(name)
                output.append(raw)
                continue
            }
            if trimmed == "}" {
                _ = stack.popLast()
                output.append(raw)
                continue
            }

            let sectionPath = stack.joined(separator: ".")
            let (key, _) = splitKeyValue(trimmed)
            let lookupKey = sectionPath.isEmpty ? key : "\(sectionPath).\(key)"
            if let replacement = overrides[lookupKey] {
                let indentPrefix = String(raw.prefix(while: { $0 == "\t" || $0 == " " }))
                output.append("\(indentPrefix)\(key) \(replacement)")
            } else {
                output.append(raw)
            }
        }
        return output.joined(separator: newline)
    }

    /// Per-preset overrides keyed by `<SectionPath>.<Key>`.
    /// `.high` mirrors the live-verified Apple Silicon M5 Pro NYC High baseline verbatim.
    private static func presetOverrides(for preset: MSFSGraphicsPreset) -> [String: String] {
        switch preset {
        case .high:
            return [
                "Video.VSync": "0",
                "Video.FrameLimiter": "0",
                "Graphics.Preset": "High",
                "Graphics.Texture.MaxAnisotropy": "8",
                "Graphics.Texture.Quality": "1",
                "Graphics.Terrain.LoDFactor": "1.000000",
                "Graphics.OffscreenTerrainPreCaching.Enabled": "1",
                "Graphics.OffscreenTerrainPreCaching.Quality": "1",
                "Graphics.ObjectsLoD.LoDFactor": "1.000000",
                "Graphics.Shadows.MaxSliceCount": "4",
                "Graphics.Shadows.Size": "1536",
                "Graphics.HeightFieldShadows.Enabled": "1",
                "Graphics.HeightFieldShadows.Size": "512",
                "Graphics.ContactShadows.Enabled": "1",
                "Graphics.ContactShadows.Quality": "2",
                "Graphics.Water.FFTSize": "512",
                "Graphics.VolumetricClouds.Enabled": "1",
                "Graphics.VolumetricClouds.Quality": "2",
                "Graphics.VolumetricLights.Enabled": "1",
                "Graphics.VolumetricLights.Quality": "2",
                "Graphics.RaytracedShadows.Enabled": "1",
                "Graphics.ReflectionProbe.Size": "256",
                "Graphics.SSR.Enabled": "1",
                "Graphics.SSR.HalfRes": "0",
                "Graphics.SSR.Quality": "2",
                "Graphics.WindShield.Quality": "2",
                "Graphics.SSAO.Enabled": "1",
                "Graphics.SSAO.FullRes": "0",
                "Graphics.SSAO.Quality": "2",
                "Graphics.DisplacementMapping.Enabled": "1",
                "Graphics.DOF.Enabled": "1",
                "Graphics.DOF.Quality": "2",
                "Graphics.MotionBlur.Enabled": "1",
                "Graphics.MotionBlur.Quality": "2",
                "Graphics.Buildings.Quality": "2",
                "Graphics.Procedural.TreesQuality": "2",
                "Graphics.Procedural.PlantsQuality": "2",
                "Graphics.Procedural.RocksQuality": "2",
                "Graphics.Procedural.GrassQuality": "2",
                "Graphics.Characters.Quantity": "2",
                "Graphics.Characters.Quality": "2",
                "Graphics.Characters.Variety": "2",
                "Graphics.Traffic.AircraftTrafficQuantity": "-1",
                "Graphics.Traffic.AircraftTrafficVariety": "2",
                "Graphics.Traffic.AirportsServicesQuantity": "2",
                "Graphics.Traffic.AirportsServicesVariety": "2",
                "Graphics.Traffic.ParkedAircraftQuantity": "-1",
                "Graphics.Traffic.ParkedAircraftVariety": "2",
                "Graphics.Traffic.RoadQuality": "2",
                "Graphics.Traffic.SeaQuality": "2",
                "Graphics.Fauna.Quantity": "2",
                "Graphics.GlassCockpitsRefreshRate.Quality": "1",
                "Graphics.Particles.Quality": "1",
            ]

        case .medium:
            return [
                "Video.VSync": "0",
                "Video.FrameLimiter": "0",
                "Graphics.Preset": "Medium",
                "Graphics.Texture.MaxAnisotropy": "4",
                "Graphics.Texture.Quality": "2",
                "Graphics.Terrain.LoDFactor": "0.750000",
                "Graphics.OffscreenTerrainPreCaching.Enabled": "1",
                "Graphics.OffscreenTerrainPreCaching.Quality": "1",
                "Graphics.ObjectsLoD.LoDFactor": "0.750000",
                "Graphics.Shadows.MaxSliceCount": "4",
                "Graphics.Shadows.Size": "1024",
                "Graphics.HeightFieldShadows.Enabled": "1",
                "Graphics.HeightFieldShadows.Size": "256",
                "Graphics.ContactShadows.Enabled": "1",
                "Graphics.ContactShadows.Quality": "1",
                "Graphics.Water.FFTSize": "256",
                "Graphics.VolumetricClouds.Enabled": "1",
                "Graphics.VolumetricClouds.Quality": "1",
                "Graphics.VolumetricLights.Enabled": "1",
                "Graphics.VolumetricLights.Quality": "1",
                "Graphics.RaytracedShadows.Enabled": "0",
                "Graphics.ReflectionProbe.Size": "192",
                "Graphics.SSR.Enabled": "1",
                "Graphics.SSR.HalfRes": "1",
                "Graphics.SSR.Quality": "1",
                "Graphics.WindShield.Quality": "1",
                "Graphics.SSAO.Enabled": "1",
                "Graphics.SSAO.FullRes": "0",
                "Graphics.SSAO.Quality": "1",
                "Graphics.DisplacementMapping.Enabled": "1",
                "Graphics.DOF.Enabled": "0",
                "Graphics.DOF.Quality": "1",
                "Graphics.MotionBlur.Enabled": "0",
                "Graphics.MotionBlur.Quality": "1",
                "Graphics.Buildings.Quality": "1",
                "Graphics.Procedural.TreesQuality": "1",
                "Graphics.Procedural.PlantsQuality": "1",
                "Graphics.Procedural.RocksQuality": "1",
                "Graphics.Procedural.GrassQuality": "1",
                "Graphics.Characters.Quantity": "1",
                "Graphics.Characters.Quality": "1",
                "Graphics.Characters.Variety": "1",
                "Graphics.Traffic.AircraftTrafficQuantity": "-1",
                "Graphics.Traffic.AircraftTrafficVariety": "1",
                "Graphics.Traffic.AirportsServicesQuantity": "1",
                "Graphics.Traffic.AirportsServicesVariety": "1",
                "Graphics.Traffic.ParkedAircraftQuantity": "-1",
                "Graphics.Traffic.ParkedAircraftVariety": "1",
                "Graphics.Traffic.RoadQuality": "1",
                "Graphics.Traffic.SeaQuality": "1",
                "Graphics.Fauna.Quantity": "1",
                "Graphics.GlassCockpitsRefreshRate.Quality": "1",
                "Graphics.Particles.Quality": "1",
            ]

        case .low:
            return [
                "Video.VSync": "0",
                "Video.FrameLimiter": "0",
                "Graphics.Preset": "Low",
                "Graphics.Texture.MaxAnisotropy": "2",
                "Graphics.Texture.Quality": "3",
                "Graphics.Terrain.LoDFactor": "0.500000",
                "Graphics.OffscreenTerrainPreCaching.Enabled": "1",
                "Graphics.OffscreenTerrainPreCaching.Quality": "0",
                "Graphics.ObjectsLoD.LoDFactor": "0.500000",
                "Graphics.Shadows.MaxSliceCount": "2",
                "Graphics.Shadows.Size": "512",
                "Graphics.HeightFieldShadows.Enabled": "0",
                "Graphics.HeightFieldShadows.Size": "256",
                "Graphics.ContactShadows.Enabled": "0",
                "Graphics.ContactShadows.Quality": "0",
                "Graphics.Water.FFTSize": "256",
                "Graphics.VolumetricClouds.Enabled": "1",
                "Graphics.VolumetricClouds.Quality": "0",
                "Graphics.VolumetricLights.Enabled": "0",
                "Graphics.VolumetricLights.Quality": "0",
                "Graphics.RaytracedShadows.Enabled": "0",
                "Graphics.ReflectionProbe.Size": "128",
                "Graphics.SSR.Enabled": "0",
                "Graphics.SSR.HalfRes": "1",
                "Graphics.SSR.Quality": "0",
                "Graphics.WindShield.Quality": "0",
                "Graphics.SSAO.Enabled": "0",
                "Graphics.SSAO.FullRes": "0",
                "Graphics.SSAO.Quality": "0",
                "Graphics.DisplacementMapping.Enabled": "0",
                "Graphics.DOF.Enabled": "0",
                "Graphics.DOF.Quality": "0",
                "Graphics.MotionBlur.Enabled": "0",
                "Graphics.MotionBlur.Quality": "0",
                "Graphics.Buildings.Quality": "0",
                "Graphics.Procedural.TreesQuality": "0",
                "Graphics.Procedural.PlantsQuality": "0",
                "Graphics.Procedural.RocksQuality": "0",
                "Graphics.Procedural.GrassQuality": "0",
                "Graphics.Characters.Quantity": "0",
                "Graphics.Characters.Quality": "0",
                "Graphics.Characters.Variety": "0",
                "Graphics.Traffic.AircraftTrafficQuantity": "-1",
                "Graphics.Traffic.AircraftTrafficVariety": "0",
                "Graphics.Traffic.AirportsServicesQuantity": "0",
                "Graphics.Traffic.AirportsServicesVariety": "0",
                "Graphics.Traffic.ParkedAircraftQuantity": "-1",
                "Graphics.Traffic.ParkedAircraftVariety": "0",
                "Graphics.Traffic.RoadQuality": "0",
                "Graphics.Traffic.SeaQuality": "0",
                "Graphics.Fauna.Quantity": "0",
                "Graphics.GlassCockpitsRefreshRate.Quality": "0",
                "Graphics.Particles.Quality": "0",
            ]
        }
    }

    private static func splitKeyValue(_ line: String) -> (String, String) {
        guard let space = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else {
            return (line, "")
        }
        let key = String(line[..<space])
        let value = String(line[space...]).trimmingCharacters(in: .whitespaces)
        return (key, value)
    }

    private static func stripQuotes(_ s: String) -> String {
        if s.hasPrefix("\""), s.hasSuffix("\""), s.count >= 2 {
            return String(s.dropFirst().dropLast())
        }
        return s
    }
}
