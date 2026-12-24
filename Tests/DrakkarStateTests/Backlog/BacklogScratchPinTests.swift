import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The exact answers of the backlog tools to the agent of Scratch, which names the project by name or folder: open,
/// closed or a folder of several repositories, with tasks held by a workspace.
@Suite("Backlog tools' answers in Scratch", .serialized, .hangGuard)
@MainActor
struct BacklogScratchPinTests {
    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let folder: ProjectStore
        let tools: DrakkarTools
        let agent: String

        func call(_ tool: String, _ arguments: [String: JSONValue] = [:], agent: String? = nil) async -> MCPToolResult {
            await tools.call(tool: tool, arguments: arguments, agentID: agent ?? self.agent)
        }
    }

    /// `repo` and the folder `ivroshe` of `api` and `web`, open; `closed` on the list only; the agent of Scratch.
    private func fixture() async throws -> Fixture {
        let disk = try await DiskWorkspaces(
            repositories: ["repo", "ivroshe/api", "ivroshe/web"],
            hostWatchesFolders: false
        )
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let folder = await disk.open(disk.repo("ivroshe"))
        let closed = Project(root: URL(filePath: "/projects/closed", directoryHint: .isDirectory), name: "closed")
        disk.app.knownProjects.all.append(closed)
        disk.app.scratch.show()
        _ = await eventually { disk.app.scratch.activeTab?.pane != nil }
        let pane = try #require(disk.app.scratch.activeTab?.pane)
        return Fixture(
            disk: disk,
            project: project,
            folder: folder,
            tools: DrakkarTools(app: disk.app),
            agent: pane.agentID
        )
    }

    /// Expects exactly `text`, an error or an answer.
    private func pin(
        _ result: MCPToolResult,
        _ text: String,
        error: Bool = false,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(result.isError == error, "\(result.text)", sourceLocation: sourceLocation)
        #expect(result.text == text, sourceLocation: sourceLocation)
    }

    @Test("Without a project, an unknown one, by name and by folder: the list, a task, an addition")
    func namesTheProject() async throws {
        let fixture = try await fixture()
        let root = fixture.project.project.root.path(percentEncoded: false)
        pin(
            await fixture.call(BacklogMCPTools.backlogList),
            "Name the project in `backlog_of`: you, the agent, are in Scratch, away from projects. The "
                + "projects: ivroshe, repo, closed.",
            error: true
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogAdd, ["title": "X", "backlog_of": ""]),
            "Name the project in `backlog_of`: you, the agent, are in Scratch, away from projects. The "
                + "projects: ivroshe, repo, closed.",
            error: true
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogList, ["backlog_of": "nope"]),
            "Drakkar has no project nope. The projects: ivroshe, repo, closed.",
            error: true
        )

        pin(
            await fixture.call(
                BacklogMCPTools.backlogAdd,
                ["backlog_of": "REPO", "title": "Show the count", "body": "In the toolbar.", "label": "feature"]
            ),
            #"Added task #1 to the top of Todo.\#n{"label":"feature","number":1,"status":"todo","#
                + #""title":"Show the count"}"#
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogAdd, ["backlog_of": .string(root), "title": "Second"]),
            #"Added task #2 to the top of Todo.\#n{"number":2,"status":"todo","title":"Second"}"#
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogList, ["backlog_of": "repo"]),
            #"{"project":"repo","tasks":[{"number":2,"status":"todo","title":"Second"},"#
                + #"{"label":"feature","number":1,"status":"todo","title":"Show the count"}]}"#
        )
        pin(
            await fixture.call(
                BacklogMCPTools.backlogList,
                ["backlog_of": "repo", "status": "todo", "label": "feature"]
            ),
            #"{"project":"repo","tasks":[{"label":"feature","number":1,"status":"todo","#
                + #""title":"Show the count"}]}"#
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogGet, ["backlog_of": "repo", "number": 1]),
            #"{"body":"In the toolbar.","label":"feature","number":1,"status":"todo","#
                + #""title":"Show the count"}"#
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogGet, ["backlog_of": "repo", "number": 9]),
            "The backlog has no task #9; backlog_list shows the tasks.",
            error: true
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogGet, ["backlog_of": "repo"]),
            "`number` is required: the task's number, 12 for task #12.",
            error: true
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogAdd, ["backlog_of": "repo", "title": " "]),
            "`title` is required: one line saying what is to be done.",
            error: true
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogAdd, ["backlog_of": "repo", "title": "X", "projects": ["api"]]),
            "`projects` is only for a project of several repositories.",
            error: true
        )
        let app = fixture.disk.app
        let told =
            app.appWindows.windows.flatMap { app.noticeCenter.stack(in: .project($0.id)) } + app.noticeCenter.history
        #expect(told.contains { $0.source.isScratch })
        await fixture.disk.app.shutdown()
    }

    @Test("A closed project's backlog: changed, but its projects can't be checked")
    func closedProject() async throws {
        let fixture = try await fixture()
        pin(
            await fixture.call(BacklogMCPTools.backlogAdd, ["backlog_of": "closed", "title": "Later"]),
            #"Added task #1 to the top of Todo.\#n{"number":1,"status":"todo","title":"Later"}"#
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogList, ["backlog_of": "closed"]),
            #"{"project":"closed","tasks":[{"number":1,"status":"todo","title":"Later"}]}"#
        )
        pin(
            await fixture.call(
                BacklogMCPTools.backlogAdd,
                ["backlog_of": "closed", "title": "N", "projects": ["api"]]
            ),
            "closed isn't open in Drakkar, so `projects` can't be checked: leave it out.",
            error: true
        )
        pin(
            await fixture.call(
                BacklogMCPTools.backlogUpdate,
                ["backlog_of": "closed", "number": 1, "projects": ["api"]]
            ),
            "closed isn't open in Drakkar, so `projects` can't be checked: leave it out.",
            error: true
        )
        await fixture.disk.app.shutdown()
    }

    @Test("A folder of several repositories: a task names its projects, in the folder's order")
    func folderProjects() async throws {
        let fixture = try await fixture()
        pin(
            await fixture.call(
                BacklogMCPTools.backlogAdd,
                ["backlog_of": "ivroshe", "title": "Form", "projects": ["WEB", "api"]]
            ),
            #"Added task #1 to the top of Todo.\#n{"number":1,"projects":["api","web"],"#
                + #""status":"todo","title":"Form"}"#
        )
        pin(
            await fixture.call(
                BacklogMCPTools.backlogAdd,
                ["backlog_of": "ivroshe", "title": "X", "projects": ["db"]]
            ),
            "db is no project here; the projects are api and web.",
            error: true
        )
        pin(
            await fixture.call(
                BacklogMCPTools.backlogUpdate,
                ["backlog_of": "ivroshe", "number": 1, "projects": ["web"]]
            ),
            #"{"number":1,"projects":["web"],"status":"todo","title":"Form"}"#
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogList, ["backlog_of": "ivroshe"]),
            #"{"project":"ivroshe","tasks":[{"number":1,"projects":["web"],"status":"todo","#
                + #""title":"Form"}]}"#
        )
        await fixture.disk.app.shutdown()
    }

    @Test("Updates: title, body, label, done; in progress refused; a task a workspace holds; delete")
    func updates() async throws {
        let fixture = try await fixture()
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project, type: "feature", name: "count")
        let own = try #require(
            fixture.project.tabState.addTab(in: workspace.path, kind: .shell, start: nil).orderedPanes.first
        )
        for title in ["One", "Two", "Three"] {
            _ = await fixture.call(BacklogMCPTools.backlogAdd, ["backlog_of": "repo", "title": .string(title)])
        }
        let taken = await fixture.call(
            BacklogMCPTools.backlogUpdate,
            ["number": 3, "status": "in_progress"],
            agent: own.agentID
        )
        #expect(!taken.isError, "\(taken.text)")
        #expect(await eventually { fixture.project.rootBacklog?.task(3)?.status == .inProgress })

        pin(
            await fixture.call(
                BacklogMCPTools.backlogUpdate,
                ["backlog_of": "repo", "number": 1, "title": "Uno", "body": "First.", "label": "bug"]
            ),
            #"{"label":"bug","number":1,"status":"todo","title":"Uno"}"#
        )
        pin(
            await fixture.call(
                BacklogMCPTools.backlogUpdate,
                ["backlog_of": "repo", "number": 1, "status": "in_progress"]
            ),
            "You, the agent, are in Scratch and work in no project, so a task can't go in progress with "
                + "you. An agent in that project can take it.",
            error: true
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogUpdate, ["backlog_of": "repo", "number": 1, "status": "done"]),
            #"{"label":"bug","number":1,"status":"done","title":"Uno"}"#
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogUpdate, ["backlog_of": "repo", "number": 1, "status": "todo"]),
            #"{"label":"bug","number":1,"status":"todo","title":"Uno"}"#
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogList, ["backlog_of": "repo"]),
            #"{"project":"repo","tasks":[{"branch":"feature/count","number":3,"status":"in_progress","#
                + #""title":"Three","where":"count"},{"number":2,"status":"todo","title":"Two"},"#
                + #"{"label":"bug","number":1,"status":"todo","title":"Uno"}]}"#
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogGet, ["backlog_of": "repo", "number": 3]),
            #"{"branch":"feature/count","number":3,"status":"in_progress","title":"Three","#
                + #""where":"count"}"#
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogUpdate, ["backlog_of": "repo", "number": 3, "status": "todo"]),
            "The task is in progress in workspace ws-1 (branch feature/count): it leaves In progress "
                + "only when that workspace is merged into main (Done) or deleted (Todo).",
            error: true
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogUpdate, ["backlog_of": "repo", "number": 9, "title": "X"]),
            "The backlog has no task #9; backlog_list shows the tasks.",
            error: true
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogDelete, ["backlog_of": "repo", "number": 2]),
            #"Deleted task #2 "Two"."#
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogDelete, ["backlog_of": "repo", "number": 2]),
            "The backlog has no task #2; backlog_list shows the tasks.",
            error: true
        )
        pin(
            await fixture.call(BacklogMCPTools.backlogDelete, ["backlog_of": "repo", "number": 3]),
            "The task is in progress in workspace ws-1 (branch feature/count): it leaves In progress "
                + "only when that workspace is merged into main (Done) or deleted (Todo).",
            error: true
        )
        await fixture.disk.app.shutdown()
    }
}
