#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Workspace settings from the first New workspace on, then the synced lines.
///
/// The question names the ignored `vendor/`; the sheet is the wide card, the files beside the machine's settings,
/// one column, the files on top, in the window at its smallest. Set up… makes the workspace after Done with `vendor/`
/// in it, Esc with the
/// caret in Setup closes the sheet without saving, Stored in Project writes `.drakkar/workspace/workspace.json` and
/// Only me moves it back, a setup claude saves through Drakkar's tool waits for Allow (then claude reads it with
/// `workspace_settings` and runs it again with `run_workspace_setup`), and a script in `.drakkar/workspace/` stays out
/// of git on this Mac, asks Committed or Kept local on the way to the project and is kept out again on the way back.
/// Then the synced lines (`WorkspaceSettingsScenario+Synced.swift`): the presets git ignores show synced with `claude`,
/// `docs/` switched to synced is kept, a removed preset comes back from SUGGESTED, and a workspace's edit in `docs/` is
/// carried into main on Merge; Ignore on this Mac under a line of the user's that git sees keeps it out of git, while
/// the line claude saved still waits for you; under a copied line and a copied `.env*` it hides only the files git
/// sees, not the tracked `.env.example`. Last, Allow over a setup claude saved that the user edited without Done saves
/// the user's text.
///
/// The agent's save goes as claude sends it: `tools/call` of `save_workspace_settings` to the app's MCP
/// server, with the token and pane id of the workspace's claude pane.
enum WorkspaceSettingsScenario {
    static let question = "Set up workspaces for shop?"
    static let agentSetup = "touch .setup-ran"

    static let scenario = Scenario(
        block: .mcp,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/MCP/WorkspaceSettingsMCPTools.swift",
            "Sources/DrakkarModel/Project/ProjectPreferences.swift",
            "Sources/DrakkarModel/Storage/ProjectPreferencesStorage.swift",
            "Sources/DrakkarServices/Persistence/AppStateStore.swift",
            "Sources/DrakkarProtocol/Storage/",
            "Sources/DrakkarHost/Storage/",
            "Sources/Drakkar/ThisMacHost.swift",
            "Sources/DrakkarModel/Text/",
            "Sources/DrakkarUI/WorkspaceSettings/",
            "Sources/DrakkarUI/Settings/SettingsAllowBox.swift",
            "Sources/DrakkarUI/Components/SwiftUIKit.swift",
            "Sources/DrakkarUI/Components/PopupMenu.swift",
            "Sources/DrakkarUI/Components/MenuItem.swift",
            "Sources/DrakkarUI/Components/MenuOutline.swift",
            "Sources/DrakkarUI/Components/MenuParts.swift",
            "Sources/DrakkarUI/Components/MenuRowView.swift",
            "Sources/DrakkarUI/Components/MenuSearchRow.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsState+Commands.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsState.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsState+File.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsState+CopyList.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsDraft.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsMachines+Move.swift",
            "Sources/DrakkarState/Project/Setup/WorkspaceSetups+Approval.swift",
            "Sources/DrakkarState/Project/Setup/WorkspaceSetups+SharedDatabase.swift",
            "Sources/DrakkarState/Agents/WorkspaceSettingsToolBroker.swift",
            "Sources/DrakkarState/Agents/WorkspaceSettingsToolBroker+Answer.swift",
            "Sources/DrakkarState/Agents/WorkspaceSettingsToolBroker+File.swift",
            "Sources/DrakkarState/Agents/WorkspaceSettingsToolBroker+Lines.swift",
            "Sources/DrakkarState/Agents/WorkspaceSettingsToolBroker+Facts.swift",
            "Sources/DrakkarHost/Tools/SettingsTools.swift",
            "Sources/DrakkarState/Agents/WorkspaceSettingsToolBroker+Run.swift",
            "Sources/DrakkarState/Notices/AppNotices+Workspaces.swift",
            "Sources/DrakkarState/Agents/DrakkarTools.swift",
            "Sources/DrakkarModel/Worktrees/CopyListFacts.swift",
            "Sources/DrakkarModel/Worktrees/WorkspaceCopyList.swift",
            "Sources/DrakkarModel/Worktrees/ProjectWorkspaceSettings.swift",
            "Sources/DrakkarModel/Worktrees/WorkspaceSettingsFiles.swift",
            "Sources/DrakkarModel/Worktrees/DrakkarFolder.swift",
            "Sources/DrakkarModel/Worktrees/WorkspaceScripts.swift",
            "Sources/DrakkarHost/Workspaces/",
            "Sources/DrakkarProtocol/Workspaces/",
            "Sources/DrakkarServices/Worktree/WorkspaceFileTools.swift",
            "Sources/DrakkarModel/Worktrees/CopyListGit.swift",
            "Sources/Drakkar/Debug/Scenarios/WorkspaceSettingsScenario+Synced.swift",
            "Sources/Drakkar/Debug/Scenarios/WorkspaceSettingsScenario+Removed.swift",
            "Sources/Drakkar/Debug/Scenarios/WorkspaceSettingsScenario+TookOver.swift",
            "Sources/DrakkarModel/Worktrees/WorkspaceConfig.swift",
            "Sources/Drakkar/Debug/Scenarios/AgentFilesScenario.swift",
            "Sources/Drakkar/Debug/Scenarios/OpenPanelProbe.swift",
        ).adding(Scenarios.notices, Scenarios.tabs, Scenarios.newWorkspace),
        summary:
            "⌘N asks Set up workspaces for shop? with Not copied yet: vendor; the sheet shows the files beside the "
            + "fields, over them in the smallest window; Set up… and Done make the workspace "
            + "with vendor/; Esc in Setup with an edit asks Discard changes?, Keep editing keeps the edit, Discard "
            + "closes the sheet unsaved and Esc without edits closes it at once; Project writes .drakkar/workspace/workspace.json, "
            + "Only me › Move deletes it; claude's "
            + "save_workspace_settings shows a notice, Show has the box with Allow, Allow makes it the setup; "
            + "claude reads workspace_settings and reruns it with run_workspace_setup; "
            + ".drakkar/workspace/serve.sh is a grey scripts row kept out of git, Project asks Move settings to the project?, "
            + "Only me keeps it out again; CLAUDE.md and .claude/ git ignores show sync with claude, docs/ "
            + "switched to sync stays so in project-preferences.json, × on CLAUDE.md and Done remember it removed, "
            + "SUGGESTED "
            + "in Add file or folder brings it back as sync, its Choose file or folder… opens in shop; "
            + "a workspace's docs/ edit is carried to main on Merge "
            + "with synced files updated: 1 in the merged notice; a script changed since the Allow shows the box "
            + "naming it, Allow lets the setup run again; todo.txt the user syncs says Visible to git, agent.env claude syncs says "
            + "Waits for you: git sees it, the link Ignore on this Mac under todo.txt puts it in .git/info/exclude "
            + "and its warning goes; seed.sql copied says Visible to git: workspaces show it as uncommitted, .env* "
            + "with .env.example tracked says 1 file visible to git, Ignore on this Mac puts /seed.sql and only "
            + "/.env.testing in .git/info/exclude; claude's next setup edited in Setup without Done shows the edit "
            + "with Your edit: "
            + "Allow saves it in the box, and Allow saves the edit; workspace.json pulled in while Setup has an edit "
            + "shows the yellow warning with Reload, Done off and no Ask, Reload shows the file with Close; in a project of its own a teardown claude removed "
            + "stays in its field and runs when the trash is emptied, and after Allow does not; claude changing the "
            + "setup and removing the teardown in the committed file shows in git status with the teardown still "
            + "in the file, until Allow"
    ) { s in
        let repo = try await s.prepare("Make shop that ignores vendor/, with a vendor/ of its own") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Ignore dependencies", writing: [".gitignore": "vendor/\n"], in: repo)
            try s.disk.write("<?php // lib\n", to: "vendor/lib/a.php", in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        try await s.prepare("Turn on the accessibility tree a screen reader would") {
            s.ui.exposeSwiftUIAccessibility()
        }

        try await s.step("Press ⌘N (claude in a new workspace)") {
            try s.user.press("n", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog(question, in: window)
            let missing = UIProbe.subtree(dialog).compactMap { ($0 as? NSTextField)?.stringValue }
                .first { $0.hasPrefix("Not copied yet: ") }
            try s.check(
                missing?.hasPrefix("Not copied yet: vendor (") == true,
                "“Not copied yet: vendor (…)”",
                got: missing ?? "no such line"
            )
        }
        await s.shot("question", of: window)

        try await s.step("Click Set up…") {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Set up…", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(question, in: window) == nil, "the question closed", got: "still open")
            try requireSheet("Only you see these settings.", in: window, s: s)
            try s.check(project.workspaces.isEmpty, "no workspace before Done", got: "one made")
        }

        try await s.prepare("Add vendor/ with Add file or folder: the system's open panel is beyond a scenario") {
            let shown = project.settings.snapshot()
            let saved = project.settings.saveWorkspaceSettings(
                setup: shown.setup,
                teardown: shown.teardown,
                copy: shown.copy + ["vendor/"],
                shown: shown
            )
            try s.check(saved, "the copy list saved", got: "refused")
        }
        try await s.step("Look at the copy list") {
        } expect: {
            try s.check(s.ui.showsText("vendor/", in: window), "a vendor/ row", got: s.ui.buttonSummary(in: window))
            // Each note stands under its field's name, as on several machines.
            for text in [
                "Runs in each new workspace, not in agent copies.", "Runs when a deleted workspace is erased.",
                "Also reads .worktreeinclude if there is one.",
            ] {
                try s.check(s.ui.showsText(text, in: window), "“\(text)”", got: "none")
            }
            // The ports, the variables and what copy and sync do wait behind ⓘ.
            let names = s.ui.accessibleElements(in: window).map(\.name)
            let notes = names.filter { $0.contains("$DRAKKAR_") || $0.contains("edits stay") }
            try s.check(notes.isEmpty, "no line on the variables or copy and sync", got: notes.joined(separator: " | "))
            _ = try s.ui.accessibleButton("Copy and sync", in: window)
            // The wide card: the files at the left, the machine's settings beside them, no machine's heads.
            let files = try frameOf(filesTitle, in: window, s: s)
            let fields = try frameOf("Stored in", in: window, s: s)
            try s.check(
                files.maxX < fields.minX && abs(files.minY - fields.minY) < files.height,
                "the files beside Stored in, at its left",
                got: "files at \(files), Stored in at \(fields)"
            )
            // FILES and COMMANDS head the columns; on one machine no group, select or words about machines.
            for head in ["FILES", "COMMANDS"] {
                try s.check(s.ui.showsText(head, in: window), "“\(head)”", got: "none")
            }
            for text in ["On every machine", "Only on This Mac", "Machine"] {
                try s.check(!s.ui.showsText(text, in: window), "no “\(text)”", got: "shown")
            }
        }
        await s.shot("settings", of: window)
        try await WorkspaceSettingsMachinesScenario.showHelp(in: window, s: s)
        try await lookNarrow(window, s: s)

        var made: WorkspaceModel?
        try await s.step("Click Done", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
            let workspace = try s.found(project.workspaces.first, "the workspace made after Done", got: "none")
            try s.check(!project.isPreparing(workspace), "the workspace set up", got: "still preparing")
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read("vendor/lib/a.php", in: workspace.path),
                "<?php // lib\n",
                "its vendor/lib/a.php"
            )
            try s.check(project.settings.isSetUp, "shop set up", got: "not set up")
            made = workspace
        }
        let workspace = try s.found(made, "the new workspace")
        try await escapeInSetup(project: project, window: window, s: s)
        try await moveToProjectAndBack(project: project, repo: repo, window: window, s: s)
        try await allowAgentSetup(project: project, workspace: workspace, window: window, s: s)
        try await drakkarFolderScripts(project: project, repo: repo, window: window, s: s)
        try await syncedRows(project: project, repo: repo, window: window, s: s)
        try await syncedPresets(repo: repo, window: window, s: s)
        try await syncedMerge(project: project, repo: repo, window: window, s: s)
        try await visibleToGitRows(project: project, repo: repo, workspace: workspace, window: window, s: s)
        try await visibleToGitCopyRows(project: project, repo: repo, window: window, s: s)
        try await allowChangedScripts(project: project, repo: repo, window: window, s: s)
        try await allowEditedSetup(project: project, workspace: workspace, window: window, s: s)
        try await fileTakesOver(project: project, repo: repo, window: window, s: s)
        try await removedCommands(s: s)
        try await questionFollowsAllow(s: s)
    }

    /// A script of `.drakkar/workspace/` changes after the setup was allowed: the box on the sheet names it, and Allow
    /// lets the setup run again without asking.
    private static func allowChangedScripts(
        project: ProjectStore,
        repo: URL,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let head = "The scripts changed since you allowed them. The commands run only after you allow them:"
        try await s.prepare("An agent fixing its setup changes serve.sh") {
            try s.disk.write("#!/bin/sh\necho serve again\n", to: ".drakkar/workspace/serve.sh", in: repo)
        }
        try await openSheet(in: window, s: s)
        try await s.step("Look at the box") {
        } expect: {
            try requireSheet(head, in: window, s: s)
            try requireSheet("Changed since you approved: .drakkar/workspace/serve.sh", in: window, s: s)
            try s.check(!project.settings.snapshot().runsWithoutAsking, "the setup not allowed", got: "allowed")
        }
        await s.shot("scripts-changed", of: window)

        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: window))
        } expect: {
            try s.check(!s.ui.showsText(head, in: window), "the yellow box gone", got: "still there")
            try s.check(project.settings.snapshot().runsWithoutAsking, "the setup allowed", got: "not allowed")
        }

        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
        }
    }

    /// Esc with the caret in the Setup editor cancels the sheet: with the typed line it asks "Discard changes?" first;
    /// Keep editing leaves the line in the field, Discard closes the sheet without it, and the sheet opened again has
    /// no edits, so Esc closes it at once.
    private static func escapeInSetup(project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws {
        let setup = project.settings.snapshot().setup
        try await openSheet(in: window, s: s)
        // SwiftUI puts the editor's text view in the window a pass after the sheet shows.
        try await s.step("Look at the Setup field") {
        } expect: {
            _ = try setupEditor(in: window, s: s)
        }
        try await s.step("Click the Setup field") {
            try s.user.focus(try setupEditor(in: window, s: s))
        } expect: {
            let editor = try setupEditor(in: window, s: s)
            try s.check(window.firstResponder === editor, "the Setup field focused", got: s.ui.focus(in: window))
        }

        try await s.step("Type echo draft") {
            s.user.type("echo draft", in: window)
        } expect: {
            let text = try setupEditor(in: window, s: s).string
            try s.check(text.contains("echo draft"), "echo draft in the Setup field", got: text)
        }

        try await pressEscapeToAsk(in: window, s: s)
        await s.shot("discard", of: window)

        try await s.step("Click Keep editing") {
            let dialog = try s.ui.requireDialog(discardTitle, in: window)
            try s.user.press(try s.ui.button("Keep editing", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(discardTitle, in: window) == nil, "the question gone", got: "shown")
            try requireSheet("Only you see these settings.", in: window, s: s)
            let text = try setupEditor(in: window, s: s).string
            try s.check(text.contains("echo draft"), "echo draft still in the Setup field", got: text)
        }

        try await s.step("Click the Setup field") {
            try s.user.focus(try setupEditor(in: window, s: s))
        } expect: {
            let editor = try setupEditor(in: window, s: s)
            try s.check(window.firstResponder === editor, "the Setup field focused", got: s.ui.focus(in: window))
        }
        try await pressEscapeToAsk(in: window, s: s)

        try await s.step("Click Discard") {
            let dialog = try s.ui.requireDialog(discardTitle, in: window)
            try s.user.press(try s.ui.button("Discard", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(discardTitle, in: window) == nil, "the question gone", got: "shown")
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
            try ScenarioCheckFailure.requireEqual(project.settings.snapshot().setup, setup, "the setup, not saved")
        }

        try await openSheet(in: window, s: s)
        try await s.step("Look at the Setup field") {
        } expect: {
            let text = try setupEditor(in: window, s: s).string
            try s.check(!text.contains("echo draft"), "no echo draft in the Setup field", got: text)
        }
        try await s.step("Click the Setup field") {
            try s.user.focus(try setupEditor(in: window, s: s))
        } expect: {
            let editor = try setupEditor(in: window, s: s)
            try s.check(window.firstResponder === editor, "the Setup field focused", got: s.ui.focus(in: window))
        }
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.dialog(discardTitle, in: window) == nil, "no question", got: "asked")
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
        }
    }

    /// The question before the sheet's edits are dropped.
    private static let discardTitle = "Discard changes?"

    /// Esc in the Setup field with an edit there: "Discard changes?" over the sheet, which stays open.
    private static func pressEscapeToAsk(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            let dialog = try s.ui.requireDialog(discardTitle, in: window)
            try s.ui.requireDialogFits(dialog, in: window)
            let line = "Your edits to Workspace settings of shop aren't saved."
            try s.check(s.ui.showsText(line, in: window), line, got: "no such line")
            _ = try s.ui.button("Keep editing", in: window, inside: dialog)
            try requireSheet("Only you see these settings.", in: window, s: s)
        }
    }

    /// The ▾ next to New workspace, whose menu has Workspace settings….
    static func moreButton(in window: NSWindow, s: ScenarioContext) throws -> ChromeButton {
        let more = s.ui.views(in: window).compactMap { $0 as? ChromeButton }.first { $0.toolTip == "Shell or options" }
        return try s.found(more, "the ▾ of New workspace")
    }

    /// Clicks ▾ next to New workspace, up to its menu.
    static func clickMore(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click ▾ next to New workspace") {
            try s.user.press(try moreButton(in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Workspace settings…", in: window)
        }
    }

    /// Opens the sheet from ▾ next to New workspace › Workspace settings….
    static func openSheet(
        in window: NSWindow,
        showing text: String = "Only you see these settings.",
        s: ScenarioContext
    ) async throws {
        try await clickMore(in: window, s: s)
        try await s.step("Click Workspace settings…") {
            try s.user.press(try s.ui.menuItem("Workspace settings…", in: window))
        } expect: {
            try requireSheet(text, in: window, s: s)
        }
    }

    /// The Setup editor: the first text editor of the sheet in reading order.
    static func setupEditor(in window: NSWindow, s: ScenarioContext) throws -> NSTextView {
        let editors = s.ui.accessibleElements(in: window).compactMap { $0.object as? NSTextView }
        return try s.found(
            editors.first { $0.window === window },
            "the Setup field in the window",
            got: "\(editors.count) text editors, none in it"
        )
    }

    /// Stored in Project writes `.drakkar/workspace/workspace.json`; Only me asks "Move settings back to this Mac?",
    /// and Move deletes the file and keeps the settings in Drakkar.
    private static func moveToProjectAndBack(
        project: ProjectStore,
        repo: URL,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let file = repo.appending(path: WorkspaceConfig.relativePath)
        try await clickMore(in: window, s: s)
        try await s.step("Click Workspace settings…") {
            try s.user.press(try s.ui.menuItem("Workspace settings…", in: window))
        } expect: {
            try requireSheet("Only you see these settings.", in: window, s: s)
            try s.check(s.ui.showsText("vendor/", in: window), "the vendor/ row", got: "none")
        }

        try await s.step("Click Project (Stored in)") {
            try s.user.press(try s.ui.accessibleButton("Project", in: window))
        } expect: {
            try s.check(s.disk.exists(file), "\(WorkspaceConfig.relativePath) written", got: "no file")
            let text = try s.disk.read(WorkspaceConfig.relativePath, in: repo)
            try s.check(text.contains("vendor/"), "vendor/ in the file", got: text)
            try requireSheet("In \(WorkspaceConfig.relativePath) — commit it to share.", in: window, s: s)
        }
        await s.shot("project", of: window)

        try await s.step("Click Only me") {
            try s.user.press(try s.ui.accessibleButton("Only me", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Move settings back to this Mac?", in: window)
            _ = try s.ui.label("Setup, teardown and the copy list stay as they are.", in: window, inside: dialog)
            _ = try s.ui.button("Cancel", in: window, inside: dialog)
            try s.check(s.disk.exists(file), "the file kept until Move", got: "gone")
        }
        await s.shot("move-back", of: window)

        try await s.step("Click Move") {
            let dialog = try s.ui.requireDialog("Move settings back to this Mac?", in: window)
            try s.user.press(try s.ui.button("Move", in: window, inside: dialog))
        } expect: {
            try s.check(
                s.ui.dialog("Move settings back to this Mac?", in: window) == nil,
                "the question closed",
                got: "still open"
            )
            try s.check(!s.disk.exists(file), "\(WorkspaceConfig.relativePath) deleted", got: "still there")
            try requireSheet("Only you see these settings.", in: window, s: s)
            let copy = project.settings.snapshot().copy
            try s.check(copy.contains("vendor/"), "vendor/ kept in Drakkar", got: copy.joined(separator: ", "))
        }

        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
        }
    }

    /// The head of the box over a setup the agent saved.
    private static let agentChangedSetup = "The agent changed the setup. It runs only after you allow it:"

    /// claude saves a setup with `save_workspace_settings` while the sheet is closed: a notice with Show
    /// and Undo; Show opens the sheet with the box with Allow over Setup; Allow makes it the setup.
    private static func allowAgentSetup(
        project: ProjectStore,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let pane = try s.found(project.tabState.tab(for: workspace)?.agentPane, "the workspace's claude pane")
        try await s.prepare("That claude calls save_workspace_settings with the setup \(agentSetup)") {
            let reply = try await callTool(
                WorkspaceSettingsMCPTools.saveWorkspaceSettings,
                ["setup": agentSetup],
                as: pane,
                s: s
            )
            try s.check(reply.contains("Saved on this Mac."), "“Saved on this Mac.” in the reply", got: reply)
        }

        try await s.step("Look at the window") {
        } expect: {
            _ = try s.ui.label("Workspaces set up · shop", in: window)
            _ = try s.ui.button("Show", in: window)
            _ = try s.ui.button("Undo", in: window)
            let pending = try s.found(project.settings.snapshot().pending, "commands waiting for Allow")
            try ScenarioCheckFailure.requireEqual(pending.commands.setup, agentSetup, "the waiting setup")
        }
        await s.shot("notice", of: window)

        try await s.step("Click Show") {
            try s.user.press(try s.ui.button("Show", in: window))
        } expect: {
            try requireSheet(agentChangedSetup, in: window, s: s)
            let allow = try s.ui.accessibleButton("Allow", in: window)
            try s.check(allow.isEnabled, "Allow enabled", got: "disabled")
        }
        await s.shot("waiting", of: window)

        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: window))
        } expect: {
            try s.check(!s.ui.showsText(agentChangedSetup, in: window), "the yellow box gone", got: "still there")
            let settings = project.settings.snapshot()
            try s.check(settings.pending == nil, "nothing waiting", got: "still waiting")
            try ScenarioCheckFailure.requireEqual(settings.setup, agentSetup, "the setup")
        }

        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
        }
        try await checkAndRunSetup(pane: pane, workspace: workspace, window: window, s: s)
    }

    /// The setup the workspace's claude saves after the user allowed its first one.
    private static let nextAgentSetup = "touch .agent-setup"
    /// Under a command of the box the user edited.
    private static let yourEdit = "Your edit: Allow saves it"

    /// That claude saves another setup with `mcp save_workspace_settings`; the user edits it in Setup without
    /// Done, and the box over it shows their text with `Your edit: Allow saves it`; Allow saves their text as
    /// the setup, nothing waits any more, and the box goes.
    private static func allowEditedSetup(
        project: ProjectStore,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let pane = try s.found(project.tabState.tab(for: workspace)?.agentPane, "the workspace's claude pane")
        try await s.step("Click the \(workspace.name) row") {
            try s.user.press(try s.ui.workspaceRow(workspace.name, in: window))
        } expect: {
            try s.check(project.activeTab?.agentPane === pane, "the tab of \(workspace.name) in front", got: "another")
            try s.requireTyping(into: pane, in: window)
        }
        try await s.step(
            "claude calls save_workspace_settings with the setup \(nextAgentSetup)",
            within: .seconds(30)
        ) {
            let json = #"{"setup":"\#(nextAgentSetup)"}"#
            s.user.type("mcp \(WorkspaceSettingsMCPTools.saveWorkspaceSettings) \(json)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            try s.check(
                screen.contains("Saved on this Mac."),
                "“Saved on this Mac.” in the pane",
                got: s.tail(screen)
            )
            let pending = try s.found(project.settings.snapshot().pending, "commands waiting for Allow")
            try ScenarioCheckFailure.requireEqual(pending.commands.setup, nextAgentSetup, "the waiting setup")
        }
        try await openSheet(in: window, s: s)
        // The Setup field shows the agent's waiting setup; the box over it shows the same text, not editable.
        func setupField() throws -> NSTextView {
            let editors = s.ui.accessibleElements(in: window).compactMap { $0.object as? NSTextView }
            return try s.found(
                editors.first { $0.window === window && $0.isEditable },
                "the Setup field in the window",
                got: "\(editors.count) text views"
            )
        }
        try await s.step("Look at the Setup field") {
        } expect: {
            try requireSheet(agentChangedSetup, in: window, s: s)
            let editor = try setupField()
            try ScenarioCheckFailure.requireEqual(editor.string, nextAgentSetup, "the Setup field")
            try UIProbe.requireWhole(editor, "the Setup field")
        }
        try await s.step("Click the Setup field") {
            try s.user.focus(try setupField())
        } expect: {
            let editor = try setupField()
            try s.check(window.firstResponder === editor, "the Setup field focused", got: s.ui.focus(in: window))
        }
        var edited = ""
        try await s.step("Type && echo mine") {
            s.user.type(" && echo mine", in: window)
        } expect: {
            let editor = try setupField()
            edited = editor.string
            try s.check(edited.contains("echo mine"), "the edit in the Setup field", got: edited)
            let shown = s.ui.accessibleElements(in: window).filter { $0.object !== editor }.map(\.name)
            try s.check(shown.contains(edited), "the edit in the box", got: shown.suffix(40).joined(separator: " | "))
            try s.check(!shown.contains(nextAgentSetup), "the agent's setup no longer in the box", got: nextAgentSetup)
            try requireSheet(agentChangedSetup, in: window, s: s)
            try requireSheet(yourEdit, in: window, s: s)
            try s.check(try s.ui.accessibleButton("Allow", in: window).isEnabled, "Allow enabled", got: "disabled")
        }
        await s.shot("allow-edited", of: window)

        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: window))
        } expect: {
            try s.check(!s.ui.showsText(agentChangedSetup, in: window), "the yellow box gone", got: "still there")
            try s.check(!s.ui.showsText(yourEdit, in: window), "no “\(yourEdit)”", got: "still there")
            let settings = project.settings.snapshot()
            try s.check(settings.pending == nil, "nothing waiting", got: "still waiting")
            let stored = try await storedPreferences(s)
            try s.check(stored.pendingCommands == nil, "no pendingCommands in project-preferences.json", got: "some")
            try ScenarioCheckFailure.requireEqual(stored.setupCommand, edited, "the setup in project-preferences.json")
            try ScenarioCheckFailure.requireEqual(settings.setup, edited, "the setup, the user's edit")
        }

        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
            try ScenarioCheckFailure.requireEqual(project.settings.snapshot().setup, edited, "the setup after Done")
        }
    }

    /// The user asks the workspace's claude to check the setup: it reads `workspace_settings` and runs the
    /// allowed setup again with `run_workspace_setup`, typed into the stand-in claude as `mcp <tool>`.
    private static func checkAndRunSetup(
        pane: PaneModel,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let ran = workspace.path.appending(path: ".setup-ran")
        try await s.step(
            "The user says “check the workspace setup”: claude calls workspace_settings",
            within: .seconds(30)
        ) {
            s.user.type("mcp \(WorkspaceSettingsMCPTools.workspaceSettings)\n", in: window)
        } expect: {
            // The answer is one long JSON line, wrapped by the terminal.
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            try s.check(
                screen.contains(#""stored_in":"This Mac"#),
                "the settings in claude's pane",
                got: s.tail(screen)
            )
            try s.check(screen.contains(#""commands":"allowed by the user"#), "the allowed setup", got: s.tail(screen))
            try s.check(!s.disk.exists(ran), "the setup not run by reading", got: "\(ran.lastPathComponent) there")
        }
        try await s.step("claude runs the allowed setup again with run_workspace_setup", within: .seconds(30)) {
            s.user.type("mcp \(WorkspaceSettingsMCPTools.runWorkspaceSetup)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            try s.check(screen.contains(#""result":"succeeded""#), "the run's outcome in the pane", got: s.tail(screen))
            try s.check(screen.contains(#""command":"\#(agentSetup)""#), "the command in the pane", got: s.tail(screen))
            try s.check(
                screen.contains(#""workspace":"\#(workspace.name)""#),
                "the workspace by its name in the pane",
                got: s.tail(screen)
            )
            try s.check(s.disk.exists(ran), "the setup ran in the workspace", got: "no \(ran.lastPathComponent)")
        }
    }

    private static let filesTitle = "Files for workspaces and agent copies"

    /// The window at its smallest shows the card in one column, the files over the machine's settings; the window
    /// then takes its size back.
    private static func lookNarrow(_ window: NSWindow, s: ScenarioContext) async throws {
        let frame = window.frame
        try await s.useSmallestWindow(window)
        try await s.step("Look at Workspace settings in the narrow window") {
        } expect: {
            let files = try frameOf(filesTitle, in: window, s: s)
            let fields = try frameOf("Stored in", in: window, s: s)
            try s.check(
                files.minY > fields.maxY && abs(files.minX - fields.minX) < 2,
                "the files over Stored in",
                got: "files at \(files), Stored in at \(fields)"
            )
        }
        await s.shot("narrow", of: window)
        try await s.prepare("The user gives the window its size back") {
            window.setFrame(frame, display: true)
            window.contentView?.layoutSubtreeIfNeeded()
        }
        try await s.step("Look at Workspace settings in the wide window again") {
        } expect: {
            let files = try frameOf(filesTitle, in: window, s: s)
            let fields = try frameOf("Stored in", in: window, s: s)
            try s.check(files.maxX < fields.minX, "the files beside Stored in", got: "files at \(files)")
        }
    }

    /// The frame on screen of the first text of `window` that reads `text`.
    private static func frameOf(_ text: String, in window: NSWindow, s: ScenarioContext) throws -> NSRect {
        let element = s.ui.accessibleElements(in: window).first { $0.role == .staticText && $0.name == text }
        return try s.found(element?.object.accessibilityFrame?(), "“\(text)” on the card")
    }

    /// A helper script in `.drakkar/workspace/` that git does not track, and a `.drakkar/workspace/` row someone added
    /// to Copy by hand (as primrose had): the sheet shows one grey `.drakkar/workspace/ · scripts` row and Drakkar
    /// keeps the folder out of git; Project asks "Move settings to the project?" with the script, and Move (Committed)
    /// lets git see it; Only me says the script stays on this Mac and keeps it out again.
    private static func drakkarFolderScripts(
        project: ProjectStore,
        repo: URL,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let excludePath = ".git/info/exclude"
        let excluded = { (try? s.disk.read(excludePath, in: repo))?.contains("/.drakkar/workspace/\n") == true }
        try await s.prepare(
            "Put serve.sh in .drakkar/workspace/ and .drakkar/workspace/ in the copy list, as an agent did"
        ) {
            try s.disk.write("#!/bin/sh\necho serve\n", to: ".drakkar/workspace/serve.sh", in: repo)
            let shown = project.settings.snapshot()
            let saved = project.settings.saveWorkspaceSettings(
                setup: shown.setup,
                teardown: shown.teardown,
                copy: shown.copy + [".drakkar/workspace/"],
                shown: shown
            )
            try s.check(saved, "the copy list saved", got: "refused")
        }
        try await clickMore(in: window, s: s)
        try await s.step("Click Workspace settings…") {
            try s.user.press(try s.ui.menuItem("Workspace settings…", in: window))
        } expect: {
            try requireSheet("Only you see these settings.", in: window, s: s)
            try requireSheet("scripts", in: window, s: s)
            try s.check(
                excluded(),
                "/.drakkar/workspace/ in \(excludePath)",
                got: (try? s.disk.read(excludePath, in: repo)) ?? ""
            )
            let status = try await s.disk.porcelainStatus(of: repo)
            try s.check(!status.contains(".drakkar"), ".drakkar/workspace/ out of git status", got: status)
        }
        await s.shot("scripts", of: window)

        let question = "Move settings to the project?"
        try await s.step("Click Project (Stored in)") {
            try s.user.press(try s.ui.accessibleButton("Project", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog(question, in: window)
            _ = try s.ui.label(".drakkar/workspace/serve.sh", in: window, inside: dialog)
            _ = try s.ui.label(
                "Git sees all of .drakkar/workspace/: commit workspace.json and the script to share them.",
                in: window,
                inside: dialog
            )
            try s.check(
                !s.disk.exists(repo.appending(path: WorkspaceConfig.relativePath)),
                "no file before Move",
                got: "written"
            )
        }
        await s.shot("move-to-project", of: window)

        try await s.step("Click Move") {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Move", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(question, in: window) == nil, "the question closed", got: "still open")
            try s.check(
                s.disk.exists(repo.appending(path: WorkspaceConfig.relativePath)),
                "the file written",
                got: "none"
            )
            try s.check(!excluded(), "/.drakkar/workspace/ gone from \(excludePath)", got: "still there")
            let status = try await s.disk.porcelainStatus(of: repo)
            // Plain status folds a folder with nothing tracked in it to its top: `?? .drakkar/`.
            try s.check(
                status.contains(".drakkar/"),
                ".drakkar/workspace/ to commit in git status",
                got: status
            )
            try requireSheet(
                "In .drakkar/workspace/workspace.json — commit it and the scripts in .drakkar/workspace/ to share.",
                in: window,
                s: s
            )
        }

        let back = "Move settings back to this Mac?"
        try await s.step("Click Only me") {
            try s.user.press(try s.ui.accessibleButton("Only me", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog(back, in: window)
            _ = try s.ui.label(
                "The script in .drakkar/workspace/ stays on this Mac; Drakkar keeps it out of git again.",
                in: window,
                inside: dialog
            )
        }
        await s.shot("move-back-scripts", of: window)

        try await s.step("Click Move") {
            let dialog = try s.ui.requireDialog(back, in: window)
            try s.user.press(try s.ui.button("Move", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(back, in: window) == nil, "the question closed", got: "still open")
            try s.check(
                !s.disk.exists(repo.appending(path: WorkspaceConfig.relativePath)),
                "the file deleted",
                got: "there"
            )
            try s.check(excluded(), "/.drakkar/workspace/ back in \(excludePath)", got: "missing")
            try requireSheet("Only you see these settings.", in: window, s: s)
        }

        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
        }
    }

    /// Fails unless the Workspace settings sheet is open and shows `text`.
    static func requireSheet(_ text: String, in window: NSWindow, s: ScenarioContext) throws {
        try s.check(s.ui.showsText("Workspace settings", in: window), "Workspace settings open", got: "closed")
        guard !s.ui.showsText(text, in: window) else { return }
        // The line under Stored in, as the sheet reads it now.
        let lines = s.ui.accessibleElements(in: window).map(\.name).filter {
            $0.hasPrefix("Its own on each machine") || $0.hasPrefix("Only you see") || $0.hasPrefix("In ")
        }
        throw ScenarioCheckFailure(
            expected: "“\(text)” on the sheet",
            actual: lines.isEmpty ? s.ui.buttonSummary(in: window) : lines.joined(separator: " | ")
        )
    }

    /// The sheet's Ask ✻ claude button (``isAskClaude(_:)``).
    static func askClaude(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) -> AccessibleElement {
        guard let ask = s.ui.accessibleElements(in: window).first(where: isAskClaude) else {
            throw ScenarioCheckFailure(expected: "an “Ask ✻ claude” button", actual: s.ui.buttonSummary(in: window))
        }
        return ask
    }

    /// Calls Drakkar's MCP tool `tool` as the claude of `pane` does: a `tools/call` to the app's MCP server
    /// with the pane's token and id from its environment.
    ///
    /// - Returns: The server's reply as text.
    static func callTool(
        _ tool: String,
        _ arguments: [String: Any],
        as pane: PaneModel,
        s: ScenarioContext
    ) async throws -> String {
        let environment = try s.found(pane.command?.environment, "the claude pane's environment")
        let url = try s.found(environment[DrakkarEnvironment.hookURL].flatMap { URL(string: $0) }, "the hook URL")
        let token = try s.found(environment[DrakkarEnvironment.token], "the token")
        var request = URLRequest(url: HookEndpoint(url: url, token: token).mcpURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(token, forHTTPHeaderField: HookHeader.token)
        request.setValue(pane.agentID, forHTTPHeaderField: HookHeader.agent)
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": tool, "arguments": arguments],
        ])
        let configuration = URLSessionConfiguration.ephemeral
        // Straight to 127.0.0.1, whatever proxy the Mac has.
        configuration.connectionProxyDictionary = [:]
        let (data, _) = try await URLSession(configuration: configuration).data(for: request)
        return String(bytes: data, encoding: .utf8) ?? ""
    }
}
#endif
