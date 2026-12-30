#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
src=.build/devicehub/Packages/DeviceHubKit/Sources/DeviceHubTransport
if [ ! -f "$src/RemotePairingBonjourTransport.swift" ]; then
    echo "Bootstrap the patched DeviceHub sources before running discovery tests." >&2
    exit 1
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Compile the production discovery actor, TXT parser, resolver and verification
# queue without the iOS, Keychain, network, or package manager dependencies.
python3 - "$src" > "$tmp/discovery.swift" <<'PY'
from pathlib import Path
import sys
src = Path(sys.argv[1])
for name in ("BonjourBoundary", "RemotePairingTXT", "KnownDeviceResolver",
             "RemotePairingBonjourTransport+CandidateVerification"):
    print((src / (name + ".swift")).read_text().replace("import DeviceHubCore", ""))
actor = (src / "RemotePairingBonjourTransport.swift").read_text()
print(actor[actor.index("public actor RemotePairingBonjourTransport"):actor.index("    /// Builds the live transport")])
body = actor[actor.index("    private func beginAvailability("):actor.index("private extension BonjourTransportObservation")]
# Redirect only the cache location. Never read or write a user's real hint.
start = body.index("    private static var discoveryFile:")
end = body.index("\n    }", start) + len("\n    }")
print(body[:start] + "    private static var discoveryFile: URL? { Test.cache }" + body[end:])
PY

cat >> "$tmp/discovery.swift" <<'SWIFT'
public struct DeviceID: Hashable, Sendable { let rawValue: String }
public enum DeviceReachability: Sendable, Equatable { case reachable, unavailable }
struct NativeResolvedEndpoint: Equatable, Sendable {
    enum Family: Sendable { case ipv4, ipv6 }
    let family = Family.ipv4
    let scopeID: UInt32 = 0
    let port: UInt16 = 49152
    let address: Data
    static var cellularPairingEndpoint: Self? {
        CommandLine.arguments[1] == "wifi" ? nil : Self(address: Data([10, 7, 0, 1]))
    }
}

actor Calls {
    var starts = 0
    var verified: [ValidatedRemotePairingService] = []
    func start() { starts += 1 }
    func verify(_ service: ValidatedRemotePairingService) { verified.append(service) }
}

extension RemotePairingBonjourTransport {
    // Use an unbounded stream to check every emitted state. Await the actual
    // verification task, so the test never depends on callback timing.
    func exercise(_ announcement: BonjourResolvedServiceSnapshot?) async throws -> [[DeviceReachability]] {
        let token = UUID()
        let (stream, sink) = AsyncThrowingStream<[RemotePairingAvailability], Error>.makeStream()
        await beginAvailability(token: token, continuation: sink)
        if let announcement {
            await receiveBrowserEvent(.resolved(announcement), token: token)
        }
        await candidateVerificationTask?.value
        await finishAvailability(token: token, error: nil)
        sink.finish()
        var states: [[DeviceReachability]] = []
        for try await values in stream { states.append(values.map(\.reachability)) }
        return states
    }
}

@main struct Test {
    static let cache = URL(fileURLWithPath: CommandLine.arguments[2])
    static func main() async throws {
        let scenario = CommandLine.arguments[1]
        let known = try KnownRemotePairingDevice(deviceID: DeviceID(rawValue: "phone"),
            alternateIRK: Data(repeating: 42, count: 16))
        let name = UUID().uuidString
        let txt = try RemotePairingTXTCodec.encode([
            .init(key: .identifier, value: name), .init(key: .flags, value: "0"),
            .init(key: .version, value: "26"), .init(key: .minimumVersion, value: "8"),
            .init(key: .authTag, value: known.authTag(for: name).base64EncodedString())
        ])
        let age: TimeInterval = scenario == "expired" ? 604801 : (scenario == "future" ? -3600 : 604790)
        let hint = RemotePairingBonjourTransport.LocalDiscoveryHint(
            name: name, txt: scenario == "bad-txt" ? Data([255]) : txt,
            saved: Date().addingTimeInterval(-age))
        let encoded = try PropertyListEncoder().encode(hint)
        if scenario != "missing" {
            try (scenario == "bad-plist" ? Data([255]) : encoded).write(to: cache)
        }
        let other = try KnownRemotePairingDevice(deviceID: DeviceID(rawValue: "other"),
            alternateIRK: Data(repeating: 17, count: 16))
        let devices = scenario == "unpaired" ? [] : [scenario == "wrong-phone" ? other : known]
        let calls = Calls()
        let transport = RemotePairingBonjourTransport(
            loadKnownDevices: { devices },
            loadPairableHostIdentity: { fatalError("Unexpected pairing") },
            browser: BonjourBrowserClient(start: { _ in await calls.start() }, stop: {}),
            publisher: BonjourPublisherClient(start: { _, _ in fatalError("Unexpected publish") }, stop: {}),
            verifyCandidate: { deviceID, service in
                precondition(deviceID == known.deviceID, scenario)
                await calls.verify(service)
                return scenario != "reject"
            }, observe: { _ in })
        let wifi = BonjourResolvedServiceSnapshot(serviceName: name, hostName: "phone.local.",
            port: 49152, resolvedEndpoints: [.init(address: Data([192, 168, 1, 2]))], txtRecord: txt)
        let states = try await transport.exercise(scenario == "wifi" ? wifi : nil)
        let starts = await calls.starts
        let verified = await calls.verified
        let local = scenario == "cellular" || scenario == "reject"
        precondition(starts == (local ? 0 : 1), "Wrong browser start count: \(scenario)")
        if local || scenario == "wifi" {
            let endpoints = local ? [NativeResolvedEndpoint.cellularPairingEndpoint!] : wifi.resolvedEndpoints
            precondition(verified.count == 1 && verified[0].resolvedEndpoints == endpoints, scenario)
            precondition(verified[0].identifier == name, scenario)
        } else {
            precondition(verified.isEmpty, scenario)
        }
        let accepted = scenario == "cellular" || scenario == "wifi"
        let initial: [DeviceReachability] = devices.isEmpty ? [] : [.unavailable]
        precondition(states == (accepted ? [initial, [.reachable]] : [initial]), scenario)
        if local {
            let after = try Data(contentsOf: cache)
            precondition(after == encoded, "A cached replay must not renew its own lifetime")
        }
    }
}
SWIFT

source Scripts/test-simulator.sh
compile_swift_fixture -swift-version 6 -parse-as-library "$tmp/discovery.swift" -o "$tmp/check"
for scenario in wifi cellular reject missing expired future bad-plist bad-txt wrong-phone unpaired; do
    run_swift_fixture "$tmp/check" "$scenario" "$tmp/$scenario.plist"
done
echo "10 Wi-Fi and cellular discovery checks passed"
