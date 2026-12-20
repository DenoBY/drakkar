import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The backlog tools for agents in the main checkout and in a workspace, on a real repository.
@Suite("Backlog tools", .serialized, .hangGuard)
@MainActor
struct BacklogToolBrokerTests {
    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let workspace: WorkspaceModel
        let tools: DrakkarTools
        /// The pane of the main checkout's agent.
        let mainPane: PaneModel
        /// The pane of the workspace's agent.
        let workspacePane: PaneModel

        var backlog: BacklogStore {
            get throws { try #require(project.rootBacklog) }
        }

        func call(_ tool: String, _ arguments: [String: JSONValue] = [:], from pane: PaneModel? = nil) async
            -> MCPToolResult
        {
            await tools.call(tool: tool, arguments: arguments, agentID: (pane ?? mainPane).agentID)
        }
    }

    private func fixture() async throws -> Fixture {
        let disk = try await DiskWorkspaces()
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "count")
        let main = try #require(
            project.tabState.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        )
        let own = try #require(project.tabState.addTab(in: workspace.path, kind: .shell, start: nil).orderedPanes.first)
        return Fixture(
            disk: disk,
            project: project,
            workspace: workspace,
            tools: DrakkarTools(app: disk.app),
            mainPane: main,
            workspacePane: own
        )
    }

    private func json(_ result: MCPToolResult) throws -> JSONValue {
        let line = result.text.split(separator: "\n").last.map(String.init) ?? ""
        return try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
    }

    private func add(
        _ fixture: Fixture,
        _ title: String = "Show the Todo count",
        label: String = "feature",
        from pane: PaneModel? = nil
    ) async {
        let added = await fixture.call(
            BacklogMCPTools.backlogAdd,
            ["title": .string(title), "label": .string(label)],
            from: pane
        )
        #expect(!added.isError, "\(added.text)")
    }

    @Test("backlog_add puts a task at the top of Todo; backlog_list and backlog_get show it")
    func addListGet() async throws {
        let fixture = try await fixture()
        let added = await fixture.call(
            BacklogMCPTools.backlogAdd,
            ["title": "Git log keeps the old branch", "body": "See `GitLog.swift:12`.", "label": "bug"]
        )
        #expect(!added.isError, "\(added.text)")
        #expect(added.text.hasPrefix("Added task #1 to the top of Todo."))
        await add(fixture)

        let list = try json(await fixture.call(BacklogMCPTools.backlogList))
        #expect(list["project"] == .string(fixture.project.project.name))
        #expect(list["tasks"]?.arrayValue?.compactMap { $0["number"]?.intValue } == [2, 1])
        #expect(list["tasks"]?.arrayValue?.first?["body"] == nil)
        let bugs = try json(await fixture.call(BacklogMCPTools.backlogList, ["label": "bug"]))
        #expect(bugs["tasks"]?.arrayValue?.compactMap { $0["number"]?.intValue } == [1])
        let done = try json(await fixture.call(BacklogMCPTools.backlogList, ["status": "done"]))
        #expect(done["tasks"] == [])

        let task = try json(await fixture.call(BacklogMCPTools.backlogGet, ["number": "#1"]))
        #expect(task["title"] == "Git log keeps the old branch")
        #expect(task["body"] == "See `GitLog.swift:12`.")
        #expect(task["status"] == "todo")
        #expect(task["label"] == "bug")
        #expect(try fixture.backlog.task(1)?.title == "Git log keeps the old branch")

        let missing = await fixture.call(BacklogMCPTools.backlogGet, ["number": 9])
        #expect(missing.isError)
        #expect(missing.text == "The backlog has no task #9; backlog_list shows the tasks.")
        let projects = await fixture.call(BacklogMCPTools.backlogAdd, ["title": "T", "projects": ["api"]])
        #expect(projects.isError)
        #expect(projects.text == "`projects` is only for a project of several repositories.")
    }

    @Test("in_progress from the main checkout links the task to the caller's pane")
    func takeInMain() async throws {
        let fixture = try await fixture()
        await add(fixture)
        let result = await fixture.call(BacklogMCPTools.backlogUpdate, ["number": 1, "status": "in_progress"])
        #expect(!result.isError, "\(result.text)")
        #expect(try json(result)["where"] == "main")
        let task = try #require(try fixture.backlog.task(1))
        #expect(task.status == .inProgress)
        #expect(task.link == fixture.project.backlogLink(of: fixture.mainPane))
        #expect(fixture.project.backlogPane(of: task) === fixture.mainPane)
    }

    @Test("in_progress from a workspace links the task to it, which then holds it")
    func takeInWorkspace() async throws {
        let fixture = try await fixture()
        await add(fixture)
        let result = await fixture.call(
            BacklogMCPTools.backlogUpdate,
            ["number": 1, "status": "in_progress"],
            from: fixture.workspacePane
        )
        #expect(!result.isError, "\(result.text)")
        #expect(try json(result)["where"] == .string(fixture.project.toolName(of: fixture.workspace)))
        let task = try #require(try fixture.backlog.task(1))
        #expect(task.link == fixture.project.backlogLink(of: fixture.workspace))
        #expect(try fixture.backlog.isHeld(task))
    }

    @Test("done from the main checkout records its HEAD")
    func doneInMain() async throws {
        let fixture = try await fixture()
        await add(fixture)
        _ = await fixture.call(BacklogMCPTools.backlogUpdate, ["number": 1, "status": "in_progress"])
        try fixture.disk.write("count.txt", "count\n", in: fixture.disk.repo())
        let head = try await fixture.disk.commitAll("Show the count", in: fixture.disk.repo())
        let result = await fixture.call(BacklogMCPTools.backlogUpdate, ["number": 1, "status": "done"])
        #expect(!result.isError, "\(result.text)")
        #expect(try json(result)["commit"] == .string(head))
        #expect(try fixture.backlog.task(1)?.status == .done)
        #expect(try fixture.backlog.task(1)?.commit == head)
    }

    @Test("A task its workspace holds is not moved: the error says how it leaves; the rest of the call is not applied")
    func heldTask() async throws {
        let fixture = try await fixture()
        await add(fixture)
        _ = await fixture.call(
            BacklogMCPTools.backlogUpdate,
            ["number": 1, "status": "in_progress"],
            from: fixture.workspacePane
        )
        for status in ["todo", "done"] {
            let refused = await fixture.call(
                BacklogMCPTools.backlogUpdate,
                ["number": 1, "status": .string(status), "title": "Renamed"]
            )
            #expect(refused.isError)
            #expect(refused.text.hasSuffix("merged into main (Done) or deleted (Todo)."))
        }
        #expect(try fixture.backlog.task(1)?.title == "Show the Todo count")
        #expect(try fixture.backlog.task(1)?.status == .inProgress)
        let label = await fixture.call(BacklogMCPTools.backlogUpdate, ["number": 1, "label": "chore"])
        #expect(!label.isError, "\(label.text)")
        #expect(try fixture.backlog.task(1)?.label == .chore)
    }

    @Test("A field refused after a status leaves the status as it was too: the call changes all or nothing")
    func refusedFieldKeepsStatus() async throws {
        let fixture = try await fixture()
        await add(fixture)
        let refused = await fixture.call(
            BacklogMCPTools.backlogUpdate,
            ["number": 1, "status": "in_progress", "title": "  ", "label": "bug"],
            from: fixture.workspacePane
        )
        #expect(refused.isError)
        #expect(refused.text == "A task needs a title.")
        let task = try #require(try fixture.backlog.task(1))
        #expect(task.status == .todo)
        #expect(task.link == nil)
        #expect(task.label == .feature)
        #expect(task.title == "Show the Todo count")
    }

    @Test("create_workspaces with a backlog task puts the task in progress in the new workspace")
    func createWorkspacesForTask() async throws {
        let fixture = try await fixture()
        await add(fixture, "Git log keeps the old branch", label: "bug")
        let unknown = await fixture.call(
            DrakkarMCPTools.createWorkspaces,
            ["tasks": [["task": "Fix it", "name": "git-log-keeps", "type": "fix", "backlog_task": 7]]]
        )
        #expect(unknown.isError)
        #expect(unknown.text == "The backlog has no task #7; backlog_list shows the tasks.")

        let result = await fixture.call(
            DrakkarMCPTools.createWorkspaces,
            ["tasks": [["task": "Fix it", "name": "git-log-keeps", "type": "fix", "backlog_task": 1]]]
        )
        #expect(!result.isError, "\(result.text)")
        #expect(await eventually { fixture.project.creations.pending.isEmpty })
        let child = try #require(fixture.project.workspaces.first { $0.branch == "fix/git-log-keeps" })
        let task = try #require(try fixture.backlog.task(1))
        #expect(task.status == .inProgress)
        #expect(task.link == fixture.project.backlogLink(of: child))
    }

    // MARK: - Delete

    @Test("backlog_delete removes the task; the notice's Undo puts it back where it was")
    func deleteAndUndo() async throws {
        let fixture = try await fixture()
        await add(fixture, "Git log keeps the old branch", label: "bug")
        await add(fixture, "Show the Todo count")
        await add(fixture, "A workspace from an issue")
        fixture.disk.app.closeAllNotices()
        let result = await fixture.call(BacklogMCPTools.backlogDelete, ["number": 2])
        #expect(!result.isError, "\(result.text)")
        #expect(result.text == "Deleted task #2 \"Show the Todo count\".")
        #expect(try fixture.backlog.tasks.map(\.number) == [3, 1])
        let notice = try #require(fixture.disk.app.notices.first)
        #expect(notice.kind == .backlog)
        #expect(notice.title == "Task deleted")
        #expect(notice.body == "main · Show the Todo count")
        // Undo lasts two minutes from the Delete, in the stack and then in the history.
        let shown = try #require(fixture.disk.app.noticeCenter.notice(notice.id))
        #expect(fixture.disk.app.noticeCenter.actionsLive(shown))

        fixture.disk.app.undoBacklogNotice(notice)
        #expect(try fixture.backlog.tasks.map(\.number) == [3, 2, 1])
        #expect(fixture.disk.app.notices.isEmpty)
        let missing = await fixture.call(BacklogMCPTools.backlogDelete, ["number": 9])
        #expect(missing.text == "The backlog has no task #9; backlog_list shows the tasks.")
    }

    @Test("A task in progress in a workspace is not deleted, by its own agent or another; one in main is")
    func deleteHeld() async throws {
        let fixture = try await fixture()
        await add(fixture, "Held by the workspace")
        await add(fixture, "Taken in main")
        _ = await fixture.call(
            BacklogMCPTools.backlogUpdate,
            ["number": 1, "status": "in_progress"],
            from: fixture.workspacePane
        )
        _ = await fixture.call(BacklogMCPTools.backlogUpdate, ["number": 2, "status": "in_progress"])
        let branch = try #require(fixture.workspace.branch)
        for pane in [fixture.workspacePane, fixture.mainPane] {
            let refused = await fixture.call(BacklogMCPTools.backlogDelete, ["number": 1], from: pane)
            #expect(refused.isError)
            #expect(
                refused.text
                    == "The task is in progress in workspace \(fixture.workspace.path.lastPathComponent) "
                    + "(branch \(branch)): it leaves In progress only when that workspace is merged into main (Done) "
                    + "or deleted (Todo)."
            )
        }
        let deleted = await fixture.call(BacklogMCPTools.backlogDelete, ["number": 2])
        #expect(!deleted.isError, "\(deleted.text)")
        #expect(try fixture.backlog.tasks.map(\.number) == [1])
    }

    // MARK: - Notices

    @Test("Changes of one kind from one agent join one notice; one Undo puts back every deleted task")
    func joinedNotices() async throws {
        let fixture = try await fixture()
        let app = fixture.disk.app
        await add(fixture, "Git log keeps the old branch", label: "bug")
        await add(fixture, "Show the Todo count")
        #expect(app.notices.count == 1)
        let added = try #require(app.notices.first)
        #expect(added.title == "Tasks added: 2")
        #expect(added.body == "main · Git log keeps the old branch, Show the Todo count")
        #expect(added.backlog?.shownTask == 2)
        #expect(app.noticeCenter.notice(added.id)?.lifetime == .standard)

        await add(fixture, "A workspace from an issue")
        // Another agent's change is a notice of its own.
        await add(fixture, "From the workspace", from: fixture.workspacePane)
        #expect(app.notices.map(\.body).first == "\(fixture.workspace.name) · From the workspace")
        _ = await fixture.call(BacklogMCPTools.backlogDelete, ["number": 3])
        _ = await fixture.call(BacklogMCPTools.backlogDelete, ["number": 1])
        #expect(app.notices.map(\.title) == ["Tasks deleted: 2", "Task added", "Tasks added: 3"])

        let deleted = try #require(app.notices.first { $0.title == "Tasks deleted: 2" })
        #expect(deleted.body == "main · A workspace from an issue, Git log keeps the old branch")
        app.undoBacklogNotice(deleted)
        #expect(try fixture.backlog.tasks.map(\.number) == [4, 3, 2, 1])
        // The agent's turn ending keeps the Undo of a Delete: the two are told apart.
        _ = await fixture.call(BacklogMCPTools.backlogDelete, ["number": 4])
        app.dismissNotice(id: try #require(app.notices.first { $0.title == "Task added" }).id)
        #expect(app.notices.contains { $0.title == "Task deleted" })
    }

    @Test("Done is told only when a task goes to Done; other changes are not")
    func doneNotice() async throws {
        let fixture = try await fixture()
        let app = fixture.disk.app
        await add(fixture)
        app.closeAllNotices()
        _ = await fixture.call(BacklogMCPTools.backlogUpdate, ["number": 1, "status": "in_progress", "label": "bug"])
        _ = await fixture.call(BacklogMCPTools.backlogUpdate, ["number": 1, "title": "Show the count"])
        #expect(app.notices.isEmpty)
        _ = await fixture.call(BacklogMCPTools.backlogUpdate, ["number": 1, "status": "done"])
        _ = await fixture.call(BacklogMCPTools.backlogUpdate, ["number": 1, "status": "done", "label": "chore"])
        #expect(app.notices.map(\.title) == ["Task done"])
        #expect(app.notices.first?.body == "main · Show the count")
    }

    @Test("Added and deleted are told while the user looks at the agent's tab, and a Delete stays")
    func watchedTab() async throws {
        let fixture = try await fixture()
        let app = fixture.disk.app
        let window = try #require(app.appWindows.window(of: fixture.project))
        let tab = try #require(fixture.project.tabs.first { $0.panes[fixture.mainPane.id] != nil })
        fixture.project.tabState.activate(tab)
        app.appWindows.keyWindowID = window.id
        #expect(app.appWindows.isVisible(tab, in: fixture.project))
        await add(fixture)
        #expect(app.notices.map(\.title) == ["Task added"])
        _ = await fixture.call(BacklogMCPTools.backlogDelete, ["number": 1])
        #expect(app.notices.map(\.title) == ["Task deleted", "Task added"])
        app.appWindows.keyWindowID = nil
        app.appWindows.keyWindowID = window.id
        #expect(app.notices.map(\.title).contains("Task deleted"))
    }

    @Test("Show opens the Backlog on the task; in the background a macOS banner tells, and joins")
    func showAndNotification() async throws {
        let fixture = try await fixture()
        let app = fixture.disk.app
        let notifier = try #require(app.services.notifier as? FakeNotifier)
        app.noticeCenter.settings[.projectChanged].macOS = true
        await add(fixture)
        let notice = try #require(app.notices.first)
        app.showBacklogNotice(notice)
        #expect(fixture.project.viewState.mode == .backlog)
        #expect(fixture.project.viewState.backlogTaskToShow == 1)
        #expect(app.notices.isEmpty)

        app.appWindows.isActive = false
        await add(fixture, "Git log keeps the old branch")
        await add(fixture, "Export as CSV")
        _ = await fixture.call(BacklogMCPTools.backlogDelete, ["number": 2])
        #expect(app.notices.isEmpty)
        let posted = await eventually { notifier.posted.withLock { $0.count } == 3 }
        #expect(posted)
        // Each post is a task of its own: they may land in any order.
        let notifications = Dictionary(
            notifier.posted.withLock { $0 }.map { ($0.body, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let tab = try #require(fixture.project.tabs.first { $0.panes[fixture.mainPane.id] != nil })
        #expect(Set(notifications.values.map(\.title)) == [fixture.project.noticeTitle(of: tab)])
        let first = try #require(notifications["Task added · Git log keeps the old branch"])
        let joined = try #require(notifications["Tasks added: 2 · Git log keeps the old branch, Export as CSV"])
        let deleted = try #require(notifications["Task deleted · Git log keeps the old branch"])
        // The joined banner takes the place of the first.
        #expect(first.replacing != nil && first.replacing == joined.replacing)
        #expect(deleted.replacing != first.replacing)
        #expect(Set([first.category, deleted.category]) == [.projectChanged])

        // A click on the Delete's banner: its window with the history, where its Undo waits.
        fixture.project.viewState.show(.workspaces)
        app.appWindows.isActive = true
        let window = try #require(app.appWindows.window(of: fixture.project))
        app.open(BannerNotification.Activation(tabID: deleted.tabID, notice: deleted.notice))
        #expect(app.appWindows.historyToOpen == window.id)
        #expect(app.notices.isEmpty)
        let deletedID = try #require(deleted.notice)
        let row = try #require(app.noticeCenter.notice(deletedID))
        guard case .backlog(let undo) = row.content else {
            Issue.record("Not a backlog notice: \(row.content)")
            return
        }
        #expect(app.noticeCenter.actionsLive(row))
        app.backlogs.undoBacklog(undo)
        #expect(try fixture.backlog.tasks.map(\.number) == [3, 2, 1])
    }

    @Test("A Delete told only in the background waits in the history, missed, with its Undo")
    func missedUndoInHistory() async throws {
        let fixture = try await fixture()
        let app = fixture.disk.app
        await add(fixture)
        await add(fixture, "Export as CSV")
        app.closeAllNotices()
        app.appWindows.isActive = false
        _ = await fixture.call(BacklogMCPTools.backlogDelete, ["number": 1])
        _ = await fixture.call(BacklogMCPTools.backlogUpdate, ["number": 2, "status": "done"])
        #expect(app.notices.isEmpty)

        app.appWindows.isActive = true
        // Nothing comes back to the window: the bell counts what was missed.
        #expect(app.notices.isEmpty)
        #expect(app.noticeCenter.missedCount == 2)
        let row = try #require(
            app.noticeCenter.history.first { notice in
                if case .backlog(let changes) = notice.content { changes.change == .deleted } else { false }
            }
        )
        guard case .backlog(let undo) = row.content else { return }
        #expect(app.noticeCenter.actionsLive(row))
        app.backlogs.undoBacklog(undo)
        app.noticeCenter.acted(on: row.id, undone: true)
        #expect(try fixture.backlog.tasks.map(\.number) == [2, 1])
        #expect(app.noticeCenter.missedCount == 1)
    }
}
