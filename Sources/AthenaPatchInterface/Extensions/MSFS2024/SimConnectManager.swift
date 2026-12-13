// AthenaPatchInterface -- Opt-in MSFS 2024 SimConnect.xml / SimConnect.cfg manager and TCP liveness probe.
// Enables SimConnect TCP on 127.0.0.1:50500 (local Mac ATC clients like vPilot) and optionally
// 0.0.0.0:50500 (LAN companion apps) while preserving any pre-existing SimConnect.xml as a backup.
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

public struct SimConnectState: Equatable, Sendable {
    public let exists: Bool
    public let isManagedByAthena: Bool
    public let localEnabled: Bool
    public let lanEnabled: Bool
    public let port: UInt16
    public let filePath: String
    public let hasBackup: Bool

    public init(
        exists: Bool,
        isManagedByAthena: Bool = false,
        localEnabled: Bool = false,
        lanEnabled: Bool = false,
        port: UInt16 = SimConnectManager.defaultPort,
        filePath: String = "",
        hasBackup: Bool = false
    ) {
        self.exists = exists
        self.isManagedByAthena = isManagedByAthena
        self.localEnabled = localEnabled
        self.lanEnabled = lanEnabled
        self.port = port
        self.filePath = filePath
        self.hasBackup = hasBackup
    }
}

public enum SimConnectError: Error, LocalizedError, Sendable {
    case appDataDirectoryNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .appDataDirectoryNotFound(let prefix):
            return "MSFS 2024 AppData folder not found in prefix '\(prefix)'. Launch MSFS 2024 once via Steam first."
        }
    }
}

public struct SimConnectManager: Sendable {
    public static let defaultPort: UInt16 = 50500
    public static let athenaMarker = "<!-- Managed by Athena Patch -->"
    public static let backupSuffix = ".athena-backup"

    private let fs: FileSystemProtocol

    public init(fs: FileSystemProtocol = LocalFileSystem()) {
        self.fs = fs
    }

    /// Resolves the MSFS 2024 Roaming AppData folder and Windows username inside a Wine prefix.
    ///
    /// Precedence:
    /// 1. Whichever user folder (`steamuser` or `crossover`) actually contains `UserCfg.opt`.
    /// 2. An existing `AppData/Roaming/Microsoft Flight Simulator 2024` directory (`steamuser`, then `crossover`).
    /// 3. Pre-first-launch display preview (`exists: false`): prefers `steamuser` if `drive_c/users/steamuser`
    ///    exists (NotProton's default), else `crossover` if `drive_c/users/crossover` exists, else `steamuser`.
    public func resolveMSFSAppData(inPrefix prefix: URL) -> (username: String, url: URL, exists: Bool) {
        let roamingRelative = "AppData/Roaming/Microsoft Flight Simulator 2024"
        let candidates: [(username: String, url: URL)] = [
            ("steamuser", prefix.appendingPathComponent("drive_c/users/steamuser/\(roamingRelative)", isDirectory: true)),
            ("crossover", prefix.appendingPathComponent("drive_c/users/crossover/\(roamingRelative)", isDirectory: true)),
        ]
        // 1. Prefer the profile where MSFS actually wrote UserCfg.opt.
        for candidate in candidates where fs.fileExists(at: candidate.url.appendingPathComponent("UserCfg.opt")) {
            return (candidate.username, candidate.url, true)
        }
        // 2. Otherwise prefer an existing Roaming directory.
        for candidate in candidates where fs.directoryExists(at: candidate.url) {
            return (candidate.username, candidate.url, true)
        }
        // 3. Fallback preview before first launch (exists == false): prefer steamuser (NotProton default),
        //    falling back to crossover only when users/crossover exists without users/steamuser.
        let hasSteamUser = fs.directoryExists(at: prefix.appendingPathComponent("drive_c/users/steamuser", isDirectory: true))
        let hasCrossover = fs.directoryExists(at: prefix.appendingPathComponent("drive_c/users/crossover", isDirectory: true))
        if !hasSteamUser && hasCrossover {
            return ("crossover", candidates[1].url, false)
        }
        return ("steamuser", candidates[0].url, false)
    }

    /// Returns MSFS 2024's Roaming AppData directory only once MSFS has actually created it,
    /// so SimConnect / Community setup never guesses a Wine user folder before first launch.
    public func msfsAppDataDirectory(inPrefix prefix: URL) -> URL? {
        let resolved = resolveMSFSAppData(inPrefix: prefix)
        return resolved.exists ? resolved.url : nil
    }

    public func simConnectXMLURL(inPrefix prefix: URL) -> URL? {
        msfsAppDataDirectory(inPrefix: prefix)?.appendingPathComponent("SimConnect.xml")
    }

    public func backupURL(for xmlURL: URL) -> URL {
        URL(fileURLWithPath: xmlURL.path + Self.backupSuffix)
    }

    public func inspect(prefix: URL) -> SimConnectState {
        guard let xmlURL = simConnectXMLURL(inPrefix: prefix) else {
            return SimConnectState(exists: false)
        }
        let hasBackup = fs.fileExists(at: backupURL(for: xmlURL))
        guard fs.fileExists(at: xmlURL),
              let data = try? fs.readData(at: xmlURL),
              let text = String(data: data, encoding: .utf8) else {
            return SimConnectState(
                exists: false,
                filePath: xmlURL.path,
                hasBackup: hasBackup
            )
        }

        let managed = text.contains(Self.athenaMarker)
        let localEnabled = text.contains("<Address>127.0.0.1</Address>") && !isBlockDisabled(forAddress: "127.0.0.1", in: text)
        let lanEnabled = text.contains("<Address>0.0.0.0</Address>") && !isBlockDisabled(forAddress: "0.0.0.0", in: text)
        let port = parsePort(in: text) ?? Self.defaultPort

        return SimConnectState(
            exists: true,
            isManagedByAthena: managed,
            localEnabled: localEnabled,
            lanEnabled: lanEnabled,
            port: port,
            filePath: xmlURL.path,
            hasBackup: hasBackup
        )
    }

    /// Enables SimConnect TCP inside MSFS 2024's `SimConnect.xml`, preserving any pre-existing user file
    /// as `SimConnect.xml.athena-backup` on first modification.
    @discardableResult
    public func enable(
        inPrefix prefix: URL,
        allowLAN: Bool = false,
        port: UInt16 = SimConnectManager.defaultPort
    ) throws -> SimConnectState {
        guard let appData = msfsAppDataDirectory(inPrefix: prefix) else {
            throw SimConnectError.appDataDirectoryNotFound(prefix.path)
        }
        try fs.createDirectory(at: appData)
        let xmlURL = appData.appendingPathComponent("SimConnect.xml")
        let bakURL = backupURL(for: xmlURL)

        if fs.fileExists(at: xmlURL) && !fs.fileExists(at: bakURL) {
            if let existing = try? fs.readData(at: xmlURL),
               let text = String(data: existing, encoding: .utf8),
               !text.contains(Self.athenaMarker) {
                try fs.copyItem(from: xmlURL, to: bakURL)
            }
        }

        let xml = Self.renderSimConnectXML(allowLAN: allowLAN, port: port)
        try fs.writeDataAtomically(Data(xml.utf8), to: xmlURL)
        return inspect(prefix: prefix)
    }

    /// Disables Athena's SimConnect TCP config: restores the user's original backup if one existed,
    /// otherwise removes the Athena-managed `SimConnect.xml`.
    @discardableResult
    public func disable(inPrefix prefix: URL) throws -> SimConnectState {
        guard let xmlURL = simConnectXMLURL(inPrefix: prefix) else {
            return SimConnectState(exists: false)
        }
        let bakURL = backupURL(for: xmlURL)
        if fs.fileExists(at: bakURL) {
            try fs.copyItem(from: bakURL, to: xmlURL)
            try? fs.removeItem(at: bakURL)
        } else if fs.fileExists(at: xmlURL) {
            try fs.removeItem(at: xmlURL)
        }
        return inspect(prefix: prefix)
    }

    /// Writes a standard `SimConnect.cfg` file for TCP SimConnect clients (e.g. vPilot).
    public func writeClientConfig(
        to url: URL,
        host: String = "127.0.0.1",
        port: UInt16 = SimConnectManager.defaultPort
    ) throws {
        let cfg = Self.renderSimConnectCFG(host: host, port: port)
        try fs.writeDataAtomically(Data(cfg.utf8), to: url)
    }

    /// Non-blocking TCP probe checking whether MSFS 2024 is currently accepting SimConnect connections.
    public static func probeListening(
        host: String = "127.0.0.1",
        port: UInt16 = SimConnectManager.defaultPort,
        timeoutMs: Int32 = 150
    ) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard host.withCString({ Darwin.inet_pton(AF_INET, $0, &addr.sin_addr) }) == 1 else {
            return false
        }

        let res = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if res == 0 { return true }
        guard errno == EINPROGRESS else { return false }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let ready = Darwin.poll(&pfd, 1, timeoutMs)
        guard ready > 0 else { return false }

        var sockErr: Int32 = 0
        var errLen = socklen_t(MemoryLayout<Int32>.size)
        let gs = Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &sockErr, &errLen)
        return gs == 0 && sockErr == 0
    }

    // MARK: - XML / CFG Rendering & Parsing

    public static func renderSimConnectXML(allowLAN: Bool, port: UInt16 = defaultPort) -> String {
        let lanBlock = allowLAN ? """
            <SimConnect.Comm>
                <Disabled>False</Disabled>
                <Protocol>IPv4</Protocol>
                <Scope>global</Scope>
                <Address>0.0.0.0</Address>
                <MaxClients>64</MaxClients>
                <Port>\(port)</Port>
                <MaxRecvSize>4096</MaxRecvSize>
                <DisableNagle>False</DisableNagle>
            </SimConnect.Comm>

        """ : ""

        return """
        <?xml version="1.0" encoding="Windows-1252"?>
        \(athenaMarker)
        <SimBase.Document Type="SimConnect" version="1,0">
            <Descr>SimConnect Server Configuration</Descr>
            <Filename>SimConnect.xml</Filename>
            <Disabled>False</Disabled>
            <SimConnect.Comm>
                <Disabled>False</Disabled>
                <Protocol>IPv4</Protocol>
                <Scope>local</Scope>
                <Address>127.0.0.1</Address>
                <MaxClients>64</MaxClients>
                <Port>\(port)</Port>
                <MaxRecvSize>4096</MaxRecvSize>
                <DisableNagle>False</DisableNagle>
            </SimConnect.Comm>
        \(lanBlock)    <SimConnect.Comm>
                <Disabled>False</Disabled>
                <Protocol>Pipe</Protocol>
                <Scope>local</Scope>
                <Port>Custom/SimConnect</Port>
                <MaxClients>64</MaxClients>
                <MaxRecvSize>4096</MaxRecvSize>
                <DisableNagle>False</DisableNagle>
            </SimConnect.Comm>
        </SimBase.Document>
        """
    }

    public static func renderSimConnectCFG(host: String = "127.0.0.1", port: UInt16 = defaultPort) -> String {
        """
        [SimConnect]
        Protocol=IPv4
        Address=\(host)
        Port=\(port)
        MaxReceiveSize=4096
        DisableNagle=0
        """
    }

    private func isBlockDisabled(forAddress address: String, in xml: String) -> Bool {
        let blocks = xml.components(separatedBy: "<SimConnect.Comm>")
        for block in blocks.dropFirst() {
            let end = block.components(separatedBy: "</SimConnect.Comm>").first ?? block
            if end.contains("<Address>\(address)</Address>") {
                return end.lowercased().contains("<disabled>true</disabled>")
            }
        }
        return true
    }

    private func parsePort(in xml: String) -> UInt16? {
        let blocks = xml.components(separatedBy: "<SimConnect.Comm>")
        var fallbackPort: UInt16?
        for block in blocks.dropFirst() {
            let end = block.components(separatedBy: "</SimConnect.Comm>").first ?? block
            guard end.contains("<Protocol>IPv4</Protocol>"),
                  !end.lowercased().contains("<disabled>true</disabled>") else {
                continue
            }
            guard let start = end.range(of: "<Port>"),
                  let stop = end.range(of: "</Port>", range: start.upperBound..<end.endIndex) else {
                continue
            }
            let raw = end[start.upperBound..<stop.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            guard let port = UInt16(raw), port > 0 else { continue }
            if end.contains("<Address>127.0.0.1</Address>") || end.contains("<Address>0.0.0.0</Address>") {
                return port
            }
            if port >= 1024, fallbackPort == nil {
                fallbackPort = port
            }
        }
        return fallbackPort
    }
}
