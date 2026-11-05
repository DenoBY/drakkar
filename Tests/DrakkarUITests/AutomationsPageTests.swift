import DrakkarCore
import Foundation
import Testing

@testable import DrakkarUI

@MainActor
@Suite("What Settings › Automations works out from the stores")
struct AutomationsPageTests {
    @Test("The yellow block names the agent that saved it, and says only that it changed for anything else")
    func allowHeadAndAuthor() throws {
        let then = "It runs only after you allow it:"
        let new = AutomationAllowRequest(hash: "h", isNewAutomation: true, changes: [], runs: [])
        var changed = new
        changed.isNewAutomation = false
        let saved = try #require(
            Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 4, hour: 11, minute: 2))
        )
        let author = AgentChangeAuthor(agent: .claude, place: "billing", savedAt: saved)
        #expect(AutomationsPage.allowHead(changed, author: author) == "claude changed this automation. \(then)")
        #expect(AutomationsPage.allowHead(new, author: author) == "claude created this automation. \(then)")
        #expect(AutomationsPage.allowHead(changed) == "This automation changed. \(then)")
        #expect(AutomationsPage.allowHead(new) == "This automation is new on this Mac. \(then)")
        #expect(AutomationsPage.authorLine(author, now: saved) == "From the agent in billing · Today 11:02")
    }

    private func row(_ path: String, executable: Bool = false) -> AutomationFileRow {
        AutomationFileRow(path: path, isExecutable: executable)
    }

    private var rows: [AutomationFileRow] {
        [
            row("data/seen.txt"),
            row("scripts/z.sh"),
            row("scripts/a.py"),
            row("PROMPT.md"),
            row("notes10.txt"),
            row("notes2.txt"),
            row("skills/read-logs/scripts/count.sh"),
            row("skills/read-logs/SKILL.md"),
            row("skills/write-report/SKILL.md"),
            row("data/run.sh"),
        ]
    }

    private func entry(_ status: AutomationStatus = .runnable, enabled: Bool = true) -> AutomationEntry {
        AutomationEntry(
            slug: "a",
            folder: URL(filePath: "/tmp/a"),
            automation: Automation(id: UUID(), name: "A", schedule: .everyHour),
            status: status,
            hash: "h",
            isEnabled: enabled,
            lastRun: nil
        )
    }

    @Test("The tabs go prompt, the chosen scripts, other scripts, the rest; what lies in a skill only when chosen")
    func tabs() {
        let automation = Automation(id: UUID(), name: "A", runFirst: "skills/read-logs/scripts/count.sh")
        let paths = AutomationsPage.ownTabs(of: automation, in: rows).map(\.path)
        #expect(
            paths == [
                "PROMPT.md", "skills/read-logs/scripts/count.sh", "data/run.sh", "scripts/a.py", "scripts/z.sh",
                "data/seen.txt", "notes2.txt", "notes10.txt",
            ]
        )
        #expect(!AutomationsPage.ownRows(of: automation, in: rows).contains { $0.path.hasPrefix("skills/") })
    }

    @Test("A skill's own file goes first, and nothing of data/ can run first or after")
    func skillsAndScripts() {
        #expect(AutomationsPage.skills(in: rows) == ["read-logs", "write-report"])
        #expect(AutomationsPage.skillFiles("read-logs", in: rows).map(\.path) == ["SKILL.md", "scripts/count.sh"])
        let scripts = AutomationsPage.runnableScripts(in: rows)
        #expect(scripts.contains("scripts/a.py"))
        #expect(scripts.contains("skills/read-logs/scripts/count.sh"))
        #expect(!scripts.contains("data/run.sh"))
    }

    @Test("The tree goes prompt, folders, files under short names, nothing of a skill; a skill's files read the same")
    func fileTrees() {
        let own = AutomationsPage.ownTree(of: nil, in: rows)
        #expect(own.map(\.path) == ["PROMPT.md", "data", "scripts", "notes2.txt", "notes10.txt"])
        #expect(own[1].children.map(\.name) == ["run.sh", "seen.txt"])
        #expect(own[2].children.map(\.path) == ["scripts/a.py", "scripts/z.sh"])
        let skill = AutomationsPage.skillTree("read-logs", in: rows)
        #expect(skill.map(\.path) == ["SKILL.md", "scripts"])
        #expect(skill[1].children.map(\.path) == ["scripts/count.sh"])
    }

    @Test("The scripts Run first and Run after pick say so in their row, also in a skill, and stay in their folder")
    func runNotes() {
        let chosen = "skills/read-logs/scripts/count.sh"
        let automation = Automation(id: UUID(), name: "A", runFirst: chosen, runAfter: "scripts/z.sh")
        #expect(AutomationsPage.runNote(of: chosen, automation: automation) == "run first")
        #expect(AutomationsPage.runNote(of: "scripts/z.sh", automation: automation) == "run after")
        #expect(AutomationsPage.runNote(of: "scripts/a.py", automation: automation) == nil)
        #expect(AutomationsPage.runNote(of: "scripts/z.sh", automation: nil) == nil)
        let own = AutomationsPage.ownTree(of: automation, in: rows)
        #expect(own.map(\.path) == ["PROMPT.md", "data", "scripts", "notes2.txt", "notes10.txt"])
    }

    @Test("A folder is expanded until collapsed; collapsing keeps the open file and moves the light onto the folder")
    func folderCollapses() {
        let state = AutomationsPageState()
        let own = AutomationsPage.ownTree(of: nil, in: rows)
        func shown() -> [String] { state.shownRows(of: own, skill: nil, in: "a").map(\.node.path) }
        func lit() -> String? { state.litFile(in: "a", automation: nil, rows: rows) }
        state.expanded.insert("a")
        #expect(!state.isCollapsed(folder: "data", in: "a"))
        #expect(shown().contains("data/seen.txt"))
        #expect(state.shownRows(of: own, skill: nil, in: "a").first { $0.node.path == "data/seen.txt" }?.depth == 1)

        state.open(file: "data/seen.txt", in: "a")
        #expect(lit() == "data/seen.txt")
        #expect(!state.isFolderLit("data", in: "a", lit: lit()))

        state.toggle(folder: "data", in: "a")
        #expect(!shown().contains("data/seen.txt"))
        #expect(shown().contains("scripts/a.py"))
        #expect(lit() == "data/seen.txt")
        #expect(state.isFileRowLit)
        #expect(state.selection == .automation(slug: "a"))
        #expect(state.isFolderLit("data", in: "a", lit: lit()))
        #expect(!state.isFolderLit("scripts", in: "a", lit: lit()))
        #expect(!state.isAutomationLit("a"))

        state.toggle(folder: "data", in: "a")
        #expect(shown().contains("data/seen.txt"))
        #expect(!state.isFolderLit("data", in: "a", lit: lit()))

        // Nothing open: a collapsed folder stays dark.
        state.toggle(folder: "data", in: "a")
        state.select(slug: "a")
        #expect(lit() == nil)
        #expect(!state.isFolderLit("data", in: "a", lit: lit()))
        #expect(state.isAutomationLit("a"))
    }

    @Test("A skill's folder collapses apart from the same path of the automation; a collapsed parent takes the light")
    func skillFolderCollapses() {
        let state = AutomationsPageState()
        let skill = AutomationsPage.skillTree("read-logs", in: rows)
        func shown() -> [String] { state.shownRows(of: skill, skill: "read-logs", in: "a").map(\.node.path) }
        func lit() -> String? { state.litFile(in: "a", automation: nil, rows: rows) }
        let key = AutomationsPageState.skillKey("a", "read-logs")
        let folder = "skills/read-logs/scripts"
        state.expanded.formUnion(["a", key])
        state.open(file: "scripts/count.sh", ofSkill: "read-logs", in: "a")
        #expect(lit() == "skills/read-logs/scripts/count.sh")

        state.toggle(folder: folder, in: "a")
        #expect(shown() == ["SKILL.md", "scripts"])
        #expect(state.isFolderLit(folder, in: "a", lit: lit()))
        #expect(!state.isCollapsed(folder: "scripts", in: "a"))
        #expect(!state.isSkillLit("read-logs", in: "a"))

        state.expanded.remove(key)
        #expect(state.isSkillLit("read-logs", in: "a"))
        #expect(!state.isAutomationLit("a"))
        state.expanded.remove("a")
        #expect(state.isAutomationLit("a"))
    }

    @Test(
        "A file's name is refused for what the tab says, with the owner's word",
        arguments: [
            ("PROMPT.md", false, "the automation already has PROMPT.md"),
            ("prompt.md", false, "the automation already has prompt.md"),
            ("automation.json", false, "“automation.json” cannot be a file of the automation"),
            ("skills/x.md", false, "“skills/x.md” cannot be a file of the automation"),
            ("../x", false, "“../x” cannot be a file of the automation"),
            ("/x", true, "“/x” cannot be a file of the skill"),
            ("a//b", true, "“a//b” cannot be a file of the skill"),
        ]
    )
    func nameRefused(name: String, skill: Bool, reason: String) {
        let problem = AutomationsPage.fileNameProblem(name, renaming: nil, taken: ["PROMPT.md"], skill: skill)
        #expect(problem == reason)
    }

    @Test("A free name passes, and a file renamed does not take its own name as taken")
    func namePasses() {
        #expect(AutomationsPage.fileNameProblem("a/b.md", renaming: nil, taken: ["PROMPT.md"], skill: false) == nil)
        #expect(AutomationsPage.fileNameProblem("A.md", renaming: "a.md", taken: ["a.md"], skill: false) == nil)
    }

    @Test("A row says what happens to the automation, what waits or is under way before the schedule")
    func rowState() {
        let request = AutomationAllowRequest(hash: "h", isNewAutomation: false, changes: [], runs: [])
        let id = UUID()
        let run = AutomationRun(id: UUID(), automationID: id, status: .running, startedAt: Date())
        let failed = AutomationRun(id: UUID(), automationID: id, status: .failed, startedAt: Date(), reason: "boom")
        func state(
            _ entry: AutomationEntry,
            _ mode: AutomationRunMode,
            _ running: AutomationRun?,
            _ last: AutomationRun?
        ) -> AutomationRowState {
            AutomationsPage.rowState(of: entry, mode: mode, running: running, lastRun: last)
        }
        #expect(state(entry(.waitsForAllow(request)), .always, run, failed).word == "waits for Allow")
        #expect(state(entry(.broken(reason: "gone")), .always, nil, nil).line == "failed: gone")
        #expect(state(entry(), .always, run, failed).tone == .working)
        #expect(state(entry(), .always, nil, failed).line == "failed: boom")
        let stopped = AutomationsPage.rowState(
            of: entry(),
            mode: .always,
            running: nil,
            lastRun: failed,
            stopReason: "connection tracker deleted"
        )
        #expect(stopped.line == "failed: connection tracker deleted")
        #expect(stopped.tone == .error)
        #expect(state(entry(), .off, nil, nil).line == "off · Every hour")
        #expect(state(entry(), .always, nil, nil).word == "scheduled")
        #expect(state(entry(enabled: false), .always, nil, nil).word == "not scheduled")
    }

    @Test("Dates and numbers read as the page writes them")
    func wording() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        // Wednesday, November 4, 2026.
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 4, hour: 12)))
        func at(_ day: Int, _ month: Int = 11) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 8, minute: 4)))
        }
        try #expect(AutomationsPage.runDate(at(4), now: now, calendar: calendar) == "Today 08:04")
        try #expect(AutomationsPage.runDate(at(2), now: now, calendar: calendar) == "Mon 08:04")
        try #expect(AutomationsPage.runDate(at(26, 10), now: now, calendar: calendar) == "Oct 26 08:04")
        try #expect(AutomationsPage.nextDate(at(5), now: now, calendar: calendar) == "Tomorrow 08:04")
        try #expect(AutomationsPage.nextDate(at(9), now: now, calendar: calendar) == "Monday 08:04")
        #expect(AutomationsPage.duration(1) == "1s")
        #expect(AutomationsPage.duration(192) == "3m 12s")
        #expect(AutomationsPage.duration(3600) == "1h 00m")
        #expect(AutomationsPage.tokens(940) == "940")
        #expect(AutomationsPage.tokens(18_400) == "18.4k")
    }

    @Test("The Result column counts what a run started and what still waits")
    func startedTasks() {
        let run = AutomationRun(id: UUID(), automationID: UUID(), status: .done, startedAt: Date(), summary: "report")
        #expect(AutomationsPage.resultWords(of: run, tasks: []) == "report")
        let tasks = [
            InboxStartedTask(title: "a", status: .working), InboxStartedTask(title: "b", status: .done),
            InboxStartedTask(title: "c", status: .queued),
        ]
        #expect(AutomationsPage.resultWords(of: run, tasks: tasks) == "started 3 tasks, 1 in queue")
    }

    @Test("Tools come by connection; one turned on that nothing offers stays in sight")
    func toolGroups() {
        let logs = Connection(
            name: "logs",
            kind: .mcpStdio(MCPStdioServer(command: "/bin/sh"))
        )
        let host = Connection(
            name: "prod",
            kind: .ssh(SSHServer(host: "h", user: "u", key: .stored))
        )
        let secret = Connection(name: "TOKEN", kind: .secret)
        let search = MCPTool(name: "search", description: "Finds\nmore", inputSchema: [:])
        let groups = AutomationsPage.toolGroups(
            connections: [logs, host, secret],
            statuses: ["logs": .connected(tools: [search])],
            turnedOn: ["logs.old", "bash", "gone.tool"]
        )
        #expect(groups.map(\.name) == ["logs", "prod", "bash", "gone"])
        #expect(groups[0].tools.map(\.name) == ["logs.search", "logs.old"])
        #expect(groups[0].tools[0].about == "Finds")
        #expect(groups[1].tools.map(\.name) == ["prod.exec"])
        let failed = AutomationsPage.toolGroups(
            connections: [logs],
            statuses: ["logs": .failed(reason: "no")],
            turnedOn: ["logs.search"]
        )
        #expect(failed.first?.failed == true)
    }

    @Test("A row that is gone gives the selection to the first one, showing its files")
    func settles() {
        let state = AutomationsPageState()
        state.select(slug: "gone")
        state.settle(on: [entry()])
        #expect(state.selection == .automation(slug: "a"))
        #expect(state.expanded.contains("a"))
        state.settle(on: [])
        #expect(state.selection == nil)
    }

    @Test("A tab and its row are one selection while the parent is expanded")
    func tabLightsRow() {
        let state = AutomationsPageState()
        state.select(slug: "a")
        state.selectTab("notes.md")
        #expect(!state.isFileRowLit)
        state.expanded.insert("a")
        state.selectTab("notes.md")
        #expect(state.isFileRowLit)
        state.select(skill: "s", in: "a")
        #expect(!state.isFileRowLit)
        state.selectTab("SKILL.md")
        #expect(!state.isFileRowLit)
        state.expanded.insert(AutomationsPageState.skillKey("a", "s"))
        state.selectTab("SKILL.md")
        #expect(state.isFileRowLit)
    }

    @Test("The menus name what the row can do; a file that must stay can't go")
    func menus() {
        let labels = { (target: AutomationContextMenu.Target) in
            SettingsAutomationsPage.items(of: target).map(\.label)
        }
        #expect(labels(.automation) == ["New file", "New skill", "Rename", "Reveal in Finder", "Delete"])
        #expect(labels(.skill("s")) == ["New file", "Rename", "Duplicate", "Reveal in Finder", "Delete"])
        let prompt = SettingsAutomationsPage.items(of: .file("PROMPT.md"))
        #expect(prompt.first { $0.id == "rename" }?.isEnabled == false)
        #expect(prompt.first { $0.id == "delete" }?.note == "always here")
        let skillFile = SettingsAutomationsPage.items(of: .file("skills/s/SKILL.md"))
        #expect(skillFile.first { $0.id == "delete" }?.note == "the skill itself")
        #expect(SettingsAutomationsPage.items(of: .file("notes.md")).allSatisfy { $0.isEnabled })
    }
}
