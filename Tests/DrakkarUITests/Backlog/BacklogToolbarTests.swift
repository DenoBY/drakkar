import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Testing

@testable import DrakkarState
@testable import DrakkarUI

/// The bar over the Backlog's list: its filter chips and their menus.
@MainActor
@Suite("The bar over the Backlog's list")
struct BacklogToolbarTests {
    /// A Backlog list on a real project, in a window that is never shown.
    private struct Bench {
        let folder: BenchProject
        /// Held here: the project's link to it is weak.
        let app: AppStore
        let controller: BacklogController
        let screen: BacklogListScreen
        let window: NSWindow

        var backlog: BacklogStore? { controller.backlog }
        var filters: BacklogScreen { controller.screen }

        /// The chip named `name`, shown or hidden.
        func chip(_ name: String) throws -> FilterChip {
            try #require(subtree(screen).compactMap { $0 as? FilterChip }.first { $0.name == name })
        }

        /// The names of the chips shown, left to right.
        var shownChips: [String] {
            subtree(screen).compactMap { $0 as? FilterChip }.filter { !$0.isHiddenOrHasHiddenAncestor }
                .sorted { $0.frame.minX < $1.frame.minX }.map(\.name)
        }

        /// The rows of the menu open in the window.
        var menuRows: [MenuRowView] {
            subtree(window.contentView ?? screen).compactMap { $0 as? MenuRowView }
        }

        /// Lays the screen out at `width`.
        func layOut(width: CGFloat) {
            screen.frame = NSRect(x: 0, y: 0, width: width, height: 600)
            screen.layoutSubtreeIfNeeded()
        }
    }

    /// Opens the Backlog of `folder` with tasks of these labels, Todo in their order.
    private func open(_ folder: BenchProject, labels: [BacklogLabel?]) async throws -> Bench {
        let project = folder.store
        let app = try #require(folder.app)
        let backlog = try #require(project.rootBacklog)
        await backlog.load()
        for (index, label) in labels.enumerated() {
            try backlog.add(title: "Task \(index + 1)", label: label)
        }
        let controller = BacklogController(project: project, hooks: nil)
        let screen = BacklogListScreen(controller: controller)
        let window = OffscreenWindow(size: NSSize(width: 1000, height: 600))
        let host = FlippedView(frame: NSRect(x: 0, y: 0, width: 1000, height: 600))
        window.contentView = host
        host.addSubview(screen)
        let bench = Bench(folder: folder, app: app, controller: controller, screen: screen, window: window)
        bench.layOut(width: 1000)
        return bench
    }

    @Test(
        "Closing a task over the whole area unfolds its group, on the same row; under a status filter it stays folded"
    )
    func closingUnfolds() async throws {
        let folder = try BenchProject(name: "closing", app: BenchProject.app)
        defer { folder.remove() }
        let bench = try await open(folder, labels: [nil, nil])
        try bench.backlog?.move(2, to: .done)
        let screen = bench.controller.screen

        bench.controller.open(2)
        screen.status = .done
        bench.controller.closeOpened()
        #expect(screen.folded == [.done])

        screen.status = nil
        bench.controller.open(2)
        bench.controller.closeOpened()
        #expect(screen.folded.isEmpty)
        screen.keepSelection(in: bench.controller.tasks)
        #expect(screen.selected == 2)
    }

    @Test("Moving the selected rows into folded Done selects the row below them, else the one above")
    func moveToFoldedDone() async throws {
        let folder = try BenchProject(name: "moving", app: BenchProject.app)
        defer { folder.remove() }
        let bench = try await open(folder, labels: [nil, nil, nil, nil])
        let screen = bench.controller.screen
        let rows = screen.rows(bench.controller.tasks).map(\.number)

        screen.selected = rows[0]
        screen.toggle(rows[1], in: bench.controller.tasks)
        bench.controller.move(bench.controller.selectedTasks.map(\.number), to: .done)
        #expect(screen.selected == rows[2])
        #expect(screen.selection == [rows[2]])

        screen.selected = rows[3]
        bench.controller.move([rows[3]], to: .done)
        #expect(screen.selected == rows[2])
    }

    @Test("A task over the whole area stays the selected one when a move hides it")
    func moveKeepsOpened() async throws {
        let folder = try BenchProject(name: "opened", app: BenchProject.app)
        defer { folder.remove() }
        let bench = try await open(folder, labels: [nil, nil])
        let number = bench.controller.screen.rows(bench.controller.tasks)[0].number
        bench.controller.open(number)
        bench.controller.move([number], to: .done)
        #expect(bench.controller.screen.selected == number)
        #expect(bench.controller.screen.opened == number)
    }

    @Test("Deleting the selected rows selects the row below them, else the one above")
    func deleteSelectsNeighbour() async throws {
        let folder = try BenchProject(name: "deleting", app: BenchProject.app)
        defer { folder.remove() }
        let bench = try await open(folder, labels: [nil, nil, nil, nil])
        let screen = bench.controller.screen
        let rows = screen.rows(bench.controller.tasks).map(\.number)

        screen.selected = rows[1]
        screen.extend(to: rows[2], in: bench.controller.tasks)
        bench.controller.delete(bench.controller.selectedTasks.map(\.number), in: nil)
        #expect(screen.selected == rows[3])
        #expect(!screen.isSeveral)

        bench.controller.delete([rows[3]], in: nil)
        #expect(screen.selected == rows[0])
    }

    @Test(
        "⌘C copies a line per selected task, in the order of the rows, to the mode's pasteboard; the notice counts them"
    )
    func copiesLines() async throws {
        let folder = try BenchProject(name: "copying", app: BenchProject.app)
        defer { folder.remove() }
        let bench = try await open(folder, labels: [nil, nil, nil])
        let board = NSPasteboard(name: NSPasteboard.Name("BacklogToolbarTests.copiesLines"))
        defer { board.releaseGlobally() }
        bench.controller.pasteboard = { board }
        let general = NSPasteboard.general.changeCount
        let screen = bench.controller.screen
        let rows = screen.rows(bench.controller.tasks)

        screen.selected = rows[2].number
        screen.toggle(rows[0].number, in: bench.controller.tasks)
        bench.controller.copySelected(in: nil)
        #expect(board.string(forType: .string) == "\(rows[0].copyLine)\n\(rows[2].copyLine)")
        #expect(NSPasteboard.general.changeCount == general)
        #expect(screen.selection == [rows[2].number])
        #expect(screen.cursor == rows[2].number)

        let several = CopyNotice.Kind.tasks(numbers: [31, 30, 29])
        #expect(several.title == "Copied 3 tasks")
        #expect(several.lead == "#31, #30, #29")
        let one = CopyNotice.Kind.task(number: 31, title: "Git log keeps the old branch")
        #expect(one.title == "Copied #31")
        #expect(one.lead == "Git log keeps the old branch")
    }

    @Test("Moving the last task a status filter shows selects it again once the filter is cleared")
    func movingLastShownKeepsTask() async throws {
        let folder = try BenchProject(name: "moving", app: BenchProject.app)
        defer { folder.remove() }
        let bench = try await open(folder, labels: [nil, nil])
        let screen = bench.controller.screen
        let moved = try #require(screen.rows(bench.controller.tasks).first)
        bench.controller.move([screen.rows(bench.controller.tasks)[1].number], to: .done)
        screen.status = .todo
        screen.selected = moved.number
        bench.controller.move([moved.number], to: .done)
        #expect(screen.selected == nil)
        screen.clearFilters()
        screen.folded.remove(.done)
        screen.keepSelection(in: bench.controller.tasks)
        #expect(screen.selected == moved.number)
    }

    @Test("The list's keys: ⇧↓ extends, ↵ opens only one, ↓ past the end leaves one, Esc leaves one before the filters")
    func listKeys() async throws {
        let folder = try BenchProject(name: "keys", app: BenchProject.app)
        defer { folder.remove() }
        let bench = try await open(folder, labels: [.bug, .bug, .bug])
        let screen = bench.controller.screen
        let rows = screen.rows(bench.controller.tasks).map(\.number)
        bench.controller.select(rows[0])
        bench.screen.focusList()
        let list = try #require(bench.window.firstResponder as? NSView)
        func press(_ key: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
            list.keyDown(with: try #require(Self.keyEvent(key, flags, in: bench.window)))
        }

        try press(BacklogKey.down, .shift)
        try press(BacklogKey.down, .shift)
        #expect(screen.selection == Set(rows))
        #expect(screen.selected == rows[2])
        try press(BacklogKey.down, .shift)
        #expect(screen.selection == Set(rows))
        try press(BacklogKey.enter)
        #expect(screen.opened == nil)
        try press(BacklogKey.down)
        #expect(screen.selection == [rows[2]])

        bench.filters.label = .bug
        #expect(list.tryToPerform(#selector(NSText.selectAll(_:)), with: nil))
        #expect(screen.selection == Set(rows))
        try press(BacklogKey.escape)
        #expect(screen.selection == [rows[2]])
        #expect(bench.filters.label == .bug)
        try press(BacklogKey.escape)
        #expect(bench.filters.label == nil)
        try press(BacklogKey.enter)
        #expect(screen.opened == rows[2])
    }

    @Test("Copy of the menu bar reaches the list that has the keys")
    func menuCopyReachesList() async throws {
        let folder = try BenchProject(name: "menu-copy", app: BenchProject.app)
        defer { folder.remove() }
        let bench = try await open(folder, labels: [nil])
        let board = NSPasteboard(name: NSPasteboard.Name("BacklogToolbarTests.menuCopyReachesList"))
        defer { board.releaseGlobally() }
        bench.controller.pasteboard = { board }
        bench.controller.screen.keepSelection(in: bench.controller.tasks)
        bench.screen.focusList()
        let list = try #require(bench.window.firstResponder as? NSView)
        #expect(list.tryToPerform(#selector(NSText.copy(_:)), with: nil))
        #expect(board.string(forType: .string) == bench.controller.tasks.first?.copyLine)
    }

    @Test("Delete follows Settings › Keymap: its menu item shows the new key, ⌘⌫ no longer deletes, the new key does")
    func deleteFollowsKeymap() async throws {
        let folder = try BenchProject(name: "keymap-delete", app: BenchProject.app)
        defer { folder.remove() }
        let bench = try await open(folder, labels: [nil, nil])
        bench.app.appSettings.settings.keymap = [TreeCommand.delete.rawValue: "⌥⌘⌫"]
        let numbers = bench.controller.tasks.map(\.number)
        bench.controller.select(numbers[0])
        bench.screen.focusList()
        let list = try #require(bench.window.firstResponder as? NSView)

        let menu = BacklogMenus.rowMenu(for: bench.controller.selectedTasks, controller: bench.controller, window: nil)
        menu.show(in: bench.window, anchor: nil, placement: .at(.zero))
        #expect(bench.menuRows.first { $0.item.title == "Delete" }?.item.key == "⌥⌘⌫")
        menu.close()

        func delete(_ flags: NSEvent.ModifierFlags) throws -> Bool {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: flags,
                    timestamp: 0,
                    windowNumber: bench.window.windowNumber,
                    context: nil,
                    characters: "\u{7F}",
                    charactersIgnoringModifiers: "\u{7F}",
                    isARepeat: false,
                    keyCode: BacklogKey.delete
                )
            )
            return list.performKeyEquivalent(with: event)
        }
        #expect(try !delete(.command))
        #expect(bench.controller.tasks.map(\.number) == numbers)
        #expect(try delete([.option, .command]))
        #expect(bench.controller.tasks.map(\.number) == [numbers[1]])
    }

    private static func keyEvent(_ key: UInt16, _ flags: NSEvent.ModifierFlags, in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: key
        )
    }

    @Test("Several selected: the card says how many and lists their lines as ⌘C copies them, without the task's own")
    func cardOfSeveral() async throws {
        let folder = try BenchProject(name: "several", app: BenchProject.app)
        defer { folder.remove() }
        let bench = try await open(folder, labels: [nil, nil, nil])
        let screen = bench.controller.screen
        let rows = screen.rows(bench.controller.tasks)
        screen.selected = rows[0].number
        screen.toggle(rows[2].number, in: bench.controller.tasks)
        func texts() -> [String] {
            subtree(bench.screen).compactMap { $0 as? SelectableText }.filter { !$0.isHiddenOrHasHiddenAncestor }
                .map(\.string)
        }
        #expect(await eventually { texts().contains("2 tasks selected") })
        #expect(texts().contains("\(rows[0].copyLine)\n\(rows[2].copyLine)"))
        #expect(!texts().contains(rows[2].title))

        screen.collapse()
        #expect(await eventually { texts() == [rows[2].title] })
    }

    @Test("Status and Label show once the backlog has tasks, and while a filter is set; Project does not")
    func chipsFollowTasks() async throws {
        let folder = try BenchProject(name: "chips", app: BenchProject.app)
        defer { folder.remove() }
        let bench = try await open(folder, labels: [])
        #expect(bench.shownChips.isEmpty)

        bench.filters.label = .bug
        #expect(await eventually { bench.shownChips == ["Status", "Label"] })
        bench.filters.label = nil
        #expect(await eventually { bench.shownChips.isEmpty })

        try bench.backlog?.add(title: "First", label: .bug)
        #expect(await eventually { bench.shownChips == ["Status", "Label"] })
        #expect(try bench.chip("Status").accessibilityValue() as? String == "All")
        #expect(try bench.chip("Label").accessibilityValue() as? String == "Any")
    }

    @Test("Label's menu: Any and the labels with their counts, the current one ticked; a pick sets the filter")
    func pickFromMenu() async throws {
        let folder = try BenchProject(name: "pick", app: BenchProject.app)
        defer { folder.remove() }
        let bench = try await open(folder, labels: [.bug, .bug, .feature])
        bench.layOut(width: 1000)
        let label = try bench.chip("Label")
        #expect(label.accessibilityPerformPress())
        let rows = bench.menuRows
        #expect(rows.map(\.item.title) == ["Any", "bug", "feature", "idea", "chore"])
        #expect(rows.map(\.item.note) == ["3", "2", "1", "0", "0"])
        #expect(rows.map(\.item.tick) == [true, false, false, false, false])
        #expect(rows.dropFirst().map(\.item.titleLook.isMono) == Array(repeating: true, count: rows.count - 1))
        #expect(rows[1].item.titleLook.color == Theme.Color.labelBug)
        #expect(rows[3].item.titleLook.color == Theme.Color.textMuted)
        #expect(label.background == Theme.Color.surfaceSelected)

        #expect(rows[1].accessibilityPerformPress())
        #expect(await eventually { bench.filters.label == .bug && label.accessibilityValue() as? String == "bug" })
        #expect(bench.menuRows.isEmpty)

        // Status counts under Label: bug; the label's own Any counts every status.
        #expect(try bench.chip("Status").accessibilityPerformPress())
        let statuses = bench.menuRows
        #expect(statuses.map(\.item.title) == ["All", "Todo", "In progress", "Done"])
        #expect(statuses.map(\.item.note) == ["2", "2", "0", "0"])
        #expect(statuses.last?.item.titleLook.color == Theme.Color.textMuted)
        #expect(statuses[1].accessibilityPerformPress())
        #expect(await eventually { try bench.chip("Status").accessibilityValue() as? String == "Todo" })
        #expect(bench.filters.status == .todo)
        #expect(bench.filters.label == .bug)
    }

    @Test("× on a chip clears its filter alone")
    func clearOne() async throws {
        let folder = try BenchProject(name: "clear", app: BenchProject.app)
        defer { folder.remove() }
        let bench = try await open(folder, labels: [.bug, .feature])
        bench.filters.label = .bug
        bench.filters.status = .todo
        let label = try bench.chip("Label")
        let clear = try #require(label.subviews.compactMap { $0 as? ChromeButton }.first)
        #expect(await eventually { !clear.isHidden })
        clear.onPress?()
        #expect(bench.filters.label == nil)
        #expect(bench.filters.status == .todo)
        #expect(await eventually { clear.isHidden && label.accessibilityValue() as? String == "Any" })
    }

    @Test("Esc in the list clears the filters and keeps the task selected")
    func escapeClearsFilters() async throws {
        let folder = try BenchProject(name: "escape", app: BenchProject.app)
        defer { folder.remove() }
        let bench = try await open(folder, labels: [.bug, .feature])
        bench.filters.label = .bug
        bench.controller.select(1)
        bench.screen.focusList()
        let list = try #require(bench.window.firstResponder as? NSView)
        #expect(list.isDescendant(of: bench.screen) && !(list is NSTextView))
        let escape = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: bench.window.windowNumber,
                context: nil,
                characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false,
                keyCode: BacklogKey.escape
            )
        )
        list.keyDown(with: escape)
        #expect(!bench.filters.isFiltered)
        #expect(bench.filters.selected == 1)
    }

    @Test("A folder of several repositories adds Project, its menu listing the projects in mono")
    func projectInMultiRepository() async throws {
        let folder = try BenchProject(name: "multi", app: BenchProject.app)
        defer { folder.remove() }
        try await makeRepositories(["api", "web"], in: folder)
        defer { folder.store.members.forEach { $0.close() } }
        let bench = try await open(folder, labels: [.bug, .idea])
        try bench.backlog?.setProjects(["api"], of: 1)
        #expect(await eventually { bench.shownChips == ["Status", "Label", "Project"] })

        #expect(try bench.chip("Project").accessibilityPerformPress())
        let rows = bench.menuRows
        #expect(rows.map(\.item.title) == ["Any", "api", "web"])
        #expect(rows.map(\.item.note) == ["2", "1", "0"])
        #expect(rows.dropFirst().map(\.item.titleLook.isMono) == Array(repeating: true, count: rows.count - 1))
        #expect(rows[1].accessibilityPerformPress())
        #expect(await eventually { bench.filters.project == "api" })
    }

    // MARK: - A narrow bar

    /// The widths of a chip named `name` showing `value`, or `empty` while it is off.
    private func measure(_ name: String, empty: String, value: String?) -> BacklogToolbarFit.Chip {
        let chip = FilterChip(name: name)
        chip.emptyValue = empty
        chip.show(value: value, isOpen: false)
        return BacklogToolbarFit.Chip(
            named: chip.fittingWidth(showingName: true),
            nameless: chip.fittingWidth(showingName: false),
            narrowest: chip.fittingWidth(showingName: false, cuttingValue: true)
        )
    }

    private var newTaskWidth: CGFloat {
        ChromeButton("New task", icon: .plus, style: .outline).intrinsicContentSize.width
    }

    /// The fits from a 1000-wide bar down to the smallest window's 480, a point at a time.
    private func scan(_ parts: BacklogToolbarFit.Parts) -> [(width: CGFloat, fit: BacklogToolbarFit)] {
        stride(from: 1000, through: 480, by: -1).map { width in
            (CGFloat(width), BacklogToolbarFit.fit(width: CGFloat(width), parts: parts))
        }
    }

    /// Checks that a narrower bar never takes back what a wider one gave up, and that its parts fit it.
    private func expectGivesUpInOrder(_ parts: BacklogToolbarFit.Parts) {
        let fits = scan(parts)
        typealias Dims = BacklogMetrics
        for (wider, narrower) in zip(fits, fits.dropFirst()) {
            #expect(narrower.fit.stage >= wider.fit.stage, "at \(narrower.width)")
            #expect(narrower.fit.fieldWidth <= wider.fit.fieldWidth, "at \(narrower.width)")
        }
        for (width, fit) in fits {
            #expect(fit.stage.fieldWidths.contains(fit.fieldWidth))
            let items = 3 + parts.chips.count + (parts.count == nil ? 0 : 1)
            let used =
                Dims.toolbarPadding * 2 + Dims.toolbarGap * CGFloat(items - 1) + (parts.count ?? 0) + fit.fieldWidth
                + fit.chipWidths.reduce(0, +) + (fit.stage.showsPlus ? parts.plus : parts.newTask)
            #expect(used <= width, "at \(width): \(fit)")
        }
    }

    @Test("Without filters the bar narrows Filter to 200, then shows + for New task; Filter stays at 200")
    func narrowsWithoutFilters() {
        let parts = BacklogToolbarFit.Parts(
            chips: [measure("Status", empty: "All", value: nil), measure("Label", empty: "Any", value: nil)],
            count: nil,
            newTask: newTaskWidth,
            plus: BacklogMetrics.filterHeight
        )
        expectGivesUpInOrder(parts)
        let fits = scan(parts)
        #expect(fits.first?.fit.stage == .full)
        #expect(fits.first?.fit.fieldWidth == BacklogMetrics.filterWidth)
        #expect(fits.contains { $0.fit.stage == .full && $0.fit.fieldWidth == BacklogMetrics.filterShortWidth })
        #expect(fits.contains { $0.fit.stage == .plusButton })
        // Filter never goes under 200 and the chips keep their whole values.
        #expect(fits.allSatisfy { $0.fit.stage < .narrowField && $0.fit.chipWidths.count == 2 })
        #expect(fits.allSatisfy { $0.fit.stage.showsChipNames || $0.fit.chipWidths == parts.chips.map(\.nameless) })
    }

    @Test("With two long filters the bar gives up every stage in turn: Filter to 200, +, the names, Filter to 160")
    func narrowsWithFilters() throws {
        let parts = BacklogToolbarFit.Parts(
            chips: [
                measure("Status", empty: "All", value: "In progress"),
                measure("Label", empty: "Any", value: "feature"),
            ],
            count: TextLabel("12 of 20", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted).fittingWidth,
            newTask: newTaskWidth,
            plus: BacklogMetrics.filterHeight
        )
        expectGivesUpInOrder(parts)
        let stages = scan(parts).map(\.fit.stage)
        #expect(stages.first == .full)
        #expect(Array(Set(stages)).sorted() == BacklogToolbarFit.Stage.allCases)
        let last = try #require(scan(parts).last?.fit)
        for (width, chip) in zip(last.chipWidths, parts.chips) {
            #expect(width <= chip.nameless && width >= chip.narrowest)
        }
    }

    @Test(
        "Three chips in the smallest window fit the bar without overlapping, long values cut",
        arguments: [false, true]
    )
    func smallestWindow(filtered: Bool) async throws {
        let folder = try BenchProject(name: "narrow", app: BenchProject.app)
        defer { folder.remove() }
        let long = "payments-gateway-service"
        try await makeRepositories(["api", long], in: folder)
        defer { folder.store.members.forEach { $0.close() } }
        let bench = try await open(folder, labels: [.feature, .bug])
        try bench.backlog?.setProjects([long], of: 1)
        if filtered {
            bench.filters.status = .todo
            bench.filters.label = .feature
            bench.filters.project = long
        }
        #expect(await eventually { bench.shownChips == ["Status", "Label", "Project"] })
        if filtered { #expect(await eventually { try bench.chip("Project").accessibilityValue() as? String == long }) }
        bench.layOut(width: 480)
        let bar = try #require(bench.screen.subviews.first)
        let parts = bar.subviews.filter { !$0.isHidden && $0.frame.width > 0 }.sorted { $0.frame.minX < $1.frame.minX }
        #expect(parts.first?.frame.minX ?? 0 >= BacklogMetrics.toolbarPadding)
        #expect(parts.last?.frame.maxX ?? .infinity <= 480 - BacklogMetrics.toolbarPadding)
        for (left, right) in zip(parts, parts.dropFirst()) {
            #expect(left.frame.maxX <= right.frame.minX, "\(left) overlaps \(right)")
        }
        let chips = try ["Status", "Label", "Project"].map { try bench.chip($0) }
        #expect(chips.allSatisfy { $0.toolTip != nil }, "the chips show their values alone")
        let buttons = bar.subviews.compactMap { $0 as? ChromeButton }
        let newTask = try #require(buttons.first { $0.accessibilityLabel() == "New task" })
        #expect(newTask.title.isEmpty)
        #expect(newTask.frame.width == BacklogMetrics.filterHeight)
        if filtered {
            let project = chips[2]
            #expect(project.frame.width < project.fittingWidth, "the long project is cut")
        }
    }

    /// Makes `names` repositories in `folder` and reads it as a folder of several repositories.
    private func makeRepositories(_ names: [String], in folder: BenchProject) async throws {
        for name in names {
            try await folder.run(["init", "-q", "-b", "main", name])
            try await folder.run(["-C", name, "commit", "-q", "--allow-empty", "-m", "initial"])
        }
        await folder.store.refreshRepository()
    }
}

/// `view` and every view under it.
@MainActor
private func subtree(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(subtree)
}
