import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The exact answers of `add_workspace_project` to the agents of this Mac: the refusals of the project, of its
/// arguments and of the workspace, a project added with its setup passed, failed or not allowed and the setups that ran
/// before it, the claims of a workspace being merged or deleted or of a project being added, and an Add that failed.
@Suite("Add project answers", .serialized, .hangGuard)
@MainActor
struct AddProjectPinTests {
    private struct Fixture {
        let disk: DiskWorkspaces
        let root: ProjectStore
        let broker: AgentWorkspaceBroker
        /// The pane of the main checkout's agent.
        let agent: String

        func add(_ arguments: [String: JSONValue], agent: String? = nil) async -> MCPToolResult {
            await broker.call(
                tool: DrakkarMCPTools.addWorkspaceProject,
                arguments: arguments,
                agentID: agent ?? self.agent
            )
        }

        /// The pane of a shell tab opened in `folder`.
        func agent(in folder: URL) throws -> String {
            try #require(root.tabState.addTab(in: folder, kind: .shell, start: nil).orderedPanes.first).agentID
        }

        func repo(_ name: String) -> URL {
            disk.repo("\(root.project.name)/\(name)")
        }
    }

    /// The folder `folder` holding `projects`, a repository itself with `rootIsRepository`.
    private func fixture(
        _ folder: String = "ivroshe",
        projects: [String] = ["api", "web", "docs"],
        rootIsRepository: Bool = false
    ) async throws -> Fixture {
        let disk = try await DiskWorkspaces(
            repositories: (rootIsRepository ? [folder] : []) + projects.map { "\(folder)/\($0)" },
            hostPreferences: true,
            hostRunLog: true
        )
        if rootIsRepository {
            try disk.write(".gitignore", projects.map { "\($0)/\n" }.joined(), in: disk.repo(folder))
            try await disk.commitAll("Ignore the projects", in: disk.repo(folder))
        } else {
            try disk.write("compose.yml", "services: {}\n", in: disk.repo(folder))
        }
        await disk.app.start(launchDirectory: nil)
        let root = await disk.open(disk.repo(folder))
        let pane = try #require(root.tabState.addTab(in: root.main.path, kind: .shell, start: nil).orderedPanes.first)
        return Fixture(disk: disk, root: root, broker: AgentWorkspaceBroker(app: disk.app), agent: pane.agentID)
    }

    /// Makes the workspace `name` of `projects` through the broker and waits until it is made.
    private func group(_ fixture: Fixture, _ name: String, projects: [String]) async throws -> WorkspaceModel {
        let task: JSONValue = .object([
            "task": .string("Do \(name)"),
            "name": .string(name),
            "type": "feature",
            "projects": .array(projects.map(JSONValue.string)),
        ])
        let result = await fixture.broker.call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [task]],
            agentID: fixture.agent
        )
        #expect(!result.isError, "\(result.text)")
        #expect(await eventually { fixture.root.creations.pending.isEmpty })
        for member in fixture.root.members { await member.refreshGit() }
        let model = try #require(fixture.root.workspaces.first { fixture.root.toolName(of: $0) == name })
        #expect(await eventually { !fixture.root.tabs(for: model).isEmpty })
        return model
    }

    /// Gives the project `name` the setup `command`, allowed as the user's own.
    private func setUp(_ name: String, _ fixture: Fixture, command: String) throws {
        let store = try #require(fixture.root.members.first { $0.project.name == name })
        store.updatePreferences { entry in
            entry.setupCommand = command
            entry.workspaceSetupAnswered = true
        }
    }

    /// The worktree of `project` in the workspace `model`.
    private func worktree(of project: String, in model: WorkspaceModel, _ fixture: Fixture) throws -> String {
        let group = try #require(fixture.root.groups.workspaceGroup(of: model))
        let member = try #require(group.member(of: fixture.repo(project)))
        return WorkspaceEnvironment.path(of: member.worktree)
    }

    /// Expects exactly the error `text`.
    private func refusal(_ result: MCPToolResult, _ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(result.isError, "\(result.text)", sourceLocation: sourceLocation)
        #expect(result.text == text, sourceLocation: sourceLocation)
    }

    /// Expects exactly `text`, no error.
    private func pin(_ result: MCPToolResult, _ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!result.isError, "\(result.text)", sourceLocation: sourceLocation)
        #expect(result.text == text, sourceLocation: sourceLocation)
    }

    @Test("A project of one repository is refused")
    func oneRepository() async throws {
        let disk = try await DiskWorkspaces(repositories: ["repo"], hostPreferences: true, hostRunLog: true)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let pane = try #require(
            project.tabState.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        )
        let fixture = Fixture(
            disk: disk,
            root: project,
            broker: AgentWorkspaceBroker(app: disk.app),
            agent: pane.agentID
        )
        refusal(
            await fixture.add(["project": "web"]),
            "add_workspace_project is only for a project of several repositories; repo is one repository."
        )
    }

    @Test("The refusals of the arguments")
    func arguments() async throws {
        let fixture = try await fixture()
        _ = try await group(fixture, "form", projects: ["api"])
        refusal(await fixture.add(["project": 3, "workspace": "form"]), "`project` must be a string.")
        refusal(await fixture.add(["project": "web", "workspace": 3]), "`workspace` must be a string.")
        refusal(
            await fixture.add(["workspace": "form"]),
            "`project` is required: the project to add, of api, docs and web."
        )
        refusal(
            await fixture.add(["project": "shop", "workspace": "form"]),
            "`project` names shop, which is no project here; the projects are api, docs and web."
        )
    }

    @Test("The refusals of the workspace: none named in main, main, unknown, not the caller's own")
    func targets() async throws {
        let fixture = try await fixture()
        let form = try await group(fixture, "form", projects: ["api"])
        _ = try await group(fixture, "cart", projects: ["api"])
        refusal(
            await fixture.add(["project": "web"]),
            "`workspace` is required in the main checkout: a workspace's name as list_workspaces gives it."
        )
        refusal(
            await fixture.add(["project": "web", "workspace": "main"]),
            "main is the project's main checkout: it has every project already. Name a workspace."
        )
        refusal(
            await fixture.add(["project": "web", "workspace": "nope"]),
            "No workspace nope in ivroshe; list_workspaces shows the workspaces by name."
        )
        let inForm = try fixture.agent(in: form.path)
        refusal(
            await fixture.add(["project": "web", "workspace": "cart"], agent: inForm),
            "Only the agent in the main checkout adds projects to other workspaces; from form you may add projects to "
                + "only form itself and its child workspaces."
        )
    }

    @Test("A worktree of the folder's own repository made outside Drakkar is no workspace")
    func notOfProjects() async throws {
        let fixture = try await fixture("shop", projects: ["api", "web"], rootIsRepository: true)
        let plain = fixture.disk.base.appending(path: "plain", directoryHint: .isDirectory)
        try await fixture.disk.git(
            "worktree",
            "add",
            "-b",
            "plain",
            plain.path(percentEncoded: false),
            in: fixture.disk.repo("shop")
        )
        await fixture.root.refreshGit()
        refusal(
            await fixture.add(["project": "web", "workspace": "plain"]),
            "No workspace plain in shop; list_workspaces shows the workspaces by name."
        )
    }

    @Test("A project in the workspace already")
    func alreadyIn() async throws {
        let fixture = try await fixture()
        let form = try await group(fixture, "form", projects: ["api"])
        refusal(
            await fixture.add(["project": "api", "workspace": "form"]),
            "api is in form already, at \(try worktree(of: "api", in: form, fixture))."
        )
    }

    @Test("Added: no setup, to the caller's own, a setup that passed and those that ran before it")
    func added() async throws {
        let fixture = try await fixture()
        try setUp("api", fixture, command: "echo api")
        try setUp("docs", fixture, command: "echo docs")
        let form = try await group(fixture, "form", projects: ["api"])
        pin(
            await fixture.add(["project": "web", "workspace": "form"]),
            "Added web to form at \(try worktree(of: "web", in: form, fixture)), on branch feature/form from main. "
                + "Its agent may edit it now.\nIt has no setup.\nThe setup of api ran before web was in form, and "
                + "Drakkar does not run it again: if one of them connects to web, run its setup again with "
                + "run_workspace_setup and its name in project."
        )
        #expect(
            fixture.root.notice
                == .done(title: "Added web to form", detail: "worktree on feature/form from main · no setup")
        )
        let inForm = try fixture.agent(in: form.path)
        pin(
            await fixture.add(["project": "docs"], agent: inForm),
            "Added docs to form at \(try worktree(of: "docs", in: form, fixture)), on branch feature/form from main. "
                + "You may edit it now.\nIts setup succeeded.\nThe setup of api ran before docs was in form, and "
                + "Drakkar does not run it again: if one of them connects to docs, run its setup again with "
                + "run_workspace_setup and its name in project."
        )
        #expect(
            fixture.root.notice
                == .done(title: "Added docs to form", detail: "worktree on feature/form from main · setup: echo docs")
        )
    }

    @Test("Added with a setup that failed, and with one the user did not allow")
    func addedSetupProblems() async throws {
        let fixture = try await fixture()
        try setUp("web", fixture, command: "exit 3")
        try fixture.disk.write(
            ".drakkar/workspace/workspace.json",
            #"{"setup":"echo docs"}"#,
            in: fixture.repo("docs")
        )
        try await fixture.disk.commitAll("Add a setup", in: fixture.repo("docs"))
        let form = try await group(fixture, "form", projects: ["api"])
        pin(
            await fixture.add(["project": "web", "workspace": "form"]),
            "Added web to form at \(try worktree(of: "web", in: form, fixture)), on branch feature/form from main. "
                + "Its agent may edit it now.\nIts setup failed with exit status 3. workspace_settings with project "
                + "web shows its output."
        )
        #expect(
            fixture.root.notice
                == .failure(title: "Added web to form with problems", detail: "its setup exited with code 3")
        )
        pin(
            await fixture.add(["project": "docs", "workspace": "form"]),
            "Added docs to form at \(try worktree(of: "docs", in: form, fixture)), on branch feature/form from main. "
                + "Its agent may edit it now.\nIts setup not run: waiting for the user's Allow. workspace_settings "
                + "with project docs shows its output.\nThe setup of web ran before docs was in form, and Drakkar does "
                + "not run it again: if one of them connects to docs, run its setup again with run_workspace_setup and "
                + "its name in project."
        )
        #expect(
            fixture.root.notice
                == .failure(
                    title: "Added docs to form with problems",
                    detail: "its setup from .drakkar/workspace/workspace.json is not approved, so it did not run"
                )
        )
    }

    @Test("A workspace being merged or deleted, a project being added to it, and an Add that fails")
    func notAdded() async throws {
        let fixture = try await fixture()
        let form = try await group(fixture, "form", projects: ["api"])
        let key = PathKey.normalized(form.path)
        fixture.root.removals.finishingByUser.insert(key)
        refusal(
            await fixture.add(["project": "web", "workspace": "form"]),
            "web not added to form: form is being merged or deleted. Try again when that is done."
        )
        fixture.root.removals.finishingByUser.remove(key)

        let id = try #require(fixture.root.groups.workspaceGroup(of: form)).id
        #expect(fixture.root.groups.startAdding(fixture.repo("web"), to: id))
        refusal(
            await fixture.add(["project": "web", "workspace": "form"]),
            "web not added to form: web is being added to form."
        )
        fixture.root.groups.endAdding(fixture.repo("web"), to: id)

        try await fixture.disk.git("branch", "feature/form", in: fixture.repo("web"))
        refusal(
            await fixture.add(["project": "web", "workspace": "form"]),
            "web not added to form: A branch named feature/form exists already in web"
        )
        #expect(fixture.root.groups.workspaceGroup(of: form)?.members.count == 1)
    }
}
