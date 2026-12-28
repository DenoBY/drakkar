import Testing

@testable import DrakkarLink

struct LinkKeysTests {
    @Test
    func secretKeysDoNotPrintTheirBytes() throws {
        let identity = try newIdentity()
        let secret = Hex.text(of: identity.link.revealed)
        let decimal = identity.link.revealed.map(String.init).joined(separator: ", ")
        var dumped = ""
        dump(identity, to: &dumped)
        for text in ["\(identity)", String(reflecting: identity), String(describing: identity.relay), dumped] {
            #expect(!text.contains(secret))
            #expect(!text.contains(decimal))
            #expect(text.contains("<secret>"))
        }
    }

    @Test
    func keysAreOf32Bytes() {
        #expect(AgreementKey(Array(repeating: 1, count: 31)) == nil)
        #expect(SigningKey(Array(repeating: 1, count: 33)) == nil)
        #expect(SigningPublicKey(Array(repeating: 1, count: 31)) == nil)
    }

    @Test
    func hexIsLowerCaseAndWhole() {
        #expect(ChannelNumber(hex: "0102030405060a0b")?.bytes == [1, 2, 3, 4, 5, 6, 10, 11])
        let refused = [
            "0102030405060A0B", "0102030405060a0", "0102030405060a0g", "0102030405060a0b0c", "", "\u{E9}0203040506070",
        ]
        #expect(refused.allSatisfy { ChannelNumber(hex: $0) == nil })
    }
}
