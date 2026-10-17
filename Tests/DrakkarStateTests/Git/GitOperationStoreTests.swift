import DrakkarCore
import DrakkarServices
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
        #expect(project.inProgress == merge)
        harness.git.repository.withLock { $0.operation = nil }
        await project.refreshGit()
        #expect(project.inProgress == nil)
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
        #expect(store.conflictedPaths == ["a.py"])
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
        #expect(project.inProgress == nil)
        #expect(harness.git.repository.withLock { $0.operationCalls } == ["continue", "continue"])
    }

    @Test("A rebase stopped again on a later commit stays in the window after Continue")
    func rebaseStopsAgain() async {
        let first = GitOperation(
            kind: .rebase(step: 2, total: 5),
            branch: "main",
            incoming: "origin/main",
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
        #expect(project.inProgress == next)
        #expect(store.error == nil)
    }

    @Test("Abort in the Git log undoes the merge and the project follows")
    func logAborts() async {
        let harness = Harness(repository: FakeRepository(operation: merge))
        let project = await harness.open()
        let log = GitLogStore(project: project, services: .fake)
        await log.abortOperation(merge)
        #expect(harness.git.repository.withLock { $0.operationCalls } == ["abort"])
        #expect(project.inProgress == nil)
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
        #expect(project.inProgress == merge)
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
            unmergedPaths: unmerged,
            conflictedPaths: conflicted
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
        #expect(OperationText.abortHint(operation(.merge)) == "Puts main back as before the merge: git merge --abort")
        #expect(OperationText.continueHint(operation(.merge)) == "Resolve the 2 files with conflicts first")
        #expect(
            OperationText.continueHint(operation(.merge, conflicted: ["a"])) == "Resolve the file with conflicts first"
        )
        #expect(
            OperationText.continueHint(operation(.merge, conflicted: []))
                == "Commits the merge with its message: git commit --no-edit"
        )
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
                == "main goes back to where it was before the rebase; commits 1–2 replayed so far are dropped."
        )
        #expect(OperationText.confirmLoss(rebase) == "Resolutions in 1 file are lost.")
        #expect(OperationText.confirmLoss(operation(.merge, unmerged: [], conflicted: [])) == nil)
        #expect(OperationText.updateNote(merge) == "Finish or abort the merge first.")
    }
}
