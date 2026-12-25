import AppKit
import DrakkarModel
import DrakkarServices
import DrakkarState
import Foundation
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The keys of the trees of Settings › Automations and Flows")
struct SettingsTreeKeysTests {
    // MARK: - Automations

    private func automationState() -> AutomationsPageState {
        let state = AutomationsPageState()
        let paths = [
            "PROMPT.md", "data/deep/x.txt", "data/seen.txt", "notes.md", "skills/s/SKILL.md", "skills/s/docs/y.md",
        ]
        state.keep(files: paths.map { AutomationFileRow(path: $0, isExecutable: false) }, of: "a")
        state.expanded = ["a"]
        let open = ["data", "data/deep", "skills/s/docs"]
        state.expandedFolders = Set(open.map { AutomationsPageState.textKey("a", $0) })
        state.select(slug: "a")
        return state
    }

    private func press(_ keys: TreeKey..., in state: AutomationsPageState) {
        for key in keys { state.press(key, among: state.treeRows(of: "a")) }
    }

    private func litRow(_ state: AutomationsPageState) -> String? {
        state.currentRow(among: state.treeRows(of: "a"))
    }

    @Test("The rows go as the tree draws them, without what a collapsed row holds")
    func automationOrder() {
        let state = automationState()
        #expect(
            state.treeRows(of: "a").map(\.id) == [
                "automation/a", "file/a/PROMPT.md", "file/a/data", "file/a/data/deep", "file/a/data/deep/x.txt",
                "file/a/data/seen.txt", "file/a/notes.md", "skill/a/s",
            ]
        )
        #expect(state.treeRows(of: "a").map(\.nesting) == [0, 1, 1, 2, 3, 2, 1, 1])

        state.toggle(folder: "data/deep", in: "a")
        state.toggle(AutomationsPageState.skillKey("a", "s"))
        #expect(
            state.treeRows(of: "a").map(\.id) == [
                "automation/a", "file/a/PROMPT.md", "file/a/data", "file/a/data/deep", "file/a/data/seen.txt",
                "file/a/notes.md", "skill/a/s", "file/a/skills/s/SKILL.md", "file/a/skills/s/docs",
                "file/a/skills/s/docs/y.md",
            ]
        )

        state.toggle("a")
        #expect(state.treeRows(of: "a").map(\.id) == ["automation/a"])
    }

    @Test("↑↓ show each row as a click does and stop at the ends; a folder only takes the light")
    func automationUpAndDown() {
        let state = automationState()
        press(.up, in: state)
        #expect(state.selection == .automation(slug: "a"))
        #expect(state.openFile == nil)

        press(.down, in: state)
        #expect(state.openFile == "PROMPT.md")

        press(.down, in: state)
        #expect(state.openFile == "PROMPT.md")
        #expect(state.folderCursor == "file/a/data")
        #expect(litRow(state) == "file/a/data")
        #expect(!state.isLit(state.treeRows(of: "a")[1]))
        // A folder has no Delete: ⌫ must not take the file that shows.
        #expect(state.rowToDelete == nil)

        press(.down, .down, in: state)
        #expect(state.folderCursor == nil)
        #expect(state.openFile == "data/deep/x.txt")

        press(.down, .down, .down, in: state)
        #expect(state.selection == .skill(slug: "a", name: "s"))
        #expect(state.openFile == nil)
        press(.down, in: state)
        #expect(state.selection == .skill(slug: "a", name: "s"))
    }

    @Test("→ expands and then goes to the first row under; ← collapses and then goes to the parent")
    func automationLeftAndRight() {
        let state = automationState()
        state.open(file: "data/deep/x.txt", in: "a")

        press(.right, in: state)
        #expect(state.openFile == "data/deep/x.txt")

        press(.left, in: state)
        #expect(state.folderCursor == "file/a/data/deep")
        #expect(state.openFile == "data/deep/x.txt")

        press(.left, in: state)
        #expect(state.isCollapsed(folder: "data/deep", in: "a"))
        #expect(litRow(state) == "file/a/data/deep")

        press(.right, in: state)
        #expect(!state.isCollapsed(folder: "data/deep", in: "a"))
        press(.right, in: state)
        #expect(state.folderCursor == nil)
        #expect(state.openFile == "data/deep/x.txt")

        press(.left, .left, in: state)
        press(.left, in: state)
        #expect(state.folderCursor == "file/a/data")
        press(.left, .left, in: state)
        #expect(state.isCollapsed(folder: "data", in: "a"))
        #expect(state.selection == .automation(slug: "a"))
        #expect(state.openFile == nil)

        press(.left, in: state)
        #expect(!state.expanded.contains("a"))
        press(.left, in: state)
        #expect(state.selection == .automation(slug: "a"))
        press(.right, in: state)
        #expect(state.expanded.contains("a"))
    }

    @Test("↵ expands and collapses a row with rows under it and a folder, and does nothing on a file")
    func automationEnter() {
        let state = automationState()
        press(.enter, in: state)
        #expect(!state.expanded.contains("a"))
        press(.enter, in: state)
        #expect(state.expanded.contains("a"))

        state.select(skill: "s", in: "a")
        press(.enter, in: state)
        #expect(state.expanded.contains(AutomationsPageState.skillKey("a", "s")))

        state.open(file: "notes.md", in: "a")
        let shown = state.treeRows(of: "a")
        press(.enter, in: state)
        #expect(state.treeRows(of: "a") == shown)
        #expect(state.openFile == "notes.md")

        press(.up, .up, .up, .up, in: state)
        #expect(state.folderCursor == "file/a/data")
        press(.enter, in: state)
        #expect(state.isCollapsed(folder: "data", in: "a"))
        #expect(state.folderCursor == "file/a/data")
        // The last file the arrows passed on the way up stays on the screen.
        #expect(state.openFile == "data/deep/x.txt")
    }

    @Test("A skill's settings under its collapsed automation act from the automation's row")
    func automationStandIn() {
        let state = automationState()
        state.select(skill: "s", in: "a")
        state.toggle("a")
        #expect(litRow(state) == "automation/a")
        press(.enter, in: state)
        #expect(state.expanded.contains("a"))
        #expect(litRow(state) == "skill/a/s")
    }

    @Test("A name being typed takes a place in the tree but is no row to stand on")
    func automationNewName() {
        let state = automationState()
        state.startNaming(in: "a", skill: nil)
        let rows = state.treeRows(of: "a")
        #expect(rows[2].isNewName)
        state.open(file: "PROMPT.md", in: "a")
        state.startNaming(in: "a", skill: nil)
        state.press(.down, among: state.treeRows(of: "a"))
        #expect(state.folderCursor == "file/a/data")
    }

    @Test("A click on another row or a right click on a row ends the folder's light")
    func automationCursorEnds() {
        let state = automationState()
        state.open(file: "notes.md", in: "a")
        state.folderCursor = "file/a/data"
        state.menuOpens()
        #expect(state.folderCursor == nil)
        #expect(state.openFile == "notes.md")

        state.folderCursor = "file/a/data"
        state.open(file: "PROMPT.md", in: "a")
        #expect(state.folderCursor == nil)
    }

    // MARK: - Flows

    private static let flow = Flow(
        slug: "f",
        name: "F",
        lines: [
            FlowLine(FlowPlace(kind: .rule, name: "alone"), text: "y"),
            FlowLine(FlowPlace(agent: .claude, kind: .rule, name: "gated"), group: "review", text: "x"),
            FlowLine(FlowPlace(agent: .claude, kind: .subagent, name: "worker"), text: "y"),
        ],
        groups: [FlowGroup(id: "review", name: "Review")]
    )
    private static let alone = FlowSelection.line("rules/alone.md")
    private static let worker = FlowSelection.line("claude/agents/worker.md")
    private static let gated = FlowSelection.line("claude/rules/gated.md")
    private static let review = FlowSelection.group("review", in: .claude)

    private func flowRows(_ state: FlowsPageState) -> [FlowTreeRowModel] {
        FlowsPage.tree(of: Self.flow, agents: [.claude]).flatMap { section in
            FlowTreeRowModel.rows(of: section.rows) { state.isExpanded($0, in: "f") }
        }
    }

    private func press(_ keys: TreeKey..., in state: FlowsPageState) {
        for key in keys { state.press(key, among: flowRows(state), in: "f") }
    }

    @Test("Flows: ↑↓ go through the sections as one list and stop at the ends")
    func flowWalk() {
        let state = FlowsPageState(reservedNames: [])
        #expect(flowRows(state).map(\.node.selection) == [Self.alone, Self.worker, Self.review, Self.gated])
        #expect(flowRows(state).map(\.level) == [0, 0, 0, 1])
        state.select(Self.alone)
        press(.up, in: state)
        #expect(state.selection == Self.alone)
        press(.down, in: state)
        #expect(state.selection == Self.worker)
        press(.down, .down, .down, in: state)
        #expect(state.selection == Self.gated)
    }

    @Test("Flows: ← goes from a line to its group and collapses it, → opens it and goes in; ↵ does both on the group")
    func flowGroup() {
        let state = FlowsPageState(reservedNames: [])
        state.select(Self.gated)
        press(.left, in: state)
        #expect(state.selection == Self.review && flowRows(state).count == 4)
        press(.left, in: state)
        #expect(flowRows(state).count == 3)
        press(.right, in: state)
        #expect(state.selection == Self.review && flowRows(state).count == 4)
        press(.right, in: state)
        #expect(state.selection == Self.gated)
        press(.enter, in: state)
        #expect(state.selection == Self.gated && flowRows(state).count == 4)

        press(.left, .enter, in: state)
        #expect(flowRows(state).count == 3)
        // The collapsed group stands in for the line selected in it.
        state.select(Self.gated)
        press(.enter, in: state)
        #expect(flowRows(state).count == 4 && state.selection == Self.gated)
    }
}
