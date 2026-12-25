import AppKit
import DrakkarModel
import DrakkarServices
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The menu of a row of Settings › Flows without a mouse")
struct FlowRowMenuTests {
    @Test("VoiceOver's Show Menu opens the row's menu near its bottom left and names the row")
    func showMenu() {
        let view = FlowRowMenuView(frame: NSRect(x: 0, y: 0, width: 200, height: 38))
        view.label = "Menu for Run swift test"
        var opened: [CGPoint] = []
        view.open = { opened.append($0) }
        #expect(view.isAccessibilityElement())
        #expect(view.accessibilityLabel() == "Menu for Run swift test")
        #expect(view.accessibilityPerformShowMenu())
        #expect(opened == [CGPoint(x: 40, y: 34)])
    }

    @Test("A left click passes to the row under it; nothing to open without a menu")
    func leftClickPasses() {
        let view = FlowRowMenuView(frame: NSRect(x: 0, y: 0, width: 200, height: 38))
        // No event is being handled: hit testing finds the row under the area, not the area.
        #expect(view.hitTest(NSPoint(x: 10, y: 10)) == nil)
        #expect(!view.accessibilityPerformShowMenu())
    }

    @Test("A menu opens below the pointer, above it when it does not fit, and keeps inside the page")
    func menuStaysOnPage() {
        let page = CGSize(width: 800, height: 600)
        let menu = CGSize(width: 220, height: 160)
        let edge = FlowsSettingsMetrics.menuEdge
        #expect(
            SettingsFlowsPage.contextOrigin(at: CGPoint(x: 100, y: 100), size: menu, in: page)
                == CGSize(width: 100, height: 100)
        )
        // The bottom row: up from the pointer.
        #expect(
            SettingsFlowsPage.contextOrigin(at: CGPoint(x: 100, y: 560), size: menu, in: page)
                == CGSize(width: 100, height: 400)
        )
        // Near the right edge: shifted left.
        #expect(
            SettingsFlowsPage.contextOrigin(at: CGPoint(x: 700, y: 100), size: menu, in: page)
                == CGSize(width: 800 - 220 - edge, height: 100)
        )
        // Too tall either way: from the top edge.
        let tall = CGSize(width: 220, height: 590)
        #expect(
            SettingsFlowsPage.contextOrigin(at: CGPoint(x: 100, y: 300), size: tall, in: page)
                == CGSize(width: 100, height: edge)
        )
    }

    private static let rule = FlowPlace(kind: .rule, name: "rule").path
    private static let skill = FlowPlace(kind: .skill, name: "folder").path
    private static let gate = FlowPlace(agent: .claude, kind: .hook, name: "gate").path
    private static let worker = FlowPlace(agent: .claude, kind: .subagent, name: "worker").path

    private static let flow = Flow(
        slug: "f",
        name: "F",
        lines: [
            FlowLine(FlowPlace(kind: .rule, name: "rule"), text: "x"),
            FlowLine(FlowPlace(kind: .skill, name: "folder"), text: ""),
            FlowLine(FlowPlace(agent: .claude, kind: .hook, name: "gate"), text: ""),
            FlowLine(FlowPlace(agent: .claude, kind: .subagent, name: "worker"), text: ""),
        ],
        groups: [FlowGroup(id: "swift", name: "Swift"), FlowGroup(id: "blank", name: "")]
    )

    private func labels(_ target: FlowContextMenu.Target) -> [String] {
        SettingsFlowsPage.contextItems(target, in: Self.flow).map(\.label)
    }

    @Test("New file heads the menu of a line with a folder only, under its own divider")
    func newFileOnFolder() {
        for line in [Self.skill, Self.gate] {
            #expect(labels(.line(line)) == ["New file", "Rename", "Duplicate", "Reveal in Finder", "Delete"])
            let items = SettingsFlowsPage.contextItems(.line(line), in: Self.flow)
            #expect(items.map(\.startsSection) == [false, true, false, false, true])
        }
        for line in [Self.rule, Self.worker] {
            #expect(labels(.line(line)) == ["Rename", "Duplicate", "Reveal in Finder", "Delete"])
        }
    }

    @Test("An action reads the same in every menu; … only where it asks for more")
    func menuLabels() {
        #expect(
            labels(.file(line: Self.skill, path: "a.md")) == [
                "New file", "Rename", "History", "Reveal in Finder", "Delete",
            ]
        )
        #expect(labels(.folder(line: Self.skill, path: "docs")) == ["New file", "Reveal in Finder"])
        #expect(
            labels(.set("swift")) == ["Rename", "Add to Swift", "Delete set", "Delete set and its lines…"]
        )
        #expect(labels(.set("blank"))[1] == "Add to the set")
    }

    @Test(
        "The file with a line's text has History, and no Rename or Delete of its own",
        arguments: [
            ("skills/folder", "SKILL.md", "the skill itself"), ("claude/hooks/gate", "hook.json", "the hook itself"),
        ]
    )
    func mainFile(line: String, path: String, note: String) {
        let main = SettingsFlowsPage.contextItems(.file(line: line, path: path), in: Self.flow)
        #expect(main.first { $0.id == "history" }?.isEnabled == true)
        #expect(main.map(\.startsSection) == [false, true, false, false, true])
        for id in ["rename", "delete"] {
            let item = main.first { $0.id == id }
            #expect(item?.isEnabled == false && item?.note == note, "\(id)")
        }
    }

    private func addToSet() throws -> [SettingsMenuItem] {
        let items = SettingsFlowsPage.contextItems(.set("swift"), in: Self.flow)
        return try #require(items.first { $0.label == "Add to Swift" }?.submenu)
    }

    @Test("Add to of a set's menu holds the kinds of + Add but Set, as sets hold no sets")
    func addToSetItems() throws {
        let add = FlowAddMenu.items(header: "Add to F", withSet: true)
        #expect(add.map(\.label) == ["Add to F", "Rule", "Skill", "Subagent", "Hook", "Set"])
        #expect(try addToSet().map(\.label) == ["Rule", "Skill", "Subagent", "Hook"])
        #expect(try addToSet().allSatisfy { !$0.isHeader })
    }

    @Test("A line picked in Add to of a set's menu goes into that set, whatever is selected")
    func addToSetLands() throws {
        for item in try addToSet() {
            let state = FlowsPageState(reservedNames: ClaudeFlowDialect().reservedNames, dialect: ClaudeFlowDialect())
            state.select(.line(Self.rule))
            let row = SettingsFlowsPage.addInSet(item.id, "swift", of: "f", state: state)
            let draft = try #require(state.draft?.line, "\(item.label)")
            #expect(row == .line(draft.id) && FlowsPage.isDraft(draft.id), "\(item.label)")
            #expect(draft.group == "swift", "\(item.label)")
        }
        let state = FlowsPageState(reservedNames: [], dialect: ClaudeFlowDialect())
        #expect(SettingsFlowsPage.addInSet("rename", "swift", of: "f", state: state) == nil)
        #expect(state.draft == nil)
    }

    @Test("A line picked in + Add goes to the top level of the flow, with a set or a line of a set selected")
    func addButtonLands() throws {
        let items = FlowAddMenu.items(header: "Add to F", withSet: true)
        for selection in [FlowSelection.set("swift"), .line(Self.rule)] {
            for item in items where !item.isHeader && item.label != "Set" {
                let dialect = ClaudeFlowDialect()
                let state = FlowsPageState(reservedNames: dialect.reservedNames, dialect: dialect)
                state.select(selection)
                let row = FlowTreeView.add(item.id, to: "f", state: state)
                let draft = try #require(state.draft?.line, "\(item.label)")
                #expect(row == .line(draft.id) && draft.group == nil, "\(item.label)")
                #expect(FlowsPage.kindLabel(of: draft) == item.label)
            }
        }
        let state = FlowsPageState(reservedNames: [], dialect: ClaudeFlowDialect())
        state.select(.set("swift"))
        let set = items.first { $0.label == "Set" }?.id ?? ""
        #expect(FlowTreeView.add(set, to: "f", state: state) == .set(FlowsPage.draftID))
        #expect(state.setDraft?.flow == "f")
    }

    @Test("The fields are as tall as they are, or as dragged, keeping the least on both sides of the border")
    func fieldsHeight() {
        let limits = FlowFieldsLimits(fields: 36, part: 124)
        #expect(limits.height(stored: nil, natural: 150, in: 500) == 150)
        #expect(limits.height(stored: 200, natural: 150, in: 500) == 200)
        // Too short a drag, and too long.
        #expect(limits.height(stored: 10, natural: 150, in: 500) == 36)
        #expect(limits.height(stored: 490, natural: 150, in: 500) == 376)
        // Many fields in a low window scroll, the editor keeps its room.
        #expect(limits.height(stored: nil, natural: 450, in: 500) == 376)
        // No room for both: the fields keep theirs.
        #expect(limits.height(stored: nil, natural: 150, in: 100) == 36)
    }
}
