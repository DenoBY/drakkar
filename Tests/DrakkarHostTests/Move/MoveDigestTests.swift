import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

/// A move hashes with the machine's SHA-256: the other machine checks the pack and the files by digests its own
/// hasher made, so both give the same.
@Suite("The SHA-256 of a move")
struct MoveDigestTests {
    @Test(
        "A file's entry and a pack's hash are the engine's own SHA-256 of the same bytes",
        arguments: [0, 1, (1 << 20) + 1]
    )
    func platformAgreesWithOwn(count: Int) throws {
        let folder = try LocalDisk().makeFolder(named: "drakkar-move-digest")
        defer { try? FileManager.default.removeItem(at: folder) }
        let bytes = Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        let file = folder.appending(path: "file", directoryHint: .notDirectory)
        try bytes.write(to: file)
        let platform = InProcessHost.systemPlatform.sha256
        let own: SHA256Source = { SHA256Digest.Hasher() }

        let entry = try MoveSnapshot.fileEntry(file, sha256: platform)
        #expect(entry == MoveFingerprint.entry(executable: false, link: false, sha256: SHA256Digest.hex(of: bytes)))
        #expect(entry == (try MoveSnapshot.fileEntry(file, sha256: own)))

        let pack = folder.appending(path: "pack", directoryHint: .notDirectory)
        let writer = try MovePackWriter(at: pack, sha256: platform)
        try writer.add(.file, path: "file", mode: 0o644, file: file)
        let written = writer.finish()
        let packed = try Data(contentsOf: pack)
        #expect(written == MovePackage(size: UInt64(packed.count), sha256: SHA256Digest.hex(of: packed)))
        #expect(try MovePackage.of(pack, sha256: platform) == written)
        #expect(try MovePackage.of(pack, sha256: own) == written)
    }
}
