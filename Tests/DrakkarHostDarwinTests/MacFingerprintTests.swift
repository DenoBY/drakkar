import DrakkarHostDarwin
import Testing

@Suite struct MacFingerprintTests {
    @Test func sameMacHasOneFingerprintAndItIsAHash() throws {
        let fingerprint = try MacFingerprint.current()
        #expect(try MacFingerprint.current() == fingerprint)
        #expect(fingerprint.rawValue.count == 64 && fingerprint.rawValue.allSatisfy(\.isHexDigit))
    }
}
