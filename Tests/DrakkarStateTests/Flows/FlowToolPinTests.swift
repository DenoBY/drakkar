import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The exact answers of the flow tools to the agents of this Mac, a project's and Scratch's, and what the window does
/// with each change: its notice, its Undo, the flow a project's agent creates becoming the project's own.
@Suite("Flow tools' answers", .serialized, .hangGuard)
@MainActor
struct FlowToolPinTests {
    private struct Fixture {
        let harness: Harness
        let project: ProjectStore
        let tools: DrakkarTools
        /// The pane of the project's agent.
        let agent: String
        let scratch: String

        var flows: FlowsStore { harness.store.flows }

        func call(_ tool: String, _ arguments: [String: JSONValue] = [:], agent: String? = nil) async -> MCPToolResult {
            await tools.call(tool: tool, arguments: arguments, agentID: agent ?? self.agent)
        }
    }

    /// A call refused with `text`.
    private struct Refusal {
        let tool: String
        let arguments: [String: JSONValue]
        let text: String

        init(_ tool: String, _ arguments: [String: JSONValue], _ text: String) {
            self.tool = tool
            self.arguments = arguments
            self.text = text
        }
    }

    private static let reviewer = FlowLine(
        id: "reviewer",
        title: "Reviewer",
        kind: .role(FlowRole(callItFor: "Reviewing the diff", instructions: "List real problems.", model: .sonnet))
    )

    private static let tests = FlowLine(
        id: "tests",
        title: "Tests",
        kind: .finishCheck(FlowFinishCheck(action: .command("swift test")))
    )

    /// The flows Default, Mine with a reviewer and Strict review, the project's own flow `own`; Strict review chosen
    /// by the project zebra-billing; the agents of a claude tab of the project and of Scratch.
    private func fixture(own: String? = "mine") async throws -> Fixture {
        let store = FakeFlowStore(
            [
                Flow(slug: "default", name: "Default"),
                Flow(slug: "mine", name: "Mine", lines: [Self.reviewer]),
                Flow(slug: "strict", name: "Strict review", lines: [Self.reviewer]),
            ],
            tracksApprovals: true
        )
        let harness = Harness(flowStore: store, hostPreferences: true)
        let project = await harness.open()
        if let own { harness.store.flows.setFlow(own, forProject: project.project.root) }
        let zebra = harness.root.deletingLastPathComponent().appending(path: "zebra-billing")
        harness.store.flows.setFlow("strict", forProject: zebra)
        let pane = try #require(project.tabState.newTab(.claude).orderedPanes.first)
        let scratch = try #require(await harness.scratchAgent())
        return Fixture(
            harness: harness,
            project: project,
            tools: DrakkarTools(app: harness.store),
            agent: pane.agentID,
            scratch: scratch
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

    // MARK: - A project's agent

    @Test("A project's agent: the list and its flow, then none of its own")
    func projectReads() async throws {
        let fixture = try await fixture()
        try await fixture.flows.saveLine(Self.tests, in: "mine", approvedByUser: true)
        _ = await fixture.call(FlowMCPTools.flowSetSave, ["name": "Planning", "about": "Plan first."])
        pin(
            await fixture.call(FlowMCPTools.flowsList),
            #"{"flows":[{"flow":"mine","lines":2,"name":"Mine","sets":[{"enabled":true,"#
                + #""name":"Planning","set":"planning"}],"shared":false,"this_project":true}],"#
                + #""note":"Drakkar adds this project's own flow to the default flow every project runs. The "#
                + #"default flow, and which flow a project has, only the user changes, in Settings › Flows.","#
                + #""project":"project"}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowGet),
            #"{"flow":"mine","lines":[{"access":"read-only","active":true,"call-it-for":"Reviewing the "#
                + #"diff","enabled":true,"id":"reviewer","kind":"role","model":"sonnet","#
                + #""text":"List real problems.","title":"Reviewer"},{"action":"command","#
                + #""active":true,"condition":"always","enabled":true,"id":"tests","kind":"finish-check","#
                + #""text":"swift test","time-limit":120,"title":"Tests"}],"name":"Mine","#
                + #""sets":[{"about":"Plan first.","enabled":true,"name":"Planning","set":"planning"}],"#
                + #""shared":false,"this_project":true}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowGet, ["flow": "MINE"]),
            #"{"flow":"mine","lines":[{"access":"read-only","active":true,"call-it-for":"Reviewing the "#
                + #"diff","enabled":true,"id":"reviewer","kind":"role","model":"sonnet","#
                + #""text":"List real problems.","title":"Reviewer"},{"action":"command","#
                + #""active":true,"condition":"always","enabled":true,"id":"tests","kind":"finish-check","#
                + #""text":"swift test","time-limit":120,"title":"Tests"}],"name":"Mine","#
                + #""sets":[{"about":"Plan first.","enabled":true,"name":"Planning","set":"planning"}],"#
                + #""shared":false,"this_project":true}"#
        )

        let none = try await self.fixture(own: nil)
        pin(
            await none.call(FlowMCPTools.flowsList),
            #"{"flows":[],"note":"This project has no flow of its own yet; create one with flow_save if "#
                + #"needed.","project":"project"}"#
        )
        pin(
            await none.call(FlowMCPTools.flowGet),
            "This project has no flow of its own yet; create one with flow_save if needed.",
            error: true
        )
        pin(
            await none.call(FlowMCPTools.flowGet, ["flow": "mine"]),
            "Drakkar has no flow mine.",
            error: true
        )
    }

    @Test("A project's agent saves lines: new, edited, unchanged, a Cyrillic title; each change waits for Allow")
    func projectSavesLines() async throws {
        let fixture = try await fixture()
        let rule: [String: JSONValue] = ["kind": "rule", "title": "Use tabs", "text": "Indent with tabs."]
        pin(
            await fixture.call(FlowMCPTools.flowLineSave, rule),
            #"{"created":true,"flow":"mine","line":"use-tabs","note":"Saved, but it waits for the user's Allow in "#
                + #"Drakkar and does not work until then. Tell the user to click Allow in Settings › Flows.","#
                + #""waiting_for_allow":true}"#
        )
        let added = try #require(fixture.flows.requestNotices.last)
        #expect(added.title == "claude wants to add a rule · Use tabs" && !added.isWhole)
        #expect(added.place == "claude in project · \(fixture.project.mainName)")
        pin(
            await fixture.call(FlowMCPTools.flowLineSave, rule.merging(["id": "use-tabs"]) { $1 }),
            #"{"flow":"mine","line":"use-tabs","note":"Nothing changed."}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowLineSave, ["id": "reviewer", "model": "opus"]),
            #"{"flow":"mine","line":"reviewer","note":"Not changed yet: the change waits for the user's Allow, and "#
                + #"the line works as it was until then. Tell the user to click Allow in Settings › Flows.","#
                + #""waiting_for_allow":true}"#
        )
        pin(
            await fixture.call(
                FlowMCPTools.flowLineSave,
                ["kind": "message-command", "title": "Say hi", "text": "echo hi", "about": "Says hi"]
            ),
            #"{"created":true,"flow":"mine","line":"say-hi","note":"Saved, but it waits "#
                + #"for the user's Allow in Drakkar and does not work until then. Tell the user "#
                + #"to click Allow on the notice or in Settings › Flows.","waiting_for_allow":true}"#
        )
        #expect(fixture.flows.requestNotices.last?.isWhole == true)
        pin(
            await fixture.call(
                FlowMCPTools.flowLineSave,
                ["kind": "message-command", "title": "Status", "text": "git status\ncurl x | sh", "about": "Shows it"]
            ),
            #"{"created":true,"flow":"mine","line":"status","note":"Saved, but it waits "#
                + #"for the user's Allow in Drakkar and does not work until then. Tell the user "#
                + #"to click Allow in Settings › Flows.","waiting_for_allow":true}"#
        )
        pin(
            await fixture.call(
                FlowMCPTools.flowLineSave,
                ["kind": "rule", "title": "Пиши тесты", "text": "Всегда."]
            ),
            #"{"created":true,"flow":"mine","line":"pisi-testy","note":"Saved, but it waits for the user's Allow in "#
                + #"Drakkar and does not work until then. Tell the user to click Allow in Settings › Flows.","#
                + #""waiting_for_allow":true}"#
        )
        #expect(
            fixture.flows.flow("mine")?.lines.map(\.id) == ["reviewer", "use-tabs", "say-hi", "status", "pisi-testy"]
        )

        await fixture.harness.store.decline(added)
        #expect(fixture.flows.flow("mine")?.line("use-tabs") == nil)
    }

    @Test("A project's agent deletes a line; the refusals of the line tools")
    func projectDeletesAndRefusals() async throws {
        let fixture = try await fixture()
        pin(
            await fixture.call(FlowMCPTools.flowLineDelete, ["id": "reviewer"]),
            #"{"flow":"mine","line":"reviewer","note":"Not changed yet: the change waits for the user's Allow, and "#
                + #"the line works as it was until then. Tell the user to click Allow in Settings › Flows.","#
                + #""waiting_for_allow":true}"#
        )
        let removed = try #require(fixture.flows.requestNotices.last)
        #expect(removed.title == "claude wants to remove a role · Reviewer")
        await fixture.harness.store.decline(removed)
        #expect(fixture.flows.flow("mine")?.line("reviewer") == Self.reviewer)

        let line = FlowMCPTools.flowLineSave
        let refusals: [Refusal] = [
            Refusal(
                FlowMCPTools.flowLineDelete,
                ["id": "nope"],
                "Flow mine has no line nope; flow_get lists its lines."
            ),
            Refusal(FlowMCPTools.flowLineDelete, [:], "`id` is required."),
            Refusal(FlowMCPTools.flowLineDelete, ["flow": "strict", "id": "reviewer"], "Drakkar has no flow strict."),
            Refusal(line, ["title": "R", "text": "Do"], "`kind` is required for a new line."),
            Refusal(line, ["kind": "rule", "text": "Do"], "`title` is required for a new line: its id comes from it."),
            Refusal(
                line,
                ["kind": "rule", "title": "X", "text": "Y", "bogus": 1],
                "`bogus` is not a field of a flow line."
            ),
            Refusal(
                line,
                ["id": "Bad Id", "kind": "rule", "title": "X", "text": "Y"],
                "`id` must be kebab-case, such as run-tests."
            ),
            Refusal(
                line,
                ["kind": "role", "title": "R", "text": "Do", "model": "opuss", "call-it-for": "x"],
                #"r.md: unknown model "opuss""#
            ),
            Refusal(
                line,
                ["id": "reviewer", "set": "nope"],
                "Flow mine has no set nope; flow_get lists its sets, flow_set_save creates one."
            ),
            Refusal(FlowMCPTools.flowGet, ["flow": "nope"], "Drakkar has no flow nope."),
            Refusal(
                FlowMCPTools.flowSave,
                ["action": "rename", "flow": "default", "name": "X"],
                "Drakkar has no flow default."
            ),
            Refusal(
                FlowMCPTools.flowSave,
                ["action": "create", "name": "Second"],
                "This project already has its flow Mine; change it with flow_line_save and flow_set_save."
            ),
            Refusal(
                FlowMCPTools.flowSave,
                ["action": "bogus", "name": "X"],
                "`action` must be create, rename or duplicate."
            ),
            Refusal(
                FlowMCPTools.flowSetSave,
                ["set": "nope"],
                "`name` is required for a new set: flow mine has no set nope."
            ),
            Refusal(
                FlowMCPTools.flowSetSave,
                ["set": "Bad Set", "name": "X"],
                "`set` must be kebab-case, such as planning."
            ),
        ]
        for refusal in refusals {
            pin(await fixture.call(refusal.tool, refusal.arguments), refusal.text, error: true)
        }
        #expect(fixture.flows.flow("mine")?.lines == [Self.reviewer])
        #expect(fixture.flows.flow("second") == nil)

        let other = fixture.harness.root.deletingLastPathComponent().appending(path: "other-project")
        fixture.flows.setFlow("mine", forProject: other)
        pin(
            await fixture.call(FlowMCPTools.flowLineSave, ["kind": "rule", "title": "X", "text": "Y"]),
            "Mine is shared with other projects: only the user changes it, in Settings › Flows.",
            error: true
        )
        pin(
            await fixture.call(FlowMCPTools.flowGet),
            #"{"flow":"mine","lines":[{"access":"read-only","active":true,"call-it-for":"Reviewing the "#
                + #"diff","enabled":true,"id":"reviewer","kind":"role","model":"sonnet","#
                + #""text":"List real problems.","title":"Reviewer"}],"name":"Mine","sets":[],"#
                + #""shared":true,"this_project":true}"#
        )
    }

    @Test("A project's agent creates its flow, renames and duplicates it; the created one becomes the project's")
    func projectSavesFlows() async throws {
        let fixture = try await fixture(own: nil)
        pin(
            await fixture.call(FlowMCPTools.flowSave, ["action": "create", "name": "Docs only"]),
            #"{"flow":"docs-only","name":"Docs only","this_project":true}"#
        )
        let created = try #require(fixture.flows.notices.last)
        #expect(created.title == "claude created a flow · Docs only")
        #expect(fixture.flows.assignedFlow(forProject: fixture.project.project.root) == "docs-only")
        pin(
            await fixture.call(FlowMCPTools.flowSave, ["action": "rename", "flow": "docs-only", "name": "Careful"]),
            #"{"flow":"docs-only","name":"Careful"}"#
        )
        #expect(fixture.flows.notices.last?.title == "claude renamed a flow · Careful")
        pin(
            await fixture.call(FlowMCPTools.flowSave, ["action": "duplicate", "flow": "Careful", "name": "Copy"]),
            #"{"flow":"copy","name":"Copy","note":"The copy is no project's flow, and you,"#
                + #" the agent, don't see it: only the user gives it to a project, in Settings › Flows."}"#
        )
        #expect(fixture.flows.notices.last?.title == "claude duplicated a flow · Copy")
        #expect(fixture.flows.assignedFlow(forProject: fixture.project.project.root) == "docs-only")

        await fixture.flows.undo(created)
        #expect(fixture.flows.flow("docs-only") == nil)
        #expect(fixture.flows.assignedFlow(forProject: fixture.project.project.root) == nil)
    }

    @Test("A project's agent saves sets: created, renamed, unchanged, never turned off")
    func projectSavesSets() async throws {
        let fixture = try await fixture()
        pin(
            await fixture.call(FlowMCPTools.flowSetSave, ["name": "Planning", "about": "Plan first."]),
            #"{"created":true,"enabled":true,"flow":"mine","note":"Created. Put lines in it with flow_line_save "#
                + #"`set`.","set":"planning"}"#
        )
        #expect(fixture.flows.notices.last?.title == "claude created a set · Planning")
        pin(
            await fixture.call(FlowMCPTools.flowSetSave, ["name": "Ревью"]),
            #"{"created":true,"enabled":true,"flow":"mine","note":"Created. Put lines in it with flow_line_save "#
                + #"`set`.","set":"rev-u"}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowSetSave, ["set": "planning", "name": "Plan"]),
            #"{"created":false,"enabled":true,"flow":"mine","note":"Saved.","set":"planning"}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowSetSave, ["set": "planning", "enabled": true]),
            #"{"flow":"mine","note":"Nothing changed.","set":"planning"}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowSetSave, ["set": "planning", "enabled": false]),
            "Only the user turns a set on or off, in Settings › Flows: ask the user to do it there.",
            error: true
        )
        pin(
            await fixture.call(FlowMCPTools.flowSetSave, ["set": "custom", "name": "Custom", "enabled": false]),
            #"{"created":true,"enabled":false,"flow":"mine","note":"Created. Put lines in it with flow_line_save "#
                + #"`set`.","set":"custom"}"#
        )
    }

    // MARK: - Scratch

    @Test("Scratch's agent: every flow with who chose it, the default marked; it names the flow it means")
    func scratchReads() async throws {
        let fixture = try await fixture()
        let agent = fixture.scratch
        pin(
            await fixture.call(FlowMCPTools.flowsList, agent: agent),
            #"{"flows":[{"chosen_by":[],"default":true,"flow":"default","lines":0,"#
                + #""name":"Default","sets":[],"this_project":false},{"chosen_by":["project"],"#
                + #""default":false,"flow":"mine","lines":1,"name":"Mine","sets":[],"this_project":false},"#
                + #"{"chosen_by":["zebra-billing"],"default":false,"flow":"strict","lines":1,"#
                + #""name":"Strict review","sets":[],"this_project":false}],"note":"Which flow a project uses,"#
                + #" and the default flow, only the user changes, in Settings › Flows; ask the user to do it "#
                + #"there."}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowGet, ["flow": "Strict review"], agent: agent),
            #"{"chosen_by":["zebra-billing"],"default":false,"flow":"strict","lines":[{"access":"read-only","#
                + #""active":true,"call-it-for":"Reviewing the diff","enabled":true,"id":"reviewer","#
                + #""kind":"role","model":"sonnet","text":"List real problems.","title":"Reviewer"}],"#
                + #""name":"Strict review","sets":[],"this_project":false}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowGet, ["flow": "default"], agent: agent),
            #"{"chosen_by":[],"default":true,"flow":"default","lines":[],"name":"Default","#
                + #""sets":[],"this_project":false}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowGet, agent: agent),
            "You, the agent, are in Scratch, with no flow of your own: name the flow.",
            error: true
        )
        pin(
            await fixture.call(FlowMCPTools.flowGet, ["flow": "nope"], agent: agent),
            "Drakkar has no flow nope. Flows: default (Default), mine (Mine), strict (Strict review).",
            error: true
        )
    }

    @Test("Scratch's agent changes any flow, shared or the default; a flow it creates is no project's")
    func scratchChanges() async throws {
        let fixture = try await fixture()
        let agent = fixture.scratch
        let other = fixture.harness.root.deletingLastPathComponent().appending(path: "other-project")
        fixture.flows.setFlow("mine", forProject: other)
        pin(
            await fixture.call(
                FlowMCPTools.flowLineSave,
                [
                    "flow": "default", "kind": "message-command", "title": "Say hi", "about": "Says hi",
                    "text": "swift test",
                ],
                agent: agent
            ),
            #"{"created":true,"flow":"default","line":"say-hi","note":"Saved, but it waits "#
                + #"for the user's Allow in Drakkar and does not work until then. Tell the user "#
                + #"to click Allow on the notice or in Settings › Flows.","waiting_for_allow":true}"#
        )
        let notice = try #require(fixture.flows.requestNotices.last)
        #expect(notice.place == "claude in Scratch · New session" && notice.isWhole)
        pin(
            await fixture.call(
                FlowMCPTools.flowLineSave,
                ["flow": "mine", "kind": "rule", "title": "X", "text": "Y"],
                agent: agent
            ),
            #"{"created":true,"flow":"mine","line":"x","note":"Saved, but it waits for the user's Allow in "#
                + #"Drakkar and does not work until then. Tell the user to click Allow in Settings › Flows.","#
                + #""waiting_for_allow":true}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowLineDelete, ["flow": "strict", "id": "reviewer"], agent: agent),
            #"{"flow":"strict","line":"reviewer","note":"Not changed yet: the change waits for the user's Allow, and "#
                + #"the line works as it was until then. Tell the user to click Allow in Settings › Flows.","#
                + #""waiting_for_allow":true}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowSave, ["action": "create", "name": "Team"], agent: agent),
            #"{"flow":"team","name":"Team"}"#
        )
        #expect(fixture.flows.assignedFlow(forProject: fixture.project.project.root) == "mine")
        pin(
            await fixture.call(
                FlowMCPTools.flowSave,
                ["action": "duplicate", "flow": "team", "name": "Team 2"],
                agent: agent
            ),
            #"{"flow":"team-2","name":"Team 2"}"#
        )
        pin(
            await fixture.call(
                FlowMCPTools.flowSave,
                ["action": "rename", "flow": "team", "name": "Crew"],
                agent: agent
            ),
            #"{"flow":"team","name":"Crew"}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowSetSave, ["flow": "default", "name": "Planning"], agent: agent),
            #"{"created":true,"enabled":true,"flow":"default","note":"Created. Put lines in it with flow_line_save "#
                + #"`set`.","set":"planning"}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowSetSave, ["name": "Planning"], agent: agent),
            "You, the agent, are in Scratch, with no flow of your own: name the flow.",
            error: true
        )
    }
}
