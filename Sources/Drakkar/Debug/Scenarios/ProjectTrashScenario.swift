#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Move to Trash… from the row's menu in the project menu under "+": the dialog tells what goes, Undo gives the
/// project back whole, and after Undo the purge runs the workspace's teardown, puts the folder in the Trash (the
/// scenario's own) and erases what Drakkar kept of it.
enum ProjectTrashScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarState/App/AppStore+ProjectTrash.swift",
            "Sources/DrakkarState/App/AppStore+ProjectRemoval.swift",
            "Sources/DrakkarServices/Persistence/TrashedProjectRecord.swift",
            "Sources/DrakkarUI/Welcome/ProjectRowMenu.swift",
            "Sources/DrakkarUI/Welcome/ProjectTrashDialog.swift",
            "Sources/DrakkarUI/Window/ProjectPickerMenu.swift",
            "Sources/DrakkarUI/Window/ProjectClosing.swift",
            "Sources/DrakkarUI/Window/TitleBarView.swift",
            "Sources/DrakkarHost/Files/DiskFiles+Folders.swift",
            "Sources/DrakkarState/App/ActivityCenter.swift",
        ).adding(Scenarios.notices, Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary:
            "Two projects in one window, doomed with a workspace and a teardown: its row's menu under \"+\", Move to "
            + "Trash… shows the folder, the workspace and Drakkar's data with sizes; confirmed, doomed leaves the list "
            + "with Undo, which brings it back; moved again, the purge runs the teardown, the folder lands in the "
            + "Trash and the saved tabs and settings are erased"
    ) { s in
        let (keep, doomed) = try await s.prepare("Make the repositories keep and doomed") {
            (try await s.disk.makeGitRepository("keep"), try await s.disk.makeGitRepository("doomed"))
        }
        let marker = s.root.url.appending(path: "torn-down", directoryHint: .notDirectory)
        _ = try await s.openProject(keep)
        let window = try await s.openProject(doomed)
        let project = try s.ui.project(at: doomed)
        try await s.prepare("Give doomed a teardown that leaves a mark; Undo lasts a minute") {
            let shown = project.workspaceSettings()
            try s.check(
                project.saveWorkspaceSettings(
                    setup: nil,
                    teardown: "sleep 4; touch '\(marker.path(percentEncoded: false))'",
                    copy: shown.copy,
                    shown: shown
                ),
                "the teardown saved",
                got: "refused"
            )
            project.markWorkspaceSetupAnswered()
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
        try await confirm(in: window, s: s)
        try await s.step("Look at the list and the notice") {
        } expect: {
            try s.check(s.app.store.knownProject(at: doomed) == nil, "doomed off the list", got: "still listed")
            try s.check(s.app.store.project(at: doomed) == nil, "doomed closed", got: "still open")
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
            try s.check(s.app.store.knownProject(at: doomed) != nil, "doomed back on the list", got: "not listed")
            try s.check(s.app.store.trashedProjects.isEmpty, "no purge waiting", got: "one waits")
            try s.check(s.disk.exists(workspace), "the workspace still there", got: "gone")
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
            try s.check(s.app.store.trashedProjects.isEmpty, "the purge over", got: "it waits or runs")
            try s.check(!s.disk.exists(doomed), "the folder gone from its place", got: "still there")
            try s.check(!s.disk.exists(workspace), "the workspace erased", got: "still there")
            try s.check(s.disk.exists(marker), "the teardown ran", got: "no mark")
            let bin = s.root.url.appending(path: "Trash", directoryHint: .isDirectory)
            let binned = (try? FileManager.default.contentsOfDirectory(atPath: bin.path(percentEncoded: false))) ?? []
            try s.check(binned.contains { $0.hasSuffix("-doomed") }, "the folder in the Trash", got: "\(binned)")
            try s.check(s.app.store.savedLayout(for: doomed) == nil, "its saved tabs erased", got: "kept")
            try s.check(s.app.store.knownProject(at: doomed) == nil, "doomed off the list", got: "listed")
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
