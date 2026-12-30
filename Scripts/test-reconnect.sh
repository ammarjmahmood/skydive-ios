#!/bin/bash
set -eu
# Starting a display stream has coincided with system-wide mic silence.
# Require explicit screenshots at every app-side client construction site.
calls=$(grep -h 'NativeSessionClient.deviceHubLive(' Examples/CellUseDemo/*.swift)
test -n "$calls"
if echo "$calls" | grep -vF 'NativeSessionClient.deviceHubLive(probeScreenshots: true)'; then
    echo "Unexpected screen transport" >&2
    exit 1
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Compile the production coordinator against a deterministic phone and tunnel.
sed -e '/^import DeviceHub/d' -e '/^import NetworkExtension/d' -e 's/UserDefaults.standard/MockDefaults.shared/g' Examples/CellUseDemo/GlideReconnect.swift > "$tmp/reconnect.swift"
cat > "$tmp/test.swift" <<'SWIFT'
import Foundation
@MainActor final class MockDefaults {
    static let shared = MockDefaults()
    var values = [String:Any]()
    func string(forKey key:String) -> String? { values[key] as? String }
    func set(_ value:Any,forKey key:String) { values[key] = value }
}
@MainActor enum NativeResolvedEndpoint {
    static var cellularPairingEndpoint: Int?
}
struct DeviceSummary {
    struct ID: Equatable { let rawValue:String }
    enum State { case reachable, unavailable }
    let id:ID
    var reachability:State = .reachable
}
struct Frame {
    struct Metadata {
        enum Orientation { case portrait, landscape }
        var receivedAt = Date()
        var orientation = Orientation.portrait
    }
    var metadata = Metadata()
}
@MainActor final class Tunnel {
    var calls = 0
    var samples = 0
    func pairingCounters() async -> (attempts: Int, replies: Int)? {
        samples += 1
        return (samples, 2)
    }
    func connect(displayName:String) async throws { calls += 1 }
}
@MainActor final class ProbeModel {
    struct Agent { var active = false }
    var agentRun:Agent?
    var latestFrame:Frame?
    var hasSession = false, pairing = false, connecting = false, closing = false
    var initialized = false, backgrounded = false, canStart = true, discoveryActive = false
    var phoneReady:Bool { hasSession && latestFrame?.metadata.orientation == .portrait }
    let localConnection = Tunnel()
    var devices = [DeviceSummary(id:.init(rawValue:"one"))]
    var opened:String?
    var fail = false
    var stops = 0
    var sequence = 0
    var failedVerification = false
    func lastPairingEvent() async -> (sequence: Int, failed: Bool, code: String?, stage: String?) {
        (sequence, failedVerification, "remote_pairing_connect_failed", "pair_verify")
    }
    func stop() async { stops += 1; discoveryActive = false; hasSession = false; latestFrame = nil }
    func prepare() async { initialized = true }
    func startDiscovery() {
        discoveryActive = true
        if failedVerification { sequence += 1 }
    }
    func connect(to device:DeviceSummary) {
        opened = device.id.rawValue
        if !fail { hasSession = true; latestFrame = Frame() }
    }
}
@main struct Test {
    @MainActor static func main() async throws {
        let model = ProbeModel()
        try await model.restorePhone()
        precondition(model.opened == "one" && model.readyToStream)
        try await model.restorePhone()
        precondition(model.localConnection.calls == 1)
        model.latestFrame = nil
        Task { @MainActor in model.latestFrame = Frame() }
        try await model.restorePhone()
        precondition(model.localConnection.calls == 1)
        model.latestFrame?.metadata.receivedAt = .distantPast
        model.devices.insert(.init(id:.init(rawValue:"two")),at:0)
        try await model.restorePhone()
        precondition(model.localConnection.calls == 2 && model.opened == "one")
        await model.stop()
        model.opened = nil
        model.devices.removeLast()
        do { try await model.restorePhone(); fatalError() } catch GlideReconnectError.choose {}
        precondition(model.opened == nil)
        MockDefaults.shared.values = [:]
        model.devices.append(.init(id:.init(rawValue:"three")))
        do { try await model.restorePhone(); fatalError() } catch GlideReconnectError.choose {}
        model.devices.removeLast()
        model.devices[0].reachability = .unavailable
        let task = Task { try await model.restorePhone() }
        try await Task.sleep(for:.milliseconds(70))
        task.cancel()
        do { try await task.value; fatalError() } catch is CancellationError {}
        precondition(model.opened == nil)
        model.devices[0].reachability = .reachable
        model.fail = true
        do { try await model.restorePhone(); fatalError() } catch GlideReconnectError.unavailable {}
        model.devices = []
        do { try await model.restorePhone(); fatalError() } catch GlideReconnectError.pairing {}
        let idle = ProbeModel()
        idle.initialized = true
        idle.discoveryActive = false
        try await idle.restorePhone()
        precondition(idle.stops == 0 && idle.readyToStream)
        await idle.stop()
        try await idle.restorePhone()
        precondition(idle.readyToStream && idle.opened == "one")
        NativeResolvedEndpoint.cellularPairingEndpoint = 1
        let cellular = ProbeModel()
        try await cellular.restorePhone()
        precondition(cellular.localConnection.calls == 1 && cellular.readyToStream)
        await cellular.stop()
        cellular.devices[0].reachability = .unavailable
        cellular.failedVerification = true
        do { try await cellular.restorePhone(); fatalError() } catch GlideReconnectError.cellular(.noReply) {}
        typealias Failure = CellularPairingFailure
        let tcp = "remote_pairing_connect_failed"
        precondition(Failure.classify(code: tcp, stage: nil, before: (9, 7), after: (9, 7)) == .noTraffic)
        precondition(Failure.classify(code: tcp, stage: nil, before: (9, 7), after: (10, 8)) == .incompleteConnection)
        precondition(Failure.classify(code: tcp, stage: nil, before: (9, 7), after: (0, 0)) == .connection)
        precondition(Failure.classify(code: tcp, stage: nil, before: nil, after: (10, 8)) == .connection)
        precondition(Failure.classify(code: "invalid_tunnel_address", stage: nil, before: nil, after: nil) == .route)
        precondition(Failure.classify(code: nil, stage: "pair_verify_transport", before: nil, after: nil) == .transport)
        precondition(Failure.classify(code: nil, stage: "pair_verify_peer_rejection", before: nil, after: nil) == .authentication)
        precondition(!cellular.discoveryActive && !cellular.hasSession)
        cellular.failedVerification = false
        cellular.devices[0].reachability = .reachable
        NativeResolvedEndpoint.cellularPairingEndpoint = nil
        try await cellular.restorePhone()
        precondition(cellular.readyToStream && cellular.localConnection.calls == 3)
        print("Reconnect, cellular startup, failed verification, Wi-Fi recovery, cancellation and repeated screenshot sessions passed")
    }
}
SWIFT
source Scripts/test-simulator.sh
compile_swift_fixture -swift-version 6 "$tmp/reconnect.swift" "$tmp/test.swift" -o "$tmp/test"
run_swift_fixture "$tmp/test"
