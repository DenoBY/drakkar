import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The tree, the selection, the captions, the editor's saves and Undo of Settings › Flows, on the
/// flows of the page's sample data: Default with its planning set, and Strict review.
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

    /// Default: two rules, and a planning set with a skill and its two critics, two hooks around tools, a rule only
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

    private static func node(_ id: String, in tree: [FlowTreeNode]) -> FlowTreeNode? {
        tree.flatMap(\.flattened).first { $0.id == id }
    }

    // MARK: - Tree

    @Test("Default: the set on top with its lines by kind, a skill holding its files, the free lines below")
    func defaultTree() throws {
        let tree = FlowsPage.tree(of: Self.defaultFlow)
        #expect(tree.map(\.id) == ["set/planning", "line/\(Self.keepClean)", "line/\(Self.splitWork)"])
        let planning = tree[0]
        #expect(planning.name == "Planning")
        #expect(planning.check == .on)
        #expect(
            planning.children.compactMap(\.selection)
                == [Self.planMode, Self.plan, Self.planGate, Self.onlyPlan, Self.endHook.id].map(FlowSelection.line)
        )
        #expect(
            planning.children.map(\.when) == [
                "always", "the agent loads it", "PreToolUse · ExitPlanMode|AskUserQuestion",
                "PreToolUse · Edit|Write|NotebookEdit", "SessionEnd",
            ]
        )
        let plan = planning.children[1]
        #expect(plan.children.map(\.name) == ["SKILL.md", "critic-code.md", "critic-intent.md"])
        #expect(plan.children[1].selection == .file(line: Self.plan, path: "critic-code.md"))
        #expect(plan.children.allSatisfy { $0.check == nil && $0.when.isEmpty })
        #expect(tree.flatMap(\.flattened).allSatisfy { !$0.isOff && !$0.isWaiting })
        #expect(FlowsPage.firstSelection(in: tree) == .line(Self.plan))
        #expect(tree.map(\.when) == ["", "always", "always"])
    }

    @Test("Strict review: the set, then lines by kind; a hook holds its files, a rule and a subagent none")
    func strictTree() throws {
        let tree = FlowsPage.tree(of: Self.strictFlow, waiting: [Self.tests])
        #expect(
            tree.map(\.id) == [
                "set/swift", "line/rules/ctx.md", "line/rules/plan.md", "line/\(Self.releaseNotes)",
                "line/\(Self.worker)", "line/claude/agents/reviewer.md", "line/claude/hooks/status",
                "line/\(Self.tests)", "line/claude/hooks/precompact",
            ]
        )
        #expect(tree[0].children.map(\.id) == ["line/skills/swift", "line/claude/hooks/format"])
        #expect(tree[0].children.map(\.when) == ["the agent loads it", "PostToolUse · Edit|Write"])

        let notes = try #require(Self.node("line/\(Self.releaseNotes)", in: tree))
        #expect(notes.children.map(\.name) == ["SKILL.md", "scripts", "template.md"])
        #expect(notes.children[1].children.map(\.name) == ["collect.sh"])
        #expect(notes.children[1].children.map(\.isExecutable) == [true])
        #expect(notes.children.map(\.isExecutable) == [false, false, false])
        #expect(Self.node("line/\(Self.tests)", in: tree)?.children.map(\.name) == ["hook.json"])
        #expect(Self.node("line/\(Self.worker)", in: tree)?.children.isEmpty == true)

        func when(_ id: String) -> String? { Self.node("line/" + id, in: tree)?.when }
        #expect(when("rules/ctx.md") == "always")
        #expect(when(Self.worker) == "the agent hands work to it")
        #expect(when("claude/hooks/status") == "UserPromptSubmit")
        #expect(when(Self.tests) == "waits for Allow")
        #expect(Self.node("line/\(Self.tests)", in: tree)?.check == .waiting)
        #expect(when("claude/hooks/precompact") == "PreCompact · auto")
        #expect(FlowsPage.tree(of: Self.strictFlow).allSatisfy { $0.check == .on })
    }

    @Test("A hook at several moments is told by the first and how many more; one without events, or unread, says so")
    func hookMoments() {
        var hook = FlowLine.hook("gate", "x")
        hook.text = """
            {"hooks": {"Stop": [{"hooks": []}], "PreToolUse": [{"matcher": "Edit", "hooks": []}, {"hooks": []}],
             "SomethingNew": "as the agent has it"}}
            """
        #expect(FlowsPage.hookEvents(of: hook) == ["PreToolUse · Edit", "PreToolUse", "SomethingNew", "Stop"])
        #expect(FlowsPage.when(of: hook) == "PreToolUse · Edit +3")
        hook.text = #"{"hooks": {}}"#
        #expect(FlowsPage.when(of: hook) == "no events yet")
        hook.text = "not json"
        #expect(FlowsPage.when(of: hook) == "no events yet")
        #expect(FlowsPage.hookEvents(of: .rule("r", "R", "x")).isEmpty)
    }

    @Test(
        "A set that is off greys its lines and holds their ticks; a line off stays off; a missing set's line is greyed on top"
    )
    func setOffGreysLines() {
        var flow = Self.defaultFlow
        flow.groups[0].enabled = false
        flow.lines[5].enabled = false
        flow.lines.append(.rule("lost", "Lost", group: "gone", "x"))
        let tree = FlowsPage.tree(of: flow)
        let planning = tree[0]
        #expect(planning.isOff && planning.check == .off)
        #expect(planning.children.allSatisfy { $0.isOff })
        #expect(planning.children.map(\.check) == [.held, .held, .held, .off, .held])
        #expect(planning.children[1].children.allSatisfy { $0.isOff })
        #expect(
            tree.map(\.id)
                == ["set/planning", "line/\(Self.keepClean)", "line/\(Self.splitWork)", "line/rules/lost.md"]
        )
        #expect(tree[3].isOff && tree[3].check == .held)
        #expect(!tree[1].isOff && tree[1].check == .on)
    }

    @Test("A line that came over off says what it lost while it is off; turned on, it is a line as any other")
    func lost() throws {
        var line = FlowLine.hook("tests", title: "Tests", "swift test")
        #expect(FlowsPage.lostNote(of: line, dialect: ClaudeFlowDialect()) == nil)
        line.lost = .filesChanged
        #expect(FlowsPage.lostNote(of: line, dialect: ClaudeFlowDialect()) == nil)
        line.enabled = false
        #expect(FlowsPage.lostNote(of: line, dialect: ClaudeFlowDialect())?.hasPrefix("Turned off: it ran only when files changed") == true)
        line.lost = nil
        #expect(FlowsPage.lostNote(of: line, dialect: ClaudeFlowDialect()) == nil)
        for loss in FlowLoss.allCases {
            line.lost = loss
            #expect(FlowsPage.lostNote(of: line, dialect: ClaudeFlowDialect())?.hasPrefix("Turned off: ") == true)
        }
        let node = try #require(FlowsPage.tree(of: Flow(slug: "f", name: "F", lines: [line])).first)
        #expect(node.isOff && node.check == .off)
    }

    // MARK: - Captions

    @Test("Each kind has its label and path; a hook its events as its file has them; a set that is off says so")
    func captions() throws {
        let strict = Self.strictFlow
        let flow = Self.defaultFlow
        func line(_ id: String, in flow: Flow) throws -> FlowLine { try #require(flow.line(id)) }
        func caption(_ row: FlowPaneRow, _ id: String, in flow: Flow) throws -> String? {
            FlowsPage.caption(for: row, of: try line(id, in: flow), in: flow)?.text
        }

        #expect(FlowsPage.kindLabel(of: try line(Self.plan, in: flow)) == "Skill")
        #expect(FlowsPage.kindLabel(of: try line(Self.worker, in: strict)) == "Subagent")
        #expect(FlowsPage.path(of: try line(Self.plan, in: flow)) == "skills/plan/")
        #expect(FlowsPage.path(of: try line(Self.planGate, in: flow)) == "claude/hooks/plan-gate/")
        #expect(FlowsPage.path(of: try line(Self.keepClean, in: flow)) == "rules/keep-clean.md")

        #expect(FlowsPage.paneRows == [.kind, .set])
        #expect(try caption(.kind, Self.planGate, in: flow) == "PreToolUse · ExitPlanMode|AskUserQuestion")
        #expect(try caption(.kind, Self.endHook.id, in: flow) == "SessionEnd")
        #expect(try caption(.kind, Self.keepClean, in: flow) == nil)
        #expect(try caption(.set, Self.plan, in: flow) == nil)
        var off = flow
        off.groups[0].enabled = false
        #expect(try caption(.set, Self.plan, in: off) == "the set is off")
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

    @Test("A skill's file row opens the file, its own row shows the form with no file open; the address follows")
    func selectionAndFiles() throws {
        let flow = Self.strictFlow
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.select(.line(Self.releaseNotes))
        #expect(page.tab == nil)
        #expect(page.editorAddress(in: flow) == FlowEditorAddress(flow: "strict-review", line: Self.releaseNotes))
        page.select(.file(line: Self.releaseNotes, path: "scripts/collect.sh"))
        #expect(page.tab == "scripts/collect.sh")
        #expect(page.editorAddress(in: flow)?.file == "scripts/collect.sh")
        page.select(.file(line: Self.releaseNotes, path: "template.md"))
        #expect(page.editorAddress(in: flow)?.file == "template.md")
        // The skill's own row shows its form: the editor's address no longer points at the file.
        page.select(.line(Self.releaseNotes))
        #expect(page.tab == nil)
        #expect(page.openLine == Self.releaseNotes)
        #expect(page.editorAddress(in: flow) == FlowEditorAddress(flow: "strict-review", line: Self.releaseNotes))
        // SKILL.md's row is the skill's own text.
        page.select(.file(line: Self.releaseNotes, path: "SKILL.md"))
        #expect(page.editorAddress(in: flow) == FlowEditorAddress(flow: "strict-review", line: Self.releaseNotes))
        page.select(.line(Self.worker))
        #expect(page.tab == nil)
        #expect(page.editorAddress(in: flow) == FlowEditorAddress(flow: "strict-review", line: Self.worker))
        page.select(.set("swift"))
        #expect(page.openSet == "swift" && page.openLine == nil)
        #expect(page.editorAddress(in: flow) == nil)

        page.resizeTree(to: 100)
        #expect(page.treeWidth == 220)
        page.resizeTree(to: 1000)
        #expect(page.treeWidth == 460)
        page.resizeTree(to: 333)
        #expect(page.treeWidth == 333)
    }

    private static let triage = "skills/triage"

    private static let nestedSkill = Flow(
        slug: "f",
        name: "F",
        lines: [
            .skill(
                "triage",
                "y",
                files: [
                    .text("scripts/parse.py", executable: true),
                    .text("scripts/lib/helpers.py"),
                    .text("references/format.md"),
                    .text("notes.md"),
                ]
            )
        ]
    )

    @Test("A skill's files stand in folders under short names: SKILL.md, folders, files; a folder has no screen")
    func skillFileTree() throws {
        let tree = FlowsPage.tree(of: Self.nestedSkill)
        let skill = try #require(Self.node("line/skills/triage", in: tree))
        #expect(skill.children.map(\.name) == ["SKILL.md", "references", "scripts", "notes.md"])
        #expect(
            skill.children.map(\.id) == [
                "file/skills/triage/SKILL.md", "folder/skills/triage/references", "folder/skills/triage/scripts",
                "file/skills/triage/notes.md",
            ]
        )
        let scripts = try #require(Self.node("folder/skills/triage/scripts", in: tree))
        #expect(scripts.isFolder)
        #expect(scripts.selection == nil)
        #expect(scripts.check == nil)
        #expect(scripts.children.map(\.name) == ["lib", "parse.py"])
        #expect(scripts.children[1].selection == .file(line: Self.triage, path: "scripts/parse.py"))
        #expect(scripts.children[1].isExecutable)
        let helpers = try #require(Self.node("file/skills/triage/scripts/lib/helpers.py", in: tree))
        #expect(helpers.name == "helpers.py")
        #expect(skill.holds(helpers.id))
    }

    @Test("A folder of a skill shows its rows until collapsed; collapsing only moves the light onto it")
    func skillFolderCollapses() throws {
        let flow = Self.nestedSkill
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        let tree = FlowsPage.tree(of: flow)
        let scripts = try #require(Self.node("folder/skills/triage/scripts", in: tree))
        let lib = try #require(Self.node("folder/skills/triage/scripts/lib", in: tree))
        let helpers = try #require(Self.node("file/skills/triage/scripts/lib/helpers.py", in: tree))
        let path = "scripts/lib/helpers.py"
        #expect(page.isExpanded(scripts, in: "f") && page.isExpanded(lib, in: "f"))

        page.select(.file(line: Self.triage, path: path))
        #expect(page.isLit(helpers, in: "f"))
        #expect(!page.isLit(lib, in: "f") && !page.isLit(scripts, in: "f"))

        page.toggle(lib, in: "f")
        #expect(!page.isExpanded(lib, in: "f"))
        #expect(page.selection == .file(line: Self.triage, path: path))
        #expect(page.tab == path)
        #expect(page.editorAddress(in: flow)?.file == path)
        #expect(page.isLit(lib, in: "f"))
        #expect(!page.isLit(scripts, in: "f"))

        page.toggle(scripts, in: "f")
        #expect(page.isLit(scripts, in: "f"))
        page.toggle(scripts, in: "f")
        page.toggle(lib, in: "f")
        #expect(page.isLit(helpers, in: "f"))
        #expect(!page.isLit(lib, in: "f"))

        // Nothing of it open: a collapsed folder stays dark and the selection stays.
        page.select(.line(Self.triage))
        page.toggle(scripts, in: "f")
        #expect(!page.isLit(scripts, in: "f"))
        #expect(page.selection == .line(Self.triage))
        // What was collapsed in one flow says nothing of another.
        #expect(page.isExpanded(scripts, in: "other"))
    }

    @Test("Show selects the line and expands the rows above it until the user collapses one")
    func showAndCollapse() throws {
        let flow = Self.defaultFlow
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        let tree = FlowsPage.tree(of: flow)
        let planning = tree[0]
        let plan = try #require(Self.node("line/\(Self.plan)", in: tree))
        // Collapsed until the user expands them; what is selected does not hold them open.
        #expect(!page.isExpanded(planning, in: "default"))
        page.select(.line(Self.planGate))
        #expect(!page.isExpanded(planning, in: "default"))
        #expect(page.isLit(planning, in: "default"))
        page.select(nil)
        #expect(!page.isExpanded(planning, in: "default"))
        #expect(!page.isExpanded(plan, in: "default"))

        page.show(flow: "default", line: Self.planGate)
        #expect(page.selection == .line(Self.planGate))
        #expect(page.isExpanded(planning, in: "default"))
        #expect(!page.isExpanded(plan, in: "default"))

        // Show again elsewhere: what was shown stays in sight, nothing jumps.
        page.show(flow: "default", line: Self.keepClean)
        #expect(page.isExpanded(planning, in: "default"))

        // A line the Set field moves into a collapsed set stays in sight.
        let other = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        other.select(.line(Self.planGate))
        other.keepSelectionInSight(in: "default")
        #expect(other.isExpanded(planning, in: "default"))

        // Collapsing a row below a shown one keeps the rows above it expanded.
        page.show(.file(line: Self.plan, path: "critic-code.md"), in: "default")
        #expect(page.isExpanded(planning, in: "default") && page.isExpanded(plan, in: "default"))
        page.toggle(plan, in: "default")
        #expect(!page.isExpanded(plan, in: "default"))
        #expect(page.isExpanded(planning, in: "default"))
    }

    @Test("Collapsing a skill with its file open keeps the file shown and moves the light to its row, and back")
    func collapseSkillWithFile() throws {
        let flow = Self.defaultFlow
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        let tree = FlowsPage.tree(of: flow)
        let plan = try #require(Self.node("line/\(Self.plan)", in: tree))
        let file = try #require(Self.node("file/\(Self.plan)/critic-code.md", in: tree))
        let selected = FlowSelection.file(line: Self.plan, path: "critic-code.md")
        page.toggle(tree[0], in: "default")
        page.toggle(plan, in: "default")
        page.select(selected)
        #expect(page.isLit(file, in: "default"))
        #expect(!page.isLit(plan, in: "default"))
        #expect(!page.isLit(tree[0], in: "default"))

        page.toggle(plan, in: "default")
        #expect(!page.isExpanded(plan, in: "default"))
        #expect(page.selection == selected)
        #expect(page.editorAddress(in: flow)?.file == "critic-code.md")
        #expect(page.isLit(plan, in: "default"))

        page.toggle(plan, in: "default")
        #expect(page.isExpanded(plan, in: "default"))
        #expect(page.selection == selected)
        #expect(!page.isLit(plan, in: "default"))
        #expect(page.isLit(file, in: "default"))

        // A click on the skill's row shows its form, always; the row stays as it was.
        page.select(.line(Self.plan))
        #expect(page.tab == nil)
        #expect(page.isExpanded(plan, in: "default"))
        #expect(page.isLit(plan, in: "default"))
        #expect(!page.isLit(file, in: "default"))

        // So does collapsing a set: what shows stays, the set takes the light.
        page.select(selected)
        page.toggle(tree[0], in: "default")
        #expect(page.selection == selected)
        #expect(page.isLit(tree[0], in: "default"))
    }

    @Test("⌫ deletes only the row lit: a collapsed folder, skill or set lit in the row's place deletes nothing")
    func deleteKeyFollowsTheLight() throws {
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        let nested = FlowsPage.tree(of: Self.nestedSkill)
        let skill = try #require(Self.node("line/skills/triage", in: nested))
        let scripts = try #require(Self.node("folder/skills/triage/scripts", in: nested))
        let file = FlowSelection.file(line: Self.triage, path: "scripts/parse.py")
        page.toggle(skill, in: "f")
        page.select(file)
        #expect(page.rowToDelete(among: nested, in: "f") == file)

        page.toggle(scripts, in: "f")
        #expect(page.isLit(scripts, in: "f"))
        #expect(page.rowToDelete(among: nested, in: "f") == nil)
        page.toggle(scripts, in: "f")
        #expect(page.rowToDelete(among: nested, in: "f") == file)

        page.toggle(skill, in: "f")
        #expect(page.isLit(skill, in: "f"))
        #expect(page.rowToDelete(among: nested, in: "f") == nil)
        // A click selects the skill: then the row lit is the row that goes.
        page.select(.line(Self.triage))
        #expect(page.rowToDelete(among: nested, in: "f") == .line(Self.triage))

        let tree = FlowsPage.tree(of: Self.defaultFlow)
        page.select(.line(Self.planGate))
        #expect(page.isLit(tree[0], in: "default"))
        #expect(page.rowToDelete(among: tree, in: "default") == nil)
        page.select(.set("planning"))
        #expect(page.rowToDelete(among: tree, in: "default") == .set("planning"))
    }

    @Test("A right click keeps what the selected row, or the skill of the file open, shows; other rows get selected")
    func menuKeepsWhatShows() throws {
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        let tree = FlowsPage.tree(of: Self.nestedSkill)
        let skill = try #require(Self.node("line/skills/triage", in: tree))
        let scripts = try #require(Self.node("folder/skills/triage/scripts", in: tree))
        let parse = try #require(Self.node("file/skills/triage/scripts/parse.py", in: tree))
        let main = try #require(Self.node("file/skills/triage/SKILL.md", in: tree))
        let open = FlowSelection.file(line: Self.triage, path: "scripts/parse.py")

        page.select(open)
        page.problem = FlowProblem(line: Self.triage, text: "Couldn’t save")
        page.selectForMenu(skill)
        page.selectForMenu(parse)
        page.selectForMenu(scripts)
        #expect(page.selection == open)
        #expect(page.tab == "scripts/parse.py")
        #expect(page.problem != nil)

        page.selectForMenu(main)
        #expect(page.selection == .file(line: Self.triage, path: "SKILL.md"))

        page.select(.line(Self.triage))
        page.problem = FlowProblem(line: Self.triage, text: "Couldn’t save")
        page.selectForMenu(skill)
        #expect(page.selection == .line(Self.triage))
        #expect(page.problem != nil)
        page.selectForMenu(parse)
        #expect(page.selection == open)

        let other = FlowsPage.tree(of: Self.defaultFlow)
        page.selectForMenu(try #require(Self.node("line/\(Self.plan)", in: other)))
        #expect(page.selection == .line(Self.plan))
        #expect(page.tab == nil)
    }

    @Test("A new skill and a copy of one show their form over an expanded row, also once a save names them")
    func newSkillExpanded() throws {
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        func row(_ line: FlowLine) throws -> FlowTreeNode {
            let flow = Flow(slug: "work", name: "Work", lines: [line])
            return try #require(FlowsPage.tree(of: flow).first)
        }

        page.add(.skill, to: "work")
        var draft = try #require(page.draft?.line)
        #expect(page.selection == .line("skills/+new") && FlowsPage.isDraft(draft.id))
        #expect(try row(draft).children.map(\.name) == ["SKILL.md"])
        #expect(page.isExpanded(try row(draft), in: "work"))

        draft.title = "Plan"
        let saved = try #require(page.lineToSave(draft, in: Flow(slug: "work", name: "Work")))
        #expect(saved.id == "skills/plan" && page.selection == .line(saved.id))
        #expect(page.isExpanded(try row(saved), in: "work"))

        page.add(.skill, to: "work")
        var closed = try #require(page.draft?.line)
        closed.title = "Later"
        page.select(nil)
        let late = try #require(page.lineToSave(closed, in: Flow(slug: "work", name: "Work")))
        #expect(late.id == "skills/later")
        #expect(page.isExpanded(try row(late), in: "work"))

        let copy = FlowsPage.duplicate(
            saved,
            in: Flow(slug: "work", name: "Work", lines: [saved]),
            reserved: flowDialect.reservedNames
        )
        page.showNew(copy, in: "work")
        #expect(copy.id == "skills/plan-copy" && page.selection == .line(copy.id))
        #expect(page.isExpanded(try row(copy), in: "work"))

        let subagent = FlowsPage.blank(.subagent, agent: .claude, name: "worker")
        page.showNew(subagent, in: "work")
        #expect(!page.toggledRows.contains("work/\(FlowSelection.line(subagent.id).key)"))
    }

    @Test("An open file gone from the flow shows the skill's settings; one still there and SKILL.md stay")
    func openFileGone() throws {
        var flow = Self.defaultFlow
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.select(.file(line: Self.plan, path: "critic-code.md"))
        #expect(!page.isOpenFileGone(in: flow))
        page.closeOpenFileIfGone(in: flow)
        #expect(page.selection == .file(line: Self.plan, path: "critic-code.md"))

        let index = try #require(flow.lines.firstIndex { $0.id == Self.plan })
        flow.lines[index].files.removeAll { $0.path == "critic-code.md" }
        #expect(page.isOpenFileGone(in: flow))
        page.closeOpenFileIfGone(in: flow)
        #expect(page.selection == .line(Self.plan))
        #expect(page.tab == nil)
        #expect(page.editorAddress(in: flow) == FlowEditorAddress(flow: "default", line: Self.plan))

        page.select(.file(line: Self.plan, path: "SKILL.md"))
        #expect(!page.isOpenFileGone(in: flow))
    }

    @Test("A click on a folder only collapses it: no selection, the file open stays")
    func folderHasNoScreen() throws {
        let flow = Self.nestedSkill
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        let tree = FlowsPage.tree(of: flow)
        let scripts = try #require(Self.node("folder/skills/triage/scripts", in: tree))
        #expect(scripts.selection == nil)
        page.select(.line(Self.triage))
        page.toggle(scripts, in: "f")
        #expect(!page.isExpanded(scripts, in: "f"))
        #expect(page.selection == .line(Self.triage))
        #expect(!page.isLit(scripts, in: "f"))
    }

    @Test("A new line shows in the tree where it goes and keeps its row selected once its first save names it")
    func newLineInTree() async throws {
        let flows = FlowsStore(store: FakeFlowStore([Self.defaultFlow]), plugins: nil, dialect: flowDialect)
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.add(.rule, to: "default", set: "planning")
        let flow = try #require(flows.flow("default"))
        let tree = page.tree(of: flow, flows: flows)
        // A rule: after the set's rule, before its skill.
        let draft = "rules/+new.md"
        #expect(
            tree[0].children.map(\.id).prefix(3)
                == ["line/\(Self.planMode)", "line/\(draft)", "line/\(Self.plan)"]
        )
        #expect(tree[0].children[1].name == "Untitled")
        let address = try #require(page.editorAddress(in: flow))
        #expect(address.line == draft)
        let blank = FlowsPage.blank(.rule, agent: .claude)
        try await page.saveText("Plan first.", at: address, shown: blank, flows: flows)
        let rule = "rules/rule.md"
        #expect(flows.flow("default")?.line(rule)?.text == "Plan first.")
        #expect(flows.flow("default")?.line(rule)?.group == "planning")
        #expect(page.selection == .line(rule))
        try await page.saveText("Plan first, always.", at: address, shown: blank, flows: flows)
        #expect(flows.flow("default")?.line(rule)?.text == "Plan first, always.")
        #expect(flows.flow("default")?.lines.count == Self.defaultFlow.lines.count + 1)
    }

    // MARK: - Delete and Undo

    @Test("Delete selects the first skill; Undo brings the line back at its place and selects it in sight")
    func deleteAndUndoLine() async throws {
        let flows = FlowsStore(store: FakeFlowStore([Self.defaultFlow]), plugins: nil, dialect: flowDialect)
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.select(.line(Self.onlyPlan))
        let planning = FlowsPage.tree(of: Self.defaultFlow)[0]
        #expect(!page.isExpanded(planning, in: "default"))

        try await page.delete(.line(Self.onlyPlan), in: "default", flows: flows)
        #expect(flows.flow("default")?.line(Self.onlyPlan) == nil)
        #expect(page.selection == .line(Self.plan))
        #expect(page.isExpanded(planning, in: "default"))
        #expect(flows.deletions.pending.last?.deletion.title == "Deleted “Only the plan while planning”")
        #expect(flows.deletions.pending.last?.deletion.detail == nil)
        #expect(flows.deletions.pending.last?.deletion.flow == "default")

        try await Self.undoLast(page, flows: flows)
        #expect(flows.flow("default")?.lines.map(\.id) == Self.defaultFlow.lines.map(\.id))
        #expect(page.selection == .line(Self.onlyPlan))
        #expect(flows.deletions.pending.isEmpty)
        #expect(page.mayWrite(FlowEditorAddress(flow: "default", line: Self.onlyPlan)))

        // A whole skill: then the first line of the flow, wherever it is.
        try await page.delete(.line(Self.plan), in: "default", flows: flows)
        #expect(page.selection == .line(Self.planMode))
        try await Self.undoLast(page, flows: flows)
        #expect(page.selection == .line(Self.plan))
    }

    @Test("Undo shows the flow it was deleted from; a failed Undo takes the offer down and says why")
    func undoInOtherFlow() async throws {
        let flows = FlowsStore(
            store: FakeFlowStore([Self.defaultFlow, Self.strictFlow]),
            plugins: nil,
            dialect: flowDialect
        )
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.flow = "default"
        try await page.delete(.line(Self.keepClean), in: "default", flows: flows)
        page.showFlow(try #require(flows.flow("strict-review")), flows: flows)
        #expect(page.flow == "strict-review")
        // The first row, its set, which stays collapsed.
        #expect(page.selection == .set("swift"))
        #expect(
            !page.isExpanded(
                FlowsPage.tree(of: try #require(flows.flow("strict-review")))[0],
                in: "strict-review"
            )
        )
        try await Self.undoLast(page, flows: flows)
        #expect(page.flow == "default")
        #expect(page.selection == .line(Self.keepClean))

        try await page.delete(.line(Self.keepClean), in: "default", flows: flows)
        try await flows.saveLine(Self.defaultFlow.lines[0], in: "default", approvedByUser: true)
        await #expect(throws: FlowStoreError.changedSince(flow: "default", line: Self.keepClean)) {
            try await Self.undoLast(page, flows: flows)
        }
        #expect(flows.deletions.pending.isEmpty)
        #expect(page.importNote?.flow == "default")
        #expect(page.importNote?.isProblem == true)
    }

    @Test(
        "Delete of the open file shows the skill's settings and drops its late saves; Undo brings it back and opens it"
    )
    func deleteAndUndoFile() async throws {
        let flows = FlowsStore(store: FakeFlowStore([Self.defaultFlow]), plugins: nil, dialect: flowDialect)
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.select(.file(line: Self.plan, path: "critic-code.md"))
        let flow = try #require(flows.flow("default"))
        let address = try #require(page.editorAddress(in: flow))
        let shown = try #require(flow.line(Self.plan))

        try await page.delete(.file(line: Self.plan, path: "SKILL.md"), in: "default", flows: flows)
        #expect(flows.deletions.pending.isEmpty)
        try await page.delete(.file(line: Self.plan, path: "critic-code.md"), in: "default", flows: flows)
        #expect(page.selection == .line(Self.plan))
        #expect(page.tab == nil)
        #expect(flows.deletions.pending.last?.deletion.title == "Deleted critic-code.md")
        #expect(flows.deletions.pending.last?.deletion.detail == "Moved to the Trash.")
        #expect(!page.mayWrite(address))
        try await page.saveText("# Changed", at: address, shown: shown, flows: flows)
        #expect(Self.files(of: Self.plan, in: flows) == ["critic-intent.md"])

        try await Self.undoLast(page, flows: flows)
        #expect(Self.files(of: Self.plan, in: flows) == ["critic-code.md", "critic-intent.md"])
        #expect(page.selection == .file(line: Self.plan, path: "critic-code.md"))
        #expect(page.tab == "critic-code.md")
        #expect(page.mayWrite(address))
    }

    @Test("A version picked in a file's History goes into that file, which shows; a file deleted since stays deleted")
    func restoreFileVersion() async throws {
        let store = FakeFlowStore([Self.defaultFlow])
        store.fileVersions.withLock {
            $0["critic-code.md"] = [
                FlowLineVersion(stamp: "20261105-101500-000", text: "# Old", changedBy: .user)
            ]
        }
        let flows = FlowsStore(store: store, plugins: nil, dialect: flowDialect)
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.select(.line(Self.keepClean))

        let versions = await flows.history(ofFile: "critic-code.md", line: Self.plan, in: "default")
        #expect(versions.map(\.text) == ["# Old"])
        #expect(versions.first?.changedBy == .user)
        #expect(versions.first?.date != nil)
        #expect(await flows.history(ofFile: "critic-intent.md", line: Self.plan, in: "default").isEmpty)

        let text = try #require(versions.first?.text)
        try await page.restoreFile(text, path: "critic-code.md", of: Self.plan, in: "default", flows: flows)
        #expect(Self.fileText("critic-code.md", of: Self.plan, in: flows) == "# Old")
        #expect(page.selection == .file(line: Self.plan, path: "critic-code.md"))
        #expect(page.tab == "critic-code.md")

        // Showing already, it stays as it is.
        try await page.restoreFile("# Older", path: "critic-code.md", of: Self.plan, in: "default", flows: flows)
        #expect(Self.fileText("critic-code.md", of: Self.plan, in: flows) == "# Older")
        #expect(page.selection == .file(line: Self.plan, path: "critic-code.md"))

        try await page.delete(.file(line: Self.plan, path: "critic-code.md"), in: "default", flows: flows)
        try await page.restoreFile(text, path: "critic-code.md", of: Self.plan, in: "default", flows: flows)
        #expect(Self.files(of: Self.plan, in: flows) == ["critic-intent.md"])
        #expect(page.selection == .line(Self.plan))
    }

    @Test("A skill's own file shows as a click on its row does, only if it does not show yet")
    func showFile() {
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.select(.line(Self.plan))
        page.history = [FlowHistoryEntry(text: "", date: nil, changedBy: nil)]
        page.showFile("SKILL.md", of: Self.plan)
        #expect(page.selection == .file(line: Self.plan, path: "SKILL.md"))
        #expect(page.history.isEmpty)
        page.history = [FlowHistoryEntry(text: "", date: nil, changedBy: nil)]
        page.showFile("SKILL.md", of: Self.plan)
        #expect(page.history.count == 1)
    }

    @Test("Delete set leaves its lines and selects the first skill; Undo puts the set back with them and selects it")
    func deleteAndUndoSet() async throws {
        let flows = FlowsStore(store: FakeFlowStore([Self.defaultFlow]), plugins: nil, dialect: flowDialect)
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.select(.set("planning"))
        try await page.delete(.set("planning"), in: "default", flows: flows)
        let flow = try #require(flows.flow("default"))
        #expect(flow.groups.isEmpty)
        #expect(flow.lines.count == Self.defaultFlow.lines.count)
        #expect(page.selection == .line(Self.plan))
        #expect(flows.deletions.pending.last?.deletion.title == "Deleted the set “Planning”; its lines stay")
        #expect(page.setToSave(FlowGroup(id: "planning", name: "P"), in: flow) == nil)

        try await Self.undoLast(page, flows: flows)
        #expect(flows.flow("default")?.groups.map(\.id) == ["planning"])
        #expect(flows.flow("default")?.line(Self.plan)?.group == "planning")
        #expect(page.selection == .set("planning"))
        #expect(page.setToSave(FlowGroup(id: "planning", name: "P"), in: try #require(flows.flow("default"))) != nil)
    }

    // MARK: - Editor saves

    @Test("An editor writes where it opened; a save to a line or file deleted, renamed or gone since is dropped")
    func editorSaves() async throws {
        let store = FakeFlowStore([Self.defaultFlow])
        let flows = FlowsStore(store: store, plugins: nil, dialect: flowDialect)
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.select(.line(Self.keepClean))
        var flow = try #require(flows.flow("default"))
        let rule = try #require(page.editorAddress(in: flow))
        page.select(.file(line: Self.plan, path: "critic-intent.md"))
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
        page.select(.file(line: Self.plan, path: "critic-intent.md"))
        try await page.renameFile("critic-intent.md", to: "intent.md", of: Self.plan, in: "default", flows: flows)
        #expect(page.selection == .file(line: Self.plan, path: "intent.md"))
        try await page.saveText(
            "# Lost",
            at: file,
            shown: try #require(flows.flow("default")?.line(Self.plan)),
            flows: flows
        )
        #expect(Self.files(of: Self.plan, in: flows) == ["critic-code.md", "intent.md"])
        try await page.createFile("notes.md", of: Self.plan, in: "default", flows: flows)
        #expect(page.selection == .file(line: Self.plan, path: "notes.md"))
        #expect(page.tab == "notes.md")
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
