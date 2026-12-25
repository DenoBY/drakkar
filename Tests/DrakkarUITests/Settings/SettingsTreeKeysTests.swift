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
            FlowLine(FlowPlace(kind: .rule, name: "in-set"), group: "review", text: "x"),
            FlowLine(FlowPlace(kind: .rule, name: "alone"), text: "y"),
            FlowLine(
                FlowPlace(kind: .skill, name: "triage"),
                text: "y",
                files: [
                    FlowLineFile(path: "scripts/parse.py", data: Data("z\n".utf8), executable: true),
                    FlowLineFile(path: "notes.md", data: Data("n\n".utf8)),
                ]
            ),
        ],
        groups: [FlowGroup(id: "review", name: "Review")]
    )
    private static let inSet = "rules/in-set.md"
    private static let alone = "rules/alone.md"
    private static let triage = "skills/triage"

    private func flowState() -> FlowsPageState {
        let state = FlowsPageState(reservedNames: ClaudeFlowDialect().reservedNames, dialect: ClaudeFlowDialect())
        state.select(.set("review"))
        return state
    }

    private func flowRows(_ state: FlowsPageState) -> [FlowTreeRowModel] {
        FlowTreeRowModel.rows(
            of: FlowsPage.tree(of: Self.flow),
            isExpanded: { state.isExpanded($0, in: "f") }
        )
    }

    private func press(_ keys: TreeKey..., in state: FlowsPageState) {
        for key in keys { state.press(key, among: flowRows(state), in: "f") }
    }

    @Test("Flows: the keys walk the rows the tree draws, a folder only takes the light")
    func flowWalk() {
        let state = flowState()
        #expect(flowRows(state).map(\.id) == ["set/review", "line/rules/alone.md", "line/skills/triage"])

        press(.up, in: state)
        #expect(state.selection == .set("review"))
        press(.down, .down, in: state)
        #expect(state.selection == .line(Self.triage))
        press(.down, in: state)
        #expect(state.selection == .line(Self.triage))

        press(.right, in: state)
        #expect(state.selection == .line(Self.triage))
        #expect(
            flowRows(state).map(\.id) == [
                "set/review", "line/rules/alone.md", "line/skills/triage", "file/skills/triage/SKILL.md",
                "folder/skills/triage/scripts",
                "file/skills/triage/scripts/parse.py", "file/skills/triage/notes.md",
            ]
        )
        #expect(flowRows(state).map(\.nesting) == [0, 0, 0, 1, 1, 2, 1])

        press(.right, in: state)
        let main = FlowSelection.file(line: Self.triage, path: "SKILL.md")
        #expect(state.selection == main)

        press(.down, in: state)
        #expect(state.selection == main)
        #expect(state.folderCursor == "folder/skills/triage/scripts")
        let tree = FlowsPage.tree(of: Self.flow)
        let rows = flowRows(state)
        #expect(state.isLit(rows[4].node, in: "f"))
        #expect(!state.isLit(rows[3].node, in: "f"))
        // A folder has no Delete: ⌫ must not take the file that shows.
        #expect(state.rowToDelete(among: tree, in: "f") == nil)

        press(.right, in: state)
        #expect(state.selection == .file(line: Self.triage, path: "scripts/parse.py"))
        #expect(state.folderCursor == nil)

        press(.left, in: state)
        #expect(state.folderCursor == "folder/skills/triage/scripts")
        press(.left, in: state)
        #expect(!flowRows(state).contains { $0.id == "file/skills/triage/scripts/parse.py" })
        #expect(state.folderCursor == "folder/skills/triage/scripts")
        #expect(state.selection == .file(line: Self.triage, path: "scripts/parse.py"))
        press(.left, in: state)
        #expect(state.selection == .line(Self.triage))
        #expect(state.folderCursor == nil)
        press(.left, in: state)
        #expect(flowRows(state).count == 3)
        press(.left, in: state)
        #expect(state.selection == .line(Self.triage))
    }

    @Test("Flows: a row in a set goes back to the set with ←")
    func flowSet() {
        let state = flowState()
        press(.right, .right, in: state)
        #expect(state.selection == .line(Self.inSet))
        press(.left, in: state)
        #expect(state.selection == .set("review"))
    }

    @Test("Flows: ↵ expands and collapses a row with rows and a folder, and does nothing on a row without")
    func flowEnter() {
        let state = flowState()
        press(.enter, in: state)
        #expect(flowRows(state).map(\.id).contains("line/rules/in-set.md"))
        press(.enter, in: state)
        #expect(!flowRows(state).map(\.id).contains("line/rules/in-set.md"))

        state.select(.line(Self.alone))
        let shown = flowRows(state).map(\.id)
        press(.enter, in: state)
        #expect(flowRows(state).map(\.id) == shown)
        #expect(state.selection == .line(Self.alone))

        state.select(.line(Self.triage))
        press(.enter, in: state)
        press(.right, .down, in: state)
        #expect(state.folderCursor == "folder/skills/triage/scripts")
        press(.enter, in: state)
        #expect(!flowRows(state).map(\.id).contains("file/skills/triage/scripts/parse.py"))
        press(.enter, in: state)
        #expect(flowRows(state).map(\.id).contains("file/skills/triage/scripts/parse.py"))

        state.select(.file(line: Self.triage, path: "notes.md"))
        press(.enter, in: state)
        #expect(state.selection == .file(line: Self.triage, path: "notes.md"))
        #expect(flowRows(state).map(\.id).contains("file/skills/triage/notes.md"))
    }

    @Test("Flows: a collapsed row lit in place of the file open acts from there")
    func flowStandIn() {
        let state = flowState()
        state.select(.line(Self.triage))
        press(.enter, in: state)
        state.select(.file(line: Self.triage, path: "scripts/parse.py"))
        let folder = flowRows(state)[4].node
        state.toggle(folder, in: "f")
        #expect(state.isLit(folder, in: "f"))
        press(.down, in: state)
        #expect(state.selection == .file(line: Self.triage, path: "notes.md"))
    }

    // MARK: - The keys

    private func event(
        _ characters: String,
        code: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        isRepeat: Bool = false,
        in window: NSWindow?
    ) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: window?.windowNumber ?? 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: isRepeat,
            keyCode: code
        )
    }

    @Test("The tree hears its keys only while nothing is typed in, no menu is open and the press is in its window")
    func whoHearsTheKeys() {
        let view = TreeKeysView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        host.addSubview(view)
        let window = Bench.window(with: host, size: NSSize(width: 100, height: 100))
        defer { window.close() }
        view.isActive = true
        let up = "\u{F700}"
        func key(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], isRepeat: Bool = false)
            -> TreeKey?
        {
            event(characters, code: code, modifiers: modifiers, isRepeat: isRepeat, in: window).flatMap(view.key(of:))
        }

        #expect(key(up, 126) == .up)
        #expect(key("\r", 36) == .enter)
        #expect(key("\r", 76) == .enter)

        #expect(key("\r", 36, isRepeat: true) == nil)
        #expect(key("\r", 36, .command) == nil)
        #expect(key(up, 126, .shift) == nil)
        #expect(key("a", 0) == nil)
        #expect(event(up, code: 126, in: nil).flatMap(view.key(of:)) == nil)

        view.isActive = false
        #expect(key(up, 126) == nil)
        view.isActive = true

        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 50, height: 20))
        host.addSubview(text)
        window.makeFirstResponder(text)
        #expect(key(up, 126) == nil)
        #expect(key("\r", 36) == nil)
        window.makeFirstResponder(nil)
        #expect(key(up, 126) == .up)
    }
}
