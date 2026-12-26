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

    private static let reviewer = FlowLine.subagent("reviewer", title: "Reviewer", "List real problems.")
    private static let tests = FlowLine.hook("tests", title: "Tests", "swift test")

    /// The two lines as `flow_get` shows them while they work.
    private static let reviewerShown =
        #"{"active":true,"enabled":true,"files":[{"path":"claude/agents/reviewer.md","text":"---\nname: reviewer\n"#
        + #"description: Reviewing the diff\nmodel: sonnet\n---\n\nList real problems.\n"}],"name":"Reviewer","#
        + #""path":"claude/agents/reviewer.md"}"#
    private static let testsShown =
        #"{"active":true,"enabled":true,"files":[{"path":"claude/hooks/tests/hook.json","text":"{\"hooks\": "#
        + #"{\"Stop\": [{\"hooks\": [{\"type\": \"command\", \"command\": \"swift test\"}]}]}}\n"}],"#
        + #""name":"Tests","path":"claude/hooks/tests"}"#

    /// The answer to a new line `line` of the flow `flow`, waiting for Allow.
    private static func added(_ line: String, in flow: String = "mine") -> String {
        #"{"created":true,"flow":"\#(flow)","line":"\#(line)","note":"Saved, but it waits for the user's Allow in "#
            + #"Drakkar and does not work until then. Tell the user to click Allow in Settings › Flows.","#
            + #""waiting_for_allow":true}"#
    }

    /// The answer to a change of the line `line` of the flow `flow` that waits for Allow.
    private static func asked(_ line: String, in flow: String = "mine") -> String {
        #"{"flow":"\#(flow)","line":"\#(line)","note":"Not changed yet: the change waits for the user's Allow, and "#
            + #"the line works as it was until then. Tell the user to click Allow in Settings › Flows.","#
            + #""waiting_for_allow":true}"#
    }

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
        _ = await fixture.call(FlowMCPTools.flowGroupSave, ["name": "Planning", "about": "Plan first."])
        pin(
            await fixture.call(FlowMCPTools.flowsList),
            #"{"flows":[{"flow":"mine","groups":[{"enabled":true,"group":"planning","name":"Planning"}],"lines":2,"#
                + #""name":"Mine","shared":false,"this_project":true}],"#
                + #""note":"Drakkar adds this project's own flow to the default flow every project runs. The "#
                + #"default flow, and which flow a project has, only the user changes, in Settings › Flows.","#
                + #""project":"project"}"#
        )
        let shown =
            #"{"flow":"mine","groups":[{"about":"Plan first.","enabled":true,"group":"planning","name":"Planning"}],"#
            + #""lines":[\#(Self.reviewerShown),\#(Self.testsShown)],"name":"Mine","shared":false,"this_project":true}"#
        pin(await fixture.call(FlowMCPTools.flowGet), shown)
        pin(await fixture.call(FlowMCPTools.flowGet, ["flow": "MINE"]), shown)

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

    @Test("A project's agent saves files: a new line, unchanged, edited, a script; each change waits for Allow")
    func projectSavesFiles() async throws {
        let fixture = try await fixture()
        let rule: [String: JSONValue] = [
            "path": "rules/use-tabs.md", "name": "Use tabs", "text": "Indent with tabs.",
        ]
        pin(await fixture.call(FlowMCPTools.flowFileSave, rule), Self.added("rules/use-tabs.md"))
        let added = try #require(fixture.flows.requestNotices.last)
        #expect(added.title == "Claude wants to add a rule · Use tabs" && !added.isWhole)
        #expect(added.place == "Claude in project · \(fixture.project.mainName)")
        pin(
            await fixture.call(FlowMCPTools.flowFileSave, rule),
            #"{"flow":"mine","line":"rules/use-tabs.md","note":"Nothing changed."}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowFileSave, ["path": "claude/agents/reviewer.md", "about": "Strict"]),
            Self.asked(Self.reviewer.id)
        )
        let hook: [String: JSONValue] = [
            "path": "claude/hooks/say-hi/hook.json", "name": "Say hi", "about": "Says hi",
            "text": .string(FlowLine.hookText(at: "Stop", "sh hi.sh")),
        ]
        pin(await fixture.call(FlowMCPTools.flowFileSave, hook), Self.added("claude/hooks/say-hi"))
        #expect(fixture.flows.requestNotices.last?.title == "Claude wants to add a hook · Say hi")
        pin(
            await fixture.call(FlowMCPTools.flowFileSave, ["path": "claude/hooks/say-hi/hi.sh", "text": "echo hi"]),
            Self.added("claude/hooks/say-hi").replacing(#""created":true"#, with: #""created":false"#)
        )
        #expect(
            fixture.flows.flow("mine")?.lines.map(\.id)
                == [Self.reviewer.id, "rules/use-tabs.md", "claude/hooks/say-hi"]
        )

        await fixture.harness.store.decline(added)
        #expect(fixture.flows.flow("mine")?.line("rules/use-tabs.md") == nil)
    }

    @Test("A project's agent deletes a line; the refusals of the file tools")
    func projectDeletesAndRefusals() async throws {
        let fixture = try await fixture()
        pin(
            await fixture.call(FlowMCPTools.flowFileDelete, ["path": .string(Self.reviewer.id)]),
            Self.asked(Self.reviewer.id)
        )
        let removed = try #require(fixture.flows.requestNotices.last)
        #expect(removed.title == "Claude wants to remove a subagent · Reviewer")
        await fixture.harness.store.decline(removed)
        #expect(fixture.flows.flow("mine")?.line(Self.reviewer.id) == Self.reviewer)

        for refusal in Self.fileRefusals + Self.flowRefusals {
            pin(await fixture.call(refusal.tool, refusal.arguments), refusal.text, error: true)
        }
        #expect(fixture.flows.flow("mine")?.lines == [Self.reviewer])
        #expect(fixture.flows.flow("second") == nil)

        let other = fixture.harness.root.deletingLastPathComponent().appending(path: "other-project")
        fixture.flows.setFlow("mine", forProject: other)
        pin(
            await fixture.call(FlowMCPTools.flowFileSave, ["path": "rules/x.md", "text": "Y"]),
            "Mine is shared with other projects: only the user changes it, in Settings › Flows.",
            error: true
        )
        pin(
            await fixture.call(FlowMCPTools.flowGet),
            #"{"flow":"mine","groups":[],"lines":[\#(Self.reviewerShown)],"name":"Mine","shared":true,"#
                + #""this_project":true}"#
        )
    }

    private static let fileRefusals: [Refusal] = {
        let save = FlowMCPTools.flowFileSave
        let delete = FlowMCPTools.flowFileDelete
        let places =
            " is not a place in a flow: use rules/<name>.md, skills/<name>/…, or a folder of one agent "
            + "(claude/rules, skills, agents, hooks)."
        return [
            Refusal(delete, ["path": "rules/nope.md"], "Flow mine has no rules/nope.md; flow_get lists its files."),
            Refusal(delete, [:], "`path` is required."),
            Refusal(delete, ["flow": "strict", "path": .string(reviewer.id)], "Drakkar has no flow strict."),
            Refusal(save, ["text": "Do"], "`path` is required."),
            Refusal(save, ["path": "rules/x.md"], "`text` is required for a new line."),
            Refusal(
                save,
                ["path": "rules/x.md", "text": "Y", "bogus": 1],
                "`bogus` is not an argument of flow_file_save."
            ),
            Refusal(
                save,
                ["path": "rules/Bad Id.md", "text": "Y"],
                "Bad Id is not a name in a flow: use kebab-case, such as run-tests."
            ),
            Refusal(save, ["path": "rules/../x.md", "text": "Y"], "rules/../x.md" + places),
            Refusal(save, ["path": "hooks/x/hook.json", "text": "{}"], "hooks/x/hook.json" + places),
            Refusal(
                save,
                ["path": "claude/hooks/x/hook.json", "text": "{}"],
                "`name` and `about` are required for new hooks: what they do, in plain words, for the user."
            ),
            Refusal(
                save,
                ["path": "claude/hooks/x/hook.json", "text": "{}", "name": "X", "about": "Does x"],
                #"claude/hooks/x/hook.json: not JSON with an object "hooks"."#
            ),
            Refusal(
                save,
                ["path": "claude/hooks/x/x.sh", "text": "ls"],
                "Save claude/hooks/x/hook.json first: it makes the line claude/hooks/x/x.sh belongs to."
            ),
            Refusal(
                save,
                ["path": "skills/x/SKILL.md", "text": "---\nname: x\nmodel: opus\n---\nDo."],
                #"skills/x/SKILL.md is for every agent, and the field "model" is not in the standard skill format: "#
                    + "leave it out, or save the skill in the folder of the agent it is for."
            ),
            Refusal(
                save,
                ["path": .string(reviewer.id), "group": "nope"],
                "The flow has no group nope; flow_get lists its groups, flow_group_save creates one."
            ),
        ]
    }()

    private static let flowRefusals = [
        Refusal(FlowMCPTools.flowGet, ["flow": "nope"], "Drakkar has no flow nope."),
        Refusal(
            FlowMCPTools.flowSave,
            ["action": "rename", "flow": "default", "name": "X"],
            "Drakkar has no flow default."
        ),
        Refusal(
            FlowMCPTools.flowSave,
            ["action": "create", "name": "Second"],
            "This project already has its flow Mine; change it with flow_file_save and flow_group_save."
        ),
        Refusal(
            FlowMCPTools.flowSave,
            ["action": "bogus", "name": "X"],
            "`action` must be create, rename or duplicate."
        ),
        Refusal(
            FlowMCPTools.flowGroupSave,
            ["group": "nope"],
            "`name` is required for a new group: flow mine has no group nope."
        ),
        Refusal(
            FlowMCPTools.flowGroupSave,
            ["group": "Bad Group", "name": "X"],
            "`group` must be kebab-case, such as planning."
        ),
        Refusal(
            "flow_line_save",
            ["id": "reviewer"],
            "This tool is gone: a flow is a folder of files now. Use flow_file_save; flow_get shows the files."
        ),
    ]

    @Test("A project's agent creates its flow, renames and duplicates it; the created one becomes the project's")
    func projectSavesFlows() async throws {
        let fixture = try await fixture(own: nil)
        pin(
            await fixture.call(FlowMCPTools.flowSave, ["action": "create", "name": "Docs only"]),
            #"{"flow":"docs-only","name":"Docs only","this_project":true}"#
        )
        let created = try #require(fixture.flows.notices.last)
        #expect(created.title == "Claude created a flow · Docs only")
        #expect(fixture.flows.assignedFlow(forProject: fixture.project.project.root) == "docs-only")
        pin(
            await fixture.call(FlowMCPTools.flowSave, ["action": "rename", "flow": "docs-only", "name": "Careful"]),
            #"{"flow":"docs-only","name":"Careful"}"#
        )
        #expect(fixture.flows.notices.last?.title == "Claude renamed a flow · Careful")
        pin(
            await fixture.call(FlowMCPTools.flowSave, ["action": "duplicate", "flow": "Careful", "name": "Copy"]),
            #"{"flow":"copy","name":"Copy","note":"The copy is no project's flow, and you,"#
                + #" the agent, don't see it: only the user gives it to a project, in Settings › Flows."}"#
        )
        #expect(fixture.flows.notices.last?.title == "Claude duplicated a flow · Copy")
        #expect(fixture.flows.assignedFlow(forProject: fixture.project.project.root) == "docs-only")

        await fixture.flows.undo(created)
        #expect(fixture.flows.flow("docs-only") == nil)
        #expect(fixture.flows.assignedFlow(forProject: fixture.project.project.root) == nil)
    }

    @Test("A project's agent saves groups: created, renamed, unchanged, never turned off")
    func projectSavesGroups() async throws {
        let fixture = try await fixture()
        let created = { (group: String, enabled: Bool) in
            #"{"created":true,"enabled":\#(enabled),"flow":"mine","group":"\#(group)","#
                + #""note":"Created. Put lines in it with flow_file_save `group`."}"#
        }
        pin(
            await fixture.call(FlowMCPTools.flowGroupSave, ["name": "Planning", "about": "Plan first."]),
            created("planning", true)
        )
        #expect(fixture.flows.notices.last?.title == "Claude created a group · Planning")
        pin(await fixture.call(FlowMCPTools.flowGroupSave, ["name": "Ревью"]), created("rev-u", true))
        pin(
            await fixture.call(FlowMCPTools.flowGroupSave, ["group": "planning", "name": "Plan"]),
            #"{"created":false,"enabled":true,"flow":"mine","group":"planning","note":"Saved."}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowGroupSave, ["group": "planning", "enabled": true]),
            #"{"flow":"mine","group":"planning","note":"Nothing changed."}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowGroupSave, ["group": "planning", "enabled": false]),
            "Only the user turns a group on or off, in Settings › Flows: ask the user to do it there.",
            error: true
        )
        pin(
            await fixture.call(FlowMCPTools.flowGroupSave, ["group": "custom", "name": "Custom", "enabled": false]),
            created("custom", false)
        )
    }

    // MARK: - Scratch

    @Test("Scratch's agent: every flow with who chose it, the default marked; it names the flow it means")
    func scratchReads() async throws {
        let fixture = try await fixture()
        let agent = fixture.scratch
        pin(
            await fixture.call(FlowMCPTools.flowsList, agent: agent),
            #"{"flows":[{"chosen_by":[],"default":true,"flow":"default","groups":[],"lines":0,"#
                + #""name":"Default","this_project":false},{"chosen_by":["project"],"#
                + #""default":false,"flow":"mine","groups":[],"lines":1,"name":"Mine","this_project":false},"#
                + #"{"chosen_by":["zebra-billing"],"default":false,"flow":"strict","groups":[],"lines":1,"#
                + #""name":"Strict review","this_project":false}],"note":"Which flow a project uses,"#
                + #" and the default flow, only the user changes, in Settings › Flows; ask the user to do it "#
                + #"there."}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowGet, ["flow": "Strict review"], agent: agent),
            #"{"chosen_by":["zebra-billing"],"default":false,"flow":"strict","groups":[],"lines":["#
                + Self.reviewerShown + #"],"name":"Strict review","this_project":false}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowGet, ["flow": "default"], agent: agent),
            #"{"chosen_by":[],"default":true,"flow":"default","groups":[],"lines":[],"name":"Default","#
                + #""this_project":false}"#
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
                FlowMCPTools.flowFileSave,
                ["flow": "default", "path": "rules/tabs.md", "name": "Tabs", "text": "Indent with tabs."],
                agent: agent
            ),
            Self.added("rules/tabs.md", in: "default")
        )
        let notice = try #require(fixture.flows.requestNotices.last)
        #expect(notice.place == "Claude in Scratch · New session" && !notice.isWhole)
        pin(
            await fixture.call(
                FlowMCPTools.flowFileSave,
                ["flow": "mine", "path": "rules/x.md", "text": "Y"],
                agent: agent
            ),
            Self.added("rules/x.md")
        )
        pin(
            await fixture.call(
                FlowMCPTools.flowFileDelete,
                ["flow": "strict", "path": .string(Self.reviewer.id)],
                agent: agent
            ),
            Self.asked(Self.reviewer.id, in: "strict")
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
            await fixture.call(FlowMCPTools.flowGroupSave, ["flow": "default", "name": "Planning"], agent: agent),
            #"{"created":true,"enabled":true,"flow":"default","group":"planning","#
                + #""note":"Created. Put lines in it with flow_file_save `group`."}"#
        )
        pin(
            await fixture.call(FlowMCPTools.flowGroupSave, ["name": "Planning"], agent: agent),
            "You, the agent, are in Scratch, with no flow of your own: name the flow.",
            error: true
        )
    }
}
