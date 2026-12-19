import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The exact answers of `create_workspaces` to the agents of this Mac: the refusals of the call and of each name, a
/// child that waits for "Run this setup?", the lines on uncommitted changes and on a project never set up, a repeated
/// call with each child's status now, a child failed after its add, a failed call tried again, a setup stopped while it
/// ran, `@main`, and a workspace of several repositories.
@Suite("Create workspaces answers", .serialized, .hangGuard)
@MainActor
struct CreateWorkspacesPinTests {
    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let tools: DrakkarTools
        /// The workspace `login-redirect` the agent works in, `nil` in a folder of several repositories.
        let parent: WorkspaceModel?
        /// The pane of the agent in ``parent``, or in the main checkout.
        let agent: String

        func create(_ tasks: [JSONValue], agent: String? = nil) async -> MCPToolResult {
            await call(["tasks": .array(tasks)], agent: agent)
        }

        func call(_ arguments: [String: JSONValue], agent: String? = nil) async -> MCPToolResult {
            await tools.call(tool: DrakkarMCPTools.createWorkspaces, arguments: arguments, agentID: agent ?? self.agent)
        }

        /// Waits until no workspace is being created.
        func created() async {
            #expect(await eventually { project.creations.pending.isEmpty })
            await project.refreshGit()
        }

        func workspace(_ name: String) throws -> WorkspaceModel {
            try #require(project.workspaces.first { project.toolName(of: $0) == name })
        }

        /// The folder of the child at `index` of the answer `result`.
        func workspacePath(of result: MCPToolResult, at index: Int) throws -> URL {
            let line = result.text.split(separator: "\n").first.map(String.init) ?? ""
            let entries = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
            let path = try #require(entries.arrayValue?[index]["path"]?.stringValue, "\(result.text)")
            return URL(filePath: path, directoryHint: .isDirectory)
        }
    }

    /// The parent `login-redirect` with one commit and a shell tab whose pane is the agent.
    private func fixture(prepare: (DiskWorkspaces, ProjectStore) async throws -> Void = { _, _ in }) async throws
        -> Fixture
    {
        let disk = try await DiskWorkspaces(gitThroughHost: true, hostPreferences: true, hostRunLog: true)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        try await prepare(disk, project)
        let parent = try await disk.newWorkspace(in: project, type: "feature", name: "login-redirect")
        try disk.write("redirect.txt", "parent work\n", in: parent.path)
        try await disk.commitAll("parent work", in: parent.path)
        let pane = try #require(project.addTab(in: parent.path, kind: .shell, start: nil).orderedPanes.first)
        return Fixture(
            disk: disk,
            project: project,
            tools: DrakkarTools(app: disk.app),
            parent: parent,
            agent: pane.agentID
        )
    }

    /// The folder `ivroshe` of `api` and `web`, with the agent in its main checkout.
    private func folderFixture() async throws -> Fixture {
        let disk = try await DiskWorkspaces(
            repositories: ["ivroshe/api", "ivroshe/web"],
            gitThroughHost: true,
            hostPreferences: true,
            hostRunLog: true
        )
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo("ivroshe"))
        let pane = try #require(project.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first)
        return Fixture(
            disk: disk,
            project: project,
            tools: DrakkarTools(app: disk.app),
            parent: nil,
            agent: pane.agentID
        )
    }

    private static func task(_ name: String, type: String = "feature", base: String? = nil) -> JSONValue {
        var task: [String: JSONValue] = ["task": .string("Do \(name)"), "name": .string(name), "type": .string(type)]
        if let base { task["base"] = .string(base) }
        return .object(task)
    }

    /// Has the project's new workspaces run a setup that ends only once the file `release` exists.
    private static func holdSetup(of store: ProjectStore, until release: URL) {
        store.updatePreferences { entry in
            entry.setupCommand = "until [ -e '\(release.path(percentEncoded: false))' ]; do sleep 0.05; done"
            entry.workspaceSetupAnswered = true
        }
    }

    private static func release(_ file: URL) throws {
        try Data().write(to: file)
    }

    /// Marks the project set up without a setup: no line about it follows.
    private static func setUp(_ store: ProjectStore) {
        store.updatePreferences { $0.workspaceSetupAnswered = true }
    }

    /// Expects exactly the error `text`.
    private func refusal(_ result: MCPToolResult, _ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(result.isError, "\(result.text)", sourceLocation: sourceLocation)
        #expect(result.text == text, sourceLocation: sourceLocation)
    }

    /// Expects exactly `text`, and no error.
    private func pin(_ result: MCPToolResult, _ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!result.isError, "\(result.text)", sourceLocation: sourceLocation)
        #expect(result.text == text, sourceLocation: sourceLocation)
    }

    /// `text` with what a child made a moment ago says by the time the answer is written as `…`: its files may still
    /// be copied or its row already there.
    private static func racing(_ text: String) -> String {
        text.replacing(#""status":"setting_up""#, with: #""status":"…""#)
            .replacing(#""status":"created""#, with: #""status":"…""#)
            .replacing("\n" + inProgress, with: "")
    }

    /// `text` with the seconds of a Undo left as `…`.
    private static func undoLeft(_ text: String) -> String {
        text.replacing(/for [0-9]+ more seconds?/, with: "for … more seconds")
    }

    /// The object of a child made in `path`.
    private static func made(_ name: String, branch: String, path: URL, status: String) -> String {
        let path = BacklogToolAnswers.text(of: .string(WorkspaceEnvironment.path(of: path)))
        return #"{"branch":"\#(branch)","path":\#(path),"status":"\#(status)","workspace":"\#(name)"}"#
    }

    private static func failed(_ error: String) -> String {
        #"{"error":\#(BacklogToolAnswers.text(of: .string(error))),"status":"failed"}"#
    }

    private static let inProgress =
        "setting_up: the worktree exists and its files are copied or its setup runs; its agent starts when that "
        + "ends. waiting_for_setup_approval: the user is asked to approve the setup first. "
        + "workspace_status tells how each one gets on."

    private static let reports =
        "Their agents' final reports come to you by themselves after you end your turn; you need not poll "
        + "workspace_status for them."

    // MARK: - The call

    @Test("Creation turned off, arguments that do not read and backlog tasks that cannot go in progress are refused")
    func callRefusals() async throws {
        let fixture = try await fixture()
        refusal(
            await fixture.call(["tasks": [["name": "x"]]]),
            "tasks[0].task is required: the instructions for the new agent."
        )
        refusal(await fixture.call([:]), "`tasks` must be an array with one object per task.")
        refusal(
            await fixture.create([["task": "x", "name": "form", "type": "feature", "projects": ["repo"]]]),
            "tasks[0].projects is only for a project of several repositories; this is one repository."
        )

        let added = await fixture.tools.call(
            tool: BacklogMCPTools.backlogAdd,
            arguments: ["title": "Login form", "label": "feature"],
            agentID: fixture.agent
        )
        #expect(!added.isError, "\(added.text)")
        let forTask = { (name: String, number: Int) -> JSONValue in
            [
                "task": .string("Do \(name)"), "name": .string(name), "type": "feature",
                "backlog_task": .number(Double(number)),
            ]
        }
        refusal(
            await fixture.create([forTask("form", 7)]),
            "The backlog has no task #7; backlog_list shows the tasks."
        )
        refusal(
            await fixture.create([forTask("form", 1), forTask("form-two", 1)]),
            "Task #1 is named by two tasks; give it to one."
        )
        Self.setUp(fixture.project)
        let first = await fixture.create([forTask("form", 1)])
        #expect(!first.isError, "\(first.text)")
        await fixture.created()
        refusal(
            await fixture.create([forTask("form-again", 1)]),
            "The task is in progress in workspace ws-2 (branch feature/form): it leaves In progress only when that "
                + "workspace is merged into main (Done) or deleted (Todo)."
        )

        var settings = fixture.disk.app.settings
        settings.agentsCanCreateWorkspaces = false
        await fixture.disk.app.saveSettings(settings)
        refusal(await fixture.create([Self.task("sidebar")]), "Creating workspaces is turned off in Drakkar Settings.")
    }

    @Test("Each name a workspace, a creation, a branch, the trash, Drakkar or the call itself holds is refused")
    func takenNames() async throws {
        let release = FileManager.default.temporaryDirectory.appending(path: "release-\(UUID().uuidString)")
        defer { try? Self.release(release) }
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        try await disk.git("branch", "fix/token-refresh", in: disk.repo())
        let blocks = try await disk.newWorkspace(in: project, type: "feature", name: "blocks")
        let review = disk.center.store(for: project)
        await review.beginDelete(blocks)
        await review.runDelete(choice: try review.deleteDialog().defaultChoice)
        Self.holdSetup(of: project, until: release)
        let users = Task {
            await project.createWorkspace(NewWorkspaceRequest(branchType: "feature", branchName: "cart", agent: .shell))
        }
        #expect(await eventually { project.creations.reservedBranches.contains("feature/cart") })

        let result = await fixture.create([
            Self.task("login-redirect", type: "fix"), Self.task("cart"), Self.task("token-refresh", type: "fix"),
            Self.task("blocks"), Self.task("main"), Self.task("ws-7"), Self.task("twice"),
            Self.task("twice", type: "fix"),
        ])
        let errors = [
            "A workspace named login-redirect already exists in repo, and Drakkar's tools tell workspaces apart by name. "
                + "Pick another name.",
            "Branch feature/cart already exists in repo. Pick another name.",
            "Branch fix/token-refresh already exists in repo. Pick another name.",
            "Branch feature/blocks in repo belongs to workspace blocks, deleted moments ago and kept in the trash for "
                + "the user's Undo for … more seconds; create blocks again after that, or pick another name. Leave "
                + "the branch to Drakkar: deleting it yourself would take away the user's Undo.",
            "main is the main checkout's name in Drakkar's tools. Pick another name.",
            "ws-7 is the kind of name Drakkar gives a workspace made without one. Pick a name that says what the task "
                + "is.",
        ]
        let made = try #require(
            try? JSONDecoder().decode(JSONValue.self, from: Data(result.text.split(separator: "\n")[0].utf8))
        )
        let twice = try #require(made.arrayValue?[6])
        #expect(twice["status"] == "setting_up", "\(result.text)")
        let path = try #require(twice["path"]?.stringValue)
        pin(
            MCPToolResult(text: Self.undoLeft(result.text), isError: result.isError),
            "["
                + (errors.map(Self.failed)
                + [
                    Self.made("twice", branch: "feature/twice", path: URL(filePath: path), status: "setting_up"),
                    Self.failed("twice is asked for twice in this call; each workspace needs its own name."),
                ]).joined(separator: ",") + "]\n" + Self.inProgress + "\n" + Self.reports
        )
        try Self.release(release)
        _ = await users.value
        await fixture.created()
    }

    @Test("A call whose every name is taken is an error and makes nothing")
    func nothingMade() async throws {
        let fixture = try await fixture()
        refusal(
            await fixture.create([Self.task("main"), Self.task("ws-2")]),
            "[" + Self.failed("main is the main checkout's name in Drakkar's tools. Pick another name.") + ","
                + Self.failed(
                    "ws-2 is the kind of name Drakkar gives a workspace made without one. Pick a name that says what "
                        + "the task is."
                ) + "]"
        )
    }

    // MARK: - Lines

    @Test("A child whose setup waits for Run this setup? says so")
    func waitsForApproval() async throws {
        let fixture = try await fixture { disk, _ in
            try disk.write(".drakkar/workspace/workspace.json", #"{"setup":"echo ready"}"#, in: disk.repo())
            _ = try await disk.commitAll("Workspace settings", in: disk.repo())
        }
        await fixture.project.settings.reload()
        let result = await fixture.create([Self.task("form")])
        let made = try fixture.workspacePath(of: result, at: 0)
        pin(
            result,
            "[" + Self.made("form", branch: "feature/form", path: made, status: "waiting_for_setup_approval") + "]\n"
                + Self.inProgress + "\n" + Self.reports
        )
    }

    @Test("Uncommitted changes of the parent add a line naming them and the commit the children start from")
    func leftBehind() async throws {
        let release = FileManager.default.temporaryDirectory.appending(path: "release-\(UUID().uuidString)")
        defer { try? Self.release(release) }
        let fixture = try await fixture()
        Self.holdSetup(of: fixture.project, until: release)
        let parent = try #require(fixture.parent)
        try fixture.disk.write("a.txt", "a\n", in: parent.path)
        try fixture.disk.write("redirect.txt", "changed\n", in: parent.path)
        let head = try await fixture.disk.git("rev-parse", "--short=7", "HEAD", in: parent.path)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let result = await fixture.create([Self.task("form")])
        let made = try fixture.workspacePath(of: result, at: 0)
        pin(
            result,
            "[" + Self.made("form", branch: "feature/form", path: made, status: "setting_up") + "]\n" + Self.inProgress
                + "\n" + Self.reports + "\nlogin-redirect had uncommitted changes in 2 files (redirect.txt, a.txt); "
                + "new workspaces start from commit \(head) and don't include them."
        )
        try Self.release(release)
        await fixture.created()
    }

    @Test("A project never set up adds a line on what its children miss and notices it once")
    func notSetUp() async throws {
        let fixture = try await fixture { disk, _ in
            try disk.write(".gitignore", "vendor/\n", in: disk.repo())
            try disk.write("vendor/lib.php", "<?php\n", in: disk.repo())
        }
        let app = fixture.disk.app
        let line =
            "Workspaces of repo aren't set up: they get only the branch and synced files; not copied: vendor (6 bytes). "
            + "The user sets them up in Drakkar's Workspace settings, or asks you to with save_workspace_settings."
        let first = await fixture.create([Self.task("form")])
        let made = try fixture.workspacePath(of: first, at: 0)
        pin(
            MCPToolResult(text: Self.racing(first.text), isError: first.isError),
            "[" + Self.made("form", branch: "feature/form", path: made, status: "…") + "]\n" + Self.reports + "\n"
                + line
        )
        let notice = try #require(app.workspaceNotices.first)
        #expect(app.workspaceNotices.count == 1)
        #expect(notice.title == "Workspaces of repo aren’t set up")
        #expect(notice.detail == "form was made without setup.")
        guard case .notSetUp(let notCopied) = notice.kind else {
            Issue.record("expected the not set up notice")
            return
        }
        #expect(notCopied.map(\.name) == ["vendor"])
        await fixture.created()

        app.dismissWorkspaceNotice(id: notice.id)
        let again = await fixture.create([Self.task("form")])
        pin(
            again,
            "[" + Self.made("form", branch: "feature/form", path: made, status: "created") + "]\n" + Self.reports + "\n"
                + line
        )
        #expect(app.workspaceNotices.isEmpty)
    }

    // MARK: - Repeats

    @Test("The same call again gets its children with their status now: created, or removed once deleted")
    func repeated() async throws {
        let release = FileManager.default.temporaryDirectory.appending(path: "release-\(UUID().uuidString)")
        defer { try? Self.release(release) }
        let fixture = try await fixture()
        Self.holdSetup(of: fixture.project, until: release)
        let tasks = [Self.task("form"), Self.task("cart", type: "fix")]
        let first = await fixture.create(tasks)
        let form = try fixture.workspacePath(of: first, at: 0)
        let cart = try fixture.workspacePath(of: first, at: 1)
        let entries = { (formStatus: String, cartStatus: String) in
            "[" + Self.made("form", branch: "feature/form", path: form, status: formStatus) + ","
                + Self.made("cart", branch: "fix/cart", path: cart, status: cartStatus) + "]"
        }
        pin(first, entries("setting_up", "setting_up") + "\n" + Self.inProgress + "\n" + Self.reports)
        pin(
            await fixture.create(tasks),
            entries("setting_up", "setting_up") + "\n" + Self.inProgress + "\n" + Self.reports
        )

        try Self.release(release)
        await fixture.created()
        let review = fixture.disk.center.store(for: fixture.project)
        await review.beginDelete(try fixture.workspace("cart"))
        await review.runDelete(choice: try review.deleteDialog().defaultChoice)
        await fixture.project.refreshGit()
        pin(await fixture.create(tasks), entries("created", "removed") + "\n" + Self.reports)
    }

    @Test("A child whose creation failed after its worktree was added is failed with why on the repeat, not removed")
    func failedAfterTheAdd() async throws {
        let release = FileManager.default.temporaryDirectory.appending(path: "release-\(UUID().uuidString)")
        defer { try? Self.release(release) }
        let fixture = try await fixture()
        Self.holdSetup(of: fixture.project, until: release)
        let failure = WorktreeError.fileOperationFailed(path: "drakkar.json", reason: "the disk went away")
        fixture.disk.removals.nextCreationFails.withLock { $0 = failure }
        let tasks = [Self.task("form")]
        let first = await fixture.create(tasks)
        let made = try fixture.workspacePath(of: first, at: 0)
        pin(
            first,
            "[" + Self.made("form", branch: "feature/form", path: made, status: "setting_up") + "]\n" + Self.inProgress
                + "\n" + Self.reports
        )

        try Self.release(release)
        await fixture.created()
        try await fixture.disk.git("worktree", "remove", "--force", made.path, in: fixture.disk.repo())
        await fixture.project.refreshGit()
        let failed = try #require(
            await eventuallyRead {
                let again = await fixture.create(tasks)
                return again.text.contains(#""status":"failed""#) ? again : nil
            }
        )
        let error =
            "Its worktree was added at \(WorkspaceEnvironment.path(of: made)) and was not taken back, but the rest of "
            + "its creation failed: the disk went away"
        let quoted = BacklogToolAnswers.text(of: .string(error))
        refusal(failed, #"[{"error":\#(quoted),"status":"failed","workspace":"form"}]"#)
    }

    @Test("A call that made nothing is not kept: the same call again tries again")
    func failedCallTriedAgain() async throws {
        let fixture = try await fixture()
        Self.setUp(fixture.project)
        let tasks = [Self.task("form", base: "later-base")]
        refusal(
            await fixture.create(tasks),
            "["
                + Self.failed(
                    "Git refused to create it. Nothing was created. fatal: invalid reference: later-base"
                ) + "]"
        )
        try await fixture.disk.git("branch", "later-base", in: fixture.disk.repo())
        let again = await fixture.create(tasks)
        let made = try fixture.workspacePath(of: again, at: 0)
        pin(
            MCPToolResult(text: Self.racing(again.text), isError: again.isError),
            "[" + Self.made("form", branch: "feature/form", path: made, status: "…") + "]\n" + Self.reports
        )
        await fixture.created()
    }

    @Test("A setup the user stopped while the child was made shows as setup_stopped on the repeat")
    func stoppedSetup() async throws {
        let release = FileManager.default.temporaryDirectory.appending(path: "release-\(UUID().uuidString)")
        defer { try? Self.release(release) }
        let fixture = try await fixture()
        Self.holdSetup(of: fixture.project, until: release)
        let tasks = [Self.task("form")]
        let first = await fixture.create(tasks)
        let made = try fixture.workspacePath(of: first, at: 0)
        #expect(await eventually { fixture.project.creations.pending.first?.setupCommand != nil })
        let creating = try #require(fixture.project.creations.pending.first)
        fixture.project.creations.stopSetup(of: creating.id)
        await fixture.created()
        pin(
            await fixture.create(tasks),
            "[" + Self.made("form", branch: "feature/form", path: made, status: "setup_stopped") + "]\n" + Self.reports
        )
    }

    // MARK: - Bases

    @Test("@main starts the child from the main checkout's branch, not the caller's")
    func atMain() async throws {
        let release = FileManager.default.temporaryDirectory.appending(path: "release-\(UUID().uuidString)")
        defer { try? Self.release(release) }
        let fixture = try await fixture()
        Self.holdSetup(of: fixture.project, until: release)
        let result = await fixture.create([Self.task("form", base: "@main")])
        let made = try fixture.workspacePath(of: result, at: 0)
        pin(
            result,
            "[" + Self.made("form", branch: "feature/form", path: made, status: "setting_up") + "]\n" + Self.inProgress
                + "\n" + Self.reports
        )
        try Self.release(release)
        await fixture.created()
        #expect(!fixture.disk.exists(made.appending(path: "redirect.txt")))
    }

    @Test(
        "A workspace of several repositories takes each project from its own main checkout, and names those not set up"
    )
    func severalRepositories() async throws {
        let fixture = try await folderFixture()
        let task: JSONValue = [
            "task": "Do form", "name": "form", "type": "feature", "base": "@main", "projects": ["api", "web"],
        ]
        let first = await fixture.create([task])
        let made = try fixture.workspacePath(of: first, at: 0)
        let lines = [
            "Workspaces of api aren't set up: they get only the branch and synced files. The user sets them up in "
                + "Drakkar's Workspace settings, or asks you to with save_workspace_settings and project api.",
            "Workspaces of web aren't set up: they get only the branch and synced files. The user sets them up in "
                + "Drakkar's Workspace settings, or asks you to with save_workspace_settings and project web.",
        ]
        pin(
            MCPToolResult(text: Self.racing(first.text), isError: first.isError),
            "[" + Self.made("form", branch: "feature/form", path: made, status: "…") + "]\n" + Self.reports + "\n"
                + lines.joined(separator: "\n")
        )
        await fixture.created()
        let workspace = try fixture.workspace("form")
        #expect(await eventually { fixture.project.tabs(for: workspace).first?.agentPane?.command != nil })
        pin(
            await fixture.create([task]),
            "[" + Self.made("form", branch: "feature/form", path: made, status: "created") + "]\n" + Self.reports + "\n"
                + lines.joined(separator: "\n")
        )
        let group = try #require(fixture.project.workspaceGroups.first)
        for member in group.members {
            let branch = try await fixture.disk.git("rev-parse", "--abbrev-ref", "HEAD", in: member.worktree)
            #expect(branch.trimmingCharacters(in: .whitespacesAndNewlines) == "feature/form")
        }
    }
}
