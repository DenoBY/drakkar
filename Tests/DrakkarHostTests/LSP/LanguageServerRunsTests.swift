import Foundation
import Testing

@testable import DrakkarHost

struct LanguageServerRunsTests {
    @Test("A close that comes before its open, as calls run side by side, keeps the server from starting")
    func closeBeforeOpen() async {
        let runs = LanguageServerRuns()
        let id = UUID()
        await runs.stop(id)
        #expect(await !runs.expect(id))
        // Told once: a later open of the id starts.
        #expect(await runs.expect(id))
    }

    @Test("A close between the answer and the stream's start keeps the work from running")
    func closeBeforeTheStream() async {
        let runs = LanguageServerRuns()
        let id = UUID()
        #expect(await runs.expect(id))
        await runs.stop(id)
        #expect(await !runs.add(id, Task {}))
    }
}
