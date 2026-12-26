import DrakkarModel
import Foundation
import Testing

@Suite("Flow tool arguments")
struct FlowToolArgumentsTests {
    private static let hookText = #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "sh check.sh"}]}]}}"#
    private static let hook = FlowLine(
        FlowPlace(agent: .claude, kind: .hook, name: "gate"),
        title: "Gate",
        about: "Runs the tests",
        text: hookText,
        files: [FlowLineFile(path: "check.sh", data: Data("#!/bin/sh\n".utf8))]
    )
    private static let flow = Flow(
        slug: "mine",
        name: "Mine",
        lines: [hook, FlowLine(FlowPlace(kind: .rule, name: "tone"), text: "Be brief.")],
        groups: [FlowGroup(id: "review", name: "Review", enabled: false)]
    )

    private static func answers(requests: [FlowRequest] = [], shared: Set<String> = []) -> FlowToolAnswers {
        FlowToolAnswers(
            flows: [flow],
            defaultFlow: nil,
            projectFlow: flow,
            inScratch: false,
            awaiting: [FlowLineRef(flow: "mine", line: hook.id)],
            reserved: AgentDefinitions.known.reservedFlowNames,
            agents: AgentDefinitions.known.flowAgents,
            loading: AgentDefinitions.known.flowLoadCommands,
            chosenBy: nil,
            shared: shared,
            requests: requests,
            fold: { $0.lowercased() }
        )
    }

    private static func save(_ arguments: [String: JSONValue], requests: [FlowRequest] = []) throws
        -> (line: FlowLine, existing: FlowLine?)
    {
        try answers(requests: requests).line(try FlowFileArguments.parse(arguments).get(), in: flow)
    }

    private static func refusal(_ arguments: [String: JSONValue]) -> String {
        do {
            _ = try save(arguments)
            return ""
        } catch {
            return (error as? FlowToolArgumentError)?.message ?? "\(error)"
        }
    }

    @Test("A new hook is its hook.json, a name and an about; what is said of it goes with the file")
    func newHook() throws {
        let (line, existing) = try Self.save([
            "path": "claude/hooks/status/hook.json", "text": .string(Self.hookText), "name": "Status",
            "about": "Shows\nthe status", "group": "review",
        ])
        #expect(existing == nil)
        #expect(line.id == "claude/hooks/status" && line.text == Self.hookText)
        #expect(line.title == "Status" && line.about == "Shows the status" && line.group == "review" && line.enabled)
    }

    @Test("A file next to it changes only that file; one that starts with #! is made executable")
    func nextFile() throws {
        let (line, existing) = try Self.save(["path": "claude/hooks/gate/lib/help.py", "text": "#!/usr/bin/python3\n"])
        #expect(existing == Self.hook)
        #expect(line.file("lib/help.py")?.executable == true && line.file("check.sh") == Self.hook.files[0])
        #expect(line.text == Self.hook.text && line.about == Self.hook.about)
        #expect(
            try Self.save(["path": "claude/hooks/gate/notes.md", "text": "x"]).line.file("notes.md")?.executable
                == false
        )
    }

    @Test("Without text only what is said of the line changes; an empty group takes it out, an empty about clears it")
    func onlySaid() throws {
        let grouped = try Self.save(["path": "claude/hooks/gate", "group": "review", "enabled": false]).line
        #expect(grouped.group == "review" && !grouped.enabled && grouped.text == Self.hook.text)
        let cleared = try Self.save(["path": "claude/hooks/gate/hook.json", "about": "", "group": ""]).line
        #expect(cleared.about.isEmpty && cleared.group == nil)
    }

    @Test("A second change builds on the one that waits")
    func overWaiting() throws {
        var changed = Self.hook
        changed.about = "Waits"
        let request = FlowRequest(
            by: AgentChangeAuthor(agent: .claude, place: "", savedAt: .now),
            FlowLineChange(flow: "mine", line: Self.hook.id, kind: .save(FlowLineEdit(from: Self.hook, to: changed)))
        )
        let (line, _) = try Self.save(["path": "claude/hooks/gate/more.md", "text": "x"], requests: [request])
        #expect(line.about == "Waits" && line.file("more.md") != nil)
    }

    @Test(
        "A path outside a flow's folders is refused",
        arguments: [
            "../rules/a.md", "/etc/passwd", "rules/../../a.md", "claude/hooks/gate/../../../x",
            "claude/hooks/gate/.env",
            "claude/commands/a.md", "codex/agents/a.md", "other/hooks/a/hook.json", "hooks/a/hook.json", "flow.json",
            "README.md",
        ]
    )
    func badPath(path: String) {
        #expect(Self.refusal(["path": .string(path), "text": "x"]).contains("is not a place in a flow"))
        #expect(throws: FlowToolArgumentError.self) { try Self.answers().deletion(of: path, in: Self.flow) }
    }

    @Test(
        "What the agent or Drakkar could not read is refused, saying what to do",
        arguments: [
            (["path": "rules/My Rule.md", "text": "x"], "kebab-case"),
            (["path": "claude/agents/claude-x.md", "text": "x"], "kebab-case"),
            (["path": "rules/new.md"], "`text` is required"),
            (["path": "claude/hooks/new/run.sh", "text": "x"], "Save claude/hooks/new/hook.json first"),
            (["path": "claude/hooks/new/hook.json", "text": #"{"hooks": {}}"#], "`name` and `about` are required"),
            (
                ["path": "claude/hooks/gate/hook.json", "text": "{oops"],
                "claude/hooks/gate/hook.json: not JSON with an object"
            ),
            (["path": "claude/hooks/gate/none.sh"], "`text` is required for a new file"),
            (["path": "rules/tone.md", "group": "gone"], "no group gone"),
            (["path": "rules/tone.md", "title": "x"], "`title` is not an argument"),
            (["path": "skills/a/SKILL.md", "text": "---\nname: a\nmodel: opus\n---\nx"], "the field \"model\""),
            (["path": "skills/a/SKILL.md", "text": "---\nname: a\n---\n!`ls`"], "the command !`ls`"),
        ] as [([String: JSONValue], String)]
    )
    func refused(arguments: [String: JSONValue], message: String) {
        let refusal = Self.refusal(arguments)
        #expect(refusal.contains(message), "\(refusal)")
    }

    @Test("The same skill in the agent's own folder may use what only it reads")
    func ownSkill() throws {
        let text = "---\nname: a\nmodel: opus\n---\n!`ls`"
        #expect(try Self.save(["path": "claude/skills/a/SKILL.md", "text": .string(text)]).line.agent == .claude)
    }

    @Test("Deleting the file that makes a line, or its folder, deletes the line; another file only itself")
    func deletion() throws {
        let answers = Self.answers()
        for path in ["claude/hooks/gate", "claude/hooks/gate/hook.json"] {
            #expect(try answers.deletion(of: path, in: Self.flow).left == nil)
        }
        let left = try #require(try answers.deletion(of: "claude/hooks/gate/check.sh", in: Self.flow).left)
        #expect(left.files.isEmpty && left.text == Self.hook.text)
        for gone in ["rules/none.md", "claude/hooks/gate/none"] {
            #expect(throws: FlowToolArgumentError.self) { try answers.deletion(of: gone, in: Self.flow) }
        }
    }

    @Test("flow_get shows every file with its text and what waits")
    func get() throws {
        let answer = Self.answers().get(Self.flow)
        let line = try #require(answer["lines"]?.arrayValue?.first)
        #expect(line["path"] == "claude/hooks/gate" && line["waiting_for_allow"] == true && line["active"] == false)
        #expect(
            line["files"]?.arrayValue?.compactMap { $0["path"]?.stringValue }
                == ["claude/hooks/gate/hook.json", "claude/hooks/gate/check.sh"]
        )
        #expect(line["files"]?.arrayValue?.last?["text"] == "#!/bin/sh\n")
        #expect(answer["groups"]?.arrayValue?.first?["group"] == "review")
    }

    @Test("Only the user turns a group on or off; an id lines name is taken for a new one")
    func groups() throws {
        let answers = Self.answers()
        let existing = try #require(Self.flow.group("review"))
        #expect(throws: FlowToolArgumentError(FlowToolAnswers.groupSwitch)) {
            try answers.group(FlowGroupArguments(group: "review", enabled: true), existing: existing, in: Self.flow)
        }
        #expect(
            try answers.group(FlowGroupArguments(group: "review", name: "R"), existing: existing, in: Self.flow).name
                == "R"
        )
        var named = Self.flow
        named.lines[1].group = "new"
        #expect(try answers.group(FlowGroupArguments(name: "New"), existing: nil, in: named).id == "new-2")
        #expect(throws: FlowToolArgumentError.self) { try FlowGroupArguments.parse(["about": "x"]).get() }
        #expect(throws: FlowToolArgumentError.self) { try FlowGroupArguments.parse(["set": "x"]).get() }
    }

    @Test("A shared flow only the user changes")
    func shared() {
        #expect(throws: FlowToolArgumentError(FlowToolAnswers.sharedFlow("Mine"))) {
            try Self.answers(shared: ["mine"]).changeable(nil)
        }
    }

    @Test("The tools name the agent's own folder, and the ones before them answer what took their place")
    func definitions() throws {
        let tools = FlowMCPTools.definitions(for: .claude)
        #expect(
            tools.map(\.name) == [
                "flows_list", "flow_get", "flow_file_save", "flow_file_delete", "flow_save", "flow_group_save",
            ]
        )
        let save = try #require(tools.first { $0.name == FlowMCPTools.flowFileSave })
        #expect(save.description.contains("claude/hooks/<name>/hook.json"))
        #expect(save.description.contains("${CLAUDE_PLUGIN_ROOT}/hooks/<name>/<file>"))
        #expect(save.description.contains("waits for the user's Allow"))
        for (old, new) in FlowMCPTools.replaced {
            #expect(FlowMCPTools.names.contains(old) && FlowMCPTools.replacedBy(new).contains(new))
        }
    }
}
