import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The mode rail at the window's left edge, and the View menu's modes.
///
/// A click on an icon switches the mode; Sessions and Backlog have no side panel; a click on the current
/// Workspaces icon hides its panel, and the icon then wears the project's status dot, which it drops while the
/// list of workspaces is on screen; Files shows its tree in the panel. The panel names no mode: the first row of
/// Workspaces (YOUR BRANCH), Review (the target) and Files (`Project | Changes` and the tree buttons) sits on its top
/// padding in each, and with a workspace the copy picker of Files takes its own row under the header. View › Review in
/// Review hides and shows its panel; View › Hide Sidebar is off in Sessions. ⌘3 shows the Backlog, the third icon.
/// The Git log icon at the rail's bottom, under Files and Scratch, opens and closes the log without changing the mode
/// and is lit while the log is open; the title bar has no Git log button. The Scratch icon, no mode either, shows and
/// hides the Scratch window without changing the mode and is lit while the window is shown.
enum ModeRailScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Sidebar/ModeRail.swift",
            "Sources/DrakkarUI/Sidebar/SidebarView.swift",
            "Sources/DrakkarUI/Files/FilesSidebarView.swift",
            "Sources/DrakkarUI/Sessions/SessionsMode.swift",
            "Sources/DrakkarUI/Backlog/BacklogMode.swift",
            "Sources/DrakkarUI/App/Keymap.swift",
        ),
        summary:
            "Rail icons switch the mode; Sessions and Backlog have no panel; the current Workspaces icon hides its "
            + "panel and then shows the status dot, gone again with the list; Files shows its tree; the panel names "
            + "no mode and its first row is level in Workspaces, Review and Files, the copy picker of Files on its own "
            + "row under it; View › Review in Review hides and shows its panel; View › Hide Sidebar is off in Sessions; "
            + "⌘3 shows the Backlog; the Git log icon at the foot opens and closes the log in place, lit while it "
            + "is open; the Scratch icon shows and hides the Scratch window in place, lit while it is shown"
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
            try requireFirstRow(try yourBranch(in: window, s: s), in: window, s: s)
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
            let files = s.ui.views(in: window).compactMap { $0 as? FilesSidebarView }.flatMap(UIProbe.subtree)
            let segment = try s.found(files.lazy.compactMap { $0 as? SegmentedControl }.first, "Project | Changes")
            try requireFirstRow(segment, in: window, s: s)
            try requireFirstRow(try s.ui.treeButton("Expand all", in: window), in: window, s: s)
        }
        await s.shot("files", of: window)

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
            let chip = s.ui.views(in: window).first { $0 is ReviewTargetChip && !$0.isHiddenOrHasHiddenAncestor }
            try requireFirstRow(try s.found(chip, "the review target"), in: window, s: s)
        }
        await s.shot("review", of: window)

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

        try await gitLogIcon(window: window, project: project, s: s)
        try await scratchIcon(window: window, project: project, s: s)
        try await copyPickerRow(window: window, project: project, s: s)
    }

    /// ⌘3 shows the Backlog; the Git log icon opens and closes the log over it, lit while the log is open.
    private static func gitLogIcon(window: NSWindow, project: ProjectStore, s: ScenarioContext) async throws {
        try await s.step("Press ⌘3 (Backlog)") {
            try s.user.press("3", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .backlog, "the mode")
            try requireNoPanel(in: window, s: s)
            try s.check(!project.isGitLogOpen, "the Git log closed", got: "open")
        }

        try await s.step("Click Git log in the rail") {
            try s.user.press(try s.ui.railButton("Git log", in: window))
        } expect: {
            try s.check(project.isGitLogOpen, "the Git log open", got: "closed")
            try ScenarioCheckFailure.requireEqual(project.mode, .backlog, "the mode")
            let icon = try s.ui.railButton("Git log", in: window)
            try s.check(icon.isAccessibilitySelected(), "the Git log icon lit", got: "not lit")
            try ScenarioCheckFailure.requireEqual(icon.toolTip, "Git log (⌘9)", "the Git log icon's tooltip")
            // Window coordinates grow upwards: under Files is a lower maxY.
            let files = try s.ui.railButton("Files", in: window)
            let scratch = try s.ui.railButton("Scratch", in: window)
            let scratchFrame = scratch.convert(scratch.bounds, to: nil)
            let gap = files.convert(files.bounds, to: nil).minY - scratchFrame.maxY
            try s.check(gap >= DesignTokens.Space.s12, "the Scratch icon set apart under Files", got: "\(gap) under it")
            try s.check(
                icon.convert(icon.bounds, to: nil).maxY <= scratchFrame.minY,
                "the Git log icon under the Scratch icon",
                got: "over it"
            )
            let titleBar = try s.found(s.ui.views(in: window).first { $0 is TitleBarView }, "the title bar")
            let logButtons = UIProbe.subtree(titleBar).filter { $0.toolTip?.hasPrefix("Git log") == true }
            try s.check(logButtons.isEmpty, "no Git log button in the title bar", got: "\(logButtons.count)")
        }
        await s.shot("git-log-open", of: window)

        try await s.step("Click Git log in the rail again") {
            try s.user.press(try s.ui.railButton("Git log", in: window))
        } expect: {
            try s.check(!project.isGitLogOpen, "the Git log closed", got: "open")
            try ScenarioCheckFailure.requireEqual(project.mode, .backlog, "the mode")
            let icon = try s.ui.railButton("Git log", in: window)
            try s.check(!icon.isAccessibilitySelected(), "the Git log icon not lit", got: "lit")
        }
        await s.shot("git-log-closed", of: window)
    }

    /// The Scratch icon shows and hides the Scratch window, the mode and the keyboard of the window where they were.
    private static func scratchIcon(window: NSWindow, project: ProjectStore, s: ScenarioContext) async throws {
        let scratch = s.app.store.scratch
        let scratchWindow = NSApp.windows.first { $0.windowController is ScratchWindowController }
        let focus = window.firstResponder
        try await s.step("Click Scratch in the rail: its window shows, the mode as it was") {
            try s.user.press(try s.ui.railButton(ScratchStore.name, in: window))
        } expect: {
            try s.check(scratch.isShown, "the Scratch window shown", got: "hidden")
            try s.check(scratchWindow?.isVisible == true, "the Scratch window on screen", got: "off the screen")
            let icon = try s.ui.railButton(ScratchStore.name, in: window)
            try s.check(icon.isAccessibilitySelected(), "the Scratch icon lit", got: "not lit")
            try ScenarioCheckFailure.requireEqual(icon.toolTip, "Scratch (⌘J)", "the Scratch icon's tooltip")
            try ScenarioCheckFailure.requireEqual(project.mode, .backlog, "the mode")
            try s.check(window.firstResponder === focus, "the keyboard where it was", got: s.ui.focus(in: window))
        }

        try await s.step("Click Scratch in the rail again: its window hides, the mode as it was") {
            try s.user.press(try s.ui.railButton(ScratchStore.name, in: window))
        } expect: {
            try s.check(!scratch.isShown, "the Scratch window hidden", got: "shown")
            try s.check(scratchWindow?.isVisible == false, "the Scratch window off the screen", got: "on screen")
            let icon = try s.ui.railButton(ScratchStore.name, in: window)
            try s.check(!icon.isAccessibilitySelected(), "the Scratch icon not lit", got: "lit")
            try ScenarioCheckFailure.requireEqual(project.mode, .backlog, "the mode")
        }
    }

    /// With a workspace, Files shows the copy picker on its own row under its header row.
    private static func copyPickerRow(window: NSWindow, project: ProjectStore, s: ScenarioContext) async throws {
        let question = "Set up workspaces for shop?"
        try await s.step("Press ⌘N (claude in a new workspace)") {
            try s.user.press("n", .command, in: window)
        } expect: {
            _ = try s.ui.requireDialog(question, in: window)
        }

        try await s.step("Click Nothing to set up", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Nothing to set up", in: window, inside: dialog))
        } expect: {
            _ = try s.found(project.workspaces.first, "a workspace")
        }

        try await s.step("Click Files in the rail") {
            try s.user.press(try s.ui.railButton("Files", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .files, "the mode")
            let views = s.ui.views(in: window)
            let panel = try s.found(views.lazy.compactMap { $0 as? SidebarView }.first, "the side panel")
            let files = views.compactMap { $0 as? FilesSidebarView }.flatMap(UIProbe.subtree)
            let segment = try s.found(files.lazy.compactMap { $0 as? SegmentedControl }.first, "Project | Changes")
            try requireFirstRow(segment, in: window, s: s)
            let name = project.mainName
            let label = files.first { ($0 as? TextLabel)?.stringValue == name && !$0.isHiddenOrHasHiddenAncestor }
            let picker = try s.found(label?.superview, "the copy picker showing \(name)", got: s.ui.summary(of: window))
            // Window coordinates grow upwards: a top is a frame's maxY.
            let headerBottom = Metrics.sidebarPadding + DesignTokens.Size.panelHeader
            let pickerTop = panel.convert(panel.bounds, to: nil).maxY - picker.convert(picker.bounds, to: nil).maxY
            let gap = pickerTop - headerBottom
            try s.check(
                (0...DesignTokens.Space.s4).contains(gap),
                "the copy picker on its own row just under the header row",
                got: "\(gap) under it"
            )
        }
        await s.shot("files-copy-picker", of: window)
    }

    /// Fails unless the panel shows the list of workspaces and the Workspaces icon has no dot.
    private static func requireList(in window: NSWindow, s: ScenarioContext) throws {
        let views = s.ui.views(in: window)
        try s.check(views.contains { $0 is SidebarView }, "the side panel on screen", got: "none")
        try s.check(views.contains { $0 is WorkspaceRowView }, "rows of the list of workspaces", got: "none")
        try requireDot(.hidden, in: window, s: s)
    }

    /// Returns the YOUR BRANCH label of the list of workspaces.
    private static func yourBranch(in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let label = s.ui.views(in: window).first { ($0 as? TextLabel)?.stringValue == "YOUR BRANCH" }
        return try s.found(label, "YOUR BRANCH in the panel")
    }

    /// Fails unless the panel names no mode and `first`, the content of its first row, is centred in a
    /// `size-panel-header` row on the panel's top padding: level with the first row of the other modes.
    private static func requireFirstRow(_ first: NSView, in window: NSWindow, s: ScenarioContext) throws {
        let views = s.ui.views(in: window)
        let panel = try s.found(views.lazy.compactMap { $0 as? SidebarView }.first, "the side panel")
        let modes: Set = ["Workspaces", "Sessions", "Review", "Files", "Backlog"]
        let named = views.compactMap { $0 as? NSTextField }
            .filter { $0.isDescendant(of: panel) && !$0.isHiddenOrHasHiddenAncestor && modes.contains($0.stringValue) }
        try s.check(named.isEmpty, "no mode's name in the panel", got: named.map(\.stringValue).joined(separator: ", "))
        // Window coordinates grow upwards: the panel's top is its frame's maxY.
        let centre = panel.convert(panel.bounds, to: nil).maxY - first.convert(first.bounds, to: nil).midY
        let wanted = Metrics.sidebarPadding + DesignTokens.Size.panelHeader / 2
        try s.check(
            abs(centre - wanted) <= 1,
            "\(type(of: first)) centred \(wanted) under the panel's top",
            got: "\(centre)"
        )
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
