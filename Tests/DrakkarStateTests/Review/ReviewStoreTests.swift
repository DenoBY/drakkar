import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Review store")
struct ReviewStoreTests {
    /// A project on the fakes with the changes of `copy` in the panel and their first file in the preview tab.
    private struct Reviewed {
        let harness: ReviewHarness
        let project: ProjectStore
        let review: ReviewStore
        let workspace: WorkspaceModel
    }

    private func reviewed(_ repository: ReviewRepository = ReviewRepository(), copy: String = "fix") async -> Reviewed?
    {
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        let found = copy == "main" ? project.main : project.workspaces.first { $0.folderName == copy }
        guard let workspace = found else { return nil }
        review.review(workspace)
        _ = await review.showsFirstFile()
        return Reviewed(harness: harness, project: project, review: review, workspace: workspace)
    }

    @Test("Review opens the Changes panel with tracked and untracked changes listed, and no file of them")
    func opensPanel() async throws {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("daemon/conn.py")]
        repository.untracked = ["scratch.py", ".venv/bin/python"]
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        let workspace = try #require(project.workspaces.first)
        project.viewState.show(.sessions)
        review.review(workspace)
        #expect(await eventually { !review.isLoading && !review.files.isEmpty })
        #expect(project.viewState.mode == .workspaces)
        #expect(project.viewState.isChangesPanelShown)
        #expect(project.tabs.isEmpty)
        #expect(review.files.map(\.path) == ["daemon/conn.py", "scratch.py"])
        #expect(review.files.last?.additions == 2)
        #expect(review.selectedPath == nil)
        #expect(await review.showsFirstFile())
        #expect(review.selection?.file.path == "daemon/conn.py")
        #expect(review.selection?.newFileLines == ["one", "two"])
        review.review(project.main)
        #expect(project.tabs.compactMap(\.reviewDiff?.path) == ["daemon/conn.py"])
        #expect(review.target === project.main)
        #expect(workspace.isMerged == false)
    }

    @Test("A file asked for opens in the preview tab, on the copy the panel shows and on another")
    func requestedFile() async throws {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py"), modifiedDiff("b.py")]
        let setup = try #require(await reviewed(repository))
        let review = setup.review
        #expect(review.selection?.file.path == "a.py")
        review.review(setup.workspace, file: "b.py")
        _ = await eventually { review.selection?.file.path == "b.py" }
        #expect(review.selection?.file.path == "b.py")
        review.review(setup.project.main)
        _ = await eventually { !review.isLoading }
        review.review(setup.workspace, file: "a.py")
        _ = await eventually { !review.isLoading && review.selection?.file.path == "a.py" }
        #expect(review.selection?.file.path == "a.py")
    }

    @Test("A reload that ends while a picked file is still being read keeps that file")
    func reloadKeepsPick() async throws {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py"), modifiedDiff("b.py")]
        let setup = try #require(await reviewed(repository))
        let review = setup.review
        let held = setup.harness.heldReads
        #expect(review.selection?.file.path == "a.py")
        held.hold("b.py")
        review.select("b.py")
        #expect(await eventually { held.waiting == 1 })
        review.reload()
        #expect(await eventually { !review.isLoading })
        held.release()
        #expect(await eventually { review.selection?.file.path == "b.py" })
    }

    @Test("Picking another target ends the read of the one left")
    func leftTargetStopsReading() async throws {
        var repository = ReviewRepository()
        repository.untrackedByCopy = ["fix": ["1.txt", "2.txt"]]
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        let workspace = try #require(project.workspaces.first { $0.folderName == "fix" })
        harness.heldReads.hold("1.txt")
        review.pick(workspace)
        #expect(await eventually { harness.heldReads.waiting == 1 })
        let left = try #require(review.changes)
        review.pick(project.main)
        #expect(!left.isLoading)
        harness.heldReads.release()
        #expect(await eventually { harness.git.state.withLock { $0.fileReads.contains { $0.hasSuffix("1.txt") } } })
        #expect(await eventually { !review.isLoading })
        #expect(left.allFiles.isEmpty)
        #expect(!harness.git.state.withLock { $0.fileReads.contains { $0.hasSuffix("2.txt") } })
    }

    @Test("Notes are kept per copy, edited, removed and rendered as one markdown message")
    func notes() async throws {
        let setup = try #require(await reviewed())
        let project = setup.project
        let review = setup.review
        let workspace = setup.workspace
        review.notebook.addNote(path: "b.py", line: 4, onRemovedLine: false, code: "x = 1", text: "Why?")
        let removed = review.notebook.addNote(
            path: "a.py",
            line: 2,
            onRemovedLine: true,
            code: "y",
            text: "  Keep this  "
        )
        #expect(review.notebook.addNote(path: "a.py", line: 3, onRemovedLine: false, code: "", text: "   ") == nil)
        #expect(review.notebook.notes.count == 2)
        #expect(review.notebook.notes(inFile: "a.py").first?.note.text == "Keep this")
        let markdown = try #require(review.notebook.notesMarkdown)
        let head = "# Review comments\n" + ReviewMarkdown.instruction + "\n\n"
        #expect(markdown.hasPrefix(head + "## a.py\n- **L2 (removed, old file)** `y`\n  Keep this"))
        if let removed { review.notebook.updateNote(removed.id, text: "Keep it") }
        #expect(review.notebook.notes(inFile: "a.py").first?.note.text == "Keep it")
        review.review(project.main)
        #expect(review.notebook.notes.isEmpty)
        review.review(workspace)
        #expect(review.notebook.notes(of: workspace).count == 2)
        if let removed { review.notebook.updateNote(removed.id, text: "") }
        #expect(review.notebook.notes.count == 1)
        review.notebook.clearNotes()
        #expect(review.notebook.notes.isEmpty)
    }

    @Test("A range note covers the new lines of its rows, shows under the last row and quotes the rows")
    func rangeNote() async throws {
        let setup = try #require(await reviewed())
        let review = setup.review
        let excerpt = DiffExcerpt(
            path: "a.py",
            rows: [
                .init(kind: .removed, text: "old", line: 2),
                .init(kind: .added, text: "new", line: 2),
                .init(kind: .added, text: "more", line: 3),
            ]
        )
        let block = excerpt.block(asDiff: true, newFileLines: nil)
        #expect(review.notebook.addRangeNote(excerpt, block: block, rowLine: 3, onRemovedLine: false, text: " ") == nil)
        let note = try #require(
            review.notebook.addRangeNote(excerpt, block: block, rowLine: 3, onRemovedLine: false, text: "Why both?")
        )
        #expect(note.note.line == 2)
        #expect(note.note.endLine == 3)
        #expect(note.rowLine == 3)
        let markdown = try #require(review.notebook.notesMarkdown)
        #expect(markdown.contains("- **L2-3**\n  ```diff\n  -old\n  +new\n  +more\n  ```\n  Why both?"))
    }

    @Test("Send to claude without a running agent keeps the notes and says why")
    func sendWithoutAgent() async throws {
        let setup = try #require(await reviewed())
        let harness = setup.harness
        let review = setup.review
        review.notebook.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "", text: "Note")
        await review.notebook.sendNotes()
        #expect(review.notebook.notes.count == 1)
        #expect(harness.sent.items.withLock { $0.isEmpty })
        guard case .failure(let title, _) = review.notice else {
            Issue.record("expected a failure notice")
            return
        }
        #expect(title == "Claude is not running")
    }

    @Test("Every git read of a copy moves its revision, which Review reads the changes again on")
    func gitRevisionMoves() async throws {
        let setup = try #require(await reviewed())
        let workspace = setup.workspace.gitRevision
        let main = setup.project.main.gitRevision
        await setup.project.refreshGit()
        #expect(setup.workspace.gitRevision > workspace)
        #expect(setup.project.main.gitRevision > main)
    }

    @Test("A large new file is listed without its lines and without being read")
    func largeUntrackedNotRead() async throws {
        var repository = ReviewRepository()
        repository.untracked = ["dump.sql", "notes.txt"]
        repository.fileSizes = ["dump.sql": ReviewStore.largestUntrackedFile + 1, "notes.txt": 9]
        let setup = try #require(await reviewed(repository))
        let reads = setup.harness.git.state.withLock { $0.fileReads }
        #expect(!reads.contains("dump.sql"))
        #expect(reads.contains("notes.txt"))
        let size = ReviewStore.largestUntrackedFile + 1
        #expect(setup.review.files.first { $0.path == "dump.sql" }?.unreadable == .tooLarge(bytes: size))
    }

    @Test("A new file says why it has no lines: its size when too large, nothing when not UTF-8, bin when binary")
    func unreadableUntrackedFiles() async throws {
        var repository = ReviewRepository()
        repository.untracked = ["dump.sql", "legacy.csv", "logo.png", "notes.md"]
        repository.fileSizes = ["dump.sql": 3_100_000]
        repository.fileBytes = [
            "legacy.csv": Data([0x49, 0xCC, 0xE0, 0x0A]),
            "logo.png": Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00]),
        ]
        let setup = try #require(await reviewed(repository))
        let files = Dictionary(uniqueKeysWithValues: setup.review.files.map { ($0.path, $0) })
        #expect(files["dump.sql"]?.unreadable == .tooLarge(bytes: 3_100_000))
        #expect(files["dump.sql"]?.countsStandIn == "3.1 MB")
        #expect(files["legacy.csv"]?.unreadable == .notUTF8)
        #expect(files["legacy.csv"]?.countsStandIn == "")
        #expect(files["logo.png"]?.unreadable == .binary)
        #expect(files["logo.png"]?.countsStandIn == "bin")
        #expect(files["notes.md"]?.unreadable == nil)
        #expect(files["notes.md"]?.countsStandIn == nil)
        #expect(files["notes.md"]?.additions == 2)
    }

    @Test("A copy that only left git's list keeps its notes; a workspace made at its path starts without them")
    func goneWorkspaceForgotten() async throws {
        let setup = try #require(await reviewed())
        let review = setup.review
        let git = setup.harness.git
        review.notebook.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "", text: "Why?")
        review.compare(.uncommitted)
        #expect(!review.notebook.notes(of: setup.workspace).isEmpty)
        #expect(review.memory.comparisons[ReviewStore.key(setup.workspace)] == .uncommitted)

        git.state.withLock { $0.workspaces = [] }
        await setup.project.refreshGit()
        git.state.withLock { $0.workspaces = ["fix"] }
        await setup.project.refreshGit()
        let again = try #require(setup.project.workspaces.first { $0.folderName == "fix" })
        #expect(!review.notebook.notes(of: again).isEmpty)

        setup.project.worktrees.forgetEarlierWorkspace(at: again.path)
        #expect(review.notebook.notes(of: again).isEmpty)
        #expect(review.memory.comparisons[ReviewStore.key(again)] == nil)
    }

    @Test("Push sends the branch under its own name and sets the upstream")
    func push() async throws {
        let setup = try #require(await reviewed())
        let harness = setup.harness
        let review = setup.review
        let workspace = setup.workspace
        await review.finish.push(workspace)
        let pushes = harness.git.state.withLock { $0.pushes }
        #expect(pushes == [PushRequest(branch: "worktree-fix", remoteBranch: "worktree-fix", setUpstream: true)])
        #expect(review.notice == .pushed(remoteBranch: "worktree-fix", localBranch: "worktree-fix"))
    }

    @Test(
        "An upstream nobody chose goes nowhere: the branch is pushed under its own name and becomes the upstream",
        arguments: [
            // `git checkout -b fix origin/main`: origin's default branch.
            ("origin/main", nil),
            // `git switch --create fix origin/develop`, as the reflog records it.
            ("origin/develop", "origin/develop"),
            ("main", nil),
        ] as [(String, String?)]
    )
    func pushPastAccidentalUpstream(upstream: String, createdFrom: String?) async throws {
        var repository = ReviewRepository()
        repository.upstream = upstream
        repository.defaultBranch = "main"
        repository.createdFrom = createdFrom
        let setup = try #require(await reviewed(repository))
        await setup.review.finish.push(setup.workspace)
        let pushes = setup.harness.git.state.withLock { $0.pushes }
        #expect(pushes == [PushRequest(branch: "worktree-fix", remoteBranch: "worktree-fix", setUpstream: true)])
    }

    @Test("A branch that tracks its namesake on origin is pushed there and keeps its upstream")
    func pushToUpstream() async throws {
        var repository = ReviewRepository()
        repository.upstream = "origin/worktree-fix"
        let setup = try #require(await reviewed(repository))
        await setup.review.finish.push(setup.workspace)
        let pushes = setup.harness.git.state.withLock { $0.pushes }
        #expect(pushes == [PushRequest(branch: "worktree-fix", remoteBranch: "worktree-fix", setUpstream: false)])
        #expect(setup.review.notice == .pushed(remoteBranch: "worktree-fix", localBranch: "worktree-fix"))
    }

    @Test("An upstream someone chose under another name is pushed to only with push.default=upstream")
    func pushToChosenUpstream() async throws {
        var repository = ReviewRepository()
        repository.upstream = "origin/release"
        repository.defaultBranch = "main"
        let setup = try #require(await reviewed(repository))
        await setup.review.finish.push(setup.workspace)
        #expect(setup.harness.git.state.withLock { $0.pushes.isEmpty })
        let refusal =
            "worktree-fix tracks origin/release, and git pushes it to origin/worktree-fix. "
            + "Push it with Push…, which shows where it goes."
        #expect(setup.review.notice == .failure(title: "Not pushed", detail: refusal))

        setup.harness.git.state.withLock { $0.pushDefault = "upstream" }
        await setup.review.finish.push(setup.workspace)
        let pushes = setup.harness.git.state.withLock { $0.pushes }
        #expect(pushes == [PushRequest(branch: "worktree-fix", remoteBranch: "release", setUpstream: false)])
    }

    @Test("A fork's branch is not pushed: neither to the upstream remote nor to a push remote of its own")
    func pushRefusedInFork() async throws {
        var repository = ReviewRepository()
        repository.remotes = ["origin", "upstream"]
        repository.upstream = "upstream/worktree-fix"
        let setup = try #require(await reviewed(repository))
        await setup.review.finish.push(setup.workspace)
        #expect(setup.harness.git.state.withLock { $0.pushes.isEmpty })
        let toUpstream =
            "worktree-fix tracks upstream/worktree-fix, and git pushes it to upstream/worktree-fix. "
            + "Push it with Push…, which shows where it goes."
        #expect(setup.review.notice == .failure(title: "Not pushed", detail: toUpstream))

        // The push remote takes the branch, and the upstream stays for pulls: Review never rewrites it.
        setup.harness.git.state.withLock { $0.pushRemote = "origin" }
        await setup.review.finish.push(setup.workspace)
        #expect(setup.harness.git.state.withLock { $0.pushes.isEmpty })
        let toPushRemote =
            "worktree-fix tracks upstream/worktree-fix, and git pushes it to origin/worktree-fix. "
            + "Push it with Push…, which shows where it goes."
        #expect(setup.review.notice == .failure(title: "Not pushed", detail: toPushRemote))
    }

    @Test("Notes are not sent to an exited claude and stay")
    func sendToExitedAgent() async throws {
        let setup = try #require(await reviewed())
        setup.project.tabState.open(setup.workspace)
        let tab = try #require(setup.project.tabState.tab(for: setup.workspace))
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        setup.project.panePrograms.paneExited(pane, code: 1)
        setup.review.review(setup.workspace)
        setup.review.notebook.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "", text: "Note")
        await setup.review.notebook.sendNotes()
        #expect(setup.review.notebook.notes.count == 1)
        #expect(setup.harness.sent.items.withLock { $0.isEmpty })
        guard case .failure(let title, _) = setup.review.notice else {
            Issue.record("expected a notice")
            return
        }
        #expect(title == "Claude is not running")
    }

    @Test("Notes go to a running claude as one message and are cleared")
    func sendToRunningAgent() async throws {
        let setup = try #require(await reviewed())
        setup.project.tabState.open(setup.workspace)
        let pane = try #require(setup.project.tabState.tab(for: setup.workspace)?.agentPane)
        #expect(await eventually { pane.command != nil })
        setup.review.review(setup.workspace)
        setup.review.notebook.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "x", text: "Note")
        await setup.review.notebook.sendNotes()
        #expect(setup.review.notebook.notes.isEmpty)
        #expect(setup.harness.sent.items.withLock { $0.first?.hasPrefix("# Review comments") == true })
    }

    @Test("A first push under a name origin already has is refused with why; a free name pushes")
    func pushTakenName() async throws {
        var repository = ReviewRepository()
        repository.remoteBranches = ["worktree-fix"]
        let setup = try #require(await reviewed(repository))
        await setup.review.finish.push(setup.workspace)
        #expect(setup.harness.git.state.withLock { $0.pushes.isEmpty })
        #expect(setup.review.dialog == nil)
        let refusal = "origin already has a branch worktree-fix. Rename the branch in the Git log, then push again."
        #expect(setup.review.notice == .failure(title: "Not pushed", detail: refusal))
        #expect(!(await setup.review.finish.renameAndPush(setup.workspace, type: nil, name: "worktree-fix")))
        #expect(setup.harness.git.state.withLock { $0.pushes.isEmpty })
        #expect(await setup.review.finish.renameAndPush(setup.workspace, type: nil, name: "fix-2"))
        #expect(setup.harness.git.state.withLock { $0.pushes.map(\.remoteBranch) } == ["fix-2"])
    }
}
