import DrakkarLocalFiles
import DrakkarTestSupport
import Foundation
import Testing

@Suite("The lock of a shared file", .hangGuard)
struct FileLockTests {
    private static func lockFile(of file: URL) -> String {
        file.path(percentEncoded: false) + ".lock"
    }

    @Test("The lock is held while the change runs and free after it")
    func heldDuringTheChange() async throws {
        let folder = try TempFolder()
        let file = folder.url.appending(path: "shared.json")
        let heldInside = await FileLock.holding(file) {
            let other = open(Self.lockFile(of: file), O_RDWR)
            defer { close(other) }
            return flock(other, LOCK_EX | LOCK_NB) != 0
        }
        #expect(heldInside)
        let other = open(Self.lockFile(of: file), O_RDWR)
        defer { close(other) }
        #expect(flock(other, LOCK_EX | LOCK_NB) == 0)
    }

    @Test("A lock its holder never gives back lets the change run without it")
    func stuckHolderDoesNotStopTheChange() async throws {
        let folder = try TempFolder()
        let file = folder.url.appending(path: "shared.json")
        let holder = open(Self.lockFile(of: file), O_RDWR | O_CREAT, 0o600)
        defer { close(holder) }
        #expect(flock(holder, LOCK_EX) == 0)

        let ran = await FileLock.holding(file) { true }

        #expect(ran)
    }
}
