import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@Suite("Merge or rebase in progress")
@MainActor
struct GitOperationStoreTests {
    private let merge = GitOperation(
        kind: .merge,
        branch: "main",
        incoming: "origin/main",
        incomingCommit: "abc",
        unmergedPaths: ["a.py", "b.py"],
        conflictedPaths: ["a.py"]
    )

    private var resolvedMerge: GitOperation {
        var operation = merge
        operation.conflictedPaths = []
        return operation
    }

    @Test("The project reads the main checkout's stopped merge on refresh, and its end")
    func projectFollowsTheOperation() async {
        let harness = Harness(repository: FakeRepository(operation: merge))
        let project = await harness.open()
        #expect(project.gitState.inProgress == merge)
        harness.git.repository.withLock { $0.operation = nil }
        await project.refreshGit()
        #expect(project.gitState.inProgress == nil)
    }

    @Test("The Commit window shows the stopped merge, greys Commit and shows a resolved file as modified")
    func commitWindowWaits() async {
        let harness = Harness(repository: FakeRepository(changes: 1, unmerged: ["a.py", "b.py"], operation: merge))
        let project = await harness.open()
        let store = CommitStore(project: project, services: .fake, allFiles: false, message: "fix")
        await store.load()
        #expect(store.operation == merge)
        #expect(store.canCommit == false)
        #expect(store.changes.first { $0.path == "a.py" }?.kind == .conflicted)
        #expect(store.changes.first { $0.path == "b.py" }?.kind == .modified)
        #expect(store.resolveHints == ["a.py": "Opens Merge…: both versions beside the result"])
        // A file with markers is never checked for the user; a resolved one is.
        #expect(store.checked.contains("a.py") == false)
        #expect(store.checked.contains("b.py"))
    }

    @Test("Continue with markers left says why and changes nothing; once resolved it finishes")
    func commitWindowContinues() async {
        let harness = Harness(repository: FakeRepository(unmerged: ["a.py", "b.py"], operation: merge))
        let project = await harness.open()
        let store = CommitStore(project: project, services: .fake, allFiles: false, message: "fix")
        await store.load()

        await store.continueOperation(merge)
        #expect(store.error?.contains("a.py") == true)
        #expect(store.operation == merge)
        #expect(store.phase == .ready)

        harness.git.repository.withLock { $0.operation = self.resolvedMerge }
        await store.load()
        await store.continueOperation(resolvedMerge)
        #expect(store.error == nil)
        #expect(store.operation == nil)
        #expect(project.gitState.inProgress == nil)
        #expect(harness.git.repository.withLock { $0.operationCalls } == ["continue", "continue"])
    }

    @Test("A rebase stopped again on a later commit stays in the window after Continue")
    func rebaseStopsAgain() async {
        let first = GitOperation(
            kind: .rebase(step: 2, total: 5),
            branch: "main",
            incoming: "origin/main",
            incomingCommit: "abc",
            origHead: "def",
            headName: "refs/heads/main",
            unmergedPaths: ["a.py"],
            conflictedPaths: []
        )
        var next = first
        next.kind = .rebase(step: 4, total: 5)
        next.conflictedPaths = ["a.py"]
        let harness = Harness(repository: FakeRepository(operation: first, operationAfterContinue: next))
        let project = await harness.open()
        let store = CommitStore(project: project, services: .fake, allFiles: false, message: nil)
        await store.load()
        await store.continueOperation(first)
        #expect(store.operation == next)
        #expect(project.gitState.inProgress == next)
        #expect(store.error == nil)
    }

    @Test("Skip leaves the commit out: the window shows the next stop, then nothing once the rebase ended")
    func commitWindowSkips() async {
        let first = GitOperation(
            kind: .rebase(step: 2, total: 5),
            branch: "main",
            incoming: "origin/main",
            incomingCommit: "abc",
            origHead: "def",
            headName: "refs/heads/main",
            replayed: ReplayedCommit(hash: "two", subject: "Two"),
            unmergedPaths: ["a.py"],
            conflictedPaths: ["a.py"]
        )
        var next = first
        next.kind = .rebase(step: 3, total: 5)
        next.replayed = ReplayedCommit(hash: "three", subject: "Three")
        let harness = Harness(repository: FakeRepository(operation: first, operationAfterSkip: next))
        let project = await harness.open()
        let store = CommitStore(project: project, services: .fake, allFiles: false, message: nil)
        await store.load()

        await store.skipOperation(first)
        #expect(store.operation == next)
        #expect(project.gitState.inProgress == next)
        #expect(store.error == nil)

        harness.git.repository.withLock { $0.operationAfterSkip = nil }
        // The window showed the first stop: skipping it again is refused, nothing changes.
        await store.skipOperation(first)
        #expect(store.error == "The rebase changed since you looked; open it again.")
        await store.skipOperation(next)
        #expect(store.operation == nil)
        #expect(harness.git.repository.withLock { $0.operationCalls } == ["skip", "skip", "skip"])
    }

    @Test("A refused Skip in the Git log shows as the project's notice")
    func logReportsRefusedSkip() async {
        var stop = GitOperation(
            kind: .rebase(step: 2, total: 3),
            branch: "main",
            incoming: "origin/main",
            incomingCommit: "abc",
            replayed: nil,
            unmergedPaths: [],
            conflictedPaths: []
        )
        let harness = Harness(repository: FakeRepository(operation: stop))
        let project = await harness.open()
        stop.replayed = ReplayedCommit(hash: "gone", subject: "Gone")
        await GitLogStore(project: project, services: .fake).skipOperation(stop)
        guard case .failure(let title, _) = project.notice else {
            Issue.record("No failure notice")
            return
        }
        #expect(title == "Rebase not skipped")
    }

    @Test("Abort in the Git log undoes the merge and the project follows")
    func logAborts() async {
        let harness = Harness(repository: FakeRepository(operation: merge))
        let project = await harness.open()
        let log = GitLogStore(project: project, services: .fake)
        await log.abortOperation(merge)
        #expect(harness.git.repository.withLock { $0.operationCalls } == ["abort"])
        #expect(project.gitState.inProgress == nil)
        #expect(project.notice == nil)
    }

    @Test("A refused Continue in the Git log shows as the project's notice")
    func logReportsRefusal() async {
        let harness = Harness(repository: FakeRepository(operation: merge))
        let project = await harness.open()
        let log = GitLogStore(project: project, services: .fake)
        await log.continueOperation(merge)
        guard case .failure(let title, let detail) = project.notice else {
            Issue.record("No failure notice")
            return
        }
        #expect(title == "Merge not finished")
        #expect(detail.contains("a.py"))
        #expect(project.gitState.inProgress == merge)
    }

    @Test("Abort and Continue refuse a stop other than the one the window showed")
    func staleWindowRefused() async {
        let harness = Harness(repository: FakeRepository(unmerged: ["a.py", "b.py"], operation: resolvedMerge))
        let project = await harness.open()
        let store = CommitStore(project: project, services: .fake, allFiles: false, message: nil)
        await store.load()
        var other = resolvedMerge
        other.incomingCommit = "fed"
        harness.git.repository.withLock { $0.operation = other }

        await store.continueOperation(resolvedMerge)
        #expect(store.error == "The merge changed since you looked; open it again.")
        await store.abortOperation(resolvedMerge)
        #expect(store.error == "The merge changed since you looked; open it again.")
        #expect(store.operation == other)
    }

    @Test("The Abort question learns the changes since the stop from the copy")
    func changesForQuestion() async {
        let harness = Harness(repository: FakeRepository(operation: merge, changesSinceStop: ["x", "y"]))
        let project = await harness.open()
        let store = CommitStore(project: project, services: .fake, allFiles: false, message: nil)
        await store.load()
        #expect(await store.changesSinceStop(merge) == 2)
        #expect(await GitLogStore(project: project, services: .fake).changesSinceStop(merge) == 2)
    }

    private final class Asker: AskFirstDelegate {
        var questions: [StopQuestion] = []
        var confirms: [@MainActor () -> Void] = []

        func askFirst(_ askFirst: AskFirst, ask question: StopQuestion, confirm: @escaping @MainActor () -> Void) {
            questions.append(question)
            confirms.append(confirm)
        }
    }

    @Test("Abort in the Commit window counts with the bar waiting, asks once, and aborts once confirmed")
    func commitWindowAbortAsksFirst() async throws {
        let harness = Harness(repository: FakeRepository(operation: merge, changesSinceStop: ["x", "y"]))
        let project = await harness.open()
        let store = CommitStore(project: project, services: .fake, allFiles: false, message: nil)
        await store.load()
        let asker = Asker()
        store.askFirst.delegate = asker
        let calls = { harness.git.repository.withLock { $0.operationCalls } }

        let ending = try #require(store.endStop(.abort))
        #expect(store.askFirst.isReading)
        #expect(store.endStop(.skip) == nil)

        await ending.value
        #expect(asker.questions == [.abort(merge, changes: 2)])
        #expect(!store.askFirst.isReading)
        #expect(calls().isEmpty)
        asker.confirms.first?()
        #expect(await eventually { calls() == ["abort"] && store.operation == nil })
    }

    @Test("A stop that changed while the Commit window counted its losses asks nothing")
    func commitWindowStopMovedOn() async {
        let harness = Harness(repository: FakeRepository(operation: merge))
        let project = await harness.open()
        let store = CommitStore(project: project, services: .fake, allFiles: false, message: nil)
        await store.load()
        var shown = merge
        shown.incomingCommit = "def"

        guard case .drop = await store.stopQuestion(.abort, of: shown) else {
            Issue.record("A stop other than the window's asked")
            return
        }
        guard case .ask(let question, let stop) = await store.stopQuestion(.skip, of: merge) else {
            Issue.record("The stop shown asked nothing")
            return
        }
        #expect(question == .skip(merge, changes: 0))
        #expect(stop == merge)
    }

    @Test("Changes since the stop that git could not count read as unknown, not as none")
    func changesUnreadable() async {
        let harness = Harness(repository: FakeRepository(operation: merge, changesSinceStop: nil))
        let project = await harness.open()
        let store = CommitStore(project: project, services: .fake, allFiles: false, message: nil)
        await store.load()
        #expect(await store.changesSinceStop(merge) == nil)
        #expect(await GitLogStore(project: project, services: .fake).changesSinceStop(merge) == nil)
    }

    @Test("Update project waits while a merge is in progress")
    func updateWaits() async {
        let harness = Harness(repository: FakeRepository(operation: merge))
        let project = await harness.open()
        let store = UpdateStore(project: project, details: FakeDetails())
        await store.load()
        #expect(store.operation == merge)
        #expect(store.canUpdate == false)
        #expect(store.error == nil)
        #expect(await store.update() == nil)
    }
}

@Suite("Merge or rebase in progress: texts")
struct OperationTextTests {
    private func operation(
        _ kind: GitOperation.Kind,
        unmerged: [String] = ["a", "b"],
        conflicted: [String] = ["a", "b"]
    ) -> GitOperation {
        GitOperation(
            kind: kind,
            branch: "main",
            incoming: "origin/main",
            incomingCommit: "abc",
            unmergedPaths: unmerged,
            conflictedPaths: conflicted,
            terminalPaths: conflicted.filter { $0.hasSuffix(".bin") }
        )
    }

    @Test("The bar says what stopped and what is left, as the board writes it")
    func sentences() {
        #expect(
            OperationText.sentence(operation(.merge)) == "Merge of origin/main in progress · 2 files with conflicts"
        )
        #expect(
            OperationText.sentence(operation(.merge, conflicted: []))
                == "Merge of origin/main in progress · conflicts resolved"
        )
        #expect(
            OperationText.sentence(operation(.merge, unmerged: [], conflicted: []))
                == "Merge of origin/main in progress"
        )
        #expect(
            OperationText.sentence(operation(.rebase(step: 2, total: 5), unmerged: ["a"], conflicted: ["a"]))
                == "Rebase onto origin/main stopped at commit 2 of 5 · 1 file with conflicts"
        )
        #expect(OperationText.branchState(operation(.merge)) == "· merging")
        #expect(OperationText.branchState(operation(.rebase(step: 2, total: 5))) == "· rebasing 2/5")
    }

    @Test("Abort and Continue name what they do and what they wait for")
    func buttons() {
        #expect(OperationText.abortTitle(operation(.merge)) == "Abort merge")
        #expect(OperationText.abortTitle(operation(.rebase(step: 1, total: 2))) == "Abort")
        #expect(OperationText.abortHint(operation(.merge)) == "Puts main back as before the merge")
        #expect(OperationText.continueHint(operation(.merge)) == "Resolve the 2 files with conflicts first")
        #expect(
            OperationText.continueHint(operation(.merge, conflicted: ["a"])) == "Resolve the file with conflicts first"
        )
        #expect(OperationText.continueHint(operation(.merge, conflicted: [])) == nil)
    }

    @Test("The question of Abort names what is lost")
    func question() {
        let merge = operation(.merge)
        #expect(OperationText.confirmTitle(merge) == "Abort the merge?")
        #expect(OperationText.confirmEffect(merge) == "main goes back to where it was before the merge.")
        #expect(OperationText.confirmLoss(merge) == "Resolutions in 2 files are lost.")
        let rebase = operation(.rebase(step: 2, total: 5), unmerged: ["a"], conflicted: ["a"])
        #expect(OperationText.confirmTitle(rebase) == "Abort the rebase?")
        #expect(
            OperationText.confirmEffect(rebase)
                == "main goes back to where it was before the rebase; commit 1 replayed so far is dropped."
        )
        #expect(OperationText.confirmLoss(rebase) == "Resolutions in 1 file are lost.")
        #expect(OperationText.confirmLoss(operation(.merge, unmerged: [], conflicted: [])) == nil)
        #expect(OperationText.updateNote(merge) == "Finish or abort the merge first.")
        #expect(OperationText.confirmChanged(0) == nil)
        #expect(OperationText.confirmChanged(1) == "Changes to 1 file since the stop are lost too.")
        #expect(OperationText.confirmChanged(3) == "Changes to 3 files since the stop are lost too.")
        #expect(
            OperationText.confirmChanged(nil)
                == "Files changed since the stop could not be counted; they may be lost too."
        )
    }

    @Test(
        "Abort drops only the commits before the stop: the one stopped on conflicts is not made",
        arguments: [
            (1, "main goes back to where it was before the rebase; nothing has been replayed yet."),
            (2, "main goes back to where it was before the rebase; commit 1 replayed so far is dropped."),
            (3, "main goes back to where it was before the rebase; commits 1–2 replayed so far are dropped."),
            (5, "main goes back to where it was before the rebase; commits 1–4 replayed so far are dropped."),
        ]
    )
    func droppedCommits(step: Int, effect: String) {
        let stop = operation(.rebase(step: step, total: 5), unmerged: ["a"], conflicted: ["a"])
        #expect(OperationText.confirmEffect(stop) == effect)
    }

    @Test("At an edit stop the commit is made, and Abort drops it too")
    func editStopDropsItsCommit() {
        var stop = operation(.rebase(step: 1, total: 3), unmerged: [], conflicted: [])
        stop.isCommitted = true
        #expect(
            OperationText.confirmEffect(stop)
                == "main goes back to where it was before the rebase; commit 1 replayed so far is dropped."
        )
        stop.kind = .rebase(step: 0, total: 0)
        #expect(OperationText.confirmEffect(stop) == "main goes back to where it was before the rebase.")
    }

    @Test("Commit's tooltip and Resolve…'s say how each kind is finished")
    func hints() {
        #expect(
            OperationText.commitHint(operation(.merge))
                == "Continue in the bar above finishes it: a merge commits all its files together"
        )
        #expect(
            OperationText.commitHint(operation(.rebase(step: 1, total: 2)))
                == "Continue in the bar above goes on: the rebase commits each replayed commit itself"
        )
        let binary = operation(.merge, unmerged: ["a", "logo.bin"], conflicted: ["a", "logo.bin"])
        #expect(OperationText.resolveHint("a", of: binary) == "Opens Merge…: both versions beside the result")
        #expect(OperationText.resolveHint("logo.bin", of: binary) == "Resolve it in a terminal: git add or git rm")
    }

    @Test("Merge… names the branch on the left and what comes in on the right, a rebase's left by its commit")
    func mergeSides() {
        let merge = operation(.merge)
        #expect(OperationText.mergeLeft(merge) == .init(name: "main", role: "current"))
        #expect(OperationText.mergeRight(merge) == .init(name: "origin/main", role: "incoming"))
        #expect(OperationText.mergeResult(merge) == "main after the merge")
        let rebase = operation(.rebase(step: 2, total: 5))
        #expect(OperationText.mergeLeft(rebase) == .init(name: "main", role: "commit 2 of 5"))
        #expect(OperationText.mergeRight(rebase) == .init(name: "origin/main", role: "onto"))
        #expect(OperationText.mergeResult(rebase) == "main after the rebase")
        #expect(OperationText.resolveStopHint(merge).hasPrefix("Opens Conflicts"))
        #expect(
            OperationText.fileBar(rebase, conflicts: 2) == "Rebase stopped at commit 2 of 5 · 2 conflicts in this file"
        )
        #expect(OperationText.fileBar(merge, conflicts: 1) == "Merge in progress · 1 conflict in this file")
    }

    @Test("Skip names the commit it leaves out, what is lost and what comes next, as the board writes it")
    func skip() {
        var rebase = operation(.rebase(step: 2, total: 5), unmerged: ["a"], conflicted: ["a"])
        rebase.replayed = ReplayedCommit(hash: "a1b2c3d4e5f6", subject: "Retry attach after a lost link")
        #expect(OperationText.skipHint(rebase) == nil)
        #expect(OperationText.skipTitle(rebase) == "Skip commit 2 of 5?")
        let effect = OperationText.skipEffect(rebase)
        #expect(effect.hash == "a1b2c3d")
        #expect(
            effect.sentence
                == " Retry attach after a lost link is left out of main; the rebase goes on with commit 3."
        )
        #expect(
            OperationText.skipLoss(rebase, changes: 2)
                == "Its changes and the resolutions in 1 file are lost. Changes to 2 files since the stop are lost "
                + "too. Abort still puts main back as before the rebase."
        )

        var last = rebase
        last.kind = .rebase(step: 5, total: 5)
        last.unmergedPaths = []
        #expect(OperationText.skipEffect(last).sentence.hasSuffix("is left out of main; the rebase finishes."))
        #expect(OperationText.skipLoss(last, changes: 0) == "Its changes are lost.")
        #expect(
            OperationText.skipLoss(rebase, changes: nil)
                == "Its changes and the resolutions in 1 file are lost. Files changed since the stop could not be "
                + "counted; they may be lost too. Abort still puts main back as before the rebase."
        )

        var edit = last
        edit.isCommitted = true
        #expect(!edit.canSkip)
        #expect(
            OperationText.skipHint(edit) == "Nothing to skip: the commit is already made at this stop; Continue goes on"
        )

        rebase.replayed = nil
        #expect(
            OperationText.skipHint(rebase) == "Nothing to skip: git stopped at an exec or break line, not on a commit"
        )
    }

    private func rebase(headName: String, branch: String?) -> GitOperation {
        GitOperation(
            kind: .rebase(step: 2, total: 3),
            branch: branch,
            incoming: "release",
            incomingCommit: "abc",
            origHead: "def",
            headName: headName,
            unmergedPaths: ["a.py"],
            conflictedPaths: ["a.py"]
        )
    }

    @Test("While a rebase detaches HEAD, the main checkout and its Commit window name the branch being rebased")
    func rebaseNamesItsBranch() async {
        let stop = rebase(headName: "refs/heads/main", branch: "main")
        let harness = Harness(repository: FakeRepository(branch: nil, unmerged: ["a.py"], operation: stop))
        let project = await harness.open()
        #expect(project.main.branch == nil)
        #expect(project.mainName == "main")
        let store = CommitStore(project: project, services: .fake, allFiles: false, message: nil)
        await store.load()
        #expect(store.branch == "main")

        await store.abortOperation(stop)
        // Abort puts git back on main, as `git rebase --abort` does.
        harness.git.repository.withLock {
            $0.branch = "main"
            $0.unmerged = []
        }
        await project.refreshGit()
        #expect(project.gitState.inProgress == nil)
        #expect(project.main.branch == "main")
        #expect(project.mainName == "main")
        #expect(store.branch == "main")
    }

    @Test("A detached HEAD with nothing in progress, or a rebase begun on one, is named HEAD")
    func detachedHeadStaysHEAD() async {
        let harness = Harness(repository: FakeRepository(branch: nil))
        let project = await harness.open()
        #expect(project.gitState.inProgress == nil)
        #expect(project.mainName == "HEAD")
        let store = CommitStore(project: project, services: .fake, allFiles: false, message: nil)
        #expect(store.branch == "HEAD")

        harness.git.repository.withLock { $0.operation = self.rebase(headName: "detached HEAD", branch: nil) }
        await project.refreshGit()
        #expect(project.gitState.inProgress != nil)
        #expect(project.mainName == "HEAD")
    }
}
