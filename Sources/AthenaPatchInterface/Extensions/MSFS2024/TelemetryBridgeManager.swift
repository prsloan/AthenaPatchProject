// AthenaPatchInterface -- Coordinates the native macOS MSFS 2024 Telemetry & EFB Bridge:
// reads live ownship telemetry from MSFS 2024 SimConnect TCP (127.0.0.1:50500) and forwards it to
// native macOS Navigraph Simlink (localhost:5917) and/or LAN EFB apps (Garmin Pilot, ForeFlight,
// SkyDemon, FltPlan Go via XGPS/XATT UDP 49002 and FAA GDL90 UDP 4000).
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// Persisted user settings for the MSFS 2024 Telemetry & EFB Bridge.
public struct TelemetryBridgeConfig: Codable, Equatable, Sendable {
    public var simlinkEnabled: Bool
    public var efbUDPEnabled: Bool
    public var gdl90Enabled: Bool
    /// Empty string broadcasts to active LAN IPv4 subnets; a specific IPv4 address sends unicast.
    public var targetHost: String

    public init(
        simlinkEnabled: Bool = true,
        efbUDPEnabled: Bool = true,
        gdl90Enabled: Bool = true,
        targetHost: String = ""
    ) {
        self.simlinkEnabled = simlinkEnabled
        self.efbUDPEnabled = efbUDPEnabled
        self.gdl90Enabled = gdl90Enabled
        self.targetHost = targetHost
    }

    public var hasAnyOutputEnabled: Bool {
        simlinkEnabled || efbUDPEnabled || gdl90Enabled
    }

    /// Validates `targetHost`: empty (LAN broadcast) or a dotted IPv4 address.
    public static func isValidTargetHost(_ host: String) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        var addr = in_addr()
        return trimmed.withCString { inet_pton(AF_INET, $0, &addr) } == 1
    }
}

/// Live status snapshot of the MSFS 2024 Telemetry & EFB Bridge.
public struct TelemetryBridgeState: Equatable, Sendable {
    public var isRunning: Bool
    public var simConnectConnected: Bool
    public var simConnectAppName: String?
    public var simlinkAppInstalled: Bool
    public var simlinkConnected: Bool
    public var simlinkPacketsSent: Int
    public var efbPacketsSent: Int
    public var lastTelemetrySummary: String?
    public var lastError: String?
    public var config: TelemetryBridgeConfig

    public init(
        isRunning: Bool = false,
        simConnectConnected: Bool = false,
        simConnectAppName: String? = nil,
        simlinkAppInstalled: Bool = false,
        simlinkConnected: Bool = false,
        simlinkPacketsSent: Int = 0,
        efbPacketsSent: Int = 0,
        lastTelemetrySummary: String? = nil,
        lastError: String? = nil,
        config: TelemetryBridgeConfig = TelemetryBridgeConfig()
    ) {
        self.isRunning = isRunning
        self.simConnectConnected = simConnectConnected
        self.simConnectAppName = simConnectAppName
        self.simlinkAppInstalled = simlinkAppInstalled
        self.simlinkConnected = simlinkConnected
        self.simlinkPacketsSent = simlinkPacketsSent
        self.efbPacketsSent = efbPacketsSent
        self.lastTelemetrySummary = lastTelemetrySummary
        self.lastError = lastError
        self.config = config
    }
}

public enum TelemetryBridgeError: Error, LocalizedError, Equatable, Sendable {
    case invalidTargetHost(String)
    case noOutputsEnabled

    public var errorDescription: String? {
        switch self {
        case .invalidTargetHost(let host):
            return "Invalid target IPv4 address '\(host)'. Leave blank for LAN broadcast or enter an IPv4 address like 192.168.1.42."
        case .noOutputsEnabled:
            return "Enable at least one telemetry output (Navigraph Simlink, EFB XGPS/XATT, or GDL90) before starting the bridge."
        }
    }
}

/// Manages configuration persistence and the live async lifecycle of the MSFS 2024 Telemetry & EFB Bridge.
public final class TelemetryBridgeManager: @unchecked Sendable {
    public static let navigraphDownloadURL = URL(string: "https://navigraph.com/downloads")!

    private let fs: FileSystemProtocol
    private let configURL: URL
    private let lock = NSLock()
    private var liveState: TelemetryBridgeState
    private var configSnapshot: TelemetryBridgeConfig
    private var activeSimlinkClient: NavigraphSimlinkClient?
    private var lastPublishedSummaryAt: Date = .distantPast
    private var lastConfigReloadAt: Date = .distantPast

    public init(
        fs: FileSystemProtocol = LocalFileSystem(),
        configURL: URL? = nil
    ) {
        self.fs = fs
        let resolvedURL = configURL ?? AthenaIdentity.stateDirectory(home: AthenaIdentity.homeDirectory())
            .appendingPathComponent("msfs2024-telemetry.json")
        self.configURL = resolvedURL
        let loaded = Self.readConfig(from: resolvedURL, fs: fs)
        self.configSnapshot = loaded
        self.liveState = TelemetryBridgeState(
            simlinkAppInstalled: NavigraphSimlinkClient.isSimlinkAppInstalled(fs: fs),
            config: loaded
        )
    }

    public func loadConfig() -> TelemetryBridgeConfig {
        let loaded = Self.readConfig(from: configURL, fs: fs)
        lock.lock()
        configSnapshot = loaded
        liveState.config = loaded
        lock.unlock()
        return loaded
    }

    @discardableResult
    public func saveConfig(_ config: TelemetryBridgeConfig) throws -> TelemetryBridgeConfig {
        let trimmedHost = config.targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TelemetryBridgeConfig.isValidTargetHost(trimmedHost) else {
            throw TelemetryBridgeError.invalidTargetHost(trimmedHost)
        }
        var sanitized = config
        sanitized.targetHost = trimmedHost

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try fs.writeDataAtomically(try encoder.encode(sanitized), to: configURL)

        lock.lock()
        configSnapshot = sanitized
        liveState.config = sanitized
        let clientToDisconnect = sanitized.simlinkEnabled ? nil : activeSimlinkClient
        lock.unlock()
        clientToDisconnect?.disconnect()
        return sanitized
    }

    public func inspect() -> TelemetryBridgeState {
        let installed = NavigraphSimlinkClient.isSimlinkAppInstalled(fs: fs)
        lock.lock()
        liveState.simlinkAppInstalled = installed
        let snap = liveState
        lock.unlock()
        return snap
    }

    /// Runs the telemetry bridge until the calling task is cancelled. Automatically reconnects to both
    /// MSFS 2024 SimConnect TCP and native macOS Navigraph Simlink if either starts or restarts.
    ///
    /// When `waitForSimConnect` is `true` (used by the opt-in background daemon `--watch`), the bridge
    /// stays dormant with no active Simlink WebSocket or UDP sockets until MSFS starts listening on
    /// `simConnectPort`, then bridges telemetry for the duration of the flight and returns to standby
    /// when MSFS exits.
    public func run(
        simConnectPort: UInt16 = SimConnectManager.defaultPort,
        waitForSimConnect: Bool = false,
        simConnectPollIntervalNanoseconds: UInt64 = 3_000_000_000,
        simConnectProbe: (@Sendable (UInt16) -> Bool)? = nil,
        onStandbyPoll: (@Sendable () -> Void)? = nil,
        onStateChange: (@Sendable (TelemetryBridgeState) -> Void)? = nil
    ) async throws {
        let initialConfig = loadConfig()
        if waitForSimConnect {
            // In watch/daemon mode, stay quietly in standby if outputs are temporarily disabled
            // rather than throwing and causing launchd (KeepAlive=true) to crash-loop.
            try await runWatchingSimConnect(
                simConnectPort: simConnectPort,
                pollIntervalNanoseconds: simConnectPollIntervalNanoseconds,
                simConnectProbe: simConnectProbe ?? { SimConnectManager.probeListening(port: $0) },
                onStandbyPoll: onStandbyPoll,
                onStateChange: onStateChange
            )
            return
        }

        guard initialConfig.hasAnyOutputEnabled else {
            throw TelemetryBridgeError.noOutputsEnabled
        }
        guard TelemetryBridgeConfig.isValidTargetHost(initialConfig.targetHost) else {
            throw TelemetryBridgeError.invalidTargetHost(initialConfig.targetHost)
        }

        updateState(onStateChange) { state in
            state.isRunning = true
            state.simConnectConnected = false
            state.simConnectAppName = nil
            state.simlinkConnected = false
            state.simlinkPacketsSent = 0
            state.efbPacketsSent = 0
            state.lastTelemetrySummary = nil
            state.lastError = nil
            state.simlinkAppInstalled = NavigraphSimlinkClient.isSimlinkAppInstalled(fs: self.fs)
            state.config = initialConfig
        }
        defer {
            updateState(onStateChange) { state in
                state.isRunning = false
                state.simConnectConnected = false
                state.simlinkConnected = false
            }
        }

        await runBridgeSession(
            simConnectPort: simConnectPort,
            reconnectOnDisconnect: true,
            reloadConfigFromDisk: false,
            onStateChange: onStateChange
        )
    }

    private func runWatchingSimConnect(
        simConnectPort: UInt16,
        pollIntervalNanoseconds: UInt64,
        simConnectProbe: @escaping @Sendable (UInt16) -> Bool,
        onStandbyPoll: (@Sendable () -> Void)?,
        onStateChange: (@Sendable (TelemetryBridgeState) -> Void)?
    ) async throws {
        updateState(onStateChange) { state in
            state.isRunning = true
            state.simConnectConnected = false
            state.simlinkConnected = false
            state.lastError = nil
            state.simlinkAppInstalled = NavigraphSimlinkClient.isSimlinkAppInstalled(fs: self.fs)
        }
        defer {
            updateState(onStateChange) { state in
                state.isRunning = false
                state.simConnectConnected = false
                state.simlinkConnected = false
            }
        }

        while !Task.isCancelled {
            guard simConnectProbe(simConnectPort) else {
                onStandbyPoll?()
                try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
                continue
            }

            let freshConfig = loadConfig()
            guard freshConfig.hasAnyOutputEnabled, TelemetryBridgeConfig.isValidTargetHost(freshConfig.targetHost) else {
                try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
                continue
            }

            // SimConnect is live: open Simlink + UDP only for this flight session and close cleanly on disconnect.
            await runBridgeSession(
                simConnectPort: simConnectPort,
                reconnectOnDisconnect: false,
                reloadConfigFromDisk: true,
                onStateChange: onStateChange
            )

            if !Task.isCancelled {
                try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
            }
        }
    }

    /// Runs one structured SimConnect + Navigraph Simlink + EFB UDP session.
    ///
    /// When `reconnectOnDisconnect` is `false` (daemon watch mode), the session exits cleanly once
    /// MSFS disconnects so sockets close and the daemon returns to low-overhead standby.
    /// When `reloadConfigFromDisk` is `true`, `msfs2024-telemetry.json` is re-checked periodically
    /// so GUI config toggles take effect mid-flight inside the standalone background daemon.
    private func runBridgeSession(
        simConnectPort: UInt16,
        reconnectOnDisconnect: Bool,
        reloadConfigFromDisk: Bool,
        onStateChange: (@Sendable (TelemetryBridgeState) -> Void)?
    ) async {
        let simlinkClient = NavigraphSimlinkClient()
        let udpBroadcaster = EFBUDPBroadcaster()
        setActiveSimlinkClient(simlinkClient)
        defer {
            setActiveSimlinkClient(nil)
            simlinkClient.disconnect()
            udpBroadcaster.closeSocket()
            updateState(onStateChange) { state in
                state.simConnectConnected = false
                state.simlinkConnected = false
            }
        }

        await withTaskGroup(of: Void.self) { group in
            // Task 1: Navigraph Simlink v2 WebSocket client.
            group.addTask {
                while !Task.isCancelled {
                    let cfg = reloadConfigFromDisk ? self.reloadConfigIfStale() : self.currentConfig()
                    if !cfg.simlinkEnabled {
                        simlinkClient.disconnect()
                        self.updateState(onStateChange) { $0.simlinkConnected = false }
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        continue
                    }
                    await simlinkClient.runLoop(isEnabled: {
                        let latest = reloadConfigFromDisk ? self.reloadConfigIfStale() : self.currentConfig()
                        return latest.simlinkEnabled
                    }) { connected, errorMessage in
                        self.updateState(onStateChange) { state in
                            state.simlinkConnected = connected && state.config.simlinkEnabled
                            if let errorMessage, !errorMessage.isEmpty, state.config.simlinkEnabled {
                                state.lastError = "Navigraph Simlink: \(errorMessage)"
                            }
                        }
                    }
                }
            }

            // Task 2: MSFS 2024 SimConnect TCP client.
            group.addTask {
                let tcpClient = SimConnectTCPClient(host: "127.0.0.1", port: simConnectPort)

                while !Task.isCancelled {
                    await tcpClient.runSession { event in
                        switch event {
                        case .connected(let info):
                            self.updateState(onStateChange) { state in
                                state.simConnectConnected = true
                                state.simConnectAppName = info.applicationName
                                state.lastError = nil
                            }
                        case .telemetry(let telemetry):
                            let cfg = reloadConfigFromDisk ? self.reloadConfigIfStale() : self.currentConfig()
                            var simlinkInc = 0
                            if cfg.simlinkEnabled {
                                if simlinkClient.sendOwnship(telemetry) {
                                    simlinkInc = 1
                                }
                            } else {
                                simlinkClient.disconnect()
                            }
                            let efbInc = TelemetryBridgeConfig.isValidTargetHost(cfg.targetHost)
                                ? udpBroadcaster.send(
                                    telemetry,
                                    enableXGPSXATT: cfg.efbUDPEnabled,
                                    enableGDL90: cfg.gdl90Enabled,
                                    targetHost: cfg.targetHost
                                )
                                : 0
                            self.recordTelemetryTick(
                                summary: telemetry.summaryText,
                                simlinkIncrement: simlinkInc,
                                efbIncrement: efbInc,
                                onStateChange: onStateChange
                            )
                        case .disconnected:
                            self.updateState(onStateChange) { state in
                                state.simConnectConnected = false
                            }
                        }
                    }

                    if !reconnectOnDisconnect {
                        break
                    }
                    if !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                    }
                }
            }

            // Wait for the first task to exit (in single-session watch mode, SimConnect closing),
            // then cancel & drain the remaining sibling task before tearing down sockets.
            _ = await group.next()
            group.cancelAll()
            simlinkClient.disconnect()
            await group.waitForAll()
        }
    }

    /// Re-reads `msfs2024-telemetry.json` at most once every 2 seconds so the standalone daemon picks
    /// up GUI config edits mid-flight without hitting disk on every 5 Hz telemetry packet.
    private func reloadConfigIfStale(minInterval: TimeInterval = 2.0) -> TelemetryBridgeConfig {
        let now = Date()
        lock.lock()
        let shouldReload = now.timeIntervalSince(lastConfigReloadAt) >= minInterval
        if shouldReload {
            lastConfigReloadAt = now
        }
        let cached = configSnapshot
        lock.unlock()
        guard shouldReload else { return cached }
        return loadConfig()
    }

    private func recordTelemetryTick(
        summary: String,
        simlinkIncrement: Int,
        efbIncrement: Int,
        onStateChange: (@Sendable (TelemetryBridgeState) -> Void)?
    ) {
        let now = Date()
        lock.lock()
        liveState.simlinkPacketsSent += simlinkIncrement
        liveState.efbPacketsSent += efbIncrement
        liveState.lastTelemetrySummary = summary
        let shouldNotify = now.timeIntervalSince(lastPublishedSummaryAt) >= 0.5
        if shouldNotify {
            lastPublishedSummaryAt = now
        }
        let snapshot = liveState
        lock.unlock()
        if shouldNotify {
            onStateChange?(snapshot)
        }
    }

    private func setActiveSimlinkClient(_ client: NavigraphSimlinkClient?) {
        lock.lock()
        activeSimlinkClient = client
        lock.unlock()
    }

    private func currentConfig() -> TelemetryBridgeConfig {
        lock.lock()
        defer { lock.unlock() }
        return configSnapshot
    }

    private func updateState(
        _ callback: (@Sendable (TelemetryBridgeState) -> Void)?,
        _ mutate: (inout TelemetryBridgeState) -> Void
    ) {
        lock.lock()
        mutate(&liveState)
        let snapshot = liveState
        lock.unlock()
        callback?(snapshot)
    }

    private static func readConfig(from url: URL, fs: FileSystemReading) -> TelemetryBridgeConfig {
        guard fs.fileExists(at: url),
              let data = try? fs.readData(at: url),
              let decoded = try? JSONDecoder().decode(TelemetryBridgeConfig.self, from: data) else {
            return TelemetryBridgeConfig()
        }
        return decoded
    }
}
