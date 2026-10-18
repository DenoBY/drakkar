import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Workspace settings from the first New workspace on (`WorkspaceSettings.dc.html`, `NewWorkspace.dc.html`,
/// `AppDialogs.dc.html`): the question names the ignored `vendor/`, Set up… makes the workspace after
/// Done with `vendor/` in it, Stored in Project writes `.drakkar/workspace.json` and This Mac moves it
/// back, and a setup claude saves through Drakkar's tool waits for Allow.
///
/// The agent's save goes as claude sends it: `tools/call` of `save_workspace_settings` to the app's MCP
/// server, with the token and pane id of the workspace's claude pane.
enum WorkspaceSettingsScenario {
    static let question = "Set up workspaces for shop?"
    static let agentSetup = "touch .setup-ran"

    static let scenario = Scenario(
        summary:
            "⌘N asks Set up workspaces for shop? with Not copied yet: vendor; Set up… and Done make the workspace "
            + "with vendor/; Project writes .drakkar/workspace.json, This Mac › Move deletes it; claude's "
            + "save_workspace_settings shows a notice, Show has Waiting for Allow, Allow makes it the setup"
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
            let shown = project.workspaceSettings()
            let saved = project.saveWorkspaceSettings(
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
        }
        await s.shot("settings", of: window)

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
            try s.check(project.isWorkspaceSetUp, "shop set up", got: "not set up")
            made = workspace
        }
        let workspace = try s.found(made, "the new workspace")
        try await moveToProjectAndBack(project: project, repo: repo, window: window, s: s)
        try await allowAgentSetup(project: project, workspace: workspace, window: window, s: s)
    }

    /// Stored in Project writes `.drakkar/workspace.json`; This Mac asks "Move settings back to this Mac?",
    /// and Move deletes the file and keeps the settings in Drakkar.
    private static func moveToProjectAndBack(
        project: ProjectStore,
        repo: URL,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let file = repo.appending(path: WorkspaceConfig.relativePath)
        try await s.step("Click ▾ next to New workspace") {
            let more = s.ui.views(in: window).compactMap { $0 as? ChromeButton }.first {
                $0.toolTip == "Shell or options"
            }
            try s.user.press(try s.found(more, "the ▾ of New workspace"))
        } expect: {
            _ = try s.ui.menuItem("Workspace settings…", in: window)
        }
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

        try await s.step("Click This Mac") {
            try s.user.press(try s.ui.accessibleButton("This Mac", in: window))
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
            let copy = project.workspaceSettings().copy
            try s.check(copy.contains("vendor/"), "vendor/ kept in Drakkar", got: copy.joined(separator: ", "))
        }

        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
        }
    }

    /// claude saves a setup with `save_workspace_settings` while the sheet is closed: a notice with Show
    /// and Undo; Show opens the sheet with Waiting for Allow over Setup; Allow makes it the setup.
    private static func allowAgentSetup(
        project: ProjectStore,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let pane = try s.found(project.tab(for: workspace)?.agentPane, "the workspace's claude pane")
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
            _ = try s.ui.label("claude set up workspaces · shop", in: window)
            _ = try s.ui.button("Show", in: window)
            _ = try s.ui.button("Undo", in: window)
            let pending = try s.found(project.workspaceSettings().pending, "commands waiting for Allow")
            try ScenarioCheckFailure.requireEqual(pending.commands.setup, agentSetup, "the waiting setup")
        }
        await s.shot("notice", of: window)

        try await s.step("Click Show") {
            try s.user.press(try s.ui.button("Show", in: window))
        } expect: {
            try requireSheet("Waiting for Allow", in: window, s: s)
            let allow = try s.ui.accessibleButton("Allow", in: window)
            try s.check(allow.isEnabled, "Allow enabled", got: "disabled")
        }
        await s.shot("waiting", of: window)

        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Waiting for Allow", in: window), "the yellow line gone", got: "still there")
            let settings = project.workspaceSettings()
            try s.check(settings.pending == nil, "nothing waiting", got: "still waiting")
            try ScenarioCheckFailure.requireEqual(settings.setup, agentSetup, "the setup")
        }

        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
        }
    }

    /// Fails unless the Workspace settings sheet is open and shows `text`.
    private static func requireSheet(_ text: String, in window: NSWindow, s: ScenarioContext) throws {
        try s.check(s.ui.showsText("Workspace settings", in: window), "Workspace settings open", got: "closed")
        try s.check(s.ui.showsText(text, in: window), "“\(text)” on the sheet", got: s.ui.buttonSummary(in: window))
    }

    /// Calls Drakkar's MCP tool `tool` as the claude of `pane` does: a `tools/call` to the app's MCP server
    /// with the pane's token and id from its environment.
    ///
    /// - Returns: The server's reply as text.
    private static func callTool(
        _ tool: String,
        _ arguments: [String: Any],
        as pane: PaneModel,
        s: ScenarioContext
    ) async throws -> String {
        let environment = try s.found(pane.command?.environment, "the claude pane's environment")
        let url = try s.found(environment[ClaudeEnvironment.hookURL].flatMap { URL(string: $0) }, "the hook URL")
        let token = try s.found(environment[ClaudeEnvironment.token], "the token")
        var request = URLRequest(url: HookEndpoint(url: url, token: token).mcpURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(token, forHTTPHeaderField: HookSettings.tokenHeader)
        request.setValue(pane.agentID, forHTTPHeaderField: HookSettings.agentHeader)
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
