import Foundation
import DeviceHubCore
import DeviceHubTransport
import DeviceHubMedia
import NetworkExtension

enum GlideReconnectError: Error {
    case tunnel, unavailable, choose, pairing, network, portrait, busy
    case cellular(CellularPairingFailure)
}

enum CellularPairingFailure: String, Sendable {
    case discovery, route, noTraffic, noReply, incompleteConnection, connection, transport
    case authentication, verification, verificationTimeout

    var message: String {
        let reason = switch self {
        case .discovery: "Skydive couldn’t find the paired phone on cellular."
        case .route: "The local VPN route wasn’t ready on cellular."
        case .noTraffic: "The pairing request didn’t reach the local VPN."
        case .noReply: "The local VPN sent a pairing request but saw no reply."
        case .incompleteConnection: "The local VPN saw a reply but the connection failed."
        case .connection: "The iPhone pairing service didn’t connect on cellular."
        case .transport: "The pairing connection closed during verification."
        case .authentication: "The iPhone rejected the saved pairing."
        case .verification: "The iPhone couldn’t complete pairing verification."
        case .verificationTimeout: "Pairing verification timed out on cellular."
        }
        return reason + " Try Test phone control on Wi-Fi."
    }

    typealias Counters = (attempts: Int, replies: Int)

    static func classify(code: String?, stage: String?, before: Counters?, after: Counters?) -> Self {
        if code == "invalid_tunnel_address" { return .route }
        if code == "remote_pairing_connect_failed" {
            guard let before, let after, after.attempts >= before.attempts, after.replies >= before.replies
            else { return .connection }
            if after.attempts == before.attempts { return .noTraffic }
            return after.replies == before.replies ? .noReply : .incompleteConnection
        }
        switch stage {
        case "pair_verify_transport": return .transport
        case "pair_verify_peer_rejection", "pair_verify_m2_authentication",
             "pair_verify_m2_identifier", "pair_verify_m2_signature": return .authentication
        case "pair_verify_timeout": return .verificationTimeout
        default: return .verification
        }
    }
}

@MainActor extension ProbeModel {
    var readyToStream: Bool {
        guard phoneReady, let frame = latestFrame else { return false }
        return (0...1.5).contains(-frame.metadata.receivedAt.timeIntervalSinceNow)
    }

    // Called only following an explicit Start. Never start pairing here.
    func restorePhone() async throws {
        try Task.checkCancellation()
        if readyToStream { return }
        guard agentRun?.active != true, !pairing else { throw GlideReconnectError.busy }
        // Allow a returning foreground session to deliver its next frame.
        for _ in 0..<10 where closing || hasSession || connecting {
            try await Task.sleep(for:.milliseconds(150))
            if readyToStream { return }
        }
        guard !closing else { throw GlideReconnectError.busy }
        // Stop already closed the transport. Keep the idle paired client.
        if hasSession || connecting || discoveryActive { await stop() }
        try Task.checkCancellation()
        do { try await localConnection.connect(displayName:"Skydive") }
        catch { try Task.checkCancellation(); throw GlideReconnectError.tunnel }
        try Task.checkCancellation()
        let cellular = NativeResolvedEndpoint.cellularPairingEndpoint != nil
        let counters = cellular ? await localConnection.pairingCounters() : nil
        try Task.checkCancellation()
        let previousEvent = cellular ? await lastPairingEvent().sequence : nil
        await prepare()
        try Task.checkCancellation()
        guard initialized else { throw GlideReconnectError.network }
        startDiscovery()
        let saved = UserDefaults.standard.string(forKey:"glide.lastPhone")
        for _ in 0..<60 where devices.isEmpty {
            try await Task.sleep(for:.milliseconds(40))
        }
        try Task.checkCancellation()
        guard !devices.isEmpty else { throw GlideReconnectError.pairing }
        let selected: DeviceSummary
        if let saved, let match = devices.first(where:{ $0.id.rawValue == saved }) {
            selected = match
        } else if saved == nil && devices.count == 1 {
            // Upgrade from builds that saved only the connected-once flag.
            selected = devices[0]
        } else {
            throw GlideReconnectError.choose
        }
        do {
            try await waitForPhone(selected, cellularAfter: previousEvent, counters: counters)
            if cellular { recordCellularResult("ready") }
        } catch {
            if let issue = error as? GlideReconnectError, case let .cellular(reason) = issue,
               !Task.isCancelled {
                recordCellularResult(reason.rawValue)
            }
            if !closing && (hasSession || connecting || (cellular && discoveryActive)) { await stop() }
            throw error
        }
    }

    // Keep only one outcome label. No addresses, pairing material or screen data.
    private func recordCellularResult(_ outcome: String) {
        #if DEBUG && os(iOS) && !targetEnvironment(simulator)
        let file = URL.cachesDirectory.appending(path: "LastCellularCheck.txt")
        try? Data(outcome.utf8).write(to: file, options: [.atomic, .completeFileProtection])
        #endif
    }

    func waitForPhone(_ selected: DeviceSummary, cellularAfter previous: Int? = nil,
                      counters: CellularPairingFailure.Counters? = nil) async throws {
        let deadline = ContinuousClock.now.advanced(by:.seconds(25))
        var nextCheck = ContinuousClock.now
        var requested = false
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if requested && readyToStream {
                UserDefaults.standard.set(selected.id.rawValue,forKey:"glide.lastPhone")
                UserDefaults.standard.set(true,forKey:"glide.connectedOnce")
                return
            }
            if !requested, !backgrounded, canStart, discoveryActive,
               let target = devices.first(where:{ $0.id == selected.id && $0.reachability == .reachable }) {
                connect(to:target)
                requested = true
            }
            if !requested, let previous, ContinuousClock.now >= nextCheck {
                let event = await lastPairingEvent()
                try Task.checkCancellation()
                if event.sequence > previous && event.failed {
                    let after = event.code == "remote_pairing_connect_failed" ? await localConnection.pairingCounters() : nil
                    try Task.checkCancellation()
                    throw GlideReconnectError.cellular(.classify(code: event.code, stage: event.stage,
                                                                 before: counters, after: after))
                }
                if !discoveryActive { throw GlideReconnectError.cellular(.discovery) }
                nextCheck = ContinuousClock.now.advanced(by: .milliseconds(200))
            }
            if requested && !connecting && !hasSession { break }
            if requested && readyToStream { continue }
            try await Task.sleep(for:.milliseconds(40))
        }
        if hasSession, let frame = latestFrame, frame.metadata.orientation != .portrait {
            throw GlideReconnectError.portrait
        }
        if !requested, let previous {
            let event = await lastPairingEvent()
            try Task.checkCancellation()
            throw GlideReconnectError.cellular(event.sequence > previous ? .verificationTimeout : .discovery)
        }
        throw GlideReconnectError.unavailable
    }
}
