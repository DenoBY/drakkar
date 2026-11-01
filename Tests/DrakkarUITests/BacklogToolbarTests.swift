import AppKit
import DrakkarCore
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
        let app = AppStore(services: project.services)
        project.app = app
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

    @Test("Status and Label show once the backlog has tasks, and while a filter is set; Project does not")
    func chipsFollowTasks() async throws {
        let folder = try BenchProject(name: "chips")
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
        let folder = try BenchProject(name: "pick")
        defer { folder.remove() }
        let bench = try await open(folder, labels: [.bug, .bug, .feature])
        bench.layOut(width: 1000)
        let label = try bench.chip("Label")
        #expect(label.accessibilityPerformPress())
        let rows = bench.menuRows
        #expect(rows.map(\.item.title) == ["Any", "bug", "feature", "idea", "chore"])
        #expect(rows.map(\.item.note) == ["3", "2", "1", "0", "0"])
        #expect(rows.map(\.item.tick) == [true, false, false, false, false])
        #expect(rows.dropFirst().map(\.item.monoTitle) == Array(repeating: true, count: rows.count - 1))
        #expect(rows[1].item.titleColor == Theme.Color.labelBug)
        #expect(rows[3].item.titleColor == Theme.Color.textMuted)
        #expect(label.background == Theme.Color.surfaceSelected)

        #expect(rows[1].accessibilityPerformPress())
        #expect(await eventually { bench.filters.label == .bug && label.accessibilityValue() as? String == "bug" })
        #expect(bench.menuRows.isEmpty)

        // Status counts under Label: bug; the label's own Any counts every status.
        #expect(try bench.chip("Status").accessibilityPerformPress())
        let statuses = bench.menuRows
        #expect(statuses.map(\.item.title) == ["All", "Todo", "In progress", "Done"])
        #expect(statuses.map(\.item.note) == ["2", "2", "0", "0"])
        #expect(statuses.last?.item.titleColor == Theme.Color.textMuted)
        #expect(statuses[1].accessibilityPerformPress())
        #expect(await eventually { try bench.chip("Status").accessibilityValue() as? String == "Todo" })
        #expect(bench.filters.status == .todo)
        #expect(bench.filters.label == .bug)
    }

    @Test("× on a chip clears its filter alone")
    func clearOne() async throws {
        let folder = try BenchProject(name: "clear")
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

    @Test("A folder of several repositories adds Project, its menu listing the projects in mono")
    func projectInMultiRepository() async throws {
        let folder = try BenchProject(name: "multi")
        defer { folder.remove() }
        for name in ["api", "web"] {
            try folder.run(["init", "-q", "-b", "main", name])
            try folder.run(["-C", name, "commit", "-q", "--allow-empty", "-m", "initial"])
        }
        await folder.store.refreshRepository()
        defer { folder.store.members.forEach { $0.close() } }
        let bench = try await open(folder, labels: [.bug, .idea])
        try bench.backlog?.setProjects(["api"], of: 1)
        #expect(await eventually { bench.shownChips == ["Status", "Label", "Project"] })

        #expect(try bench.chip("Project").accessibilityPerformPress())
        let rows = bench.menuRows
        #expect(rows.map(\.item.title) == ["Any", "api", "web"])
        #expect(rows.map(\.item.note) == ["2", "1", "0"])
        #expect(rows.dropFirst().map(\.item.monoTitle) == Array(repeating: true, count: rows.count - 1))
        #expect(rows[1].accessibilityPerformPress())
        #expect(await eventually { bench.filters.project == "api" })
    }

    /// Waits until `condition` holds: an observation loop renders again on a later turn.
    private func eventually(_ condition: () throws -> Bool) async -> Bool {
        for _ in 0..<500 {
            if (try? condition()) == true { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return (try? condition()) == true
    }
}

/// `view` and every view under it.
@MainActor
private func subtree(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(subtree)
}
