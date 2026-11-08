import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

@Suite("Review names and texts")
struct ReviewNamingTests {
    @Test("The upstream gives the name on origin")
    func upstream() {
        #expect(ReviewNaming.remoteBranch(fromUpstream: "origin/fix-reattach") == "fix-reattach")
        #expect(ReviewNaming.remoteBranch(fromUpstream: "origin/feature/x") == "feature/x")
        #expect(ReviewNaming.remoteBranch(fromUpstream: "main") == "main")
    }

    @Test(
        "A remote URL reads as host/owner/repo",
        arguments: [
            "git@github.com:DenoBY/drakkar.git",
            "https://github.com/DenoBY/drakkar.git",
            "ssh://git@github.com/DenoBY/drakkar",
            "https://github.com/DenoBY/drakkar/",
        ]
    )
    func origin(url: String) {
        #expect(ReviewNaming.displayName(ofRemoteURL: url) == "github.com/DenoBY/drakkar")
    }

    @Test("Conflict regions are counted by their opening markers")
    func conflicts() {
        let text = "a\n<<<<<<< HEAD\nb\n=======\nc\n>>>>>>> x\nd\n<<<<<<< HEAD\ne\n=======\n>>>>>>> x\n"
        #expect(ReviewNaming.conflictCount(in: text) == 2)
        #expect(ReviewNaming.conflictCount(in: "clean\n") == 0)
    }

    private static let folder = URL(filePath: "/ws/fix")

    @Test("Asking claude to resolve code conflicts has it merge the target in and commit")
    func resolveCode() {
        let files = [ConflictFile(path: "a.swift", conflicts: 2), ConflictFile(path: "src/b.swift", conflicts: nil)]
        #expect(
            ReviewNaming.resolvePrompt(branch: "fix", target: "main", files: files, marked: [], in: Self.folder)
                == "Merging fix into main stops on conflicts in a.swift, src/b.swift. Merge main into this branch "
                + "here, resolve the conflicts keeping the intent of both sides, run the tests, and commit the merge."
        )
    }

    @Test("Asking claude to resolve synced files alone has it settle their markers, with no merge or commit")
    func resolveSynced() {
        let files = [ConflictFile(path: "CLAUDE.md", conflicts: 1, isAgentFile: true)]
        #expect(
            ReviewNaming.resolvePrompt(
                branch: "fix",
                target: "main",
                files: files,
                marked: ["CLAUDE.md"],
                in: Self.folder
            )
                == "Merging fix into main stops on conflicts in the synced files CLAUDE.md. Drakkar wrote main's "
                + "lines into these synced files between conflict markers: /ws/fix/CLAUDE.md. Settle every marker "
                + "there, keeping the intent of both sides (synced files are not in git: do not commit them), then "
                + "the user merges again from Drakkar's Review."
        )
    }

    @Test("Asking claude to resolve code and synced files names each group apart; an unmarked one is the user's")
    func resolveBoth() {
        let files = [
            ConflictFile(path: "a.swift", conflicts: 1),
            ConflictFile(path: "CLAUDE.md", conflicts: 1, isAgentFile: true),
            ConflictFile(path: ".claude/logo.png", conflicts: nil, isAgentFile: true),
        ]
        #expect(
            ReviewNaming.resolvePrompt(
                branch: "fix",
                target: "main",
                files: files,
                marked: ["CLAUDE.md"],
                in: Self.folder
            )
                == "Merging fix into main stops on conflicts in a.swift and in the synced files CLAUDE.md, "
                + ".claude/logo.png. Merge main into this branch here, resolve the conflicts keeping the intent of "
                + "both sides, run the tests, and commit the merge. Drakkar wrote main's lines into these synced "
                + "files between conflict markers: /ws/fix/CLAUDE.md. Settle every marker there, keeping the intent "
                + "of both sides (synced files are not in git: do not commit them), then the user merges again from "
                + "Drakkar's Review. .claude/logo.png cannot be joined line by line; the user settles it in "
                + "Drakkar's Review, under SYNCED FILES."
        )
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
                .folder(path: "daemon", name: "daemon", depth: 0, fileCount: 2),
                .file(file("daemon/a.py"), depth: 1),
                .file(file("daemon/conn.py"), depth: 1),
                .folder(path: "docs", name: "docs", depth: 0, fileCount: 1),
                .file(file("docs/plan.md"), depth: 1),
                .file(file("README.md"), depth: 0),
            ]
        )
        #expect(
            ReviewTree.ordered(files).map(\.path) == ["daemon/a.py", "daemon/conn.py", "docs/plan.md", "README.md"]
        )
    }

    @Test("Folders nest, chains of single folders join into one row, counts take in every level below")
    func nested() {
        let files = [
            file("app/Domains/Ai/Providers/Codex.php"),
            file("app/Domains/Ai/AiTaskService.php"),
            file("app/Domains/Ai/Billing/Plan.php"),
            file("app/Domains/Ai/Billing/Invoice.php"),
            file("app/Domains/Ai/Providers/Claude.php"),
            file("tests/Unit/Ai/AiTaskServiceTest.php"),
        ]
        #expect(
            ReviewTree.rows(files) == [
                .folder(path: "app/Domains/Ai", name: "app/Domains/Ai", depth: 0, fileCount: 5),
                .folder(path: "app/Domains/Ai/Billing", name: "Billing", depth: 1, fileCount: 2),
                .file(file("app/Domains/Ai/Billing/Invoice.php"), depth: 2),
                .file(file("app/Domains/Ai/Billing/Plan.php"), depth: 2),
                .folder(path: "app/Domains/Ai/Providers", name: "Providers", depth: 1, fileCount: 2),
                .file(file("app/Domains/Ai/Providers/Claude.php"), depth: 2),
                .file(file("app/Domains/Ai/Providers/Codex.php"), depth: 2),
                .file(file("app/Domains/Ai/AiTaskService.php"), depth: 1),
                .folder(path: "tests/Unit/Ai", name: "tests/Unit/Ai", depth: 0, fileCount: 1),
                .file(file("tests/Unit/Ai/AiTaskServiceTest.php"), depth: 1),
            ]
        )
    }

    @Test("A folder that holds a file is not joined with the folder under it")
    func compactionStopsAtFiles() {
        let rows = ReviewTree.rows([file("app/Kernel.php"), file("app/Domains/Ai/Task.php")])
        #expect(
            rows == [
                .folder(path: "app", name: "app", depth: 0, fileCount: 2),
                .folder(path: "app/Domains/Ai", name: "Domains/Ai", depth: 1, fileCount: 1),
                .file(file("app/Domains/Ai/Task.php"), depth: 2),
                .file(file("app/Kernel.php"), depth: 1),
            ]
        )
    }

    @Test("Names sort in natural order, folders before files")
    func sorting() {
        let rows = ReviewTree.rows([file("b.txt"), file("a10/x"), file("a2/x"), file("A.txt")])
        #expect(
            rows == [
                .folder(path: "a2", name: "a2", depth: 0, fileCount: 1),
                .file(file("a2/x"), depth: 1),
                .folder(path: "a10", name: "a10", depth: 0, fileCount: 1),
                .file(file("a10/x"), depth: 1),
                .file(file("A.txt"), depth: 0),
                .file(file("b.txt"), depth: 0),
            ]
        )
    }

    @Test("A collapsed folder hides everything under it but keeps its count")
    func collapsed() {
        let rows = ReviewTree.rows([file("daemon/conn.py"), file("x.py")], collapsed: ["daemon"])
        #expect(
            rows == [.folder(path: "daemon", name: "daemon", depth: 0, fileCount: 1), .file(file("x.py"), depth: 0)]
        )
        let nested = ReviewTree.rows(
            [file("app/Ai/Billing/Plan.php"), file("app/Ai/Task.php")],
            collapsed: ["app/Ai/Billing"]
        )
        #expect(
            nested == [
                .folder(path: "app/Ai", name: "app/Ai", depth: 0, fileCount: 2),
                .folder(path: "app/Ai/Billing", name: "Billing", depth: 1, fileCount: 1),
                .file(file("app/Ai/Task.php"), depth: 1),
            ]
        )
        #expect(ReviewTree.rows([file("app/Ai/Task.php")], collapsed: ["app/Ai"]).count == 1)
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

    @Test("Only a deleted file has a hint, counting its lines")
    func deletedHint() {
        #expect(
            ReviewFile(path: "a.py", kind: .deleted, additions: 0, deletions: 12).deletedHint == "Deleted · 12 lines"
        )
        #expect(ReviewFile(path: "a.py", kind: .deleted, additions: 0, deletions: 1).deletedHint == "Deleted · 1 line")
        #expect(
            ReviewFile(path: "a.png", kind: .deleted, additions: 0, deletions: 0, unreadable: .binary).deletedHint
                == "Deleted"
        )
        for kind in [FileChangeKind.added, .modified, .renamed, .copied, .untracked, .conflicted] {
            #expect(ReviewFile(path: "a.py", kind: kind, additions: 1, deletions: 3).deletedHint == nil)
        }
        #expect(
            GitFileEntry(path: "a.py", kind: .deleted, additions: 0, deletions: 4).deletedHint == "Deleted · 4 lines"
        )
        #expect(GitFileEntry(path: "a.png", kind: .deleted, additions: nil, deletions: nil).deletedHint == "Deleted")
        #expect(GitFileEntry(path: "a.py", kind: .renamed, additions: 0, deletions: 4).deletedHint == nil)
    }
}
