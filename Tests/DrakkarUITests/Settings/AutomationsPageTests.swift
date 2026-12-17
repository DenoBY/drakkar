import DrakkarCore
import DrakkarModel
import DrakkarState
import Foundation
import SwiftUI
import Testing

@testable import DrakkarUI

@MainActor
@Suite("What Settings › Automations works out from the stores")
struct AutomationsPageTests {
    @Test("Project lists every known project A–Z, those of groups too, and the chosen one Drakkar no longer knows")
    func projectChoices() {
        let known = [
            Project(root: URL(filePath: "/p/shop/", directoryHint: .isDirectory), name: "Shop"),
            Project(root: URL(filePath: "/w/billing"), name: "billing-service", group: "Work"),
            Project(root: URL(filePath: "/p/drakkar"), name: "drakkar"),
        ]
        let choices = AutomationsPage.projectChoices(known: known, chosen: "/gone/atlas") { project in
            project.name == "drakkar" ? "3 repositories" : nil
        }
        #expect(choices.projects.map(\.name) == ["atlas", "billing-service", "drakkar", "Shop"])
        #expect(choices.projects.filter(\.isTicked).map(\.id) == ["/gone/atlas"])
        #expect(choices.projects.first { $0.name == "Shop" }?.id == "/p/shop")
        #expect(choices.projects.first { $0.name == "drakkar" }?.note == "3 repositories")
        #expect(choices.pinned.name == "No project" && !choices.pinned.isTicked)
        let none = AutomationsPage.projectChoices(known: known, chosen: nil) { _ in nil }
        #expect(none.pinned.isTicked && none.pinned.id == AutomationsPage.noProjectID)
        #expect(none.projects.count == 3)
    }

    @Test("A server's When note tells this Mac's zone, and the time the server runs it at in its own")
    func serverClock() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Minsk"))
        let eight = try #require(AutomationTime(hour: 8, minute: 0))
        let automation = Automation(id: UUID(), name: "Morning logs", schedule: .daily(eight))
        let now = try Date("2026-11-12T20:00:00Z", strategy: .iso8601)
        let words = { (zone: String?) in
            AutomationsPage.serverClock(of: automation, now: now, machine: "dev-1", zone: zone, calendar: calendar)
        }
        #expect(words("Etc/UTC") == " this Mac's time (Europe/Minsk); dev-1 runs it at 05:00 UTC")
        #expect(words("Europe/Berlin") == " this Mac's time (Europe/Minsk); dev-1 runs it at 06:00 Europe/Berlin")
        #expect(words(nil) == " this Mac's time (Europe/Minsk)")
    }

    @Test("The yellow block says an agent saved it and names it below, and only that it changed for anything else")
    func allowHeadAndAuthor() throws {
        let then = "It runs only after you allow it:"
        let new = AutomationAllowRequest(hash: "h", isNewAutomation: true, changes: [], runs: [])
        var changed = new
        changed.isNewAutomation = false
        let saved = try #require(
            Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 4, hour: 11, minute: 2))
        )
        let author = AgentChangeAuthor(agent: .claude, place: "billing", savedAt: saved)
        #expect(AutomationsPage.allowHead(changed, author: author) == "An agent changed this automation. \(then)")
        #expect(AutomationsPage.allowHead(new, author: author) == "An agent created this automation. \(then)")
        #expect(AutomationsPage.allowHead(changed) == "This automation changed. \(then)")
        #expect(AutomationsPage.allowHead(new) == "This automation is new on this Mac. \(then)")
        #expect(AutomationsPage.authorLine(author, now: saved) == "Claude Code in billing · Today 11:02")
    }

    @Test("The project's folder is under the home of the automation's machine, this Mac's shortens no server's")
    func projectUnderMachineHome() {
        let item = AutomationRunItem(kind: .project, value: "/home/dev/projects/api/")
        let server = URL(filePath: "/home/dev", directoryHint: .isDirectory)
        let mac = URL(filePath: "/Users/dev", directoryHint: .isDirectory)
        #expect(AutomationsPage.runValue(item, home: server) == "~/projects/api")
        #expect(AutomationsPage.runValue(item, home: mac) == "/home/dev/projects/api")
        #expect(AutomationsPage.runValue(item, home: nil) == "/home/dev/projects/api")
    }

    private func request(
        isNew: Bool = false,
        changes: [AutomationFileChange] = [],
        runs: [AutomationAllowRequest.Run] = [],
        removed: [AutomationRunItem] = []
    ) -> AutomationAllowRequest {
        AutomationAllowRequest(hash: "h", isNewAutomation: isNew, changes: changes, runs: runs, removedRuns: removed)
    }

    private func allowed(_ kind: AutomationRunItem.Kind, _ value: String) -> AutomationAllowRequest.Run {
        .init(item: .init(kind: kind, value: value), isNew: false)
    }

    private func added(_ kind: AutomationRunItem.Kind, _ value: String) -> AutomationAllowRequest.Run {
        .init(item: .init(kind: kind, value: value), isNew: true)
    }

    @Test("A changed version shows the files that differ in their groups and nothing already allowed")
    func allowRowsOnlyChangedFiles() {
        let rows = AutomationsPage.allowRows(
            request(
                changes: [
                    .init(path: "PROMPT.md", kind: .changed),
                    .init(path: "notes.txt", kind: .added),
                    .init(path: "old.txt", kind: .removed),
                ],
                runs: [allowed(.tool, "logs.search"), allowed(.runFirst, "scripts/first.py")]
            ),
            home: nil
        )
        #expect(
            rows == [.init("notes.txt", in: .added), .init("old.txt", in: .removed), .init("PROMPT.md", in: .changed)]
        )
    }

    @Test("A new permission is in Added, the one taken away in Removed, a changed file in Changed")
    func allowRowsNewAndRemovedPermissions() {
        let rows = AutomationsPage.allowRows(
            request(
                changes: [.init(path: "automation.json", kind: .changed)],
                runs: [allowed(.tool, "logs.search"), added(.tool, "prod.exec")],
                removed: [.init(kind: .secretFrom, value: "ZABBIX")]
            ),
            home: nil
        )
        #expect(
            rows == [
                .init("tool prod.exec", in: .added),
                .init("secret from ZABBIX", in: .removed),
                .init("automation.json", in: .changed),
            ]
        )
    }

    @Test(
        "New commands are one Commands row in Added, the agent's own tools by their names; an empty group is left out"
    )
    func allowRowsBuiltInTools() {
        let rows = AutomationsPage.allowRows(
            request(
                changes: [.init(path: "automation.json", kind: .changed)],
                runs: [
                    allowed(.tool, "logs.search"),
                    added(.tool, "bash(git log)"),
                    added(.tool, "bash(git show)"),
                    added(.tool, "web-search"),
                    added(.tool, "prod.exec"),
                ]
            ),
            home: nil
        )
        #expect(
            rows == [
                .init("Commands: only git log, git show, writing only to data/", in: .added),
                .init("Web search", in: .added),
                .init("tool prod.exec", in: .added),
                .init("automation.json", in: .changed),
            ]
        )
        #expect(!rows.contains { $0.group == .removed })
    }

    @Test("A change of the commands is one row in Added with all they are now; with none left, Removed has what was")
    func allowRowsCommandsChange() {
        let json = AutomationFileChange(path: "automation.json", kind: .changed)
        let more = AutomationsPage.allowRows(
            request(
                changes: [json],
                runs: [
                    allowed(.tool, "bash(git log)"), allowed(.tool, "bash(git show)"), added(.tool, "bash(git diff)"),
                ]
            ),
            home: nil
        )
        #expect(
            more.first == .init("Commands: only git log, git show, git diff, writing only to data/", in: .added)
        )
        let fewer = AutomationsPage.allowRows(
            request(
                changes: [json],
                runs: [allowed(.tool, "bash(git log)")],
                removed: [.init(kind: .tool, value: "bash(git show)")]
            ),
            home: nil
        )
        #expect(
            fewer == [
                .init("Commands: only git log, writing only to data/", in: .added),
                .init("automation.json", in: .changed),
            ]
        )
        let any = AutomationsPage.allowRows(
            request(
                changes: [json],
                runs: [added(.tool, "bash")],
                removed: [.init(kind: .tool, value: "bash(git log)")]
            ),
            home: nil
        )
        #expect(
            any == [
                .init("Commands: any command, writing only to data/", in: .added),
                .init("automation.json", in: .changed),
            ]
        )
        let off = AutomationsPage.allowRows(
            request(
                changes: [json],
                runs: [allowed(.tool, "logs.search")],
                removed: [.init(kind: .tool, value: "bash(git log)"), .init(kind: .tool, value: "web-fetch")]
            ),
            home: nil
        )
        #expect(
            off == [
                .init("Commands: only git log, writing only to data/", in: .removed),
                .init("Web fetch", in: .removed),
                .init("automation.json", in: .changed),
            ]
        )
    }

    @Test("A new automation has nothing to compare with and shows all that runs in Added")
    func allowRowsNewAutomation() {
        let rows = AutomationsPage.allowRows(
            request(
                isNew: true,
                changes: [.init(path: "PROMPT.md", kind: .added)],
                runs: [
                    added(.tool, "logs.search"), added(.tool, "bash(git log)"), added(.tool, "subagents"),
                    added(.script, "scripts/a.py"),
                ]
            ),
            home: nil
        )
        #expect(
            rows == [
                .init("tool logs.search", in: .added),
                .init("Commands: only git log, writing only to data/", in: .added),
                .init("Subagents", in: .added), .init("script scripts/a.py", in: .added),
            ]
        )
    }

    @Test("Only automation.json changed: Changed names it; with nothing to name, all that runs without groups")
    func allowRowsNeverEmpty() {
        let runs = [allowed(.tool, "logs.search"), allowed(.tool, "bash")]
        #expect(
            AutomationsPage.allowRows(
                request(changes: [.init(path: "automation.json", kind: .changed)], runs: runs),
                home: nil
            )
                == [.init("automation.json", in: .changed)]
        )
        #expect(
            AutomationsPage.allowRows(request(runs: runs), home: nil)
                == [.init("tool logs.search"), .init("Commands: any command, writing only to data/")]
        )
    }

    @Test("A script with a line of what runs is shown once, by that line, in the group of how it differs")
    func allowRowsOneLineForAScript() {
        let rows = AutomationsPage.allowRows(
            request(
                changes: [
                    .init(path: "PROMPT.md", kind: .changed),
                    .init(path: "scripts/collect.py", kind: .changed),
                    .init(path: "scripts/gone.py", kind: .removed),
                    .init(path: "scripts/new.py", kind: .added),
                    .init(path: "scripts/remote.py", kind: .changed),
                ],
                runs: [
                    allowed(.tool, "prod.exec"),
                    allowed(.runFirst, "scripts/collect.py"),
                    allowed(.runAfter, "scripts/commit.py"),
                    allowed(.script, "scripts/remote.py"),
                    added(.script, "scripts/new.py"),
                ],
                removed: [.init(kind: .script, value: "scripts/gone.py")]
            ),
            home: nil
        )
        #expect(
            rows == [
                .init("script scripts/new.py", in: .added),
                .init("script scripts/gone.py", in: .removed),
                .init("run first scripts/collect.py", in: .changed),
                .init("script scripts/remote.py", in: .changed),
                .init("PROMPT.md", in: .changed),
            ]
        )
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
        let own = AutomationsPage.ownTree(in: rows)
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
        let own = AutomationsPage.ownTree(in: rows)
        #expect(own.map(\.path) == ["PROMPT.md", "data", "scripts", "notes2.txt", "notes10.txt"])
    }

    @Test("A folder is collapsed until opened; collapsing keeps the open file and moves the light onto the folder")
    func folderCollapses() {
        let state = AutomationsPageState()
        let own = AutomationsPage.ownTree(in: rows)
        func shown() -> [String] { state.shownRows(of: own, skill: nil, in: "a").map(\.node.path) }
        func lit() -> String? { state.litFile(in: "a") }
        state.expanded.insert("a")
        #expect(state.isCollapsed(folder: "data", in: "a"))
        #expect(shown() == ["PROMPT.md", "data", "scripts", "notes2.txt", "notes10.txt"])

        state.toggle(folder: "data", in: "a")
        state.toggle(folder: "scripts", in: "a")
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
        func lit() -> String? { state.litFile(in: "a") }
        let key = AutomationsPageState.skillKey("a", "read-logs")
        let folder = "skills/read-logs/scripts"
        state.expanded.formUnion(["a", key])
        state.toggle(folder: "scripts", in: "a")
        state.toggle(folder: folder, in: "a")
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

    @Test("⌫ deletes only the row lit: a collapsed folder or parent lit in the file's place deletes nothing")
    func deleteKeyFollowsTheLight() {
        let state = AutomationsPageState()
        let key = AutomationsPageState.skillKey("a", "s")
        state.expanded.formUnion(["a", key])

        // An automation has no ⌫.
        state.select(slug: "a")
        #expect(state.rowToDelete == nil)

        for folder in ["data", "data/deep", "skills/s/scripts"] { state.toggle(folder: folder, in: "a") }
        state.open(file: "data/deep/seen.txt", in: "a")
        #expect(state.rowToDelete == .file("data/deep/seen.txt"))
        state.toggle(folder: "data", in: "a")
        #expect(state.rowToDelete == nil)
        state.toggle(folder: "data", in: "a")
        state.toggle(folder: "data/deep", in: "a")
        #expect(state.rowToDelete == nil)
        state.toggle(folder: "data/deep", in: "a")
        state.expanded.remove("a")
        #expect(state.isAutomationLit("a"))
        #expect(state.rowToDelete == nil)
        state.expanded.insert("a")
        state.open(file: AutomationsPage.promptFile, in: "a")
        #expect(state.rowToDelete == nil)

        state.open(file: "scripts/count.sh", ofSkill: "s", in: "a")
        #expect(state.rowToDelete == .file("skills/s/scripts/count.sh"))
        state.toggle(folder: "skills/s/scripts", in: "a")
        #expect(state.rowToDelete == nil)
        state.toggle(folder: "skills/s/scripts", in: "a")
        state.expanded.remove(key)
        #expect(state.isSkillLit("s", in: "a"))
        #expect(state.rowToDelete == nil)

        // A click selects the skill: then the row lit is the row that goes.
        state.select(skill: "s", in: "a")
        #expect(state.rowToDelete == .skill("s"))
        // Its automation collapsed, no row shows the skill: nothing goes.
        state.expanded.remove("a")
        #expect(state.rowToDelete == nil)
        state.expanded.insert("a")
        state.expanded.insert(key)
        state.open(file: AutomationSkillFile.fileName, ofSkill: "s", in: "a")
        #expect(state.rowToDelete == nil)
    }

    @Test(
        "A file's path is refused for what the line under it says, with the owner's word",
        arguments: [
            ("PROMPT.md", false, "the automation already has PROMPT.md"),
            ("prompt.md", false, "the automation already has prompt.md"),
            ("automation.json", false, "“automation.json” cannot be a file of the automation"),
            ("skills/x.md", false, "“skills/x.md” cannot be a file of the automation"),
            ("../x", false, "“../x” cannot be a file of the automation"),
            ("data/../x", false, "“data/../x” cannot be a file of the automation"),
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

    @Test("Tasks at once offers 1 to 10, the default 3 marked, each picking its number")
    func tasksAtOnceChoices() {
        let options = AutomationsPage.tasksAtOnceOptions
        #expect(options.map(\.label) == (1...10).map { "\($0)" })
        #expect(options.compactMap { Int($0.id) } == Array(Automation.tasksAtOnceRange))
        #expect(options.filter { $0.note != nil }.map(\.id) == ["\(Automation.defaultTasksAtOnce)"])
        #expect(options.first { $0.note != nil }?.note == "default")
        #expect(Automation.defaultTasksAtOnce == 3)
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
            turnedOn: ["logs.old", "bash", "bash(git log)", "web-search", "web-fetch", "subagents", "gone.tool"]
        )
        #expect(groups.map(\.name) == ["logs", "prod", "TOKEN", "gone"])
        #expect(groups[2].variable == "TOKEN" && groups[2].tools.map(\.name) == ["secret(TOKEN)"])
        #expect(groups[0].tools.map(\.name) == ["logs.search", "logs.old"])
        #expect(groups[0].tools[0].about == "Finds")
        #expect(groups[1].tools.map(\.name) == ["prod.exec", "prod.download", "prod.upload"])
        #expect(groups[1].tools.map(\.about) == ["Run a command on h", "Download a file from h", "Upload a file to h"])
        let failed = AutomationsPage.toolGroups(
            connections: [logs],
            statuses: ["logs": .failed(reason: "no")],
            turnedOn: ["logs.search"]
        )
        #expect(failed.first?.failed == true)
    }

    @Test("A connection not in Connections fails the automation without a cause and hides the next run")
    func missingConnectionState() {
        let state = AutomationsPage.rowState(
            of: entry(),
            mode: .always,
            running: nil,
            lastRun: nil,
            stopReason: "connection TOKEN deleted",
            missingConnections: ["TOKEN"]
        )
        #expect(state == AutomationRowState(dot: .error, line: "failed", word: "failed", tone: .error))
        #expect(!AutomationsPage.showsNext(of: entry(), mode: .always, missingConnections: ["TOKEN"]))
        #expect(AutomationsPage.showsNext(of: entry(), mode: .always, missingConnections: []))
        #expect(AutomationsPage.missingWords([]) == nil)
        #expect(AutomationsPage.missingWords(["TOKEN"]) == "TOKEN is missing")
        #expect(AutomationsPage.missingWords(["TOKEN", "logs"]) == "TOKEN and logs are missing")
    }

    @Test("A missing connection's group is named by it, first among the connections, marked missing")
    func toolGroupsMissing() {
        let chats = Connection(name: "chats", kind: .mcpStdio(MCPStdioServer(command: "/bin/sh")))
        let groups = AutomationsPage.toolGroups(
            connections: [chats],
            statuses: [:],
            turnedOn: ["chats.read", "secret(SELF_ZABBIX_TOKEN)", "prod.exec", "prod.upload"],
            missing: ["SELF_ZABBIX_TOKEN", "prod"]
        )
        #expect(groups.map(\.name) == ["SELF_ZABBIX_TOKEN", "prod", "chats"])
        #expect(groups.map(\.isMissing) == [true, true, false])
        #expect(groups[0].blockedWords == "missing")
        #expect(groups[0].variable == "SELF_ZABBIX_TOKEN")
        #expect(groups[0].tools.map(\.name) == ["secret(SELF_ZABBIX_TOKEN)"])
        #expect(groups[1].variable == nil)
        #expect(groups[1].tools.map(\.name) == ["prod.exec", "prod.upload"])

        let unticked = AutomationsPage.toolGroups(
            connections: [chats],
            statuses: [:],
            turnedOn: ["chats.read"],
            missing: []
        )
        #expect(unticked.map(\.name) == ["chats"])
    }

    @Test("Add connection for a missing one opens with its name, its folder while there, and its kind")
    func addDraftForMissing() {
        func group(_ name: String, _ tools: [String], variable: String? = nil) -> AutomationToolGroup {
            AutomationToolGroup(
                name: name,
                tools: tools.map { AutomationToolGroup.Tool(name: $0, about: "") },
                isMissing: true,
                variable: variable
            )
        }
        let secret = AutomationsPage.addDraft(
            forMissing: group("SELF_ZABBIX_TOKEN", ["secret(SELF_ZABBIX_TOKEN)"], variable: "SELF_ZABBIX_TOKEN"),
            folders: []
        )
        #expect(secret.mode == .secret && secret.name == "SELF_ZABBIX_TOKEN" && secret.folder == nil)
        let inFolder = AutomationsPage.addDraft(
            forMissing: group("primrose.DB", ["secret(primrose.DB)"], variable: "DB"),
            folders: ["primrose"]
        )
        #expect(inFolder.folder == "primrose" && inFolder.name == "DB")
        let server = AutomationsPage.addDraft(forMissing: group("prod", ["prod.exec", "prod.download"]), folders: [])
        #expect(server.mode == .ssh && server.name == "prod")
        let mcp = AutomationsPage.addDraft(forMissing: group("logs", ["logs.search"]), folders: [])
        #expect(mcp.mode == .mcp && mcp.name == "logs")
    }

    @Test("A connection of a folder bound to another project offers nothing; one still on shows, marked as its")
    func toolGroupsBoundElsewhere() {
        let landing = Connection(name: "primrose.landing", kind: .ssh(SSHServer(host: "l", user: "u", key: .stored)))
        let prod = Connection(name: "primrose.prod", kind: .ssh(SSHServer(host: "p", user: "u", key: .stored)))
        let tracker = Connection(name: "tracker", kind: .ssh(SSHServer(host: "t", user: "u", key: .stored)))
        let groups = AutomationsPage.toolGroups(
            connections: [tracker, landing, prod],
            statuses: [:],
            turnedOn: ["primrose.landing.exec"],
            folders: ["primrose"],
            boundElsewhere: ["primrose.landing": "Primrose", "primrose.prod": "Primrose"]
        )
        #expect(groups.map(\.name) == ["tracker", "primrose.landing"])
        #expect(groups[0].onlyFor == nil)
        #expect(groups[1].onlyFor == "Primrose")
        #expect(groups[1].blockedWords == "Primrose only")
        #expect(groups[1].tools.map(\.name) == ["primrose.landing.exec"])
        // Bound to no one, it is not the project's either.
        let unbound = AutomationsPage.toolGroups(
            connections: [tracker],
            statuses: [:],
            turnedOn: ["tracker.exec"],
            boundElsewhere: ["tracker": ""]
        )
        #expect(unbound.first?.blockedWords == "not bound")
        #expect(groups[1].tools[0].about == "Run a command on l")

        let off = AutomationsPage.toolGroups(
            connections: [tracker, landing],
            statuses: [:],
            turnedOn: [],
            folders: ["primrose"],
            boundElsewhere: ["primrose.landing": "Primrose"]
        )
        #expect(off.map(\.name) == ["tracker"])
    }

    @Test("Commands reads off, any command, or only a list, in the order the automation names them")
    func commandsState() {
        #expect(AutomationsPage.commands(in: ["logs.search"]) == .off)
        #expect(AutomationsPage.commands(in: ["bash", "logs.search"]) == .any)
        let list = ["bash(git show)", "web-search", "bash(git log)"]
        #expect(AutomationsPage.commands(in: list) == .only(["git show", "git log"]))
        #expect(AutomationsPage.commands(in: ["bash(git log; rm x)"]) == .off)
    }

    @Test("A click on Commands turns off any command or a list, and turns on any command only from off")
    func commandsClick() {
        #expect(AutomationsPage.togglingCommands(in: ["logs.search"]) == ["logs.search", "bash"])
        #expect(AutomationsPage.togglingCommands(in: ["bash", "logs.search"]) == ["logs.search"])
        #expect(
            AutomationsPage.togglingCommands(in: ["bash(git log)", "web-search", "bash(git show)"]) == ["web-search"]
        )
    }

    @Test("× takes one command out of the list; the last one gone turns Commands off")
    func commandsRemove() {
        let two = ["bash(git log)", "web-search", "bash(git show)"]
        let one = AutomationsPage.removing(command: "git log", from: two)
        #expect(one == ["web-search", "bash(git show)"])
        #expect(AutomationsPage.commands(in: one) == .only(["git show"]))
        let none = AutomationsPage.removing(command: "git show", from: one)
        #expect(none == ["web-search"])
        #expect(AutomationsPage.commands(in: none) == .off)
    }

    @Test("Built-in counts its four rows; its box turns all on, a list staying a list, or all off when all are on")
    func builtInClick() {
        #expect(AutomationsPage.builtInCount(in: []) == 0)
        #expect(AutomationsPage.builtInCount(in: ["bash(git log)", "bash(git show)", "web-fetch"]) == 2)

        let fromOff = AutomationsPage.togglingBuiltIn(in: ["logs.search"])
        #expect(fromOff == ["logs.search", "bash", "web-search", "web-fetch", "subagents"])
        #expect(AutomationsPage.builtInCount(in: fromOff) == 4)

        let fromList = AutomationsPage.togglingBuiltIn(in: ["bash(git log)", "web-fetch"])
        #expect(fromList == ["bash(git log)", "web-fetch", "web-search", "subagents"])
        #expect(AutomationsPage.commands(in: fromList) == .only(["git log"]))

        #expect(AutomationsPage.togglingBuiltIn(in: fromList + ["logs.search"]) == ["logs.search"])
    }

    @Test("Tools counts the rows turned on: a list of commands is the one row Commands")
    func toolRowsOn() {
        #expect(AutomationsPage.toolRowsOn(in: []) == 0)
        #expect(AutomationsPage.toolRowsOn(in: ["bash(git log)", "bash(git show)", "logs.search"]) == 2)
        #expect(AutomationsPage.toolRowsOn(in: ["bash", "web-search", "drakkar.start_task"]) == 3)
    }

    @Test("A row that is gone gives the selection to the first one, collapsed")
    func settles() {
        let state = AutomationsPageState()
        state.select(slug: "gone")
        state.settle(on: [entry()])
        #expect(state.selection == .automation(slug: "a"))
        #expect(!state.expanded.contains("a"))
        state.settle(on: [])
        #expect(state.selection == nil)
    }

    @Test("A row shows its settings, General for an automation; a file shows alone")
    func rowAndFile() {
        let state = AutomationsPageState()
        state.expanded.insert("a")
        state.select(slug: "a")
        state.section = .runs
        state.openRun = UUID()

        state.open(file: "data/seen.txt", in: "a")
        #expect(state.isFileRowLit)
        #expect(state.openRun == nil)
        #expect(state.litFile(in: "a") == "data/seen.txt")
        #expect(!state.isAutomationLit("a"))

        state.select(slug: "a")
        #expect(!state.isFileRowLit)
        #expect(state.section == .general)
        #expect(state.litFile(in: "a") == nil)
        #expect(state.isAutomationLit("a"))

        state.open(file: "scripts/count.sh", ofSkill: "read-logs", in: "a")
        #expect(state.selection == .skill(slug: "a", name: "read-logs"))
        #expect(state.litFile(in: "a") == "skills/read-logs/scripts/count.sh")
        state.openRun = UUID()
        state.select(skill: "read-logs", in: "a")
        #expect(!state.isFileRowLit)
        #expect(state.openRun == nil)
        #expect(state.isSkillLit("read-logs", in: "a"))
    }

    private static func rowsOf(_ paths: [String]) -> [AutomationFileRow] {
        paths.map { AutomationFileRow(path: $0, isExecutable: false) }
    }

    @Test("An open file gone from the new list gives way to its parent's settings, however it went")
    func openFileGone() {
        let state = AutomationsPageState()
        state.select(slug: "a")
        state.section = .runs
        state.open(file: "data/seen.txt", in: "a")

        // Another automation's list changes nothing here, nor does a list that still holds the file.
        state.keep(files: Self.rowsOf(["PROMPT.md"]), of: "b")
        #expect(state.openFile == "data/seen.txt")
        state.keep(files: Self.rowsOf(["PROMPT.md", "data/seen.txt"]), of: "a")
        #expect(state.openFile == "data/seen.txt")
        #expect(state.section == .runs)

        state.keep(files: Self.rowsOf(["PROMPT.md"]), of: "a")
        #expect(state.openFile == nil)
        #expect(state.section == .general)
        #expect(state.selection == .automation(slug: "a"))
        #expect(state.isAutomationLit("a"))

        let skill = Self.rowsOf(["PROMPT.md", "skills/s/SKILL.md", "skills/s/notes.md"])
        state.keep(files: skill, of: "a")
        state.open(file: "notes.md", ofSkill: "s", in: "a")
        state.keep(files: skill, of: "a")
        #expect(state.openFile == "notes.md")
        state.keep(files: Self.rowsOf(["PROMPT.md", "skills/s/SKILL.md"]), of: "a")
        #expect(state.openFile == nil)
        #expect(state.selection == .skill(slug: "a", name: "s"))

        // The skill itself gone: the automation's settings.
        state.open(file: "SKILL.md", ofSkill: "s", in: "a")
        state.keep(files: Self.rowsOf(["PROMPT.md"]), of: "a")
        #expect(state.selection == .automation(slug: "a"))
        #expect(state.openFile == nil)
    }

    @Test("A right click keeps what shows, on any row: only a click moves it")
    func menuKeepsWhatShows() {
        let state = AutomationsPageState()
        state.select(slug: "a")

        // Whatever shows stays, on this automation or any other row.
        let run = UUID()
        state.section = .runs
        state.openRun = run
        state.problem = "Couldn’t save"
        state.menuOpens()
        #expect(state.selection == .automation(slug: "a"))
        #expect(state.section == .runs)
        #expect(state.openRun == run)
        #expect(state.problem == "Couldn’t save")

        state.open(file: "notes.md", ofSkill: "s", in: "a")
        state.menuOpens()
        #expect(state.selection == .skill(slug: "a", name: "s"))
        #expect(state.openFile == "notes.md")
    }

    @Test("⌫ under an open menu deletes only the menu's own row, when it is also the row lit")
    func deleteKeyUnderMenu() {
        let state = AutomationsPageState()
        state.expanded.formUnion(["a", AutomationsPageState.skillKey("a", "s")])
        let menu = { (target: AutomationContextMenu.Target) in
            AutomationContextMenu(slug: "a", target: target, point: .zero)
        }

        state.open(file: "notes.md", in: "a")
        #expect(state.rowToDelete == .file("notes.md"))
        state.contextMenu = menu(.automation)
        #expect(state.rowToDeleteUnderMenu == nil)
        state.contextMenu = menu(.file("notes.md"))
        #expect(state.rowToDeleteUnderMenu == .file("notes.md"))

        state.open(file: "notes.md", ofSkill: "s", in: "a")
        #expect(state.rowToDelete == .file("skills/s/notes.md"))
        state.contextMenu = menu(.skill("s"))
        #expect(state.rowToDeleteUnderMenu == nil)

        state.select(skill: "s", in: "a")
        #expect(state.rowToDeleteUnderMenu == .skill("s"))
    }

    @Test("A name opens in sight: its rows and folders show, it types from the folder, a rename from the file's")
    func namingShowsRows() {
        let state = AutomationsPageState()

        state.startNaming(in: "a", skill: nil, folder: "data/old")
        #expect(state.naming?.slug == "a")
        #expect(state.naming?.folder == "data/old")
        #expect(state.naming?.path == nil)
        #expect(state.naming?.name == "")
        #expect(state.expanded.contains("a"))
        #expect(!state.isCollapsed(folder: "data/old", in: "a"))
        #expect(!state.isCollapsed(folder: "data", in: "a"))
        #expect(state.isCollapsed(folder: "scripts", in: "a"))

        #expect(state.isCollapsed(folder: "skills/s/docs", in: "a"))
        state.startNaming(in: "a", skill: "s", path: "docs/a.md")
        #expect(state.naming?.folder == "docs")
        #expect(state.naming?.path == "docs/a.md")
        #expect(state.naming?.name == "a.md")
        #expect(state.expanded.contains(AutomationsPageState.skillKey("a", "s")))
        #expect(!state.isCollapsed(folder: "skills/s/docs", in: "a"))

        // What is shown does not change while a name is typed.
        state.select(slug: "a")
        state.section = .tools
        state.startNaming(in: "a", skill: nil)
        #expect(state.section == .tools)
        #expect(state.selection == .automation(slug: "a"))
    }

    @Test("The name of a new file goes first in its folder, and after the main file at the root")
    func placeOfNewName() {
        let tree = AutomationsPage.ownTree(in: rows)
        let shown = FolderTreeNode.rows(of: tree) { _ in false }
        #expect(AutomationsPage.placeOfNewName(in: "", among: shown) == 1)
        let data = AutomationsPage.placeOfNewName(in: "data", among: shown)
        #expect(shown[data - 1].node.path == "data")
        let bare = FolderTreeNode.rows(of: FolderTreeNode.tree(of: ["notes.md"])) { _ in false }
        #expect(AutomationsPage.placeOfNewName(in: "", among: bare) == 0)
    }

    @Test("A path typed in a folder is checked whole: a free one passes, one taken and one that climbs do not")
    func typedPath() {
        let taken = ["PROMPT.md", "data/seen.txt"]
        func problem(_ typed: String, in folder: String) -> String? {
            AutomationsPage.fileNameProblem(
                FolderTreeNode.join(folder, typed),
                renaming: nil,
                taken: taken,
                skill: false
            )
        }
        #expect(problem("new.md", in: "data") == nil)
        #expect(problem("deep/new.md", in: "data") == nil)
        #expect(problem("seen.txt", in: "data") == "the automation already has data/seen.txt")
        #expect(problem("../x", in: "") == "“../x” cannot be a file of the automation")
        #expect(problem("../../x", in: "data") == "“data/../../x” cannot be a file of the automation")
        #expect(problem("/x", in: "data") == "“data//x” cannot be a file of the automation")
    }

    @Test("The menus name what the row can do; a file that must stay can't go")
    func menus() {
        let labels = { (target: AutomationContextMenu.Target) in
            SettingsAutomationsPage.items(of: target).map(\.label)
        }
        #expect(labels(.automation) == ["Run now", "New file", "New skill", "Rename", "Reveal in Finder", "Delete"])
        #expect(labels(.skill("s")) == ["New file", "Rename", "Duplicate", "Reveal in Finder", "Delete"])
        #expect(labels(.folder("data")) == ["New file", "Reveal in Finder"])
        #expect(labels(.file("notes.md")) == ["New file", "Rename", "Reveal in Finder", "Delete"])
        let prompt = SettingsAutomationsPage.items(of: .file("PROMPT.md"))
        #expect(prompt.first { $0.id == "rename" }?.isEnabled == false)
        #expect(prompt.first { $0.id == "delete" }?.note == "always here")
        let skillFile = SettingsAutomationsPage.items(of: .file("skills/s/SKILL.md"))
        #expect(skillFile.first { $0.id == "delete" }?.note == "the skill itself")
        #expect(SettingsAutomationsPage.items(of: .file("notes.md")).allSatisfy { $0.isEnabled })
    }

    @Test("Run now in an automation's menu goes inactive when its button does, and only there")
    func runNowInMenu() {
        let runNow = { (canRun: Bool) in
            SettingsAutomationsPage.items(of: .automation, canRunNow: canRun).first { $0.id == "runNow" }
        }
        #expect(runNow(true)?.isEnabled == true)
        let running = SettingsAutomationsPage.items(of: .automation, canRunNow: false, isRunning: true)
        #expect(running.first?.id == "stop" && running.first?.isEnabled == true)
        #expect(!running.contains { $0.id == "runNow" })
        #expect(runNow(false)?.isEnabled == false)
        #expect(SettingsAutomationsPage.items(of: .skill("s"), canRunNow: true).allSatisfy { $0.id != "runNow" })
    }

    @Test("A run's live output is red only in the part of a line marked as an error")
    func liveOutputErrorPart() {
        let text = AutomationLiveOutput.text(of: [
            RunOutputLine("session started", kind: .sessionStart),
            RunOutputLine("API response: ", error: "403 network_edge_blocked"),
            RunOutputLine("API response: 529"),
        ])
        #expect(String(text.characters) == "session started\nAPI response: 403 network_edge_blocked\nAPI response: 529")
        let red = text.runs.filter { $0.foregroundColor == Theme.Color.statusError.color }
        #expect(red.map { String(text[$0.range].characters) } == ["403 network_edge_blocked"])
    }

    @Test("Live output shows a last line without a line break when the run ends, and says so when its stream breaks")
    func liveOutputEnds() async {
        func shown(_ chunks: [String], breaks: Bool) async -> [String] {
            let stream = AsyncThrowingStream<Data, any Error> { continuation in
                for chunk in chunks { continuation.yield(Data(chunk.utf8)) }
                continuation.finish(throwing: breaks ? CocoaError(.fileReadUnknown) : nil)
            }
            var lines: [RunOutputLine] = []
            await AutomationLiveOutput.follow(stream) { line in
                [RunOutputLine(String(bytes: line, encoding: .utf8) ?? "")]
            } show: {
                lines += $0
            }
            return lines.map(\.text)
        }

        #expect(await shown(["one\ntw", "o"], breaks: false) == ["one", "two"])
        #expect(
            await shown(["one\ntw"], breaks: true)
                == ["one", "tw", "Live output stopped: the run's output can't be read now"]
        )
    }
}
