import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The settings of a project of the folder through Drakkar's tools: the folder's claude saves api's setup
/// with `save_workspace_settings` and `project`, the user allows it from the notice, `try_workspace_setup`
/// tries it in a trial workspace it deletes, and the claude of `refunds` runs it again with
/// `run_workspace_setup` in api's folder of its workspace, the folder's own settings never.
extension MultiRepoMCPScenario {
    /// The head of the box over a setup the agent saved.
    private static let agentChangedSetup = "The agent changed the setup. It runs only after you allow it:"
    /// The notice create_workspaces left for api, never set up then.
    private static let apiNotSetUp = "Workspaces of api aren’t set up"

    static func settingsTools(
        project: ProjectStore,
        workspace: WorkspaceModel,
        main: PaneModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let log = s.root.url.appending(path: "api-setup.log")
        // Where each run of api's setup ran, a line each.
        let setup = "pwd >> '\(log.path(percentEncoded: false))'"
        try await s.prepare("Turn on the accessibility tree a screen reader would") {
            s.ui.exposeSwiftUIAccessibility()
        }
        try await clickFolderRow(main: main, project: project, window: window, s: s)
        try await s.step("claude asks save_workspace_settings for api's setup", within: .seconds(30)) {
            let arguments = try JSONSerialization.data(
                withJSONObject: ["project": "api", "setup": setup],
                options: [.sortedKeys, .withoutEscapingSlashes]
            )
            let json = try s.found(String(bytes: arguments, encoding: .utf8), "the arguments as text")
            s.user.type("mcp \(WorkspaceSettingsMCPTools.saveWorkspaceSettings) \(json)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: main).replacingOccurrences(of: "\n", with: "")
            try s.check(screen.contains("Saved on this Mac."), "the answer", got: s.tail(screen))
            let api = try s.found(project.members.first { $0.project.name == "api" }, "api's store")
            let pending = try s.found(api.workspaceSettings().pending, "api's commands waiting for Allow")
            try ScenarioCheckFailure.requireEqual(pending.commands.setup, setup, "api's waiting setup")
            _ = try showOfSavedNotice(in: window, s: s)
            // The save set api up: its notice from create_workspaces goes, web's may stay.
            try s.check(
                s.ui.labels(apiNotSetUp, in: window).isEmpty
                    && !s.app.store.workspaceNotices.contains { $0.title == apiNotSetUp },
                "no “\(apiNotSetUp)”",
                got: "still shown"
            )
            // The folder's main checkout has no branch: its notices name the folder once.
            try s.check(
                s.ui.labels("ivroshe · ivroshe", in: window).isEmpty,
                "no notice titled ivroshe · ivroshe",
                got: "shown"
            )
        }
        await s.shot("saved-for-api", of: window)

        try await s.step("Click Show on “Workspaces set up · api”") {
            try s.user.press(try showOfSavedNotice(in: window, s: s))
        } expect: {
            try s.check(s.ui.showsText(agentChangedSetup, in: window), "the box with Allow", got: "none")
            let ask = try s.ui.accessibleButton("Ask", in: window)
            try s.check(ask.name.hasSuffix("claude to set up api"), "api's settings shown", got: ask.name)
        }
        await s.shot("allow-api", of: window)
        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: window))
        } expect: {
            try s.check(!s.ui.showsText(agentChangedSetup, in: window), "the box gone", got: "still there")
            let api = try s.found(project.members.first { $0.project.name == "api" }, "api's store")
            try ScenarioCheckFailure.requireEqual(api.workspaceSettings().setup, setup, "api's setup")
        }
        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Workspace settings", in: window), "the sheet closed", got: "open")
        }

        try await trySetup(log: log, project: project, main: main, window: window, s: s)
        try await runSetup(log: log, project: project, workspace: workspace, window: window, s: s)
    }

    /// `try_workspace_setup` from the folder's claude makes a trial workspace of api, runs its setup there and
    /// deletes it.
    private static func trySetup(
        log: URL,
        project: ProjectStore,
        main: PaneModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await clickFolderRow(main: main, project: project, window: window, s: s)
        try await s.step("claude asks try_workspace_setup", within: .seconds(60)) {
            s.user.type("mcp \(WorkspaceSettingsMCPTools.tryWorkspaceSetup) {}\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: main).replacingOccurrences(of: "\n", with: "")
            try s.check(
                screen.contains(#""workspace":"setup-trial-1""#),
                "the answer naming the trial setup-trial-1",
                got: s.tail(screen)
            )
            try s.check(screen.contains(#""project":"api""#), "api tried", got: s.tail(screen))
            try s.check(screen.contains(#""result":"succeeded""#), "its setup passed", got: s.tail(screen))
            try s.check(
                screen.contains("Its teardown runs when the trash is emptied"),
                "the trial deleted",
                got: s.tail(screen)
            )
            let ran = try runs(in: log, s: s)
            try s.check(ran.count == 1, "api's setup ran once", got: "\(ran)")
            try s.check(!s.disk.exists(ran[0]), "the trial's folder gone", got: "\(ran[0].path()) still there")
            try s.check(
                !project.workspaces.contains { $0.name.contains("setup-trial") },
                "no trial workspace left",
                got: "\(project.workspaces.map(\.name))"
            )
        }
        await s.shot("tried", of: window)
    }

    /// `run_workspace_setup` from the claude of `refunds` runs api's setup in api's folder of the workspace.
    private static func runSetup(
        log: URL,
        project: ProjectStore,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let agent = try s.found(project.tab(for: workspace)?.agentPane, "the agent of \(name)")
        let group = try s.found(project.workspaceGroup(of: workspace), "the record of \(name)")
        let api = try s.found(group.members.first { $0.project.lastPathComponent == "api" }, "api in \(name)")
        try await s.step("Click the \(workspace.name) row") {
            try s.user.press(try s.ui.workspaceRow(workspace.name, in: window))
        } expect: {
            try s.check(project.activeTab?.agentPane === agent, "the tab of \(name) in front", got: "another")
            try s.requireTyping(into: agent, in: window)
        }
        try await s.step("The claude of \(name) asks run_workspace_setup", within: .seconds(40)) {
            s.user.type("mcp \(WorkspaceSettingsMCPTools.runWorkspaceSetup) {}\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: agent).replacingOccurrences(of: "\n", with: "")
            try s.check(screen.contains(#""workspace":"\#(name)""#), "the answer naming \(name)", got: s.tail(screen))
            try s.check(screen.contains(#""project":"api""#), "api's setup", got: s.tail(screen))
            try s.check(screen.contains(#""result":"succeeded""#), "its setup passed", got: s.tail(screen))
            let ran = try runs(in: log, s: s)
            try s.check(ran.count == 2, "api's setup ran again", got: "\(ran)")
            try s.check(
                MultiRepoScenario.same(ran[1], api.worktree),
                "in api's folder of \(name), not the folder's",
                got: ran[1].path(percentEncoded: false)
            )
        }
        await s.shot("setup-run", of: window)
    }

    /// Show on the notice of api's saved settings, in the window of the folder.
    private static func showOfSavedNotice(in window: NSWindow, s: ScenarioContext) throws -> ChromeButton {
        let title = try s.ui.label("Workspaces set up · api", in: window)
        let notice = try s.found(
            sequence(first: title as NSView, next: \.superview).first { $0 is NoticeView },
            "the notice of api's settings"
        )
        return try s.ui.button("Show", in: window, inside: notice)
    }

    /// The folders api's setup ran in, as its log has them.
    private static func runs(in log: URL, s: ScenarioContext) throws -> [URL] {
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map { URL(filePath: String($0), directoryHint: .isDirectory) }
    }

    private static func clickFolderRow(
        main: PaneModel,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Click the YOUR FOLDER row") {
            try s.user.press(
                try s.found(
                    s.ui.views(in: window).compactMap { $0 as? WorkspaceRowView }.first {
                        $0.accessibilityIdentifier() == WorkspacesSidebar.mainRowIdentifier
                    },
                    "the YOUR FOLDER row"
                )
            )
        } expect: {
            try s.check(project.activeTab?.agentPane === main, "the folder's claude in front", got: "another tab")
            try s.requireTyping(into: main, in: window)
        }
    }
}
