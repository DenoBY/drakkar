import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

@Suite("Runs of setup and teardown")
struct ScriptRunsTests {
    @Test("A stop reaches the run it names, and one that came before its run stops it as it starts")
    func stops() async throws {
        let runs = ScriptRuns()
        let stopped = Mutex<[String]>([])
        let (first, early) = (UUID(), UUID())
        runs.start(first) {
            try? await Task.sleep(for: .seconds(60))
            if Task.isCancelled { stopped.withLock { $0.append("first") } }
        }
        runs.stop(early)
        runs.start(early) {
            if Task.isCancelled { stopped.withLock { $0.append("early") } }
        }
        runs.stop(first)
        #expect(await eventually { runs.isEmpty })
        #expect(stopped.withLock { Set($0) } == ["first", "early"])
        // A stop of a run that ended stops nothing that comes later under another id.
        runs.stop(first)
        let later = Mutex(false)
        runs.start(UUID()) { later.withLock { $0 = !Task.isCancelled } }
        #expect(await eventually { later.withLock { $0 } })
    }
}
