import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The project choice: filter, light and keys")
struct ProjectChoiceListTests {
    private static let names = ["drakkar", "Primrose", "apex_lap", "rad-connector", "radar-reports", "Shop"]

    private static func projects(ticked: Set<String> = [], grey: Set<String> = []) -> [ProjectChoice] {
        names.map {
            ProjectChoice(id: "/p/\($0)", name: $0, isTicked: ticked.contains($0), isEnabled: !grey.contains($0))
        }
    }

    private static func several(grey: Set<String> = []) -> ProjectChoiceList {
        ProjectChoiceList(mode: .multiple(header: "BOUND TO"), projects: projects(grey: grey), pinned: nil)
    }

    private static func one(chosen: String?) -> ProjectChoiceList {
        ProjectChoiceList(
            mode: .single,
            projects: projects(ticked: chosen.map { [$0] } ?? []),
            pinned: ProjectChoice(id: "", name: "No project", isTicked: chosen == nil)
        )
    }

    @Test("Several opens with nothing lit, only the projects; one opens with the chosen lit, No project first")
    func opening() {
        let several = Self.several()
        #expect(several.lit == nil)
        #expect(several.rows.map(\.name) == Self.names)
        #expect(Self.one(chosen: "Shop").lit == "/p/Shop")
        let none = Self.one(chosen: nil)
        #expect(none.lit == "")
        #expect(none.rows.first?.name == "No project")
    }

    @Test("All projects stands over the projects of several, and the filter leaves it")
    func allProjectsFirst() {
        var list = ProjectChoiceList(
            mode: .multiple(header: "BOUND TO"),
            projects: Self.projects(),
            pinned: ProjectChoice(id: "*", name: "All projects")
        )
        #expect(list.rows.map(\.name) == ["All projects"] + Self.names)
        list.filter("shop")
        #expect(list.rows.map(\.name) == ["All projects", "Shop"])
        #expect(list.chosen?.name == "Shop")
    }

    @Test("The filter keeps names holding it, case aside; No project stays, the first match lit")
    func filter() {
        var several = Self.several()
        several.filter("RA")
        #expect(several.shown.map(\.name) == ["drakkar", "rad-connector", "radar-reports"])
        #expect(several.rows.map(\.name) == ["drakkar", "rad-connector", "radar-reports"])
        #expect(several.lit == "/p/drakkar")
        var one = Self.one(chosen: "Shop")
        one.filter("rad")
        #expect(one.rows.map(\.name) == ["No project", "rad-connector", "radar-reports"])
        #expect(one.lit == "/p/rad-connector")
    }

    @Test("Nothing matches: no project shown, nothing lit; the pinned row stays")
    func noMatch() {
        var one = Self.one(chosen: "Primrose")
        one.filter("zzz")
        #expect(one.shown.isEmpty)
        #expect(one.lit == nil)
        #expect(one.rows.map(\.name) == ["No project"])
    }

    @Test("A grey project is passed over by the first match and by the arrows")
    func greyPassedOver() {
        var several = Self.several(grey: ["rad-connector"])
        several.filter("rad")
        #expect(several.lit == "/p/radar-reports")
        several.move(by: -1)
        #expect(several.lit == "/p/radar-reports")
        several.move(by: 1)
        #expect(several.lit == "/p/radar-reports")
    }

    @Test("↓ from none lights the first row, ↑ the last; the arrows stop at the ends")
    func arrows() {
        var several = Self.several()
        several.move(by: 1)
        #expect(several.lit == "/p/drakkar")
        several.move(by: -1)
        #expect(several.lit == "/p/drakkar")
        var last = Self.several()
        last.move(by: -1)
        #expect(last.lit == "/p/Shop")
        last.move(by: 1)
        #expect(last.lit == "/p/Shop")
        var one = Self.one(chosen: nil)
        one.move(by: 1)
        #expect(one.lit == "/p/drakkar")
    }

    @Test("↵ takes the lit row, not a grey one and nothing while none is lit")
    func chosen() {
        var several = Self.several(grey: ["Shop"])
        #expect(several.chosen == nil)
        several.filter("shop")
        #expect(several.chosen == nil)
        several.filter("prim")
        #expect(several.chosen?.name == "Primrose")
    }

    @Test("Esc empties the filter and lights as on opening; with the filter empty it closes")
    func escape() {
        var one = Self.one(chosen: "Shop")
        one.filter("rad")
        let cleared = one.clearFilter()
        #expect(cleared)
        #expect(one.query.isEmpty)
        #expect(one.lit == "/p/Shop")
        let clearedAgain = one.clearFilter()
        #expect(!clearedAgain)
    }

    @Test("New ticks keep the filter, and the light while its row is shown")
    func update() {
        var several = Self.several()
        several.filter("rad")
        several.move(by: 1)
        several.update(projects: Self.projects(ticked: ["radar-reports"]), pinned: nil)
        #expect(several.query == "rad")
        #expect(several.lit == "/p/radar-reports")
        #expect(several.shown.filter(\.isTicked).map(\.name) == ["radar-reports"])
        several.update(projects: [], pinned: nil)
        #expect(several.lit == nil)
    }

    @Test("The match is the part of the name the filter finds, case aside")
    func match() throws {
        let name = "Primrose"
        let range = try #require(ProjectChoiceList.match(of: " MRO ", in: name))
        #expect(name[range] == "mro")
        #expect(ProjectChoiceList.match(of: "", in: name) == nil)
        #expect(ProjectChoiceList.match(of: "zz", in: name) == nil)
    }
}

@MainActor
@Suite("The project choice menu")
struct ProjectChoiceMenuTests {
    private let window = OffscreenWindow(size: NSSize(width: 900, height: 700))

    private static func subtree(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(subtree)
    }

    private static func choices(count: Int) -> [ProjectChoice] {
        (1...count).map { ProjectChoice(id: "/p/\($0)", name: "project-\($0)") }
    }

    private func show(
        _ mode: ProjectChoiceMode,
        projects: [ProjectChoice],
        pinned: ProjectChoice?,
        picked: @escaping (String) -> Void = { _ in }
    ) -> ProjectChoiceMenu {
        let menu = ProjectChoiceMenu(
            mode: mode,
            width: 260,
            choices: { (projects, pinned) },
            onPick: { picked($0.id) }
        )
        menu.show(in: window, anchor: NSRect(x: 300, y: 600, width: 60, height: 20), placement: .belowTrailing)
        menu.layoutSubtreeIfNeeded()
        return menu
    }

    private static func field(of menu: ProjectChoiceMenu) throws -> NSTextField {
        try #require(subtree(menu).compactMap { $0 as? NSTextField }.first { $0.isEditable })
    }

    private static func rows(of menu: ProjectChoiceMenu) -> [MenuRowView] {
        subtree(menu).compactMap { $0 as? MenuRowView }.filter { !$0.isHiddenOrHasHiddenAncestor }
            .sorted { $0.convert($0.bounds, to: menu).minY < $1.convert($1.bounds, to: menu).minY }
    }

    private static func type(_ text: String, in menu: ProjectChoiceMenu) throws {
        try field(of: menu).stringValue = text
        menu.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    }

    private static func press(_ selector: Selector, in menu: ProjectChoiceMenu) throws {
        _ = menu.control(try field(of: menu), textView: NSTextView(), doCommandBy: selector)
    }

    @Test("A project's row is as wide as the list, its note inside the menu")
    func rowsFitTheList() throws {
        let menu = show(.multiple(header: "BOUND TO"), projects: Self.choices(count: 3), pinned: nil)
        let scroll = try #require(Self.subtree(menu).compactMap { $0 as? NSScrollView }.first)
        let rows = Self.rows(of: menu).filter { $0.isDescendant(of: scroll) }
        #expect(rows.count == 3)
        #expect(rows.allSatisfy { $0.frame.width == 260 - DesignTokens.Space.s6 * 2 })
    }

    @Test("Ten projects in sight, the rest scroll; the field and BOUND TO stay outside the list, no row under it")
    func tenRowsScroll() throws {
        let menu = show(.multiple(header: "BOUND TO"), projects: Self.choices(count: 25), pinned: nil)
        let scroll = try #require(Self.subtree(menu).compactMap { $0 as? NSScrollView }.first)
        #expect(scroll.frame.height == Metrics.menuRowHeight * 10)
        #expect(Self.rows(of: menu).allSatisfy { $0.isDescendant(of: scroll) })
        #expect(menu.frame.height - scroll.frame.maxY < Metrics.menuRowHeight, "\(menu.frame) \(scroll.frame)")
        #expect(try Self.field(of: menu).placeholderAttributedString?.string == "Filter projects…")
        #expect(Self.subtree(menu).contains { $0 is MenuHeaderView })
        #expect(Self.rows(of: menu).allSatisfy { !$0.isLit })
    }

    @Test("The filter narrows the list and marks the match; nothing found reads No projects match")
    func filterRows() throws {
        let menu = show(
            .single,
            projects: [
                ProjectChoice(id: "/p/a", name: "apex_lap"), ProjectChoice(id: "/p/r", name: "radar-reports"),
                ProjectChoice(id: "/p/s", name: "Shop", isTicked: true),
            ],
            pinned: ProjectChoice(id: "", name: "No project")
        )
        #expect(Self.rows(of: menu).map(\.item.title) == ["No project", "apex_lap", "radar-reports", "Shop"])
        #expect(Self.rows(of: menu).filter(\.isLit).map(\.item.title) == ["Shop"])
        try Self.type("A", in: menu)
        #expect(Self.rows(of: menu).map(\.item.title) == ["No project", "apex_lap", "radar-reports"])
        let apex = try #require(Self.rows(of: menu).first { $0.item.title == "apex_lap" })
        #expect(apex.isLit)
        #expect(apex.item.titleLook.match.map { apex.item.title[$0] } == "a")
        try Self.type("zzz", in: menu)
        let rows = Self.rows(of: menu)
        #expect(rows.map(\.item.title) == ["No project", "No projects match"])
        #expect(rows.last?.isAccessibilityEnabled() == false)
    }

    @Test("Several: a click ticks and the menu stays; ↵ ticks the lit row")
    func severalStays() throws {
        var picked: [String] = []
        let menu = show(.multiple(header: "BOUND TO"), projects: Self.choices(count: 3), pinned: nil) {
            picked.append($0)
        }
        let second = try #require(Self.rows(of: menu).first { $0.item.title == "project-2" })
        #expect(second.accessibilityPerformPress())
        #expect(menu.superview != nil)
        try Self.type("3", in: menu)
        try Self.press(#selector(NSResponder.insertNewline(_:)), in: menu)
        #expect(picked == ["/p/2", "/p/3"])
        #expect(menu.superview != nil)
    }

    @Test("One: ↓ and ↵ pick the next row and close the menu")
    func onePicksAndCloses() throws {
        var picked: [String] = []
        let menu = show(
            .single,
            projects: Self.choices(count: 3),
            pinned: ProjectChoice(id: "", name: "No project", isTicked: true)
        ) { picked.append($0) }
        try Self.press(#selector(NSResponder.moveDown(_:)), in: menu)
        try Self.press(#selector(NSResponder.insertNewline(_:)), in: menu)
        #expect(picked == ["/p/1"])
        #expect(menu.superview == nil)
    }

    @Test("Esc empties the filter first, and the second Esc closes the menu")
    func escapeTwice() throws {
        var closed = false
        let menu = ProjectChoiceMenu(
            mode: .single,
            width: 300,
            choices: { (Self.choices(count: 3), ProjectChoice(id: "", name: "No project")) },
            onPick: { _ in }
        )
        menu.show(in: window, anchor: NSRect(x: 100, y: 600, width: 60, height: 20), placement: .belowLeading) {
            closed = true
        }
        try Self.type("2", in: menu)
        #expect(Self.rows(of: menu).count == 2)
        try Self.press(#selector(NSResponder.cancelOperation(_:)), in: menu)
        #expect(try Self.field(of: menu).stringValue.isEmpty)
        #expect(Self.rows(of: menu).count == 4)
        #expect(!closed)
        try Self.press(#selector(NSResponder.cancelOperation(_:)), in: menu)
        #expect(closed)
    }
}
