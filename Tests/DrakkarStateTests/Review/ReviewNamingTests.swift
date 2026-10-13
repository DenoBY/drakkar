import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState

@Suite("Review names and texts")
struct ReviewNamingTests {
    @Test(
        "A session title becomes a branch name",
        arguments: [
            ("Fix reattach after ssh drop", "fix-reattach-after-ssh-drop"),
            ("  Ring buffer: pane output!  ", "ring-buffer-pane-output"),
            ("Перевод UI на English", "ui-english"),
        ]
    )
    func slug(title: String, expected: String) {
        #expect(ReviewNaming.branchSlug(from: title) == expected)
    }

    @Test("A title without letters or digits gives no branch name; a long one is cut at a word")
    func slugEdges() {
        #expect(ReviewNaming.branchSlug(from: "✻ — ✻") == nil)
        let long = ReviewNaming.branchSlug(from: String(repeating: "word ", count: 30)) ?? ""
        #expect(long.count <= 60)
        #expect(!long.hasSuffix("-"))
    }

    @Test("The upstream gives the name on origin")
    func upstream() {
        #expect(ReviewNaming.remoteBranch(fromUpstream: "origin/fix-reattach") == "fix-reattach")
        #expect(ReviewNaming.remoteBranch(fromUpstream: "origin/feature/x") == "feature/x")
        #expect(ReviewNaming.remoteBranch(fromUpstream: "main") == "main")
    }

    @Test(
        "Origin's URL in .git/config reads as host/owner/repo",
        arguments: [
            "git@github.com:DenoBY/drakkar.git",
            "https://github.com/DenoBY/drakkar.git",
            "ssh://git@github.com/DenoBY/drakkar",
            "https://github.com/DenoBY/drakkar/",
        ]
    )
    func origin(url: String) {
        let config = """
            [core]
            \tbare = false
            [remote "upstream"]
            \turl = git@github.com:other/repo.git
            [remote "origin"]
            \turl = \(url)
            \tfetch = +refs/heads/*:refs/remotes/origin/*
            """
        #expect(ReviewNaming.originName(fromConfig: config) == "github.com/DenoBY/drakkar")
    }

    @Test("A config without origin has no repository name")
    func noOrigin() {
        #expect(ReviewNaming.originName(fromConfig: "[core]\n\tbare = false\n") == nil)
    }

    @Test("Conflict regions are counted by their opening markers")
    func conflicts() {
        let text = "a\n<<<<<<< HEAD\nb\n=======\nc\n>>>>>>> x\nd\n<<<<<<< HEAD\ne\n=======\n>>>>>>> x\n"
        #expect(ReviewNaming.conflictCount(in: text) == 2)
        #expect(ReviewNaming.conflictCount(in: "clean\n") == 0)
    }

    @Test("A squash commit takes the session title and lists the commits oldest first")
    func squash() {
        let commits = [commit("2", "test: reattach"), commit("1", "fix: reattach")]
        #expect(
            ReviewNaming.squashMessage(title: "Fix reattach", commits: commits, branch: "worktree-fix")
                == "Fix reattach\n\n- fix: reattach\n- test: reattach"
        )
        #expect(
            ReviewNaming.squashMessage(title: nil, commits: [commit("1", "fix: one")], branch: "b") == "fix: one"
        )
        #expect(ReviewNaming.squashMessage(title: nil, commits: commits, branch: "worktree-fix").hasPrefix("Squash"))
    }

    @Test("A pull request description lists the commits oldest first")
    func body() {
        let commits = [commit("2", "second"), commit("1", "first")]
        #expect(ReviewNaming.pullRequestBody(commits: commits) == "- first\n- second")
    }
}

@Suite("Review file tree")
struct ReviewTreeTests {
    private func file(_ path: String, _ kind: FileChangeKind = .modified) -> ReviewFile {
        ReviewFile(path: path, kind: kind, additions: 1, deletions: 0)
    }

    @Test("Folders come first with their files under them; files at the root come last")
    func rows() {
        let files = [file("README.md"), file("daemon/conn.py"), file("docs/plan.md"), file("daemon/a.py")]
        let rows = ReviewTree.rows(files)
        #expect(
            rows == [
                .folder(path: "daemon", fileCount: 2),
                .file(file("daemon/a.py"), indented: true),
                .file(file("daemon/conn.py"), indented: true),
                .folder(path: "docs", fileCount: 1),
                .file(file("docs/plan.md"), indented: true),
                .file(file("README.md"), indented: false),
            ]
        )
        #expect(
            ReviewTree.ordered(files).map(\.path) == ["daemon/a.py", "daemon/conn.py", "docs/plan.md", "README.md"]
        )
    }

    @Test("A collapsed folder hides its files but keeps its count")
    func collapsed() {
        let rows = ReviewTree.rows([file("daemon/conn.py"), file("x.py")], collapsed: ["daemon"])
        #expect(rows == [.folder(path: "daemon", fileCount: 1), .file(file("x.py"), indented: false)])
    }

    @Test("A diff gives the file's counts and letter")
    func fromDiff() {
        let entry = ReviewFile(modifiedDiff("a/b.py"))
        #expect(entry.additions == 1)
        #expect(entry.deletions == 1)
        #expect(entry.letter == "M")
        #expect(entry.folder == "a")
        #expect(entry.name == "b.py")
        #expect(ReviewFile(path: "n", kind: .untracked, additions: 0, deletions: 0).letter == "A")
    }
}
