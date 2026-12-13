import Foundation
import Testing

@testable import DrakkarHost

struct LanguageServerRunsTests {
    @Test("A close that comes before its open, as calls run side by side, keeps the server from starting")
    func closeBeforeOpen() async {
        let runs = LanguageServerRuns()
        let id = UUID()
        await runs.stop(id)
        #expect(await !runs.expect(id, directory: "/x/app", input: nil))
        // Told once: a later open of the id starts.
        #expect(await runs.expect(id, directory: "/x/app", input: nil))
    }

    @Test("What a server that ended wrote stays after its close: the client's stop and its question about it race")
    func errorsAfterClose() async {
        let runs = LanguageServerRuns()
        let id = UUID()
        #expect(await runs.expect(id, directory: "/x/app", input: nil))
        #expect(await runs.add(id, Task {}) { true })
        await runs.noteErrors(Array("boom\n".utf8), of: id)
        await runs.end(id)
        await runs.stop(id)
        #expect(await runs.errors(of: id, waitingUpTo: .zero) == "boom")
    }

    @Test("A close between the answer and the stream's start keeps the work from running")
    func closeBeforeTheStream() async {
        let runs = LanguageServerRuns()
        let id = UUID()
        #expect(await runs.expect(id, directory: "/x/app", input: nil))
        await runs.stop(id)
        #expect(await !runs.add(id, Task {}) { true })
    }
}
