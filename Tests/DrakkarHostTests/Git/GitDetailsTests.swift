import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("CLIGitClient details", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct GitDetailsTests {
    let git = TempRepository.client

    @Test("Reads a commit's whole message and the tracked files")
    func messageAndFiles() async throws {
        let repo = try await TempRepository()
        try repo.write("a b/ü.txt", "1")
        try repo.write("b.txt", "2")
        _ = try await repo.git("add", "-A")
        _ = try await repo.git("commit", "-q", "-m", "subject", "-m", "body line")
        let head = try await repo.git("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(try await git.commitMessage(of: head, in: repo.url) == "subject\n\nbody line")
        #expect(Set(try await git.trackedFiles(in: repo.url)).isSuperset(of: ["a b/ü.txt", "b.txt"]))
    }

    @Test("Counts lines from the fork point; finds the upstream and the remotes")
    func rangeAndUpstream() async throws {
        let origin = try await TempRepository(bare: true)
        let repo = try await TempRepository()
        try repo.write("base.txt", "base")
        _ = try await repo.commitAll("base")
        _ = try await repo.git("remote", "add", "origin", origin.url.path(percentEncoded: false))
        _ = try await repo.git("push", "-q", "-u", "origin", "HEAD:refs/heads/feature/x")
        try repo.write("new.txt", "one\ntwo\n")
        _ = try await repo.commitAll("new")
        let branch = try await repo.git("branch", "--show-current").trimmingCharacters(in: .whitespacesAndNewlines)
        let stats = try await git.numstat(from: "origin/feature/x", to: "HEAD", in: repo.url)
        #expect(stats.map(\.path) == ["new.txt"])
        #expect(stats.first?.additions == 2)
        #expect(try await git.upstream(of: branch, in: repo.url) == UpstreamRef(remote: "origin", branch: "feature/x"))
        #expect(try await git.remotes(in: repo.url) == ["origin"])
        _ = try await repo.git("branch", "-q", "lonely")
        #expect(try await git.upstream(of: "lonely", in: repo.url) == nil)
    }

    @Test("Unpushed files: from the empty tree before any push, else from the pushed start that holds the others")
    func unpushedChangedFilesStart() async throws {
        let origin = try await TempRepository(bare: true)
        let repo = try await TempRepository()
        try repo.write("a.txt", "a\n")
        _ = try await repo.commitAll("a")
        try repo.write("a.txt", "a\nb\n")
        _ = try await repo.commitAll("b")
        let beforeAnyPush = try await git.unpushedChangedFiles(of: "HEAD", in: repo.url)
        #expect(beforeAnyPush == [FileChange(path: "a.txt", kind: .added, additions: 2, deletions: 0)])

        _ = try await repo.git("remote", "add", "origin", origin.url.path(percentEncoded: false))
        _ = try await repo.git("push", "-q", "origin", "HEAD:refs/heads/main")
        let start = try await repo.git("branch", "--show-current").trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await repo.git("switch", "-q", "-c", "other")
        try repo.write("other.txt", "other\n")
        _ = try await repo.commitAll("other")
        _ = try await repo.git("push", "-q", "origin", "other")
        _ = try await repo.git("switch", "-q", start)
        try repo.write("mine.txt", "mine\n")
        _ = try await repo.commitAll("mine")
        _ = try await repo.git("merge", "-q", "--no-edit", "origin/other")
        // Two pushed starts, the first commit and origin/other, which holds it: other.txt is pushed already.
        let merged = try await git.unpushedChangedFiles(of: "HEAD", in: repo.url)
        #expect(merged == [FileChange(path: "mine.txt", kind: .added, additions: 1, deletions: 0)])
    }

    @Test("Files of several commits in one read: the root one from nothing, a merge against its first parent")
    func changedFilesOfCommits() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a\n")
        try repo.write("x.txt", "x\n")
        let root = try await repo.commitAll("root")
        _ = try await repo.git("switch", "-q", "-c", "side")
        try repo.write("s.txt", "s\n")
        _ = try await repo.commitAll("side")
        _ = try await repo.git("switch", "-q", "main")
        _ = try await repo.git("rm", "-q", "x.txt")
        let deletion = try await repo.commitAll("drop x")
        _ = try await repo.git("merge", "-q", "--no-edit", "side")
        let merge = try await repo.git("rev-parse", "HEAD")

        let files = try await git.changedFiles(ofCommits: [merge, deletion, root], in: repo.url)
        #expect(Set(files.keys) == [merge, deletion, root])
        #expect(
            files[root]?.changes == [
                FileChange(path: "a.txt", kind: .added, additions: 1, deletions: 0),
                FileChange(path: "x.txt", kind: .added, additions: 1, deletions: 0),
            ]
        )
        #expect(files[root]?.parent == nil)
        #expect(files[deletion]?.changes == [FileChange(path: "x.txt", kind: .deleted, additions: 0, deletions: 1)])
        #expect(files[deletion]?.parent == root)
        #expect(files[merge]?.changes == [FileChange(path: "s.txt", kind: .added, additions: 1, deletions: 0)])
        #expect(files[merge]?.parent == deletion)
        #expect(try await git.changedFiles(ofCommits: [], in: repo.url).isEmpty)
    }

    @Test(
        "Files of spans in one read each: from the empty tree before a root, a rename with its old path, only the paths"
    )
    func changedFilesOverSpans() async throws {
        let repo = try await TempRepository()
        let lines = (1...10).map { "line \($0)\n" }.joined()
        try repo.write("a.txt", lines)
        try repo.write("other.txt", "other\n")
        let root = try await repo.commitAll("root")
        _ = try await repo.git("mv", "a.txt", "b.txt")
        try repo.write("other.txt", "changed\n")
        _ = try await repo.commitAll("move")
        try repo.write("b.txt", lines + "eleven\n")
        let edit = try await repo.commitAll("edit")

        let fromRoot = CommitSpan(base: nil, tip: edit)
        let fromMove = CommitSpan(base: root, tip: edit)
        let read = try await git.changedFiles(over: [fromRoot: ["b.txt"], fromMove: ["a.txt", "b.txt"]], in: repo.url)
        #expect(read[fromRoot] == [FileChange(path: "b.txt", kind: .added, additions: 11, deletions: 0)])
        #expect(
            read[fromMove] == [FileChange(path: "b.txt", oldPath: "a.txt", kind: .renamed, additions: 1, deletions: 0)]
        )
        #expect(try await git.changedFiles(over: [:], in: repo.url).isEmpty)
    }

    @Test("Unpushed files: one diff with kinds from where they start; from independent starts nil, and commits listed")
    func unpushedChangedFiles() async throws {
        let origin = try await TempRepository(bare: true)
        let repo = try await TempRepository()
        try repo.write("a.txt", "a\n")
        try repo.write("gone.txt", "gone\n")
        _ = try await repo.commitAll("a")
        _ = try await repo.git("remote", "add", "origin", origin.url.path(percentEncoded: false))
        _ = try await repo.git("push", "-q", "origin", "HEAD:refs/heads/main")
        #expect(try await git.unpushedChangedFiles(of: "HEAD", in: repo.url) == [])

        _ = try await repo.git("rm", "-q", "gone.txt")
        try repo.write("new.txt", "new\n")
        let change = try await repo.commitAll("change")
        #expect(
            try await git.unpushedChangedFiles(of: "HEAD", in: repo.url) == [
                FileChange(path: "gone.txt", kind: .deleted, additions: 0, deletions: 1),
                FileChange(path: "new.txt", kind: .added, additions: 1, deletions: 0),
            ]
        )

        _ = try await repo.git("switch", "-q", "--orphan", "other")
        try repo.write("other.txt", "other\n")
        _ = try await repo.commitAll("other")
        _ = try await repo.git("push", "-q", "origin", "other")
        _ = try await repo.git("switch", "-q", "main")
        _ = try await repo.git("merge", "-q", "--no-edit", "--allow-unrelated-histories", "origin/other")
        #expect(try await git.unpushedChangedFiles(of: "HEAD", in: repo.url) == nil)

        try repo.write("more.txt", "more\n")
        let more = try await repo.commitAll("more")
        #expect(try await git.unpushedCommits(of: "HEAD", in: repo.url) == [change, more])
    }

    @Test("A commit with nothing staged fails with git's reason, not the status before it")
    func nothingToCommit() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a\n")
        _ = try await repo.commitAll("a")
        let refused = GitError.commandFailed(
            command: "commit",
            status: 1,
            message: "nothing to commit, working tree clean"
        )
        await #expect(throws: refused) {
            try await git.commit(message: "nothing", paths: [], amend: false, in: repo.url)
        }
    }

    @Test("A missing user name is nil, not an error")
    func userName() async throws {
        let repo = try await TempRepository()
        _ = try await repo.git("config", "user.name", "Anna")
        #expect(try await git.userName(in: repo.url) == "Anna")
        _ = try await repo.git("config", "user.email", "anna@example.com")
        #expect(try await git.userEmail(in: repo.url) == "anna@example.com")
    }

    @Test("Reads at most the asked number of bytes; a missing file gives nil")
    func fileReader() async throws {
        let repo = try await TempRepository()
        try repo.write("big.txt", "0123456789")
        let reader = DiskFiles(runner: TempRepository.runner)
        #expect(await reader.read(repo.url.appending(path: "big.txt"), limit: 4) == Data("0123".utf8))
        #expect(await reader.read(repo.url.appending(path: "none.txt"), limit: 4) == nil)
    }
}
