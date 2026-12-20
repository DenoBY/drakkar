import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("The Git log's stop bar, branch tree and reads", .hangGuard)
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

    private final class Asker: AskFirstDelegate {
        var questions: [StopQuestion] = []
        var confirms: [@MainActor () -> Void] = []

        func askFirst(_ askFirst: AskFirst, ask question: StopQuestion, confirm: @escaping @MainActor () -> Void) {
            questions.append(question)
            confirms.append(confirm)
        }
    }

    private static func dropped(_ reading: AskFirstReading<GitOperation>) -> Bool {
        if case .drop = reading { return true }
        return false
    }

    @Test("Abort waits from the click on; another Abort, Skip, Continue or count meanwhile does not start")
    func finishOneAtATime() async throws {
        let harness = Harness(repository: FakeRepository(operation: merge))
        let project = await harness.open()
        let log = GitLogStore(project: project, services: .fake)

        let abort = try #require(log.finishOperation(.abort, of: merge))
        #expect(log.isFinishingOperation)
        #expect(log.finishOperation(.continue, of: merge) == nil)
        #expect(Self.dropped(await log.stopQuestion(.skip, of: merge)))

        await abort.value
        #expect(!log.isFinishingOperation)
        #expect(harness.git.repository.withLock { $0.operationCalls } == ["abort"])
        #expect(project.gitState.inProgress == nil)
    }

    @Test("Abort counts what it loses with the bar's buttons waiting, asks, and ends the stop once confirmed")
    func abortAsksFirst() async throws {
        let harness = Harness(repository: FakeRepository(operation: merge, changesSinceStop: ["x", "y"]))
        let project = await harness.open()
        let log = GitLogStore(project: project, services: .fake)
        let state = GitLogPanelState(store: log)
        let asker = Asker()
        state.askFirst.delegate = asker
        let calls = { harness.git.repository.withLock { $0.operationCalls } }

        let ending = try #require(state.end(.abort))
        #expect(state.isEndingStop)
        #expect(state.continueStop() == nil)
        #expect(state.end(.skip) == nil)

        await ending.value
        #expect(asker.questions == [.abort(merge, changes: 2)])
        #expect(!state.isEndingStop)
        #expect(calls().isEmpty)
        asker.confirms.first?()
        #expect(await eventually { project.gitState.inProgress == nil && !state.isEndingStop })
        #expect(calls() == ["abort"])
    }

    @Test("A stop that changed while its losses were counted asks nothing")
    func stopMovedOn() async {
        let harness = Harness(repository: FakeRepository(operation: merge))
        let project = await harness.open()
        let log = GitLogStore(project: project, services: .fake)
        var shown = merge
        shown.incomingCommit = "def"

        #expect(Self.dropped(await log.stopQuestion(.abort, of: shown)))
        #expect(!log.isFinishingOperation)
        guard case .ask(let question, let stop) = await log.stopQuestion(.skip, of: merge) else {
            Issue.record("The stop shown asked nothing")
            return
        }
        #expect(question == .skip(merge, changes: 0))
        #expect(stop == merge)
        withExtendedLifetime(harness) {}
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
