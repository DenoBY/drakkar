#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Two projects in one window, each with a terminal open in Workspaces: a click on a project tab in the title bar
/// puts the keyboard in the terminal of that project's active tab, there and back.
///
/// Selecting a project only hides and shows the project views. Nothing the shown project's own views observe has
/// changed, so the window hands the keyboard over itself.
enum ProjectSwitchFocusScenario {
    static let marker = "keyboard-after-switch"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/Drakkar/Debug/Scenarios/ProjectSwitchFocusScenario.swift",
            "Sources/DrakkarUI/Window/ProjectWindowController.swift",
            "Sources/DrakkarUI/Window/ProjectView.swift",
            "Sources/DrakkarUI/Window/TitleBarView.swift",
            "Sources/DrakkarUI/Tabs/WorkspacesArea.swift",
            "Sources/DrakkarUI/Tabs/TabContentView.swift",
        ),
        summary:
            "Two projects with shell tabs in one window: a click on a project tab in the title bar gives the keyboard "
            + "to the terminal of that project's active tab, there and back, and what is typed lands only there"
    ) { s in
        let shopRepo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeRepository("shop")
        }
        let depotRepo = try await s.prepare("Make the repository depot on main") {
            try await s.disk.makeRepository("depot")
        }

        let window = try await s.openProject(shopRepo)
        let shop = try s.ui.project(at: shopRepo)
        try await openShell(count: 1, in: shop, window: window, s: s)

        let depotWindow = try await s.openProject(depotRepo)
        let depot = try s.ui.project(at: depotRepo)
        try s.check(depotWindow === window, "depot opened in the window of shop", got: depotWindow.title)
        // Two tabs: the keyboard must land in the active one, not just in some terminal of the project.
        try await openShell(count: 1, in: depot, window: window, s: s)
        try await openShell(count: 2, in: depot, window: window, s: s)

        try await select(shop, window: window, s: s)
        await s.shot("shop", of: window)
        try await select(depot, window: window, s: s)
        await s.shot("depot", of: window)

        let typedIn = try s.found(depot.activeTab?.focusedPane, "the focused pane of depot")
        let other = try s.found(shop.activeTab?.focusedPane, "the focused pane of shop")
        try await s.step("Type an echo right after the switch") {
            s.user.type("echo \(marker)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: typedIn)
            try s.check(screen.contains(marker), "the echo in the terminal of depot", got: s.tail(screen))
            let elsewhere = try s.ui.screen(of: other)
            try s.check(!elsewhere.contains(marker), "nothing typed in the terminal of shop", got: s.tail(elsewhere))
        }
    }

    /// Opens a shell tab in the project shown and waits for its prompt, the keyboard in its terminal.
    private static func openShell(
        count: Int,
        in project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Choose File › New Shell Tab in \(project.project.name)", within: .seconds(30)) {
            try s.user.choose("File", "New Shell Tab", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, count, "the open tabs")
            try requireKeyboard(in: project, window: window, s: s)
            // The shell marks its prompt (OSC 133) once its startup files ran: typing before that may be lost.
            try s.check(
                s.app.pool.foregroundOfFocusedPane(in: project) == .prompt,
                "the shell at its prompt",
                got: "the shell still starting"
            )
        }
    }

    /// Clicks the tab of `project` in the title bar and waits for the keyboard in its active tab's terminal.
    private static func select(_ project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws {
        let name = project.project.name
        try await s.step("Click the project tab \(name) in the title bar") {
            try s.user.click(at: try tabSpot(name, in: window, s: s), in: window)
        } expect: {
            let shown = (window.windowController as? ProjectWindowController)?.project
            try s.check(shown === project, "\(name) shown in the window", got: window.title)
            try requireKeyboard(in: project, window: window, s: s)
        }
    }

    /// Fails unless the terminal of the focused pane of the active tab of `project` has the keyboard.
    private static func requireKeyboard(in project: ProjectStore, window: NSWindow, s: ScenarioContext) throws {
        let name = project.project.name
        let tab = try s.found(project.activeTab, "the active tab of \(name)")
        let pane = try s.found(tab.focusedPane, "the focused pane of \(name)")
        try s.requireTyping(into: pane, in: window)
    }

    /// A point of the project tab `name` where a click reaches the tab itself: a label would take it first.
    private static func tabSpot(_ name: String, in window: NSWindow, s: ScenarioContext) throws -> NSPoint {
        let bar = try s.found(s.ui.views(in: window).compactMap { $0 as? TitleBarView }.first, "the title bar")
        // The bar makes its tabs anew on any change of a project and places them on the next layout pass.
        bar.layoutSubtreeIfNeeded()
        let label = try s.ui.label(name, in: window, inside: bar)
        let tab = try s.found(label.superview, "the tab of \(name)")
        try UIProbe.requireWhole(tab, "the tab of \(name)")
        return try UIProbe.emptySpot(of: tab)
    }
}
#endif
