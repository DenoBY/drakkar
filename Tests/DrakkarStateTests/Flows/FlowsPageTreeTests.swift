import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The tree, what a line's file says, the selection, the editor's saves and Undo of Settings › Flows, on the
/// flows of the page's sample data: Default with its planning group, and Strict review.
extension FlowsPageTests {
    static let keepClean = "rules/keep-clean.md"
    static let splitWork = "rules/split-work.md"
    static let plan = "skills/plan"
    static let planGate = "claude/hooks/plan-gate"
    static let planMode = "claude/rules/plan-mode.md"
    static let onlyPlan = "claude/hooks/only-plan"
    static let endHook = FlowLine.hook(
        "end-hook",
        title: "Clear the planning mark",
        group: "planning",
        at: "SessionEnd",
        "rm"
    )

    /// Default: two rules, and a planning group with a skill and its two critics, two hooks around tools, a rule only
    /// Claude Code gets and a hook at the end of a session.
    static let defaultFlow = Flow(
        slug: "default",
        name: "Default",
        lines: [
            .rule("keep-clean", "Keep the main context clean", "Hand work out."),
            .rule("split-work", "Split independent work", "Split it."),
            .skill(
                "plan",
                title: "How to plan",
                group: "planning",
                "# Plan",
                files: [.text("critic-code.md", "# Code critic\n"), .text("critic-intent.md")]
            ),
            .hook(
                "plan-gate",
                title: "Plan check before approval",
                group: "planning",
                at: "PreToolUse",
                matcher: "ExitPlanMode|AskUserQuestion",
                "x"
            ),
            FlowLine(
                FlowPlace(agent: .claude, kind: .rule, name: "plan-mode"),
                title: "Plan mode through the skill",
                group: "planning",
                text: "x"
            ),
            .hook(
                "only-plan",
                title: "Only the plan while planning",
                group: "planning",
                at: "PreToolUse",
                matcher: "Edit|Write|NotebookEdit",
                "x"
            ),
            endHook,
        ],
        groups: [FlowGroup(id: "planning", name: "Planning", about: "Planning before non-trivial work")]
    )

    static let releaseNotes = "skills/release-notes"
    static let worker = "claude/agents/worker.md"
    static let tests = "claude/hooks/tests"

    /// Strict review, as the page's sample data has it.
    static let strictFlow = Flow(
        slug: "strict-review",
        name: "Strict review",
        lines: [
            .rule("ctx", "Keep the main context clean", "Hand work out."),
            .rule("plan", "Plan before big changes", "Plan first."),
            .hook("status", title: "Add git status to each message", at: "UserPromptSubmit", "git status --short"),
            .skill("swift", title: "Swift style", group: "swift", "Structured concurrency only."),
            .skill(
                "release-notes",
                "Group by type.",
                files: [
                    .text("scripts/collect.sh", "#!/bin/sh\ngit log\n", executable: true),
                    .text("template.md", "## Features\n"),
                ]
            ),
            .subagent("worker", title: "Worker", "Do it."),
            .subagent("reviewer", title: "Reviewer", "Do it."),
            .hook("tests", title: "Run swift test", "swift test"),
            .hook(
                "format",
                title: "After each edit: swift format",
                group: "swift",
                at: "PostToolUse",
                matcher: "Edit|Write",
                "x"
            ),
            .hook("precompact", title: "Save notes", at: "PreCompact", matcher: "auto", "x"),
        ],
        groups: [FlowGroup(id: "swift", name: "Swift", about: "How Swift is written here")]
    )

    private static func rows(_ flow: Flow, waiting: Set<String> = []) -> [FlowTreeSection] {
        FlowsPage.tree(of: flow, agents: [.claude], waiting: waiting)
    }

    private static func node(_ id: String, in tree: [FlowTreeSection]) -> FlowTreeNode? {
        tree.flatMap(\.flattened).first { $0.id == id }
    }

    private static let planning = FlowSelection.group("planning", in: .claude)

    // MARK: - Tree

    @Test("Shared holds what every agent gets, an agent's section its own: its lines by kind, then its groups")
    func sections() throws {
        let tree = Self.rows(Self.strictFlow, waiting: [Self.tests])
        #expect(tree.map(\.title) == ["Shared", "Claude"])
        #expect(tree.map(\.folders) == ["rules, skills", "claude/"])
        #expect(
            tree[0].flattened.map(\.id) == [
                "line/rules/ctx.md", "line/rules/plan.md", "line/\(Self.releaseNotes)", "group//swift",
                "line/skills/swift",
            ]
        )
        #expect(
            tree[1].flattened.map(\.id) == [
                "line/\(Self.worker)", "line/claude/agents/reviewer.md", "line/claude/hooks/status",
                "line/\(Self.tests)", "line/claude/hooks/precompact", "group/claude/swift", "line/claude/hooks/format",
            ]
        )
        #expect(tree.map { $0.rows.last?.children.count } == [1, 1])
        #expect(
            tree[1].flattened.map(\.detail) == [
                "subagent", "subagent", "UserPromptSubmit", "waits for Allow", "PreCompact · auto", "",
                "PostToolUse · Edit|Write",
            ]
        )
        #expect(tree[0].flattened.map(\.detail) == ["rule", "rule", "skill", "", "skill"])
        #expect(Self.node("line/\(Self.tests)", in: tree)?.check == .waiting)
    }

    @Test("Every agent the page is given has a section, one it is not given none; a group without lines is in Shared")
    func agentsAndEmptyGroups() {
        var flow = Self.defaultFlow
        flow.groups.append(FlowGroup(id: "later", name: "Later"))
        flow.lines.append(FlowLine(FlowPlace(agent: .fake, kind: .hook, name: "gate"), text: #"{"hooks": {}}"#))
        let tree = FlowsPage.tree(of: flow, agents: [.claude, .fake])
        #expect(tree.map(\.agent) == [nil, .claude, .fake])
        #expect(tree[0].rows.map(\.id).last == "group//later")
        #expect(tree[2].rows.map(\.id) == ["line/\(AgentKind.fake.rawValue)/hooks/gate"])
        #expect(tree[2].rows.map(\.detail) == ["hook"])
        #expect(Self.rows(flow).count == 2)
    }

    @Test("The filter leaves Shared and one agent's section; a line picked elsewhere gives way, one in sight stays")
    func agentFilter() async throws {
        var flow = Self.defaultFlow
        let fakeHook = FlowLine(FlowPlace(agent: .fake, kind: .hook, name: "gate"), text: #"{"hooks": {}}"#)
        flow.lines.append(fakeHook)
        let flows = FlowsStore(
            store: FakeFlowStore([flow, Self.strictFlow]),
            plugins: nil,
            dialect: flowDialect,
            agents: [.claude, .fake]
        )
        await flows.start()
        #expect(flows.sectionAgents(of: flow) == [.claude, .fake])
        // Nobody can pick that agent yet, and this flow has nothing of it: no section and so no filter.
        #expect(flows.sectionAgents(of: Self.strictFlow) == [.claude])

        let page = FlowsPageState(reservedNames: [])
        page.show(.line(Self.keepClean), in: "default")
        page.filter(by: .fake, in: flow, flows: flows)
        #expect(page.tree(of: flow, flows: flows).map(\.agent) == [nil, .fake])
        #expect(page.selection == .line(Self.keepClean))
        page.select(.line(fakeHook.id))
        page.filter(by: .claude, in: flow, flows: flows)
        #expect(page.tree(of: flow, flows: flows).map(\.agent) == [nil, .claude])
        #expect(page.selection == .line(Self.keepClean))
        // Show on a notice, and a new line, come in sight whatever the filter.
        page.show(flow: "default", line: fakeHook.id)
        #expect(page.agentFilter == nil && page.selection == .line(fakeHook.id))
        page.filter(by: .fake, in: flow, flows: flows)
        page.add(FlowAddition(agent: .claude, kind: .hook), to: "default")
        #expect(page.agentFilter == nil)
    }

    @Test(
        "A group that is off greys its lines and holds their ticks; a line off stays off; a missing group's line is greyed"
    )
    func groupOffGreysLines() throws {
        var flow = Self.defaultFlow
        flow.groups[0].enabled = false
        flow.lines[5].enabled = false
        flow.lines.append(.rule("lost", "Lost", group: "gone", "x"))
        let tree = Self.rows(flow)
        let planning = try #require(Self.node("group/claude/planning", in: tree))
        #expect(planning.isOff && planning.check == .off)
        #expect(planning.children.allSatisfy { $0.isOff })
        #expect(planning.children.map(\.check) == [.held, .held, .off, .held])
        let lost = try #require(Self.node("line/rules/lost.md", in: tree))
        #expect(lost.isOff && lost.check == .held)
        #expect(tree[0].rows[0].check == .on && !tree[0].rows[0].isOff)
    }

    @Test("A line that came over off says what it lost while it is off; what stayed in the history, until dismissed")
    func notesOfLine() throws {
        func texts(_ line: FlowLine) -> [String] { FlowsPage.notes(of: line, inFlow: "f").map(\.text) }
        var line = FlowLine.hook("tests", title: "Tests", "swift test")
        #expect(texts(line).isEmpty)
        line.lost = .filesChanged
        #expect(texts(line).isEmpty)
        line.enabled = false
        #expect(texts(line).first?.hasPrefix("It ran only when files changed, and Claude has no such hook.") == true)
        let node = try #require(Self.rows(Flow(slug: "f", name: "F", lines: [line]))[1].rows.first)
        #expect(node.isOff && node.check == .off && node.detail == "off · changed in the update")
        for loss in FlowLoss.allCases {
            line.lost = loss
            #expect(texts(line).count == 1)
        }
        line.lost = nil
        line.leftBehind = [".env", "notes (a link)"]
        #expect(
            texts(line) == [
                "Left out as the flow moved to files: .env, notes (a link). They are only in flow-history/f."
            ]
        )
        #expect(FlowsPage.notes(of: line, inFlow: "f", missing: ["python3 is not on dev"]).count == 2)
    }

    // MARK: - What the file says

    @Test("A hook says its keys in the file's order, also those Drakkar never saw")
    func hookFields() {
        var hook = FlowLine.hook("gate", "x")
        hook.text = #"""
            {"description": "Mine", "hooks": {"SomethingNew": [{"when": {"b": 1, "a": [true]}, "hooks": [
              {"type": "command", "command": "\"${CLAUDE_PLUGIN_ROOT}/hooks/gate/check.py\"", "timeout": 30,
               "args": ["-I", "x"]}]}]}}
            """#
        #expect(
            FlowFileField.all(of: hook) == [
                FlowFileField("file", "claude/hooks/gate/hook.json"), FlowFileField("description", "Mine"),
                FlowFileField("event", "SomethingNew"), FlowFileField("when", #"{"a":[true],"b":1}"#),
                FlowFileField("type", "command"),
                FlowFileField("command", #""${CLAUDE_PLUGIN_ROOT}/hooks/gate/check.py""#),
                FlowFileField("timeout", "30"), FlowFileField("args", "-I, x"),
            ]
        )
        #expect(FlowsPage.summary(of: hook) == "SomethingNew")
    }

    @Test("Of several hooks, what they have alike is said once, what tells them apart a row each")
    func severalHooks() {
        var hook = FlowLine.hook("gate", "x")
        hook.text = """
            {"hooks": {"PreToolUse": [
              {"matcher": "Edit|Write", "hooks": [{"type": "command", "command": "check.py", "timeout": 30}]},
              {"matcher": "Bash", "hooks": [
                {"type": "command", "if": "Bash(git commit *)", "command": "check.py", "timeout": 30}]},
              {"matcher": "Bash", "hooks": [
                {"type": "command", "if": "Bash(git -C * commit *)", "command": "check.py", "timeout": 30}]}]}}
            """
        #expect(
            FlowFileField.all(of: hook).dropFirst() == [
                FlowFileField("event", "PreToolUse"), FlowFileField("matcher", "Edit|Write"),
                FlowFileField("", "Bash · if Bash(git commit *)"),
                FlowFileField("", "Bash · if Bash(git -C * commit *)"), FlowFileField("type", "command"),
                FlowFileField("command", "check.py"), FlowFileField("timeout", "30"),
            ]
        )
        #expect(FlowsPage.summary(of: hook) == "PreToolUse · Edit|Write, Bash")
        hook.text = """
            {"hooks": {"Stop": [{"hooks": [{"command": "a"}]}], "PreToolUse": [{"matcher": "Edit", "hooks": [
              {"command": "a"}]}], "Later": "as the agent has it"}}
            """
        #expect(
            FlowFileField.all(of: hook).dropFirst() == [
                FlowFileField("event", "Stop · command a"),
                FlowFileField("", "PreToolUse · matcher Edit · command a"), FlowFileField("", "Later"),
            ]
        )
        #expect(FlowsPage.summary(of: hook) == "Stop; PreToolUse · Edit; Later")
    }

    @Test(
        "A header says its keys, a value of several lines as written; a rule and a file that does not read only the file"
    )
    func headerFields() {
        var skill = FlowLine.skill("plan", when: "Before \"big\" work", "# Plan")
        skill.text = """
            ---
            name: plan
            description: "Plans: a big task"
            # a note
            allowed-tools:
              - Read
              - Grep
            hooks:
              Stop:
                - command: x
            ---
            Text: not a key
            """
        #expect(
            FlowFileField.all(of: skill).dropFirst() == [
                FlowFileField("name", "plan"), FlowFileField("description", "Plans: a big task"),
                FlowFileField("allowed-tools", "  - Read\n  - Grep"),
                FlowFileField("hooks", "  Stop:\n    - command: x"),
            ]
        )
        #expect(FlowFileField.all(of: .rule("r", "R", "x")) == [FlowFileField("file", "rules/r.md")])
        var hook = FlowLine.hook("gate", "x")
        hook.text = "not json"
        #expect(FlowFileField.all(of: hook) == [FlowFileField("file", "claude/hooks/gate/hook.json")])
        #expect(FlowsPage.summary(of: hook) == "hook")
    }

    @Test("A hook's tabs start with its scripts, another line's with its own text; Ask agent names the file")
    func files() throws {
        let hook = FlowLine.hook("gate", title: "Gate", "x", files: [.text("check.py"), .text("lib/a.py")])
        #expect(FlowsPage.files(of: hook) == ["check.py", "lib/a.py", "hook.json"])
        #expect(
            FlowsPage.files(of: try #require(Self.defaultFlow.line(Self.plan)))
                == ["SKILL.md", "critic-code.md", "critic-intent.md"]
        )
        #expect(FlowsPage.files(of: .rule("r", "R", "x")) == ["r.md"])
        #expect(
            FlowsPage.question(about: hook, in: Self.defaultFlow)
                == "In my flow Default, claude/hooks/gate/hook.json: "
        )
        let foreign = Flow(slug: "f", name: "X\nrm -rf\r")
        #expect(FlowsPage.question(about: hook, in: foreign) == "In my flow X rm -rf , claude/hooks/gate/hook.json: ")
    }

    @Test("A file that is no text is read only; only an empty rule needs a hint; hook.json is no prose")
    func editorText() {
        #expect(FlowsPage.editorText(of: .text("a.md", "# A")) == "# A")
        #expect(FlowsPage.editorText(of: FlowLineFile(path: "a.bin", data: Data([0x41, 0, 0x42]))) == nil)
        #expect(FlowsPage.editorText(of: FlowLineFile(path: "a.txt", data: Data([0xFF, 0xFE, 0x41]))) == nil)
        #expect(FlowsPage.placeholder(of: .rule("r", "", "")) == "What the agent should always keep in mind")
        #expect(Self.strictFlow.lines.filter { !FlowsPage.hasMarkdownPreview($0) }.allSatisfy { $0.kind == .hook })
        #expect(!FlowsPage.hasMarkdownPreview(Self.endHook))
    }

    // MARK: - Selection

    @Test("A line shows its first file until a tab is picked; the editor's address follows, one gone gives way")
    func openFile() throws {
        let page = FlowsPageState(reservedNames: [])
        let hook = FlowLine.hook("gate", "x", files: [.text("check.py"), .text("lib.py")])
        var flow = Flow(slug: "f", name: "F", lines: [hook, .rule("r", "R", "x")])
        page.select(.line(hook.id))
        #expect(page.editorAddress(in: flow) == FlowEditorAddress(flow: "f", line: hook.id, file: "check.py"))
        page.open(file: "hook.json")
        #expect(page.editorAddress(in: flow) == FlowEditorAddress(flow: "f", line: hook.id))
        page.open(file: "lib.py")
        #expect(page.shownFile(of: hook) == "lib.py")
        flow.lines[0].files.removeLast()
        #expect(page.editorAddress(in: flow)?.file == "check.py")

        page.select(.line("rules/r.md"))
        #expect(page.openFile == nil)
        #expect(page.editorAddress(in: flow) == FlowEditorAddress(flow: "f", line: "rules/r.md"))
        page.select(.group("g", in: nil))
        #expect(page.editorAddress(in: flow) == nil)
        #expect(page.openGroup == "g" && page.openLine == nil)
    }

    @Test("A group shows its lines until collapsed, its row lit for the one selected; Show opens it again")
    func collapse() throws {
        let page = FlowsPageState(reservedNames: [])
        let tree = Self.rows(Self.defaultFlow)
        let group = try #require(Self.node("group/claude/planning", in: tree))
        #expect(page.isExpanded(group, in: "default"))
        page.select(.line(Self.onlyPlan))
        #expect(!page.isLit(group, in: "default"))
        #expect(page.rowToDelete(among: tree, in: "default") == .line(Self.onlyPlan))

        page.toggle(group, in: "default")
        #expect(!page.isExpanded(group, in: "default") && page.isExpanded(group, in: "other"))
        #expect(page.isLit(group, in: "default"))
        // ⌫ would take more than the row lit.
        #expect(page.rowToDelete(among: tree, in: "default") == nil)

        page.show(flow: "default", line: Self.onlyPlan)
        #expect(page.isExpanded(group, in: "default"))
        page.toggle(group, in: "default")
        #expect(!page.isExpanded(group, in: "default"))
        page.toggle(group, in: "default")
        #expect(page.isExpanded(group, in: "default"))

        // Its menu opens on it, and on a line keeps the file open.
        page.select(.line(Self.plan))
        page.open(file: "critic-code.md")
        page.selectForMenu(try #require(tree[0].flattened.first { $0.id == "line/\(Self.plan)" }))
        #expect(page.openFile == "critic-code.md")
        page.selectForMenu(group)
        #expect(page.selection == Self.planning)
    }

    @Test("A new line shows in the tree where it goes and keeps its row selected once its first save names it")
    func newLineInTree() async throws {
        let flows = FlowsStore(store: FakeFlowStore([Self.defaultFlow]), plugins: nil, dialect: flowDialect)
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames)
        let addition = FlowAddition(agent: .claude, kind: .rule)
        page.add(addition, to: "default", group: "planning")
        let flow = try #require(flows.flow("default"))
        let draft = "claude/rules/+new.md"
        let group = try #require(Self.node("group/claude/planning", in: page.tree(of: flow, flows: flows)))
        #expect(
            group.children.map(\.id).prefix(3) == ["line/\(Self.planMode)", "line/\(draft)", "line/\(Self.planGate)"]
        )
        #expect(group.children[1].name == "Untitled")
        let address = try #require(page.editorAddress(in: flow))
        #expect(address.line == draft)
        let blank = FlowsPage.blank(addition)
        try await page.saveText("Plan first.", at: address, shown: blank, flows: flows)
        let rule = "claude/rules/rule.md"
        #expect(flows.flow("default")?.line(rule)?.text == "Plan first.")
        #expect(flows.flow("default")?.line(rule)?.group == "planning")
        #expect(page.selection == .line(rule))
        try await page.saveText("Plan first, always.", at: address, shown: blank, flows: flows)
        #expect(flows.flow("default")?.line(rule)?.text == "Plan first, always.")
        #expect(flows.flow("default")?.lines.count == Self.defaultFlow.lines.count + 1)
    }

    // MARK: - Delete and Undo

    @Test("Delete selects the first line; Undo brings the line back at its place and selects it in sight")
    func deleteAndUndoLine() async throws {
        let flows = FlowsStore(store: FakeFlowStore([Self.defaultFlow]), plugins: nil, dialect: flowDialect)
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames)
        page.select(.line(Self.onlyPlan))
        let group = try #require(Self.node("group/claude/planning", in: Self.rows(Self.defaultFlow)))
        page.toggle(group, in: "default")

        try await page.delete(.line(Self.onlyPlan), in: "default", flows: flows)
        #expect(flows.flow("default")?.line(Self.onlyPlan) == nil)
        #expect(page.selection == .line(Self.keepClean))
        #expect(!page.isExpanded(group, in: "default"))
        #expect(flows.deletions.pending.last?.deletion.title == "Deleted “Only the plan while planning”")
        #expect(flows.deletions.pending.last?.deletion.detail == nil)
        #expect(flows.deletions.pending.last?.deletion.flow == "default")

        try await Self.undoLast(page, flows: flows)
        #expect(flows.flow("default")?.lines.map(\.id) == Self.defaultFlow.lines.map(\.id))
        #expect(page.selection == .line(Self.onlyPlan))
        #expect(page.isExpanded(group, in: "default"))
        #expect(flows.deletions.pending.isEmpty)
        #expect(page.mayWrite(FlowEditorAddress(flow: "default", line: Self.onlyPlan)))
    }

    @Test("Undo shows the flow it was deleted from; a failed Undo takes the offer down and says why")
    func undoInOtherFlow() async throws {
        let flows = FlowsStore(
            store: FakeFlowStore([Self.defaultFlow, Self.strictFlow]),
            plugins: nil,
            dialect: flowDialect
        )
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames)
        page.flow = "default"
        try await page.delete(.line(Self.keepClean), in: "default", flows: flows)
        page.showFlow(try #require(flows.flow("strict-review")), flows: flows)
        #expect(page.flow == "strict-review")
        #expect(page.selection == .line("rules/ctx.md"))
        try await Self.undoLast(page, flows: flows)
        #expect(page.flow == "default")
        #expect(page.selection == .line(Self.keepClean))

        try await page.delete(.line(Self.keepClean), in: "default", flows: flows)
        try await flows.saveLine(Self.defaultFlow.lines[0], in: "default", approvedByUser: true)
        await #expect(throws: FlowStoreError.changedSince(flow: "default", line: Self.keepClean)) {
            try await Self.undoLast(page, flows: flows)
        }
        #expect(flows.deletions.pending.isEmpty)
        #expect(page.flowNote?.flow == "default")
        #expect(page.flowNote?.isProblem == true)
    }

    @Test("Delete of the open file shows the line's own and drops its late saves; Undo brings it back and opens it")
    func deleteAndUndoFile() async throws {
        let flows = FlowsStore(store: FakeFlowStore([Self.defaultFlow]), plugins: nil, dialect: flowDialect)
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames)
        page.select(.line(Self.plan))
        page.open(file: "critic-code.md")
        let flow = try #require(flows.flow("default"))
        let address = try #require(page.editorAddress(in: flow))
        let shown = try #require(flow.line(Self.plan))

        try await page.deleteFile("SKILL.md", of: Self.plan, in: "default", flows: flows)
        #expect(flows.deletions.pending.isEmpty)
        try await page.deleteFile("critic-code.md", of: Self.plan, in: "default", flows: flows)
        #expect(page.selection == .line(Self.plan) && page.openFile == "SKILL.md")
        #expect(flows.deletions.pending.last?.deletion.title == "Deleted critic-code.md")
        #expect(flows.deletions.pending.last?.deletion.detail == "Moved to the Trash.")
        #expect(!page.mayWrite(address))
        try await page.saveText("# Changed", at: address, shown: shown, flows: flows)
        #expect(Self.files(of: Self.plan, in: flows) == ["critic-intent.md"])

        page.select(.line(Self.keepClean))
        try await Self.undoLast(page, flows: flows)
        #expect(Self.files(of: Self.plan, in: flows) == ["critic-code.md", "critic-intent.md"])
        #expect(page.selection == .line(Self.plan) && page.openFile == "critic-code.md")
        #expect(page.mayWrite(address))
    }

    @Test("Ungroup leaves its lines and selects the first; Undo puts the group back with them and selects it")
    func ungroupAndUndo() async throws {
        let flows = FlowsStore(store: FakeFlowStore([Self.defaultFlow]), plugins: nil, dialect: flowDialect)
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames)
        page.select(Self.planning)
        try await page.delete(Self.planning, in: "default", flows: flows)
        let flow = try #require(flows.flow("default"))
        #expect(flow.groups.isEmpty)
        #expect(flow.lines.count == Self.defaultFlow.lines.count)
        #expect(page.selection == .line(Self.keepClean))
        #expect(flows.deletions.pending.last?.deletion.title == "Ungrouped “Planning”; its lines stay")
        #expect(page.groupToSave(FlowGroup(id: "planning", name: "P"), in: flow) == nil)

        try await Self.undoLast(page, flows: flows)
        let back = try #require(flows.flow("default"))
        #expect(back.groups.map(\.id) == ["planning"])
        #expect(back.line(Self.plan)?.group == "planning")
        #expect(page.openGroup == "planning")
        #expect(page.tree(of: back, flows: flows).flatMap(\.flattened).contains { page.isLit($0, in: "default") })
        #expect(page.groupToSave(FlowGroup(id: "planning", name: "P"), in: back) != nil)
    }

    // MARK: - Editor saves

    @Test("An editor writes where it opened; a save to a line or file deleted, renamed or gone since is dropped")
    func editorSaves() async throws {
        let store = FakeFlowStore([Self.defaultFlow])
        let flows = FlowsStore(store: store, plugins: nil, dialect: flowDialect)
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames)
        page.select(.line(Self.keepClean))
        var flow = try #require(flows.flow("default"))
        let rule = try #require(page.editorAddress(in: flow))
        page.select(.line(Self.plan))
        page.open(file: "critic-intent.md")
        let file = try #require(page.editorAddress(in: flow))
        let skill = try #require(flow.line(Self.plan))

        // Another selection since: each still writes its own place.
        page.select(.line(Self.splitWork))
        try await page.saveText(
            "Hand work out, always.",
            at: rule,
            shown: try #require(flow.line(Self.keepClean)),
            flows: flows
        )
        try await page.saveText("# Intent", at: file, shown: skill, flows: flows)
        flow = try #require(flows.flow("default"))
        #expect(flow.line(Self.keepClean)?.text == "Hand work out, always.")
        #expect(flow.line(Self.splitWork)?.text == "Split it.")
        #expect(Self.fileText("critic-intent.md", of: Self.plan, in: flows) == "# Intent")

        // Renamed: the old name's late save is dropped, the file stays open under the new one.
        page.select(.line(Self.plan))
        page.open(file: "critic-intent.md")
        try await page.renameFile("critic-intent.md", to: "intent.md", of: Self.plan, in: "default", flows: flows)
        #expect(page.openFile == "intent.md")
        try await page.saveText(
            "# Lost",
            at: file,
            shown: try #require(flows.flow("default")?.line(Self.plan)),
            flows: flows
        )
        #expect(Self.files(of: Self.plan, in: flows) == ["critic-code.md", "intent.md"])
        try await page.createFile("notes.md", of: Self.plan, in: "default", flows: flows)
        #expect(page.openFile == "notes.md")
        #expect(Self.files(of: Self.plan, in: flows) == ["critic-code.md", "intent.md", "notes.md"])

        // Deleted from the page: the late save never brings the line back.
        try await page.delete(.line(Self.keepClean), in: "default", flows: flows)
        try await page.saveText("Back again?", at: rule, shown: Self.defaultFlow.lines[0], flows: flows)
        #expect(flows.flow("default")?.line(Self.keepClean) == nil)

        // Gone from the flow another way: dropped too.
        var edited = try #require(flows.flow("default"))
        edited.lines.removeAll { $0.id == Self.splitWork }
        store.replace([edited])
        #expect(await eventually { flows.flow("default")?.line(Self.splitWork) == nil })
        let split = FlowEditorAddress(flow: "default", line: Self.splitWork)
        try await page.saveText("Back again?", at: split, shown: Self.defaultFlow.lines[1], flows: flows)
        #expect(flows.flow("default")?.line(Self.splitWork) == nil)
    }

    private static func files(of line: String, in flows: FlowsStore) -> [String] {
        flows.flow("default")?.line(line)?.files.map(\.path) ?? []
    }

    private static func fileText(_ path: String, of line: String, in flows: FlowsStore) -> String? {
        (flows.flow("default")?.line(line)?.file(path)).flatMap { String(data: $0.data, encoding: .utf8) }
    }
}
