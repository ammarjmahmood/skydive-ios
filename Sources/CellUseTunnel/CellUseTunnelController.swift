import Foundation
#if os(iOS)
@preconcurrency import NetworkExtension

/// Host-app controller. Retain one instance per embedded provider identifier.
/// Starting the VPN does not establish pairing or a developer-service session.
@MainActor
public final class CellUseTunnelController {
    public let providerBundleIdentifier: String
    private var manager: NETunnelProviderManager?
    private var busy = false
    private var cancelled = false

    public init(providerBundleIdentifier: String) {
        self.providerBundleIdentifier = providerBundleIdentifier
    }

    public var status: NEVPNStatus { manager?.connection.status ?? .invalid }

    /// Saves the profile (iOS can ask for consent), starts it, and waits for connected.
    /// The timeout covers tunnel startup, not time spent in the system consent dialog.
    public func connect(configuration: TunnelConfiguration = .standard,
                        displayName: String = "cell-use local connection") async throws {
        guard !busy else { throw TunnelError.operationInProgress }
        guard !providerBundleIdentifier.isEmpty else { throw TunnelError.invalidConfiguration }
        busy = true
        cancelled = false
        defer { busy = false }

        let saved = try await NETunnelProviderManager.loadAllFromPreferences()
        try checkCancellation()
        let matches = saved.filter {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
                == providerBundleIdentifier
        }
        guard matches.count <= 1 else { throw TunnelError.invalidConfiguration }
        let manager = matches.first ?? NETunnelProviderManager()
        self.manager = manager
        let existing = manager.protocolConfiguration as? NETunnelProviderProtocol
        let existingConfiguration = try? TunnelConfiguration(providerValues: existing?.providerConfiguration)
        // A previous connection can still be stopping when the host retries.
        // Wait for that same profile rather than asking the user to retry again.
        if manager.connection.status == .disconnecting {
            let deadline = ContinuousClock.now.advanced(by: .seconds(15))
            while manager.connection.status == .disconnecting {
                try checkCancellation()
                guard ContinuousClock.now < deadline else { throw TunnelError.connectionTimedOut }
                try await Task.sleep(for: .milliseconds(150))
            }
        }
        if existingConfiguration == configuration, existing?.enforceRoutes == true,
           [.connected, .connecting, .reasserting].contains(manager.connection.status) {
            manager.connection.stopVPNTunnel()
            let deadline = ContinuousClock.now.advanced(by: .seconds(8))
            while manager.connection.status != .disconnected && manager.connection.status != .invalid {
                try checkCancellation()
                guard ContinuousClock.now < deadline else { throw TunnelError.connectionTimedOut }
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        let state = manager.connection.status
        if state == .connected || state == .connecting || state == .reasserting {
            guard existingConfiguration == configuration else { throw TunnelError.configurationInUse }
            try await waitUntilConnected(manager)
            return
        }
        guard state != .disconnecting else { throw TunnelError.operationInProgress }

        let tunnel = NETunnelProviderProtocol()
        tunnel.providerBundleIdentifier = providerBundleIdentifier
        tunnel.serverAddress = configuration.deviceAddress
        tunnel.providerConfiguration = configuration.providerValues
        tunnel.enforceRoutes = false
        tunnel.disconnectOnSleep = false
        manager.protocolConfiguration = tunnel
        manager.localizedDescription = displayName
        manager.isEnabled = true
        manager.isOnDemandEnabled = false
        try await manager.saveToPreferences()
        try checkCancellation()
        // Reload the saved configuration before requesting its connection.
        try await manager.loadFromPreferences()
        try checkCancellation()
        try manager.connection.startVPNTunnel()
        do {
            try await waitUntilConnected(manager)
        } catch {
            manager.connection.stopVPNTunnel()
            throw error
        }
    }

    /// Stops only the profile selected by this controller, including pending startup.
    public func disconnect() {
        cancelled = true
        manager?.connection.stopVPNTunnel()
    }

    public func pairingTraffic() async -> String {
        await pairingStatus().message
    }

    /// Cumulative TCP counters for the current tunnel, reset on provider restart.
    public func pairingCounters() async -> (attempts: Int, replies: Int)? {
        guard case let .counts(attempts, replies) = await pairingStatus() else { return nil }
        return (attempts, replies)
    }

    private func pairingStatus() async -> TunnelPairingStatus {
        guard let session = manager?.connection as? NETunnelProviderSession,
              session.status == .connected else { return .offline }
        return await TunnelPairingStatus.request { reply in
            try session.sendProviderMessage(Data([1]), responseHandler: reply)
        }
    }

    private func checkCancellation() throws {
        try Task.checkCancellation()
        if cancelled { throw CancellationError() }
    }

    private func waitUntilConnected(_ manager: NETunnelProviderManager) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(15))
        var sawStarting = false
        while clock.now < deadline {
            try checkCancellation()
            switch manager.connection.status {
            case .connected: return
            case .connecting, .reasserting: sawStarting = true
            case .invalid, .disconnecting: throw TunnelError.connectionStopped
            case .disconnected:
                if sawStarting { throw TunnelError.connectionStopped }
            @unknown default: throw TunnelError.connectionStopped
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw TunnelError.connectionTimedOut
    }
}
#endif

enum TunnelPairingStatus: Sendable, Equatable {
    case counts(Int, Int)
    case offline, unavailable, noResponse

    var message: String {
        switch self {
        case let .counts(attempts, replies): "Tunnel SYN \(attempts), SYN-ACK \(replies)"
        case .offline: "Tunnel offline"
        case .unavailable: "Tunnel status unavailable"
        case .noResponse: "No tunnel response"
        }
    }

    static func parse(_ data: Data?) -> Self {
        guard let data, data.count <= 64, let text = String(data: data, encoding: .utf8) else {
            return .noResponse
        }
        let fields = text.split(separator: " ")
        guard fields.count == 5, let attempts = Int(fields[2].dropLast()), attempts >= 0,
              let replies = Int(fields[4]), replies >= 0 else { return .noResponse }
        let result = Self.counts(attempts, replies)
        return text == result.message ? result : .noResponse
    }

    @MainActor
    static func request(timeout: Duration = .milliseconds(500),
                        send: (@escaping @Sendable (Data?) -> Void) throws -> Void) async -> Self {
        guard !Task.isCancelled else { return .noResponse }
        // The first reply wins. Finishing the stream on timeout or cancellation
        // makes any late provider callback harmless.
        let (responses, sink) = AsyncStream<Self>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let timer = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            sink.finish()
        }
        defer { timer.cancel(); sink.finish() }
        do {
            try send { data in
                sink.yield(Self.parse(data))
                sink.finish()
            }
        } catch { return .unavailable }
        for await response in responses { return response }
        return .noResponse
    }
}
