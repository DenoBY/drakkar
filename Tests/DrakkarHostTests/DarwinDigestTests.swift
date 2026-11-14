#if canImport(DrakkarHostDarwin)
    import DrakkarHost
    import DrakkarHostDarwin
    import DrakkarModel
    import DrakkarTestSupport
    import Foundation
    import Testing

    @Suite("Darwin SHA-256")
    struct DarwinDigestTests {
        @Test(
            "The macOS hasher gives the digest of the engine's own SHA-256, fed in pieces of any size",
            arguments: [0, 1, 55, 56, 63, 64, 65, 1000, (1 << 20) + 3]
        )
        func agreesWithOwn(count: Int) {
            let bytes = (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }
            var hasher = DarwinPlatform(processes: TestProcesses()).sha256()
            var start = 0
            var piece = 1
            while start < bytes.count {
                let end = min(bytes.count, start + piece)
                bytes[start..<end].withUnsafeBytes { hasher.update($0) }
                start = end
                piece = piece * 3 + 1
            }
            #expect(hasher.finalizeHex() == SHA256Digest.hex(of: Data(bytes)))
        }
    }
#endif
