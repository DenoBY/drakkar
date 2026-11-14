import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Review block rollback")
struct ReviewBlockRollbackTests {
    /// The fakes with `copy` open in Review on `daemon/conn.py`; keep it while the test runs.
    private struct Reviewed {
        let harness: ReviewHarness
        let project: ProjectStore
        let review: ReviewStore

        var requests: [BlockRollbackRequest] { harness.git.state.withLock { $0.blockRollbacks } }
    }

    /// Every file reads `one\nnew\n`, the new side of ``modifiedDiff(_:)``, unless `fileText` says otherwise.
    private func reviewed(
        _ copy: String,
        file: String = "daemon/conn.py",
        fileText: String = "one\nnew\n"
    ) async -> Reviewed? {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("daemon/conn.py"), addedDiff("daemon/session.py")]
        repository.untracked = ["daemon/scratch.py"]
        repository.fileText = fileText
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        let found = copy == "main" ? project.main : project.workspaces.first { $0.folderName == copy }
        guard let workspace = found else { return nil }
        review.review(workspace, file: file)
        _ = await eventually { !review.isLoading && review.selection?.file.path == file }
        return Reviewed(harness: harness, project: project, review: review)
    }

    private func block(_ review: ReviewStore) throws -> ChangeBlock {
        try #require(review.selection?.diff.changeBlocks.first)
    }

    @Test("A block of your branch goes back to HEAD, with a notice naming its lines")
    func mainBranch() async throws {
        let setup = try #require(await reviewed("main"))
        #expect(setup.review.rollsBackBlocks)
        await setup.review.rollBack([try block(setup.review)])
        let request = try #require(setup.requests.first)
        #expect(request.revision == "head-project")
        #expect(request.path == "daemon/conn.py")
        #expect(request.repository == setup.project.main.path)
        #expect(request.blocks == [ChangeBlock(old: 1..<2, new: 1..<2)])
        #expect(request.expectedLines == ["one", "new"])
        #expect(request.expectedBaseLines == [0: "one", 1: "old"])
        #expect(
            setup.review.notice
                == .rolledBack(title: "Change rolled back", detail: "daemon/conn.py · line 2 as in HEAD")
        )
    }

    // Regression: the block went back to HEAD as it was at the click, after a commit since the diff.
    @Test("A block goes back to the commit HEAD was at when the diff was read, not to a later one")
    func headPinnedWithTheDiff() async throws {
        let setup = try #require(await reviewed("main"))
        setup.harness.git.state.withLock { $0.heads["project"] = "committed-since" }
        await setup.review.rollBack([try block(setup.review)])
        #expect(setup.requests.first?.revision == "head-project")
    }

    @Test("A workspace has no block rollback, in either comparison")
    func workspace() async throws {
        let setup = try #require(await reviewed("fix"))
        #expect(setup.review.comparison == .sinceBase)
        #expect(!setup.review.rollsBackBlocks)
        await setup.review.rollBack([try block(setup.review)])
        #expect(setup.requests.isEmpty)
        setup.review.compare(.uncommitted)
        _ = await eventually { !setup.review.isLoading && setup.review.selection != nil }
        #expect(!setup.review.rollsBackBlocks)
    }

    @Test("Your branch has no block rollback in \"vs\"")
    func mainAgainstBase() async throws {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("daemon/conn.py")]
        repository.fileText = "one\nnew\n"
        repository.refs = [
            BranchRef(name: "origin/main", fullName: "refs/remotes/origin/main", kind: .remote, target: "a")
        ]
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        review.review(project.main)
        _ = await eventually { !review.isLoading && review.selection != nil }
        #expect(review.rollsBackBlocks)
        review.compare(.sinceBase)
        _ = await eventually { !review.isLoading && review.selection != nil }
        #expect(review.comparison == .sinceBase)
        #expect(!review.rollsBackBlocks)
    }

    @Test("A staged version kept, or an index that could not be written, is said in the notice")
    func indexInNotice() async throws {
        let setup = try #require(await reviewed("main"))
        setup.harness.git.state.withLock { $0.blockOutcome = .rolledBack(index: .keptStaged) }
        await setup.review.rollBack([try block(setup.review)])
        #expect(
            setup.review.notice
                == .rolledBack(
                    title: "Change rolled back",
                    detail: "daemon/conn.py · line 2 as in HEAD · the staged version was kept"
                )
        )
        setup.harness.git.state.withLock {
            $0.blockError = BlockRollbackError.indexNotUpdated(path: "daemon/conn.py", reason: "index.lock exists")
        }
        await setup.review.rollBack([try block(setup.review)])
        #expect(
            setup.review.notice
                == .failure(title: "Index not updated", detail: "Rolled back on disk only: index.lock exists")
        )
    }

    @Test("A file written since the diff was shown is not rolled back and the diff reloads")
    func changedOnDisk() async throws {
        let setup = try #require(await reviewed("main"))
        setup.harness.git.state.withLock { $0.blockOutcome = .changedOnDisk }
        await setup.review.rollBack([try block(setup.review)])
        #expect(setup.review.notice == .changedOnDisk(path: "daemon/conn.py"))
    }

    @Test("A diff that does not match the file's lines asks nothing of git")
    func diffApartFromLines() async throws {
        let setup = try #require(await reviewed("main", fileText: "one\nnewer\n"))
        await setup.review.rollBack([try block(setup.review)])
        #expect(setup.requests.isEmpty)
        #expect(setup.review.notice == .changedOnDisk(path: "daemon/conn.py"))
    }

    @Test("New files have no blocks to roll back")
    func newFiles() async throws {
        let added = try #require(await reviewed("main", file: "daemon/session.py"))
        #expect(!added.review.rollsBackBlocks)
        await added.review.rollBack([try block(added.review)])
        #expect(added.requests.isEmpty)
        let untracked = try #require(await reviewed("main", file: "daemon/scratch.py"))
        #expect(!untracked.review.rollsBackBlocks)
    }

    @Test("Several blocks are counted in the notice; a returned removal names the lines it brought")
    func noticeText() {
        let two = ReviewStore.rolledBackNotice(
            [ChangeBlock(old: 1..<2, new: 1..<2), ChangeBlock(old: 5..<6, new: 5..<6)],
            path: "a.py",
            base: "HEAD"
        )
        #expect(two == .rolledBack(title: "2 changes rolled back", detail: "a.py · as in HEAD"))
        let removal = ReviewStore.rolledBackNotice(
            [ChangeBlock(old: 40..<43, new: 39..<39)],
            path: "a.py",
            base: "main"
        )
        #expect(removal == .rolledBack(title: "Change rolled back", detail: "a.py · lines 40–42 as in main"))
    }
}
