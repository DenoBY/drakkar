import Testing

@testable import DrakkarLink

struct EnvelopeTests {
    private let header = Array(repeating: UInt8(7), count: 24)

    @Test
    func kindsOfThisVersionAreRead() {
        for kind in [Envelope.Kind.handshake, .message, .noChannel, .push] {
            #expect(Envelope([kind.rawValue] + header)?.kind == kind)
        }
    }

    @Test(arguments: [0x00, 0x04, 0x7F, 0x81, 0xFF] as [UInt8])
    func anotherKindIsDropped(kind: UInt8) {
        #expect(Envelope([kind] + header + [1]) == nil)
    }

    @Test
    func lengthIsHeldToTheRelays() {
        #expect(Envelope([]) == nil)
        #expect(Envelope([2] + header.dropLast()) == nil)
        #expect(Envelope([2] + header + Array(repeating: 0, count: 65536 - 25)) != nil)
        #expect(Envelope([2] + header + Array(repeating: 0, count: 65536 - 24)) == nil)
    }

    @Test
    func longestMessageOfAChannelFits() throws {
        var (phone, _) = try pairOfCores()
        _ = phone.offer(pattern(ChannelMessage.mostBytes))
        let body = try required(phone.next(at: .zero))
        let envelope = Envelope(.message, machine: phone.machine, channel: phone.number, body: body)
        #expect(envelope.bytes.count <= Envelope.maximumBytes)
    }
}
