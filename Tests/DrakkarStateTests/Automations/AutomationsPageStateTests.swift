import DrakkarCore
import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("What the tree of Settings › Automations shows and selects")
struct AutomationsPageStateTests {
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

    private static func rowsOf(_ paths: [String]) -> [AutomationFileRow] {
        paths.map { AutomationFileRow(path: $0, isExecutable: false) }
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
        state.open(file: "notes.md", in: "a")
        #expect(state.rowToDelete == .file("notes.md"))
        #expect(state.rowToDelete(underMenuOf: .automation) == nil)
        #expect(state.rowToDelete(underMenuOf: .file("notes.md")) == .file("notes.md"))

        state.open(file: "notes.md", ofSkill: "s", in: "a")
        #expect(state.rowToDelete == .file("skills/s/notes.md"))
        #expect(state.rowToDelete(underMenuOf: .skill("s")) == nil)

        state.select(skill: "s", in: "a")
        #expect(state.rowToDelete(underMenuOf: .skill("s")) == .skill("s"))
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
}
