#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Move to Trash… from the row's menu in the project menu under "+": the dialog tells what goes, refuses while work
/// of the project that started after it opened runs, Undo gives the project back whole; a workspace git cannot read
/// is warned of, and after Undo the purge runs the workspace's teardown, puts the folder in the Trash (the scenario's
/// own) and erases what Drakkar kept of it.
enum ProjectTrashScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarState/App/ProjectTrash.swift",
            "Sources/DrakkarState/App/KnownProjects+Removal.swift",
            "Sources/DrakkarServices/Persistence/TrashedProjectRecord.swift",
            "Sources/DrakkarUI/Welcome/ProjectRowMenu.swift",
            "Sources/DrakkarState/App/ProjectRowApp.swift",
            "Sources/DrakkarUI/Welcome/ProjectTrashDialog.swift",
            "Sources/DrakkarUI/Window/ProjectPickerMenu.swift",
            "Sources/DrakkarUI/Window/ProjectClosing.swift",
            "Sources/DrakkarUI/Window/TitleBarView.swift",
            "Sources/DrakkarUI/Window/BranchButton.swift",
            "Sources/DrakkarUI/Window/BranchMenu.swift",
            "Sources/DrakkarUI/Window/NotificationsBell.swift",
            "Sources/DrakkarUI/Window/ProjectTabButton.swift",
            "Sources/DrakkarHost/Files/DiskFiles+Folders.swift",
            "Sources/DrakkarState/App/ActivityCenter.swift",
        ).adding(Scenarios.notices, Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary:
            "Two projects in one window, doomed with a workspace and a teardown: its row's menu under \"+\", Move to "
            + "Trash… shows the folder, the workspace and Drakkar's data with sizes; confirmed while Add to runs, it stays "
            + "with the reason in red and the button grey until Add to ends; confirmed, doomed leaves the list with "
            + "Undo, which brings it back; with the workspace's .git broken, a warning says what could not be read; "
            + "moved again, the purge runs the teardown, the folder lands in the Trash and the saved tabs and settings "
            + "are erased"
    ) { s in
        let (keep, doomed) = try await s.prepare("Make the repositories keep and doomed") {
            (try await s.disk.makeGitRepository("keep"), try await s.disk.makeGitRepository("doomed"))
        }
        let marker = s.root.url.appending(path: "torn-down", directoryHint: .notDirectory)
        _ = try await s.openProject(keep)
        let window = try await s.openProject(doomed)
        let project = try s.ui.project(at: doomed)
        try await s.prepare("Give doomed a teardown that leaves a mark; Undo lasts a minute") {
            let shown = project.settings.snapshot()
            try s.check(
                project.settings.saveWorkspaceSettings(
                    setup: nil,
                    teardown: "sleep 4; touch '\(marker.path(percentEncoded: false))'",
                    copy: shown.copy,
                    shown: shown
                ),
                "the teardown saved",
                got: "refused"
            )
            project.settings.markWorkspaceSetupAnswered()
            s.app.store.trashUndoWindow = .seconds(60)
        }
        var made: URL?
        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let workspace = try s.found(project.workspaces.first, "the new workspace")
            try s.check(!project.isPreparing(workspace), "the workspace set up", got: "still preparing")
            made = workspace.path
        }
        let workspace = try s.found(made, "the new workspace")

        try await openTrashDialog(of: "doomed", in: window, s: s)
        try await s.step("Wait for the sizes") {
        } expect: {
            let dialog = try s.ui.requireDialog("Move doomed to the Trash?", in: window)
            try s.ui.requireDialogFits(dialog, in: window)
            _ = try s.ui.label("WHAT GOES", in: window, inside: dialog)
            _ = try s.ui.label("1 workspace", in: window, inside: dialog)
            _ = try s.ui.label("WARNINGS", in: window, inside: dialog)
            _ = try s.ui.label("doomed is open: it closes first", in: window, inside: dialog)
            try s.check(
                s.ui.labels("counting…", in: window).isEmpty,
                "the sizes counted",
                got: "still counting"
            )
        }
        await s.shot("trash-dialog", of: window)
        let adding = try await s.prepare("Add to dev-1 of doomed starts while the dialog shows") {
            s.app.store.activities.begin(
                "Add to dev-1",
                on: .thisMac,
                place: "doomed",
                by: .user,
                afterQuit: .startsOver,
                cancel: ActivityCancel(title: "Add to dev-1 cancelled") {}
            )
        }
        let refused = "Add to dev-1 runs; try again once it ends"
        try await s.step("Click Move to Trash") {
            let dialog = try s.ui.requireDialog("Move doomed to the Trash?", in: window)
            try s.user.press(try s.ui.button("Move to Trash", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Move doomed to the Trash?", in: window)
            try s.ui.requireDialogFits(dialog, in: window)
            _ = try s.ui.label(refused, in: window, inside: dialog)
            let button = try s.ui.button("Move to Trash", in: window, inside: dialog)
            try s.check(!button.isEnabled, "Move to Trash grey", got: "enabled")
            try s.check(s.app.store.knownProjects.knownProject(at: doomed) != nil, "doomed still listed", got: "gone")
        }
        await s.shot("trash-refused", of: window)
        try await s.prepare("Add to dev-1 ends") { adding.end() }
        try await s.step("Look at the dialog") {
        } expect: {
            let dialog = try s.ui.requireDialog("Move doomed to the Trash?", in: window)
            try s.check(s.ui.labels(refused, in: window).isEmpty, "the reason gone", got: "still shown")
            let button = try s.ui.button("Move to Trash", in: window, inside: dialog)
            try s.check(button.isEnabled, "Move to Trash enabled", got: "grey")
        }
        try await confirm(in: window, s: s)
        try await s.step("Look at the list and the notice") {
        } expect: {
            try s.check(
                s.app.store.knownProjects.knownProject(at: doomed) == nil,
                "doomed off the list",
                got: "still listed"
            )
            try s.check(s.app.store.appWindows.project(at: doomed) == nil, "doomed closed", got: "still open")
            _ = try s.notice(
                "doomed moved to the Trash",
                saying: "1 workspace with it; its teardown runs in 2 minutes.",
                in: window
            )
            try s.check(s.disk.exists(doomed), "the folder still in place during Undo", got: "gone")
        }
        await s.shot("trashed", of: window)
        try await s.step("Click Undo in the notice") {
            let notice = try s.notice("doomed moved to the Trash", in: window)
            try s.user.press(try s.ui.button("Undo", in: window, inside: notice))
        } expect: {
            try s.check(
                s.app.store.knownProjects.knownProject(at: doomed) != nil,
                "doomed back on the list",
                got: "not listed"
            )
            try s.check(s.app.store.projectTrash.trashedProjects.isEmpty, "no purge waiting", got: "one waits")
            try s.check(s.disk.exists(workspace), "the workspace still there", got: "gone")
        }

        let gitFile = workspace.appending(path: ".git", directoryHint: .notDirectory)
        let link = try await s.prepare("Point the workspace's .git at a folder that is not there") {
            let link = try String(contentsOf: gitFile, encoding: .utf8)
            try "gitdir: \(s.root.url.path(percentEncoded: false))gone/.git/worktrees/ws-1\n"
                .write(to: gitFile, atomically: true, encoding: .utf8)
            return link
        }
        try await openTrashDialog(of: "doomed", in: window, s: s)
        try await s.step("Wait for the sizes") {
        } expect: {
            let dialog = try s.ui.requireDialog("Move doomed to the Trash?", in: window)
            try s.ui.requireDialogFits(dialog, in: window)
            _ = try s.ui.label(
                "Some workspaces or changes could not be read — they go to the Trash too",
                in: window,
                inside: dialog
            )
            let reason = s.ui.views(in: window).compactMap { $0 as? NSTextField }
                .first { $0.isDescendant(of: dialog) && $0.stringValue.hasPrefix("git: ") }
            try s.check(
                // The sentence is git's and changes with its version: "not a git repository", "gitfile does not point…".
                reason?.stringValue.hasPrefix("git: fatal: ") == true,
                "git's reason under it",
                got: reason?.stringValue ?? "none"
            )
            let button = try s.ui.button("Move to Trash", in: window, inside: dialog)
            try s.check(button.isEnabled, "Move to Trash enabled", got: "grey")
            try s.check(s.ui.labels("counting…", in: window).isEmpty, "the sizes counted", got: "still counting")
        }
        await s.shot("trash-unread", of: window)
        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Move doomed to the Trash?", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Move doomed to the Trash?", in: window) == nil, "the dialog closed", got: "open")
        }
        try await s.prepare("Point the workspace's .git back") {
            try link.write(to: gitFile, atomically: true, encoding: .utf8)
        }

        try await s.prepare("Undo lasts 3 s") {
            s.app.store.trashUndoWindow = .seconds(3)
        }
        try await openTrashDialog(of: "doomed", in: window, s: s)
        try await confirm(in: window, s: s)
        try await s.step("Wait for the purge to show in the corner", within: .seconds(30)) {
        } expect: {
            let corner = try s.ui.activityCorner(in: window)
            let told = corner.accessibilityValue() as? String ?? ""
            try s.check(
                told.hasPrefix("Erasing doomed · teardown 1 of 1"),
                "the purge's teardown in the corner",
                got: told
            )
        }
        await s.shot("purge-in-corner", of: window)
        try await s.step("Wait for the purge", within: .seconds(60)) {
        } expect: {
            try s.check(s.app.store.projectTrash.trashedProjects.isEmpty, "the purge over", got: "it waits or runs")
            try s.check(!s.disk.exists(doomed), "the folder gone from its place", got: "still there")
            try s.check(!s.disk.exists(workspace), "the workspace erased", got: "still there")
            try s.check(s.disk.exists(marker), "the teardown ran", got: "no mark")
            let bin = s.root.url.appending(path: "Trash", directoryHint: .isDirectory)
            let binned = (try? FileManager.default.contentsOfDirectory(atPath: bin.path(percentEncoded: false))) ?? []
            try s.check(binned.contains { $0.hasSuffix("-doomed") }, "the folder in the Trash", got: "\(binned)")
            try s.check(s.app.store.knownProjects.savedLayout(for: doomed) == nil, "its saved tabs erased", got: "kept")
            try s.check(s.app.store.knownProjects.knownProject(at: doomed) == nil, "doomed off the list", got: "listed")
            try s.check(s.ui.hasNoActivityCorner(in: window), "the corner empty again", got: "the corner")
        }
    }

    /// Opens the project menu under "+", right-clicks the row of `name` and clicks Move to Trash….
    private static func openTrashDialog(of name: String, in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click + (Open a project)") {
            try s.user.press(try plusButton(in: window, s: s))
        } expect: {
            _ = try pickerRow(of: name, in: window, s: s)
        }
        try await s.step("Right-click \(name) in the menu") {
            try s.user.rightClick(try pickerRow(of: name, in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Move to Trash…", in: window)
            _ = try pickerRow(of: name, in: window, s: s)
        }
        await s.shot("picker-row-menu", of: window)
        try await s.step("Click Move to Trash…") {
            try s.user.press(try s.ui.menuItem("Move to Trash…", in: window))
        } expect: {
            _ = try s.ui.requireDialog("Move \(name) to the Trash?", in: window)
        }
    }

    private static func confirm(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click Move to Trash", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Move doomed to the Trash?", in: window)
            try s.user.press(try s.ui.button("Move to Trash", in: window, inside: dialog))
        } expect: {
            try s.check(
                s.ui.views(in: window).compactMap { $0 as? DialogView }.isEmpty,
                "the dialog closed",
                got: "still open"
            )
        }
    }

    private static func plusButton(in window: NSWindow, s: ScenarioContext) throws -> NSView {
        try s.found(
            s.ui.views(in: window).compactMap { $0 as? ChromeButton }
                .first { $0.toolTip?.hasPrefix("Open a project") == true && UIProbe.isOnScreen($0) },
            "the + button"
        )
    }

    /// The row of `name` in the project menu under "+".
    private static func pickerRow(of name: String, in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let rows = s.ui.views(in: window).filter {
            String(describing: type(of: $0)) == "PickerRowView" && UIProbe.isOnScreen($0)
        }
        return try s.found(
            rows.first { row in UIProbe.subtree(row).contains { ($0 as? NSTextField)?.stringValue == name } },
            "the row of \(name) in the project menu"
        )
    }
}
#endif
