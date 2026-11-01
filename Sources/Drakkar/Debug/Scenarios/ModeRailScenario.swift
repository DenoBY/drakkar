import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The mode rail at the window's left edge, and the View menu's modes.
///
/// A click on an icon switches the mode; Sessions and Backlog have no side panel; a click on the current
/// Workspaces icon hides its panel, and the icon then wears the project's status dot, which it drops while the
/// list of workspaces is on screen; Files shows its tree in the panel. View › Review in Review hides and shows
/// its panel; View › Hide Sidebar is off in Sessions.
enum ModeRailScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Sidebar/ModeRail.swift",
            "Sources/DrakkarUI/Sidebar/SidebarView.swift",
            "Sources/DrakkarUI/Files/FilesSidebarView.swift",
            "Sources/DrakkarUI/Sessions/SessionsMode.swift",
            "Sources/DrakkarUI/Backlog/BacklogMode.swift",
        ),
        summary:
            "Rail icons switch the mode; Sessions and Backlog have no panel; the current Workspaces icon hides its "
            + "panel and then shows the status dot, gone again with the list; Files shows its tree; View › Review in "
            + "Review hides and shows its panel; View › Hide Sidebar is off in Sessions"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Choose File › New Shell Tab", within: .seconds(30)) {
            try s.user.choose("File", "New Shell Tab", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, 1, "the open tabs")
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
            try requireList(in: window, s: s)
        }
        await s.shot("workspaces", of: window)

        try await s.step("Click Sessions in the rail") {
            try s.user.press(try s.ui.railButton("Sessions", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .sessions, "the mode")
            try requireNoPanel(in: window, s: s)
            try requireDot(project.status.dotStyle, in: window, s: s)
        }
        await s.shot("sessions", of: window)

        try await s.step("Click Backlog in the rail") {
            try s.user.press(try s.ui.railButton("Backlog", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .backlog, "the mode")
            try requireNoPanel(in: window, s: s)
        }

        try await s.step("Click Workspaces in the rail") {
            try s.user.press(try s.ui.railButton("Workspaces", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
            try requireList(in: window, s: s)
        }

        try await s.step("Click Workspaces in the rail again") {
            try s.user.press(try s.ui.railButton("Workspaces", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
            try s.check(project.isSidebarHidden, "the panel hidden", got: "shown")
            try requireNoPanel(in: window, s: s)
            try requireDot(project.status.dotStyle, in: window, s: s)
        }

        try await s.step("Click Files in the rail") {
            try s.user.press(try s.ui.railButton("Files", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .files, "the mode")
            try s.check(!project.isSidebarHidden, "the panel shown", got: "hidden")
            try s.check(
                s.ui.views(in: window).contains { $0 is FilesSidebarView },
                "the Files tree in the panel",
                got: s.ui.summary(of: window)
            )
            try s.check(
                s.ui.treeRowNames(in: window).contains("README.md"),
                "README.md in the tree",
                got: s.ui.treeRowNames(in: window).joined(separator: " | ")
            )
        }

        try await s.step("Click Workspaces in the rail") {
            try s.user.press(try s.ui.railButton("Workspaces", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
            try requireList(in: window, s: s)
        }

        try await s.step("Choose View › Review") {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .review, "the mode")
            try s.check(s.ui.views(in: window).contains { $0 is SidebarView }, "the side panel on screen", got: "none")
        }

        try await s.step("Choose View › Review again") {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .review, "the mode")
            try requireNoPanel(in: window, s: s)
        }

        try await s.step("Choose View › Review once more") {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .review, "the mode")
            try s.check(s.ui.views(in: window).contains { $0 is SidebarView }, "the side panel on screen", got: "none")
        }

        try await s.step("Choose View › Sessions") {
            try s.user.choose("View", "Sessions", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .sessions, "the mode")
            try requireNoPanel(in: window, s: s)
        }

        try await s.step("Look at View › Hide Sidebar in Sessions") {
        } expect: {
            var refusal: ScenarioCheckFailure?
            do throws(ScenarioCheckFailure) {
                try s.user.choose("View", "Hide Sidebar", in: window)
            } catch {
                refusal = error
            }
            try ScenarioCheckFailure.requireEqual(refusal?.actual, "disabled", "View › Hide Sidebar in Sessions")
            try s.check(!project.isSidebarHidden, "the panel left as it was", got: "hidden")
        }
    }

    /// Fails unless the panel shows the list of workspaces and the Workspaces icon has no dot.
    private static func requireList(in window: NSWindow, s: ScenarioContext) throws {
        let views = s.ui.views(in: window)
        try s.check(views.contains { $0 is SidebarView }, "the side panel on screen", got: "none")
        try s.check(views.contains { $0 is WorkspaceRowView }, "rows of the list of workspaces", got: "none")
        try requireDot(.hidden, in: window, s: s)
    }

    /// Fails unless no side panel is on screen.
    private static func requireNoPanel(in window: NSWindow, s: ScenarioContext) throws {
        try s.check(!s.ui.views(in: window).contains { $0 is SidebarView }, "no side panel", got: "a side panel")
    }

    /// Fails unless the dot on the Workspaces icon is `style`, `.hidden` for none.
    private static func requireDot(_ style: DotStyle, in window: NSWindow, s: ScenarioContext) throws {
        try ScenarioCheckFailure.requireEqual(
            try s.ui.railDot(of: "Workspaces", in: window),
            style,
            "the dot on the Workspaces icon"
        )
    }
}
