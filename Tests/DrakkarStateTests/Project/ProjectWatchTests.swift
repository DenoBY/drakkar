import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@Suite("Project watch")
@MainActor
struct ProjectWatchTests {
    @Test("A refresh the watch let go at its stop does not clear the refresh scheduled since")
    func stoppedRefreshKeepsTheNextOne() async throws {
        let harness = Harness(repository: FakeRepository())
        let project = await harness.open()
        harness.inventory.slowRead.holdNext()
        project.watch.scheduleRefresh()
        let stopped = try #require(project.watch.refreshTask)
        #expect(await eventually { harness.inventory.slowRead.isHolding })

        project.stopWatching()
        project.watch.scheduleRefresh()
        let next = try #require(project.watch.refreshTask)
        harness.inventory.slowRead.release()
        harness.inventory.slowRead.holdNext()
        await stopped.value
        #expect(project.watch.refreshTask == next)

        #expect(await eventually { harness.inventory.slowRead.isHolding })
        harness.inventory.slowRead.release()
        #expect(await eventually { project.watch.refreshTask == nil })
    }

    @Test("A refresh the watch let go at its stop starts none of the requests that waited for it")
    func stoppedRefreshStartsNoOther() async throws {
        let harness = Harness(repository: FakeRepository())
        let project = await harness.open()
        harness.inventory.slowRead.holdNext()
        project.watch.scheduleRefresh()
        let stopped = try #require(project.watch.refreshTask)
        #expect(await eventually { harness.inventory.slowRead.isHolding })

        project.watch.scheduleRefresh()
        project.stopWatching()
        harness.inventory.slowRead.release()
        await stopped.value
        #expect(project.watch.refreshTask == nil)
    }
}
