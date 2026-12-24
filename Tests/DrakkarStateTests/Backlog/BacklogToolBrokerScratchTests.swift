import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The backlog tools for the agent of Scratch, which works in no project.
@Suite("Backlog tools in Scratch", .serialized, .hangGuard)
@MainActor
struct BacklogToolBrokerScratchTests {
    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let tools: DrakkarTools
        let agent: String

        func call(_ tool: String, _ arguments: [String: JSONValue] = [:]) async -> MCPToolResult {
            await tools.call(tool: tool, arguments: arguments, agentID: agent)
        }
    }

    private func fixture() async throws -> Fixture {
        let disk = try await DiskWorkspaces()
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        disk.app.scratch.show()
        _ = await eventually { disk.app.scratch.activeTab?.pane != nil }
        let pane = try #require(disk.app.scratch.activeTab?.pane)
        return Fixture(disk: disk, project: project, tools: DrakkarTools(app: disk.app), agent: pane.agentID)
    }

    @Test("It names the project: any on the list, open or not; without one it is told which there are")
    func namesTheProject() async throws {
        let fixture = try await fixture()
        let name = fixture.project.project.name
        let bare = await fixture.call(BacklogMCPTools.backlogList)
        #expect(bare.isError && bare.text.contains("`backlog_of`") && bare.text.contains(name))
        let unknown = await fixture.call(BacklogMCPTools.backlogList, ["backlog_of": "no-such-project"])
        #expect(unknown.isError && unknown.text.contains("no project no-such-project"))

        let added = await fixture.call(
            BacklogMCPTools.backlogAdd,
            ["backlog_of": .string(name), "title": "Show the Todo count"]
        )
        #expect(!added.isError, "\(added.text)")
        #expect(fixture.project.rootBacklog?.task(1)?.title == "Show the Todo count")
        let app = fixture.disk.app
        let told =
            app.appWindows.windows.flatMap { app.noticeCenter.stack(in: .project($0.id)) } + app.noticeCenter.history
        #expect(told.contains { $0.source.isScratch })

        let closed = Project(root: URL(filePath: "/projects/closed", directoryHint: .isDirectory), name: "closed")
        fixture.disk.app.knownProjects.all.append(closed)
        let there = await fixture.call(BacklogMCPTools.backlogAdd, ["backlog_of": "closed", "title": "Later"])
        #expect(!there.isError, "\(there.text)")
        let list = await fixture.call(BacklogMCPTools.backlogList, ["backlog_of": "closed"])
        #expect(list.text.contains("Later") && list.text.contains("\"project\":\"closed\""))
        let checked = await fixture.call(
            BacklogMCPTools.backlogAdd,
            ["backlog_of": "closed", "title": "Named", "projects": ["api"]]
        )
        #expect(checked.isError && checked.text.contains("isn't open"))

        let tools = await fixture.tools.tools(forAgent: fixture.agent)
        let add = try #require(tools.first { $0.name == BacklogMCPTools.backlogAdd })
        #expect(add.inputSchema["required"] == ["title", "backlog_of"])
        #expect(!add.description.contains("this project's"))
    }

    @Test("Its notice of a task added stays while Scratch is looked at, given the keyboard back, and hidden")
    func noticeOutlivesScratch() async throws {
        let fixture = try await fixture()
        let app = fixture.disk.app
        let scratch = app.scratch
        app.appWindows.isActive = true
        scratch.windowKeyChanged(true)
        #expect(scratch.isVisible)
        let added = await fixture.call(
            BacklogMCPTools.backlogAdd,
            ["backlog_of": .string(fixture.project.project.name), "title": "Show the Todo count"]
        )
        #expect(!added.isError, "\(added.text)")
        #expect(app.notices.map(\.title) == ["Task added"])

        // A click in the project's window: Scratch, still on screen, gives up the keyboard.
        scratch.windowKeyChanged(false)
        #expect(app.notices.map(\.title) == ["Task added"])
        scratch.toggle()
        scratch.windowKeyChanged(true)
        scratch.toggle()
        #expect(!scratch.isShown)
        #expect(app.notices.map(\.title) == ["Task added"])
    }

    @Test("It works in no project: a task can't go in progress with it, but it can be finished and deleted")
    func cannotTake() async throws {
        let fixture = try await fixture()
        let name = JSONValue.string(fixture.project.project.name)
        _ = await fixture.call(BacklogMCPTools.backlogAdd, ["backlog_of": name, "title": "One"])
        _ = await fixture.call(BacklogMCPTools.backlogAdd, ["backlog_of": name, "title": "Two"])
        let take = await fixture.call(
            BacklogMCPTools.backlogUpdate,
            ["backlog_of": name, "number": 1, "status": "in_progress"]
        )
        #expect(take.isError && take.text.contains("in Scratch"))
        #expect(fixture.project.rootBacklog?.task(1)?.status == .todo)

        let done = await fixture.call(
            BacklogMCPTools.backlogUpdate,
            ["backlog_of": name, "number": 1, "status": "done"]
        )
        #expect(!done.isError, "\(done.text)")
        #expect(fixture.project.rootBacklog?.task(1)?.status == .done)
        #expect(fixture.project.rootBacklog?.task(1)?.commit == nil)

        let gone = await fixture.call(BacklogMCPTools.backlogDelete, ["backlog_of": name, "number": 2])
        #expect(!gone.isError, "\(gone.text)")
        #expect(fixture.project.rootBacklog?.task(2) == nil)
    }

    @Test("A project's agent keeps to its own backlog: naming another is refused")
    func projectAgentKeepsToItsOwn() async throws {
        let fixture = try await fixture()
        let pane = try #require(fixture.project.tabState.newTab(.claude).orderedPanes.first)
        let result = await fixture.tools.call(
            tool: BacklogMCPTools.backlogList,
            arguments: ["backlog_of": "elsewhere"],
            agentID: pane.agentID
        )
        #expect(result.isError && result.text.contains("this project's backlog only"))
    }
}
