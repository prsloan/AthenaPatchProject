// AthenaPatchInterface -- Managed vPilot (VATSIM + Audio for VATSIM) installer & launcher for MSFS 2024.
// Runs vPilot in an isolated Rosetta 2 Wine prefix (reusing NotProton's installed CrossOver runner) with:
//   - Official vPilot installer + SimConnect.dll downloaded from vpilot.rosscarlson.dev at runtime and
//     checked against the SHA-256 hashes pinned in `VPilotPinnedRelease` before they are used
//   - Pure-Swift Costura.Fody .NET ManifestResource DLL extractor (zero .NET 4.8 install required)
//   - Athena's resampledmo-x86.dll proxy fixing Wine WASAPI mono->stereo / sample-rate playback
//   - Automatic SimConnect.cfg wiring, MSFS 2024 model-matching AppData symlink, and vPilotConfig.xml preservation
// SPDX-License-Identifier: GPL-3.0-or-later

import Compression
import Foundation

// MARK: - Models & Errors

public struct RosettaWineRunner: Equatable, Sendable {
    public let name: String
    public let cxRoot: URL
    public let wineLoader: URL
    public let wineServer: URL

    public init(name: String, cxRoot: URL, wineLoader: URL, wineServer: URL) {
        self.name = name
        self.cxRoot = cxRoot
        self.wineLoader = wineLoader
        self.wineServer = wineServer
    }

    /// Finds an installed NotProton CrossOver runner that ships Rosetta 2 `x86_64-unix/wine`.
    /// Shared by all isolated Rosetta 2 companion-app prefixes (vPilot, BeyondATC, etc.).
    public static func find(
        homeDirectory: URL = AthenaIdentity.homeDirectory(),
        fs: FileSystemReading = LocalFileSystem()
    ) -> RosettaWineRunner? {
        let runnersDir = homeDirectory.appendingPathComponent("Library/Application Support/notproton/runners", isDirectory: true)
        guard fs.directoryExists(at: runnersDir),
              let entries = try? fs.contentsOfDirectory(at: runnersDir) else {
            return nil
        }

        // Prefer crossover-27*-fex (matching MSFS 2024's installed runner), then crossover-26*, then any crossover-*
        let sorted = entries.sorted { a, b in
            let an = a.lastPathComponent
            let bn = b.lastPathComponent
            let aScore = an.contains("crossover-27") ? 0 : (an.contains("crossover-26") ? 1 : 2)
            let bScore = bn.contains("crossover-27") ? 0 : (bn.contains("crossover-26") ? 1 : 2)
            if aScore != bScore { return aScore < bScore }
            return an > bn
        }

        for entry in sorted where entry.lastPathComponent.hasPrefix("crossover-") {
            let cxRoot = entry.appendingPathComponent("CrossOver", isDirectory: true)
            let wine = cxRoot.appendingPathComponent("lib/wine/x86_64-unix/wine")
            guard fs.fileExists(at: wine) else { continue }
            let serverX86 = cxRoot.appendingPathComponent("bin/wineserver-x86")
            let serverStd = cxRoot.appendingPathComponent("bin/wineserver")
            let server = fs.fileExists(at: serverX86) ? serverX86 : (fs.fileExists(at: serverStd) ? serverStd : nil)
            if let server {
                return RosettaWineRunner(
                    name: entry.lastPathComponent,
                    cxRoot: cxRoot,
                    wineLoader: wine,
                    wineServer: server
                )
            }
        }
        return nil
    }

    /// Base Wine environment for an isolated Rosetta 2 companion prefix, with ephemeral proxy vars stripped.
    public static func baseWineEnvironment(
        for runner: RosettaWineRunner,
        prefix: URL,
        dllOverrides: String? = nil
    ) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        for key in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"] {
            env.removeValue(forKey: key)
        }
        env["CX_ROOT"] = runner.cxRoot.path
        env["WINELOADER"] = runner.wineLoader.path
        env["WINESERVER"] = runner.wineServer.path
        env["WINEPREFIX"] = prefix.path
        env["WINEMSYNC"] = "1"
        env["WINEDEBUG"] = "-all"
        // Allow Wine's SDL2 HID bus driver (winebus.so) to deliver joystick/yoke/gamepad
        // Push-to-Talk buttons to BeyondATC and vPilot while MSFS 2024 has foreground focus.
        env["SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS"] = "1"
        if let dllOverrides, !dllOverrides.isEmpty {
            env["WINEDLLOVERRIDES"] = dllOverrides
        }
        return env
    }

    /// Symlinks MSFS 2024's AppData/Roaming folder into an isolated companion-app prefix
    /// (shared by vPilot, BeyondATC, etc.) so add-ons can discover `UserCfg.opt` and Community packages.
    public static func linkMSFSAppData(
        fromMSFSPrefix msfsPrefix: URL,
        intoPrefix companionPrefix: URL,
        simConnectManager: SimConnectManager,
        fs: FileSystemProtocol
    ) throws {
        guard let msfsAppData = simConnectManager.msfsAppDataDirectory(inPrefix: msfsPrefix) else {
            return
        }
        let roamingDir = companionPrefix.appendingPathComponent("drive_c/users/crossover/AppData/Roaming", isDirectory: true)
        try fs.createDirectory(at: roamingDir)
        let linkURL = roamingDir.appendingPathComponent("Microsoft Flight Simulator 2024")
        let fm = FileManager.default
        if fm.fileExists(atPath: linkURL.path) || (try? fm.attributesOfItem(atPath: linkURL.path)) != nil {
            if let existingDest = try? fm.destinationOfSymbolicLink(atPath: linkURL.path),
               existingDest == msfsAppData.path {
                return
            }
            try? fm.removeItem(at: linkURL)
        }
        try fm.createSymbolicLink(at: linkURL, withDestinationURL: msfsAppData)
    }
}

/// A vPilot release Athena Patch will install: where its installer and `SimConnect.dll` are downloaded
/// from, and the SHA-256 each download must have before it is written into the Wine prefix or run.
///
/// These are third-party binaries this project does not build, so unlike the payloads in
/// `payloads-manifest.json` their hashes are pinned in source. Installing a newer vPilot means
/// adding its hashes here; `VPilotManager.install` refuses anything that does not match.
public struct VPilotPinnedRelease: Equatable, Sendable {
    public let version: String
    public let installerURL: URL
    /// Lowercase hex SHA-256 of the installer at `installerURL`.
    public let installerSHA256: String
    public let simConnectDLLURL: URL
    /// Lowercase hex SHA-256 of the file at `simConnectDLLURL`.
    public let simConnectDLLSHA256: String

    public init(
        version: String,
        installerURL: URL,
        installerSHA256: String,
        simConnectDLLURL: URL,
        simConnectDLLSHA256: String
    ) {
        self.version = version
        self.installerURL = installerURL
        self.installerSHA256 = installerSHA256
        self.simConnectDLLURL = simConnectDLLURL
        self.simConnectDLLSHA256 = simConnectDLLSHA256
    }

    /// vPilot 3.12.1. The hashes are of the files vpilot.rosscarlson.dev served on 2026-12-09
    /// (13,984,016 and 45,568 bytes); they record what was served that day, not a hash published
    /// by vPilot's author.
    public static let current = VPilotPinnedRelease(
        version: "3.12.1",
        installerURL: URL(string: "https://vpilot.rosscarlson.dev/Assets/Files/Installers/vPilot-Setup-3.12.1.exe")!,
        installerSHA256: "528a51bf0e71ada11103314d18a9fc0321afac94e2706f2fb13e0fbf5bb4beaa",
        simConnectDLLURL: URL(string: "https://vpilot.rosscarlson.dev/Assets/Files/SimConnect.dll")!,
        simConnectDLLSHA256: "ffa4547d13dc8c2a25ca6049640918fad080051aa357e17a88608df6f15c3ad4"
    )
}

public struct VPilotInstallRecord: Codable, Equatable, Sendable {
    public let version: String
    public let installerURL: String
    public let installedAt: String
    public let extractedCosturaCount: Int
    public let resampledmoSha256Prefix: String?
    /// Full SHA-256 of the installer that was run. `nil` in records written before this was stored.
    public let installerSha256: String?
    /// Full SHA-256 of the `SimConnect.dll` that was installed. `nil` in older records.
    public let simConnectSha256: String?

    public init(
        version: String,
        installerURL: String,
        installedAt: String,
        extractedCosturaCount: Int,
        resampledmoSha256Prefix: String?,
        installerSha256: String? = nil,
        simConnectSha256: String? = nil
    ) {
        self.version = version
        self.installerURL = installerURL
        self.installedAt = installedAt
        self.extractedCosturaCount = extractedCosturaCount
        self.resampledmoSha256Prefix = resampledmoSha256Prefix
        self.installerSha256 = installerSha256
        self.simConnectSha256 = simConnectSha256
    }
}

public struct VPilotState: Equatable, Sendable {
    public let isInstalled: Bool
    public let installedVersion: String?
    public let hasExtractedCosturaDLLs: Bool
    public let hasResamplerProxy: Bool
    public let hasSimConnectDLL: Bool
    public let hasSimConnectCfg: Bool
    public let hasUserConfig: Bool
    public let runnerAvailable: Bool
    public let runnerName: String?
    public let isRunning: Bool
    public let prefixPath: String
    public let vPilotDirectoryPath: String
    public let configFilePath: String

    public init(
        isInstalled: Bool,
        installedVersion: String? = nil,
        hasExtractedCosturaDLLs: Bool = false,
        hasResamplerProxy: Bool = false,
        hasSimConnectDLL: Bool = false,
        hasSimConnectCfg: Bool = false,
        hasUserConfig: Bool = false,
        runnerAvailable: Bool = false,
        runnerName: String? = nil,
        isRunning: Bool = false,
        prefixPath: String = "",
        vPilotDirectoryPath: String = "",
        configFilePath: String = ""
    ) {
        self.isInstalled = isInstalled
        self.installedVersion = installedVersion
        self.hasExtractedCosturaDLLs = hasExtractedCosturaDLLs
        self.hasResamplerProxy = hasResamplerProxy
        self.hasSimConnectDLL = hasSimConnectDLL
        self.hasSimConnectCfg = hasSimConnectCfg
        self.hasUserConfig = hasUserConfig
        self.runnerAvailable = runnerAvailable
        self.runnerName = runnerName
        self.isRunning = isRunning
        self.prefixPath = prefixPath
        self.vPilotDirectoryPath = vPilotDirectoryPath
        self.configFilePath = configFilePath
    }
}

public enum VPilotError: Error, LocalizedError, Sendable {
    case runnerNotFound
    case resamplerProxyMissing(String)
    case installerDownloadFailed(String)
    /// A download did not have the SHA-256 pinned for it. Thrown before anything is written or run.
    case integrityCheckFailed(fileName: String, expected: String, actual: String)
    case wineCommandFailed(step: String, exitCode: Int32, detail: String)
    case vPilotNotInstalled
    case costuraExtractionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .runnerNotFound:
            return "No NotProton CrossOver runner with Rosetta 2 x86_64 Wine was found. Install NotProton and launch MSFS 2024 once first."
        case .resamplerProxyMissing(let detail):
            return "Athena audio resampler proxy (resampledmo-x86.dll) is missing: \(detail)"
        case .installerDownloadFailed(let detail):
            return "Failed to download vPilot installer or SimConnect.dll: \(detail)"
        case .integrityCheckFailed(let fileName, let expected, let actual):
            return "The downloaded \(fileName) is not the file Athena Patch expects, so vPilot was not installed and nothing was changed. "
                + "The download may be corrupted, or the file on vpilot.rosscarlson.dev may have been replaced. "
                + "Try again; if this keeps happening, check for an Athena Patch update. "
                + "(SHA-256 expected \(expected.prefix(12)), got \(actual.prefix(12)).)"
        case .wineCommandFailed(let step, let code, let detail):
            return "vPilot \(step) failed (exit \(code)): \(detail)"
        case .vPilotNotInstalled:
            return "vPilot is not installed yet. Install it first."
        case .costuraExtractionFailed(let detail):
            return "Failed to unpack GeoVR.Client Costura dependencies: \(detail)"
        }
    }
}

// MARK: - Pure-Swift .NET Costura.Fody ManifestResource Extractor

/// Parses a PE32/PE32+ .NET assembly's CLR `#~` ManifestResource table and extracts
/// `costura.<name>.dll.compressed` raw-deflate streams without any external Python/Mono tools.
public enum DotNetCosturaExtractor {
    private static let canonicalCaseNames: [String: String] = [
        "nlog.dll": "NLog.dll",
        "naudio.dll": "NAudio.dll",
        "naudio.core.dll": "NAudio.Core.dll",
        "naudio.wasapi.dll": "NAudio.Wasapi.dll",
        "naudio.winmm.dll": "NAudio.WinMM.dll",
        "naudio.winforms.dll": "NAudio.WinForms.dll",
        "naudio.asio.dll": "NAudio.Asio.dll",
        "naudio.midi.dll": "NAudio.Midi.dll",
        "concentus.dll": "Concentus.dll",
        "messagepack.dll": "MessagePack.dll",
        "messagepack.annotations.dll": "MessagePack.Annotations.dll",
        "messagepack.cryptodto.dll": "MessagePack.CryptoDto.dll",
        "nacl.core.dll": "NaCl.Core.dll",
        "newtonsoft.json.dll": "Newtonsoft.Json.dll",
        "restsharp.dll": "RestSharp.dll",
        "geovr.connection.dll": "GeoVR.Connection.dll",
        "geovr.shared.dll": "GeoVR.Shared.dll",
        "system.buffers.dll": "System.Buffers.dll",
        "system.collections.immutable.dll": "System.Collections.Immutable.dll",
        "system.identitymodel.tokens.jwt.dll": "System.IdentityModel.Tokens.Jwt.dll",
        "system.memory.dll": "System.Memory.dll",
        "system.net.http.formatting.dll": "System.Net.Http.Formatting.dll",
        "system.numerics.vectors.dll": "System.Numerics.Vectors.dll",
        "system.runtime.compilerservices.unsafe.dll": "System.Runtime.CompilerServices.Unsafe.dll",
        "system.threading.tasks.extensions.dll": "System.Threading.Tasks.Extensions.dll",
        "microsoft.bcl.asyncinterfaces.dll": "Microsoft.Bcl.AsyncInterfaces.dll",
        "microsoft.identitymodel.jsonwebtokens.dll": "Microsoft.IdentityModel.JsonWebTokens.dll",
        "microsoft.identitymodel.logging.dll": "Microsoft.IdentityModel.Logging.dll",
        "microsoft.identitymodel.tokens.dll": "Microsoft.IdentityModel.Tokens.dll",
    ]

    private struct SectionHeader {
        let virtualAddress: UInt32
        let virtualSize: UInt32
        let rawSize: UInt32
        let rawOffset: UInt32
    }

    public static func extractCompressedDLLs(
        from assemblyData: Data,
        into destinationDirectory: URL,
        fs: FileSystemProtocol = LocalFileSystem()
    ) throws -> [String] {
        guard assemblyData.count >= 0x100,
              readUInt16(assemblyData, at: 0) == 0x5A4D else {
            throw VPilotError.costuraExtractionFailed("Not a valid PE binary.")
        }

        let peOffset = Int(readUInt32(assemblyData, at: 0x3C))
        guard peOffset + 24 <= assemblyData.count,
              readUInt32(assemblyData, at: peOffset) == 0x0000_4550 else {
            throw VPilotError.costuraExtractionFailed("Missing PE signature.")
        }

        let sectionCount = Int(readUInt16(assemblyData, at: peOffset + 6))
        let optHeaderSize = Int(readUInt16(assemblyData, at: peOffset + 20))
        let optOffset = peOffset + 24
        guard optOffset + optHeaderSize <= assemblyData.count else {
            throw VPilotError.costuraExtractionFailed("Truncated PE optional header.")
        }

        let magic = readUInt16(assemblyData, at: optOffset)
        let dataDirBase: Int
        if magic == 0x010B { // PE32
            dataDirBase = optOffset + 96
        } else if magic == 0x020B { // PE32+
            dataDirBase = optOffset + 112
        } else {
            throw VPilotError.costuraExtractionFailed("Unsupported PE optional header magic 0x\(String(magic, radix: 16)).")
        }

        // Parse section headers for RVA -> file offset translation
        let sectionsOffset = optOffset + optHeaderSize
        var sections: [SectionHeader] = []
        sections.reserveCapacity(sectionCount)
        for i in 0..<sectionCount {
            let off = sectionsOffset + i * 40
            guard off + 40 <= assemblyData.count else { break }
            sections.append(SectionHeader(
                virtualAddress: readUInt32(assemblyData, at: off + 12),
                virtualSize: readUInt32(assemblyData, at: off + 8),
                rawSize: readUInt32(assemblyData, at: off + 16),
                rawOffset: readUInt32(assemblyData, at: off + 20)
            ))
        }

        func rvaToOffset(_ rva: UInt32) -> Int? {
            for s in sections {
                let span = max(s.virtualSize, s.rawSize)
                if rva >= s.virtualAddress && rva < s.virtualAddress &+ span {
                    let off = Int(s.rawOffset) + Int(rva - s.virtualAddress)
                    return off < assemblyData.count ? off : nil
                }
            }
            return nil
        }

        // DataDirectory[14] = CLR Runtime Header
        let clrDirOff = dataDirBase + 14 * 8
        guard clrDirOff + 8 <= assemblyData.count else {
            throw VPilotError.costuraExtractionFailed("PE missing CLR directory.")
        }
        let clrRVA = readUInt32(assemblyData, at: clrDirOff)
        guard clrRVA != 0, let clrOff = rvaToOffset(clrRVA), clrOff + 32 <= assemblyData.count else {
            throw VPilotError.costuraExtractionFailed("Assembly has no CLR header.")
        }

        let metadataRVA = readUInt32(assemblyData, at: clrOff + 8)
        let resourcesRVA = readUInt32(assemblyData, at: clrOff + 24)
        let resourcesSize = Int(readUInt32(assemblyData, at: clrOff + 28))
        guard metadataRVA != 0, resourcesRVA != 0,
              let metaOff = rvaToOffset(metadataRVA),
              let resBaseOff = rvaToOffset(resourcesRVA),
              resBaseOff + resourcesSize <= assemblyData.count else {
            throw VPilotError.costuraExtractionFailed("Missing CLR metadata or resources section.")
        }

        // Parse BSJB metadata root
        guard metaOff + 16 <= assemblyData.count,
              readUInt32(assemblyData, at: metaOff) == 0x424A_5342 else {
            throw VPilotError.costuraExtractionFailed("Invalid CLR metadata signature (expected BSJB).")
        }
        let verLen = Int(readUInt32(assemblyData, at: metaOff + 12))
        let streamHeaderStart = metaOff + 16 + verLen + 2
        guard streamHeaderStart + 2 <= assemblyData.count else {
            throw VPilotError.costuraExtractionFailed("Truncated CLR metadata stream headers.")
        }
        let streamCount = Int(readUInt16(assemblyData, at: streamHeaderStart))

        var cursor = streamHeaderStart + 2
        var tildeOff: Int?
        var stringsOff: Int?
        var stringsSize = 0
        for _ in 0..<streamCount {
            guard cursor + 8 <= assemblyData.count else { break }
            let sOff = Int(readUInt32(assemblyData, at: cursor))
            let sSize = Int(readUInt32(assemblyData, at: cursor + 4))
            cursor += 8
            var nameBytes: [UInt8] = []
            while cursor < assemblyData.count && assemblyData[cursor] != 0 {
                nameBytes.append(assemblyData[cursor])
                cursor += 1
            }
            cursor += 1
            while (cursor - metaOff) % 4 != 0 { cursor += 1 }
            let streamName = String(decoding: nameBytes, as: UTF8.self)
            if streamName == "#~" || streamName == "#-" {
                tildeOff = metaOff + sOff
            } else if streamName == "#Strings" {
                stringsOff = metaOff + sOff
                stringsSize = sSize
            }
        }

        guard let tOff = tildeOff,
              let strOff = stringsOff,
              tOff >= 0, tOff + 24 <= assemblyData.count,
              strOff >= 0, stringsSize >= 0,
              strOff <= assemblyData.count,
              stringsSize <= assemblyData.count - strOff else {
            throw VPilotError.costuraExtractionFailed("Missing or out-of-bounds #~ or #Strings CLR metadata stream.")
        }

        let heapSizes = assemblyData[tOff + 6]
        let stringIdxSize = (heapSizes & 0x01) != 0 ? 4 : 2
        let guidIdxSize = (heapSizes & 0x02) != 0 ? 4 : 2
        let blobIdxSize = (heapSizes & 0x04) != 0 ? 4 : 2
        let validMask = readUInt64(assemblyData, at: tOff + 8)

        // Read row counts for every present table (0..63)
        var rowCounts = [Int](repeating: 0, count: 64)
        var pos = tOff + 24
        for tid in 0..<64 {
            if ((validMask >> UInt64(tid)) & 1) != 0 {
                guard pos + 4 <= assemblyData.count else {
                    throw VPilotError.costuraExtractionFailed("Truncated #~ row counts.")
                }
                rowCounts[tid] = Int(readUInt32(assemblyData, at: pos))
                pos += 4
            }
        }

        guard rowCounts[40] > 0 else {
            return []
        }

        func simpleIdx(_ tid: Int) -> Int { rowCounts[tid] < 65536 ? 2 : 4 }
        func codedIdx(_ tables: [Int], tagBits: Int) -> Int {
            let limit = 1 << (16 - tagBits)
            let maxRows = tables.map { rowCounts[$0] }.max() ?? 0
            return maxRows < limit ? 2 : 4
        }

        let implCoded = codedIdx([38, 35, 39], tagBits: 2) // File(38), AssemblyRef(35), ExportedType(39)

        // Compute exact row byte sizes for tables 0..39 per ECMA-335 II.22
        func rowSize(for table: Int) -> Int {
            switch table {
            case 0: return 2 + stringIdxSize + guidIdxSize * 3 // Module
            case 1: return codedIdx([0, 26, 35, 1], tagBits: 2) + stringIdxSize * 2 // TypeRef
            case 2: return 4 + stringIdxSize * 2 + codedIdx([2, 1, 27], tagBits: 2) + simpleIdx(4) + simpleIdx(6) // TypeDef
            case 4: return 2 + stringIdxSize + blobIdxSize // Field
            case 6: return 4 + 2 + 2 + stringIdxSize + blobIdxSize + simpleIdx(8) // MethodDef
            case 8: return 2 + 2 + stringIdxSize // Param
            case 9: return simpleIdx(2) + codedIdx([2, 1, 27], tagBits: 2) // InterfaceImpl
            case 10: return codedIdx([2, 1, 26, 6, 27], tagBits: 3) + stringIdxSize + blobIdxSize // MemberRef
            case 11: return 2 + codedIdx([4, 8, 23], tagBits: 2) + blobIdxSize // Constant
            case 12: return codedIdx([6, 4, 1, 2, 8, 9, 10, 0, 14, 23, 20, 17, 26, 27, 32, 35, 38, 39, 40, 42, 44, 43], tagBits: 5) + codedIdx([6, 10], tagBits: 3) + blobIdxSize // CustomAttribute
            case 13: return codedIdx([4, 8], tagBits: 1) + blobIdxSize // FieldMarshal
            case 14: return 2 + codedIdx([2, 6, 32], tagBits: 2) + blobIdxSize // DeclSecurity
            case 15: return 2 + 4 + simpleIdx(2) // ClassLayout
            case 16: return 4 + simpleIdx(4) // FieldLayout
            case 17: return blobIdxSize // StandAloneSig
            case 18: return simpleIdx(2) + simpleIdx(20) // EventMap
            case 20: return 2 + stringIdxSize + codedIdx([2, 1, 27], tagBits: 2) // Event
            case 21: return simpleIdx(2) + simpleIdx(23) // PropertyMap
            case 23: return 2 + stringIdxSize + blobIdxSize // Property
            case 24: return 2 + simpleIdx(6) + codedIdx([20, 23], tagBits: 1) // MethodSemantics
            case 25: return simpleIdx(2) + codedIdx([6, 10], tagBits: 1) * 2 // MethodImpl
            case 26: return stringIdxSize // ModuleRef
            case 27: return blobIdxSize // TypeSpec
            case 28: return 2 + codedIdx([4, 6], tagBits: 1) + stringIdxSize + simpleIdx(26) // ImplMap
            case 29: return 4 + simpleIdx(4) // FieldRVA
            case 32: return 4 + 8 + 4 + blobIdxSize + stringIdxSize * 2 // Assembly
            case 33: return 4 // AssemblyProcessor
            case 34: return 12 // AssemblyOS
            case 35: return 8 + 4 + blobIdxSize + stringIdxSize * 2 + blobIdxSize // AssemblyRef
            case 36: return 4 + simpleIdx(35) // AssemblyRefProcessor
            case 37: return 12 + simpleIdx(35) // AssemblyRefOS
            case 38: return 4 + stringIdxSize + blobIdxSize // File
            case 39: return 4 + 4 + stringIdxSize * 2 + implCoded // ExportedType
            default: return 0
            }
        }

        for tid in 0..<40 {
            if rowCounts[tid] > 0 {
                pos += rowCounts[tid] * rowSize(for: tid)
            }
        }

        // Table 40 = ManifestResource: Offset(4), Flags(4), Name(stringIdxSize), Implementation(implCoded)
        let mrRowSize = 8 + stringIdxSize + implCoded
        try fs.createDirectory(at: destinationDirectory)
        var extractedNames: [String] = []

        for r in 0..<rowCounts[40] {
            let rowOff = pos + r * mrRowSize
            guard rowOff + mrRowSize <= assemblyData.count else { break }
            let resOffset = Int(readUInt32(assemblyData, at: rowOff))
            let nameIdx = stringIdxSize == 4
                ? Int(readUInt32(assemblyData, at: rowOff + 8))
                : Int(readUInt16(assemblyData, at: rowOff + 8))
            let implVal = implCoded == 4
                ? Int(readUInt32(assemblyData, at: rowOff + 8 + stringIdxSize))
                : Int(readUInt16(assemblyData, at: rowOff + 8 + stringIdxSize))
            // Implementation == 0 means embedded in this assembly's CLR resources blob
            guard implVal == 0, nameIdx < stringsSize else { continue }

            let resName = readCString(assemblyData, at: strOff + nameIdx, maxEnd: strOff + stringsSize)
            let lower = resName.lowercased()
            guard lower.hasPrefix("costura."), lower.hasSuffix(".dll.compressed") else { continue }

            let rawDllLower = String(lower.dropFirst("costura.".count).dropLast(".compressed".count))
            let fileName = canonicalCaseNames[rawDllLower] ?? rawDllLower
            guard !fileName.isEmpty,
                  fileName != ".",
                  fileName != "..",
                  !fileName.contains("/"),
                  !fileName.contains("\\"),
                  !fileName.contains("..") else {
                throw VPilotError.costuraExtractionFailed("Unsafe embedded resource filename '\(fileName)'.")
            }

            let blobPos = resBaseOff + resOffset
            guard blobPos + 4 <= assemblyData.count else { continue }
            let compressedLen = Int(readUInt32(assemblyData, at: blobPos))
            let payloadStart = blobPos + 4
            let payloadEnd = payloadStart + compressedLen
            guard compressedLen > 0, payloadEnd <= assemblyData.count else { continue }

            let compressedSlice = assemblyData.subdata(in: payloadStart..<payloadEnd)
            let inflated = try inflateRawDeflate(compressedSlice, resourceName: resName)
            let outURL = destinationDirectory.appendingPathComponent(fileName)
            try fs.writeDataAtomically(inflated, to: outURL)
            extractedNames.append(fileName)
        }

        return extractedNames.sorted()
    }

    /// Inflates a raw RFC-1951 deflate stream using Apple's native `Compression` framework.
    public static func inflateRawDeflate(_ compressed: Data, resourceName: String = "") throws -> Data {
        guard !compressed.isEmpty else { return Data() }
        var dstCapacity = max(compressed.count * 4, 65_536)
        let maxCapacity = 64 * 1024 * 1024

        while dstCapacity <= maxCapacity {
            var dst = Data(count: dstCapacity)
            let decodedCount: Int = dst.withUnsafeMutableBytes { dstBuf in
                compressed.withUnsafeBytes { srcBuf in
                    guard let dstPtr = dstBuf.bindMemory(to: UInt8.self).baseAddress,
                          let srcPtr = srcBuf.bindMemory(to: UInt8.self).baseAddress else {
                        return 0
                    }
                    return compression_decode_buffer(
                        dstPtr, dstCapacity,
                        srcPtr, compressed.count,
                        nil,
                        COMPRESSION_ZLIB
                    )
                }
            }
            if decodedCount == 0 {
                throw VPilotError.costuraExtractionFailed("Corrupt deflate stream for resource '\(resourceName)'.")
            }
            if decodedCount < dstCapacity {
                dst.count = decodedCount
                return dst
            }
            dstCapacity *= 2
        }
        throw VPilotError.costuraExtractionFailed("Unable to inflate compressed resource '\(resourceName)'.")
    }

    private static func readUInt16(_ d: Data, at offset: Int) -> UInt16 {
        let i = d.startIndex + offset
        return UInt16(d[i]) | (UInt16(d[i + 1]) << 8)
    }

    private static func readUInt32(_ d: Data, at offset: Int) -> UInt32 {
        let i = d.startIndex + offset
        return UInt32(d[i])
            | (UInt32(d[i + 1]) << 8)
            | (UInt32(d[i + 2]) << 16)
            | (UInt32(d[i + 3]) << 24)
    }

    private static func readUInt64(_ d: Data, at offset: Int) -> UInt64 {
        UInt64(readUInt32(d, at: offset)) | (UInt64(readUInt32(d, at: offset + 4)) << 32)
    }

    private static func readCString(_ d: Data, at offset: Int, maxEnd: Int) -> String {
        let start = d.startIndex + offset
        let limit = min(d.startIndex + maxEnd, d.endIndex)
        guard start < limit else { return "" }
        var end = start
        while end < limit && d[end] != 0 { end += 1 }
        return String(decoding: d[start..<end], as: UTF8.self)
    }
}

// MARK: - VPilotManager

public struct VPilotManager: Sendable {
    public static let resampledmoPayloadName = "resampledmo-x86.dll"

    public let homeDirectory: URL
    public let prefixDirectory: URL
    /// The only vPilot release `install` will download and run.
    public let pinnedRelease: VPilotPinnedRelease
    private let fs: FileSystemProtocol
    private let http: HTTPFetching
    private let processRunner: ProcessRunning
    private let simConnectManager: SimConnectManager
    private let runningCheck: @Sendable () -> Bool

    /// - Parameters:
    ///   - pinnedRelease: The vPilot release to install and the hashes its downloads must have.
    ///     Tests pass one whose hashes match their stub downloads.
    ///   - isVPilotRunning: How to tell whether vPilot is running. Tests pass a constant
    ///     so they never depend on what happens to be running on the machine.
    public init(
        homeDirectory: URL = AthenaIdentity.homeDirectory(),
        prefixDirectory: URL? = nil,
        pinnedRelease: VPilotPinnedRelease = .current,
        fs: FileSystemProtocol = LocalFileSystem(),
        http: HTTPFetching = URLSessionHTTPFetcher(),
        processRunner: ProcessRunning = SystemProcessRunner(),
        simConnectManager: SimConnectManager? = nil,
        isVPilotRunning: @escaping @Sendable () -> Bool = { VPilotManager.isVPilotRunning() }
    ) {
        self.runningCheck = isVPilotRunning
        self.homeDirectory = homeDirectory
        self.prefixDirectory = prefixDirectory ?? AthenaIdentity.prefixesDirectory(home: homeDirectory).appendingPathComponent("vpilot", isDirectory: true)
        self.pinnedRelease = pinnedRelease
        self.fs = fs
        self.http = http
        self.processRunner = processRunner
        self.simConnectManager = simConnectManager ?? SimConnectManager(fs: fs)
    }

    public var vPilotDirectory: URL {
        prefixDirectory.appendingPathComponent("drive_c/users/crossover/AppData/Local/vPilot", isDirectory: true)
    }

    public var vPilotExeURL: URL {
        vPilotDirectory.appendingPathComponent("vPilot.exe")
    }

    public var vPilotConfigURL: URL {
        vPilotDirectory.appendingPathComponent("vPilotConfig.xml")
    }

    public var simConnectCfgURL: URL {
        vPilotDirectory.appendingPathComponent("SimConnect.cfg")
    }

    public var simConnectDLLURLInPrefix: URL {
        vPilotDirectory.appendingPathComponent("SimConnect.dll")
    }

    public var syswow64ResampledmoURL: URL {
        prefixDirectory.appendingPathComponent("drive_c/windows/syswow64/resampledmo.dll")
    }

    public var installRecordURL: URL {
        prefixDirectory.appendingPathComponent("athena-vpilot.json")
    }

    /// Finds an installed NotProton CrossOver runner that ships Rosetta 2 `x86_64-unix/wine`.
    public func findRosettaWineRunner() -> RosettaWineRunner? {
        RosettaWineRunner.find(homeDirectory: homeDirectory, fs: fs)
    }

    public func checkRunning() -> Bool {
        runningCheck()
    }

    public func inspect() -> VPilotState {
        let runner = findRosettaWineRunner()
        let installed = fs.fileExists(at: vPilotExeURL)
        let record = loadInstallRecord()
        let hasCostura = fs.fileExists(at: vPilotDirectory.appendingPathComponent("NLog.dll"))
            && fs.fileExists(at: vPilotDirectory.appendingPathComponent("NAudio.Wasapi.dll"))
        let hasResampler = fs.fileExists(at: URL(fileURLWithPath: syswow64ResampledmoURL.path + ".wine-orig"))
            && fs.fileExists(at: syswow64ResampledmoURL)
        let hasSimConnectDLL = fs.fileExists(at: simConnectDLLURLInPrefix)
        let hasSimConnectCfg = fs.fileExists(at: simConnectCfgURL)
        let hasConfig = fs.fileExists(at: vPilotConfigURL)

        return VPilotState(
            isInstalled: installed,
            installedVersion: record?.version ?? (installed ? pinnedRelease.version : nil),
            hasExtractedCosturaDLLs: hasCostura,
            hasResamplerProxy: hasResampler,
            hasSimConnectDLL: hasSimConnectDLL,
            hasSimConnectCfg: hasSimConnectCfg,
            hasUserConfig: hasConfig,
            runnerAvailable: runner != nil,
            runnerName: runner?.name,
            isRunning: installed ? runningCheck() : false,
            prefixPath: prefixDirectory.path,
            vPilotDirectoryPath: vPilotDirectory.path,
            configFilePath: vPilotConfigURL.path
        )
    }

    public func loadInstallRecord() -> VPilotInstallRecord? {
        guard fs.fileExists(at: installRecordURL),
              let data = try? fs.readData(at: installRecordURL) else {
            return nil
        }
        return try? JSONDecoder().decode(VPilotInstallRecord.self, from: data)
    }

    /// Full one-click install / repair of vPilot inside Athena Patch's isolated Rosetta 2 prefix.
    /// Always preserves existing `vPilotConfig.xml` across repairs and updates.
    ///
    /// Only `pinnedRelease` is installed. The installer and `SimConnect.dll` are hashed as soon as
    /// they are downloaded, and a mismatch throws `VPilotError.integrityCheckFailed` before the
    /// prefix is created or written to and before any process is started.
    @discardableResult
    public func install(
        msfsPrefix: URL?,
        payloadRepository: PayloadRepository,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> VPilotState {
        guard let runner = findRosettaWineRunner() else {
            throw VPilotError.runnerNotFound
        }

        // 1. Resolve or download Athena's resampledmo-x86.dll proxy
        progress?("Resolving Athena WASAPI audio resampler proxy...")
        var resampledmoURL = payloadRepository.resolvePayload(named: Self.resampledmoPayloadName)
        var syncFailureDetail: String?
        if resampledmoURL == nil {
            do {
                _ = try await payloadRepository.syncPayloads(names: [Self.resampledmoPayloadName])
                resampledmoURL = payloadRepository.resolvePayload(named: Self.resampledmoPayloadName)
            } catch {
                syncFailureDetail = error.localizedDescription
            }
        }
        guard let resampledmoSource = resampledmoURL else {
            let suffix = syncFailureDetail.map { " Download failed: \($0)." } ?? ""
            throw VPilotError.resamplerProxyMissing("Run `bash scripts/build-resampledmo-proxy.sh` or sync release payloads.\(suffix)")
        }

        // 2. Preserve user's vPilotConfig.xml across repairs/updates
        var preservedConfig: Data?
        if fs.fileExists(at: vPilotConfigURL) {
            preservedConfig = try? fs.readData(at: vPilotConfigURL)
        }

        // 3. Download the pinned vPilot installer & SimConnect.dll, and verify both before the
        //    prefix is touched or anything is run
        let installerURL = pinnedRelease.installerURL
        let version = pinnedRelease.version
        progress?("Downloading vPilot \(version) & SimConnect.dll...")
        let installerData: Data
        let simConnectData: Data
        do {
            installerData = try await http.fetchData(from: installerURL)
            simConnectData = try await http.fetchData(from: pinnedRelease.simConnectDLLURL)
        } catch {
            throw VPilotError.installerDownloadFailed(error.localizedDescription)
        }

        progress?("Verifying downloads...")
        let installerHash = try Self.verifiedSHA256(
            of: installerData,
            fileName: installerURL.lastPathComponent,
            expected: pinnedRelease.installerSHA256
        )
        let simConnectHash = try Self.verifiedSHA256(
            of: simConnectData,
            fileName: pinnedRelease.simConnectDLLURL.lastPathComponent,
            expected: pinnedRelease.simConnectDLLSHA256
        )

        let stagingDir = prefixDirectory.appendingPathComponent(".athena-staging", isDirectory: true)
        try fs.createDirectory(at: stagingDir)
        defer { try? fs.removeItem(at: stagingDir) }

        let installerFile = stagingDir.appendingPathComponent("vPilot-Setup-\(version).exe")
        try fs.writeDataAtomically(installerData, to: installerFile)

        // 4. Stop any running vPilot in this prefix and bootstrap Rosetta Wine prefix
        let wineEnv = Self.wineEnvironment(for: runner, prefix: prefixDirectory)
        _ = await processRunner.run(executable: runner.wineServer.path, arguments: ["-k"], environment: wineEnv)

        if !fs.fileExists(at: prefixDirectory.appendingPathComponent("system.reg")) {
            progress?("Initializing isolated Rosetta 2 Wine prefix...")
            let bootRes = await processRunner.run(
                executable: runner.wineLoader.path,
                arguments: ["wineboot", "--init"],
                environment: wineEnv
            )
            if bootRes.exitCode != 0 {
                throw VPilotError.wineCommandFailed(step: "prefix initialization", exitCode: bootRes.exitCode, detail: bootRes.output)
            }
            _ = await processRunner.run(executable: runner.wineServer.path, arguments: ["-w"], environment: wineEnv)
        }

        // 5. Run silent NSIS installer
        progress?("Installing vPilot \(version)...")
        let installRes = await processRunner.run(
            executable: runner.wineLoader.path,
            arguments: [installerFile.path, "/S"],
            environment: wineEnv
        )
        if installRes.exitCode != 0 {
            throw VPilotError.wineCommandFailed(step: "installer", exitCode: installRes.exitCode, detail: installRes.output)
        }
        _ = await processRunner.run(executable: runner.wineServer.path, arguments: ["-w"], environment: wineEnv)

        guard fs.fileExists(at: vPilotExeURL) else {
            throw VPilotError.wineCommandFailed(step: "installer verification", exitCode: 1, detail: "vPilot.exe was not found after installation.")
        }

        // 6. Install SimConnect.dll and unpack Costura.Fody DLLs from GeoVR.Client.dll
        progress?("Unpacking Audio for VATSIM dependencies...")
        try fs.writeDataAtomically(simConnectData, to: simConnectDLLURLInPrefix)

        let geoVRURL = vPilotDirectory.appendingPathComponent("GeoVR.Client.dll")
        var extractedCount = 0
        if fs.fileExists(at: geoVRURL) {
            let geoVRData = try fs.readData(at: geoVRURL)
            let extracted = try DotNetCosturaExtractor.extractCompressedDLLs(from: geoVRData, into: vPilotDirectory, fs: fs)
            extractedCount = extracted.count
        }

        // 7. Install Athena's resampledmo-x86.dll into syswow64 (preserving stock .wine-orig)
        progress?("Installing Athena WASAPI resampler proxy...")
        let origBackup = URL(fileURLWithPath: syswow64ResampledmoURL.path + ".wine-orig")
        if fs.fileExists(at: syswow64ResampledmoURL) && !fs.fileExists(at: origBackup) {
            try fs.copyItem(from: syswow64ResampledmoURL, to: origBackup)
        }
        try fs.copyItem(from: resampledmoSource, to: syswow64ResampledmoURL)
        let resamplerHash = (try? fs.sha256Hex(at: syswow64ResampledmoURL)).map { String($0.prefix(12)) }

        // 8. Wire SimConnect.cfg, MSFS 2024 model-matching symlink, and restore vPilotConfig.xml
        progress?("Wiring SimConnect.cfg and model matching...")
        try simConnectManager.writeClientConfig(to: simConnectCfgURL)
        if let msfsPrefix {
            try? linkMSFSAppData(fromMSFSPrefix: msfsPrefix)
        }
        if let preservedConfig {
            try fs.writeDataAtomically(preservedConfig, to: vPilotConfigURL)
        }

        // 9. Record install metadata
        let record = VPilotInstallRecord(
            version: version,
            installerURL: installerURL.absoluteString,
            installedAt: ISO8601DateFormatter().string(from: Date()),
            extractedCosturaCount: extractedCount,
            resampledmoSha256Prefix: resamplerHash,
            installerSha256: installerHash,
            simConnectSha256: simConnectHash
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try fs.writeDataAtomically(try encoder.encode(record), to: installRecordURL)

        return inspect()
    }

    /// Returns the lowercase hex SHA-256 of `data`, or throws `VPilotError.integrityCheckFailed`
    /// when it is not `expected`.
    static func verifiedSHA256(of data: Data, fileName: String, expected: String) throws -> String {
        let actual = PayloadRepository.sha256Hex(of: data).lowercased()
        let expected = expected.lowercased()
        guard actual == expected else {
            throw VPilotError.integrityCheckFailed(fileName: fileName, expected: expected, actual: actual)
        }
        return actual
    }

    /// Launches vPilot detached inside its isolated Rosetta 2 Wine prefix.
    public func launch(msfsPrefix: URL?, payloadRepository: PayloadRepository? = nil) throws {
        guard let runner = findRosettaWineRunner() else {
            throw VPilotError.runnerNotFound
        }
        guard fs.fileExists(at: vPilotExeURL) else {
            throw VPilotError.vPilotNotInstalled
        }

        // Keep SimConnect.cfg, MSFS symlink, and resampledmo.dll fresh before every launch.
        try simConnectManager.writeClientConfig(to: simConnectCfgURL)
        if let msfsPrefix {
            try? linkMSFSAppData(fromMSFSPrefix: msfsPrefix)
        }
        if let repo = payloadRepository,
           let resampledmoSource = repo.resolvePayload(named: Self.resampledmoPayloadName) {
            let origBackup = URL(fileURLWithPath: syswow64ResampledmoURL.path + ".wine-orig")
            if fs.fileExists(at: syswow64ResampledmoURL) && !fs.fileExists(at: origBackup) {
                try? fs.copyItem(from: syswow64ResampledmoURL, to: origBackup)
            }
            try? fs.copyItem(from: resampledmoSource, to: syswow64ResampledmoURL)
        }

        try processRunner.launchDetached(
            executable: runner.wineLoader.path,
            arguments: [vPilotExeURL.path],
            environment: Self.wineEnvironment(for: runner, prefix: prefixDirectory),
            currentDirectory: vPilotDirectory
        )
    }

    /// Cleanly stops vPilot and its isolated `wineserver-x86` without touching MSFS 2024's Wine prefix.
    public func stop() async {
        if let runner = findRosettaWineRunner() {
            let env = Self.wineEnvironment(for: runner, prefix: prefixDirectory)
            _ = await processRunner.run(executable: runner.wineServer.path, arguments: ["-k"], environment: env)
        }
        _ = await processRunner.run(executable: "/usr/bin/pkill", arguments: ["-9", "-f", "vPilot\\.exe"], environment: [:])
    }

    /// Symlinks MSFS 2024's AppData/Roaming folder into the vPilot prefix so vPilot can discover
    /// installed aircraft packages and Community liveries for model matching.
    public func linkMSFSAppData(fromMSFSPrefix msfsPrefix: URL) throws {
        try RosettaWineRunner.linkMSFSAppData(
            fromMSFSPrefix: msfsPrefix,
            intoPrefix: prefixDirectory,
            simConnectManager: simConnectManager,
            fs: fs
        )
    }

    public static func wineEnvironment(for runner: RosettaWineRunner, prefix: URL) -> [String: String] {
        RosettaWineRunner.baseWineEnvironment(for: runner, prefix: prefix, dllOverrides: "resampledmo=n")
    }

    public static func isVPilotRunning() -> Bool {
        SystemProcessRunner.isProcessRunning(matching: "vPilot\\.exe")
    }
}
