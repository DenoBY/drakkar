import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarState

/// What the window runs in this Mac's workspaces reaches this Mac's host before an agent's tool call that the host
/// answers, and so does its end.
@Suite("What the window runs, as this Mac's host is told", .serialized, .hangGuard)
@MainActor
struct WorkspacesRunningToldTests {
    @Test("A setup, a full setup and a removal the window shows are told before the tool's call, then their end")
    func toldBeforeEachCall() async throws {
        let disk = try await DiskWorkspaces(repositories: ["repo"], hostPreferences: true, hostRunLog: true)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo("repo"))
        let pane = try #require(
            project.tabState.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        )
        let tools = DrakkarTools(app: disk.app)
        let engine = try #require(disk.played.engine.withLock { $0 })
        let setup = PathKey.normalized(try await disk.newWorkspace(in: project, type: "feature", name: "up").path)
        let full = PathKey.normalized(try await disk.newWorkspace(in: project, type: "feature", name: "full").path)
        let removed = PathKey.normalized(try await disk.newWorkspace(in: project, type: "feature", name: "gone").path)
        project.setups.running[setup] = "make up"
        project.setups.runningFull[full] = "make full"
        project.removals.removingWorktrees.insert(removed)

        _ = await tools.call(tool: DrakkarMCPTools.workspaceInfo, arguments: [:], agentID: pane.agentID)
        let now = await engine.runningNow()
        #expect(now.at(setup) == .command)
        #expect(now.at(full) == .fullSetup)
        #expect(now.at(removed) == .command)

        project.setups.running = [:]
        project.setups.runningFull = [:]
        project.removals.removingWorktrees = []
        _ = await tools.call(tool: DrakkarMCPTools.workspaceInfo, arguments: [:], agentID: pane.agentID)
        let after = await engine.runningNow()
        #expect([setup, full, removed].allSatisfy { after.at($0) == nil })
    }
}
