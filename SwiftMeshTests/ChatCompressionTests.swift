import Foundation
import Testing
@testable import SwiftMesh

struct ChatCompressionTests {
    @Test func wireVectors() {
        for (plain, wire) in [
            ("the station is at the end of the road", "s:AT7IjSl0hwGrPyIBvQbo"),
            ("we will be there in the morning 🔒", "s:kfOYqg2gTg0LLSoJRgD/A/CflJI="),
            ("the the the the the", "s:AQ2cEwENAg==")
        ] {
            #expect(ChatCompression.smallerWireText(plain) == wire)
            #expect(ChatCompression.decode(wire) == plain)
            let received = PersistedMessage(deviceProfileID: "p", kind: .channel, channelIndex: 1,
                text: "Team A: " + wire, senderTimestamp: .now, isOutgoing: false)
            #expect(ChatCompression.display(received) == "Team A: " + plain)
        }
    }

    @Test func preservesPlainText() {
        for text in ["", "CHECK IN AT 0900", "45.525,-122.638", "👍🏽", "Привет, как дела?",
                     "s:the station is at the end of the road", "MECP/DRILL " + String(repeating: "the ", count: 10),
                     String(repeating: "a", count: 1025)] {
            #expect(ChatCompression.smallerWireText(text) == nil)
        }
        for wire in ["s:test", "s:", "s:/w==", "s:/g==", "s://8A", "s:AQ==", "s:not base64", "s:" + String(repeating: "A", count: 160)] {
            #expect(ChatCompression.decode(wire) == nil)
        }
    }

    @Test func everySingleCodeIsSafe() {
        for code in UInt8.min...UInt8.max {
            // The only seven-byte dictionary entry beats a six-byte envelope.
            let expected = code == 67 ? "http://" : nil
            #expect(ChatCompression.decode("s:" + Data([code]).base64EncodedString()) == expected)
        }
    }
}
