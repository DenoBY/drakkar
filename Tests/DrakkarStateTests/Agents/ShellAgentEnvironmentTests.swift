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
        let main = try #require(project.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first)
        let workspace = try #require(project.workspaces.first { !$0.isMain })
        let child = try #require(project.addTab(in: workspace.path, kind: .shell, start: nil).orderedPanes.first)
        let scratch = try #require(await fixture.harness.scratchAgent())

        #expect(await fixture.app.shellAgentEnvironment(ofPane: main.agentID) == ["MINE": "MINE-value"])
        #expect(await fixture.app.shellAgentEnvironment(ofPane: child.agentID) == ["MINE": "MINE-value"])
        #expect(await fixture.app.shellAgentEnvironment(ofPane: scratch).isEmpty)
        #expect(await fixture.app.shellAgentEnvironment(ofPane: UUID().uuidString.lowercased()).isEmpty)
        #expect(await fixture.app.shellAgentEnvironment(ofPane: "").isEmpty)
        store.stop()
    }
}
