import PhoneProbeCore
import SwiftUI
import UIKit

@main
struct PhoneProbeApp: App {
    init() {
        SessionActivity.clearPreviousSessions()
        ContinuedWork.shared.prepareConfiguration()
    }
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if let mode = ProcessInfo.processInfo.environment["SKYDIVE_PAIRING_TEST"],
               ["cached", "wifi"].contains(mode) {
                LocalPairingCheck(mode: mode)
            } else {
                GlideHome()
            }
            #else
            GlideHome()
            #endif
        }
    }
}

#if DEBUG
import DeviceHubTransport

// A developer launch can check the cellular pairing path while Xcode is on
// Wi-Fi. Discovery performs Pair Verify only. Never open a control session.
private struct LocalPairingCheck: View {
    let mode: String
    @State private var message = "Checking local pairing…"

    var body: some View {
        Text(message).task {
            let file = URL.cachesDirectory.appending(path: "LocalPairingCheck.txt")
            try? "checking".write(to: file, atomically: true, encoding: .utf8)
            let result = await verify()
            message = result == "verified" ? "Local pairing verified" : "Local pairing check ended"
            try? (mode + " " + result).write(to: file, atomically: true, encoding: .utf8)
        }
    }

    private func verify() async -> String {
        guard (NativeResolvedEndpoint.cellularPairingEndpoint != nil) == (mode == "cached") else {
            return "route-unavailable"
        }
        let model = ProbeModel()
        do { try await model.localConnection.connect(displayName: "Skydive") }
        catch { return "tunnel-unavailable" }
        await model.prepare()
        var result = "discovery-timeout"
        for _ in 0..<120 {
            if Task.isCancelled { break }
            await model.refreshRouteDiagnostics()
            let snapshot = model.routeSnapshot
            if snapshot.verificationSuccesses > 0 {
                result = "verified"
                break
            }
            if let event = snapshot.events.last, event.outcome == "failed" {
                result = [event.operation, event.stage, event.code].compactMap { $0 }.joined(separator: " ")
                break
            }
            if snapshot.verificationAttempts > 0 { result = "verification-timeout" }
            try? await Task.sleep(for: .milliseconds(150))
        }
        await model.stop()
        return result
    }
}
#endif
