import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Block rollback", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct BlockRollbackerTests {
    private let git = TempRepository.client
    private let rollbacker = BlockRollbacker(
        git: TempRepository.client,
        files: SystemProjectFiles(runner: TempRepository.runner)
    )

    /// `one` … `six` committed; the work tree has `TWO` and `FIVE` in two hunks of no context.
    private func changedRepository() async throws -> TempRepository {
        let repo = try await TempRepository()
        try repo.write("a.txt", "one\ntwo\nthree\nfour\nfive\nsix\n")
        try await repo.commitAll("init")
        try repo.write("a.txt", "one\nTWO\nthree\nfour\nFIVE\nsix\n")
        return repo
    }

    private func request(_ repo: TempRepository, block index: Int, revision: String = "HEAD") async throws
        -> BlockRollbackRequest
    {
        let diff = try #require(try await git.diff(.workingTree, paths: [], contextLines: 0, in: repo.url).first)
        return BlockRollbackRequest(
            repository: repo.url,
            path: "a.txt",
            basePath: "a.txt",
            revision: revision,
            blocks: [diff.changeBlocks[index]],
            expectedLines: BlockRollback.lines(of: repo.read("a.txt") ?? "")
        )
    }

    @Test("One block goes back to HEAD, the other stays, the index is left alone")
    func unstaged() async throws {
        let repo = try await changedRepository()
        let outcome = try await rollbacker.rollBack(try await request(repo, block: 1))
        #expect(outcome == .rolledBack(staged: false))
        #expect(repo.read("a.txt") == "one\nTWO\nthree\nfour\nfive\nsix\n")
        #expect(try await repo.git("diff", "--cached", "--name-only").isEmpty)
    }

    @Test("A staged change is rolled back in the index too, so it does not come back in the commit")
    func staged() async throws {
        let repo = try await changedRepository()
        try await repo.git("add", "a.txt")
        let outcome = try await rollbacker.rollBack(try await request(repo, block: 0))
        #expect(outcome == .rolledBack(staged: true))
        #expect(repo.read("a.txt") == "one\ntwo\nthree\nfour\nFIVE\nsix\n")
        #expect(try await repo.git("show", ":a.txt") == "one\ntwo\nthree\nfour\nFIVE\nsix")
    }

    @Test("A file written since the diff was made is not touched")
    func changedOnDisk() async throws {
        let repo = try await changedRepository()
        let stale = try await request(repo, block: 0)
        try repo.write("a.txt", "one\nTWO\nthree\nfour\nFIVE\nsix\nseven\n")
        #expect(try await rollbacker.rollBack(stale) == .changedOnDisk)
        #expect(repo.read("a.txt") == "one\nTWO\nthree\nfour\nFIVE\nsix\nseven\n")
    }

    @Test("A workspace block goes back to the commit it left main at, not to its own HEAD")
    func mergeBase() async throws {
        let repo = try await changedRepository()
        try await repo.git("stash", "--quiet")
        let base = try await repo.git("rev-parse", "HEAD")
        try repo.write("a.txt", "one\nTWO\nthree\nfour\nFIVE\nsix\n")
        try await repo.commitAll("work of the workspace")
        let diff = try #require(
            try await git.diff(.sinceMergeBase(base: base), paths: [], contextLines: 0, in: repo.url).first
        )
        let outcome = try await rollbacker.rollBack(
            BlockRollbackRequest(
                repository: repo.url,
                path: "a.txt",
                basePath: "a.txt",
                revision: base,
                blocks: [diff.changeBlocks[0]],
                expectedLines: BlockRollback.lines(of: repo.read("a.txt") ?? "")
            )
        )
        // Committed, so the index matches the file, but nothing waits in it: the index stays.
        #expect(outcome == .rolledBack(staged: false))
        #expect(repo.read("a.txt") == "one\ntwo\nthree\nfour\nFIVE\nsix\n")
        #expect(try await repo.git("diff", "--cached", "--name-only").isEmpty)
    }
}
