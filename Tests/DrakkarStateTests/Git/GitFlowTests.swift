import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Git scenarios of a project window", .hangGuard)
struct GitFlowTests {
    private static let outgoing = Commit(
        hash: "a1b2c3d4",
        parents: [],
        author: "me",
        email: "me@example.com",
        date: Date(timeIntervalSince1970: 0),
        subject: "Add notes"
    )

    private struct Bench {
        let harness: Harness
        let project: ProjectStore
        let window = FakeWindow()
        let flow: GitFlow

        init(repository: FakeRepository = FakeRepository()) async {
            harness = Harness(repository: repository)
            project = await harness.open()
            flow = GitFlow(
                project: project,
                services: GitScreenServices(details: FakeDetails(), files: NoFiles()),
                dialogGrace: .seconds(5),
                window: window
            )
            flow.actions.dialogs = window
        }

        func commit(_ completion: @escaping (Bool) -> Void) async -> CommitStore? {
            await flow.showCommit(project, copy: project.main, allFiles: false, message: nil, completion: completion)
        }
    }

    @Test("A copy with nothing to commit gets the notice instead of the window")
    func nothingToCommit() async {
        let bench = await Bench(repository: FakeRepository(changes: 0))
        var outcomes: [Bool] = []
        #expect(await bench.commit { outcomes.append($0) } == nil)
        #expect(outcomes == [false])
        #expect(bench.window.dialogs.isEmpty)
        let nothing = NoticeMessage(.done, title: "Nothing to commit", detail: "No changes on main")
        #expect(bench.window.posted == [FakeWindow.Posted(content: .message(nothing), category: nil)])
    }

    @Test("Commit does not open while git work runs, nor takes the project from work that began while it read")
    func commitRefusedWhileBusy() async {
        let bench = await Bench()
        var outcomes: [Bool] = []
        bench.flow.actions.isUpdating = true
        #expect(await bench.commit { outcomes.append($0) } == nil)
        bench.flow.actions.isUpdating = false

        let opening = Task { await bench.commit { outcomes.append($0) } }
        await Task.yield()
        bench.flow.actions.isUpdatingAll = true
        #expect(await opening.value == nil)
        #expect(outcomes == [false, false])
        #expect(bench.flow.actions.commit == nil)
        #expect(bench.window.dialogs.isEmpty)
        #expect(bench.window.posted.isEmpty)
    }

    @Test("A commit made in the window tells the window, and a second Git dialog waits for the first")
    func commitShown() async throws {
        let bench = await Bench()
        var outcomes: [Bool] = []
        let store = try #require(await bench.commit { outcomes.append($0) })
        #expect(bench.flow.actions.commit === store)
        guard case .commit(let shown, let onDone)? = bench.window.dialogs.first else {
            Issue.record("Shown: \(bench.window.dialogs)")
            return
        }
        #expect(shown === store)
        #expect(await bench.flow.showNewBranch(bench.project) == nil)
        #expect(await bench.commit { outcomes.append($0) } == nil)
        #expect(outcomes == [false])

        bench.window.closeOpen()
        onDone(true, false)
        #expect(outcomes == [false, true])
        #expect(bench.window.dismissals == 1)
        #expect(bench.window.committed == [bench.project.main.path])
        #expect(bench.window.pushedWorkspaces.isEmpty)
    }

    @Test("With no window to show it, Commit says it did not open")
    func commitWithoutWindow() async {
        let bench = await Bench()
        bench.window.hasWindow = false
        var outcomes: [Bool] = []
        #expect(await bench.commit { outcomes.append($0) } == nil)
        #expect(outcomes == [false])
    }

    @Test("A push that went through closes its window, tells the outcome and ends once, Esc before it or not")
    func pushed() async throws {
        let bench = await Bench(repository: FakeRepository(commits: [Self.outgoing]))
        var ends = 0
        let store = try #require(await bench.flow.showPush(bench.project) { ends += 1 })
        guard case .push(let shown, let onPush, let onCancel)? = bench.window.dialogs.first else {
            Issue.record("Shown: \(bench.window.dialogs)")
            return
        }
        #expect(shown === store)
        #expect(await eventually { store.canPush })
        bench.harness.git.pushes.close()
        // A window that opened still reading has no Push to press yet.
        #expect(await eventually { store.canPush })
        onPush()
        #expect(await eventually { bench.flow.actions.isPushing })
        onCancel()
        #expect(ends == 1)
        #expect(bench.window.shown.first?.isClosed == true)
        #expect(bench.flow.isBusy)

        bench.harness.git.pushes.open()
        #expect(await eventually { !bench.window.posted.isEmpty })
        #expect(ends == 1)
        #expect(bench.window.dismissals == 1)
        #expect(!bench.flow.actions.isPushing)
        guard case .gitAction(let report)? = bench.window.posted.first?.content else {
            Issue.record("Posted: \(bench.window.posted)")
            return
        }
        #expect(report.title == "Pushed main to origin/main")
        #expect(bench.window.posted.first?.category == .gitReview)
    }

    @Test("Push does not open while git work runs")
    func pushRefusedWhileBusy() async {
        let bench = await Bench(repository: FakeRepository(commits: [Self.outgoing]))
        bench.flow.actions.isIntegrating = true
        var ends = 0
        #expect(await bench.flow.showPush(bench.project) { ends += 1 } == nil)
        #expect(bench.window.dialogs.isEmpty)
        #expect(ends == 0)
    }

    @Test("⌥⌘T on a branch that cannot update opens the window, and Cancel closes it")
    func updateAsks() async throws {
        let bench = await Bench()
        let store = try #require(await bench.flow.showUpdate(bench.project))
        guard case .update(let shown, _, let onCancel)? = bench.window.dialogs.first else {
            Issue.record("Shown: \(bench.window.dialogs)")
            return
        }
        #expect(shown === store)
        #expect(bench.flow.isBusy)
        onCancel()
        #expect(bench.window.shown.first?.isClosed == true)
        #expect(bench.window.dismissals == 1)
        #expect(!bench.flow.isBusy)
        #expect(bench.window.posted.isEmpty)
    }

    @Test("Merge of a branch's menu tells its outcome once git is done; a second one does not start")
    func integrateTells() async throws {
        let bench = await Bench()
        let merge = try #require(bench.flow.integrate(.merge, "topic", in: bench.project))
        #expect(bench.flow.cherryPick("a1b2c3d4", in: bench.project) == nil)
        await merge.value
        let upToDate = GitActionReport(title: "main is up to date", detail: "It already has everything of topic")
        #expect(bench.window.posted == [FakeWindow.Posted(content: .gitAction(upToDate), category: .gitReview)])
    }

    @Test("A Checkout from a branch's menu tells nothing while other git work runs")
    func checkoutWhileBusy() async {
        let bench = await Bench(repository: FakeRepository(branches: ["main", "topic"]))
        bench.flow.actions.isUpdatingAll = true
        let topic = BranchRef(name: "topic", fullName: "refs/heads/topic", kind: .local, target: "abc")
        await bench.flow.checkOut(topic, in: bench.project)
        #expect(bench.window.posted.isEmpty)
    }

    @Test("Push… of a folder of several with no project ahead says so")
    func nothingToPush() async {
        let bench = await Bench()
        bench.flow.pushAllProjects(bench.project)
        let nothing = NoticeMessage(.done, title: "Nothing to push", detail: "No project is ahead of its upstream")
        #expect(bench.window.posted == [FakeWindow.Posted(content: .message(nothing), category: .gitReview)])
        #expect(bench.window.dialogs.isEmpty)
    }

    @Test("Show in Git log of a branch replaces the filters with that branch alone")
    func logFocus() async {
        let bench = await Bench()
        bench.flow.log.filters.text = "fix"
        bench.flow.showLog(.branch("topic"))
        #expect(bench.flow.log.filters.branches == [LogBranch(ref: "topic")])
        #expect(bench.flow.log.filters.text.isEmpty)
    }

    @Test("Update all projects' question takes its first answer only")
    func divergedAnswerOnce() async {
        var answered = 0
        let mode: UpdateMode? = await withCheckedContinuation { continuation in
            let answer = DivergedAnswer(continuation) { answered += 1 }
            answer.give(nil)
            answer.give(.rebase)
        }
        #expect(mode == nil)
        #expect(answered == 1)
    }

    @Test("The banner of a failed Undo of deleted branches says what its card says")
    func restoreWords() {
        let refused = BranchRestoreResult(restored: [], failureLines: ["wf-1: a branch named 'wf-1' already exists"])
        let words = NoticeContent.branchesRestored(refused).words(from: NoticeSource(projectName: "drakkar"))
        #expect(words.title == "Could not bring back 1 branch")
        #expect(words.text == nil)
        #expect(words.alert == "wf-1: a branch named 'wf-1' already exists")
    }
}

@MainActor
private final class FakeWindow: GitFlowWindow, GitDialogs {
    final class Shown: GitShownDialog {
        var isClosed = false
        func close() { isClosed = true }
    }

    struct Posted: Equatable {
        var content: NoticeContent
        var category: NoticeCategory?
    }

    var hasWindow = true
    var dialogs: [GitDialog] = []
    var shown: [Shown] = []
    var posted: [Posted] = []
    var dismissals = 0
    var committed: [URL] = []
    var pushedWorkspaces: [URL] = []
    private var open: Shown?

    var isPresenting: Bool { open?.isClosed == false }

    func closeOpen() {
        open?.close()
    }

    func show(_ dialog: GitDialog, for project: ProjectStore) -> (any GitShownDialog)? {
        guard hasWindow else { return nil }
        let made = Shown()
        dialogs.append(dialog)
        shown.append(made)
        open = made
        return made
    }

    func dismissed(_ project: ProjectStore) {
        dismissals += 1
        open = nil
    }

    func post(_ content: NoticeContent, category: NoticeCategory?, for project: ProjectStore) {
        posted.append(Posted(content: content, category: category))
    }

    func noticeUndone(_ notice: UUID, for project: ProjectStore) -> Bool { true }

    func committed(in copy: WorkspaceModel, of project: ProjectStore) {
        committed.append(copy.path)
    }

    func pushWorkspace(_ copy: WorkspaceModel, of project: ProjectStore) {
        pushedWorkspaces.append(copy.path)
    }
}
