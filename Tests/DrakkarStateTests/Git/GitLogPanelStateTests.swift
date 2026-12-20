import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("The Git log's stop bar and branch tree", .hangGuard)
struct GitLogPanelStateTests {
    private let merge = GitOperation(
        kind: .merge,
        branch: "main",
        incoming: "origin/main",
        incomingCommit: "abc",
        unmergedPaths: ["a.py"],
        conflictedPaths: []
    )

    private static func local(_ name: String, current: Bool = false) -> BranchRef {
        BranchRef(name: name, fullName: "refs/heads/\(name)", kind: .local, target: "abc", isCurrent: current)
    }

    private static func remote(_ name: String) -> BranchRef {
        BranchRef(name: name, fullName: "refs/remotes/\(name)", kind: .remote, target: "abc")
    }

    @Test("Abort waits from the click on; another Abort, Skip, Continue or count meanwhile does not start")
    func finishOneAtATime() async throws {
        let harness = Harness(repository: FakeRepository(operation: merge))
        let project = await harness.open()
        let log = GitLogStore(project: project, services: .fake)

        let abort = try #require(log.finishOperation(.abort, of: merge))
        #expect(log.isFinishingOperation)
        #expect(log.finishOperation(.continue, of: merge) == nil)
        #expect(log.countChanges(since: merge) { _ in } == nil)

        await abort.value
        #expect(!log.isFinishingOperation)
        #expect(harness.git.repository.withLock { $0.operationCalls } == ["abort"])
        #expect(project.gitState.inProgress == nil)
    }

    @Test("The count before Abort holds the bar's buttons until it is told")
    func countHoldsTheBar() async throws {
        let harness = Harness(repository: FakeRepository(operation: merge, changesSinceStop: ["x", "y"]))
        let project = await harness.open()
        let log = GitLogStore(project: project, services: .fake)
        var told: [Int?] = []
        var finishingWhenTold: Bool?

        let count = try #require(
            log.countChanges(since: merge) { changes in
                told.append(changes)
                finishingWhenTold = log.isFinishingOperation
            }
        )
        #expect(log.isFinishingOperation)
        #expect(log.finishOperation(.skip, of: merge) == nil)

        await count.value
        #expect(told == [2])
        #expect(finishingWhenTold == false)
        #expect(!log.isFinishingOperation)
        #expect(harness.git.repository.withLock { $0.operationCalls }.isEmpty)
    }

    @Test("Local and the folder of the current branch start open; Remote and other folders closed")
    func singleRepositoryFolds() {
        let refs = [Self.local("feature/login", current: true), Self.local("fix/typo"), Self.remote("origin/main")]
        let opens = { (group: String) in GitLogStore.opensByDefault(group, refs: refs, projects: []) }
        #expect(opens("Local"))
        #expect(!opens("Remote"))
        #expect(opens("Local/feature"))
        #expect(!opens("Local/fix"))
        #expect(opens("Remote/origin"))
    }

    @Test("In a folder of several each project starts closed, its groups as in a single repository")
    func projectFolds() {
        let web = LogProject(
            name: "web",
            folder: URL(filePath: "/tmp/web"),
            prefix: "web/",
            refs: [Self.local("feature/a", current: true), Self.local("old/b")],
            remotes: ["origin"]
        )
        let opens = { (group: String) in GitLogStore.opensByDefault(group, refs: [], projects: [web]) }
        #expect(!opens("Project/web"))
        #expect(opens("Project/web/Local"))
        #expect(!opens("Project/web/Remote"))
        #expect(opens("Project/web/Local/feature"))
        #expect(!opens("Project/web/Local/old"))
        #expect(!opens("Project/api/Local/feature"))
    }

    @Test("The log is read again once git moves after the first look, not at the first look itself")
    func followGit() async {
        let harness = Harness(repository: FakeRepository())
        let project = await harness.open()
        let log = GitLogStore(project: project, services: .fake)
        await log.reload()
        let state = GitLogPanelState(store: log)
        let reads = { harness.git.repository.withLock { $0.logLimits.count } }
        let before = reads()

        state.followGit()
        state.followGit()
        await Task.yield()
        #expect(reads() == before)
        project.gitState.refsRevision += 1
        state.followGit()
        #expect(await eventually { reads() == before + 1 })
    }

    @Test("HEAD holds a commit only by the branches read for it: of another commit they tell nothing")
    func holdsHead() async {
        var repository = FakeRepository()
        repository.commits = [commit("a1", "First"), commit("b2", "Second")]
        let harness = Harness(repository: repository)
        let project = await harness.open()
        let log = GitLogStore(project: project, services: .fake)
        await log.reload()
        let state = GitLogPanelState(store: log)
        #expect(await eventually { log.selectedBranches.contains("HEAD") })
        #expect(log.selectedHash == "a1")

        #expect(state.holdsHead(commit("a1", "First")))
        #expect(!state.holdsHead(commit("b2", "Second")))
    }
}
