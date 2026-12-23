#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Text typed in the editor of a workspace and not saved shows as a grey dot in the place of its tab's ×, and goes
/// with the workspace only as the user agrees: the line under Delete workspace after merge names it unsaved, the
/// Delete dialog lists it in LOST WITH IT behind the work tick, and Save in its row writes it, the row joining the
/// uncommitted files.
enum DeleteUnsavedFilesScenario {
    static let file = "README.md"
    static let uncommitted = "config.php"
    static let typed = "Typed, not saved. "

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Review/ReviewDialogs.swift",
            "Sources/DrakkarState/Review/HostDeletes.swift",
            "Sources/DrakkarState/Review/Finish/ReviewFinish+HostDelete.swift",
            "Sources/DrakkarState/Review/Finish/ReviewFinish+Merge.swift",
            "Sources/DrakkarState/Files/FilesStore+Documents.swift",
            "Sources/DrakkarUI/Files/FilesBars.swift",
        ).adding(Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary: "A file of a workspace typed in and not saved: a grey dot in the place of its tab's ×; Merge into's "
            + "line under Delete workspace after merge names it (unsaved); the Delete dialog lists it in LOST WITH IT with Save, Delete off until the work "
            + "tick; Save writes it and the row joins the uncommitted files; the tick deletes the workspace"
    ) { s in
        try await s.prepare("Autosave is off") {
            var settings = s.app.store.settings
            settings.autosave = false
            await s.app.store.appSettings.save(settings)
        }
        let repo = try await s.prepare("Make shop") {
            try await s.disk.makeGitRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let made = try await newWorkspace(project: project, window: window, s: s)
        try await s.prepare("claude commits the cart and leaves \(uncommitted) uncommitted") {
            try await s.disk.commit("Add the cart", writing: ["cart.txt": "cart\n"], in: made.path)
            try s.disk.write("<?php\n", to: uncommitted, in: made.path)
        }
        try await typeUnsaved(in: made, project: project, window: window, s: s)
        try await mergeLine(made, project: project, window: window, s: s)
        try await deleteDialog(made, project: project, window: window, s: s)
    }

    private static func newWorkspace(project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws
        -> WorkspaceModel
    {
        let question = "Set up workspaces for shop?"
        try await s.step("Press ⌘N (claude in a new workspace)") {
            try s.user.press("n", .command, in: window)
        } expect: {
            _ = try s.ui.requireDialog(question, in: window)
        }
        var workspace: WorkspaceModel?
        try await s.step("Click Nothing to set up", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Nothing to set up", in: window, inside: dialog))
        } expect: {
            let made = try s.found(project.workspaces.first, "a workspace", got: "none")
            let row = try s.ui.workspaceRow(made.name, in: window)
            try s.check(UIProbe.isOnScreen(row), "the \(made.name) row laid out", got: "not yet")
            workspace = made
        }
        return try s.found(workspace, "the new workspace")
    }

    /// Opens ``file`` of the workspace from Files and types in it.
    private static func typeUnsaved(
        in made: WorkspaceModel,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let files = try s.ui.files(of: project)
        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            try s.check(project.viewState.isFilesPanelShown, "the Files panel", got: "\(project.viewState.mode)")
            _ = try s.ui.treeRow(file, in: window)
        }
        try await s.step("Click \(file) in the tree") {
            try s.user.press(try s.ui.treeRow(file, in: window))
        } expect: {
            let active = try s.found(files.active, "a file open in the editor")
            try ScenarioCheckFailure.requireEqual(active.path, file, "the open file")
            try ScenarioCheckFailure.requireEqual(
                PathKey.normalized(active.copy),
                PathKey.normalized(made.path),
                "its copy"
            )
            try s.check(active.content == .text, "its text loaded", got: "\(active.content)")
        }
        try await s.pressReturnIntoEditor(in: window)
        try await s.step("Type “\(typed)”") {
            s.user.type(typed, in: window)
        } expect: {
            let active = try s.found(files.active, "the open file")
            try s.check(active.isDirty, "its edits not on disk", got: "\(active.saveState)")
            try s.check(active.buffer.contains(typed), "“\(typed)” in the editor", got: active.buffer)
            try requireUnsavedTab(in: window, s: s)
        }
        await s.shot("unsaved-tab", of: window)
    }

    /// The file's tab has a grey dot in the place of × and says in its tooltip when the file saves; the status
    /// bar says nothing of it.
    private static func requireUnsavedTab(in window: NSWindow, s: ScenarioContext) throws {
        let strip = try s.ui.tabStrip(in: window)
        let tab = try s.found(
            strip.tabs.first { s.ui.title(of: $0) == file },
            "the tab of \(file)",
            got: strip.tabs.map(s.ui.title).joined(separator: ", ")
        )
        let close = try s.ui.closeButton(of: tab)
        try s.check(!close.isHiddenOrHasHiddenAncestor, "the tab's dot on screen", got: "hidden")
        try s.check(
            close.restingDot == Theme.Color.textMuted,
            "a grey dot in the place of ×",
            got: close.restingDot.map { "\($0)" } ?? "none"
        )
        let tip = tab.toolTip ?? ""
        try s.check(
            tip.hasSuffix("\nNot saved yet: it saves by itself after a pause in typing, or now with ⌘S"),
            "the tooltip's second line",
            got: tip
        )
        let bar = FilesImageViewerScenario.statusTexts(in: window, s: s)
        try s.check(
            !bar.contains { $0.contains("saved") || $0.contains("Saved") },
            "no save word in the status bar",
            got: bar.joined(separator: " | ")
        )
    }

    /// Merge into's line under Delete workspace after merge names the file unsaved; the dialog goes with Cancel.
    private static func mergeLine(
        _ made: WorkspaceModel,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await AgentFilesScenario.reviewToMerge(project: project, window: window, s: s)
        let line = "Lost after the merge: \(file) (unsaved) and \(uncommitted) (uncommitted)."
        try await s.step("Tick Delete workspace after merge") {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.checkbox("Delete workspace after merge", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            _ = try s.ui.label(line, in: window, inside: dialog)
        }
        await s.shot("merge-unsaved", of: window)
        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Merge into", in: window) == nil, "the dialog closed", got: "still open")
            try s.check(s.disk.exists(made.path), "the workspace there", got: "gone")
        }
    }

    /// The Delete dialog lists the file in LOST WITH IT with Save; Save writes it, the tick deletes the workspace.
    private static func deleteDialog(
        _ made: WorkspaceModel,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let files = try s.ui.files(of: project)
        let unsavedRow = "1 unsaved file in \(made.folderName): \(file)"
        try await s.step("Click ⌄ beside Merge into main… in the Changes panel") {
            try s.user.press(try s.ui.finishButton(in: window).more)
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: window)
        }
        try await s.step("Click Delete workspace…", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            _ = try s.ui.label("LOST WITH IT", in: window, inside: dialog)
            _ = try s.ui.label(unsavedRow, in: window, inside: dialog)
            _ = try s.ui.button("Save", in: window, inside: dialog)
            _ = try s.ui.checkbox("Delete this work too", in: window, inside: dialog)
            let run = try s.ui.button("Delete workspace", in: window, inside: dialog)
            try s.check(!run.isEnabled, "Delete off without the tick", got: "on")
        }
        await s.shot("delete-unsaved", of: window)

        try await s.step("Click Save in the row of unsaved files", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            try s.user.press(try s.ui.button("Save", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            try s.check(s.ui.labels(unsavedRow, in: window).isEmpty, "no row of unsaved files", got: "still there")
            let uncommittedRow = "2 uncommitted files in \(made.folderName): \(file), \(uncommitted)"
            _ = try s.ui.label(uncommittedRow, in: window, inside: dialog)
            let active = try s.found(files.active, "the open file")
            try s.check(!active.isDirty, "saved", got: "\(active.saveState)")
            let written = try s.disk.read(file, in: made.path)
            try s.check(written.contains(typed), "“\(typed)” in \(file) on disk", got: written)
        }
        await s.shot("delete-saved", of: window)

        try await s.step("Tick Delete this work too and click Delete workspace", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            try s.user.press(try s.ui.checkbox("Delete this work too", in: window, inside: dialog))
            try s.user.press(try s.ui.button("Delete workspace", in: window, inside: dialog))
        } expect: {
            try s.check(!s.disk.exists(made.path), "the workspace's folder gone", got: "still there")
            try s.check(s.ui.dialog("Delete workspace", in: window) == nil, "the dialog closed", got: "still open")
        }
    }
}
#endif
