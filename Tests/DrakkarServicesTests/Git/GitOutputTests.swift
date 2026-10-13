import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("GitOutput")
struct GitOutputTests {
    private func data(_ text: String) -> Data { Data(text.utf8) }

    @Test("Status: headers, rename with original path, conflict, untracked, unknown lines skipped")
    func status() {
        let output = [
            "# branch.oid 1111111111111111111111111111111111111111",
            "# branch.head feature/x",
            "# branch.upstream origin/feature/x",
            "# branch.ab +2 -1",
            "# branch.future something",
            "1 .M N... 100644 100644 100644 aaaa bbbb path with space.txt",
            "2 R. N... 100644 100644 100644 aaaa bbbb R100 new.txt",
            "old.txt",
            "u UU N... 100644 100644 100644 100644 aaaa bbbb cccc both.txt",
            "? untracked.txt",
            "z something new",
            "",
        ].joined(separator: "\0")
        let status = GitOutput.status(data(output))
        #expect(status.branch == "feature/x")
        #expect(status.upstream == "origin/feature/x")
        #expect(status.ahead == 2 && status.behind == 1)
        #expect(
            status.changes == [
                FileChange(path: "path with space.txt", kind: .modified),
                FileChange(path: "new.txt", oldPath: "old.txt", kind: .renamed, isStaged: true),
                FileChange(path: "both.txt", kind: .conflicted),
                FileChange(path: "untracked.txt", kind: .untracked),
            ]
        )
    }

    @Test("Status before the first commit and on a detached HEAD")
    func statusEdges() {
        let initial = GitOutput.status(data("# branch.oid (initial)\0# branch.head main\0"))
        #expect(initial.head == nil && initial.branch == "main")
        let detached = GitOutput.status(data("# branch.oid abc\0# branch.head (detached)\0"))
        #expect(detached.head == "abc" && detached.branch == nil)
    }

    @Test("Numstat: binary files and renames keyed by the new path")
    func numstat() {
        let output = "3\t1\ta.txt\0-\t-\timage.png\0" + "0\t0\t\0old name.txt\0new name.txt\0"
        #expect(
            GitOutput.numstat(data(output)) == [
                "a.txt": LineCounts(additions: 3, deletions: 1),
                "image.png": LineCounts(additions: nil, deletions: nil),
                "new name.txt": LineCounts(additions: 0, deletions: 0),
            ]
        )
    }

    @Test("Decorations: HEAD branch, slashed local branch, remote, tag; origin/HEAD skipped")
    func decorations() {
        let refs = GitOutput.decorations(
            "HEAD -> refs/heads/main, refs/heads/feature/x, refs/remotes/origin/main, refs/remotes/origin/HEAD, tag: refs/tags/v1"
        )
        #expect(
            refs == [
                Ref(name: "main", kind: .head),
                Ref(name: "feature/x", kind: .local),
                Ref(name: "origin/main", kind: .remote),
                Ref(name: "v1", kind: .tag),
            ]
        )
        #expect(GitOutput.decorations("HEAD") == [Ref(name: "HEAD", kind: .head)])
    }

    @Test("Worktree list: main, locked and detached entries")
    func worktrees() {
        let output =
            "worktree /p\0HEAD aaa\0branch refs/heads/main\0\0"
            + "worktree /p/.worktrees/ws-1\0HEAD bbb\0detached\0locked reason\0\0"
        let list = GitOutput.worktrees(data(output))
        #expect(list.count == 2)
        #expect(list[0].branch == "main")
        #expect(list[1].branch == nil && list[1].isLocked && list[1].head == "bbb")
    }

    @Test("Merge tree: clean tree and conflicted names")
    func mergeTree() {
        #expect(GitOutput.mergeTree(data("abc\0"), conflicted: false) == .clean(tree: "abc"))
        #expect(
            GitOutput.mergeTree(data("abc\0a.txt\0b c.txt\0a.txt\0"), conflicted: true)
                == .conflicted(paths: ["a.txt", "b c.txt"])
        )
    }

    @Test("Push porcelain: fetch first, stale lease, remote hook, success")
    func pushRejection() {
        func rejection(_ line: String) -> PushRejection? {
            GitOutput.pushRejection(data("To /remote\n\(line)\nDone\n"))
        }
        #expect(rejection("!\tHEAD:refs/heads/main\t[rejected] (fetch first)") == .needsUpdate)
        #expect(rejection("!\tHEAD:refs/heads/main\t[rejected] (stale info)") == .staleLease)
        #expect(
            rejection("!\tHEAD:refs/heads/main\t[remote rejected] (protected branch)")
                == .remote(reason: "protected branch")
        )
        #expect(rejection(" \trefs/heads/main:refs/heads/main\t7c6604b..24f34e3") == nil)
    }

    @Test("Unified diff: hunks with line numbers, new file, rename, binary")
    func unifiedDiff() {
        let patch = """
            diff --git a/a.txt b/a.txt
            index 1..2 100644
            --- a/a.txt
            +++ b/a.txt
            @@ -1,3 +1,3 @@ func main()
             one
            -two
            +2
             three
            diff --git a/new file.txt b/new file.txt
            new file mode 100644
            --- /dev/null
            +++ b/new file.txt\t
            @@ -0,0 +1 @@
            +hello
            \\ No newline at end of file
            diff --git a/old.txt b/moved.txt
            similarity index 100%
            rename from old.txt
            rename to moved.txt
            diff --git a/i.png b/i.png
            Binary files a/i.png and b/i.png differ

            """
        let files = GitOutput.unifiedDiff(data(patch))
        #expect(files.map(\.change.path) == ["a.txt", "new file.txt", "moved.txt", "i.png"])
        let hunk = files[0].hunks[0]
        #expect(hunk.header == "func main()")
        #expect(hunk.lines.map(\.kind) == [.context, .removed, .added, .context])
        #expect(hunk.lines[1].oldNumber == 2 && hunk.lines[2].newNumber == 2)
        #expect(files[0].change.additions == 1 && files[0].change.deletions == 1)
        #expect(files[1].change.kind == .added)
        #expect(files[1].hunks[0].lines.map(\.text) == ["hello"])
        #expect(files[2].change.kind == .renamed && files[2].change.oldPath == "old.txt")
        #expect(files[3].isBinary)
    }

    @Test("Log arguments: filters, all branches without the stash, paths after --")
    func logArguments() {
        let since = Date(timeIntervalSince1970: 100)
        let query = LogQuery(scope: .all, author: "deno", since: since, paths: ["src"], limit: 50, skip: 10)
        let arguments = CLIGitClient.logArguments(query)
        #expect(arguments.starts(with: ["log"] + GitOutput.logArguments))
        #expect(
            Array(arguments.dropFirst(1 + GitOutput.logArguments.count)) == [
                "--max-count=50", "--skip=10", "--fixed-strings", "--author=deno", "--since=@100",
                "--exclude=refs/stash", "--all", "--", "src",
            ]
        )
    }
}
