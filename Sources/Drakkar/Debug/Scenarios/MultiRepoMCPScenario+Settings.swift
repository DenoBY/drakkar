#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// The settings of a project of the folder through Drakkar's tools: the folder's claude saves api's setup
/// with `save_workspace_settings` and `project`, the user allows it from the notice, `try_workspace_setup`
/// tries it in a trial workspace it deletes, and the claude of `refunds` runs it again with
/// `run_workspace_setup` in api's folder of its workspace, the folder's own settings never; later it saves api's
/// and web's settings with a synced line waiting, and api's with a copied `.env.testing` git sees waiting too: a
/// workspace made then has no `.env.testing`; Allow all on the folder's item allows both, and the next workspace
/// gets it. A script of web changed after that makes web wait again on the folder's item, until its Allow there.
extension MultiRepoMCPScenario {
    /// The note beside Allow all.
    private static let waitingNote = "Synced and copied files go to .git/info/exclude on this Mac."
    /// The head of the box over a setup the agent saved.
    private static let agentChangedSetup = "The agent changed the setup. It runs only after you allow it:"
    /// The notice create_workspaces left for api, never set up then.
    private static let apiNotSetUp = "Workspaces of api aren’t set up"
    /// The projects whose settings the folder's claude saves last, each with a synced line waiting.
    private static let waitingProjects = ["api", "web"]
    private static let folderName = "ivroshe"
    /// The copied line the folder's claude saves for api: a file git sees, waiting for Allow.
    private static let copied = ".env.testing"
    private static let copiedText = "TOKEN=test\n"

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
            let pending = try s.found(api.settings.snapshot().pending, "api's commands waiting for Allow")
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
            let places = s.ui.views(in: window).compactMap { $0 as? NoticeView }.flatMap { notice in
                UIProbe.subtree(notice).compactMap { ($0 as? NSTextField)?.stringValue }
            }
            try s.check(
                !places.contains { $0.hasPrefix("ivroshe · ivroshe") },
                "no notice from ivroshe · ivroshe",
                got: "shown"
            )
        }
        await s.shot("saved-for-api", of: window)

        try await s.step("Click Show on “Workspaces set up · api”") {
            try s.user.press(try showOfSavedNotice(in: window, s: s))
        } expect: {
            try s.check(s.ui.showsText(agentChangedSetup, in: window), "the box with Allow", got: "none")
            let ask = try WorkspaceSettingsScenario.askClaude(in: window, s: s)
            try s.check(ask.name.hasSuffix("claude to set up api"), "api's settings shown", got: ask.name)
        }
        await s.shot("allow-api", of: window)
        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: window))
        } expect: {
            try s.check(!s.ui.showsText(agentChangedSetup, in: window), "the box gone", got: "still there")
            let api = try s.found(project.members.first { $0.project.name == "api" }, "api's store")
            try ScenarioCheckFailure.requireEqual(api.settings.snapshot().setup, setup, "api's setup")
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
        let agent = try s.found(project.tabState.tab(for: workspace)?.agentPane, "the agent of \(name)")
        let group = try s.found(project.groups.workspaceGroup(of: workspace), "the record of \(name)")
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

    /// Allow all on the folder's item allows what the agent saved for api and web, copied lines too.
    ///
    /// The folder's claude saves a setup and a synced `.env` git sees for api and for web, and a copied
    /// `.env.testing` git sees for api, each answered as waiting; a workspace of api made then has no
    /// `.env.testing`. The folder's item of Workspace settings shows a box for each, api's with `Copy` and
    /// `.env.testing` under `Sync`, and marks both `waits` in the list. api's Setup edited in its item without
    /// Done shows in its box as the user's edit, and Allow all saves it, allows web's setup and keeps both `.env`
    /// and api's `.env.testing` out of git on this Mac; the next workspace of api gets `.env.testing`.
    static func allowAll(root: URL, project: ProjectStore, main: PaneModel, window: NSWindow, s: ScenarioContext)
        async throws
    {
        let head = "2 projects wait for you"
        let setups = ["api": "echo api > .ready", "web": "echo web > .ready"]
        try await s.prepare(
            "api and web each have a .env of their own, api a \(copied) too, that git neither ignores nor tracks"
        ) {
            for name in waitingProjects {
                try s.disk.write("TOKEN=\(name)\n", to: ".env", in: root.appending(path: name))
            }
            try s.disk.write(copiedText, to: copied, in: root.appending(path: "api"))
            try s.disk.write("echo one\n", to: webScript, in: root.appending(path: "web"))
        }
        try await clickFolderRow(main: main, project: project, window: window, s: s)
        // Alone first: with commands waiting too, the workspace made next would wait for the setup's approval.
        try await s.step("claude asks save_workspace_settings for api's \(copied)", within: .seconds(30)) {
            let json = #"{"copy":["\#(copied)"],"project":"api"}"#
            s.user.type("mcp \(WorkspaceSettingsMCPTools.saveWorkspaceSettings) \(json)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: main).replacingOccurrences(of: "\n", with: "")
            let answer = screen.components(separatedBy: #"{"copy":["\#(copied)"],"project":"api"}"#).last ?? ""
            try s.check(
                answer.contains(
                    #""mode":"copy","path":"\#(copied)","reason":"Git sees \#(copied), so the entry waits"#
                ),
                "\(copied) waiting in the answer",
                got: s.tail(screen)
            )
            let settings = try member("api", of: project, s: s).settings.snapshot()
            try ScenarioCheckFailure.requireEqual(settings.copy, [copied], "api's copied lines")
            try ScenarioCheckFailure.requireEqual(settings.pendingCopy, [copied], "api's waiting copied lines")
        }
        let before = try await apiWorkspace("env-before", main: main, project: project, window: window, s: s)
        try await s.step("Look at api in env-before") {
        } expect: {
            try s.check(
                !s.disk.exists(before.appending(path: copied)),
                "no \(copied) in api of env-before, waiting for Allow",
                got: "copied"
            )
        }

        try await clickFolderRow(main: main, project: project, window: window, s: s)
        for name in waitingProjects {
            let setup = try s.found(setups[name], "the setup for \(name)")
            let copy: [Any] = [["path": ".env", "mode": "sync"]] + (name == "api" ? [copied] : [])
            let lines = name == "api" ? ".env and \(copied)" : ".env"
            let call = "claude asks save_workspace_settings for \(name)'s setup and \(lines)"
            try await s.step(call, within: .seconds(30)) {
                let arguments = try JSONSerialization.data(
                    withJSONObject: ["project": name, "setup": setup, "copy": copy],
                    options: [.sortedKeys, .withoutEscapingSlashes]
                )
                let json = try s.found(String(bytes: arguments, encoding: .utf8), "the arguments as text")
                s.user.type("mcp \(WorkspaceSettingsMCPTools.saveWorkspaceSettings) \(json)\n", in: window)
            } expect: {
                let screen = try s.ui.screen(of: main).replacingOccurrences(of: "\n", with: "")
                // The answer comes after the call, which names the project.
                let answer = screen.components(separatedBy: #""project":"\#(name)""#).dropFirst().last ?? ""
                try s.check(
                    answer.contains(#""waiting":[{"path":".env","reason":"Waits for the user's Allow"#),
                    ".env waiting in the answer",
                    got: s.tail(screen)
                )
                let store = try member(name, of: project, s: s)
                let settings = store.settings.snapshot()
                let pending = try s.found(settings.pending, "\(name)'s commands waiting for Allow")
                try ScenarioCheckFailure.requireEqual(pending.commands.setup, setup, "\(name)'s waiting setup")
                try ScenarioCheckFailure.requireEqual(settings.sync, [".env"], "\(name)'s synced lines")
                try ScenarioCheckFailure.requireEqual(settings.pendingSync, [".env"], "\(name)'s waiting lines")
                // Sent again, api's line still waits.
                let waitingCopy = name == "api" ? [copied] : []
                try ScenarioCheckFailure.requireEqual(
                    settings.pendingCopy,
                    waitingCopy,
                    "\(name)'s waiting copied lines"
                )
            }
        }

        try await WorkspaceSettingsScenario.clickMore(in: window, s: s)
        try await s.step("Click Workspace settings…") {
            try s.user.press(try s.ui.menuItem("Workspace settings…", in: window))
        } expect: {
            try WorkspaceSettingsScenario.requireSheet(head, in: window, s: s)
            let boxes = try waitingBoxes(after: head, in: window, s: s)
            try ScenarioCheckFailure.requireEqual(boxes.map(\.project), waitingProjects, "the boxes")
            for box in boxes {
                try ScenarioCheckFailure.requireEqual(box.allows, 1, "the Allow buttons in the box of \(box.project)")
                let copiedTexts = box.project == "api" ? ["Copy", copied] : []
                for text in [setups[box.project] ?? "", "Sync", ".env"] + copiedTexts {
                    try s.check(
                        box.texts.contains(text),
                        "“\(text)” in the box of \(box.project)",
                        got: box.texts.joined(separator: " | ")
                    )
                }
                let texts = box.texts.joined(separator: " | ")
                if box.project == "api" {
                    // Copy and its file come after Sync and its line.
                    let order = ["Sync", ".env", "Copy", copied].compactMap { box.texts.firstIndex(of: $0) }
                    try s.check(order == order.sorted(), "Copy and \(copied) under Sync in the box of api", got: texts)
                } else {
                    try s.check(!box.texts.contains("Copy"), "no Copy in the box of \(box.project)", got: texts)
                }
            }
            try s.check(
                s.ui.showsText(waitingNote, in: window),
                "the note beside Allow all",
                got: "none"
            )
            let allowAll = try s.ui.accessibleButton("Allow all", in: window)
            try s.check(allowAll.isEnabled, "Allow all on", got: "off")
        }
        await s.shot("folder-waits", of: window)

        try await s.step("Click the project list in the title") {
            try s.user.press(try s.ui.accessibleButton("Project", in: window))
        } expect: {
            try requireMarks("waits", in: window, s: s)
        }
        try await s.step("Click \(folderName)") {
            try s.user.press(try folderEntry(in: window, s: s))
        } expect: {
            try s.check((try? folderEntry(in: window, s: s)) == nil, "the list closed", got: "open")
            try WorkspaceSettingsScenario.requireSheet(head, in: window, s: s)
        }

        let edited = try await editSetup(of: "api", agentSetup: setups["api"] ?? "", head: head, window: window, s: s)
        let allowed = setups.merging(["api": edited]) { _, mine in mine }

        try await s.step("Click Allow all") {
            try s.user.press(try s.ui.accessibleButton("Allow all", in: window))
        } expect: {
            for name in waitingProjects {
                let settings = try member(name, of: project, s: s).settings.snapshot()
                try s.check(settings.pending == nil, "\(name)'s setup allowed", got: "still waiting")
                try ScenarioCheckFailure.requireEqual(settings.setup, allowed[name], "\(name)'s setup")
                try ScenarioCheckFailure.requireEqual(settings.pendingSync, [], "\(name)'s waiting lines")
                try ScenarioCheckFailure.requireEqual(settings.pendingCopy, [], "\(name)'s waiting copied lines")
                let exclude = try s.disk.read(".git/info/exclude", in: root.appending(path: name))
                let hidden = name == "api" ? ["/.env", "/\(copied)"] : ["/.env"]
                for line in hidden {
                    try s.check(
                        exclude.split(separator: "\n").contains(Substring(line)),
                        "\(line) in \(name)'s .git/info/exclude",
                        got: exclude
                    )
                }
            }
            try s.check(!s.ui.showsText(head, in: window), "the boxes gone", got: "still there")
            try s.check(
                s.ui.accessibleButtons("Allow all", in: window).isEmpty,
                "no Allow all",
                got: "still there"
            )
        }
        try await s.step("Click the project list in the title") {
            try s.user.press(try s.ui.accessibleButton("Project", in: window))
        } expect: {
            try requireMarks("setup", in: window, s: s)
        }
        try await s.step("Click \(folderName)") {
            try s.user.press(try folderEntry(in: window, s: s))
        } expect: {
            try s.check((try? folderEntry(in: window, s: s)) == nil, "the list closed", got: "open")
        }
        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Workspace settings", in: window), "the sheet closed", got: "open")
            let settings = try member("api", of: project, s: s).settings.snapshot()
            try ScenarioCheckFailure.requireEqual(settings.setup, edited, "api's setup Allow all saved")
        }

        let after = try await apiWorkspace("env-after", main: main, project: project, window: window, s: s)
        try await s.step("Look at api in env-after") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read(copied, in: after),
                copiedText,
                "\(copied) in api of env-after, allowed"
            )
        }
    }

    /// A script of web's `.drakkar/workspace/`, there when Allow all allows web's setup.
    private static let webScript = ".drakkar/workspace/lib.sh"

    /// web's script changes after Allow all allowed its setup: the folder's item lists web as waiting with its
    /// commands and `Changed since you approved`, the project list marks it `waits`, and Allow there allows the
    /// script as it is now.
    static func changedScript(root: URL, project: ProjectStore, main: PaneModel, window: NSWindow, s: ScenarioContext)
        async throws
    {
        let head = "1 project waits for you"
        let changed = "Changed since you approved: \(webScript)"
        try await s.prepare("web's \(webScript) changes after its setup was allowed") {
            try s.disk.write("echo two\n", to: webScript, in: root.appending(path: "web"))
        }
        try await clickFolderRow(main: main, project: project, window: window, s: s)
        try await WorkspaceSettingsScenario.clickMore(in: window, s: s)
        try await s.step("Click Workspace settings…") {
            try s.user.press(try s.ui.menuItem("Workspace settings…", in: window))
        } expect: {
            try WorkspaceSettingsScenario.requireSheet(head, in: window, s: s)
            let boxes = try waitingBoxes(after: head, in: window, s: s)
            try ScenarioCheckFailure.requireEqual(boxes.map(\.project), ["web"], "the boxes")
            let box = try s.found(boxes.first, "the box of web")
            try ScenarioCheckFailure.requireEqual(box.allows, 1, "the Allow buttons in the box of web")
            for text in ["Setup", "echo web > .ready", changed] {
                try s.check(
                    box.texts.contains(text),
                    "“\(text)” in the box of web",
                    got: box.texts.joined(separator: " | ")
                )
            }
        }
        await s.shot("folder-waits-script", of: window)

        try await s.step("Click the project list in the title") {
            try s.user.press(try s.ui.accessibleButton("Project", in: window))
        } expect: {
            for (name, mark) in [("web", "waits"), ("api", "setup")] {
                let rows = s.ui.accessibleButtons(name, in: window).map(\.name)
                try s.check(
                    rows.contains { $0.contains(mark) },
                    "\(name) marked \(mark)",
                    got: rows.joined(separator: " | ")
                )
            }
        }
        try await s.step("Click \(folderName)") {
            try s.user.press(try folderEntry(in: window, s: s))
        } expect: {
            try s.check((try? folderEntry(in: window, s: s)) == nil, "the list closed", got: "open")
            try WorkspaceSettingsScenario.requireSheet(head, in: window, s: s)
        }
        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: window))
        } expect: {
            let settings = try member("web", of: project, s: s).settings.snapshot()
            try s.check(settings.isApproved, "web's setup allowed", got: "still waiting")
            try ScenarioCheckFailure.requireEqual(settings.changedScripts, [], "web's changed scripts")
            try s.check(!s.ui.showsText(head, in: window), "the box gone", got: "still there")
        }
        try await s.step("Click the project list in the title") {
            try s.user.press(try s.ui.accessibleButton("Project", in: window))
        } expect: {
            try requireMarks("setup", in: window, s: s)
        }
        try await s.step("Click \(folderName)") {
            try s.user.press(try folderEntry(in: window, s: s))
        } expect: {
            try s.check((try? folderEntry(in: window, s: s)) == nil, "the list closed", got: "open")
        }
        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Workspace settings", in: window), "the sheet closed", got: "open")
        }
    }

    /// The folder's claude makes the workspace `name` of api with `create_workspaces`.
    ///
    /// - Returns: api's folder of the new workspace.
    private static func apiWorkspace(
        _ name: String,
        main: PaneModel,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws -> URL {
        let known = Set(project.workspaces.map(\.path))
        try await clickFolderRow(main: main, project: project, window: window, s: s)
        var made: URL?
        try await s.step("claude asks create_workspaces for \(name) in api", within: .seconds(40)) {
            let task = #"{"tasks":[{"task":"Check the env","name":"\#(name)","type":"feature","projects":["api"]}]}"#
            s.user.type("mcp \(DrakkarMCPTools.createWorkspaces) \(task)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: main).replacingOccurrences(of: "\n", with: "")
            try s.check(screen.contains(#""workspace":"\#(name)""#), "the answer naming \(name)", got: s.tail(screen))
            let workspace = try s.found(
                project.workspaces.first { !known.contains($0.path) && $0.record.groupID != nil },
                "the workspace \(name)",
                got: "\(project.workspaces.map(\.name))"
            )
            try s.check(!project.isPreparing(workspace), "\(name) made", got: "still being made; " + s.tail(screen))
            let group = try s.found(project.groups.workspaceGroup(of: workspace), "the record of \(name)")
            let api = group.members.first { $0.project.lastPathComponent == "api" }
            made = try s.found(api?.worktree, "api in \(name)")
        }
        return try s.found(made, "api's folder of \(name)")
    }

    /// Opens the item of `name` from its box, types into its Setup without Done and goes back to the folder's
    /// item, whose box shows the text typed with `Your edit: Allow saves it` in place of the agent's.
    ///
    /// - Returns: The Setup as typed.
    private static func editSetup(
        of name: String,
        agentSetup: String,
        head: String,
        window: NSWindow,
        s: ScenarioContext
    ) async throws -> String {
        // The setup field shows the agent's waiting setup; the box over it shows the same text, not editable.
        func setupEditor() throws -> NSTextView {
            let editors = s.ui.accessibleElements(in: window).compactMap { $0.object as? NSTextView }
            return try s.found(
                editors.first { $0.window === window && $0.isEditable },
                "the Setup field of \(name)",
                got: "\(editors.count) text views"
            )
        }
        try await s.step("Click \(name) in its box") {
            try s.user.press(try s.found(s.ui.accessibleButtons(name, in: window).last, "the link of \(name)"))
        } expect: {
            try s.check(!s.ui.showsText(head, in: window), "\(name)'s item", got: "the folder's")
            let editor = try setupEditor()
            try ScenarioCheckFailure.requireEqual(editor.string, agentSetup, "\(name)'s Setup field")
            // The card lays the item out again a pass after it shows: the field is pressed once it is whole.
            try UIProbe.requireWhole(editor, "the Setup field of \(name)")
        }
        try await s.step("Click the Setup field") {
            try s.user.focus(try setupEditor())
        } expect: {
            let editor = try setupEditor()
            try s.check(window.firstResponder === editor, "the Setup field focused", got: s.ui.focus(in: window))
        }
        var edited = ""
        try await s.step("Type && echo edited") {
            s.user.type(" && echo edited", in: window)
        } expect: {
            edited = try setupEditor().string
            try s.check(edited.contains("echo edited"), "the edit in the Setup field", got: edited)
        }
        try await s.step("Click the project list in the title") {
            try s.user.press(try s.ui.accessibleButton("Project", in: window))
        } expect: {
            _ = try folderEntry(in: window, s: s)
        }
        try await s.step("Click \(folderName)") {
            try s.user.press(try folderEntry(in: window, s: s))
        } expect: {
            try WorkspaceSettingsScenario.requireSheet(head, in: window, s: s)
            let box = try s.found(
                try waitingBoxes(after: head, in: window, s: s).first { $0.project == name },
                "the box of \(name)"
            )
            for text in [edited, "Your edit: Allow saves it"] {
                try s.check(box.texts.contains(text), "“\(text)” in the box", got: box.texts.joined(separator: " | "))
            }
            try s.check(!box.texts.contains(agentSetup), "the agent's setup no longer shown", got: agentSetup)
            try s.check(try s.ui.accessibleButton("Allow all", in: window).isEnabled, "Allow all on", got: "off")
        }
        await s.shot("folder-waits-edit", of: window)
        return edited
    }

    /// A box on the folder's item as the accessibility tree reads it: the project its link names, its texts
    /// and how many Allow buttons it has.
    private struct WaitingBox {
        var project: String
        var texts: [String] = []
        var allows = 0
    }

    /// The boxes under `head` on the folder's item, top to bottom: each from its project's link to the next
    /// one, the last up to the note beside Allow all.
    private static func waitingBoxes(after head: String, in window: NSWindow, s: ScenarioContext) throws
        -> [WaitingBox]
    {
        let elements = s.ui.accessibleElements(in: window)
        let start = try s.found(
            elements.firstIndex { $0.role == .staticText && $0.name == head },
            "“\(head)”"
        )
        var boxes: [WaitingBox] = []
        for element in elements[(start + 1)...] {
            if element.role == .button, waitingProjects.contains(element.name) {
                boxes.append(WaitingBox(project: element.name))
            } else if element.role == .button, element.name == "Allow all" || element.name == "Done" {
                break
            } else if element.role == .staticText, element.name == waitingNote {
                break
            } else if element.role == .button, element.name == "Allow" {
                boxes.indices.last.map { boxes[$0].allows += 1 }
            } else if element.role == .staticText {
                boxes.indices.last.map { boxes[$0].texts.append(element.name) }
            }
        }
        return boxes
    }

    /// Fails unless the open project list marks api and web `mark`.
    private static func requireMarks(_ mark: String, in window: NSWindow, s: ScenarioContext) throws {
        for name in waitingProjects {
            let rows = s.ui.accessibleButtons(name, in: window).map(\.name)
            try s.check(
                rows.contains { $0.contains(mark) },
                "\(name) marked \(mark)",
                got: rows.joined(separator: " | ")
            )
        }
    }

    /// The folder's entry of the open project list.
    private static func folderEntry(in window: NSWindow, s: ScenarioContext) throws -> AccessibleElement {
        try s.found(
            s.ui.accessibleButtons(folderName, in: window).first { $0.name.contains("folder") },
            "the \(folderName) entry of the list"
        )
    }

    /// The store of the folder's project `name`.
    private static func member(_ name: String, of project: ProjectStore, s: ScenarioContext) throws -> ProjectStore {
        try s.found(project.members.first { $0.project.name == name }, "\(name)'s store")
    }

    /// Show on the notice of api's saved settings, in the window of the folder.
    private static func showOfSavedNotice(in window: NSWindow, s: ScenarioContext) throws -> ChromeButton {
        let notice = try s.notice("Workspaces set up · api", in: window)
        return try s.ui.button("Show", in: window, inside: notice)
    }

    /// The folders api's setup ran in, as its log has them.
    private static func runs(in log: URL, s: ScenarioContext) throws -> [URL] {
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map { URL(filePath: String($0), directoryHint: .isDirectory) }
    }

    static func clickFolderRow(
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
#endif
