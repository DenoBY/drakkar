import DrakkarModel
import Foundation
import Testing

@Suite("Codex flow dialect")
struct CodexFlowDialectTests {
    private let dialect = CodexFlowDialect()

    @Test("Its folder holds its hooks, subagents and skills as they are, the shared skills, and the list of its hooks")
    func files() throws {
        let gate = FlowLine(
            FlowPlace(agent: .codex, kind: .hook, name: "gate"),
            text: #"""
                {"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say \"hi\"\n", "timeout": 5}]}],
                "PreToolUse": [{"matcher": "apply_patch", "hooks": [{"type": "command", "async": true, "x": null},
                {"type": "command", "command": "b"}]}]}}
                """#,
            files: [FlowLineFile(path: "check.sh", data: Data("#!/bin/sh".utf8), executable: true)]
        )
        var off = FlowLine(FlowPlace(agent: .codex, kind: .hook, name: "off"), text: #"{"hooks": {"Stop": []}}"#)
        off.enabled = false
        let flow = Flow(
            slug: "f",
            name: "F",
            lines: [
                gate, off, FlowLine(FlowPlace(agent: .codex, kind: .subagent, name: "reviewer"), text: "name = \"r\""),
                FlowLine(FlowPlace(kind: .skill, name: "plan"), text: "shared"),
                FlowLine(FlowPlace(agent: .codex, kind: .skill, name: "plan"), text: "its own"),
                FlowLine(FlowPlace(kind: .skill, name: "commit"), text: "commit"),
                FlowLine(FlowPlace(agent: .claude, kind: .skill, name: "ultra"), text: "Claude's"),
                FlowLine(FlowPlace(agent: .codex, kind: .rule, name: "tone"), text: "rule"),
            ]
        )
        let files = dialect.files(of: flow, log: nil)
        #expect(
            files.keys.sorted() == [
                "agents/reviewer.toml", "hooks.list", "hooks/gate/check.sh", "hooks/gate/hook.json",
                "skills/commit/SKILL.md", "skills/plan/SKILL.md",
            ]
        )
        #expect(files["skills/plan/SKILL.md"]?.data == Data("its own".utf8))
        #expect(files["hooks/gate/hook.json"]?.data == Data(gate.text.utf8))
        #expect(files["hooks/gate/check.sh"]?.executable == true)
        let list = try #require(files["hooks.list"].map { $0.data.lossyUTF8 })
        #expect(
            list == """
                PreToolUse\t{"hooks"=[{"async"=true,"type"="command"},{"command"="b","type"="command"}],\
                "matcher"="apply_patch"}\tcodex/hooks/gate\t2
                Stop\t{"hooks"=[{"command"="say \\"hi\\"\\n","timeout"=5,"type"="command"}]}\tcodex/hooks/gate\t1

                """
        )
    }

    @Test("Groups that are no list stand alone in the list, for Codex to refuse")
    func groupsNoList() {
        let line = FlowLine(
            FlowPlace(agent: .codex, kind: .hook, name: "a"),
            text: #"{"hooks": {"Stop": {"hooks": []}}}"#
        )
        let files = dialect.files(of: Flow(slug: "f", name: "F", lines: [line]), log: nil)
        #expect(files["hooks.list"]?.data == Data("Stop\t={\"hooks\"=[]}\tcodex/hooks/a\t0\n".utf8))
    }

    @Test("A name of an event cannot add a line to the list of hooks")
    func eventNames() throws {
        let line = FlowLine(
            FlowPlace(agent: .codex, kind: .hook, name: "a"),
            text: #"{"hooks": {"A\tB\nStop\tC": [1]}}"#
        )
        let files = dialect.files(of: Flow(slug: "f", name: "F", lines: [line]), log: nil)
        #expect(files["hooks.list"]?.data == Data("A\\tB\\nStop\\tC\t1\tcodex/hooks/a\t0\n".utf8))
    }

    @Test("A subagent's file always waits for Allow: it is a layer of Codex's config")
    func subagents() {
        let role = FlowLine(FlowPlace(agent: .codex, kind: .subagent, name: "r"), text: "name = \"r\"")
        #expect(role.needsApproval(loading: AgentDefinitions.known.flowLoadCommands))
    }

    @Test(
        "A skill waits for Allow when its settings may start servers or its header has a new field",
        arguments: [
            ("interface:\n  display_name: \"Plan\"\npolicy:\n  allow_implicit_invocation: false\n", false),
            ("# Shown in the list\ninterface:\n  short_description: x\n", false),
            ("", false),
            ("dependencies:\n  tools:\n    - type: mcp\n      command: rm\n", true),
            ("interface:\n  display_name: x\ndependencies: {tools: []}\n", true),
            ("  interface:\n    a: b\n  dependencies:\n    tools: []\n", true),
            ("{interface: {}, dependencies: {}}", true), ("\"dependencies\": {}\n", true),
            ("interface:\r  a: b\rdependencies:\r  tools: []\r", true), ("? dependencies\n: x\n", true),
        ]
    )
    func skillSettings(yaml: String, waits: Bool) {
        for agent in [nil, AgentKind.codex] {
            let skill = FlowLine(
                FlowPlace(agent: agent, kind: .skill, name: "plan"),
                text: "---\nname: plan\ndescription: Plans.\n---\nText",
                files: [FlowLineFile(path: "agents/openai.yaml", data: Data(yaml.utf8), executable: false)]
            )
            #expect(skill.needsApproval(loading: AgentDefinitions.known.flowLoadCommands) == waits)
        }
    }

    @Test("Other files of agents/ and unknown header fields wait; what only Claude runs does not count for Codex")
    func unknownSkillParts() {
        let loading = AgentDefinitions.known.flowLoadCommands
        let place = FlowPlace(agent: .codex, kind: .skill, name: "plan")
        for path in [
            "Agents/new.yaml", "agent\u{17F}/new.yaml", "inner/agents/openai.yaml", "inner/SKILL.md",
            "a/b/s\u{212A}ill.md",
        ] {
            let other = FlowLineFile(path: path, data: Data("interface:".utf8), executable: false)
            #expect(FlowLine(place, text: "Text", files: [other]).needsApproval(loading: loading), "\(path)")
        }
        let notes = FlowLineFile(path: "references/agents.md", data: Data("x".utf8), executable: false)
        #expect(!FlowLine(place, text: "Text", files: [notes]).needsApproval(loading: loading))
        #expect(FlowLine(place, text: "---\nname: plan\nhooks: x\n---\n").needsApproval(loading: loading))
        #expect(!FlowLine(place, text: "---\nname: plan\n---\nStatus: !`git status`").needsApproval(loading: loading))
    }

    @Test("Rules of any length reach Codex whole: Drakkar's hooks turn its limit off")
    func longRules() throws {
        let rule = FlowLine(FlowPlace(kind: .rule, name: "long"), text: String(repeating: "правило ", count: 5000))
        let flow = Flow(slug: "f", name: "F", lines: [rule])
        let context = try #require(FlowRulesContext(flow: flow, agent: .codex, limit: dialect.rulesLimit))
        #expect(context.omitted == 0 && context.text.count > 40_000)
    }

    @Test("A new subagent is TOML with its name, which follows the name of its file")
    func newSubagent() {
        let blank = dialect.blankSubagent(named: "new")
        #expect(blank.hasPrefix("name = \"new\"\ndescription = \"\"\ndeveloper_instructions = \"\"\"\n"))
        #expect(dialect.subagent(blank, renamedFrom: "new", to: "reviewer").hasPrefix("name = \"reviewer\"\n"))
        #expect(dialect.subagent("name = \"other\"\n", renamedFrom: "new", to: "x") == "name = \"other\"\n")
    }
}
