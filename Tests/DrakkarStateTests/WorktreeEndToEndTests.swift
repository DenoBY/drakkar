import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// Waits about ten seconds for `condition`; real git is slower than the fakes `eventually` waits for.
@MainActor
func eventuallyOnDisk(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<1000 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

/// The plan's end-to-end scenarios on real repositories: worktrees made by git and by "agents" the way
/// they make them, read and removed through `ProjectStore` and `ReviewStore`.
@Suite("Worktrees end to end", .serialized)
@MainActor
struct WorktreeEndToEndTests {
    // MARK: 1. Nested Claude copy with work and a live lock

    @Test("Delete lists a busy Claude copy with work, removes nothing without consent, then everything")
    func nestedClaudeCopy() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        try disk.write("ws.txt", "ws\n", in: workspace.path)
        let head = try await disk.commitAll("ws", in: workspace.path)
        let copy = try await disk.addClaudeCopy("agent-a1", base: head, in: repo)
        try disk.write("draft.txt", "draft\n", in: copy)
        let claude = try disk.startProcess(in: disk.base)
        defer { disk.stopProcess(claude) }
        let start = try await disk.startTime(of: claude)
        try await disk.lockAsClaude(copy, pid: claude, start: start, in: repo)
        try disk.writeSession(pid: claude, cwd: workspace.path, start: start)
        await project.refreshGit()
        #expect(project.agentWorktrees(of: workspace).map(\.folderName) == ["agent-a1"])
        #expect(project.agentWorktrees(of: project.main).isEmpty)

        let review = disk.center.store(for: project)
        await review.beginDelete(workspace)
        let facts = try review.deleteDialog()
        #expect(facts.children.map(\.name) == ["agent-a1"])
        #expect(facts.children.first?.uncommitted == ["draft.txt"])
        #expect(facts.children.first?.busy.contains(.claudeLock(alive: true)) == true)
        guard case .needsConfirmation(let summary) = facts.outcome else {
            Issue.record("expected a confirmation")
            return
        }
        #expect(summary.losesWork && summary.isBusy)

        await review.runDelete(choice: facts.defaultChoice)
        #expect(disk.exists(copy) && disk.exists(workspace.path))
        #expect(try await disk.listedWorktrees(in: repo).count == 3)

        var choice = try review.deleteDialog().defaultChoice
        choice.confirmedLosingWork = true
        choice.confirmedBusy = true
        await review.runDelete(choice: choice)
        #expect(!disk.exists(copy) && !disk.exists(workspace.path))
        await disk.app.trash.purgeWaiting()
        #expect(try await disk.listedWorktrees(in: repo).count == 1)
        #expect(disk.gitdirEntries(in: repo).isEmpty)
        #expect(try await disk.git("worktree", "prune", "--dry-run", "-v", in: repo).isEmpty)
    }

    // MARK: 2. Busy and abandoned copies

    @Test("A copy with a process inside is working; one locked by a gone or reused pid is abandoned")
    func busyAndAbandoned() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let head = try await disk.git("rev-parse", "HEAD", in: repo)
        let busy = try await disk.addClaudeCopy("agent-busy", base: head, in: repo)
        let inside = try disk.startProcess(in: busy)
        defer { disk.stopProcess(inside) }

        let gone = try await disk.addClaudeCopy("agent-gone", base: head, in: repo)
        try disk.write("left.txt", "left\n", in: gone)
        let dead = try disk.startProcess(in: disk.base)
        let deadStart = try await disk.startTime(of: dead)
        disk.stopProcess(dead)
        try await disk.lockAsClaude(gone, pid: dead, start: deadStart, in: repo)

        let reused = try await disk.addClaudeCopy("agent-reused", base: head, in: repo)
        try disk.write("left.txt", "left\n", in: reused)
        let other = try disk.startProcess(in: disk.base)
        defer { disk.stopProcess(other) }
        try await disk.lockAsClaude(reused, pid: other, start: "Thu Jan  1 00:00:00 2026", in: repo)

        await project.refreshGit()
        await project.refreshBusy()
        let copies = Dictionary(
            project.agentWorktrees(of: project.main).map { ($0.folderName, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        #expect(copies["agent-busy"]?.copyState == .working)
        #expect(copies["agent-busy"]?.isBusy == true)
        #expect(copies["agent-gone"]?.copyState == .abandoned)
        #expect(copies["agent-reused"]?.copyState == .abandoned)

        // An abandoned copy's lock needs no confirmation, its work does.
        let review = disk.center.store(for: project)
        await review.beginDelete(try #require(copies["agent-gone"]))
        guard case .needsConfirmation(let summary) = try review.deleteDialog().outcome else {
            Issue.record("expected a confirmation for the work")
            return
        }
        #expect(summary.losesWork)
        #expect(!summary.isBusy)
    }

    @Test("A foreign lock and a bare lock without a reason both need a confirmation, then go")
    func foreignLocks() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let elsewhere = disk.base.appending(path: "elsewhere", directoryHint: .isDirectory)
        try await disk.git("worktree", "add", "--quiet", "-b", "other", elsewhere.path(percentEncoded: false), in: repo)
        try await disk.git("worktree", "lock", elsewhere.path(percentEncoded: false), in: repo)
        let tool = disk.base.appending(path: "tool", directoryHint: .isDirectory)
        try await disk.git("worktree", "add", "--quiet", "-b", "tool", tool.path(percentEncoded: false), in: repo)
        try await disk.git(
            "worktree",
            "lock",
            "--reason",
            "used by some tool",
            tool.path(percentEncoded: false),
            in: repo
        )
        await project.refreshGit()
        let bare = try #require(project.externalWorktrees.first { $0.folderName == "elsewhere" })
        #expect(bare.lock == .other(""))
        let review = disk.center.store(for: project)

        for (model, reason) in [
            (bare, ""),
            (try #require(project.externalWorktrees.first { $0.folderName == "tool" }), "used by some tool"),
        ] {
            await review.beginDelete(model)
            let facts = try review.deleteDialog()
            #expect(facts.removed.busy == [.foreignLock(reason: reason)])
            guard case .needsConfirmation(let summary) = facts.outcome else {
                Issue.record("expected a confirmation for the lock")
                continue
            }
            #expect(summary.isBusy && !summary.losesWork)
            var choice = facts.defaultChoice
            choice.confirmedBusy = true
            await review.runDelete(choice: choice)
            #expect(!disk.exists(model.path))
        }
        await disk.app.trash.purgeWaiting()
        #expect(try await disk.listedWorktrees(in: repo).count == 1)
    }

    // MARK: 3. Other agents' copies and external worktrees

    @Test("A worktree in a codex-like folder is Codex's copy; one nobody made is external")
    func codexAndExternal() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let codex = disk.base.appending(path: ".codex/worktrees/7f3a/repo", directoryHint: .isDirectory)
        try await disk.git("worktree", "add", "--quiet", "--detach", codex.path(percentEncoded: false), in: repo)
        try disk.write("codex.txt", "codex\n", in: codex)
        try await disk.commitAll("codex", in: codex)
        let elsewhere = disk.base.appending(path: "elsewhere", directoryHint: .isDirectory)
        try await disk.git("worktree", "add", "--quiet", "-b", "other", elsewhere.path(percentEncoded: false), in: repo)
        let project = await disk.open(repo)
        await project.refreshBusy()
        let copy = try #require(project.agentWorktrees(of: project.main).first)
        #expect(copy.ownerName == "Codex")
        #expect(copy.copyState == .noAgentRunning || copy.copyState == .unmerged(additions: 1, deletions: 0))
        #expect(project.externalWorktrees.map(\.folderName) == ["elsewhere"])
        #expect(project.workspaces.isEmpty)
    }

    // MARK: 4. A named workspace in the new root with setup, teardown and copies

    @Test("feature/x goes to the root; setup and teardown see the workspace env; ignored folders are copied")
    func createInRoot() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try disk.write(".gitignore", "node_modules/\n.env\n", in: repo)
        try await disk.commitAll("ignore", in: repo)
        try disk.write("node_modules/pkg/index.js", "module.exports = 1\n", in: repo)
        try disk.write(".env", "KEY=1\n", in: repo)
        let project = await disk.open(repo)
        let setupFile = disk.base.appending(path: "setup.txt")
        let teardownFile = disk.base.appending(path: "teardown.txt")
        let saved = project.saveWorkspaceSettings(
            setup:
                #"printf '%s %s' "$DRAKKAR_WORKSPACE" "$DRAKKAR_WORKSPACE_INDEX" > '\#(setupFile.path(percentEncoded: false))'"#,
            teardown: #"printf '%s' "$DRAKKAR_WORKSPACE" > '\#(teardownFile.path(percentEncoded: false))'"#,
            copy: ["node_modules", ".env"]
        )
        #expect(saved)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "x")
        #expect(workspace.branch == "feature/x")
        #expect(workspace.folderName == "ws-1")
        let folder = workspace.path.deletingLastPathComponent()
        #expect(
            folder.deletingLastPathComponent().path(percentEncoded: false)
                == disk.workspacesRoot.path(percentEncoded: false)
        )
        #expect(folder.lastPathComponent.hasPrefix("repo-"))
        #expect(try String(contentsOf: setupFile, encoding: .utf8) == "ws-1 1")
        #expect(disk.exists(workspace.path.appending(path: "node_modules/pkg/index.js")))
        #expect(disk.exists(workspace.path.appending(path: ".env")))
        #expect(disk.exists(disk.workspacesRoot.appending(path: ".metadata_never_index")))
        let values = try disk.workspacesRoot.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)

        let review = disk.center.store(for: project)
        await review.beginDelete(workspace)
        let facts = try review.deleteDialog()
        #expect(facts.teardown != nil)
        #expect(facts.outcome == .ready)
        await review.runDelete(choice: facts.defaultChoice)
        #expect(!disk.exists(workspace.path))
        #expect(!disk.exists(teardownFile))
        await disk.app.trash.purgeWaiting()
        #expect(try String(contentsOf: teardownFile, encoding: .utf8) == "ws-1")
        #expect(try await disk.git("branch", "--list", "feature/x", in: repo).isEmpty)
    }

    // MARK: 5a. Setup from the repository's file

    @Test("Setup from .drakkar/workspace.json asks once per command; Skip is remembered across a relaunch")
    func repositorySetupApproval() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let marker = disk.base.appending(path: "ran.txt")
        let config = { (text: String) in
            #"{"setup": "echo \#(text) >> '\#(marker.path(percentEncoded: false))'"}"#
        }
        try disk.write(".drakkar/workspace.json", config("one"), in: repo)
        var project = await disk.open(repo)

        _ = try await disk.newWorkspace(in: project)
        let first = try #require(project.setupApproval)
        #expect(!disk.exists(marker))
        await project.approveSetup(hash: first.hash)
        #expect(try String(contentsOf: marker, encoding: .utf8) == "one\n")

        _ = try await disk.newWorkspace(in: project)
        #expect(project.setupApproval == nil)
        #expect(try String(contentsOf: marker, encoding: .utf8) == "one\none\n")

        try disk.write(".drakkar/workspace.json", config("two"), in: repo)
        _ = try await disk.newWorkspace(in: project)
        let changed = try #require(project.setupApproval)
        #expect(changed.hash != first.hash)
        project.skipSetup()
        #expect(project.workspaceSettings().isSkipped)

        await disk.relaunch()
        project = await disk.open(repo)
        #expect(project.workspaceSettings().isSkipped)
        #expect(!project.workspaceSettings().isApproved)
        #expect(try String(contentsOf: marker, encoding: .utf8) == "one\none\n")
    }

    @Test("A repository file with empty commands asks nothing and copies nothing")
    func emptyRepositoryFile() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try disk.write(".gitignore", ".env\n", in: repo)
        try await disk.commitAll("ignore", in: repo)
        try disk.write(".env", "KEY=1\n", in: repo)
        try disk.write(".drakkar/workspace.json", #"{"setup": "", "teardown": "  ", "copy": []}"#, in: repo)
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        #expect(project.setupApproval == nil)
        #expect(!disk.exists(workspace.path.appending(path: ".env")))
        let review = disk.center.store(for: project)
        await review.beginDelete(workspace)
        #expect(try review.deleteDialog().teardown == nil)
    }

    // MARK: 5. First push of ws-N

    @Test("A ws-N branch is renamed type/slug on its first push; names taken here or on origin are refused")
    func pushRenames() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let origin = disk.base.appending(path: "origin.git", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: origin, withIntermediateDirectories: true)
        try await disk.git("init", "--quiet", "--bare", "--initial-branch=main", in: origin)
        try await disk.git("remote", "add", "origin", origin.path(percentEncoded: false), in: repo)
        try await disk.git("push", "--quiet", "-u", "origin", "main", in: repo)
        try await disk.git("push", "--quiet", "origin", "main:feature/remote", in: repo)
        try await disk.git("branch", "feature/local", in: repo)
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        #expect(workspace.branch == "ws-1")
        try disk.write("login.txt", "login\n", in: workspace.path)
        try await disk.commitAll("login", in: workspace.path)

        let review = disk.center.store(for: project)
        let proposal = try #require(review.proposedBranchName(for: workspace))
        #expect(proposal.current == "ws-1")
        #expect(proposal.type == "feature")
        #expect(
            await review.checkBranchName("feature/local", for: workspace)
                == .takenLocally(suggestion: "feature/local-2")
        )
        #expect(
            await review.checkBranchName("feature/remote", for: workspace)
                == .takenOnOrigin(suggestion: "feature/remote-2")
        )

        #expect(await review.renameAndPush(workspace, type: "feature", name: "Вход в систему"))
        let name = "feature/vhod-v-sistemu"
        #expect(workspace.branch == name)
        #expect(try await disk.git("rev-parse", "--abbrev-ref", "HEAD", in: workspace.path) == name)
        #expect(
            try await disk.git("rev-parse", "--abbrev-ref", "\(name)@{upstream}", in: workspace.path)
                == "origin/\(name)"
        )
        #expect(try await disk.git("ls-remote", "--heads", "origin", name, in: repo).hasSuffix("refs/heads/\(name)"))
        #expect(try await disk.git("branch", "--list", "ws-1", in: repo).isEmpty)
    }

    // MARK: 6. Old in-repository workspaces

    @Test("An old .worktrees/ws-1 on worktree-ws-1 is listed and deletable; the next name skips it")
    func legacyWorkspace() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let old = repo.appending(path: ".worktrees/ws-1", directoryHint: .isDirectory)
        try await disk.git(
            "worktree",
            "add",
            "--quiet",
            "-b",
            "worktree-ws-1",
            old.path(percentEncoded: false),
            in: repo
        )
        try await disk.git("branch", "ws-3", in: repo)
        try FileManager.default.createDirectory(
            at: disk.workspacesRoot.appending(path: "links/ws-2", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        let project = await disk.open(repo)
        let legacy = try #require(project.workspaces.first)
        #expect(legacy.kind == .legacyWorkspace)
        #expect(legacy.folderName == "ws-1")
        #expect(project.uncommittedCount == 0)

        let next = try await disk.newWorkspace(in: project)
        #expect(next.folderName == "ws-4")

        let review = disk.center.store(for: project)
        await review.beginDelete(legacy)
        await review.runDelete(choice: try review.deleteDialog().defaultChoice)
        #expect(!disk.exists(old))
        await disk.app.trash.purgeWaiting()
        #expect(try await disk.git("branch", "--list", "worktree-ws-1", in: repo).isEmpty)
    }

    // MARK: 7. Missing folders

    @Test("A deleted workspace folder turns missing with its tabs; Forget drops only its own entry")
    func missingAndForget() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let gone = try await disk.newWorkspace(in: project)
        let kept = try await disk.newWorkspace(in: project)
        project.open(gone)
        let entriesBefore = disk.gitdirEntries(in: repo)
        #expect(entriesBefore.count == 2)

        try FileManager.default.removeItem(at: gone.path)
        await project.refreshGit()
        #expect(gone.availability == .missing)
        #expect(project.tabs(for: gone).count == 1)
        #expect(kept.availability == .present)

        project.forgetMissing(gone)
        #expect(project.tabs(for: gone).isEmpty)
        #expect(!project.workspaces.contains { $0 === gone })
        #expect(disk.gitdirEntries(in: repo).count == 1)
        await project.refreshGit()
        #expect(project.workspaces.map(\.folderName) == [kept.folderName])
        #expect(try await disk.listedWorktrees(in: repo).count == 2)
    }

    // MARK: Main checkout

    @Test("Claude copies in the main checkout stay out of its status, its Review and the ignored-files walk")
    func mainExcludesNested() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let head = try await disk.git("rev-parse", "HEAD", in: repo)
        let copy = try await disk.addClaudeCopy("agent-n1", base: head, in: repo)
        try disk.write("work.txt", "work\n", in: copy)
        try disk.write("mine.txt", "mine\n", in: repo)
        let project = await disk.open(repo)
        #expect(project.uncommittedCount == 1)

        let review = disk.center.store(for: project)
        review.review(project.main)
        _ = await eventuallyOnDisk { !review.isLoading && !review.files.isEmpty }
        #expect(review.files.map(\.path) == ["mine.txt"])

        try disk.write(".gitignore", ".claude/\n", in: repo)
        let files = SystemProjectFiles(runner: disk.runner)
        let ignored = try await files.ignoredFiles([".claude/"], in: repo, limit: 100)
        #expect(ignored.isEmpty)
    }
}
