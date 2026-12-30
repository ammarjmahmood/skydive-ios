import Foundation
import Testing
@testable import CellUseTunnel

struct TunnelPairingStatusTests {
    @Test func acceptsOnlyProviderCounterMessages() {
        for status in [TunnelPairingStatus.counts(0, 0), .counts(17, 6), .counts(Int.max, Int.max)] {
            #expect(TunnelPairingStatus.parse(Data(status.message.utf8)) == status)
        }
        for text in ["", "Tunnel SYN -1, SYN-ACK 2", "Tunnel SYN 5, SYN-ACK -2",
                     "Tunnel SYN 1 SYN-ACK 0", "Tunnel SYN 4, SYN-ACK 3 extra",
                     "Tunnel SYN 5, SYN-ACK 9999999999999999999999999"] {
            #expect(TunnelPairingStatus.parse(Data(text.utf8)) == .noResponse)
        }
        #expect(TunnelPairingStatus.parse(nil) == .noResponse)
        #expect(TunnelPairingStatus.parse(Data([0xff])) == .noResponse)
    }

    @Test @MainActor func firstResponseWins() async {
        let status = await TunnelPairingStatus.request { respond in
            respond(Data("Tunnel SYN 8, SYN-ACK 3".utf8))
            respond(nil)
        }
        #expect(status == .counts(8, 3))
        let failed = await TunnelPairingStatus.request { _ in throw TunnelError.connectionStopped }
        #expect(failed == .unavailable)
    }

    @Test @MainActor func missingAndLateResponsesAreSafe() async {
        var lateReply: (@Sendable (Data?) -> Void)?
        let status = await TunnelPairingStatus.request(timeout: .milliseconds(10)) { respond in
            lateReply = respond
        }
        #expect(status == .noResponse)
        lateReply?(Data("Tunnel SYN 2, SYN-ACK 1".utf8))
    }
}
