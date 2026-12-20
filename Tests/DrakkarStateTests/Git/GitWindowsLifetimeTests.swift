import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@Suite("Git windows and a closed project", .hangGuard)
@MainActor
struct GitWindowsLifetimeTests {
    @Test("A closed project is freed while its Commit, Push, Update, New branch and Checkout models are kept")
    func closedProjectIsFreed() async {
        let harness = Harness(repository: FakeRepository(changes: 1))
        weak var closed: ProjectStore?
        var kept: [AnyObject] = []
        do {
            let project = await harness.open()
            closed = project
            let commit = CommitStore(project: project, services: .fake, allFiles: false, message: nil)
            await commit.load()
            let push = PushStore(project: project, details: FakeDetails())
            await push.load()
            let update = UpdateStore(project: project, details: FakeDetails())
            await update.load()
            let branch = NewBranchStore(project: project)
            await branch.load()
            let checkout = CheckoutStore(project: project, details: FakeDetails())
            await checkout.load()
            kept = [commit, push, update, branch, checkout]
            harness.store.appWindows.closeProject(project)
        }
        #expect(await eventually { closed == nil })
        withExtendedLifetime((harness, kept)) {}
    }
}
