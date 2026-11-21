import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("CLIGitClient files of a merge commit", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct GitMergeChangesTests {
    let git = TempRepository.client

    /// `topic` adds `t1.txt` and `t2.txt`, `main` adds `m.txt`, then main merges topic; with `clash` both change
    /// `a.txt` and the merge resolves it by hand.
    private func merged(clash: Bool) async throws -> TempRepository {
        let repo = try await TempRepository()
        try repo.write("a.txt", "base\n")
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "topic")
        try repo.write("t1.txt", "1\n")
        try repo.write("t2.txt", "2\n")
        if clash { try repo.write("a.txt", "topic\n") }
        try await repo.commitAll("topic work")
        try await repo.git("switch", "--quiet", "main")
        try repo.write("m.txt", "main\n")
        if clash { try repo.write("a.txt", "main\n") }
        try await repo.commitAll("main work")
        if clash {
            await #expect(throws: GitError.self) { try await repo.git("merge", "--quiet", "topic") }
            try repo.write("a.txt", "both\n")
            try await repo.git("add", "a.txt")
            try await repo.git("commit", "--quiet", "--no-edit")
        } else {
            try await repo.git("merge", "--quiet", "--no-edit", "topic")
        }
        return repo
    }

    @Test("A clean merge changed nothing of its own; each parent's group has what came from the other side")
    func clean() async throws {
        let repo = try await merged(clash: false)
        let head = try #require(try await git.revision("HEAD", in: repo.url))
        let changes = try await git.mergeChanges(of: head, in: repo.url)
        #expect(changes.own.isEmpty)
        #expect(changes.parents.map(\.subject) == ["main work", "topic work"])
        #expect(changes.parents.map { $0.files.map(\.path) } == [["t1.txt", "t2.txt"], ["m.txt"]])
        #expect(changes.parents[0].files.first?.additions == 1)
    }

    @Test("A conflict resolved by hand is the merge's own file, without line counts")
    func resolvedByHand() async throws {
        let repo = try await merged(clash: true)
        let head = try #require(try await git.revision("HEAD", in: repo.url))
        let changes = try await git.mergeChanges(of: head, in: repo.url)
        #expect(changes.own.map(\.path) == ["a.txt"])
        #expect(changes.own.first?.kind == .modified)
        #expect(changes.own.first?.additions == nil)
        #expect(changes.parents.map { $0.files.map(\.path) } == [["a.txt", "t1.txt", "t2.txt"], ["a.txt", "m.txt"]])
    }

    @Test("A merge against its second parent diffs from that parent")
    func againstParent() async throws {
        let repo = try await merged(clash: false)
        let head = try #require(try await git.revision("HEAD", in: repo.url))
        let second = try #require(try await git.revision("HEAD^2", in: repo.url))
        let files = try await git.changedFiles(.commitAgainst(head, parent: second), in: repo.url)
        #expect(files.map(\.path) == ["m.txt"])
    }
}
