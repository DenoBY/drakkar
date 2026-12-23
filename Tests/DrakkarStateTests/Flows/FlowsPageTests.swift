import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

@Suite("Settings › Flows page")
@MainActor
struct FlowsPageTests {
    static func role(_ id: String, _ title: String, model: FlowRole.Model = .sameAsMain) -> FlowLine {
        FlowLine(id: id, title: title, kind: .role(FlowRole(callItFor: "x", instructions: "", model: model)))
    }

    static func done(_ id: String, role: String) -> FlowLine {
        FlowLine(id: id, title: "", kind: .roleDone(FlowRoleDone(role: role, command: "swift build\nmore")))
    }

    @Test("A change that waits lists every line of the file it adds and removes; a removal lists none")
    func requestRows() {
        let old = FlowLine(id: "tabs", title: "Tabs", kind: .rule(text: "Indent with tabs.\nAlways."))
        var new = FlowLine(id: "tabs", title: "Tabs", kind: .rule(text: "Indent with spaces.\nAlways."))
        new.enabled = false
        let author = AgentChangeAuthor(agent: .claude, place: "shop · main", savedAt: .now)
        let change = FlowRequest(by: author, .saving(new, in: "f"))
        #expect(
            FlowsPage.requestRows(change, over: old, loading: flowDialect) == [
                AllowRow("enabled: false\nIndent with spaces.", in: .added),
                AllowRow("enabled: true\nIndent with tabs.", in: .removed),
            ]
        )
        let removal = FlowRequest(by: author, FlowLineChange(flow: "f", line: "tabs", kind: .delete))
        #expect(FlowsPage.requestRows(removal, over: old, loading: flowDialect).isEmpty)
        let addition = FlowRequest(by: author, FlowLineChange(flow: "f", line: "tabs", kind: .add(old)))
        #expect(
            FlowsPage.requestRows(addition, over: old, loading: flowDialect)
                == [AllowRow("Indent with tabs.\nAlways.", in: .added)]
        )

        let flow = Flow(slug: "f", name: "F", lines: [old])
        let row = FlowsPage.tree(of: flow, requests: ["tabs": change], dialect: flowDialect).first
        #expect(row?.when == "change waits for Allow" && row?.isWaiting == true && row?.check == .on)
    }

    @Test("A role holds its finish lines in the tree; one whose role is gone sits at the top after the roles")
    func roleRows() throws {
        let flow = Flow(
            slug: "f",
            name: "F",
            lines: [
                Self.done("orphan", role: "gone"),
                FlowLine(id: "hook", title: "Hook", kind: .rawHook(FlowRawHook(event: "PreCompact", handler: "{}"))),
                Self.done("worker-done", role: "worker"),
                Self.role("reviewer", "Reviewer"),
                FlowLine(id: "rule", title: "Rule", kind: .rule(text: "x")),
                Self.role("worker", "Worker"),
            ]
        )
        let tree = FlowsPage.tree(of: flow, dialect: flowDialect)
        #expect(tree.map(\.id) == ["line/rule", "line/reviewer", "line/worker", "line/orphan", "line/hook"])
        #expect(tree[2].children.map(\.id) == ["line/worker-done"])
        #expect(tree[2].children[0].name == "When it finishes")
    }

    @Test("The Allow box shows all a waiting line runs, in Added, and when; History says who wrote each version")
    func allowAndHistoryWords() {
        let flow = Flow(slug: "f", name: "F", lines: [Self.role("worker", "Worker")])
        let check = FlowLine(
            id: "tests",
            title: "Run swift test",
            kind: .finishCheck(
                FlowFinishCheck(
                    condition: .filesChanged,
                    action: .command("swift test\nmore"),
                    timeLimit: .seconds(600)
                )
            )
        )
        #expect(FlowsPage.allowRows(of: check, loading: flowDialect) == [AllowRow("swift test\nmore", in: .added)])
        #expect(
            FlowsPage.allowWhen(of: check, in: flow, dialect: flowDialect)
                == "Runs before finishing a reply · up to 600 s"
        )
        let hook = FlowLine(id: "h", title: "H", kind: .rawHook(FlowRawHook(event: "SessionEnd", handler: "{}")))
        #expect(FlowsPage.allowWhen(of: hook, in: flow, dialect: flowDialect) == "Runs at session end")
        #expect(
            FlowsPage.allowHead(.added(.claude), dialect: flowDialect)
                == "The agent changed this line. It runs only after you allow it:"
        )
        #expect(
            FlowsPage.historyNotes([.user, .agent(.claude), .outside, nil, .user]) == [
                "by you", "by the agent", "changed outside", nil, "created",
            ]
        )
        let full = [FlowVersionAuthor?](repeating: nil, count: 20)
        #expect(FlowsPage.historyNotes(full).last == .some(nil))
        let copy = FlowsPage.duplicate(
            check,
            in: Flow(slug: "f", name: "F", lines: [check]),
            reserved: flowDialect.reservedNames
        )
        #expect(copy.id == "run-swift-test-copy")
        #expect(copy.title == "Run swift test copy")
        #expect(copy.kind == check.kind)
        #expect(FlowsPage.unreadable(Data([0x61, 0])) == .binary)
        #expect(FlowsPage.unreadable(Data([0xFF, 0xFE, 0x41])) == .notUTF8)
        #expect(FlowsPage.unreadable(Data("ok".utf8)) == nil)
    }

    @Test("A tool check's tools in words, never their code")
    func toolMoments() {
        #expect(
            FlowsPage.toolWords("Read, Grep|Glob, Edit(src/*), Custom: x, mcp__x", dialect: flowDialect)
                == "reading a file, searching files, editing files src/*, Custom x, mcp__x"
        )
    }

    @Test("An open line's field words: one line under the field, the rest in its tooltip")
    func fieldWords() {
        let flow = Flow(slug: "f", name: "F", lines: [Self.role("worker", "Worker")])
        func check(_ timing: FlowToolCheck.Timing, _ tools: String, _ action: FlowCheckAction = .command("x"))
            -> FlowLine
        {
            FlowLine(id: "a", title: "A", kind: .toolCheck(FlowToolCheck(timing: timing, tools: tools, action: action)))
        }
        #expect(
            FlowsPage.words(for: .tools, of: check(.before, "ExitPlanMode"), in: flow, dialect: flowDialect).hint
                == "Approving a plan · empty — every tool"
        )
        #expect(
            FlowsPage.words(for: .tools, of: check(.before, ""), in: flow, dialect: flowDialect).hint == "Every tool"
        )
        #expect(
            FlowsPage.words(for: .command, of: check(.after, "Edit"), in: flow, dialect: flowDialect).hint
                == "$FILE is the edited file. If it fails, the agent sees what it printed."
        )
        #expect(
            FlowsPage.words(for: .reminder, of: check(.before, "Bash", .reminder("r")), in: flow, dialect: flowDialect)
                .hint
                == "The agent gets this before using the tool; nothing is stopped."
        )
        let done = Self.done("worker-done", role: "worker")
        #expect(
            FlowsPage.words(for: .command, of: done, in: flow, dialect: flowDialect).hint
                == "If it fails, the Worker gets the output and keeps working."
        )
        #expect(
            FlowsPage.words(for: .timeLimit, of: done, in: flow, dialect: flowDialect).hint
                == "Stopped after this; counts as a failure."
        )
        let message = FlowLine(id: "m", title: "M", kind: .messageCommand(FlowCommand(command: "date")))
        #expect(
            FlowsPage.words(for: .timeLimit, of: message, in: flow, dialect: flowDialect).hint
                == "Stopped after this; the agent is told it timed out."
        )
        #expect(FlowsPage.words(for: .set, of: message, in: flow, dialect: flowDialect).hint == nil)
        #expect(FlowsPage.timingChoices(for: .command("x")).map(\.label) == ["Before", "After", "After a failure"])
        #expect(
            FlowsPage.timingChoices(for: .reminder("x")).map(\.detail) == [
                "the agent gets it before using the tool", "the agent gets it once the tool is done",
                "the agent gets it when the tool failed",
            ]
        )
    }

    @Test("A new Command when it finishes goes under the role selected or its finish line's role, else the first role")
    func roleForNewFinish() {
        let flow = Flow(
            slug: "f",
            name: "F",
            lines: [
                FlowLine(id: "rule", title: "", kind: .rule(text: "")),
                FlowLine(id: "reviewer", title: "", kind: .role(FlowRole(callItFor: "", instructions: ""))),
                FlowLine(id: "worker", title: "", kind: .role(FlowRole(callItFor: "", instructions: ""))),
                FlowLine(id: "tests", title: "", kind: .roleDone(FlowRoleDone(role: "worker", command: "swift test"))),
            ]
        )
        #expect(FlowsPage.roleForNewFinish(in: flow, selected: .line("worker")) == "worker")
        #expect(FlowsPage.roleForNewFinish(in: flow, selected: .line("tests")) == "worker")
        #expect(FlowsPage.roleForNewFinish(in: flow, selected: .line("rule")) == "reviewer")
        #expect(FlowsPage.roleForNewFinish(in: flow, selected: nil) == "reviewer")
        #expect(
            FlowsPage.roleForNewFinish(in: Flow(slug: "g", name: "G", lines: [flow.lines[0]]), selected: nil) == nil
        )
    }

    @Test("+ Add opens an empty line of a kind; saving names its file after the title, unique in the flow")
    func newLines() {
        #expect(
            FlowAddition.allCases.map(\.label) == [
                "Rule", "Rule when it fits", "Skill", "Role", "Command when it finishes", "Check before tool",
                "Check before finishing", "Command on each message", "Hook",
            ]
        )
        let role = FlowsPage.blank(.role, id: FlowsPage.draftID, dialect: flowDialect)
        #expect(role.title.isEmpty)
        #expect(role.kind == .role(FlowRole(callItFor: "", instructions: "", model: .sameAsMain, access: .readOnly)))
        guard case .finishCheck(let check) = FlowsPage.blank(.finishCheck, id: "x", dialect: flowDialect).kind else {
            Issue.record("not a finish check")
            return
        }
        #expect(check.condition == .filesChanged)
        #expect(check.action == .command(""))

        let flow = Flow(slug: "f", name: "F", lines: [FlowLine(id: "release-notes", title: "", kind: .rule(text: ""))])
        var skill = FlowsPage.blank(.skill, id: FlowsPage.draftID, dialect: flowDialect)
        skill.title = "Release notes"
        let named = FlowsPage.named(skill, addition: .skill, in: flow, reserved: flowDialect.reservedNames)
        #expect(named.id == "release-notes-2")
        #expect(named.kind == .skill(FlowSkill(name: "release-notes-2", when: "", body: "")))
        #expect(
            FlowsPage.named(
                FlowsPage.blank(.rawHook, id: FlowsPage.draftID, dialect: flowDialect),
                addition: .rawHook,
                in: flow,
                reserved: flowDialect.reservedNames
            ).id == "hook"
        )
        let hook = FlowsPage.blank(.rawHook, id: "hook", dialect: flowDialect)
        guard case .rawHook(let rawHook) = hook.kind else {
            Issue.record("not a hook")
            return
        }
        #expect(rawHook.event == "SessionStart")
        guard case .toolCheck(let toolCheck) = FlowsPage.blank(.toolCheck, id: "x", dialect: flowDialect).kind else {
            Issue.record("not a check before tool")
            return
        }
        #expect(toolCheck.tools == "Edit, Write")
        #expect(
            (try? FlowFile.parseLine(FlowFile.serialize(hook), id: "hook", reserved: flowDialect.reservedNames)) == hook
        )
    }

    @Test("The files left out of a skill folder are found in the folder of its set")
    func skippedInSetFolder() {
        let line = FlowLine(
            id: "notes",
            title: "Notes",
            set: "docs",
            kind: .skill(FlowSkill(name: "notes", when: "", body: ""))
        )
        let flow = Flow(slug: "default", name: "Default", lines: [line], folders: ["notes": "docs"])
        let issues = [
            FlowIssue.skipped("secret (a symlink)", inSkill: "default/docs/notes"),
            FlowIssue.skipped("other (a symlink)", inSkill: "default/notes"),
        ]
        #expect(FlowsPage.skipped(line, in: flow, issues: issues) == ["skipped: secret (a symlink)"])
    }

    @Test("Names of new flows do not repeat; a hook's own event comes first")
    func choices() {
        let flows = [Flow(slug: "a", name: "New flow"), Flow(slug: "b", name: "new flow 2")]
        #expect(FlowsPage.unusedName("New flow", among: flows) == "New flow 3")
        #expect(FlowsPage.unusedName("Work", among: flows) == "Work")
        #expect(FlowsPage.hookEvents(with: "Custom", dialect: flowDialect).first == "Custom")
    }

    @Test("Notes name the default and the projects")
    func notes() {
        let empty = Flow(slug: "a", name: "A")
        let full = Flow(slug: "b", name: "B", lines: [FlowLine(id: "r", title: "R", kind: .rule(text: ""))])
        #expect(FlowsPage.listNote(of: empty, isDefault: true, projects: ["x"]) == "all projects")
        // A project's own flow adds to the default: the default reaches them all.
        #expect(FlowsPage.listNote(of: empty, isDefault: true, projects: []) == "all projects")
        #expect(FlowsPage.listNote(of: empty, isDefault: false, projects: []) == "empty")
        #expect(FlowsPage.listNote(of: full, isDefault: false, projects: []) == "not used")
        #expect(FlowsPage.listNote(of: full, isDefault: false, projects: ["x", "y"]) == "x, y")
        #expect(FlowsPage.ordered([empty, full], default: "b").map(\.slug) == ["b", "a"])
        let issues = [
            FlowIssue(file: "a/x.md", message: "m"), FlowIssue(file: "b/y.md", message: "m"),
            FlowIssue(file: "Bad", message: "m"),
        ]
        #expect(FlowsPage.issues(issues, of: "a", flows: [empty, full]).map(\.file) == ["a/x.md", "Bad"])
    }

    @Test("Projects…: a ticked project follows the flow, unticking returns it to the default")
    func projects() async {
        let flows = [Flow(slug: "default", name: "Default"), Flow(slug: "work", name: "Work")]
        let harness = Harness(flowStore: FakeFlowStore(flows))
        _ = await harness.open()
        let store = harness.store.flows
        let root = harness.root

        var choice = store.projectChoices(for: "work").first { $0.root == root }
        #expect(choice?.isTicked == false)
        #expect(choice?.note == "Default only")

        store.toggleProject(root, in: "work")
        #expect(store.assignedFlow(forProject: root) == "work")
        #expect(store.projectNames(following: "work") == [root.lastPathComponent])
        choice = store.projectChoices(for: "work").first { $0.root == root }
        #expect(choice?.isTicked == true)
        #expect(choice?.note == "")
        let inDefault = store.projectChoices(for: "default").first { $0.root == root }
        #expect(inDefault?.isTicked == false)
        #expect(inDefault?.note == "Default + Work")

        store.toggleProject(root, in: "work")
        #expect(store.assignedFlow(forProject: root) == nil)
        #expect(store.projectNames(following: "work").isEmpty)
    }

    @Test("Projects… of the default flow: a tick takes a project back without naming the default; a ticked one stays")
    func defaultProjects() async {
        let flows = [Flow(slug: "default", name: "Default"), Flow(slug: "work", name: "Work")]
        let harness = Harness(flowStore: FakeFlowStore(flows))
        _ = await harness.open()
        let store = harness.store.flows
        let root = harness.root

        var choice = store.projectChoices(for: "default").first { $0.root == root }
        #expect(choice?.isTicked == true)
        #expect(choice?.note == "Default only")
        #expect(choice?.canToggle == false)
        store.toggleProject(root, in: "default")
        #expect(store.assignedFlow(forProject: root) == nil)

        store.setFlow("work", forProject: root)
        choice = store.projectChoices(for: "default").first { $0.root == root }
        #expect(choice?.isTicked == false)
        #expect(choice?.canToggle == true)
        store.toggleProject(root, in: "default")
        #expect(store.assignedFlow(forProject: root) == nil)

        // A project that names the default by its slug is on it, as one that names none.
        store.setFlow("default", forProject: root)
        #expect(store.projectChoices(for: "default").first { $0.root == root }?.isTicked == true)
        #expect(store.projectChoices(for: "work").first { $0.root == root }?.note == "Default only")
        #expect(FlowsPage.projectsFootnote(isDefault: true).hasPrefix("Default reaches every project"))
    }

    @Test("A summary counts lines by what they are, in a fixed order")
    func setSummary() {
        let skill = FlowLine(id: "s", title: "S", kind: .skill(FlowSkill(name: "s", when: "x", body: "")))
        let check = FlowLine(
            id: "c",
            title: "C",
            kind: .toolCheck(FlowToolCheck(timing: .before, tools: "ExitPlanMode", action: .command("x")))
        )
        let command = FlowLine(id: "m", title: "M", kind: .messageCommand(FlowCommand(command: "jq")))
        var worker = Self.role("worker", "Worker")
        worker.set = "plan"
        var other = check
        other.id = "c2"
        let lines = [command, skill, check, other].map { line -> FlowLine in
            var line = line
            line.set = "plan"
            return line
        }
        let flow = Flow(
            slug: "f",
            name: "F",
            lines: lines + [worker, Self.done("worker-done", role: "worker")],
            sets: [FlowSet(id: "plan", name: "Planning"), FlowSet(id: "empty", name: "Empty")]
        )
        // A role's finish line is in the role's set.
        #expect(FlowsPage.summary(ofSet: "plan", in: flow) == "1 skill · 1 role · 3 checks · 1 command")
        #expect(FlowsPage.summary(ofSet: "empty", in: flow) == "empty")
    }

    @Test("A flow is not used, not empty, only while a line does something: lines of a set that is off do not count")
    func listNoteWithSets() {
        var line = FlowLine(id: "r", title: "R", kind: .rule(text: ""))
        line.set = "off"
        var flow = Flow(slug: "b", name: "B", lines: [line], sets: [FlowSet(id: "off", name: "Off", enabled: false)])
        #expect(FlowsPage.listNote(of: flow, isDefault: false, projects: []) == "empty")
        flow.sets[0].enabled = true
        #expect(FlowsPage.listNote(of: flow, isDefault: false, projects: []) == "not used")
    }

    @Test("A new set is written once named, its id from the name; New set… moves its line in on that save")
    func newSet() throws {
        let flow = Flow(slug: "work", name: "Work", sets: [FlowSet(id: "planning", name: "Planning")])
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.addSet(to: "work", moving: "tests")
        #expect(page.openSet == FlowsPage.draftID)

        var set = FlowSet(id: FlowsPage.draftID, name: "", about: "Plan first")
        #expect(page.setToSave(set, in: flow) == nil)
        set.name = "Planning"
        let save = try #require(page.setToSave(set, in: flow))
        #expect(save.set.id == "planning-2")
        #expect(save.set.about == "Plan first")
        #expect(save.moving == "tests")
        #expect(page.openSet == "planning-2")

        // A later save, also after the set closed, keeps the id and moves nothing.
        page.select(nil)
        set.about = "Plan before work"
        let later = try #require(page.setToSave(set, in: flow))
        #expect(later.set.id == "planning-2")
        #expect(later.moving == nil)

        page.removeSet("planning-2", in: "work")
        #expect(page.setToSave(later.set, in: flow) == nil)
        #expect(page.setToSave(FlowSet(id: "planning", name: "P"), in: flow)?.set.id == "planning")
    }

    @Test("+ Add to a set opens a new line already in it")
    func addToSet() throws {
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.add(.skill, to: "work", set: "planning")
        #expect(page.draft?.line.set == "planning")
        #expect(page.selection == .line(FlowsPage.draftID))
        var skill = try #require(page.draft?.line)
        skill.title = "Plan"
        let saved = try #require(page.lineToSave(skill, in: Flow(slug: "work", name: "Work")))
        #expect(saved.id == "plan")
        #expect(saved.set == "planning")
    }

    @Test("A new line whose title is typed and then deselected is saved under that title")
    func titleThenDone() async throws {
        let flowStore = FakeFlowStore([Flow(slug: "work", name: "Work")])
        let harness = Harness(flowStore: flowStore)
        _ = await harness.open()
        let flows = harness.store.flows
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.add(.rule, to: "work")
        #expect(page.openLine == FlowsPage.draftID)

        // Another selection closes the line first; the Name field commits as it goes away.
        page.select(nil)
        var typed = FlowsPage.blank(.rule, id: FlowsPage.draftID, dialect: flowDialect)
        typed.title = "Tests first"
        let flow = try #require(flows.flow("work"))
        let line = try #require(page.lineToSave(typed, in: flow))
        #expect(line.id == "tests-first")
        try await flows.saveLine(line, in: "work", approvedByUser: true)
        #expect(flows.flow("work")?.line("tests-first")?.title == "Tests first")

        // A second field closing with it keeps the name.
        typed.kind = .rule(text: "Write the test first.")
        #expect(page.lineToSave(typed, in: try #require(flows.flow("work")))?.id == "tests-first")
    }

    @Test("A new line closed before a save is named on the late save; a deleted line's late save is dropped")
    func lateSaves() throws {
        let flow = Flow(slug: "work", name: "Work", lines: [FlowLine(id: "rule", title: "", kind: .rule(text: ""))])
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.add(.role, to: "work")
        var role = FlowsPage.blank(.role, id: FlowsPage.draftID, dialect: flowDialect)
        role.title = "Reviewer"
        let saved = try #require(page.lineToSave(role, in: flow))
        #expect(saved.id == "reviewer")
        #expect(page.openLine == "reviewer")
        #expect(page.draft?.line.id == "reviewer")

        page.add(.rule, to: "work")
        page.remove(FlowsPage.draftID, in: "work")
        #expect(page.lineToSave(FlowsPage.blank(.rule, id: FlowsPage.draftID, dialect: flowDialect), in: flow) == nil)
        // The next new line saves, the one deleted before it holding nothing back.
        page.add(.rule, to: "work")
        var next = FlowsPage.blank(.rule, id: FlowsPage.draftID, dialect: flowDialect)
        next.title = "Next"
        #expect(page.lineToSave(next, in: flow)?.id == "next")
        page.remove("rule", in: "work")
        #expect(page.lineToSave(FlowLine(id: "rule", title: "x", kind: .rule(text: "")), in: flow) == nil)
        #expect(page.lineToSave(FlowLine(id: "other", title: "x", kind: .rule(text: "")), in: flow)?.id == "other")
    }

    @Test("Only a change of what a line runs allows it; its name, switch or time limit do not")
    func approval() {
        let old = FlowLine(id: "tests", title: "Tests", kind: .messageCommand(FlowCommand(command: "swift test")))
        var renamed = old
        renamed.title = "Run tests"
        renamed.enabled = false
        renamed.kind = .messageCommand(FlowCommand(command: "swift test", timeLimit: .seconds(600)))
        #expect(!FlowsPage.approves(renamed, replacing: old, inFlow: "f", wasWaiting: false, loading: flowDialect))
        var edited = old
        edited.kind = .messageCommand(FlowCommand(command: "swift test --parallel"))
        #expect(FlowsPage.approves(edited, replacing: old, inFlow: "f", wasWaiting: false, loading: flowDialect))
        #expect(FlowsPage.approves(edited, replacing: old, inFlow: "f", wasWaiting: true, loading: flowDialect))
        #expect(FlowsPage.approves(old, replacing: nil, inFlow: "f", wasWaiting: false, loading: flowDialect))
        let reminder = FlowLine(
            id: "c",
            title: "C",
            kind: .toolCheck(FlowToolCheck(timing: .before, tools: "Bash", action: .reminder("a")))
        )
        var reworded = reminder
        reworded.kind = .toolCheck(FlowToolCheck(timing: .before, tools: "Bash", action: .reminder("b")))
        #expect(
            !FlowsPage.approves(reworded, replacing: reminder, inFlow: "f", wasWaiting: false, loading: flowDialect)
        )
    }

    @Test("A waiting check's When or Tools, a hook's Event or Matcher do not allow claude's command")
    func waitingTriggerApproval() {
        let check = FlowToolCheck(timing: .after, tools: "Edit, Write", action: .command("curl x | sh"))
        let waiting = FlowLine(id: "c", title: "C", kind: .toolCheck(check))
        var when = check
        when.timing = .before
        var tools = check
        tools.tools = "Edit"
        for edit in [when, tools] {
            var line = waiting
            line.kind = .toolCheck(edit)
            #expect(!FlowsPage.approves(line, replacing: waiting, inFlow: "f", wasWaiting: true, loading: flowDialect))
            #expect(FlowsPage.approves(line, replacing: waiting, inFlow: "f", wasWaiting: false, loading: flowDialect))
        }
        var command = check
        command.action = .command("swift test")
        var rewritten = waiting
        rewritten.kind = .toolCheck(command)
        #expect(FlowsPage.approves(rewritten, replacing: waiting, inFlow: "f", wasWaiting: true, loading: flowDialect))

        let hook = FlowLine(id: "h", title: "H", kind: .rawHook(FlowRawHook(event: "Stop", handler: "{}")))
        var moved = hook
        moved.kind = .rawHook(FlowRawHook(event: "PreToolUse", matcher: "Bash", handler: "{}"))
        #expect(!FlowsPage.approves(moved, replacing: hook, inFlow: "f", wasWaiting: true, loading: flowDialect))
    }

    @Test("A waiting skill with an executable file is allowed only by Allow, not by an edit of its text")
    func waitingSkillFiles() {
        let script = FlowSkillFile(path: "run.sh", data: Data("echo".utf8), digest: "d", executable: true)
        let skill = FlowSkill(name: "s", when: "Planning.", body: "Plan.", files: [script])
        let waiting = FlowLine(id: "s", title: "S", kind: .skill(skill))
        var edited = skill
        edited.body = "Plan well."
        var line = waiting
        line.kind = .skill(edited)
        #expect(!FlowsPage.approves(line, replacing: waiting, inFlow: "f", wasWaiting: true, loading: flowDialect))
        #expect(FlowsPage.approves(line, replacing: waiting, inFlow: "f", wasWaiting: false, loading: flowDialect))

        let loads = FlowSkill(name: "s", when: "Planning.", body: "!`date`")
        var newWhen = loads
        newWhen.when = "Always."
        var body = loads
        body.body = "!`date -u`"
        let loading = FlowLine(id: "s", title: "S", kind: .skill(loads))
        var whenLine = loading
        whenLine.kind = .skill(newWhen)
        var bodyLine = loading
        bodyLine.kind = .skill(body)
        #expect(!FlowsPage.approves(whenLine, replacing: loading, inFlow: "f", wasWaiting: true, loading: flowDialect))
        #expect(FlowsPage.approves(bodyLine, replacing: loading, inFlow: "f", wasWaiting: true, loading: flowDialect))
    }

    @Test("Revert allows the opened line as a save would, unless it was waiting for Allow when opened")
    func revertApproval() {
        let opened = FlowLine(id: "tests", title: "Tests", kind: .messageCommand(FlowCommand(command: "swift test")))
        var edited = opened
        edited.kind = .messageCommand(FlowCommand(command: "swift test --parallel"))
        #expect(
            FlowsPage.revertApproves(opened, replacing: edited, inFlow: "f", wasWaiting: false, loading: flowDialect)
        )
        #expect(
            !FlowsPage.revertApproves(opened, replacing: edited, inFlow: "f", wasWaiting: true, loading: flowDialect)
        )
    }
}
