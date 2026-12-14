import DrakkarLocalFiles
import DrakkarTestSupport
import Foundation
import Synchronization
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
        let heldInside = try await FileLock.holding(file, cancelled: CancellationError()) {
            () throws(CancellationError) in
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

        let ran = try await FileLock.holding(file, cancelled: CancellationError()) { () throws(CancellationError) in
            true
        }

        #expect(ran)
    }

    @Test("A task cancelled while it waits for the lock gives up without running the change")
    func cancelledWaitGivesUp() async throws {
        let folder = try TempFolder()
        let file = folder.url.appending(path: "shared.json")
        let holder = open(Self.lockFile(of: file), O_RDWR | O_CREAT, 0o600)
        defer { close(holder) }
        #expect(flock(holder, LOCK_EX) == 0)
        let ran = Mutex(false)

        let waiting = Task {
            try await FileLock.holding(file, cancelled: CancellationError()) { () throws(CancellationError) in
                ran.withLock { $0 = true }
            }
        }
        waiting.cancel()

        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(!ran.withLock { $0 })
    }
}
