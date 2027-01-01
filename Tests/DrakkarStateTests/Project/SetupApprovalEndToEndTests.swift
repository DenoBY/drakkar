import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// "Run this setup?" on real repositories: what an approval covers, when it is asked again and which
/// version of `.drakkar/workspace/` runs in a workspace.
@Suite("Setup approval end to end", .serialized)
@MainActor
struct SetupApprovalEndToEndTests {
    // MARK: - Unchanged and changed

    @Test("Approved once, the next workspace runs without asking; main's uncommitted script is what runs")
    func unchangedDoesNotAsk() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try configure(
            disk,
            setup: "sh .drakkar/workspace/setup.sh",
            scripts: ["setup.sh": "echo committed > ran.txt\n"]
        )
        try await disk.commitAll("setup", in: repo)
        try disk.write(".drakkar/workspace/setup.sh", "echo approved > ran.txt\n", in: repo)
        let project = await disk.open(repo)

        let first = try await disk.newWorkspace(in: project)
        let question = try #require(project.setups.approval)
        #expect(question.workspace == first.path)
        #expect(question.changedFiles.isEmpty)
        #expect(!disk.exists(first.path.appending(path: "ran.txt")))
        await project.setups.approveSetup(hash: question.hash)
        #expect(read("ran.txt", in: first.path) == "approved\n")

        let second = try await disk.newWorkspace(in: project)
        #expect(project.setups.approvals.isEmpty)
        #expect(read("ran.txt", in: second.path) == "approved\n")
        #expect(project.setups.status(at: second.path) == nil)
    }

    @Test("A changed command, script, added or removed file asks again and lists the files that changed")
    func everyChangeAsksAgain() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try configure(
            disk,
            setup: "sh .drakkar/workspace/setup.sh",
            scripts: ["setup.sh": "echo one > ran.txt\n", "keep.sh": "true\n"]
        )
        let project = await disk.open(repo)
        let first = try await disk.newWorkspace(in: project)
        await project.setups.approveSetup(hash: try #require(project.setups.approval).hash)
        #expect(read("ran.txt", in: first.path) == "one\n")

        try configure(disk, setup: "sh .drakkar/workspace/setup.sh # two", scripts: [:])
        try await expectQuestion(in: disk, project, changed: [], ran: "one\n")
        try configure(disk, setup: "sh .drakkar/workspace/setup.sh # two", teardown: "true", scripts: [:])
        try await expectQuestion(in: disk, project, changed: [], ran: "one\n")
        try disk.write(".drakkar/workspace/setup.sh", "echo two > ran.txt\n", in: repo)
        try await expectQuestion(in: disk, project, changed: [".drakkar/workspace/setup.sh"], ran: "two\n")
        try disk.write(".drakkar/workspace/lib/helper.sh", "echo helper\n", in: repo)
        try await expectQuestion(in: disk, project, changed: [".drakkar/workspace/lib/helper.sh"], ran: "two\n")
        try FileManager.default.removeItem(at: repo.appending(path: ".drakkar/workspace/keep.sh"))
        try await expectQuestion(in: disk, project, changed: [".drakkar/workspace/keep.sh"], ran: "two\n")
        // Back to a version approved before: it runs without asking.
        try FileManager.default.removeItem(at: repo.appending(path: ".drakkar/workspace/lib/helper.sh"))
        try disk.write(".drakkar/workspace/keep.sh", "true\n", in: repo)
        let approvedBefore = try await disk.newWorkspace(in: project)
        #expect(project.setups.approvals.isEmpty)
        #expect(read("ran.txt", in: approvedBefore.path) == "two\n")
        // A mode change alone leaves the content, so it is not a change.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: repo.appending(path: ".drakkar/workspace/setup.sh").path(percentEncoded: false)
        )
        let unchanged = try await disk.newWorkspace(in: project)
        #expect(project.setups.approvals.isEmpty)
        #expect(read("ran.txt", in: unchanged.path) == "two\n")
    }

    @Test("Several workspaces at once ask one question; Run runs the setup in each, a later one does not ask")
    func batchAsksOnce() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try configure(disk, setup: "sh .drakkar/workspace/setup.sh", scripts: ["setup.sh": "pwd > ran.txt\n"])
        let project = await disk.open(repo)
        let requests = Array(repeating: NewWorkspaceRequest(agent: .shell), count: 3)
        let results = await project.creations.createWorkspaces(requests)
        #expect(results.count == 3)
        await project.refreshGit()
        let made = project.workspaces.filter { !$0.isMain }
        #expect(made.count == 3)

        #expect(project.setups.approvals.count == 1)
        let question = try #require(project.setups.approval)
        #expect(question.workspaceCount == 3)
        let waiting = Set(question.waiting.map { PathKey.normalized($0.workspace) })
        #expect(waiting == Set(made.map { PathKey.normalized($0.path) }))
        await project.setups.approveSetup(hash: question.hash)
        #expect(project.setups.approvals.isEmpty)
        for workspace in made {
            #expect(read("ran.txt", in: workspace.path) != nil)
            #expect(project.tabState.tab(for: workspace) != nil)
        }

        let later = try await disk.newWorkspace(in: project)
        #expect(project.setups.approvals.isEmpty)
        #expect(read("ran.txt", in: later.path) != nil)
    }

    // MARK: - The approved version runs

    @Test("A file only the base branch has in .drakkar/workspace/ is not left in the workspace for the setup to find")
    func baseBranchExtraFileIsGone() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let setup = "[ -f .drakkar/workspace/extra.sh ] && sh .drakkar/workspace/extra.sh; echo approved > ran.txt\n"
        try configure(disk, setup: "sh .drakkar/workspace/setup.sh", scripts: ["setup.sh": setup])
        try await disk.commitAll("setup", in: repo)
        try await disk.git("checkout", "--quiet", "-b", "other", in: repo)
        try disk.write(".drakkar/workspace/extra.sh", "echo injected > injected.txt\n", in: repo)
        try await disk.commitAll("extra", in: repo)
        try await disk.git("checkout", "--quiet", "main", in: repo)
        let project = await disk.open(repo)

        let workspace = try await disk.newWorkspace(in: project, base: "other")
        await project.setups.approveSetup(hash: try #require(project.setups.approval).hash)
        #expect(read("ran.txt", in: workspace.path) == "approved\n")
        #expect(!disk.exists(workspace.path.appending(path: "injected.txt")))
        #expect(!disk.exists(workspace.path.appending(path: ".drakkar/workspace/extra.sh")))
    }

    @Test(
        "A script linked into .drakkar/workspace/ runs as main has it, not as the workspace's checkout has its target"
    )
    func linkedScriptRunsApprovedContent() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try configure(disk, setup: "sh .drakkar/workspace/setup.sh", scripts: [:])
        try disk.write("scripts/setup.sh", "echo committed > ran.txt\n", in: repo)
        try FileManager.default.createSymbolicLink(
            atPath: repo.appending(path: ".drakkar/workspace/setup.sh").path(percentEncoded: false),
            withDestinationPath: "../../scripts/setup.sh"
        )
        try await disk.commitAll("setup", in: repo)
        try disk.write("scripts/setup.sh", "echo approved > ran.txt\n", in: repo)
        let project = await disk.open(repo)

        #expect(project.settings.snapshot().repositoryCommands?.files.keys.sorted() == [".drakkar/workspace/setup.sh"])
        let workspace = try await disk.newWorkspace(in: project)
        await project.setups.approveSetup(hash: try #require(project.setups.approval).hash)
        #expect(read("ran.txt", in: workspace.path) == "approved\n")
    }

    @Test("A linked folder in .drakkar/workspace/ is covered: a script changed behind the link asks again")
    func linkedFolderIsCovered() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try configure(disk, setup: "sh .drakkar/workspace/lib/setup.sh", scripts: [:])
        try disk.write("lib/setup.sh", "echo one > ran.txt\n", in: repo)
        try FileManager.default.createSymbolicLink(
            atPath: repo.appending(path: ".drakkar/workspace/lib").path(percentEncoded: false),
            withDestinationPath: "../../lib"
        )
        // A link back up to the repository must neither loop nor take in the repository and its .git.
        try FileManager.default.createSymbolicLink(
            atPath: repo.appending(path: "lib/loop").path(percentEncoded: false),
            withDestinationPath: ".."
        )
        let project = await disk.open(repo)
        let files = try #require(project.settings.snapshot().repositoryCommands?.files)
        #expect(files.keys.sorted() == [".drakkar/workspace/lib/setup.sh"])

        let first = try await disk.newWorkspace(in: project)
        await project.setups.approveSetup(hash: try #require(project.setups.approval).hash)
        #expect(read("ran.txt", in: first.path) == "one\n")

        try disk.write("lib/setup.sh", "echo two > ran.txt\n", in: repo)
        let second = try await disk.newWorkspace(in: project)
        let question = try #require(project.setups.approval)
        #expect(question.changedFiles == [".drakkar/workspace/lib/setup.sh"])
        await project.setups.approveSetup(hash: question.hash)
        #expect(read("ran.txt", in: second.path) == "two\n")
    }

    @Test("A script changed in main while the question waits: Run asks about it, then that version runs")
    func changedWhileWaiting() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try configure(disk, setup: "sh .drakkar/workspace/setup.sh", scripts: ["setup.sh": "echo old > ran.txt\n"])
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        let first = try #require(project.setups.approval)

        try disk.write(".drakkar/workspace/setup.sh", "echo new > ran.txt\n", in: repo)
        await project.setups.approveSetup(hash: first.hash)
        let again = try #require(project.setups.approval)
        #expect(again.changedFiles == [".drakkar/workspace/setup.sh"])
        #expect(!disk.exists(workspace.path.appending(path: "ran.txt")))

        await project.setups.approveSetup(hash: again.hash)
        #expect(read("ran.txt", in: workspace.path) == "new\n")
        #expect(project.setups.status(at: workspace.path) == nil)
    }

    @Test("Run setup now after a skip brings the workspace main's new scripts before they run")
    func runSetupNowGetsNewScripts() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try configure(disk, setup: "sh .drakkar/workspace/setup.sh", scripts: ["setup.sh": "echo one > ran.txt\n"])
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        project.setups.skipSetup(hash: try #require(project.setups.approval).hash)
        #expect(
            project.setups.status(at: workspace.path)
                == .skipped(SkippedSetup(command: "sh .drakkar/workspace/setup.sh"))
        )

        try disk.write(".drakkar/workspace/helper.sh", "echo helped > helped.txt\n", in: repo)
        await project.settings.reload()
        try disk.write(
            ".drakkar/workspace/setup.sh",
            "sh .drakkar/workspace/helper.sh && echo two > ran.txt\n",
            in: repo
        )
        await project.setups.runSkippedSetup(in: workspace.path)
        // Skip approved nothing, so there is nothing to compare with.
        let question = try #require(project.setups.approval)
        #expect(question.changedFiles.isEmpty)
        #expect(
            question.commands.files.keys.sorted() == [".drakkar/workspace/helper.sh", ".drakkar/workspace/setup.sh"]
        )
        await project.setups.approveSetup(hash: question.hash)
        #expect(read("ran.txt", in: workspace.path) == "two\n")
        #expect(read("helped.txt", in: workspace.path) == "helped\n")
        #expect(project.setups.status(at: workspace.path) == nil)
    }

    @Test("The purge runs the approved teardown script, not the agent's rewrite; Delete keeps the rewrite")
    func teardownRunsApprovedScript() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let mark = disk.base.appending(path: "teardown.txt").path(percentEncoded: false)
        try configure(
            disk,
            setup: "true",
            teardown: "sh .drakkar/workspace/teardown.sh",
            scripts: ["teardown.sh": "echo approved > '\(mark)'\n"]
        )
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        await project.setups.approveSetup(hash: try #require(project.setups.approval).hash)
        try disk.write(".drakkar/workspace/teardown.sh", "echo agent > '\(mark)'\n", in: workspace.path)

        let review = disk.center.store(for: project)
        let delete = { (workspace: WorkspaceModel) in
            await review.finish.beginDelete(workspace)
            var choice = try review.deleteDialog().defaultChoice
            choice.confirmedLosingWork = true
            choice.confirmedBusy = true
            await review.finish.runDelete(choice: choice)
        }
        try await delete(workspace)
        #expect(!disk.exists(workspace.path))
        #expect(!FileManager.default.fileExists(atPath: mark))
        guard case .deleted(_, let detail, .byUser, _, let undo?) = review.notice else {
            Issue.record("expected the deletion with Undo, got \(String(describing: review.notice))")
            return
        }
        #expect(detail == ".drakkar/workspace/teardown.sh moved to .drakkar.kept/.")
        // The rewrite was moved aside and went to the trash with the folder: Undo brings it back.
        await review.finish.undoDelete(undo)
        #expect(read(".drakkar.kept/teardown.sh", in: workspace.path) == "echo agent > '\(mark)'\n")
        #expect(!FileManager.default.fileExists(atPath: mark))

        let key = PathKey.normalized(workspace.path)
        let restored = try #require(project.workspaces.first { PathKey.normalized($0.path) == key })
        try await delete(restored)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(try String(contentsOfFile: mark, encoding: .utf8) == "approved\n")
    }

    @Test("A file in .drakkar/workspace/ Drakkar cannot read stops the setup instead of being approved unseen")
    func unreadableFileStops() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try configure(
            disk,
            setup: "sh .drakkar/workspace/setup.sh",
            scripts: ["setup.sh": "echo ran > ran.txt\n", "tool": "x"]
        )
        let tool = repo.appending(path: ".drakkar/workspace/tool").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o111], ofItemAtPath: tool)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: tool) }
        let project = await disk.open(repo)

        let workspace = try await disk.newWorkspace(in: project)
        #expect(project.setups.approvals.isEmpty)
        guard case .failed(let failure) = project.setups.status(at: workspace.path) else {
            Issue.record("expected Setup failed")
            return
        }
        #expect(failure.code == nil)
        #expect(failure.output.contains(".drakkar/workspace/tool"))
        #expect(!disk.exists(workspace.path.appending(path: "ran.txt")))
    }

    // MARK: - Commands the user did not type

    @Test("Commands claude saved ask Run this setup? as claude's; Allow runs them, the next workspace does not ask")
    func agentCommandsAsk() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try disk.write(".drakkar/workspace/setup.sh", "echo agent > ran.txt\n", in: repo)
        let project = await disk.open(repo)
        project.updatePreferences { entry in
            entry.ask([.setup: "sh .drakkar/workspace/setup.sh"])
        }

        let first = try await disk.newWorkspace(in: project)
        let question = try #require(project.setups.approval)
        #expect(question.origin == .agent(.claude))
        #expect(!disk.exists(first.path.appending(path: "ran.txt")))
        #expect(await project.settings.answerAllow(try #require(project.settings.snapshot().asked)))
        #expect(project.setups.approvals.isEmpty)
        #expect(read("ran.txt", in: first.path) == "agent\n")

        let second = try await disk.newWorkspace(in: project)
        #expect(project.setups.approvals.isEmpty)
        #expect(read("ran.txt", in: second.path) == "agent\n")
    }

    @Test("A setup claude asks to change goes on running in new workspaces; after Allow the new one runs")
    func agentChangeLeavesSetupRunning() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        project.updatePreferences { entry in
            entry.setupCommand = "echo mine > ran.txt"
            entry.ask([.setup: "echo agent > ran.txt"])
        }
        let first = try await disk.newWorkspace(in: project)
        #expect(project.setups.approvals.isEmpty && read("ran.txt", in: first.path) == "mine\n")

        #expect(await project.settings.answerAllow(try #require(project.settings.snapshot().asked)))
        let second = try await disk.newWorkspace(in: project)
        #expect(project.setups.approvals.isEmpty && read("ran.txt", in: second.path) == "agent\n")
    }

    @Test("Done that edits only the teardown: claude's setup still asks Run this setup?, with its whole request")
    func editedTeardownLeavesSetupAsking() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try disk.write(".drakkar/workspace/setup.sh", "echo agent > ran.txt\n", in: repo)
        let project = await disk.open(repo)
        project.updatePreferences { entry in
            entry.ask([.setup: "sh .drakkar/workspace/setup.sh", .teardown: "echo agent"])
        }
        #expect(project.settings.saveWorkspaceSettings(setup: nil, teardown: "echo bye", copy: []))
        #expect(project.settings.snapshot().teardown == "echo bye")

        let workspace = try await disk.newWorkspace(in: project)
        let question = try #require(project.setups.approval)
        #expect(question.origin == .agent(.claude))
        #expect(
            question.commands.setup == "sh .drakkar/workspace/setup.sh" && question.commands.teardown == "echo agent"
        )
        #expect(!disk.exists(workspace.path.appending(path: "ran.txt")))
        await project.setups.approveSetup(hash: question.hash)
        #expect(read("ran.txt", in: workspace.path) == "agent\n")
        #expect(project.settings.snapshot().asked == nil && project.settings.snapshot().teardown == "echo agent")
    }

    @Test("Done that edits only the teardown of an allowed pair: the next workspace runs the setup without asking")
    func editedTeardownOfAllowedPairRuns() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try disk.write(".drakkar/workspace/setup.sh", "echo agent > ran.txt\n", in: repo)
        let project = try await allowedSetup(in: disk)
        #expect(
            project.settings.saveWorkspaceSettings(
                setup: "sh .drakkar/workspace/setup.sh",
                teardown: "echo bye",
                copy: []
            )
        )

        let workspace = try await disk.newWorkspace(in: project)
        #expect(project.setups.approvals.isEmpty)
        #expect(read("ran.txt", in: workspace.path) == "agent\n")
    }

    @Test("Done that edits the teardown after a script changed: Run this setup? asks, as allowed on this Mac")
    func editedTeardownAfterScriptChangeAsks() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try disk.write(".drakkar/workspace/setup.sh", "echo agent > ran.txt\n", in: repo)
        let project = try await allowedSetup(in: disk)
        let shown = project.settings.snapshot()
        try disk.write(".drakkar/workspace/setup.sh", "echo changed > ran.txt\n", in: repo)
        #expect(
            project.settings.saveWorkspaceSettings(
                setup: "sh .drakkar/workspace/setup.sh",
                teardown: "echo bye",
                copy: [],
                shown: shown
            )
        )

        let workspace = try await disk.newWorkspace(in: project)
        let question = try #require(project.setups.approval)
        #expect(question.origin == .thisMac)
        #expect(question.changedFiles == [".drakkar/workspace/setup.sh"])
        #expect(question.commands.teardown == "echo bye")
        #expect(!disk.exists(workspace.path.appending(path: "ran.txt")))
        await project.setups.approveSetup(hash: question.hash)
        #expect(read("ran.txt", in: workspace.path) == "changed\n")
    }

    @Test("Commands allowed on this Mac whose script changed ask Run this setup? as allowed on this Mac")
    func allowedCommandsAskAfterScriptChange() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try disk.write(".drakkar/workspace/setup.sh", "echo agent > ran.txt\n", in: repo)
        let project = try await allowedSetup(in: disk)
        try disk.write(".drakkar/workspace/setup.sh", "echo changed > ran.txt\n", in: repo)

        let workspace = try await disk.newWorkspace(in: project)
        let question = try #require(project.setups.approval)
        #expect(question.origin == .thisMac)
        #expect(question.changedFiles == [".drakkar/workspace/setup.sh"])
        #expect(!disk.exists(workspace.path.appending(path: "ran.txt")))
    }

    @Test("Moved to this Mac unapproved, the commands wait as moved from the file")
    func movedUnapprovedWait() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try configure(disk, setup: "sh .drakkar/workspace/setup.sh", scripts: ["setup.sh": "echo one > ran.txt\n"])
        let project = await disk.open(repo)
        #expect(await project.settings.moveWorkspaceSettingsToThisMac())
        #expect(!disk.exists(repo.appending(path: WorkspaceConfig.relativePath)))

        let workspace = try await disk.newWorkspace(in: project)
        let question = try #require(project.setups.approval)
        #expect(question.origin == .projectFile)
        #expect(!disk.exists(workspace.path.appending(path: "ran.txt")))
    }

    @Test("Moved to this Mac approved, the commands run; a script changed after the move asks again")
    func movedApprovedRun() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try configure(disk, setup: "sh .drakkar/workspace/setup.sh", scripts: ["setup.sh": "echo one > ran.txt\n"])
        let project = await disk.open(repo)
        let first = try await disk.newWorkspace(in: project)
        await project.setups.approveSetup(hash: try #require(project.setups.approval).hash)
        #expect(read("ran.txt", in: first.path) == "one\n")

        #expect(await project.settings.moveWorkspaceSettingsToThisMac())
        let second = try await disk.newWorkspace(in: project)
        #expect(project.setups.approvals.isEmpty)
        #expect(read("ran.txt", in: second.path) == "one\n")

        try disk.write(".drakkar/workspace/setup.sh", "echo two > ran.txt\n", in: repo)
        try await expectQuestion(in: disk, project, changed: [".drakkar/workspace/setup.sh"], ran: "two\n")
    }

    // MARK: - Helpers

    /// Opens the repository with `sh .drakkar/workspace/setup.sh` saved by claude and allowed on the sheet.
    private func allowedSetup(in disk: DiskWorkspaces) async throws -> ProjectStore {
        let project = await disk.open(disk.repo())
        project.updatePreferences { $0.ask([.setup: "sh .drakkar/workspace/setup.sh"]) }
        #expect(await project.settings.answerAllow(try #require(project.settings.snapshot().asked)))
        return project
    }

    // MARK: - A folder of several repositories

    /// `ivroshe` without git holding `api`, `web` and `docs`: api and web set up from their own
    /// `.drakkar/workspace/workspace.json`, docs with none; opened.
    private func folder() async throws -> (disk: DiskWorkspaces, root: ProjectStore) {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web", "ivroshe/docs"])
        try configure(disk, "api", setup: "echo api >> ran.txt", teardown: "true")
        try configure(disk, "web", setup: "echo web >> ran.txt")
        let root = await disk.open(disk.repo("ivroshe"))
        return (disk, root)
    }

    private func configure(_ disk: DiskWorkspaces, _ project: String, setup: String, teardown: String? = nil) throws {
        let data = try JSONEncoder().encode(WorkspaceConfig(setup: setup, teardown: teardown))
        let text = try #require(String(bytes: data, encoding: .utf8))
        try disk.write(".drakkar/workspace/workspace.json", text, in: disk.repo("ivroshe/\(project)"))
    }

    /// Makes the workspace `name` of every project of the folder; returns its row.
    private func groupWorkspace(
        _ name: String,
        in disk: DiskWorkspaces,
        _ root: ProjectStore
    ) async throws -> WorkspaceModel {
        let projects = ["api", "web", "docs"].map { GroupProject(projectRoot: disk.repo("ivroshe/\($0)")) }
        await root.creations.newWorkspace(
            NewWorkspaceRequest(branchType: "feature", branchName: name, agent: .shell, projects: projects)
        )
        #expect(root.creations.error == nil)
        return try #require(root.workspaces.first { $0.branch == "feature/\(name)" })
    }

    /// The setup runs noted in the worktree of `project` of `model`.
    private func ran(_ name: String, in model: WorkspaceModel, of root: ProjectStore) throws -> String? {
        let group = try #require(root.groups.workspaceGroup(of: model))
        let project = try #require(root.repository.projects.first { $0.name == name })
        return read("ran.txt", in: try #require(group.member(of: project.path)).worktree)
    }

    @Test(
        "A folder's new workspace asks once for every project's file; Run runs each in order, then the agent; the next does not ask"
    )
    func groupAsksOnce() async throws {
        let (disk, root) = try await folder()
        let model = try await groupWorkspace("login", in: disk, root)
        let question = try #require(root.setups.groupApproval)
        #expect(question.workspace == model.path)
        #expect(question.projects.map(\.name) == ["api", "web"])
        #expect(question.projects.map(\.commands.setup) == ["echo api >> ran.txt", "echo web >> ran.txt"])
        #expect(question.projects.map(\.origin) == [.repository, .repository])
        #expect(root.setups.group(at: model.path)?.phase == .waitingForApproval)
        #expect(root.creations.agentStage(of: model) == .waitingForSetupApproval)
        #expect(root.isPreparing(model))
        #expect(root.tabs(for: model).isEmpty)
        #expect(try ran("api", in: model, of: root) == nil)

        await root.setups.approveGroupSetup(try #require(root.setups.groupApproval))
        #expect(root.setups.groupApprovals.isEmpty)
        #expect(try ran("api", in: model, of: root) == "api\n")
        #expect(try ran("web", in: model, of: root) == "web\n")
        #expect(root.setups.group(at: model.path) == nil)
        #expect(root.tabs(for: model).count == 1)
        // Allowed in each project's own data.
        for name in ["api", "web"] {
            let store = try #require(root.members.first { $0.project.name == name })
            #expect(store.settings.snapshot().isApproved)
        }

        let next = try await groupWorkspace("signup", in: disk, root)
        #expect(root.setups.groupApproval == nil)
        #expect(try ran("api", in: next, of: root) == "api\n")
        #expect(root.tabs(for: next).count == 1)
    }

    @Test(
        "Skip runs none of the projects asked about, an allowed one still runs; the next workspace skips without asking"
    )
    func groupSkip() async throws {
        let (disk, root) = try await folder()
        let docs = try #require(root.members.first { $0.project.name == "docs" })
        docs.updatePreferences { $0.setupCommand = "echo docs >> ran.txt" }
        let model = try await groupWorkspace("login", in: disk, root)
        #expect(try #require(root.setups.groupApproval).projects.map(\.name) == ["api", "web"])

        await root.setups.skipGroupSetup(try #require(root.setups.groupApproval))
        #expect(root.setups.groupApprovals.isEmpty)
        #expect(try ran("api", in: model, of: root) == nil)
        #expect(try ran("web", in: model, of: root) == nil)
        #expect(try ran("docs", in: model, of: root) == "docs\n")
        #expect(root.tabs(for: model).count == 1)

        let next = try await groupWorkspace("signup", in: disk, root)
        #expect(root.setups.groupApproval == nil)
        #expect(try ran("api", in: next, of: root) == nil)
        #expect(try ran("docs", in: next, of: root) == "docs\n")
    }

    @Test("Run on a folder's question that changed since it was shown approves nothing; the question waits to be shown")
    func groupAnswerToChangedQuestion() async throws {
        let (disk, root) = try await folder()
        let model = try await groupWorkspace("login", in: disk, root)
        let current = try #require(root.setups.groupApproval)
        var shown = current
        shown.projects.removeLast()

        await root.setups.approveGroupSetup(shown)
        #expect(root.setups.groupApproval == current)
        #expect(try ran("api", in: model, of: root) == nil)
        for name in ["api", "web"] {
            let store = try #require(root.members.first { $0.project.name == name })
            #expect(!store.settings.snapshot().isApproved)
        }

        await root.setups.approveGroupSetup(current)
        #expect(root.setups.groupApprovals.isEmpty)
        #expect(try ran("api", in: model, of: root) == "api\n")
    }

    @Test("Two workspaces waiting on the same commands: Run on the first runs the second too, without asking it")
    func groupAnswerSettlesOthers() async throws {
        let (disk, root) = try await folder()
        let first = try await groupWorkspace("login", in: disk, root)
        let second = try await groupWorkspace("signup", in: disk, root)
        #expect(root.setups.groupApprovals.map(\.workspace) == [first.path, second.path])

        await root.setups.approveGroupSetup(try #require(root.setups.groupApprovals.first))
        #expect(root.setups.groupApprovals.isEmpty)
        #expect(try ran("web", in: second, of: root) == "web\n")
        #expect(root.tabs(for: second).count == 1)
    }

    @Test(
        "A project's scripts changed after its setup was picked: the folder asks, not the project's store; Run runs it, then the agent"
    )
    func groupAsksWhenScriptsChange() async throws {
        let (disk, root) = try await folder()
        let model = try await groupWorkspace("login", in: disk, root)
        await root.setups.approveGroupSetup(try #require(root.setups.groupApproval))
        #expect(root.tabs(for: model).count == 1)
        let group = try #require(root.groups.workspaceGroup(of: model))
        let targets = await root.setups.groupSetupTargets(of: group)
        #expect(targets.map(\.name) == ["api", "web"])
        // A script of api's .drakkar/workspace/ changes once its setup was picked: the approval no longer holds.
        try disk.write(".drakkar/workspace/seed.sh", "echo seed\n", in: disk.repo("ivroshe/api"))

        let runs = await root.setups.runGroupSetup(
            at: model.path,
            projects: targets,
            waiter: .agent(.shell, runs: false)
        )?
        .value
        #expect(runs?.map { $0.run?.result } == [.notApproved, .succeeded])
        let api = try #require(root.members.first { $0.project.name == "api" })
        #expect(api.setups.approvals.isEmpty)
        let question = try #require(root.setups.groupApproval)
        #expect(question.projects.map(\.name) == ["api"])
        #expect(question.runs == ["api"])
        #expect(!question.agentRuns)
        #expect(root.setups.group(at: model.path)?.phase == .waitingForApproval)
        #expect(try ran("web", in: model, of: root) == "web\nweb\n")
        // The agent waits for the answer.
        #expect(root.tabs(for: model).count == 1)

        await root.setups.approveGroupSetup(try #require(root.setups.groupApproval))
        #expect(root.setups.groupApprovals.isEmpty)
        #expect(try ran("api", in: model, of: root) == "api\napi\n")
        #expect(try ran("web", in: model, of: root) == "web\nweb\n")
        #expect(root.setups.group(at: model.path) == nil)
        #expect(root.tabs(for: model).count == 2)
    }

    /// Writes `.drakkar/workspace/workspace.json` with the commands and the scripts next to it in the main checkout.
    private func configure(
        _ disk: DiskWorkspaces,
        setup: String,
        teardown: String? = nil,
        scripts: [String: String]
    ) throws {
        let config = WorkspaceConfig(setup: setup, teardown: teardown)
        let data = try JSONEncoder().encode(config)
        try disk.write(
            ".drakkar/workspace/workspace.json",
            try #require(String(bytes: data, encoding: .utf8)),
            in: disk.repo()
        )
        for (name, text) in scripts {
            try disk.write(".drakkar/workspace/\(name)", text, in: disk.repo())
        }
    }

    /// Makes a workspace, expects "Run this setup?" listing `changed`, approves it and expects `ran.txt`.
    private func expectQuestion(
        in disk: DiskWorkspaces,
        _ project: ProjectStore,
        changed: [String],
        ran: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let workspace = try await disk.newWorkspace(in: project)
        let question = try #require(project.setups.approval, sourceLocation: sourceLocation)
        #expect(question.changedFiles == changed, sourceLocation: sourceLocation)
        #expect(!disk.exists(workspace.path.appending(path: "ran.txt")), sourceLocation: sourceLocation)
        await project.setups.approveSetup(hash: question.hash)
        #expect(project.setups.approvals.isEmpty, sourceLocation: sourceLocation)
        #expect(read("ran.txt", in: workspace.path) == ran, sourceLocation: sourceLocation)
    }

    private func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }
}
