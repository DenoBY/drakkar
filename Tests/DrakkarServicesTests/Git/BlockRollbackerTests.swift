import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost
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

    /// Block `index` of the work tree's diff as Review reads it: against the commit HEAD is at now,
    /// unless `revision` names another.
    private func request(_ repo: TempRepository, block index: Int, revision: String? = nil) async throws
        -> BlockRollbackRequest
    {
        let diff = try #require(try await git.diff(.workingTree, paths: [], contextLines: 0, in: repo.url).first)
        let head = try await repo.git("rev-parse", "HEAD")
        return BlockRollbackRequest(
            repository: repo.url,
            path: "a.txt",
            basePath: "a.txt",
            revision: revision ?? head,
            blocks: [diff.changeBlocks[index]],
            expectedLines: DiffDocument.lines(of: repo.read("a.txt") ?? ""),
            expectedBaseLines: diff.oldSideLines
        )
    }

    @Test("One block goes back to HEAD, the other stays, the index is left alone")
    func unstaged() async throws {
        let repo = try await changedRepository()
        let outcome = try await rollbacker.rollBack(try await request(repo, block: 1))
        #expect(outcome == .rolledBack(index: .untouched))
        #expect(repo.read("a.txt") == "one\nTWO\nthree\nfour\nfive\nsix\n")
        #expect(try await repo.git("diff", "--cached", "--name-only").isEmpty)
    }

    @Test("A staged change is rolled back in the index too, so it does not come back in the commit")
    func staged() async throws {
        let repo = try await changedRepository()
        try await repo.git("add", "a.txt")
        let outcome = try await rollbacker.rollBack(try await request(repo, block: 0))
        #expect(outcome == .rolledBack(index: .rolledBack))
        #expect(repo.read("a.txt") == "one\ntwo\nthree\nfour\nFIVE\nsix\n")
        #expect(try await repo.git("show", ":a.txt") == "one\ntwo\nthree\nfour\nFIVE\nsix")
    }

    // Regression: a change staged apart from the rest of the file stayed in the index after ↶.
    @Test("A change staged apart from the rest goes back in the index; a change that is not staged leaves it")
    func partlyStaged() async throws {
        let repo = try await changedRepository()
        try repo.write("a.txt", "one\nTWO\nthree\nfour\nfive\nsix\n")
        try await repo.git("add", "a.txt")
        try repo.write("a.txt", "one\nTWO\nthree\nfour\nFIVE\nsix\n")

        let unstaged = try await rollbacker.rollBack(try await request(repo, block: 1))
        #expect(unstaged == .rolledBack(index: .untouched))
        #expect(try await repo.git("show", ":a.txt") == "one\nTWO\nthree\nfour\nfive\nsix")

        try repo.write("a.txt", "one\nTWO\nthree\nfour\nFIVE\nsix\n")
        let staged = try await rollbacker.rollBack(try await request(repo, block: 0))
        #expect(staged == .rolledBack(index: .rolledBack))
        #expect(repo.read("a.txt") == "one\ntwo\nthree\nfour\nFIVE\nsix\n")
        #expect(try await repo.git("diff", "--cached", "--name-only").isEmpty)
    }

    @Test("A staged version of the lines other than the one on disk stays staged when the disk goes back")
    func otherStagedVersionKept() async throws {
        let repo = try await changedRepository()
        try repo.write("a.txt", "one\nSTAGED\nthree\nfour\nfive\nsix\n")
        try await repo.git("add", "a.txt")
        try repo.write("a.txt", "one\nTWO\nthree\nfour\nFIVE\nsix\n")
        let outcome = try await rollbacker.rollBack(try await request(repo, block: 0))
        #expect(outcome == .rolledBack(index: .keptStaged))
        #expect(repo.read("a.txt") == "one\ntwo\nthree\nfour\nFIVE\nsix\n")
        #expect(try await repo.git("show", ":a.txt") == "one\nSTAGED\nthree\nfour\nfive\nsix")
    }

    @Test("A staged line inside a larger block that goes back, still on disk as staged, goes back in the index")
    func stagedLineNextToUnstaged() async throws {
        let repo = try await changedRepository()
        try repo.write("a.txt", "one\nTWO\nthree\nfour\nfive\nsix\n")
        try await repo.git("add", "a.txt")
        try repo.write("a.txt", "one\nTWO\nTHREE\nfour\nfive\nsix\n")
        let request = try await request(repo, block: 0)
        #expect(request.blocks == [ChangeBlock(old: 1..<3, new: 1..<3)])
        let outcome = try await rollbacker.rollBack(request)
        #expect(outcome == .rolledBack(index: .rolledBack))
        #expect(repo.read("a.txt") == "one\ntwo\nthree\nfour\nfive\nsix\n")
        #expect(try await repo.git("diff", "--cached", "--name-only").isEmpty)
    }

    // Regression: old lines came from the raw blob, so a CRLF file got LF lines and never matched its index.
    @Test("A file checked out with CRLF keeps its line endings, and its staged change goes back in the index")
    func crlfFile() async throws {
        let repo = try await TempRepository()
        try repo.write(".gitattributes", "a.txt text eol=crlf\n")
        try repo.write("a.txt", "one\r\ntwo\r\nthree\r\nfour\r\nfive\r\nsix\r\n")
        try await repo.commitAll("init")
        try repo.write("a.txt", "one\r\nTWO\r\nthree\r\nfour\r\nFIVE\r\nsix\r\n")
        try await repo.git("add", "a.txt")
        let outcome = try await rollbacker.rollBack(try await request(repo, block: 0))
        #expect(outcome == .rolledBack(index: .rolledBack))
        #expect(repo.read("a.txt") == "one\r\ntwo\r\nthree\r\nfour\r\nFIVE\r\nsix\r\n")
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

    // Regression: old lines were read from HEAD as it is now, after the agent committed part of the work.
    @Test("Blocks go back to the commit the diff was read at; a HEAD with other lines since refuses")
    func commitSinceTheDiff() async throws {
        let repo = try await changedRepository()
        let pinned = try await request(repo, block: 0)
        let live = try await request(repo, block: 0, revision: "HEAD")
        try repo.write("a.txt", "one\nTWO\nthree\nfour\nfive\nsix\n")
        try await repo.commitAll("part of the work")
        try repo.write("a.txt", "one\nTWO\nthree\nfour\nFIVE\nsix\n")

        #expect(try await rollbacker.rollBack(live) == .changedOnDisk)
        #expect(repo.read("a.txt") == "one\nTWO\nthree\nfour\nFIVE\nsix\n")
        #expect(try await rollbacker.rollBack(pinned) == .rolledBack(index: .untouched))
        #expect(repo.read("a.txt") == "one\ntwo\nthree\nfour\nFIVE\nsix\n")
    }

    @Test("A block outside the file it goes back to is refused")
    func blockOutOfRange() async throws {
        let repo = try await changedRepository()
        var request = try await request(repo, block: 1)
        request.blocks = [ChangeBlock(old: 4..<9, new: 4..<5)]
        #expect(try await rollbacker.rollBack(request) == .changedOnDisk)
        #expect(repo.read("a.txt") == "one\nTWO\nthree\nfour\nFIVE\nsix\n")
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
                expectedLines: DiffDocument.lines(of: repo.read("a.txt") ?? ""),
                expectedBaseLines: diff.oldSideLines
            )
        )
        // Committed, so the index matches the file, but nothing waits in it: the index stays.
        #expect(outcome == .rolledBack(index: .untouched))
        #expect(repo.read("a.txt") == "one\ntwo\nthree\nfour\nFIVE\nsix\n")
        #expect(try await repo.git("diff", "--cached", "--name-only").isEmpty)
    }
}
