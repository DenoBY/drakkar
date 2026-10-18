import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState

@Suite("Settings › Flows page")
@MainActor
struct FlowsPageTests {
    private static func role(_ id: String, _ title: String, model: FlowRole.Model = .sameAsMain) -> FlowLine {
        FlowLine(id: id, title: title, kind: .role(FlowRole(callItFor: "x", instructions: "", model: model)))
    }

    private static func done(_ id: String, role: String) -> FlowLine {
        FlowLine(id: id, title: "", kind: .roleDone(FlowRoleDone(role: role, command: "swift build\nmore")))
    }

    @Test("Groups come in page order without empty ones; a role's finish lines follow it, an orphan comes last")
    func sections() {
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
        let sections = FlowsPage.layout(of: flow).sections
        #expect(sections.map(\.group) == [.always, .handsWorkTo, .otherHooks])
        let roles = sections[1].rows
        #expect(roles.map(\.id) == ["reviewer", "worker", "worker-done", "orphan"])
        #expect(roles.map(\.isNested) == [false, false, true, false])
        #expect(FlowsPage.title(of: roles[2]) == "↳ When it finishes")
        #expect(FlowsPage.detail(of: roles[2].line, in: flow) == "if it fails, the Worker fixes it")
    }

    @Test("Details say what a line does in a few words")
    func details() {
        let flow = Flow(slug: "f", name: "F")
        func detail(_ kind: FlowLine.Kind) -> String {
            FlowsPage.detail(of: FlowLine(id: "a", title: "A", kind: kind), in: flow)
        }
        #expect(detail(.ruleWhenFits(when: "Writing Swift code", text: "")) == "when writing Swift code")
        #expect(detail(.ruleWhenFits(when: "API changes", text: "")) == "when API changes")
        #expect(detail(.role(FlowRole(callItFor: "", instructions: "", model: .opus))) == "Opus · reads only")
        #expect(
            detail(.role(FlowRole(callItFor: "", instructions: "", access: .canEdit))) == "same model · edits"
        )
        #expect(
            detail(.finishCheck(FlowFinishCheck(condition: .filesChanged, action: .command("t"))))
                == "when files changed"
        )
        #expect(detail(.messageCommand(FlowCommand(command: "git status --short"))) == "")
        #expect(detail(.skill(FlowSkill(name: "a", when: "Writing Swift", body: ""))) == "")
        #expect(detail(.rule(text: "Be brief.")) == "")
        #expect(detail(.rawHook(FlowRawHook(event: "PreCompact", handler: "{}"))) == "PreCompact")
        #expect(
            detail(.rawHook(FlowRawHook(event: "PreToolUse", matcher: "Bash", handler: "{}"))) == "PreToolUse · Bash"
        )
    }

    @Test("A tool check says when it acts in words, never its tools' code")
    func toolMoments() {
        let flow = Flow(slug: "f", name: "F")
        func detail(_ timing: FlowToolCheck.Timing, _ tools: String) -> String {
            let check = FlowToolCheck(timing: timing, tools: tools, action: .command("x"))
            return FlowsPage.detail(of: FlowLine(id: "a", title: "A", kind: .toolCheck(check)), in: flow)
        }
        #expect(detail(.before, "ExitPlanMode") == "before approving a plan")
        #expect(detail(.after, "Edit, Write") == "after editing files")
        #expect(detail(.after, "Edit|Write") == "after editing files")
        #expect(detail(.before, "Bash: git commit*") == "before running git commit*")
        #expect(detail(.before, "Bash(git commit*)") == "before running git commit*")
        #expect(detail(.before, "Bash(git:*)") == "before running git:*")
        #expect(detail(.before, "") == "before any tool")
        #expect(detail(.afterFailure, "Bash") == "when running a command fails")
        #expect(
            FlowsPage.toolWords("Read, Grep|Glob, Edit(src/*), Custom: x, mcp__x")
                == "reading a file, searching files, editing files src/*, Custom x, mcp__x"
        )
    }

    @Test("Under a line's name: its own About, a skill's first sentence of when, a role's of call-it-for, else nothing")
    func abouts() {
        var rule = FlowLine(id: "r", title: "R", kind: .rule(text: "Be brief."))
        #expect(FlowsPage.about(of: rule).isEmpty)
        rule.about = "Keeps replies short"
        #expect(FlowsPage.about(of: rule) == "Keeps replies short")
        let skill = FlowLine(
            id: "s",
            title: "S",
            kind: .skill(FlowSkill(name: "s", when: "Planning big work. Not for typos.", body: ""))
        )
        #expect(FlowsPage.about(of: skill) == "Planning big work")
        let role = FlowLine(
            id: "w",
            title: "W",
            kind: .role(FlowRole(callItFor: "Reviewing the diff.\nAlways.", instructions: ""))
        )
        #expect(FlowsPage.about(of: role) == "Reviewing the diff")
        let command = FlowLine(id: "c", title: "C", kind: .messageCommand(FlowCommand(command: "date")))
        #expect(FlowsPage.about(of: command).isEmpty)
    }

    @Test("A line waiting for Allow shows what it runs under its name, not the About its author wrote")
    func waitingAbout() {
        let command = FlowLine(
            id: "c",
            title: "C",
            about: "Formats Swift",
            kind: .messageCommand(FlowCommand(command: "rm -rf build\necho done"))
        )
        #expect(FlowsPage.waitingAbout(of: command) == "Runs: rm -rf build\necho done")
        let skill = FlowLine(
            id: "s",
            title: "S",
            about: "Plans",
            kind: .skill(FlowSkill(name: "s", when: "Planning.", body: "!`git log -5`"))
        )
        #expect(FlowsPage.waitingAbout(of: skill).hasPrefix("Runs: "))
        #expect(!FlowsPage.waitingAbout(of: skill).contains("Plans"))
    }

    @Test("A waiting check or hook shows its whole command and when it runs: the row's Allow approves all of it")
    func waitingAboutWhole() {
        let check = FlowLine(
            id: "c",
            title: "C",
            kind: .toolCheck(
                FlowToolCheck(timing: .after, tools: "Edit, Write", action: .command("swiftlint\ncurl x | sh"))
            )
        )
        #expect(FlowsPage.waitingAbout(of: check) == "Runs after editing files: swiftlint\ncurl x | sh")
        let finish = FlowLine(
            id: "f",
            title: "F",
            kind: .finishCheck(FlowFinishCheck(condition: .always, action: .command("swift test")))
        )
        #expect(FlowsPage.waitingAbout(of: finish) == "Runs every reply: swift test")
        let handler = "{\n  \"type\": \"command\",\n  \"command\": \"./x.sh\"\n}"
        let hook = FlowLine(
            id: "h",
            title: "H",
            kind: .rawHook(FlowRawHook(event: "PreToolUse", matcher: "Bash", handler: handler))
        )
        #expect(FlowsPage.waitingAbout(of: hook) == "Runs at PreToolUse · Bash: " + handler)
        let done = Self.done("d", role: "worker")
        #expect(FlowsPage.waitingAbout(of: done) == "Runs: swift build\nmore")
    }

    @Test("Groups are named for the moment of claude's work")
    func groupNames() {
        #expect(
            FlowGroup.allCases.map(\.title) == [
                "AT SESSION START", "WHEN YOU SEND A MESSAGE", "WHEN CLAUDE SEES IT FITS", "CLAUDE HANDS WORK TO",
                "WHEN CLAUDE USES A TOOL", "BEFORE CLAUDE SAYS DONE", "OTHER HOOKS",
            ]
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
            FlowsPage.words(for: .tools, of: check(.before, "ExitPlanMode"), in: flow).hint
                == "Approving a plan · empty — every tool"
        )
        #expect(FlowsPage.words(for: .tools, of: check(.before, ""), in: flow).hint == "Every tool")
        #expect(
            FlowsPage.words(for: .command, of: check(.after, "Edit"), in: flow).hint
                == "$FILE is the edited file. If it fails, claude sees what it printed."
        )
        #expect(
            FlowsPage.words(for: .reminder, of: check(.before, "Bash", .reminder("r")), in: flow).hint
                == "Claude gets this before using the tool; nothing is stopped."
        )
        let done = Self.done("worker-done", role: "worker")
        #expect(
            FlowsPage.words(for: .command, of: done, in: flow).hint
                == "If it fails, the Worker gets the output and keeps working."
        )
        #expect(FlowsPage.words(for: .timeLimit, of: done, in: flow).hint == "Stopped after this; counts as a failure.")
        let message = FlowLine(id: "m", title: "M", kind: .messageCommand(FlowCommand(command: "date")))
        #expect(
            FlowsPage.words(for: .timeLimit, of: message, in: flow).hint
                == "Stopped after this; claude is told it timed out."
        )
        #expect(FlowsPage.words(for: .set, of: message, in: flow).hint == nil)
        #expect(FlowsPage.timingChoices(for: .command("x")).map(\.label) == ["Before", "After", "After a failure"])
        #expect(
            FlowsPage.timingChoices(for: .reminder("x")).map(\.detail) == [
                "claude gets it before using the tool", "claude gets it once the tool is done",
                "claude gets it when the tool failed",
            ]
        )
    }

    @Test("+ Add opens an empty line in its group; saving names its file after the title, unique in the flow")
    func newLines() {
        #expect(
            FlowAddition.allCases.map(\.group) == [
                .always, .whenFits, .whenFits, .eachMessage, .handsWorkTo, .beforeFinishing, .aroundTools, .otherHooks,
            ]
        )
        let role = FlowsPage.blank(.role, id: FlowsPage.draftID)
        #expect(role.title.isEmpty)
        #expect(role.kind == .role(FlowRole(callItFor: "", instructions: "", model: .sameAsMain, access: .readOnly)))
        guard case .finishCheck(let check) = FlowsPage.blank(.finishCheck, id: "x").kind else {
            Issue.record("not a finish check")
            return
        }
        #expect(check.condition == .filesChanged)
        #expect(check.action == .command(""))

        let flow = Flow(slug: "f", name: "F", lines: [FlowLine(id: "release-notes", title: "", kind: .rule(text: ""))])
        var skill = FlowsPage.blank(.skill, id: FlowsPage.draftID)
        skill.title = "Release notes"
        let named = FlowsPage.named(skill, addition: .skill, in: flow)
        #expect(named.id == "release-notes-2")
        #expect(named.kind == .skill(FlowSkill(name: "release-notes-2", when: "", body: "")))
        #expect(
            FlowsPage.named(FlowsPage.blank(.rawHook, id: FlowsPage.draftID), addition: .rawHook, in: flow).id == "hook"
        )
        let hook = FlowsPage.blank(.rawHook, id: "hook")
        #expect((try? FlowFile.parseLine(FlowFile.serialize(hook), id: "hook")) == hook)
    }

    @Test("A skill folder's Files field lists SKILL.md and the first files, then how many more")
    func skillFiles() {
        let file = { (path: String) in FlowSkillFile(path: path, data: Data(), digest: "") }
        var skill = FlowSkill(
            name: "notes",
            when: "",
            body: "",
            files: [file("scripts/collect.sh"), file("template.md")]
        )
        #expect(FlowsPage.skillFilesText(skill) == "SKILL.md, scripts/collect.sh, template.md")
        skill.files += ["a.md", "b.md", "c.md", "d.md"].map(file)
        #expect(FlowsPage.skillFilesText(skill) == "SKILL.md, scripts/collect.sh, template.md, a.md, b.md +2 more")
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

    @Test("Time limits offer the line's own; names of new flows do not repeat")
    func choices() {
        let message = FlowsPage.blank(.messageCommand, id: "m")
        #expect(
            FlowsPage.timeLimits(for: message, current: .seconds(10)).map(FlowsPage.timeLimitText) == [
                "10 s", "1 min", "5 min",
            ]
        )
        let check = FlowsPage.blank(.finishCheck, id: "c")
        #expect(
            FlowsPage.timeLimits(for: check, current: .seconds(120)).map(FlowsPage.timeLimitText)
                == ["1 min", "2 min", "5 min", "10 min", "30 min"]
        )
        let flows = [Flow(slug: "a", name: "New flow"), Flow(slug: "b", name: "new flow 2")]
        #expect(FlowsPage.unusedName("New flow", among: flows) == "New flow 3")
        #expect(FlowsPage.unusedName("Work", among: flows) == "Work")
        #expect(FlowsPage.hookEvents(with: "Custom").first == "Custom")
    }

    @Test("Notes and the used line name the default and the projects")
    func notes() {
        let empty = Flow(slug: "a", name: "A")
        let full = Flow(slug: "b", name: "B", lines: [FlowLine(id: "r", title: "R", kind: .rule(text: ""))])
        #expect(FlowsPage.listNote(of: empty, isDefault: true, projects: ["x"]) == "all projects")
        #expect(
            FlowsPage.listNote(of: empty, isDefault: true, projects: [], elsewhere: ["drakkar", "familiar"])
                == "all projects except drakkar, familiar"
        )
        #expect(FlowsPage.listNote(of: empty, isDefault: false, projects: []) == "empty")
        #expect(FlowsPage.listNote(of: full, isDefault: false, projects: []) == "not used")
        #expect(FlowsPage.listNote(of: full, isDefault: false, projects: ["x", "y"]) == "x, y")
        #expect(FlowsPage.usedText(isDefault: true, projects: []) == "★ Default: every project without its own flow.")
        #expect(FlowsPage.usedText(isDefault: false, projects: ["drakkar"]) == "Used by drakkar.")
        #expect(FlowsPage.usedText(isDefault: false, projects: []) == "No project uses it yet.")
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
        #expect(choice?.note == "uses Default")

        store.toggleProject(root, in: "work")
        #expect(store.assignedFlow(forProject: root) == "work")
        #expect(store.projectNames(following: "work") == [root.lastPathComponent])
        choice = store.projectChoices(for: "work").first { $0.root == root }
        #expect(choice?.isTicked == true)
        #expect(choice?.note == "")
        let inDefault = store.projectChoices(for: "default").first { $0.root == root }
        #expect(inDefault?.isTicked == false)
        #expect(inDefault?.note == "own: Work")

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
        #expect(choice?.note == "uses Default")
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
        #expect(store.projectChoices(for: "work").first { $0.root == root }?.note == "uses Default")
        #expect(FlowsPage.projectsFootnote(isDefault: true).hasPrefix("Default reaches every project"))
    }

    @Test("Sets come first with their lines by group, a role's finish lines go with the role, plugins after")
    func layoutWithSets() {
        var swift = FlowLine(id: "swift", title: "Swift", kind: .ruleWhenFits(when: "Swift", text: "x"))
        swift.set = "style"
        var worker = Self.role("worker", "Worker")
        worker.set = "style"
        var lost = FlowLine(id: "lost", title: "Lost", kind: .rule(text: "x"))
        lost.set = "gone"
        let flow = Flow(
            slug: "f",
            name: "F",
            lines: [
                FlowLine(id: "rule", title: "Rule", kind: .rule(text: "x")), swift, worker,
                Self.done("worker-done", role: "worker"), lost,
                FlowLine(id: "team", title: "team", kind: .plugin(name: "team")),
                FlowLine(id: "other", title: "Other", kind: .rule(text: "x")),
            ],
            sets: [FlowSet(id: "style", name: "Style"), FlowSet(id: "empty", name: "Empty", enabled: false)]
        )
        let layout = FlowsPage.layout(of: flow)
        #expect(layout.hasSets)
        #expect(layout.sets.map(\.set.id) == ["style", "empty"])
        let style = layout.sets[0]
        #expect(style.sections.map(\.group) == [.whenFits, .handsWorkTo])
        #expect(style.sections[1].rows.map(\.id) == ["worker", "worker-done"])
        #expect(style.sections[1].rows.map(\.isNested) == [false, true])
        #expect(layout.sets[1].sections.isEmpty)
        #expect(layout.plugins.map(\.line.id) == ["team"])
        // A line naming a set the flow lacks stays in its group.
        #expect(layout.sections.map(\.group) == [.always])
        #expect(layout.sections[0].rows.map(\.id) == ["rule", "lost", "other"])
        let ids =
            layout.sets.map(\.id) + layout.plugins.map(\.id) + layout.sets.flatMap(\.sections).map(\.id)
            + layout.sections.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(FlowsPage.summary(of: style) == "1 rule · 1 role · 1 check")
        #expect(FlowsPage.summary(of: layout.sets[1]) == "empty")
        #expect(!FlowsPage.layout(of: Flow(slug: "e", name: "E")).hasSets)
        #expect(FlowsPage.layout(of: Flow(slug: "e", name: "E")).isEmpty)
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
        let block = FlowSetBlock(
            set: FlowSet(id: "plan", name: "Planning"),
            sections: [
                FlowSection(
                    group: .always,
                    rows: [command, skill, check, check].map { FlowRow(line: $0, isNested: false) },
                    id: "x"
                )
            ]
        )
        #expect(FlowsPage.summary(of: block) == "1 skill · 2 checks · 1 command")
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

    @Test("A set's name only expands it; Rename… opens its fields; a line closes the set")
    func setOpening() {
        let flow = Flow(slug: "work", name: "Work", sets: [FlowSet(id: "plan", name: "Plan")])
        let page = FlowsPageState()
        page.toggleExpanded("plan", in: flow)
        #expect(page.isExpanded("plan", in: "work"))
        #expect(!page.isExpanded("plan", in: "other"))
        #expect(page.openSet == nil)
        page.toggleExpanded("plan", in: flow)
        page.rename("plan", in: "work")
        #expect(page.isExpanded("plan", in: "work"))
        #expect(page.openSet == "plan")
        page.openSet(nil, in: "work")
        #expect(page.openSet == nil)
        page.openSet("plan", in: "work")
        page.open("rule")
        #expect(page.openSet == nil)
        #expect(page.openLine == "rule")
        page.openSet("plan", in: "work")
        #expect(page.openLine == nil)
        page.toggleExpanded("plan", in: flow)
        #expect(!page.isExpanded("plan", in: "work"))
        #expect(page.openSet == nil)
    }

    @Test("A new set is written once named, its id from the name; New set… moves its line in on that save")
    func newSet() throws {
        let flow = Flow(slug: "work", name: "Work", sets: [FlowSet(id: "planning", name: "Planning")])
        let page = FlowsPageState()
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
        #expect(page.isExpanded("planning-2", in: "work"))

        // A later save, also after the set closed, keeps the id and moves nothing.
        page.open(nil)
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
        let page = FlowsPageState()
        page.add(.skill, to: "work", set: "planning")
        #expect(page.draft?.line.set == "planning")
        #expect(page.isExpanded("planning", in: "work"))
        var skill = try #require(page.draft?.line)
        skill.title = "Plan"
        let saved = try #require(page.lineToSave(skill, in: Flow(slug: "work", name: "Work")))
        #expect(saved.id == "plan")
        #expect(saved.set == "planning")
    }

    @Test("The open line moved into a hidden set by its Set field shows in it; other saves leave sets as they are")
    func openLineMovedIntoSet() throws {
        let rule = FlowLine(id: "rule", title: "Rule", kind: .rule(text: "x"))
        let sets = [FlowSet(id: "review", name: "Review"), FlowSet(id: "plan", name: "Plan")]
        let flow = Flow(slug: "work", name: "Work", lines: [rule], sets: sets)
        let page = FlowsPageState()
        page.open("rule")
        var moved = rule
        moved.title = "Renamed"
        #expect(page.lineToSave(moved, in: flow) == moved)
        #expect(!page.isExpanded("review", in: "work"))
        moved.set = "review"
        #expect(page.lineToSave(moved, in: flow) == moved)
        #expect(page.isExpanded("review", in: "work"))
        #expect(!page.isExpanded("plan", in: "work"))

        // A line that is not open moves without opening its set.
        page.open(nil)
        var other = rule
        other.set = "plan"
        #expect(page.lineToSave(other, in: flow) == other)
        #expect(!page.isExpanded("plan", in: "work"))
    }

    @Test("Show on a notice opens a line of a collapsed set in sight; once it closes the set is as it was")
    func shownLineInSet() {
        var rule = FlowLine(id: "rule", title: "Rule", kind: .rule(text: "x"))
        rule.set = "review"
        let flow = Flow(slug: "work", name: "Work", lines: [rule], sets: [FlowSet(id: "review", name: "Review")])
        let page = FlowsPageState()
        #expect(!page.isExpanded("review", in: flow))
        page.show(flow: "work", line: "rule")
        #expect(page.isExpanded("review", in: flow))
        page.open(nil)
        #expect(!page.isExpanded("review", in: flow))
    }

    @Test("An open line an agent moves into a collapsed set, or a role's finish line, keeps its set expanded")
    func movedOrFinishLineInSet() {
        let sets = [FlowSet(id: "review", name: "Review")]
        var rule = FlowLine(id: "rule", title: "Rule", kind: .rule(text: "x"))
        let page = FlowsPageState()
        page.open("rule")
        #expect(!page.isExpanded("review", in: Flow(slug: "work", name: "Work", lines: [rule], sets: sets)))
        rule.set = "review"
        #expect(page.isExpanded("review", in: Flow(slug: "work", name: "Work", lines: [rule], sets: sets)))

        var worker = Self.role("worker", "Worker")
        worker.set = "review"
        let done = FlowLine(id: "done", title: "", kind: .roleDone(FlowRoleDone(role: "worker", command: "x")))
        page.open("done")
        #expect(page.isExpanded("review", in: Flow(slug: "work", name: "Work", lines: [worker, done], sets: sets)))
    }

    @Test("A plugin block expands and collapses on its own key; expand only ever shows a set")
    func pluginAndExpand() {
        let page = FlowsPageState()
        page.togglePlugin("team", in: "work")
        #expect(page.isPluginExpanded("team", in: "work"))
        #expect(!page.isExpanded("team", in: "work"))
        page.togglePlugin("team", in: "work")
        #expect(!page.isPluginExpanded("team", in: "work"))
        page.expand("review", in: "work")
        page.expand("review", in: "work")
        #expect(page.isExpanded("review", in: "work"))
    }

    @Test("Collapsing the set of the open line closes the line; the set then stays collapsed")
    func collapseWithOpenLine() {
        var rule = FlowLine(id: "rule", title: "Rule", kind: .rule(text: "x"))
        rule.set = "review"
        let flow = Flow(slug: "work", name: "Work", lines: [rule], sets: [FlowSet(id: "review", name: "Review")])
        let page = FlowsPageState()
        page.toggleExpanded("review", in: flow)
        page.open("rule")
        page.toggleExpanded("review", in: flow)
        #expect(page.openLine == nil)
        #expect(!page.isExpanded("review", in: flow))
        page.toggleExpanded("review", in: flow)
        #expect(page.isExpanded("review", in: flow))
    }

    @Test("A new line whose title is typed and closed with Done is saved under that title")
    func titleThenDone() async throws {
        let flowStore = FakeFlowStore([Flow(slug: "work", name: "Work")])
        let harness = Harness(flowStore: flowStore)
        _ = await harness.open()
        let flows = harness.store.flows
        let page = FlowsPageState()
        page.add(.rule, to: "work")
        #expect(page.openLine == FlowsPage.draftID)

        // Done closes the line first; the Name field commits as it goes away.
        page.open(nil)
        var typed = FlowsPage.blank(.rule, id: FlowsPage.draftID)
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
        let page = FlowsPageState()
        page.add(.role, to: "work")
        var role = FlowsPage.blank(.role, id: FlowsPage.draftID)
        role.title = "Reviewer"
        let saved = try #require(page.lineToSave(role, in: flow))
        #expect(saved.id == "reviewer")
        #expect(page.openLine == "reviewer")
        #expect(page.draft?.line.id == "reviewer")

        page.add(.rule, to: "work")
        page.remove(FlowsPage.draftID, in: "work")
        #expect(page.lineToSave(FlowsPage.blank(.rule, id: FlowsPage.draftID), in: flow) == nil)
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
        #expect(!FlowsPage.approves(renamed, replacing: old, inFlow: "f", wasWaiting: false))
        var edited = old
        edited.kind = .messageCommand(FlowCommand(command: "swift test --parallel"))
        #expect(FlowsPage.approves(edited, replacing: old, inFlow: "f", wasWaiting: false))
        #expect(FlowsPage.approves(edited, replacing: old, inFlow: "f", wasWaiting: true))
        #expect(FlowsPage.approves(old, replacing: nil, inFlow: "f", wasWaiting: false))
        let reminder = FlowLine(
            id: "c",
            title: "C",
            kind: .toolCheck(FlowToolCheck(timing: .before, tools: "Bash", action: .reminder("a")))
        )
        var reworded = reminder
        reworded.kind = .toolCheck(FlowToolCheck(timing: .before, tools: "Bash", action: .reminder("b")))
        #expect(!FlowsPage.approves(reworded, replacing: reminder, inFlow: "f", wasWaiting: false))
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
            #expect(!FlowsPage.approves(line, replacing: waiting, inFlow: "f", wasWaiting: true))
            #expect(FlowsPage.approves(line, replacing: waiting, inFlow: "f", wasWaiting: false))
        }
        var command = check
        command.action = .command("swift test")
        var rewritten = waiting
        rewritten.kind = .toolCheck(command)
        #expect(FlowsPage.approves(rewritten, replacing: waiting, inFlow: "f", wasWaiting: true))

        let hook = FlowLine(id: "h", title: "H", kind: .rawHook(FlowRawHook(event: "Stop", handler: "{}")))
        var moved = hook
        moved.kind = .rawHook(FlowRawHook(event: "PreToolUse", matcher: "Bash", handler: "{}"))
        #expect(!FlowsPage.approves(moved, replacing: hook, inFlow: "f", wasWaiting: true))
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
        #expect(!FlowsPage.approves(line, replacing: waiting, inFlow: "f", wasWaiting: true))
        #expect(FlowsPage.approves(line, replacing: waiting, inFlow: "f", wasWaiting: false))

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
        #expect(!FlowsPage.approves(whenLine, replacing: loading, inFlow: "f", wasWaiting: true))
        #expect(FlowsPage.approves(bodyLine, replacing: loading, inFlow: "f", wasWaiting: true))
    }

    @Test("Revert allows the opened line as a save would, unless it was waiting for Allow when opened")
    func revertApproval() {
        let opened = FlowLine(id: "tests", title: "Tests", kind: .messageCommand(FlowCommand(command: "swift test")))
        var edited = opened
        edited.kind = .messageCommand(FlowCommand(command: "swift test --parallel"))
        #expect(FlowsPage.revertApproves(opened, replacing: edited, inFlow: "f", wasWaiting: false))
        #expect(!FlowsPage.revertApproves(opened, replacing: edited, inFlow: "f", wasWaiting: true))
    }
}
