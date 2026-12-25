import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The tree, the selection, the captions, the editor's saves and Undo of Settings › Flows, on the
/// flows of the page's sample data: Default with its planning set, and Strict review.
extension FlowsPageTests {
    private static func file(_ path: String, _ text: String = "text\n", executable: Bool = false) -> FlowSkillFile {
        FlowSkillFolder.file(path: path, data: Data(text.utf8), executable: executable)
    }

    private static func check(
        _ id: String,
        _ title: String,
        _ timing: FlowToolCheck.Timing,
        _ tools: String,
        _ action: FlowCheckAction = .command("x"),
        set: String? = nil
    ) -> FlowLine {
        FlowLine(
            id: id,
            title: title,
            set: set,
            kind: .toolCheck(FlowToolCheck(timing: timing, tools: tools, action: action, timeLimit: .seconds(10)))
        )
    }

    /// Default: two rules, and a planning set with a skill and its two critics, two checks, a rule
    /// and a hook.
    static let defaultFlow = Flow(
        slug: "default",
        name: "Default",
        lines: [
            FlowLine(id: "keep-clean", title: "Keep the main context clean", kind: .rule(text: "Hand work out.")),
            FlowLine(id: "split-work", title: "Split independent work", kind: .rule(text: "Split it.")),
            FlowLine(
                id: "plan",
                title: "How to plan",
                set: "planning",
                kind: .skill(
                    FlowSkill(
                        name: "plan",
                        when: "Only when asked for a plan",
                        body: "# Plan",
                        files: [file("critic-code.md", "# Code critic\n"), file("critic-intent.md")]
                    )
                )
            ),
            check("plan-gate", "Plan check before approval", .before, "ExitPlanMode, AskUserQuestion", set: "planning"),
            FlowLine(id: "plan-mode", title: "Plan mode through the skill", set: "planning", kind: .rule(text: "x")),
            check("only-plan", "Only the plan while planning", .before, "Edit, Write, NotebookEdit", set: "planning"),
            FlowLine(
                id: "end-hook",
                title: "Clear the planning mark",
                set: "planning",
                kind: .rawHook(FlowRawHook(event: "SessionEnd", handler: #"{ "type": "command", "command": "rm" }"#))
            ),
        ],
        sets: [FlowSet(id: "planning", name: "Planning", about: "Planning before non-trivial work")],
        folders: ["plan": "planning", "plan-gate": "planning", "plan-mode": "planning", "only-plan": "planning"]
    )

    /// Strict review, as the page's sample data has it.
    static let strictFlow: Flow = {
        func role(_ id: String, _ title: String, _ model: FlowRole.Model, _ access: FlowRole.Access) -> FlowLine {
            FlowLine(
                id: id,
                title: title,
                kind: .role(FlowRole(callItFor: "x", instructions: "Do it.", model: model, access: access))
            )
        }
        return Flow(
            slug: "strict-review",
            name: "Strict review",
            lines: [
                FlowLine(id: "ctx", title: "Keep the main context clean", kind: .rule(text: "Hand work out.")),
                FlowLine(id: "plan", title: "Plan before big changes", kind: .rule(text: "Plan first.")),
                FlowLine(
                    id: "status",
                    title: "Add git status to each message",
                    kind: .messageCommand(FlowCommand(command: "git status --short", timeLimit: .seconds(60)))
                ),
                FlowLine(
                    id: "swift",
                    title: "Swift style",
                    set: "swift",
                    kind: .ruleWhenFits(when: "Writing or reviewing Swift code", text: "Structured concurrency only.")
                ),
                FlowLine(
                    id: "release-notes",
                    title: "release-notes",
                    kind: .skill(
                        FlowSkill(
                            name: "release-notes",
                            when: "Writing release notes from the git log",
                            body: "Group by type.",
                            files: [
                                file("scripts/collect.sh", "#!/bin/sh\ngit log\n", executable: true),
                                file("template.md", "## Features\n"),
                            ]
                        )
                    )
                ),
                role("worker", "Worker", .sameAsMain, .canEdit),
                FlowLine(
                    id: "worker-done",
                    title: "When it finishes: swift build",
                    kind: .roleDone(FlowRoleDone(role: "worker", command: "swift build", timeLimit: .seconds(300)))
                ),
                role("reviewer", "Reviewer", .opus, .readOnly),
                role("explorer", "Explorer", .haiku, .readOnly),
                FlowLine(
                    id: "review",
                    title: "The Reviewer checks the changes",
                    kind: .finishCheck(
                        FlowFinishCheck(
                            condition: .filesChanged,
                            action: .handTo(role: "reviewer", message: "Review the changes of this reply.")
                        )
                    )
                ),
                FlowLine(
                    id: "tests",
                    title: "Run swift test",
                    kind: .finishCheck(
                        FlowFinishCheck(
                            condition: .filesChanged,
                            action: .command("swift test"),
                            timeLimit: .seconds(600)
                        )
                    )
                ),
                check("format", "After each edit: swift format", .after, "Edit, Write", set: "swift"),
                check("plan-gate", "Plan check before approval", .before, "ExitPlanMode"),
                check(
                    "commit",
                    "Before git commit: remind the commit style",
                    .before,
                    "Bash: git commit",
                    .reminder("x")
                ),
                FlowLine(
                    id: "precompact",
                    title: "PreCompact · ./scripts/save-notes.sh",
                    kind: .rawHook(FlowRawHook(event: "PreCompact", matcher: "auto", handler: "{}"))
                ),
                FlowLine(id: "team", title: "team-conventions", kind: .plugin(name: "team-conventions")),
            ],
            sets: [FlowSet(id: "swift", name: "Swift", about: "How Swift is written here")]
        )
    }()

    /// team-conventions from git: four skills, an agent, a hook; `waiting` for an update not allowed.
    static func teamPlugin(waiting: Bool = false) -> ImportedFlowPlugin {
        ImportedFlowPlugin(
            slug: "team-conventions",
            source: .git("https://github.com/acme/claude-conventions.git"),
            contents: FlowPluginContents(
                name: "team-conventions",
                skills: ["commits", "reviews", "naming", "docs"].map {
                    FlowPluginItem(name: $0, description: "About \($0)")
                },
                agents: [FlowPluginItem(name: "linter", description: "Linting")],
                hooks: [FlowPluginHook(event: "PostToolUse", matcher: "Edit|Write", handler: "./lint.sh")]
            ),
            allowKey: waiting ? "key" : nil,
            isAllowed: !waiting,
            loadedFolder: URL(filePath: "/imported/team-conventions@abc")
        )
    }

    private static func node(_ id: String, in tree: [FlowTreeNode]) -> FlowTreeNode? {
        tree.flatMap(\.flattened).first { $0.id == id }
    }

    // MARK: - Tree

    @Test("Default: the set on top with its lines by kind, a skill holding its files, the free lines below")
    func defaultTree() throws {
        let tree = FlowsPage.tree(of: Self.defaultFlow, dialect: flowDialect)
        #expect(tree.map(\.id) == ["set/planning", "line/keep-clean", "line/split-work"])
        let planning = tree[0]
        #expect(planning.name == "Planning")
        #expect(planning.check == .on)
        #expect(
            planning.children.compactMap(\.selection)
                == ["plan-mode", "plan", "plan-gate", "only-plan", "end-hook"].map(FlowSelection.line)
        )
        #expect(
            planning.children.map(\.when) == [
                "always", "the agent loads it", "before plan approval", "before Edit, Write…", "at session end",
            ]
        )
        let plan = planning.children[1]
        #expect(plan.children.map(\.name) == ["SKILL.md", "critic-code.md", "critic-intent.md"])
        #expect(plan.children[1].selection == .file(line: "plan", path: "critic-code.md"))
        #expect(plan.children.allSatisfy { $0.check == nil && $0.when.isEmpty })
        #expect(tree.flatMap(\.flattened).allSatisfy { !$0.isOff && !$0.isWaiting })
        #expect(FlowsPage.firstSelection(in: tree) == .line("plan"))
        #expect(tree.map(\.when) == ["", "always", "always"])
    }

    @Test("Strict review: the set, the plugin with what it holds, then lines by kind; a role holds its finish line")
    func strictTree() throws {
        let tree = FlowsPage.tree(
            of: Self.strictFlow,
            waiting: ["tests"],
            plugins: ["team": .waitingForAllow(Self.teamPlugin(waiting: true))],
            dialect: flowDialect
        )
        #expect(
            tree.map(\.id) == [
                "set/swift", "plugin/team", "line/ctx", "line/plan", "line/release-notes", "line/worker",
                "line/reviewer", "line/explorer", "line/status", "line/plan-gate", "line/commit", "line/review",
                "line/tests", "line/precompact",
            ]
        )
        #expect(tree[0].children.map(\.id) == ["line/swift", "line/format"])
        #expect(tree[0].children.map(\.when) == ["when it fits", "after Edit, Write"])

        let plugin = tree[1]
        #expect(plugin.name == "team-conventions")
        #expect(plugin.tag == "plugin · git")
        #expect(plugin.when == "updated · waits for Allow")
        #expect(plugin.isWaiting && plugin.check == .waiting)
        #expect(
            plugin.children.map(\.name) == [
                "commits", "reviews", "naming", "docs", "linter", "PostToolUse · Edit|Write",
            ]
        )
        #expect(plugin.children.last?.when == "after Edit, Write: ./lint.sh")
        #expect(plugin.children.last?.selection == .pluginItem(plugin: "team", item: "hook:0"))
        #expect(plugin.children.allSatisfy { $0.check == nil })

        let notes = try #require(Self.node("line/release-notes", in: tree))
        #expect(notes.children.map(\.name) == ["SKILL.md", "scripts", "template.md"])
        #expect(notes.children[1].children.map(\.name) == ["collect.sh"])
        #expect(notes.children[1].children.map(\.isExecutable) == [true])
        #expect(notes.children.map(\.isExecutable) == [false, false, false])
        let worker = try #require(Self.node("line/worker", in: tree))
        #expect(worker.children.map(\.id) == ["line/worker-done"])
        #expect(worker.children[0].when == "when Worker finishes")
        #expect(worker.children[0].check == .on)

        func when(_ id: String) -> String? { Self.node("line/" + id, in: tree)?.when }
        #expect(when("ctx") == "always")
        #expect(when("worker") == "the agent hands work to it")
        #expect(when("status") == "on each message")
        #expect(when("plan-gate") == "before plan approval")
        #expect(when("commit") == "before Bash: git commit")
        #expect(when("review") == "doesn’t run")
        #expect(when("tests") == "waits for Allow")
        #expect(Self.node("line/tests", in: tree)?.check == .waiting)
        #expect(when("precompact") == "before compaction")

        let allowed = FlowsPage.tree(
            of: Self.strictFlow,
            plugins: ["team": .loads(Self.teamPlugin())],
            dialect: flowDialect
        )
        #expect(allowed[1].when.isEmpty && allowed[1].check == .on)
        var fresh = Self.teamPlugin(waiting: true)
        fresh.loadedFolder = nil
        #expect(
            FlowsPage.tree(of: Self.strictFlow, plugins: ["team": .waitingForAllow(fresh)], dialect: flowDialect)[1]
                .when == "waits for Allow"
        )
        #expect(
            FlowsPage.tree(of: Self.strictFlow, plugins: ["team": .missing], dialect: flowDialect)[1].when
                == "not imported on this Mac"
        )
    }

    @Test("A finish line whose role is gone sits at the top level after the roles; one of a role in a set goes with it")
    func orphanFinishLines() {
        var worker = Self.role("worker", "Worker")
        worker.set = "review"
        let flow = Flow(
            slug: "f",
            name: "F",
            lines: [
                FlowLine(id: "status", title: "Status", kind: .messageCommand(FlowCommand(command: "git status"))),
                Self.done("orphan", role: "gone"), Self.done("worker-done", role: "worker"), worker,
                Self.role("reviewer", "Reviewer"), FlowLine(id: "rule", title: "Rule", kind: .rule(text: "x")),
                // A rule named as a role is not one: its finish line has no role.
                Self.done("not-a-role", role: "rule"),
            ],
            sets: [FlowSet(id: "review", name: "Review")]
        )
        let tree = FlowsPage.tree(of: flow, dialect: flowDialect)
        #expect(
            tree.map(\.id) == [
                "set/review", "line/rule", "line/reviewer", "line/orphan", "line/not-a-role", "line/status",
            ]
        )
        #expect(tree[0].children.map(\.id) == ["line/worker"])
        #expect(tree[0].children[0].children.map(\.id) == ["line/worker-done"])
        #expect(tree[3].name == "When it finishes")
        #expect(tree[3].when == "when gone finishes")
        #expect(tree[3].isOff && tree[3].check == .held)
    }

    @Test(
        "A set that is off greys its lines and holds their ticks; a line off stays off; a missing set's line is greyed on top"
    )
    func setOffGreysLines() {
        var flow = Self.defaultFlow
        flow.sets[0].enabled = false
        flow.lines[5].enabled = false
        var lost = FlowLine(id: "lost", title: "Lost", kind: .rule(text: "x"))
        lost.set = "gone"
        flow.lines.append(lost)
        let tree = FlowsPage.tree(of: flow, dialect: flowDialect)
        let planning = tree[0]
        #expect(planning.isOff && planning.check == .off)
        #expect(planning.children.allSatisfy { $0.isOff })
        #expect(planning.children.map(\.check) == [.held, .held, .held, .off, .held])
        #expect(planning.children[1].children.allSatisfy { $0.isOff })
        #expect(tree.map(\.id) == ["set/planning", "line/keep-clean", "line/split-work", "line/lost"])
        #expect(tree[3].isOff && tree[3].check == .held)
        #expect(!tree[1].isOff && tree[1].check == .on)
    }

    @Test("A line on with a setting the agent has not is greyed, its tick held, and the note says what to change")
    func retired() throws {
        let strict = Self.strictFlow
        let node = try #require(FlowsPage.tree(of: strict, dialect: flowDialect).first { $0.id == "line/tests" })
        #expect(node.isOff && node.check == .held && node.when == "doesn’t run")
        func note(_ id: String) throws -> String? {
            FlowsPage.retiredNote(of: try #require(strict.line(id)), dialect: flowDialect)
        }
        #expect(
            try note("tests")
                == "Doesn’t run: Claude has no “When files changed”. Choose Every reply to turn it on."
        )
        #expect(try note("review")?.contains("can’t hand a reply to a role") == true)
        #expect(try note("format") == nil)
    }

    // MARK: - Captions

    @Test("Each kind has its label, path and Claude Code's words; each control its muted line")
    func captions() throws {
        let strict = Self.strictFlow
        let flow = Self.defaultFlow
        func line(_ id: String, in flow: Flow) throws -> FlowLine { try #require(flow.line(id)) }
        func caption(_ row: FlowPaneRow, _ id: String, in flow: Flow) throws -> String? {
            FlowsPage.caption(for: row, of: try line(id, in: flow), in: flow, dialect: flowDialect)?.text
        }

        #expect(FlowsPage.kindLabel(of: try line("plan", in: flow)) == "Skill")
        #expect(FlowsPage.path(of: try line("plan", in: flow), in: flow) == "planning/plan/")
        #expect(FlowsPage.path(of: try line("plan-gate", in: flow), in: flow) == "planning/plan-gate.md")
        #expect(FlowsPage.path(of: try line("keep-clean", in: flow), in: flow) == "keep-clean.md")
        #expect(FlowsPage.kindLabel(of: try line("worker-done", in: strict)) == "Command when it finishes")

        let technical = [
            "ctx", "swift", "release-notes", "worker", "worker-done", "status", "plan-gate", "format", "tests",
            "precompact",
        ]
        .map { id in strict.line(id).map { FlowsPage.technical(of: $0, dialect: flowDialect) } }
        #expect(
            technical == [
                "SessionStart · in context", "read on demand", "Skill · drakkar:release-notes", "subagent · worker",
                "SubagentStop · worker", "UserPromptSubmit", "PreToolUse · ExitPlanMode", "PostToolUse · Edit, Write",
                "Stop · when files changed", "PreCompact · auto",
            ]
        )
        #expect(FlowsPage.technical(of: try line("end-hook", in: flow), dialect: flowDialect) == "SessionEnd")

        let gate = try #require(
            FlowsPage.caption(for: .when, of: try line("plan-gate", in: flow), in: flow, dialect: flowDialect)
        )
        #expect(gate.text == "before plan approval · PreToolUse")
        #expect(gate.parts.map(\.isTechnical) == [false, true])
        #expect(try caption(.when, "plan", in: flow) == "Skill · drakkar:plan")
        #expect(try caption(.when, "keep-clean", in: flow) == "SessionStart · in context")
        #expect(try caption(.when, "tests", in: strict) == "Stop · before the agent finishes a reply")
        #expect(try caption(.callItFor, "worker", in: strict) == "subagent · worker")
        #expect(try caption(.access, "worker", in: strict) == "It may change files in the tab’s folder")
        #expect(try caption(.access, "reviewer", in: strict) == "It reads and reports; it changes no files")
        #expect(
            try caption(.runs, "plan-gate", in: strict)
                == "The tool call comes on stdin as JSON; exit 1 stops the agent"
        )
        #expect(
            try caption(.runs, "commit", in: strict)
                == "The agent gets this text before using the tool; nothing is stopped"
        )
        #expect(
            try caption(.runs, "worker-done", in: strict) == "If it fails, the Worker gets the output and keeps working"
        )
        #expect(try caption(.runs, "tests", in: strict) == "If it fails, the agent gets the output and keeps working")
        #expect(try caption(.runs, "status", in: strict) == "What it prints is added to your message for the agent")
        #expect(
            try caption(.role, "review", in: strict)
                == "Runs on the changed files once per reply; the agent fixes what it finds"
        )
        #expect(try caption(.does, "review", in: strict) == nil)
        #expect(
            try caption(.event, "end-hook", in: flow) == "at session end · the JSON below goes to Claude Code as is"
        )
        #expect(
            try caption(.matcher, "precompact", in: strict)
                == "A tool name, auto or manual for compaction…; empty — always"
        )
        #expect(try caption(.model, "worker", in: strict) == nil)
        #expect(try caption(.set, "plan", in: flow) == nil)
        var off = flow
        off.sets[0].enabled = false
        #expect(try caption(.set, "plan", in: off) == "the set is off")

        #expect(FlowsPage.paneRows(of: try line("worker-done", in: strict)) == [.kind, .when, .runs])
        #expect(FlowsPage.paneRows(of: try line("review", in: strict)) == [.kind, .when, .does, .role, .set])
        #expect(FlowsPage.paneRows(of: try line("tests", in: strict)) == [.kind, .when, .does, .runs, .set])
        #expect(FlowsPage.paneRows(of: try line("precompact", in: strict)) == [.kind, .event, .matcher, .set])

        let entries = FlowsPage.pluginEntries(Self.teamPlugin().contents, dialect: flowDialect)
        #expect(entries.map { FlowsPage.when(of: $0, dialect: flowDialect) }.first == "the agent loads it")
        #expect(
            entries.map { FlowsPage.technical(of: $0, plugin: "team-conventions", dialect: flowDialect) }.first
                == "Skill · team-conventions:commits"
        )
        #expect(entries.last.map { FlowsPage.when(of: $0, dialect: flowDialect) } == "after Edit, Write")
        #expect(
            entries.last.map { FlowsPage.technical(of: $0, plugin: "team-conventions", dialect: flowDialect) }
                == "PostToolUse · Edit|Write"
        )
        #expect(
            entries[4].kind == .role
                && FlowsPage.when(of: entries[4], dialect: flowDialect) == "the agent hands work to it"
        )
    }

    @Test("The editor's text is the line's own field and goes back into it; a binary file is read only")
    func editorText() throws {
        for line in Self.strictFlow.lines + Self.defaultFlow.lines where !line.isPlugin {
            let text = FlowsPage.editorText(of: line)
            #expect(FlowsPage.replacingEditorText(of: line, with: text) == line)
            let edited = FlowsPage.replacingEditorText(of: line, with: text + " more")
            #expect(FlowsPage.editorText(of: edited) == text + " more")
            #expect(edited.kind != line.kind)
        }
        #expect(
            FlowsPage.editorText(of: try #require(Self.strictFlow.line("review")))
                == "Review the changes of this reply."
        )
        #expect(FlowsPage.editorText(of: Self.file("a.md", "# A")) == "# A")
        #expect(FlowsPage.editorText(of: FlowSkillFolder.file(path: "a.bin", data: Data([0x41, 0, 0x42]))) == nil)
        #expect(FlowsPage.editorText(of: FlowSkillFolder.file(path: "a.txt", data: Data([0xFF, 0xFE, 0x41]))) == nil)
        #expect(FlowsPage.placeholder(of: try #require(Self.strictFlow.line("status"))) == "A shell command")
    }

    // MARK: - Selection

    @Test("A skill's file row opens the file, its own row shows the form with no file open; the address follows")
    func selectionAndFiles() throws {
        let flow = Self.strictFlow
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.select(.line("release-notes"))
        #expect(page.tab == "SKILL.md")
        #expect(page.editorAddress(in: flow) == FlowEditorAddress(flow: "strict-review", line: "release-notes"))
        page.select(.file(line: "release-notes", path: "scripts/collect.sh"))
        #expect(page.tab == "scripts/collect.sh")
        #expect(page.editorAddress(in: flow)?.file == "scripts/collect.sh")
        page.select(.file(line: "release-notes", path: "template.md"))
        #expect(page.editorAddress(in: flow)?.file == "template.md")
        // The skill's own row shows its form: the editor's address no longer points at the file.
        page.select(.line("release-notes"))
        #expect(page.tab == "SKILL.md")
        #expect(page.openLine == "release-notes")
        #expect(page.editorAddress(in: flow) == FlowEditorAddress(flow: "strict-review", line: "release-notes"))
        // SKILL.md's row is the skill's own text.
        page.select(.file(line: "release-notes", path: "SKILL.md"))
        #expect(page.editorAddress(in: flow) == FlowEditorAddress(flow: "strict-review", line: "release-notes"))
        page.select(.line("worker"))
        #expect(page.tab == "SKILL.md")
        #expect(page.editorAddress(in: flow) == FlowEditorAddress(flow: "strict-review", line: "worker"))
        page.select(.set("swift"))
        #expect(page.openSet == "swift" && page.openLine == nil)
        #expect(page.editorAddress(in: flow) == nil)
        page.select(.plugin("team"))
        #expect(page.editorAddress(in: flow) == nil)

        page.resizeTree(to: 100)
        #expect(page.treeWidth == 220)
        page.resizeTree(to: 1000)
        #expect(page.treeWidth == 460)
        page.resizeTree(to: 333)
        #expect(page.treeWidth == 333)
    }

    private static let nestedSkill = Flow(
        slug: "f",
        name: "F",
        lines: [
            FlowLine(
                id: "triage",
                title: "triage",
                kind: .skill(
                    FlowSkill(
                        name: "triage",
                        when: "x",
                        body: "y",
                        files: [
                            file("scripts/parse.py", executable: true),
                            file("scripts/lib/helpers.py"),
                            file("references/format.md"),
                            file("notes.md"),
                        ]
                    )
                )
            )
        ]
    )

    @Test("A skill's files stand in folders under short names: SKILL.md, folders, files; a folder has no screen")
    func skillFileTree() throws {
        let tree = FlowsPage.tree(of: Self.nestedSkill, dialect: flowDialect)
        let skill = try #require(Self.node("line/triage", in: tree))
        #expect(skill.children.map(\.name) == ["SKILL.md", "references", "scripts", "notes.md"])
        #expect(
            skill.children.map(\.id) == [
                "file/triage/SKILL.md", "folder/triage/references", "folder/triage/scripts", "file/triage/notes.md",
            ]
        )
        let scripts = try #require(Self.node("folder/triage/scripts", in: tree))
        #expect(scripts.isFolder)
        #expect(scripts.selection == nil)
        #expect(scripts.check == nil)
        #expect(scripts.children.map(\.name) == ["lib", "parse.py"])
        #expect(scripts.children[1].selection == .file(line: "triage", path: "scripts/parse.py"))
        #expect(scripts.children[1].isExecutable)
        let helpers = try #require(Self.node("file/triage/scripts/lib/helpers.py", in: tree))
        #expect(helpers.name == "helpers.py")
        #expect(skill.holds(helpers.id))
    }

    @Test("A folder of a skill shows its rows until collapsed; collapsing only moves the light onto it")
    func skillFolderCollapses() throws {
        let flow = Self.nestedSkill
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        let tree = FlowsPage.tree(of: flow, dialect: flowDialect)
        let scripts = try #require(Self.node("folder/triage/scripts", in: tree))
        let lib = try #require(Self.node("folder/triage/scripts/lib", in: tree))
        let helpers = try #require(Self.node("file/triage/scripts/lib/helpers.py", in: tree))
        let path = "scripts/lib/helpers.py"
        #expect(page.isExpanded(scripts, in: "f") && page.isExpanded(lib, in: "f"))

        page.select(.file(line: "triage", path: path))
        #expect(page.isLit(helpers, in: "f"))
        #expect(!page.isLit(lib, in: "f") && !page.isLit(scripts, in: "f"))

        page.toggle(lib, in: "f")
        #expect(!page.isExpanded(lib, in: "f"))
        #expect(page.selection == .file(line: "triage", path: path))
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
        page.select(.line("triage"))
        page.toggle(scripts, in: "f")
        #expect(!page.isLit(scripts, in: "f"))
        #expect(page.selection == .line("triage"))
        // What was collapsed in one flow says nothing of another.
        #expect(page.isExpanded(scripts, in: "other"))
    }

    @Test("Show selects the line and expands the rows above it until the user collapses one")
    func showAndCollapse() throws {
        let flow = Self.defaultFlow
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        let tree = FlowsPage.tree(of: flow, dialect: flowDialect)
        let planning = tree[0]
        let plan = try #require(Self.node("line/plan", in: tree))
        // Collapsed until the user expands them; what is selected does not hold them open.
        #expect(!page.isExpanded(planning, in: "default"))
        page.select(.line("plan-gate"))
        #expect(!page.isExpanded(planning, in: "default"))
        #expect(page.isLit(planning, in: "default"))
        page.select(nil)
        #expect(!page.isExpanded(planning, in: "default"))
        #expect(!page.isExpanded(plan, in: "default"))

        page.show(flow: "default", line: "plan-gate")
        #expect(page.selection == .line("plan-gate"))
        #expect(page.isExpanded(planning, in: "default"))
        #expect(!page.isExpanded(plan, in: "default"))

        // Show again elsewhere: what was shown stays in sight, nothing jumps.
        page.show(flow: "default", line: "keep-clean")
        #expect(page.isExpanded(planning, in: "default"))

        // A line the Set field moves into a collapsed set stays in sight.
        let other = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        other.select(.line("plan-gate"))
        other.keepSelectionInSight(in: "default")
        #expect(other.isExpanded(planning, in: "default"))

        // Collapsing a row below a shown one keeps the rows above it expanded.
        page.show(.file(line: "plan", path: "critic-code.md"), in: "default")
        #expect(page.isExpanded(planning, in: "default") && page.isExpanded(plan, in: "default"))
        page.toggle(plan, in: "default")
        #expect(!page.isExpanded(plan, in: "default"))
        #expect(page.isExpanded(planning, in: "default"))
    }

    @Test("Collapsing a skill with its file open keeps the file shown and moves the light to its row, and back")
    func collapseSkillWithFile() throws {
        let flow = Self.defaultFlow
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        let tree = FlowsPage.tree(of: flow, dialect: flowDialect)
        let plan = try #require(Self.node("line/plan", in: tree))
        let file = try #require(Self.node("file/plan/critic-code.md", in: tree))
        let selected = FlowSelection.file(line: "plan", path: "critic-code.md")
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
        page.select(.line("plan"))
        #expect(page.tab == "SKILL.md")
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
        let nested = FlowsPage.tree(of: Self.nestedSkill, dialect: flowDialect)
        let skill = try #require(Self.node("line/triage", in: nested))
        let scripts = try #require(Self.node("folder/triage/scripts", in: nested))
        let file = FlowSelection.file(line: "triage", path: "scripts/parse.py")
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
        page.select(.line("triage"))
        #expect(page.rowToDelete(among: nested, in: "f") == .line("triage"))

        let tree = FlowsPage.tree(of: Self.defaultFlow, dialect: flowDialect)
        page.select(.line("plan-gate"))
        #expect(page.isLit(tree[0], in: "default"))
        #expect(page.rowToDelete(among: tree, in: "default") == nil)
        page.select(.set("planning"))
        #expect(page.rowToDelete(among: tree, in: "default") == .set("planning"))
    }

    @Test("A right click keeps what the selected row, or the skill of the file open, shows; other rows get selected")
    func menuKeepsWhatShows() throws {
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        let tree = FlowsPage.tree(of: Self.nestedSkill, dialect: flowDialect)
        let skill = try #require(Self.node("line/triage", in: tree))
        let scripts = try #require(Self.node("folder/triage/scripts", in: tree))
        let parse = try #require(Self.node("file/triage/scripts/parse.py", in: tree))
        let main = try #require(Self.node("file/triage/\(FlowFile.skillFileName)", in: tree))
        let open = FlowSelection.file(line: "triage", path: "scripts/parse.py")

        page.select(open)
        page.problem = FlowProblem(line: "triage", text: "Couldn’t save")
        page.selectForMenu(skill)
        page.selectForMenu(parse)
        page.selectForMenu(scripts)
        #expect(page.selection == open)
        #expect(page.tab == "scripts/parse.py")
        #expect(page.problem != nil)

        page.selectForMenu(main)
        #expect(page.selection == .file(line: "triage", path: FlowFile.skillFileName))

        page.select(.line("triage"))
        page.problem = FlowProblem(line: "triage", text: "Couldn’t save")
        page.selectForMenu(skill)
        #expect(page.selection == .line("triage"))
        #expect(page.problem != nil)
        page.selectForMenu(parse)
        #expect(page.selection == open)

        let other = FlowsPage.tree(of: Self.defaultFlow, dialect: flowDialect)
        page.selectForMenu(try #require(Self.node("line/plan", in: other)))
        #expect(page.selection == .line("plan"))
        #expect(page.tab == FlowFile.skillFileName)
    }

    @Test("A new skill and a copy of one show their form over an expanded row, also once a save names them")
    func newSkillExpanded() throws {
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        func row(_ line: FlowLine) throws -> FlowTreeNode {
            let flow = Flow(slug: "work", name: "Work", lines: [line])
            return try #require(FlowsPage.tree(of: flow, dialect: flowDialect).first)
        }

        page.add(.skill, to: "work")
        var draft = try #require(page.draft?.line)
        #expect(page.selection == .line(FlowsPage.draftID))
        #expect(try row(draft).children.map(\.name) == [FlowFile.skillFileName])
        #expect(page.isExpanded(try row(draft), in: "work"))

        draft.title = "Plan"
        let saved = try #require(page.lineToSave(draft, in: Flow(slug: "work", name: "Work")))
        #expect(page.selection == .line(saved.id))
        #expect(page.isExpanded(try row(saved), in: "work"))

        page.add(.skill, to: "work")
        var closed = try #require(page.draft?.line)
        closed.title = "Later"
        page.select(nil)
        let late = try #require(page.lineToSave(closed, in: Flow(slug: "work", name: "Work")))
        #expect(late.id == "later")
        #expect(page.isExpanded(try row(late), in: "work"))

        let copy = FlowLine(id: "plan-copy", title: "Plan copy", kind: saved.kind)
        page.showNew(copy, in: "work")
        #expect(page.selection == .line("plan-copy"))
        #expect(page.isExpanded(try row(copy), in: "work"))

        let role = FlowsPage.blank(.role, id: "worker", dialect: flowDialect)
        page.showNew(role, in: "work")
        #expect(!page.toggledRows.contains("work/\(FlowSelection.line("worker").key)"))
    }

    @Test("An open file gone from the flow shows the skill's settings; one still there and SKILL.md stay")
    func openFileGone() throws {
        var flow = Self.defaultFlow
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.select(.file(line: "plan", path: "critic-code.md"))
        #expect(!page.isOpenFileGone(in: flow))
        page.closeOpenFileIfGone(in: flow)
        #expect(page.selection == .file(line: "plan", path: "critic-code.md"))

        let index = try #require(flow.lines.firstIndex { $0.id == "plan" })
        guard case .skill(var skill) = flow.lines[index].kind else {
            Issue.record("not a skill")
            return
        }
        skill.files.removeAll { $0.path == "critic-code.md" }
        flow.lines[index].kind = .skill(skill)
        #expect(page.isOpenFileGone(in: flow))
        page.closeOpenFileIfGone(in: flow)
        #expect(page.selection == .line("plan"))
        #expect(page.tab == "SKILL.md")
        #expect(page.editorAddress(in: flow) == FlowEditorAddress(flow: "default", line: "plan"))

        page.select(.file(line: "plan", path: "SKILL.md"))
        #expect(!page.isOpenFileGone(in: flow))
    }

    @Test("A click on a folder only collapses it: no selection, the file open stays")
    func folderHasNoScreen() throws {
        let flow = Self.nestedSkill
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        let tree = FlowsPage.tree(of: flow, dialect: flowDialect)
        let scripts = try #require(Self.node("folder/triage/scripts", in: tree))
        #expect(scripts.selection == nil)
        page.select(.line("triage"))
        page.toggle(scripts, in: "f")
        #expect(!page.isExpanded(scripts, in: "f"))
        #expect(page.selection == .line("triage"))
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
        #expect(tree[0].children.map(\.id).prefix(3) == ["line/plan-mode", "line/+new", "line/plan"])
        #expect(tree[0].children[1].name == "Untitled")
        let address = try #require(page.editorAddress(in: flow))
        #expect(address.line == FlowsPage.draftID)
        try await page.saveText(
            "Plan first.",
            at: address,
            shown: FlowsPage.blank(.rule, id: FlowsPage.draftID, dialect: flowDialect),
            flows: flows
        )
        #expect(flows.flow("default")?.line("rule")?.kind == .rule(text: "Plan first."))
        #expect(flows.flow("default")?.line("rule")?.set == "planning")
        #expect(page.selection == .line("rule"))
        try await page.saveText(
            "Plan first, always.",
            at: address,
            shown: FlowsPage.blank(.rule, id: FlowsPage.draftID, dialect: flowDialect),
            flows: flows
        )
        #expect(flows.flow("default")?.line("rule")?.kind == .rule(text: "Plan first, always."))
        #expect(flows.flow("default")?.lines.count == Self.defaultFlow.lines.count + 1)
    }

    // MARK: - Delete and Undo

    @Test("Delete selects the first skill; Undo brings the line back at its place and selects it in sight")
    func deleteAndUndoLine() async throws {
        let flows = FlowsStore(store: FakeFlowStore([Self.defaultFlow]), plugins: nil, dialect: flowDialect)
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.select(.line("only-plan"))
        let planning = FlowsPage.tree(of: Self.defaultFlow, dialect: flowDialect)[0]
        #expect(!page.isExpanded(planning, in: "default"))

        try await page.delete(.line("only-plan"), in: "default", flows: flows)
        #expect(flows.flow("default")?.line("only-plan") == nil)
        #expect(page.selection == .line("plan"))
        #expect(page.isExpanded(planning, in: "default"))
        #expect(flows.deletions.pending.last?.deletion.title == "Deleted “Only the plan while planning”")
        #expect(flows.deletions.pending.last?.deletion.detail == nil)
        #expect(flows.deletions.pending.last?.deletion.flow == "default")

        try await Self.undoLast(page, flows: flows)
        #expect(flows.flow("default")?.lines.map(\.id) == Self.defaultFlow.lines.map(\.id))
        #expect(page.selection == .line("only-plan"))
        #expect(flows.deletions.pending.isEmpty)
        #expect(page.mayWrite(FlowEditorAddress(flow: "default", line: "only-plan")))

        // A whole skill: then the first line of the flow, wherever it is.
        try await page.delete(.line("plan"), in: "default", flows: flows)
        #expect(page.selection == .line("plan-mode"))
        try await Self.undoLast(page, flows: flows)
        #expect(page.selection == .line("plan"))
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
        try await page.delete(.line("keep-clean"), in: "default", flows: flows)
        page.showFlow(try #require(flows.flow("strict-review")), flows: flows)
        #expect(page.flow == "strict-review")
        // The first row, its set, which stays collapsed.
        #expect(page.selection == .set("swift"))
        #expect(
            !page.isExpanded(
                FlowsPage.tree(of: try #require(flows.flow("strict-review")), dialect: flowDialect)[0],
                in: "strict-review"
            )
        )
        try await Self.undoLast(page, flows: flows)
        #expect(page.flow == "default")
        #expect(page.selection == .line("keep-clean"))

        try await page.delete(.line("keep-clean"), in: "default", flows: flows)
        try await flows.saveLine(Self.defaultFlow.lines[0], in: "default", approvedByUser: true)
        await #expect(throws: FlowStoreError.changedSince(flow: "default", line: "keep-clean")) {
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
        page.select(.file(line: "plan", path: "critic-code.md"))
        let flow = try #require(flows.flow("default"))
        let address = try #require(page.editorAddress(in: flow))
        let shown = try #require(flow.line("plan"))

        try await page.delete(.file(line: "plan", path: "SKILL.md"), in: "default", flows: flows)
        #expect(flows.deletions.pending.isEmpty)
        try await page.delete(.file(line: "plan", path: "critic-code.md"), in: "default", flows: flows)
        #expect(page.selection == .line("plan"))
        #expect(page.tab == "SKILL.md")
        #expect(flows.deletions.pending.last?.deletion.title == "Deleted critic-code.md")
        #expect(flows.deletions.pending.last?.deletion.detail == "Moved to the Trash.")
        #expect(!page.mayWrite(address))
        try await page.saveText("# Changed", at: address, shown: shown, flows: flows)
        #expect(Self.files(of: "plan", in: flows) == ["critic-intent.md"])

        try await Self.undoLast(page, flows: flows)
        #expect(Self.files(of: "plan", in: flows) == ["critic-code.md", "critic-intent.md"])
        #expect(page.selection == .file(line: "plan", path: "critic-code.md"))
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
        page.select(.line("keep-clean"))

        let versions = await flows.history(ofFile: "critic-code.md", line: "plan", in: "default")
        #expect(versions.map(\.text) == ["# Old"])
        #expect(versions.first?.changedBy == .user)
        #expect(versions.first?.date != nil)
        #expect(await flows.history(ofFile: "critic-intent.md", line: "plan", in: "default").isEmpty)

        let text = try #require(versions.first?.text)
        try await page.restoreFile(text, path: "critic-code.md", of: "plan", in: "default", flows: flows)
        #expect(Self.fileText("critic-code.md", of: "plan", in: flows) == "# Old")
        #expect(page.selection == .file(line: "plan", path: "critic-code.md"))
        #expect(page.tab == "critic-code.md")

        // Showing already, it stays as it is.
        try await page.restoreFile("# Older", path: "critic-code.md", of: "plan", in: "default", flows: flows)
        #expect(Self.fileText("critic-code.md", of: "plan", in: flows) == "# Older")
        #expect(page.selection == .file(line: "plan", path: "critic-code.md"))

        try await page.delete(.file(line: "plan", path: "critic-code.md"), in: "default", flows: flows)
        try await page.restoreFile(text, path: "critic-code.md", of: "plan", in: "default", flows: flows)
        #expect(Self.files(of: "plan", in: flows) == ["critic-intent.md"])
        #expect(page.selection == .line("plan"))
    }

    @Test("A skill's own file shows as a click on its row does, only if it does not show yet")
    func showFile() {
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.select(.line("plan"))
        page.history = [FlowHistoryEntry(line: nil, date: nil, changedBy: nil)]
        page.showFile("SKILL.md", of: "plan")
        #expect(page.selection == .file(line: "plan", path: "SKILL.md"))
        #expect(page.history.isEmpty)
        page.history = [FlowHistoryEntry(line: nil, date: nil, changedBy: nil)]
        page.showFile("SKILL.md", of: "plan")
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
        #expect(flow.sets.isEmpty)
        #expect(flow.lines.count == Self.defaultFlow.lines.count)
        #expect(page.selection == .line("plan"))
        #expect(flows.deletions.pending.last?.deletion.title == "Deleted the set “Planning”; its lines stay")
        #expect(page.setToSave(FlowSet(id: "planning", name: "P"), in: flow) == nil)

        try await Self.undoLast(page, flows: flows)
        #expect(flows.flow("default")?.sets.map(\.id) == ["planning"])
        #expect(flows.flow("default")?.line("plan")?.set == "planning")
        #expect(page.selection == .set("planning"))
        #expect(page.setToSave(FlowSet(id: "planning", name: "P"), in: try #require(flows.flow("default"))) != nil)
    }

    @Test("A removed plugin keeps its copy while its Undo works; Undo brings it back with its record")
    func removeAndUndoPlugin() async throws {
        let imports = FakeFlowImports([Self.teamPlugin()])
        let flows = FlowsStore(
            store: FakeFlowStore([Self.strictFlow]),
            plugins: nil,
            imports: imports,
            dialect: flowDialect
        )
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.select(.pluginItem(plugin: "team", item: "skill:commits"))

        try await page.delete(.plugin("team"), in: "strict-review", flows: flows)
        #expect(flows.flow("strict-review")?.line("team") == nil)
        #expect(page.selection == .line("release-notes"))
        #expect(flows.deletions.pending.last?.deletion.title == "Removed team-conventions from Strict review")
        #expect(flows.importedPlugins.count == 1)
        try await Self.undoLast(page, flows: flows)
        #expect(flows.flow("strict-review")?.line("team") != nil)
        #expect(page.selection == .plugin("team"))
        #expect(imports.removed.withLock { $0 }.isEmpty)

        try await page.delete(.line("team"), in: "strict-review", flows: flows)
        #expect(flows.deletions.pending.last?.deletion.title == "Removed team-conventions from Strict review")
        try await Self.undoLast(page, flows: flows)
        #expect(flows.flow("strict-review")?.line("team") != nil)
        #expect(imports.removed.withLock { $0 }.isEmpty)
    }

    @Test("A plugin removed from two flows one after the other keeps its copy while the second Undo is offered")
    func removePluginFromTwoFlows() async throws {
        var other = Self.strictFlow
        other.slug = "other"
        other.name = "Other"
        let imports = FakeFlowImports([Self.teamPlugin()])
        let flows = FlowsStore(
            store: FakeFlowStore([Self.strictFlow, other]),
            plugins: nil,
            imports: imports,
            dialect: flowDialect
        )
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        try await page.delete(.plugin("team"), in: "strict-review", flows: flows)
        try await page.delete(.plugin("team"), in: "other", flows: flows)
        #expect(imports.removed.withLock { $0 }.isEmpty)
        try await Self.undoLast(page, flows: flows)
        #expect(flows.flow("other")?.line("team") != nil)
        #expect(flows.importedPlugins.count == 1)
    }

    // MARK: - Editor saves

    @Test("An editor writes where it opened; a save to a line or file deleted, renamed or gone since is dropped")
    func editorSaves() async throws {
        let store = FakeFlowStore([Self.defaultFlow])
        let flows = FlowsStore(store: store, plugins: nil, dialect: flowDialect)
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.select(.line("keep-clean"))
        var flow = try #require(flows.flow("default"))
        let rule = try #require(page.editorAddress(in: flow))
        page.select(.file(line: "plan", path: "critic-intent.md"))
        let file = try #require(page.editorAddress(in: flow))
        let skill = try #require(flow.line("plan"))

        // Another selection since: each still writes its own place.
        page.select(.line("split-work"))
        try await page.saveText(
            "Hand work out, always.",
            at: rule,
            shown: try #require(flow.line("keep-clean")),
            flows: flows
        )
        try await page.saveText("# Intent", at: file, shown: skill, flows: flows)
        flow = try #require(flows.flow("default"))
        #expect(flow.line("keep-clean")?.kind == .rule(text: "Hand work out, always."))
        #expect(flow.line("split-work")?.kind == .rule(text: "Split it."))
        #expect(Self.fileText("critic-intent.md", of: "plan", in: flows) == "# Intent")

        // Renamed: the old name's late save is dropped, the file stays open under the new one.
        page.select(.file(line: "plan", path: "critic-intent.md"))
        try await page.renameFile("critic-intent.md", to: "intent.md", of: "plan", in: "default", flows: flows)
        #expect(page.selection == .file(line: "plan", path: "intent.md"))
        try await page.saveText(
            "# Lost",
            at: file,
            shown: try #require(flows.flow("default")?.line("plan")),
            flows: flows
        )
        #expect(Self.files(of: "plan", in: flows) == ["critic-code.md", "intent.md"])
        try await page.createFile("notes.md", of: "plan", in: "default", flows: flows)
        #expect(page.selection == .file(line: "plan", path: "notes.md"))
        #expect(page.tab == "notes.md")
        #expect(Self.files(of: "plan", in: flows) == ["critic-code.md", "intent.md", "notes.md"])

        // Deleted from the page: the late save never brings the line back.
        try await page.delete(.line("keep-clean"), in: "default", flows: flows)
        try await page.saveText("Back again?", at: rule, shown: Self.defaultFlow.lines[0], flows: flows)
        #expect(flows.flow("default")?.line("keep-clean") == nil)

        // Gone from the flow another way: dropped too.
        var edited = try #require(flows.flow("default"))
        edited.lines.removeAll { $0.id == "split-work" }
        store.replace([edited])
        #expect(await eventually { flows.flow("default")?.line("split-work") == nil })
        let split = FlowEditorAddress(flow: "default", line: "split-work")
        try await page.saveText("Back again?", at: split, shown: Self.defaultFlow.lines[1], flows: flows)
        #expect(flows.flow("default")?.line("split-work") == nil)
    }

    private static func files(of skill: String, in flows: FlowsStore) -> [String] {
        guard case .skill(let skill) = flows.flow("default")?.line(skill)?.kind else { return [] }
        return skill.files.map(\.path)
    }

    private static func fileText(_ path: String, of skill: String, in flows: FlowsStore) -> String? {
        guard case .skill(let skill) = flows.flow("default")?.line(skill)?.kind,
            let file = skill.files.first(where: { $0.path == path })
        else { return nil }
        return String(data: file.data, encoding: .utf8)
    }
}
