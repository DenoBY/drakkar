#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

enum NewTabPlaceScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Tabs/NewTabMenu.swift",
            "Sources/DrakkarUI/Tabs/TabStripView.swift",
            "Sources/DrakkarState/Project/Tabs/ProjectTabs+Close.swift",
            "Sources/Drakkar/Debug/Scenarios/MergeToolScenario.swift",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace),
        summary:
            "With claude of a new workspace in front, ⌘T shows IN WORKSPACE over Claude 1 and Shell 2, then IN YOUR "
            + "BRANCH over 3 and 4; Shell 2 opens a shell in the workspace, File › New Shell Tab one right after the "
            + "tab in front, Shell 4 one on your branch; ⇧⌘T brings a closed tab of the workspace back to its place; "
            + "↵ with claude in front opens another claude in the workspace"
    ) { s in
        let repo = try await s.prepare("Make shop") { try await s.disk.makeGitRepository("shop") }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        let onMain = try await opensShell("Choose File › New Shell Tab: on your branch", in: project, s: s) {
            try s.user.choose("File", "New Shell Tab", in: window)
        }
        try s.check(onMain.workspacePath == project.main.path, "the shell on main", got: "another copy")
        let (workspace, pane) = try await MergeToolScenario.claudeInNewWorkspace(
            window: window,
            project: project,
            s: s
        )
        let claude = try s.found(project.activeTab, "the workspace's tab")
        try s.check(claude.orderedPanes.contains { $0 === pane }, "claude's tab in front", got: "another tab")

        try await openMenu(in: window, s: s) {
            try ScenarioCheckFailure.requireEqual(
                NewTabMachinesScenario.menuHeaders(in: window, s: s),
                ["IN WORKSPACE \(workspace.name)", "IN YOUR BRANCH main"],
                "the menu's sections"
            )
            try ScenarioCheckFailure.requireEqual(
                s.ui.menuItems(in: window).map { $0.accessibilityLabel() ?? "" },
                ["Claude", "Shell", "Claude", "Shell"],
                "the menu's rows"
            )
        }
        await s.shot("menu", of: window)
        let second = try await opensShell("Press 2: a shell in the workspace", in: project, s: s) {
            s.user.pressInFocus("2", [], in: window)
        }
        try requireOrder([onMain, claude, second], in: project)
        try s.check(second.workspacePath == workspace.path, "the shell in the workspace", got: "another copy")

        try await s.step("Press ⇧⌘[ (Previous Tab)") {
            try s.user.press("{", .command, in: window)
        } expect: {
            try s.check(project.activeTab === claude, "claude in front", got: "another tab")
        }
        let between = try await opensShell("Choose File › New Shell Tab", in: project, s: s) {
            try s.user.choose("File", "New Shell Tab", in: window)
        }
        try requireOrder([onMain, claude, between, second], in: project)
        await s.shot("after-active", of: window)

        try await s.step("Press ⌘W") {
            try s.user.press("w", .command, in: window)
        } expect: {
            try requireOrder([onMain, claude, second], in: project)
        }
        let reopened = try await opensShell("Press ⇧⌘T (Reopen Closed Tab)", in: project, s: s) {
            try s.user.press("T", .command, in: window)
        }
        try requireOrder([onMain, claude, reopened, second], in: project)
        try s.check(reopened.workspacePath == workspace.path, "back in the workspace", got: "another copy")

        try await openMenu(in: window, s: s) {}
        let onBranch = try await opensShell("Click Shell under IN YOUR BRANCH", in: project, s: s) {
            try s.user.press(try s.found(s.ui.menuItems(in: window).last, "Shell under IN YOUR BRANCH"))
        }
        try requireOrder([onMain, onBranch, claude, reopened, second], in: project)
        try s.check(onBranch.workspacePath == project.main.path, "the shell on main", got: "another copy")

        try await s.step("Press ⇧⌘] (Next Tab)") {
            try s.user.press("}", .command, in: window)
        } expect: {
            try s.check(project.activeTab === claude, "claude in front", got: "another tab")
            let terminal = s.app.pool.existingTerminal(for: pane.id)
            let isShown = terminal.map { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor } == true
            try s.check(isShown, "claude's terminal on screen", got: "hidden")
            try s.check(window.firstResponder === terminal, "the keyboard in claude", got: "elsewhere")
        }
        try await openMenu(in: window, s: s) {}
        let before = Set(project.openTabs.map(\.id))
        try await s.step("Press ↵: claude in the workspace", within: .seconds(30)) {
            s.user.pressInFocus("\r", [], in: window)
        } expect: {
            let tab = try s.found(project.activeTab, "a tab in front")
            try s.check(!before.contains(tab.id), "a new tab in front", got: project.tabState.title(of: tab))
            try s.check(tab.primaryKind == .claude, "a claude tab", got: "a \(tab.primaryKind) tab")
            try s.check(tab.workspacePath == workspace.path, "claude in the workspace", got: "another copy")
        }
    }

    private static func openMenu(
        in window: NSWindow,
        s: ScenarioContext,
        expect: @escaping () throws -> Void
    ) async throws {
        try await s.step("Press ⌘T") {
            try s.user.press("t", .command, in: window)
        } expect: {
            _ = try s.ui.menuItem("Shell", in: window)
            try s.check(
                window.firstResponder is PopupMenu,
                "the menu with the keyboard",
                got: window.firstResponder.map { "\(type(of: $0))" } ?? "nothing"
            )
            try expect()
        }
    }

    private static func opensShell(
        _ name: String,
        in project: ProjectStore,
        s: ScenarioContext,
        action: @escaping () throws -> Void
    ) async throws -> TabModel {
        let before = Set(project.openTabs.map(\.id))
        var opened: TabModel?
        try await s.step(name, within: .seconds(30)) {
            try action()
        } expect: {
            let tab = try s.found(project.activeTab, "a tab in front")
            try s.check(!before.contains(tab.id), "a new tab in front", got: project.tabState.title(of: tab))
            try s.check(tab.primaryKind == .shell, "a shell tab", got: "a \(tab.primaryKind) tab")
            try s.check(
                s.app.pool.foregrounds.ofFocusedPane(in: project) == .prompt,
                "its shell at the prompt",
                got: "the shell still starting"
            )
            opened = tab
        }
        return try s.found(opened, "the new shell tab")
    }

    private static func requireOrder(_ tabs: [TabModel], in project: ProjectStore) throws {
        try ScenarioCheckFailure.requireEqual(
            project.openTabs.map(project.tabState.title),
            tabs.map(project.tabState.title),
            "the tabs of the strip"
        )
        try ScenarioCheckFailure.requireEqual(project.openTabs.map(\.id), tabs.map(\.id), "their order")
    }
}
#endif
