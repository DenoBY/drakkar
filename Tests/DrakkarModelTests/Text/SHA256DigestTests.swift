import Foundation
import Testing

@testable import DrakkarModel

#if canImport(CryptoKit)
    import CryptoKit
#endif

@Suite("SHA256Digest")
struct SHA256DigestTests {
    @Test("Known digests of FIPS 180-4")
    func knownDigests() {
        #expect(SHA256Digest.hex(of: Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(
            SHA256Digest.hex(of: Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        #expect(
            SHA256Digest.hex(of: Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))
                == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        )
    }

    #if canImport(CryptoKit)
        @Test(
            "Matches CryptoKit at every length around a block's padding",
            arguments: [0, 1, 55, 56, 63, 64, 65, 119, 120, 1000, 70_000]
        )
        func matchesCryptoKit(length: Int) {
            let data = Data((0..<length).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
            let expected = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            #expect(SHA256Digest.hex(of: data) == expected)
        }
    #endif

    @Test(
        "A digest fed in pieces matches the digest of the bytes at once",
        arguments: [0, 1, 55, 56, 63, 64, 65, 119, 120, 1000, 70_000]
    )
    func inPieces(length: Int) {
        let bytes = (0..<length).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }
        var hasher = SHA256Digest.Hasher()
        var offset = 0
        var piece = 1
        while offset < bytes.count {
            let end = min(offset + piece, bytes.count)
            hasher.update(bytes[offset..<end])
            offset = end
            piece = piece * 3 + 1
        }
        #expect(hasher.finalizeHex() == SHA256Digest.hex(of: Data(bytes)))
    }

    @Test("An expectation matches only the bytes it was made from")
    func expectation() {
        let expected = DiskExpectation(.bytes(Data("one".utf8)))
        #expect(expected.matches(.bytes(Data("one".utf8))))
        #expect(!expected.matches(.bytes(Data("two".utf8))))
        #expect(!expected.matches(.missing))
        #expect(DiskExpectation(.missing).matches(.missing))
        #expect(!DiskExpectation(.tooLarge(bytes: 9)).matches(.tooLarge(bytes: 9)))
    }
}
