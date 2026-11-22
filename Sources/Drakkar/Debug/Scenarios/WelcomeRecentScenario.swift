#if DEBUG
import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Welcome lists the projects of a group by when they were last opened, and `state.json` keeps those times.
///
/// beta is opened again from Finder while it is open: only its time tells it from alpha, opened after it the
/// first time, since an open project keeps its place in the saved list.
enum WelcomeRecentScenario {
    private static let group = "Work"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Project/Project.swift",
            "Sources/DrakkarState/App/WelcomeStore.swift",
            "Sources/DrakkarState/App/AppStore+Welcome.swift",
            "Sources/DrakkarState/App/AppStore+ProjectRemoval.swift",
            "Sources/DrakkarUI/Welcome/",
        ),
        summary:
            "Three projects closed, two moved to a group; beta, then alpha, then beta again from Finder: Welcome "
            + "lists beta before alpha in the group, and state.json keeps when each was opened; gamma's menu, Remove "
            + "from list and Undo in its notice put it back"
    ) { s in
        let (alpha, beta, gamma) = try await s.prepare("Make the repositories alpha, beta and gamma") {
            (
                try await s.disk.makeGitRepository("alpha"),
                try await s.disk.makeGitRepository("beta"),
                try await s.disk.makeGitRepository("gamma")
            )
        }
        let names = [alpha, beta, gamma].map(\.lastPathComponent)
        _ = try await s.openProject(alpha)
        _ = try await s.openProject(beta)
        let window = try await s.openProject(gamma)
        var welcome = try await closeToWelcome(window, s: s)
        try await s.step("Look at the list") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                listed(in: welcome, names: names, s: s),
                ["gamma", "beta", "alpha"],
                "the projects, last opened first"
            )
        }

        try await moveToNewGroup("alpha", in: welcome, names: names, s: s)
        try await moveToGroup("beta", in: welcome, names: names, s: s)
        try await s.step("Look at the group") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                listed(in: welcome, names: names, s: s),
                ["[\(group)]", "beta", "alpha", "gamma"],
                "the group, then the ungrouped project"
            )
        }

        try await s.step("Click Open on beta") {
            try s.user.press(try openButton(of: "beta", in: welcome, s: s))
        } expect: {
            let project = try s.ui.project(at: beta)
            try s.check(project.main.branch != nil, "beta read", got: "not yet")
        }
        _ = try await s.openProject(alpha)
        try await s.step("Open beta again as Finder hands a folder over, while it is open") {
            s.user.openFromFinder(beta)
        } expect: {
            let times = try opened(alpha: alpha, beta: beta, s: s)
            try s.check(times.beta > times.alpha, "beta opened after alpha", got: "\(times)")
        }

        welcome = try await closeToWelcome(try s.ui.projectWindow(of: beta), s: s)
        try await s.step("Look at the group again") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                listed(in: welcome, names: names, s: s),
                ["[\(group)]", "beta", "alpha", "gamma"],
                "beta, last opened, above alpha"
            )
        }
        await s.shot("group-by-last-opened", of: welcome)

        try await s.step("Wait for the save") {
        } expect: {
            let times = try await savedTimes(of: [alpha, beta, gamma], s: s)
            try s.check(
                times[1] > times[0] && times[0] > times[2],
                "beta after alpha after gamma in state.json",
                got: "\(times)"
            )
        }
        try await removeAndUndo("gamma", in: welcome, names: names, s: s)
    }

    /// The row's menu, in the draft's order; Remove from list takes only the row, Undo in its notice puts it back.
    private static func removeAndUndo(
        _ project: String,
        in welcome: NSWindow,
        names: [String],
        s: ScenarioContext
    ) async throws {
        try await s.step("Right-click \(project)") {
            try s.user.rightClick(try row(of: project, in: welcome, s: s))
        } expect: {
            // The rows of a menu just shown have no frame until the next layout pass, and the click needs them.
            try ScenarioCheckFailure.requireEqual(
                s.ui.menuItems(in: welcome).filter(UIProbe.isOnScreen).compactMap { $0.accessibilityLabel() },
                [
                    "Open", "Reveal in Finder", "Copy path", "Move to group", "Rename…", "Workspace settings…",
                    "Remove from list", "Move to Trash…",
                ],
                "the row's menu"
            )
        }
        await s.shot("row-menu", of: welcome)
        try await s.step("Click Remove from list") {
            try s.user.press(try s.ui.menuItem("Remove from list", in: welcome))
        } expect: {
            let listed = listed(in: welcome, names: names, s: s)
            try s.check(!listed.contains(project), "\(project) off the list", got: "\(listed)")
            _ = try s.notice(
                "\(project) removed from the list",
                saying: "The folder stays; Open folder brings it back.",
                in: welcome
            )
        }
        await s.shot("removed-from-list", of: welcome)
        try await s.step("Click Undo in the notice") {
            let notice = try s.notice("\(project) removed from the list", in: welcome)
            try s.user.press(try s.ui.button("Undo", in: welcome, inside: notice))
        } expect: {
            let listed = listed(in: welcome, names: names, s: s)
            try s.check(listed.contains(project), "\(project) back on the list", got: "\(listed)")
        }
    }

    /// Closes the project window with ⇧⌘W; with no window left, Welcome shows.
    private static func closeToWelcome(_ window: NSWindow, s: ScenarioContext) async throws -> NSWindow {
        var shown: NSWindow?
        try await s.step("Press ⇧⌘W (Close Window)") {
            try s.user.press("W", .command, in: window)
        } expect: {
            try s.check(!window.isVisible, "the project window closed", got: "still open")
            shown = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is WelcomeWindowController },
                "the Welcome window"
            )
        }
        return try s.found(shown, "the Welcome window")
    }

    /// Project › Move to group › New group…, then the name typed into the field.
    private static func moveToNewGroup(
        _ project: String,
        in welcome: NSWindow,
        names: [String],
        s: ScenarioContext
    ) async throws {
        try await openMoveMenu(of: project, in: welcome, s: s)
        var field: NSView?
        try await s.step("Click New group…") {
            try s.user.press(try s.ui.menuItem("New group…", in: welcome))
        } expect: {
            field = try s.found(
                s.ui.views(in: welcome).first { $0 is NewGroupView }.flatMap { nameField(in: $0) },
                "the name field of the new group"
            )
        }
        try await s.step("Type \(group) and press Return") {
            try s.user.focus(try s.found(field, "the name field of the new group"))
            s.user.type("\(group)\n", in: welcome)
        } expect: {
            try s.check(
                listed(in: welcome, names: names, s: s).first == "[\(group)]",
                "the group \(group) listed first",
                got: "\(listed(in: welcome, names: names, s: s))"
            )
        }
    }

    /// Project › Move to group › the group made before.
    private static func moveToGroup(
        _ project: String,
        in welcome: NSWindow,
        names: [String],
        s: ScenarioContext
    ) async throws {
        try await openMoveMenu(of: project, in: welcome, s: s)
        try await s.step("Click \(group)") {
            try s.user.press(try s.ui.menuItem(group, in: welcome))
        } expect: {
            try s.check(
                listed(in: welcome, names: names, s: s).prefix(2).contains(project),
                "\(project) in the group",
                got: "\(listed(in: welcome, names: names, s: s))"
            )
        }
    }

    private static func openMoveMenu(of project: String, in welcome: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Right-click \(project)") {
            try s.user.rightClick(try row(of: project, in: welcome, s: s))
        } expect: {
            _ = try s.ui.menuItem("Move to group", in: welcome)
        }
        try await s.step("Click Move to group") {
            try s.user.press(try s.ui.menuItem("Move to group", in: welcome))
        } expect: {
            _ = try s.ui.menuItem("New group…", in: welcome)
        }
    }

    /// The list as drawn, top to bottom: `[group]` for a group header, the name for a project.
    private static func listed(in welcome: NSWindow, names: [String], s: ScenarioContext) -> [String] {
        s.ui.views(in: welcome)
            .filter { ($0 is GroupHeaderView || $0 is ProjectRowView) && UIProbe.isOnScreen($0) }
            .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
            .compactMap { row in
                let texts = UIProbe.subtree(row).compactMap { ($0 as? NSTextField)?.stringValue }
                if row is GroupHeaderView { return texts.contains(group) ? "[\(group)]" : nil }
                return names.first(where: texts.contains)
            }
    }

    private static func row(of project: String, in welcome: NSWindow, s: ScenarioContext) throws -> NSView {
        let rows = s.ui.views(in: welcome).filter { $0 is ProjectRowView && UIProbe.isOnScreen($0) }
        return try s.found(
            rows.first { row in
                UIProbe.subtree(row).contains { ($0 as? NSTextField)?.stringValue == project }
            },
            "the row of \(project)"
        )
    }

    private static func openButton(of project: String, in welcome: NSWindow, s: ScenarioContext) throws -> NSView {
        let row = try row(of: project, in: welcome, s: s)
        return try s.found(
            UIProbe.subtree(row).compactMap { $0 as? ChromeButton }.first { $0.title == "Open" },
            "Open on the row of \(project)"
        )
    }

    private static func nameField(in row: NSView) -> NSView? {
        UIProbe.subtree(row).first { $0 is NSTextField && !$0.isHidden }
    }

    /// When `state.json` of the scenario's data folder says each of `roots` was last opened.
    private static func savedTimes(of roots: [URL], s: ScenarioContext) async throws -> [Date] {
        let support = AppSupportFolder(url: s.root.url.appending(path: "support", directoryHint: .isDirectory))
        let saved = try await FileAppStateStore(folder: support).load()
        return try roots.map { root in
            try s.found(
                saved?.projects.first { $0.root.lastPathComponent == root.lastPathComponent }?.lastOpened,
                "lastOpened of \(root.lastPathComponent) in state.json"
            )
        }
    }

    private static func opened(alpha: URL, beta: URL, s: ScenarioContext) throws -> (alpha: Date, beta: Date) {
        (
            alpha: try s.found(s.app.store.knownProject(at: alpha)?.lastOpened, "when alpha was opened"),
            beta: try s.found(s.app.store.knownProject(at: beta)?.lastOpened, "when beta was opened")
        )
    }
}
#endif
