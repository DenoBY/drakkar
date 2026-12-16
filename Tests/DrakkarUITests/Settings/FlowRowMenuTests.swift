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

    private static let flow = Flow(
        slug: "f",
        name: "F",
        lines: [
            FlowLine(id: "rule", title: "Rule", kind: .rule(text: "x")),
            FlowLine(id: "folder", title: "Folder", kind: .skill(FlowSkill(name: "folder", when: "", body: ""))),
            FlowLine(
                id: "single",
                title: "Single",
                kind: .skill(FlowSkill(name: "single", when: "", body: "", isFolder: false))
            ),
        ],
        sets: [FlowSet(id: "swift", name: "Swift"), FlowSet(id: "blank", name: "")]
    )

    private func labels(_ target: FlowContextMenu.Target) -> [String] {
        SettingsFlowsPage.contextItems(target, in: Self.flow, dialect: ClaudeFlowDialect()).map(\.label)
    }

    @Test("New file heads the menu of a skill folder only, under its own divider")
    func newFileOnSkillFolder() throws {
        #expect(labels(.line("folder")) == ["New file", "Rename", "Duplicate", "Reveal in Finder", "Delete"])
        let items = SettingsFlowsPage.contextItems(.line("folder"), in: Self.flow, dialect: ClaudeFlowDialect())
        #expect(items.map(\.startsSection) == [false, true, false, false, true])
        for line in ["rule", "single"] {
            #expect(labels(.line(line)) == ["Rename", "Duplicate", "Reveal in Finder", "Delete"])
        }
    }

    @Test("An action reads the same in every menu; … only where it asks for more")
    func menuLabels() {
        #expect(
            labels(.file(line: "folder", path: "a.md")) == [
                "New file", "Rename", "History", "Reveal in Finder", "Delete",
            ]
        )
        let main = SettingsFlowsPage.contextItems(
            .file(line: "folder", path: "SKILL.md"),
            in: Self.flow,
            dialect: ClaudeFlowDialect()
        )
        #expect(main.first { $0.id == "history" }?.isEnabled == true)
        #expect(main.map(\.startsSection) == [false, true, false, false, true])
        #expect(labels(.folder(line: "folder", path: "docs")) == ["New file", "Reveal in Finder"])
        let plugin = ClaudeFlowDialect().pluginKind
        #expect(
            labels(.set("swift")) == [
                "Rename", "Add to Swift", "Export as \(plugin)…", "Delete set", "Delete set and its lines…",
            ]
        )
        #expect(labels(.set("blank"))[1] == "Add to the set")
    }

    private func addToSet() throws -> [SettingsMenuItem] {
        let items = SettingsFlowsPage.contextItems(.set("swift"), in: Self.flow, dialect: ClaudeFlowDialect())
        return try #require(items.first { $0.label == "Add to Swift" }?.submenu)
    }

    @Test("Add to of a set's menu holds the kinds of + Add, Hook among them, but Set, as sets hold no sets")
    func addToSetItems() throws {
        let add = FlowAddMenu.items(header: "Add to F", product: "Claude Code", withSet: true)
        let kinds = add.filter { !$0.isHeader && $0.label != "Set" }
        #expect(try addToSet().map(\.label) == kinds.map(\.label))
        #expect(try addToSet().map(\.label).last == "Hook")
        #expect(try addToSet().allSatisfy { !$0.isHeader })
    }

    @Test("A line picked in Add to of a set's menu goes into that set, whatever is selected")
    func addToSetLands() throws {
        for item in try addToSet() {
            let state = FlowsPageState(reservedNames: ClaudeFlowDialect().reservedNames, dialect: ClaudeFlowDialect())
            state.select(.line("rule"))
            let row = SettingsFlowsPage.addInSet(item.id, "swift", of: "f", state: state)
            #expect(row == .line(FlowsPage.draftID), "\(item.label)")
            #expect(state.draft?.line.set == "swift", "\(item.label)")
        }
        let state = FlowsPageState(reservedNames: [], dialect: ClaudeFlowDialect())
        #expect(SettingsFlowsPage.addInSet("rename", "swift", of: "f", state: state) == nil)
        #expect(state.draft == nil)
    }

    @Test("Command when it finishes follows Role in + Add, greyed with a note without a role, never in a set's menu")
    func finishItem() throws {
        func item(hasRoles: Bool?) -> SettingsMenuItem? {
            let items = FlowAddMenu.items(header: nil, product: "Claude Code", withSet: true, hasRoles: hasRoles)
            return items.first { $0.label == "Command when it finishes" }
        }
        let labels = FlowAddMenu.items(header: nil, product: "Claude Code", withSet: true, hasRoles: true).map(\.label)
        let role = try #require(labels.firstIndex(of: "Role"))
        #expect(labels[role + 1] == "Command when it finishes")
        #expect(item(hasRoles: true)?.isEnabled == true)
        #expect(item(hasRoles: true)?.note == nil)
        #expect(item(hasRoles: false)?.isEnabled == false)
        #expect(item(hasRoles: false)?.note == "add a role first")
        #expect(item(hasRoles: nil) == nil)
        #expect(try !addToSet().contains { $0.label == "Command when it finishes" })
    }

    @Test("Command when it finishes opens under the role given, in no set of its own; without a role it adds nothing")
    func finishLands() throws {
        let items = FlowAddMenu.items(header: nil, product: "Claude Code", withSet: true, hasRoles: true)
        let id = try #require(items.first { $0.label == "Command when it finishes" }?.id)
        let state = FlowsPageState(reservedNames: [], dialect: ClaudeFlowDialect())
        state.select(.set("swift"))
        #expect(FlowTreeView.add(id, to: "f", role: "worker", state: state) == .line(FlowsPage.draftID))
        #expect(
            state.draft?.line.kind == .roleDone(FlowRoleDone(role: "worker", command: "", timeLimit: .seconds(300)))
        )
        #expect(state.draft?.line.set == nil)
        let without = FlowsPageState(reservedNames: [], dialect: ClaudeFlowDialect())
        #expect(FlowTreeView.add(id, to: "f", state: without) == nil)
        #expect(without.draft == nil)
    }

    @Test("A line picked in + Add goes to the top level of the flow, with a set or a line of a set selected")
    func addButtonLands() {
        let items = FlowAddMenu.items(header: "Add to F", product: "Claude Code", withSet: true)
        for selection in [FlowSelection.set("swift"), .line("rule")] {
            for item in items where !item.isHeader && item.label != "Set" {
                let dialect = ClaudeFlowDialect()
                let state = FlowsPageState(reservedNames: dialect.reservedNames, dialect: dialect)
                state.select(selection)
                #expect(FlowTreeView.add(item.id, to: "f", state: state) == .line(FlowsPage.draftID), "\(item.label)")
                #expect(state.draft != nil, "\(item.label)")
                #expect(state.draft?.line.set == nil, "\(item.label)")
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
