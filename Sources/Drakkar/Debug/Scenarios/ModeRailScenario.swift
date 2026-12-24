#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The mode rail at the window's left edge, the right rail with Files, and the View menu's modes.
///
/// A click on an icon switches the mode; Sessions and Backlog have no side panel, the bars over their lists as tall
/// as the inner tab strip with their controls on its line; a click on the current
/// Workspaces icon hides its panel, and the icon then wears the project's status dot, which it drops while the
/// list of workspaces is on screen. Files on the right rail shows its tree in a panel on the right, the list staying
/// on the left; a file clicked there opens as a tab of the strip, the split buttons gone while it is in front, the
/// panel staying and the editor ending at its divider, at the right rail while ⇧⌘E hides it; ⌘W closes the tab, ⇧⌘E hides the panel. The panel names no mode: the first row of Workspaces
/// (YOUR BRANCH), Changes (the target) and Files (FILES and the tree buttons) sits on the inner tab strip's line in
/// each, level with the rail icons and the strip's split buttons, and with a workspace the copy of the tab in front, a
/// plain label, takes its own row under the Files header. View › Review opens the Changes panel on the right in place
/// of Files, the mode, the list of workspaces and the tabs staying; ⇧⌘R and Changes on the right
/// rail hide and show it, and Files there takes the column back; no mode of the left rail is Review. View › Hide
/// Sidebar is off in Sessions. ⌘3 shows the Backlog,
/// the third icon. The Git log icon at the left rail's bottom, under Scratch and the Inbox, opens and closes the log
/// without changing the mode and is lit while the log is open; the title bar has no Git log button. The Scratch icon,
/// no mode either, shows and hides the Scratch window without changing the mode and is lit while the window is
/// shown.
enum ModeRailScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Sidebar/ModeRail.swift",
            "Sources/DrakkarUI/Sidebar/SidebarView.swift",
            "Sources/DrakkarUI/Files/FilesSidebarView.swift",
            "Sources/DrakkarUI/Window/ProjectView.swift",
            "Sources/DrakkarUI/Window/RightColumnView.swift",
            "Sources/DrakkarUI/Review/ReviewPanelView.swift",
            "Sources/DrakkarUI/Tabs/WorkspacesArea.swift",
            "Sources/DrakkarUI/Sessions/SessionsMode.swift",
            "Sources/DrakkarUI/Sessions/SessionFiltersBar.swift",
            "Sources/DrakkarUI/Backlog/BacklogMode.swift",
            "Sources/DrakkarUI/Backlog/BacklogList.swift",
            "Sources/DrakkarUI/App/Keymap.swift",
        ),
        summary:
            "Rail icons switch the mode; Sessions and Backlog have no panel, their bars on the tab strip's line; "
            + "the current Workspaces icon hides its "
            + "panel and then shows the status dot, gone again with the list; Files on the right rail shows its tree "
            + "on the right, a file there opens as a tab of the strip without split buttons, its editor ending at the "
            + "panel's divider, ⌘W closes it, ⇧⌘E hides the panel; the panel names no mode and its first row is level in Workspaces, Changes and Files, "
            + "on the tab strip's line with the rail icons and the split buttons, the "
            + "copy of the tab in front on its own row under it; View › Review opens Changes on the right, list and tabs "
            + "staying, ⇧⌘R and its rail icon hide and show it, Files takes its place; View › Hide Sidebar is off in "
            + "Sessions; ⌘3 shows the Backlog; the Git log icon at the foot opens and closes the log in place, lit "
            + "while it is open; the Scratch icon shows and hides the Scratch window in place, lit while it is shown"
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
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
            try requireList(in: window, s: s)
            try requireFirstRow(try yourBranch(in: window, s: s), in: window, s: s)
            try s.ui.requireOnStripLine(try s.ui.railButton("Workspaces", in: window), in: window)
            let split = s.ui.views(in: window).first { $0.toolTip?.hasPrefix("Split right") == true }
            try s.ui.requireOnStripLine(try s.found(split, "the Split right button"), in: window)
        }
        await s.shot("workspaces", of: window)

        try await s.step("Click Sessions in the rail") {
            try s.user.press(try s.ui.railButton("Sessions", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .sessions, "the mode")
            try requireNoPanel(in: window, s: s)
            try requireDot(project.status.dotStyle, in: window, s: s)
            let live = s.ui.views(in: window).first {
                $0.accessibilityRole() == .checkBox && $0.accessibilityLabel() == "Live only" && UIProbe.isOnScreen($0)
            }
            let toggle = try s.found(live, "the Live only filter")
            try s.ui.requireStripHigh(try s.found(toggle.superview, "the filters row"), in: window)
            try s.ui.requireOnStripLine(toggle, in: window)
        }
        await s.shot("sessions", of: window)

        try await s.step("Click Backlog in the rail") {
            try s.user.press(try s.ui.railButton("Backlog", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .backlog, "the mode")
            try requireNoPanel(in: window, s: s)
            let query = try BacklogScenario.query(in: window, s: s)
            let bar = try s.found(query.superview?.superview, "the bar over the list")
            try s.ui.requireStripHigh(bar, in: window)
            try s.ui.requireOnStripLine(query, in: window)
            try s.ui.requireOnStripLine(try s.ui.button("New task", in: window, inside: bar), in: window)
        }

        try await s.step("Click Workspaces in the rail") {
            try s.user.press(try s.ui.railButton("Workspaces", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
            try requireList(in: window, s: s)
        }

        try await s.step("Click Workspaces in the rail again") {
            try s.user.press(try s.ui.railButton("Workspaces", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
            try s.check(project.viewState.isSidebarHidden, "the panel hidden", got: "shown")
            try requireNoPanel(in: window, s: s)
            try requireDot(project.status.dotStyle, in: window, s: s)
        }

        try await s.step("Click Workspaces in the rail: the list back") {
            try s.user.press(try s.ui.railButton("Workspaces", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
            try requireList(in: window, s: s)
        }

        try await filesPanel(window: window, project: project, s: s)

        try await s.step("Choose View › Review") {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            try s.check(project.viewState.isChangesPanelShown, "the Changes panel", got: "hidden")
            try requireChanges(project: project, in: window, s: s)
            try s.check(
                (try? s.ui.railButton("Review", in: window)) == nil,
                "no Review icon on the rails",
                got: "a Review icon"
            )
            try s.check(
                !s.ui.views(in: window).contains { $0 is FilesSidebarView },
                "no Files tree beside Changes",
                got: "the Files tree"
            )
            try requireFirstRow(try s.ui.reviewTargetChip(in: window), in: window, s: s)
            let button = try s.ui.railButton("Changes", in: window)
            try ScenarioCheckFailure.requireEqual(button.toolTip, "Changes (⇧⌘R)", "the Changes icon's tooltip")
            let files = try s.ui.railButton("Files", in: window)
            let ask = try s.ui.railButton("Ask", in: window)
            let tops = [files, button, ask].map { $0.convert($0.bounds, to: nil).maxY }
            try s.check(tops == tops.sorted(by: >), "Files, Changes, Ask top to bottom", got: "\(tops)")
        }
        await s.shot("review", of: window)

        try await s.step("Press ⇧⌘R: the panel hides") {
            try s.user.press("r", [.command, .shift], in: window)
        } expect: {
            try s.check(!project.viewState.isChangesPanelShown, "the Changes panel hidden", got: "shown")
        }

        try await s.step("Press ⇧⌘R again: the panel is back") {
            try s.user.press("r", [.command, .shift], in: window)
        } expect: {
            try requireChanges(project: project, in: window, s: s)
        }

        try await s.step("Click Changes in the right rail: the panel hides") {
            try s.user.press(try s.ui.railButton("Changes", in: window))
        } expect: {
            try s.check(!project.viewState.isChangesPanelShown, "the Changes panel hidden", got: "shown")
            try s.check((try? s.ui.reviewTargetChip(in: window)) == nil, "no Changes on screen", got: "the panel")
            let button = try s.ui.railButton("Changes", in: window)
            try s.check(!button.isAccessibilitySelected(), "the Changes icon not lit", got: "lit")
            try requireList(in: window, s: s)
        }

        try await s.step("Click Changes in the right rail again") {
            try s.user.press(try s.ui.railButton("Changes", in: window))
        } expect: {
            try requireChanges(project: project, in: window, s: s)
        }

        try await s.step("Click Files in the right rail: Files in place of Changes") {
            try s.user.press(try s.ui.railButton("Files", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
            try s.check(project.viewState.isFilesPanelShown, "the Files panel shown", got: "hidden")
            try s.check(
                s.ui.views(in: window).contains { $0 is FilesSidebarView },
                "the Files tree on screen",
                got: s.ui.summary(of: window)
            )
            try s.check(!project.viewState.isChangesPanelShown, "the Changes panel closed", got: "shown")
            try s.check((try? s.ui.reviewTargetChip(in: window)) == nil, "no Changes on screen", got: "the panel")
        }

        try await s.step("Choose View › Sessions") {
            try s.user.choose("View", "Sessions", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .sessions, "the mode")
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
            try s.check(!project.viewState.isSidebarHidden, "the panel left as it was", got: "hidden")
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
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .backlog, "the mode")
            try requireNoPanel(in: window, s: s)
            try s.check(!project.viewState.isGitLogOpen, "the Git log closed", got: "open")
        }

        try await s.step("Click Git log in the rail") {
            try s.user.press(try s.ui.railButton("Git log", in: window))
        } expect: {
            try s.check(project.viewState.isGitLogOpen, "the Git log open", got: "closed")
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .backlog, "the mode")
            let icon = try s.ui.railButton("Git log", in: window)
            try s.check(icon.isAccessibilitySelected(), "the Git log icon lit", got: "not lit")
            try ScenarioCheckFailure.requireEqual(icon.toolTip, "Git log (⌘9)", "the Git log icon's tooltip")
            // Window coordinates grow upwards: under the Inbox is a lower maxY.
            let scratch = try s.ui.railButton("Scratch", in: window)
            let scratchFrame = scratch.convert(scratch.bounds, to: nil)
            let inbox = try s.ui.railButton("Inbox", in: window).convert(NSRect.zero, to: nil)
            try s.check(scratchFrame.minY > inbox.minY, "the Scratch icon over the Inbox", got: "under it")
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
            try s.check(!project.viewState.isGitLogOpen, "the Git log closed", got: "open")
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .backlog, "the mode")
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
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .backlog, "the mode")
            try s.check(window.firstResponder === focus, "the keyboard where it was", got: s.ui.focus(in: window))
        }

        try await s.step("Click Scratch in the rail again: its window hides, the mode as it was") {
            try s.user.press(try s.ui.railButton(ScratchStore.name, in: window))
        } expect: {
            try s.check(!scratch.isShown, "the Scratch window hidden", got: "shown")
            try s.check(scratchWindow?.isVisible == false, "the Scratch window off the screen", got: "on screen")
            let icon = try s.ui.railButton(ScratchStore.name, in: window)
            try s.check(!icon.isAccessibilitySelected(), "the Scratch icon not lit", got: "lit")
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .backlog, "the mode")
        }
    }

    /// Files on the right rail: the tree on the right of the list, a file of it as a tab of the strip, ⌘W, ⇧⌘E.
    private static func filesPanel(window: NSWindow, project: ProjectStore, s: ScenarioContext) async throws {
        try await s.step("Click Files in the right rail") {
            try s.user.press(try s.ui.railButton("Files", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
            try s.check(project.viewState.isFilesPanelShown, "the Files panel shown", got: "hidden")
            try requireList(in: window, s: s)
            let views = s.ui.views(in: window)
            let tree = try s.found(
                views.first { $0 is FilesSidebarView },
                "the Files tree",
                got: s.ui.summary(of: window)
            )
            let list = try s.found(views.first { $0 is SidebarView }, "the side panel")
            try s.check(
                tree.convert(tree.bounds, to: nil).minX > list.convert(list.bounds, to: nil).maxX,
                "the Files tree right of the list",
                got: "left of it"
            )
            try s.check(
                s.ui.treeRowNames(in: window).contains("README.md"),
                "README.md in the tree",
                got: s.ui.treeRowNames(in: window).joined(separator: " | ")
            )
            try requireFirstRow(try s.ui.label("FILES", in: window, inside: tree), in: window, s: s)
            try requireFirstRow(try s.ui.treeButton("Expand all", in: window), in: window, s: s)
            let button = try s.ui.railButton("Files", in: window)
            try s.ui.requireOnStripLine(button, in: window)
            try s.check(button.isAccessibilitySelected(), "the Files icon lit", got: "not lit")
            try ScenarioCheckFailure.requireEqual(button.toolTip, "Files (⇧⌘E)", "the Files icon's tooltip")
            let left = s.ui.views(in: window).filter { $0 is ModeRail }.flatMap(UIProbe.subtree)
            let modes = left.compactMap { $0.accessibilityLabel() }.filter { $0 == "Files" || $0 == "Review" }
            try s.check(modes.isEmpty, "no Files or Review on the left rail", got: modes.joined(separator: ", "))
        }
        await s.shot("files", of: window)

        try await s.step("Click README.md in the tree") {
            try s.user.press(try s.ui.treeRow("README.md", in: window))
        } expect: {
            let tab = try s.found(project.activeTab, "a tab in front")
            try s.check(tab.isFile, "README.md's tab in front", got: project.tabState.title(of: tab))
            try ScenarioCheckFailure.requireEqual(project.tabState.title(of: tab), "README.md", "the tab in front")
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, 2, "the open tabs")
            try s.check(project.openTabs.last === tab, "the file's tab at the end", got: "elsewhere")
            try s.check(project.viewState.isFilesPanelShown, "the Files panel left shown", got: "hidden")
            let split = s.ui.views(in: window).filter { $0.toolTip?.hasPrefix("Split right") == true }
            try s.check(split.isEmpty, "no split buttons", got: "\(split.count)")
            try requireEditorBesideFiles(in: window, s: s)
        }
        await s.shot("file-tab", of: window)

        try await s.step("Press ⇧⌘E with the file in front: the panel hides, the editor reaches the right rail") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            try s.check(!project.viewState.isFilesPanelShown, "the Files panel hidden", got: "shown")
            let editor = try s.ui.editorText(in: window)
            let scroll = try s.found(editor.enclosingScrollView, "the editor's scroll view")
            let rail = try s.found(s.ui.views(in: window).first { $0 is PanelRail }, "the right rail")
            let right = scroll.convert(scroll.bounds, to: nil).maxX
            let railLeft = rail.convert(rail.bounds, to: nil).minX
            try s.check(
                abs(right - railLeft) <= 0.5,
                "the editor ending at the right rail, \(railLeft)",
                got: "\(right)"
            )
        }

        try await s.step("Press ⇧⌘E again: the panel back, the editor ends at its divider") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            try s.check(project.viewState.isFilesPanelShown, "the Files panel shown", got: "hidden")
            try requireEditorBesideFiles(in: window, s: s)
        }

        try await s.step("Press ⌘W: the file's tab closes") {
            try s.user.press("w", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, 1, "the open tabs")
            try s.check(project.activeTab?.isFile == false, "the shell's tab in front", got: "a file's")
            try s.check(project.viewState.isFilesPanelShown, "the Files panel left shown", got: "hidden")
        }

        try await s.step("Press ⇧⌘E: the Files panel hides") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            try s.check(!project.viewState.isFilesPanelShown, "the Files panel hidden", got: "shown")
            try s.check(
                !s.ui.views(in: window).contains { $0 is FilesSidebarView },
                "no Files tree on screen",
                got: "the tree"
            )
            try requireList(in: window, s: s)
        }
    }

    /// With a workspace, the Files panel shows the copy of the tab in front, a label on its own row under the header.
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
            let workspace = try s.found(project.workspaces.first, "a workspace")
            try s.check(
                project.activeTab.map(project.workspace(of:)) === workspace,
                "the workspace's tab in front",
                got: project.activeTab.map(project.tabState.title(of:)) ?? "none"
            )
        }

        try await s.step("Look at the Files panel: the workspace's copy over the tree") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
            let views = s.ui.views(in: window)
            let panel = try s.found(views.lazy.compactMap { $0 as? SidebarView }.first, "the side panel")
            let files = views.compactMap { $0 as? FilesSidebarView }.flatMap(UIProbe.subtree)
            let title = files.first { ($0 as? TextLabel)?.stringValue == "FILES" }
            try requireFirstRow(try s.found(title, "FILES over the tree"), in: window, s: s)
            let name = try s.found(project.workspaces.first, "a workspace").name
            let label = files.first { ($0 as? TextLabel)?.stringValue == name && !$0.isHiddenOrHasHiddenAncestor }
            let row = try s.found(label?.superview, "the copy \(name) over the tree", got: s.ui.summary(of: window))
            try s.check(!row.isAccessibilityElement(), "the copy's row a label, not a button", got: "a button")
            // Window coordinates grow upwards: a top is a frame's maxY.
            let headerBottom = Metrics.panelContentTop + DesignTokens.Size.panelHeader
            let rowTop = panel.convert(panel.bounds, to: nil).maxY - row.convert(row.bounds, to: nil).maxY
            let gap = rowTop - headerBottom
            try s.check(
                (0...DesignTokens.Space.s4).contains(gap),
                "the copy's row just under the header row",
                got: "\(gap) under it"
            )
        }
        await s.shot("files-copy-row", of: window)
    }

    /// Fails unless the editor of the file in front ends where the Files panel begins, at the panel's divider: none of
    /// its text, scroller or change map under the panel.
    private static func requireEditorBesideFiles(in window: NSWindow, s: ScenarioContext) throws {
        let editor = try s.ui.editorText(in: window)
        let scroll = try s.found(editor.enclosingScrollView, "the editor's scroll view")
        let tree = try s.found(s.ui.views(in: window).first { $0 is FilesSidebarView }, "the Files tree")
        let panel = try s.found(tree.superview, "the Files panel")
        let right = scroll.convert(scroll.bounds, to: nil).maxX
        let divider = panel.convert(panel.bounds, to: nil).minX
        try s.check(
            abs(right - divider) <= 0.5,
            "the editor ending at the Files panel's divider, \(divider)",
            got: "\(right)"
        )
    }

    /// Fails unless Changes is open right of the tabs in Workspaces, its icon lit, the list of workspaces and the tab
    /// strip where they were.
    private static func requireChanges(project: ProjectStore, in window: NSWindow, s: ScenarioContext) throws {
        try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
        try s.check(project.viewState.isChangesPanelShown, "the Changes panel", got: "hidden")
        try requireList(in: window, s: s)
        let strip = try s.ui.tabStrip(in: window)
        try ScenarioCheckFailure.requireEqual(strip.tabs.count, project.openTabs.count, "the tabs in the strip")
        let chip = try s.ui.reviewTargetChip(in: window)
        try s.check(
            chip.convert(chip.bounds, to: nil).minX > strip.strip.convert(strip.strip.bounds, to: nil).maxX,
            "Changes right of the tabs",
            got: "left of their end"
        )
        let button = try s.ui.railButton("Changes", in: window)
        try s.check(button.isAccessibilitySelected(), "the Changes icon lit", got: "not lit")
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

    /// Fails unless the panel names no mode and `first`, the content of its first row, is centred on the inner tab
    /// strip's line: level with the first row of the other modes.
    private static func requireFirstRow(_ first: NSView, in window: NSWindow, s: ScenarioContext) throws {
        let views = s.ui.views(in: window)
        let panel = try s.found(views.lazy.compactMap { $0 as? SidebarView }.first, "the side panel")
        let modes: Set = ["Workspaces", "Sessions", "Review", "Files", "Backlog"]
        let named = views.compactMap { $0 as? NSTextField }
            .filter { $0.isDescendant(of: panel) && !$0.isHiddenOrHasHiddenAncestor && modes.contains($0.stringValue) }
        try s.check(named.isEmpty, "no mode's name in the panel", got: named.map(\.stringValue).joined(separator: ", "))
        try s.ui.requireOnStripLine(first, in: window)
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
#endif
