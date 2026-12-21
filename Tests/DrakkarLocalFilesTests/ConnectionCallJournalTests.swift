import DrakkarLocalFiles
import DrakkarTestSupport
import Foundation
import Testing

@Suite(.hangGuard)
struct ConnectionCallJournalTests {
    private let temp: TempFolder
    private let journal: ConnectionCallJournal
    private let lock: URL

    init() throws {
        temp = try TempFolder()
        lock = temp.url.appending(path: "calls.lock")
        journal = ConnectionCallJournal(
            file: temp.url.appending(path: "calls.json"),
            lock: lock,
            dates: .iso8601,
            log: .silent
        )
    }

    /// Takes the journal's lock as another process of Drakkar does; closing the descriptor gives it back.
    private func holdLock() throws -> Int32 {
        let descriptor = open(lock.path(percentEncoded: false), O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        try #require(descriptor >= 0)
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        return descriptor
    }

    @Test func aNoteWaitsForTheLockAnotherProcessHolds() async throws {
        let held = try holdLock()
        let noting = Task { await journal.note("logs", failure: nil, caller: "claude in shop") }
        #expect(journal.records().isEmpty)

        close(held)
        await noting.value

        #expect(journal.records()["logs"]?.caller == "claude in shop")
    }

    @Test func aNoteCancelledWhileItWaitsForTheLockEndsAndWritesNothing() async throws {
        let held = try holdLock()
        defer { close(held) }
        let noting = Task { await journal.note("logs", failure: nil, caller: "claude in shop") }

        noting.cancel()
        await noting.value

        #expect(journal.records().isEmpty)
    }
}
