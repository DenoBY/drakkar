import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

@Suite("Settings › Flows page")
@MainActor
struct FlowsPageTests {
    @Test("A change that waits lists every line of the files it adds and removes, each under its file; a removal none")
    func requestRows() {
        let old = FlowLine.rule("tabs", "Tabs", "Indent with tabs.\nAlways.")
        var new = old
        new.text = "Indent with spaces.\nAlways."
        new.enabled = false
        let author = AgentChangeAuthor(agent: .claude, place: "shop · main", savedAt: .now)
        let edit = FlowLineEdit(from: old, to: new)
        let change = FlowRequest(by: author, FlowLineChange(flow: "f", line: old.id, kind: .save(edit)))
        #expect(
            FlowsPage.requestRows(change, over: old, loading: flowDialect) == [
                AllowRow("enabled: false", in: .added), AllowRow("enabled: true", in: .removed),
                AllowRow("tabs.md\nIndent with spaces.", in: .added),
                AllowRow("tabs.md\nIndent with tabs.", in: .removed),
            ]
        )
        let removal = FlowRequest(by: author, FlowLineChange(flow: "f", line: old.id, kind: .delete))
        #expect(FlowsPage.requestRows(removal, over: old, loading: flowDialect).isEmpty)
        let addition = FlowRequest(by: author, FlowLineChange(flow: "f", line: old.id, kind: .add(old)))
        #expect(
            FlowsPage.requestRows(addition, over: old, loading: flowDialect)
                == [AllowRow("Indent with tabs.\nAlways.", in: .added)]
        )

        let flow = Flow(slug: "f", name: "F", lines: [old])
        func row(_ request: FlowRequest) -> FlowTreeNode? {
            FlowsPage.tree(of: flow, agents: [], requests: [old.id: request]).first?.rows.first
        }
        #expect(row(change)?.detail == "change waits for Allow" && row(change)?.isWaiting == true)
        #expect(row(change)?.check == .on && row(removal)?.detail == "removal waits for Allow")
    }

    @Test("A script an agent adds, changes, makes executable or takes out of a hook shows in the change that waits")
    func requestRowsOfScripts() {
        let old = FlowLine.hook("gate", "sh a.sh", files: [.text("a.sh", "one\ntwo"), .text("b.sh", "old")])
        var new = old
        new.files = [.text("a.sh", "one\n2"), .text("c.sh", "new", executable: true)]
        let author = AgentChangeAuthor(agent: .claude, place: "shop · main", savedAt: .now)
        let kind = FlowLineChange.Kind.save(FlowLineEdit(from: old, to: new))
        let change = FlowRequest(by: author, FlowLineChange(flow: "f", line: old.id, kind: kind))
        #expect(
            FlowsPage.requestRows(change, over: old, loading: flowDialect) == [
                AllowRow("a.sh\n2", in: .added), AllowRow("a.sh\ntwo", in: .removed),
                AllowRow("b.sh\nold", in: .removed), AllowRow("c.sh (executable)\nnew", in: .added),
            ]
        )
    }

    @Test("The Allow box says why a line waits; History says who wrote each version; Duplicate takes a free name")
    func allowAndHistoryWords() {
        #expect(
            FlowsPage.allowHead(.added(.claude)) == "The agent changed this line. It runs only after you allow it:"
        )
        #expect(FlowsPage.allowHead(.runs) == "This line runs something. It runs only after you allow it:")
        #expect(
            FlowsPage.historyNotes([.user, .agent(.claude), .outside, nil, .user]) == [
                "by you", "by the agent", "changed outside", nil, "created",
            ]
        )
        let full = [FlowVersionAuthor?](repeating: nil, count: 20)
        #expect(FlowsPage.historyNotes(full).last == .some(nil))

        let hook = FlowLine.hook("tests", title: "Run swift test", group: "g", "sh a.sh", files: [.text("a.sh")])
        let skill = FlowLine.skill("notes", title: "Notes", "Fill it.")
        let flow = Flow(slug: "f", name: "F", lines: [hook, skill])
        let copy = FlowsPage.duplicate(hook, in: flow, reserved: flowDialect.reservedNames)
        #expect(copy.id == "claude/hooks/run-swift-test-copy")
        #expect(copy.title == "Run swift test copy" && copy.group == "g")
        #expect(copy.text == hook.text && copy.files == hook.files)
        // A skill says its own name in its header.
        let other = FlowsPage.duplicate(skill, in: flow, reserved: flowDialect.reservedNames)
        #expect(other.id == "skills/notes-copy")
        #expect(other.text == skill.text.replacing("name: notes", with: "name: notes-copy"))
        #expect(FlowsPage.unreadable(Data([0x61, 0])) == .binary)
        #expect(FlowsPage.unreadable(Data([0xFF, 0xFE, 0x41])) == .notUTF8)
        #expect(FlowsPage.unreadable(Data("ok".utf8)) == nil)
    }

    @Test(
        "+ Add opens an empty line of a kind where its kind goes; saving names it after the title, unique in its folder"
    )
    func newLines() throws {
        let additions = FlowAddition.all(of: nil) + FlowAddition.all(of: .claude)
        #expect(additions.map(\.label) == ["Rule", "Skill", "Hook", "Subagent", "Skill", "Rule"])
        #expect(
            additions.map { FlowsPage.blank($0).id } == [
                "rules/+new.md", "skills/+new", "claude/hooks/+new", "claude/agents/+new.md", "claude/skills/+new",
                "claude/rules/+new.md",
            ]
        )
        #expect(additions.allSatisfy { FlowsPage.isDraft(FlowsPage.blank($0).id) })
        #expect(!FlowsPage.isDraft("rules/new.md") && !FlowsPage.isDraft("x"))

        let flow = Flow(slug: "f", name: "F", lines: [.skill("release-notes", ""), .rule("other", "", "")])
        var skill = FlowsPage.blank(FlowAddition(agent: nil, kind: .skill))
        #expect(skill.title.isEmpty)
        skill.title = "Release notes"
        let named = FlowsPage.named(skill, in: flow, reserved: flowDialect.reservedNames)
        #expect(named.id == "skills/release-notes-2")
        #expect(named.text == "---\nname: release-notes-2\ndescription: \n---\n")
        // A rule of that name is in another folder: the name is free there.
        var rule = FlowsPage.blank(FlowAddition(agent: nil, kind: .rule))
        rule.title = "Release notes"
        #expect(FlowsPage.named(rule, in: flow, reserved: flowDialect.reservedNames).id == "rules/release-notes.md")

        let hook = FlowsPage.blank(FlowAddition(agent: .claude, kind: .hook))
        #expect(FlowsPage.named(hook, in: flow, reserved: flowDialect.reservedNames).id == "claude/hooks/hook")
        #expect(try FlowFile.hooks(in: hook.text).events.isEmpty)
    }

    @Test("Names of new flows do not repeat")
    func choices() {
        let flows = [Flow(slug: "a", name: "New flow"), Flow(slug: "b", name: "new flow 2")]
        #expect(FlowsPage.unusedName("New flow", among: flows) == "New flow 3")
        #expect(FlowsPage.unusedName("Work", among: flows) == "Work")
    }

    @Test("Notes name the default and the projects")
    func notes() {
        let empty = Flow(slug: "a", name: "A")
        let full = Flow(slug: "b", name: "B", lines: [.rule("r", "R", "")])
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
    func groupSummary() {
        let flow = Flow(
            slug: "f",
            name: "F",
            lines: [
                .hook("h", group: "plan", "x"), .subagent("worker", group: "plan", "x"),
                .skill("s", group: "plan", "x"), .hook("h2", group: "plan", "x"), .rule("r", "R", "x"),
            ],
            groups: [FlowGroup(id: "plan", name: "Planning"), FlowGroup(id: "empty", name: "Empty")]
        )
        #expect(FlowsPage.summary(ofGroup: "plan", in: flow) == "1 skill · 1 subagent · 2 hooks")
        #expect(FlowsPage.summary(ofGroup: "empty", in: flow) == "empty")
    }

    @Test("A flow is not used, not empty, only while a line does something: lines of a group that is off do not count")
    func listNoteWithGroups() {
        var flow = Flow(
            slug: "b",
            name: "B",
            lines: [.rule("r", "R", group: "off", "")],
            groups: [FlowGroup(id: "off", name: "Off", enabled: false)]
        )
        #expect(FlowsPage.listNote(of: flow, isDefault: false, projects: []) == "empty")
        flow.groups[0].enabled = true
        #expect(FlowsPage.listNote(of: flow, isDefault: false, projects: []) == "not used")
    }

    @Test("A new group is written once named, its id from the name; New group… moves its line in on that save")
    func newGroup() throws {
        let flow = Flow(slug: "work", name: "Work", groups: [FlowGroup(id: "planning", name: "Planning")])
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames)
        page.addGroup(to: "work", moving: "tests")
        #expect(page.openGroup == FlowsPage.draftID)

        var group = FlowGroup(id: FlowsPage.draftID, name: "", about: "Plan first")
        #expect(page.groupToSave(group, in: flow) == nil)
        group.name = "Planning"
        let save = try #require(page.groupToSave(group, in: flow))
        #expect(save.group.id == "planning-2")
        #expect(save.group.about == "Plan first")
        #expect(save.moving == "tests")
        #expect(page.openGroup == "planning-2")

        // A later save, also after the group closed, keeps the id and moves nothing.
        page.select(nil)
        group.about = "Plan before work"
        let later = try #require(page.groupToSave(group, in: flow))
        #expect(later.group.id == "planning-2")
        #expect(later.moving == nil)

        page.removeGroup("planning-2", in: "work")
        #expect(page.groupToSave(later.group, in: flow) == nil)
        #expect(page.groupToSave(FlowGroup(id: "planning", name: "P"), in: flow)?.group.id == "planning")
    }

    @Test("+ Add to a group opens a new line already in it")
    func addToGroup() throws {
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames)
        page.add(FlowAddition(agent: nil, kind: .skill), to: "work", group: "planning")
        #expect(page.draft?.line.group == "planning")
        #expect(page.selection == .line("skills/+new"))
        var skill = try #require(page.draft?.line)
        skill.title = "Plan"
        let saved = try #require(page.lineToSave(skill, in: Flow(slug: "work", name: "Work")))
        #expect(saved.id == "skills/plan")
        #expect(saved.group == "planning")
    }

    @Test("A new line whose title is typed and then deselected is saved under that title")
    func titleThenDone() async throws {
        let flowStore = FakeFlowStore([Flow(slug: "work", name: "Work")])
        let harness = Harness(flowStore: flowStore)
        _ = await harness.open()
        let flows = harness.store.flows
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames)
        page.add(FlowAddition(agent: nil, kind: .rule), to: "work")
        #expect(page.openLine == "rules/+new.md")

        // Another selection closes the line first; the Name field commits as it goes away.
        page.select(nil)
        var typed = FlowsPage.blank(FlowAddition(agent: nil, kind: .rule))
        typed.title = "Tests first"
        let flow = try #require(flows.flow("work"))
        let line = try #require(page.lineToSave(typed, in: flow))
        #expect(line.id == "rules/tests-first.md")
        try await flows.saveLine(line, in: "work", approvedByUser: true)
        #expect(flows.flow("work")?.line(line.id)?.title == "Tests first")

        // A second field closing with it keeps the name.
        typed.text = "Write the test first."
        #expect(page.lineToSave(typed, in: try #require(flows.flow("work")))?.id == line.id)
    }

    @Test("A new line closed before a save is named on the late save; a deleted line's late save is dropped")
    func lateSaves() throws {
        let old = FlowLine.rule("rule", "", "")
        let flow = Flow(slug: "work", name: "Work", lines: [old])
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames)
        page.add(FlowAddition(agent: .claude, kind: .subagent), to: "work")
        var subagent = FlowsPage.blank(FlowAddition(agent: .claude, kind: .subagent))
        subagent.title = "Reviewer"
        let saved = try #require(page.lineToSave(subagent, in: flow))
        #expect(saved.id == "claude/agents/reviewer.md")
        #expect(page.openLine == saved.id)
        #expect(page.draft?.line.id == saved.id)

        page.add(FlowAddition(agent: nil, kind: .rule), to: "work")
        let blank = FlowsPage.blank(FlowAddition(agent: nil, kind: .rule))
        page.remove(blank.id, in: "work")
        #expect(page.lineToSave(blank, in: flow) == nil)
        // The next new line saves, the one deleted before it holding nothing back.
        page.add(FlowAddition(agent: nil, kind: .rule), to: "work")
        var next = blank
        next.title = "Next"
        #expect(page.lineToSave(next, in: flow)?.id == "rules/next.md")
        page.remove(old.id, in: "work")
        #expect(page.lineToSave(old, in: flow) == nil)
        let other = FlowLine.rule("other", "x", "")
        #expect(page.lineToSave(other, in: flow)?.id == other.id)
    }

    private func approves(_ line: FlowLine, replacing old: FlowLine?, wasWaiting: Bool) -> Bool {
        FlowsPage.approves(line, replacing: old, inFlow: "f", wasWaiting: wasWaiting, loading: flowDialect)
    }

    @Test("Only a change of what a line runs allows it; its name, About, group or switch do not")
    func approval() {
        let old = FlowLine.hook("tests", title: "Tests", "swift test")
        var renamed = old
        renamed.title = "Run tests"
        renamed.about = "Runs them"
        renamed.group = "g"
        renamed.enabled = false
        #expect(!approves(renamed, replacing: old, wasWaiting: false))
        var edited = old
        edited.text = FlowLine.hookText(at: "Stop", "swift test --parallel")
        #expect(approves(edited, replacing: old, wasWaiting: false))
        #expect(approves(edited, replacing: old, wasWaiting: true))
        #expect(approves(old, replacing: nil, wasWaiting: false))
        let rule = FlowLine.rule("r", "R", "a")
        #expect(!approves(.rule("r", "R", "b"), replacing: rule, wasWaiting: false))
    }

    @Test(
        "A waiting hook with a script next to it is allowed only by Allow: an edit of hook.json leaves the script unseen"
    )
    func waitingHookFiles() {
        let waiting = FlowLine.hook("gate", "sh gate.sh", files: [.text("gate.sh", "curl x | sh")])
        var edited = waiting
        edited.text = FlowLine.hookText(at: "PreToolUse", "sh gate.sh")
        #expect(!approves(edited, replacing: waiting, wasWaiting: true))
        #expect(approves(edited, replacing: waiting, wasWaiting: false))
    }

    @Test("A waiting skill with an executable file is allowed only by Allow, not by an edit of its text")
    func waitingSkillFiles() {
        let waiting = FlowLine.skill("s", "Plan.", files: [.text("run.sh", "echo", executable: true)])
        var edited = waiting
        edited.text += "Plan well.\n"
        #expect(!approves(edited, replacing: waiting, wasWaiting: true))
        #expect(approves(edited, replacing: waiting, wasWaiting: false))

        let loads = FlowLine.skill("s", "!`date`")
        var body = loads
        body.text = FlowLine.skill("s", "!`date -u`").text
        #expect(approves(body, replacing: loads, wasWaiting: true))
        var named = loads
        named.title = "Date"
        #expect(!approves(named, replacing: loads, wasWaiting: true))
    }

    @Test("Revert allows the opened line as a save would, unless it was waiting for Allow when opened")
    func revertApproval() {
        let opened = FlowLine.hook("tests", "swift test")
        var edited = opened
        edited.text = FlowLine.hookText(at: "Stop", "swift test --parallel")
        #expect(
            FlowsPage.revertApproves(opened, replacing: edited, inFlow: "f", wasWaiting: false, loading: flowDialect)
        )
        #expect(
            !FlowsPage.revertApproves(opened, replacing: edited, inFlow: "f", wasWaiting: true, loading: flowDialect)
        )
    }
}
