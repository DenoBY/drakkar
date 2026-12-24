import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("The secrets /env gives a shell's claude", .hangGuard)
struct ShellAgentEnvironmentTests {
    private static let other = "/Users/dev/Projects/other"

    @Test("A pane gets only its own project's secrets, a workspace's those of its project; an unknown pane none")
    func ownProjectOnly() async throws {
        let fixture = try AutomationsFixture(repository: FakeRepository(workspaces: ["ws-3"]))
        let project = await fixture.harness.open()
        let root = project.project.root.path(percentEncoded: false)
        let store = fixture.connections
        for (name, bound) in [("MINE", root), ("THEIRS", Self.other)] {
            try await store.save(try Connection.secret(name: name), replacing: nil)
            try await store.setValue("\(name)-value", for: name, in: name)
            try await store.bind(connection: name, to: ConnectionBinding(projects: [bound]), notifying: false)
        }
        let main = try #require(
            project.tabState.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        )
        let workspace = try #require(project.workspaces.first { !$0.isMain })
        let child = try #require(
            project.tabState.addTab(in: workspace.path, kind: .shell, start: nil).orderedPanes.first
        )
        let scratch = try #require(await fixture.harness.scratchAgent())
        let scratchShell = fixture.app.scratch.newTab(.shell, on: nil)
        #expect(await eventually { scratchShell.pane?.command != nil })
        let shell = try #require(scratchShell.pane)

        #expect(await fixture.app.agentRuns.shellAgentEnvironment(ofPane: main.agentID) == ["MINE": "MINE-value"])
        #expect(await fixture.app.agentRuns.shellAgentEnvironment(ofPane: child.agentID) == ["MINE": "MINE-value"])
        #expect(await fixture.app.agentRuns.shellAgentEnvironment(ofPane: scratch).isEmpty)
        #expect(await fixture.app.agentRuns.shellAgentEnvironment(ofPane: shell.agentID).isEmpty)
        let environment = try #require(shell.command).environment
        #expect(environment["MINE"] == nil && environment["THEIRS"] == nil)
        #expect(await fixture.app.agentRuns.shellAgentEnvironment(ofPane: UUID().uuidString.lowercased()).isEmpty)
        #expect(await fixture.app.agentRuns.shellAgentEnvironment(ofPane: "").isEmpty)
        store.stop()
    }

    @Test("A pane's caller must run in the process session of that pane's terminal; a pane of no project has none")
    func paneSessionFromItsTerminal() async throws {
        let fixture = try AutomationsFixture(repository: FakeRepository())
        let project = await fixture.harness.open()
        let pane = try #require(
            project.tabState.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        )
        let other = try #require(
            project.tabState.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        )
        let scratch = try #require(await fixture.harness.scratchAgent())
        let terminals = SessionsOfPanes(sessions: [pane.id: 4242])
        fixture.app.agentRuns.paneTerminals = terminals

        #expect(fixture.app.agentRuns.shellPaneSession(ofPane: pane.agentID) == 4242)
        #expect(fixture.app.agentRuns.shellPaneSession(ofPane: other.agentID) == nil)
        #expect(fixture.app.agentRuns.shellPaneSession(ofPane: scratch) == nil)
        #expect(fixture.app.agentRuns.shellPaneSession(ofPane: "") == nil)
        fixture.connections.stop()
    }
}

private final class SessionsOfPanes: PaneTerminals {
    let sessions: [UUID: Int32]

    init(sessions: [UUID: Int32]) {
        self.sessions = sessions
    }

    func processSession(ofPane id: UUID) -> Int32? {
        sessions[id]
    }
}
