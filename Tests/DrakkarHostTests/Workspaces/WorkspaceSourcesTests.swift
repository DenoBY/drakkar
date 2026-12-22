import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("Where workspace calls reach the engine", .hangGuard)
struct WorkspaceSourcesTests {
    @Test("Reaching the engine many times on a task's small stack does not overflow it")
    func manyReaches() async {
        let link = EngineLink()
        link.follow { nil }
        let engine = link.narrowed { $0 }
        let work = WorkspaceWorkSource()
        work.follow { _ in [] }
        let project = URL(fileURLWithPath: "/tmp/project")
        await Task.detached {
            for _ in 0..<50_000 {
                #expect(throws: HostError.offline) { try engine() }
                #expect(await work.status(of: project) != nil)
            }
        }.value
    }
}
