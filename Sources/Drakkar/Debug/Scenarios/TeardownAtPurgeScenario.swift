#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// A teardown that fails when the trash is purged, from Delete to Erase anyway.
///
/// The project's teardown runs when the trash is purged, not at Delete: Delete says only `ws-1 deleted`
/// with Undo; once Undo is over the teardown runs in the trashed folder, under the workspace's own folder
/// name, and fails. `ws-1 · teardown failed` comes with Run teardown again, Show full output and Erase
/// anyway, and Workspace settings lists the entry under Teardown failed with the same actions on a right
/// click. Run teardown again there shows in the corner of background tasks and fails again; Erase anyway on
/// the new notice erases the folder.
///
/// Undo lasts a few seconds here instead of two minutes, so the purge comes within a step.
enum TeardownAtPurgeScenario {
    /// Waits, so the running state of Run teardown again shows, then fails as a database still in use does.
    static let teardown =
        "sleep 2; echo \"Dropping app_$DRAKKAR_WORKSPACE_KEY in $(basename \"$PWD\")\"; "
        + "echo \"ERROR: database app_$DRAKKAR_WORKSPACE_KEY is being accessed by other users\" >&2; exit 1"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarState/App/WorkspaceTrash.swift",
            "Sources/DrakkarUI/Window/ProjectWindowController.swift",
            "Sources/DrakkarUI/Window/FailedTeardownOutput.swift",
            "Sources/DrakkarUI/Components/StatusDot.swift",
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceSettingsView.swift",
            "Sources/DrakkarUI/WorkspaceSettings/FailedTeardownsField.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsForm.swift",
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceSettingsForm+Card.swift",
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceSettingsSheet.swift",
            "Sources/DrakkarUI/WorkspaceSettings/SettingsRowParts.swift",
            "Sources/DrakkarUI/WorkspaceSettings/RunSetupDialog.swift",
            "Sources/Drakkar/Debug/Scenarios/WorkspaceSettingsScenario.swift",
        ).adding(Scenarios.notices, Scenarios.tabs, Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary:
            "Delete a workspace whose teardown fails: ws-1 deleted with Undo; after Undo the teardown runs in the "
            + "trashed ws-1 and ws-1 · teardown failed comes with Run teardown again, Show full output and Erase "
            + "anyway; Workspace settings lists it under Teardown failed with the same menu; Run teardown again "
            + "there shows in the corner of background tasks and fails again; Erase anyway on that notice erases "
            + "the folder"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        try await s.prepare("Set up shop with a teardown that fails; Undo lasts 3 s") {
            let shown = project.settings.snapshot()
            try s.check(
                project.settings.saveWorkspaceSettings(setup: nil, teardown: teardown, copy: shown.copy, shown: shown),
                "the teardown saved",
                got: "refused"
            )
            project.settings.markWorkspaceSetupAnswered()
            s.app.store.trashUndoWindow = .seconds(3)
            s.ui.exposeSwiftUIAccessibility()
        }

        var made: WorkspaceModel?
        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let workspace = try s.found(project.workspaces.first, "the new workspace")
            try s.check(!project.isPreparing(workspace), "the workspace set up", got: "still preparing")
            let row = try s.ui.workspaceRow(workspace.name, in: window)
            try s.check(UIProbe.isOnScreen(row), "the \(workspace.name) row laid out", got: "not yet")
            made = workspace
        }
        let workspace = try s.found(made, "the new workspace")
        let name = workspace.name

        try await s.step("Right-click the \(name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: window)
        }
        try await s.step("Click Delete workspace…") {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            _ = try s.ui.label("teardown runs when Undo is over", in: window, inside: dialog)
        }
        await s.shot("delete", of: window)

        var trashed: URL?
        try await s.step("Confirm the deletion", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            try s.user.press(try confirmButton(in: dialog, window: window, s: s))
        } expect: {
            try s.check(!s.disk.exists(workspace.path), "the worktree folder gone", got: "it is still there")
            _ = try s.ui.label("\(name) deleted", in: window)
            try s.check(
                s.ui.labels("\(name) · teardown failed", in: window).isEmpty,
                "no teardown notice yet",
                got: "the teardown already ran"
            )
            let entry = try s.found(try trashEntry(of: workspace, repo: repo, s: s), "the trashed folder")
            try s.check(
                entry.lastPathComponent == workspace.path.lastPathComponent,
                "the folder's own name",
                got: entry.path
            )
            trashed = entry
        }
        await s.shot("deleted", of: window)
        let folder = try s.found(trashed, "the trashed folder")

        try await s.step("Wait for Undo to end: the teardown runs and fails", within: .seconds(30)) {
        } expect: {
            try requireFailedNotice(name, in: window, s: s)
            try s.check(s.disk.exists(folder), "the folder kept in the trash", got: "erased")
        }
        await s.shot("teardown-failed", of: window)

        try await s.step("Click Show full output") {
            let notice = try s.notice("\(name) · teardown failed", in: window)
            try s.user.press(try s.ui.button("Show full output", in: window, inside: notice))
        } expect: {
            let dialog = try s.ui.requireDialog("Teardown output", in: window)
            // The teardown ran in the trashed folder, which kept the workspace's folder name.
            let printed =
                UIProbe.subtree(dialog).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: "\n")
                + UIProbe.subtree(dialog).compactMap { ($0 as? NSTextView)?.string }.joined(separator: "\n")
            try s.check(
                printed.contains("in \(workspace.path.lastPathComponent)") && printed.contains("ERROR: database"),
                "what the teardown printed in \(workspace.path.lastPathComponent)",
                got: printed
            )
        }
        try await s.step("Click Close") {
            let dialog = try s.ui.requireDialog("Teardown output", in: window)
            try s.user.press(try s.ui.button("Close", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Teardown output", in: window) == nil, "the output closed", got: "open")
            try s.check(
                s.app.store.workspaceTrash.failedTeardowns(of: repo).count == 1,
                "the entry listed",
                got: "none"
            )
        }

        try await s.step("Open Workspace settings") {
            try s.user.press(try WorkspaceSettingsScenario.moreButton(in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Workspace settings…", in: window)
        }
        try await s.step("Click Workspace settings…") {
            try s.user.press(try s.ui.menuItem("Workspace settings…", in: window))
        } expect: {
            try s.check(s.ui.showsText("Teardown failed", in: window), "the Teardown failed section", got: "none")
            try s.check(
                s.ui.showsText("Runs when a deleted workspace is erased.", in: window),
                "the Teardown hint",
                got: ""
            )
            try s.check(s.ui.showsText(name, in: window), "the \(name) row", got: s.ui.buttonSummary(in: window))
            try s.check(s.ui.showsText("exit 1 · just now", in: window), "exit 1 · just now", got: "")
            // SwiftUI places the row's right-click area on a later pass than its texts.
            let row = try failedRow(name, in: window, s: s)
            try s.check(UIProbe.isOnScreen(row), "the \(name) row laid out", got: "not yet")
        }
        await s.shot("settings-teardown-failed", of: window)

        try await s.step("Right-click the \(name) row of Teardown failed") {
            try s.user.rightClick(try failedRow(name, in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Run teardown again", in: window)
            _ = try s.ui.menuItem("Show full output", in: window)
            _ = try s.ui.menuItem("Erase anyway", in: window)
        }
        await s.shot("settings-menu", of: window)
        try await s.step("Click Show full output in the menu") {
            try s.user.press(try s.ui.menuItem("Show full output", in: window))
        } expect: {
            _ = try s.ui.requireDialog("Teardown output", in: window)
        }
        try await s.step("Close the output") {
            let dialog = try s.ui.requireDialog("Teardown output", in: window)
            try s.user.press(try s.ui.button("Close", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Teardown output", in: window) == nil, "the output closed", got: "open")
            let row = try failedRow(name, in: window, s: s)
            try s.check(UIProbe.isOnScreen(row), "the \(name) row laid out", got: "not yet")
        }
        try await s.step("Right-click the \(name) row of Teardown failed again") {
            try s.user.rightClick(try failedRow(name, in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Run teardown again", in: window)
        }
        try await s.step("Click Run teardown again in the menu") {
            try s.user.press(try s.ui.menuItem("Run teardown again", in: window))
        } expect: {
            let told = try s.ui.activityCorner(in: window).accessibilityValue() as? String ?? ""
            try s.check(
                told.hasPrefix("Running teardown of \(name)"),
                "the teardown in the corner of background tasks",
                got: told
            )
        }
        await s.shot("running", of: window)
        try await s.step("Close the sheet") {
            try s.user.press(try s.ui.accessibleButton("Cancel", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Teardown failed", in: window), "the sheet closed", got: "open")
        }
        try await s.step("Wait for the teardown: it fails again", within: .seconds(30)) {
        } expect: {
            // The notice of the first failure stays while the teardown runs again, and Erase anyway does nothing
            // until the run is over: the run has to end first.
            let listed = s.app.store.workspaceTrash.failedTeardowns(of: repo)
            let running = listed.contains { s.app.store.workspaceTrash.isRunningTeardown($0) }
            try s.check(!running, "the teardown over", got: "still running")
            try requireFailedNotice(name, in: window, s: s)
            try s.check(listed.count == 1, "the entry still listed", got: "\(listed.count)")
        }

        try await s.step("Click Erase anyway", within: .seconds(30)) {
            let notice = try s.notice("\(name) · teardown failed", in: window)
            try s.user.press(try s.ui.button("Erase anyway", in: window, inside: notice))
        } expect: {
            _ = try s.notice(
                "\(name) erased",
                saying: "shop · Teardown did not finish; what it cleans up is still there.",
                in: window
            )
            try s.check(!s.disk.exists(folder), "the trashed folder erased", got: "still there")
            try s.check(
                s.app.store.workspaceTrash.failedTeardowns(of: repo).isEmpty,
                "nothing listed",
                got: "still listed"
            )
        }
        await s.shot("erased", of: window)
    }

    /// `ws-1 · teardown failed` with the project, why, the last line printed, and its three links.
    private static func requireFailedNotice(_ name: String, in window: NSWindow, s: ScenarioContext) throws {
        let notice = try s.notice("\(name) · teardown failed", in: window)
        let detail = UIProbe.subtree(notice).compactMap { ($0 as? NSTextField)?.stringValue }.first {
            $0.hasPrefix("shop · Exited with code 1; the folder stays in the trash until teardown succeeds.")
        }
        try s.check(
            detail?.hasSuffix("is being accessed by other users") == true,
            "the project, why it failed and its last line",
            got: detail ?? "no such detail"
        )
        for link in ["Run teardown again", "Show full output", "Erase anyway"] {
            _ = try s.ui.button(link, in: window, inside: notice)
        }
    }

    /// The folder of `workspace` in the trash: git's entry for it names its record.
    static func trashEntry(of workspace: WorkspaceModel, repo: URL, s: ScenarioContext) throws -> URL? {
        let commonDir = repo.appending(path: ".git/worktrees", directoryHint: .isDirectory)
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: commonDir.path(percentEncoded: false))) ?? []
        let marks = ids.map { commonDir.appending(path: "\($0)/\(TrashedWorktree.markFileName)") }.filter(s.disk.exists)
        return try marks.first.map { try s.disk.trashedFolder(marked: $0) }
    }

    /// The row of `name` under Teardown failed, where a right click opens its menu.
    private static func failedRow(_ name: String, in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let row = s.ui.views(in: window).compactMap { $0 as? MenuClickView }.first { $0.label == name }
        return try s.found(row, "the \(name) row of Teardown failed")
    }

    /// The button that runs the deletion: `Delete workspace`, or `Delete anyway` while a program runs in it.
    static func confirmButton(in dialog: DialogView, window: NSWindow, s: ScenarioContext) throws
        -> ChromeButton
    {
        if let plain = try? s.ui.button("Delete workspace", in: window, inside: dialog) { return plain }
        return try s.ui.button("Delete anyway", in: window, inside: dialog)
    }
}
#endif
