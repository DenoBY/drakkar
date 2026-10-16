import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@Suite("Flow tools")
@MainActor
struct FlowToolBrokerTests {
    private struct Fixture {
        let harness: Harness
        let project: ProjectStore
        let tools: DrakkarTools
        /// The pane of the calling agent.
        let agent: String

        var flows: FlowsStore { harness.store.flows }

        func call(_ tool: String, _ arguments: [String: LSPAny] = [:], agent: String? = nil) async -> MCPToolResult {
            await tools.call(tool: tool, arguments: arguments, agentID: agent ?? self.agent)
        }
    }

    private static let reviewer = FlowLine(
        id: "reviewer",
        title: "Reviewer",
        kind: .role(FlowRole(callItFor: "Reviewing the diff", instructions: "List real problems.", model: .sonnet))
    )

    private func fixture() async throws -> Fixture {
        let store = FakeFlowStore(
            [
                Flow(slug: "default", name: "Default"),
                Flow(slug: "strict", name: "Strict review", lines: [Self.reviewer]),
            ],
            tracksApprovals: true
        )
        let harness = Harness(flowStore: store)
        let project = await harness.open()
        let pane = try #require(project.newTab(.claude).orderedPanes.first)
        return Fixture(harness: harness, project: project, tools: DrakkarTools(app: harness.store), agent: pane.agentID)
    }

    private func json(_ result: MCPToolResult) throws -> LSPAny {
        try JSONDecoder().decode(LSPAny.self, from: Data(result.text.utf8))
    }

    @Test("Both tool sets are listed and each call goes to its own broker")
    func dispatch() async throws {
        let fixture = try await fixture()
        let names = Set(await fixture.tools.tools().map(\.name))
        #expect(names.isSuperset(of: FlowMCPTools.names) && names.isSuperset(of: DrakkarMCPTools.names))

        let list = await fixture.call(FlowMCPTools.flowsList)
        #expect(!list.isError, "\(list.text)")
        let flows = try #require(try json(list)["flows"]?.arrayValue)
        #expect(flows.compactMap { $0["flow"]?.stringValue } == ["default", "strict"])
        #expect(flows.first?["this_project"]?.boolValue == true)

        let info = await fixture.call(DrakkarMCPTools.workspaceInfo)
        #expect(!info.isError && info.text.contains("\"workspace\":\"main\""))

        let get = await fixture.call(FlowMCPTools.flowGet, ["flow": "Strict review"])
        let line = try #require(try json(get)["lines"]?.arrayValue?.first)
        #expect(line["id"]?.stringValue == "reviewer" && line["model"]?.stringValue == "sonnet")
        #expect(line["text"]?.stringValue == "List real problems.")
    }

    @Test("An unknown pane, bad arguments and a missing flow give error results; nothing changes")
    func errors() async throws {
        let fixture = try await fixture()
        let stranger = await fixture.call(
            FlowMCPTools.flowLineSave,
            ["kind": "rule", "title": "X", "text": "Y"],
            agent: "pane-x"
        )
        #expect(stranger.isError && stranger.text.contains("no pane pane-x"))
        let bad = await fixture.call(
            FlowMCPTools.flowLineSave,
            ["kind": "role", "title": "R", "text": "Do", "model": "opuss", "call-it-for": "x"]
        )
        #expect(bad.isError && bad.text.contains("unknown model \"opuss\""), "\(bad.text)")
        let unknown = await fixture.call(FlowMCPTools.flowGet, ["flow": "nope"])
        #expect(unknown.isError && unknown.text.contains("strict (Strict review)"))
        let noKind = await fixture.call(FlowMCPTools.flowLineSave, ["title": "R", "text": "Do"])
        #expect(noKind.isError && noKind.text.contains("`kind` is required"))
        #expect(fixture.flows.flow("default")?.lines.isEmpty == true)
        #expect(fixture.flows.notices.isEmpty)
    }

    @Test("A command line from a tool waits for Allow, with a notice offering Allow; Allow lets it run")
    func commandWaits() async throws {
        let fixture = try await fixture()
        let result = await fixture.call(
            FlowMCPTools.flowLineSave,
            ["kind": "finish-check", "title": "Say hi", "action": "command", "text": "echo hi"]
        )
        #expect(!result.isError, "\(result.text)")
        #expect(try json(result)["waiting_for_allow"]?.boolValue == true)
        #expect(fixture.flows.isAwaitingApproval("say-hi", in: "default"))
        let notice = try #require(fixture.flows.notices.first)
        #expect(notice.title == "claude added a check · echo hi")
        #expect(notice.detail.hasPrefix("Default · waits for you · claude in "))
        #expect(notice.awaitsAllow && notice.line == "say-hi" && notice.flow == "default")
        #expect(notice.agent == .claude && notice.detail.contains("· claude in "))
        let author = fixture.flows.waitingAuthor(of: "say-hi", in: "default")
        #expect(author == "claude")
        #expect(FlowsPage.waitingText(author: author) == "added by claude · waiting for Allow")
        #expect(FlowsPage.waitingText(author: nil) == "changed outside Drakkar · waiting for Allow")
        let window = try #require(fixture.harness.store.window(of: fixture.project))
        #expect(fixture.flows.notices(in: window) == [notice])

        await fixture.flows.allow(notice)
        #expect(!fixture.flows.isAwaitingApproval("say-hi", in: "default"))
        #expect(fixture.flows.notices.isEmpty)
    }

    @Test("A rule applies at once; Undo takes a new line away and puts a changed one back")
    func undo() async throws {
        let fixture = try await fixture()
        _ = await fixture.call(
            FlowMCPTools.flowLineSave,
            ["kind": "rule", "title": "Use tabs", "text": "Indent with tabs."]
        )
        let added = try #require(fixture.flows.notices.last)
        #expect(added.title == "claude added a rule · Use tabs" && !added.awaitsAllow)
        #expect(fixture.flows.flow("default")?.line("use-tabs") != nil)
        await fixture.flows.undo(added)
        #expect(fixture.flows.flow("default")?.line("use-tabs") == nil)

        let model = await fixture.call(
            FlowMCPTools.flowLineSave,
            ["flow": "strict", "id": "reviewer", "model": "opus"]
        )
        #expect(!model.isError, "\(model.text)")
        let changed = try #require(fixture.flows.notices.last)
        #expect(changed.title == "Strict review · Reviewer now on Opus")
        guard case .role(let role) = fixture.flows.flow("strict")?.line("reviewer")?.kind else {
            Issue.record("not a role")
            return
        }
        #expect(role.model == .opus && role.instructions == "List real problems.")
        await fixture.flows.undo(changed)
        #expect(fixture.flows.flow("strict")?.line("reviewer") == Self.reviewer)

        _ = await fixture.call(FlowMCPTools.flowLineDelete, ["flow": "strict", "id": "reviewer"])
        #expect(fixture.flows.flow("strict")?.lines.isEmpty == true)
        await fixture.flows.undo(try #require(fixture.flows.notices.last))
        #expect(fixture.flows.flow("strict")?.line("reviewer") == Self.reviewer)
    }

    @Test("Flows: create, project flow and default, each undone")
    func flowChanges() async throws {
        let fixture = try await fixture()
        let created = await fixture.call(FlowMCPTools.flowSave, ["action": "create", "name": "Docs only"])
        #expect(!created.isError, "\(created.text)")
        #expect(fixture.flows.notices.last?.title == "New flow · Docs only")
        #expect(fixture.flows.flow("docs-only") != nil)

        _ = await fixture.call(FlowMCPTools.projectFlowSet, ["flow": "Docs only"])
        let root = fixture.harness.root
        #expect(fixture.flows.assignedFlow(forProject: root) == "docs-only")
        #expect(fixture.flows.notices.last?.title.hasSuffix("now used in \(fixture.project.project.name)") == true)
        await fixture.flows.undo(try #require(fixture.flows.notices.last))
        #expect(fixture.flows.assignedFlow(forProject: root) == nil)

        _ = await fixture.call(FlowMCPTools.flowSetDefault, ["flow": "strict"])
        #expect(fixture.harness.store.settings.defaultFlow == "strict")
        await fixture.flows.undo(try #require(fixture.flows.notices.last))
        #expect(fixture.harness.store.settings.defaultFlow == "default")

        await fixture.flows.undo(try #require(fixture.flows.notices.first { $0.title == "New flow · Docs only" }))
        #expect(fixture.flows.flow("docs-only") == nil)
    }

    @Test("✻ Edit with claude opens a claude tab in the main checkout that asks about the flow; needs a window")
    func editWithClaude() async throws {
        let harness = Harness(flowStore: FakeFlowStore([Flow(slug: "default", name: "Default")]))
        await harness.store.start(launchDirectory: nil)
        #expect(!harness.store.hasProjectWindow)
        let project = await harness.store.open(harness.root)
        #expect(harness.store.hasProjectWindow)

        let tab = project.startFlowEditor(flowName: "Mine")
        #expect(project.title(of: tab) == "flow: Mine")
        #expect(project.workspace(of: tab).isMain)
        let pane = try #require(tab.orderedPanes.first)
        #expect(pane.kind == .claude)
        #expect(await eventually { pane.command != nil })
        #expect(pane.command?.command?.contains("Help me change the Drakkar flow “Mine”: show what it has now") == true)
    }
}
