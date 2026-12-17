import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

@Suite("Runs of setup and teardown", .hangGuard)
struct ScriptRunsTests {
    @Test("A stop reaches the run it names, and one that came before its run stops it as it starts")
    func stops() async throws {
        let runs = ScriptRuns()
        let bag = TaskBag()
        let stopped = Mutex<[String]>([])
        let (first, early) = (UUID(), UUID())
        runs.start(first, in: bag) {
            try? await Task.sleep(for: .seconds(60))
            if Task.isCancelled { stopped.withLock { $0.append("first") } }
        }
        runs.stop(early)
        runs.start(early, in: bag) {
            if Task.isCancelled { stopped.withLock { $0.append("early") } }
        }
        runs.stop(first)
        #expect(await eventually { runs.isEmpty })
        #expect(stopped.withLock { Set($0) } == ["first", "early"])
        // A stop of a run that ended stops nothing that comes later under another id.
        runs.stop(first)
        let later = Mutex(false)
        runs.start(UUID(), in: bag) { later.withLock { $0 = !Task.isCancelled } }
        #expect(await eventually { later.withLock { $0 } })
    }

    @Test("A stop of a job reaches the part it runs and each part after, not what runs between them")
    func jobParts() async throws {
        let runs = ScriptRuns()
        let job = UUID()
        let started = Mutex(false)
        let first = Task {
            await runs.part(of: job) {
                started.withLock { $0 = true }
                try? await Task.sleep(for: .seconds(60))
                return Task.isCancelled
            }
        }
        #expect(await eventually { started.withLock { $0 } })
        runs.stop(job)
        #expect(await first.value)
        // Between the parts the job goes on; the next part is stopped as it starts.
        #expect(!Task.isCancelled)
        #expect(await runs.part(of: job) { Task.isCancelled })
        runs.end(job)
        #expect(await runs.part(of: job) { !Task.isCancelled })

        // A stop that comes between two parts of another job stops the next.
        let other = UUID()
        #expect(await runs.part(of: other) { !Task.isCancelled })
        runs.stop(other)
        #expect(await runs.part(of: other) { Task.isCancelled })
        runs.end(other)
        #expect(runs.isEmpty)
    }
}
