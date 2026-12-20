#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// The setups of a workspace of several repositories: Workspace settings of the folder list it and its
/// projects, each picked showing its own; a new workspace asks one "Run this setup?" for the setups api and
/// web committed, runs them before its claude starts, each with the workspace's projects and ten ports of
/// its own, and holds its own copies of the folder's copied and synced entries; a failed setup of web holds
/// the next workspace's claude behind the Setup failed strip until Run again passes.
extension MultiRepoWorkspaceScenario {
    /// The workspace "Run this setup?" asks about.
    static let askedName = "auth"
    /// The workspace whose web setup fails first.
    static let failedName = "billing"
    /// What the folder's own `.idea/workspace.xml` holds.
    static let ideaText = "<project/>\n"
    static let notesText = "# todo\n"

    /// api's setup writes the workspace's projects and its ports; web's fails while the flag file
    /// `flag` exists, else writes its port.
    static func setups(flag: URL) -> [(project: String, setup: String)] {
        let flagPath = flag.path(percentEncoded: false)
        return [
            (
                "api",
                "printf '%s\\n' \"$DRAKKAR_PROJECTS\" > .projects\necho \"$PORT $DRAKKAR_GROUP_PORT_BASE\" > .ports"
            ),
            ("web", "if [ -e '\(flagPath)' ]; then echo 'web: no database yet'; exit 1; fi\necho \"$PORT\" > .ports"),
        ]
    }

    /// The folder copies `.idea/` and syncs `notes/` for its workspaces, api and web commit their setups in
    /// `.drakkar/workspace/workspace.json`; Workspace settings open on the folder and show api's once it is picked.
    static func settings(root: URL, project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws -> URL {
        let flag = s.root.url.appending(path: "web-is-broken")
        try await s.prepare(
            "\(rootName) copies .idea/ and syncs notes/ (Add file or folder's open panel is beyond a scenario); "
                + "api and web commit their setups in .drakkar/workspace/workspace.json"
        ) {
            try s.disk.write(ideaText, to: ".idea/workspace.xml", in: root)
            try s.disk.write(notesText, to: "notes/todo.md", in: root)
            let shown = project.settings.snapshot()
            let saved = project.settings.saveWorkspaceSettings(
                setup: nil,
                teardown: nil,
                copy: [".idea/"],
                sync: ["notes"],
                shown: shown
            )
            try s.check(saved, "the folder's copy list saved", got: "refused")
            for (name, setup) in setups(flag: flag) {
                let data = try JSONSerialization.data(withJSONObject: ["setup": setup], options: [.sortedKeys])
                let json = try s.found(String(bytes: data, encoding: .utf8), "the settings as text")
                try await s.disk.commit(
                    "Set up workspaces",
                    writing: [WorkspaceConfig.relativePath: json],
                    in: root.appending(path: name, directoryHint: .isDirectory)
                )
            }
            s.ui.exposeSwiftUIAccessibility()
        }

        try await WorkspaceSettingsScenario.clickMore(in: window, s: s)
        try await s.step("Click Workspace settings…") {
            try s.user.press(try s.ui.menuItem("Workspace settings…", in: window))
        } expect: {
            // The folder's own, kept on this Mac: its entries, no setup of its own; Ask claude sets up every project.
            try WorkspaceSettingsScenario.requireSheet("Only you see these settings.", in: window, s: s)
            let ask = try WorkspaceSettingsScenario.askClaude(in: window, s: s)
            try s.check(
                ask.name.hasSuffix("claude to set up all projects"),
                "Ask claude about all projects",
                got: ask.name
            )
            for entry in [".idea/", "notes/"] {
                let texts = s.ui.accessibleElements(in: window).map(\.name).filter { $0.contains(entry) }
                try s.check(s.ui.showsText(entry, in: window), "the \(entry) row", got: texts.joined(separator: " | "))
            }
            _ = try s.ui.accessibleButton("Project", in: window)
        }
        await s.shot("settings-folder", of: window)

        try await s.step("Click the project list in the title") {
            try s.user.press(try s.ui.accessibleButton("Project", in: window))
        } expect: {
            for name in projects {
                let row = try s.ui.accessibleButton(name, in: window)
                try s.check(row.name.contains("setup"), "\(name) marked setup", got: row.name)
            }
        }
        await s.shot("settings-list", of: window)

        try await s.step("Click api") {
            try s.user.press(try s.ui.accessibleButton("api", in: window))
        } expect: {
            try WorkspaceSettingsScenario.requireSheet(
                "In api/\(WorkspaceConfig.relativePath) — commit it in api.",
                in: window,
                s: s
            )
            let ask = try WorkspaceSettingsScenario.askClaude(in: window, s: s)
            try s.check(ask.name.hasSuffix("claude to set up api"), "Ask claude about api", got: ask.name)
            try s.check(
                !s.ui.showsText(".idea/", in: window),
                "the folder's entries gone with the folder",
                got: "still shown"
            )
        }
        await s.shot("settings-api", of: window)

        // api's settings are its file's, read-only here: the card has only Close.
        try await s.step("Click Close") {
            try s.user.press(try s.ui.accessibleButton("Close", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Workspace settings", in: window), "the sheet closed", got: "open")
        }
        return flag
    }

    /// The new workspace `auth` asks "Run this setup?" for api's and web's setups, each under its project and file,
    /// api's as its file reads a moment before Create; Run runs them, then its claude starts in a folder with its own
    /// `.idea/` and `notes/`.
    static func runThisSetup(project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws {
        let question = "Run this setup?"
        let api = project.project.root.appending(path: "api", directoryHint: .isDirectory)
        // A line the editor adds to api's setup right before Create, before the folder's events tell it.
        let added = "true # saved just now"
        try await fillNewWorkspace(askedName, project: project, window: window, s: s)
        var made: WorkspaceModel?
        try await s.step(
            "Save api's setup with one more line in an editor, then click Create workspace",
            within: .seconds(40)
        ) {
            let setup = try s.found(setups(flag: s.root.url).first?.setup, "api's setup") + "\n" + added
            let data = try JSONSerialization.data(withJSONObject: ["setup": setup], options: [.sortedKeys])
            try data.write(to: api.appending(path: WorkspaceConfig.relativePath))
            let dialog = try s.ui.requireDialog("New workspace", in: window)
            try s.user.press(try s.ui.button("Create workspace", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog(question, in: window)
            let asked = project.setups.groupApproval?.projects.first { $0.name == "api" }?.commands.setup
            try s.check(asked?.hasSuffix(added) == true, "api's setup as saved just now", got: asked ?? "none")
            _ = try s.ui.label("\(rootName) · \(askedName)", in: window, inside: dialog)
            for name in projects {
                _ = try s.ui.label(name, in: window, inside: dialog)
                _ = try s.ui.label("\(name)/\(WorkspaceConfig.relativePath)", in: window, inside: dialog)
            }
            _ = try s.ui.button("Skip", in: window, inside: dialog)
            _ = try s.ui.button("Run", in: window, inside: dialog)
            let workspace = try groupWorkspace(named: askedName, in: project, s: s)
            try ScenarioCheckFailure.requireEqual(
                project.setups.group(at: workspace.path)?.phase,
                .waitingForApproval,
                "\(askedName)'s setups"
            )
            made = workspace
        }
        await s.shot("run-this-setup", of: window)
        let workspace = try s.found(made, "the workspace \(askedName)")
        let group = try s.found(project.groups.workspaceGroup(of: workspace), "the record of \(askedName)")

        try await s.step("Click Run", within: .seconds(40)) {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Run", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(question, in: window) == nil, "the question closed", got: "still open")
            try s.check(project.setups.group(at: workspace.path) == nil, "the setups passed", got: "not yet")
            let pane = try s.found(project.tabState.tab(for: workspace)?.agentPane, "the claude of \(askedName)")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(FakeClaude.banner), "claude started", got: s.tail(screen))
            try requireOwnCopies(in: group.folder, s: s)
            try requirePorts(of: group, s: s)
        }
        await s.shot("setup-ran", of: window)
    }

    /// The folder's `.idea/` and `notes/` in `folder` are folders of the workspace's own, not links.
    private static func requireOwnCopies(in folder: URL, s: ScenarioContext) throws {
        for (entry, file, text) in [(".idea", "workspace.xml", ideaText), ("notes", "todo.md", notesText)] {
            let path = folder.appending(path: entry).path(percentEncoded: false)
            let link = try? FileManager.default.destinationOfSymbolicLink(atPath: path)
            try s.check(link == nil, "\(entry)/ a folder of the workspace's own", got: "a link to \(link ?? "")")
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read("\(entry)/\(file)", in: folder),
                text,
                "\(entry)/\(file) in the workspace"
            )
        }
    }

    /// api's setup heard the workspace's projects, and each project had ten ports of its own in the
    /// workspace's block, api's first by its place in the folder.
    private static func requirePorts(of group: WorkspaceGroup, s: ScenarioContext) throws {
        func worktree(_ name: String) throws -> URL {
            try s.found(group.members.first { $0.project.lastPathComponent == name }?.worktree, "\(name) in it")
        }
        try ScenarioCheckFailure.requireEqual(
            try s.disk.read(".projects", in: try worktree("api")),
            "api\nweb\n",
            "DRAKKAR_PROJECTS in api's setup"
        )
        let api = try s.disk.read(".ports", in: try worktree("api")).split(separator: " ")
            .compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let web = Int(
            try s.disk.read(".ports", in: try worktree("web")).trimmingCharacters(in: .whitespacesAndNewlines)
        )
        try s.check(
            api.count == 2 && api[0] == api[1] && api[0] % 10 == 0,
            "api's PORT the first of the workspace's block",
            got: "PORT and DRAKKAR_GROUP_PORT_BASE \(api)"
        )
        try s.check(
            web == api.first.map { $0 + 10 },
            "web's PORT the next ten",
            got: "\(web.map(String.init) ?? "none") after api's \(api)"
        )
    }

    /// web's setup fails in the new workspace `billing`: the Setup failed strip names web and holds claude;
    /// once the cause is gone, Run again runs web's setup, the strip goes and claude starts.
    static func failedSetup(flag: URL, project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws {
        try await s.prepare("web loses its database: its setup fails while \(flag.lastPathComponent) exists") {
            try Data().write(to: flag)
        }
        try await fillNewWorkspace(failedName, project: project, window: window, s: s)
        var made: WorkspaceModel?
        try await s.step("Click Create workspace", within: .seconds(40)) {
            let dialog = try s.ui.requireDialog("New workspace", in: window)
            try s.user.press(try s.ui.button("Create workspace", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("New workspace", in: window) == nil, "the form closed", got: "still open")
            let workspace = try groupWorkspace(named: failedName, in: project, s: s)
            guard case .failed(let failure) = project.setups.status(at: workspace.path) else {
                throw ScenarioCheckFailure(
                    expected: "Setup failed",
                    actual: String(describing: project.setups.status(at: workspace.path))
                )
            }
            try ScenarioCheckFailure.requireEqual(failure.projects, ["web"], "the projects whose setup failed")
            let kinds = project.tabs(for: workspace).flatMap(\.orderedPanes).map(\.kind)
            try s.check(kinds == [.shell], "a shell in place of claude", got: "\(kinds)")
            _ = try s.ui.label("Setup failed", in: window)
            _ = try s.ui.label("claude was not started.", in: window)
            let meta = s.ui.views(in: window).compactMap { ($0 as? NSTextField)?.stringValue }
                .first { $0.hasPrefix("web · ") }
            try s.check(
                meta?.hasPrefix("web · (code 1) · ") == true,
                "“web · (code 1) · <time>” on the strip",
                got: meta ?? "none"
            )
            for title in ["Ask ✻ claude to fix", "Show output", "Start claude anyway", "Run again"] {
                _ = try s.ui.button(title, in: window)
            }
            _ = try s.ui.label("setup failed · web", in: window)
            // Its tab opened behind: the failure is told in the stack too, with Show setup and Retry.
            let notice = try s.notice("Setup failed in \(failedName)", in: window)
            _ = try s.ui.label("web: no database yet", in: window, inside: notice)
            _ = try s.ui.button("Show setup", in: window, inside: notice)
            _ = try s.ui.button("Retry", in: window, inside: notice)
            made = workspace
        }
        await s.shot("setup-failed", of: window)
        let workspace = try s.found(made, "the workspace \(failedName)")
        let group = try s.found(project.groups.workspaceGroup(of: workspace), "the record of \(failedName)")

        try await s.prepare("web gets its database back") {
            try FileManager.default.removeItem(at: flag)
        }
        try await s.step("Click Retry in the notice “Setup failed in \(failedName)”", within: .seconds(40)) {
            let notice = try s.notice("Setup failed in \(failedName)", in: window)
            try s.user.press(try s.ui.button("Retry", in: window, inside: notice))
        } expect: {
            try s.check(project.setups.status(at: workspace.path) == nil, "the strip gone", got: "still there")
            try s.check(s.ui.labels("Setup failed", in: window).isEmpty, "no Setup failed", got: "still shown")
            let pane = try s.found(project.tabState.tab(for: workspace)?.agentPane, "the claude of \(failedName)")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(FakeClaude.banner), "claude started", got: s.tail(screen))
            let web = try s.found(group.members.first { $0.project.lastPathComponent == "web" }, "web in it")
            try s.check(s.disk.exists(web.worktree.appending(path: ".ports")), "web's setup ran", got: "no .ports")
        }
        await s.shot("setup-passed", of: window)
    }

    /// ⌘N, api and web checked, `name` typed as the branch.
    private static func fillNewWorkspace(
        _ name: String,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let title = "New workspace"
        try await s.step("Press ⌘N (New workspace)") {
            try s.user.press("n", .command, in: window)
        } expect: {
            _ = try s.ui.requireDialog(title, in: window)
        }
        for project in projects {
            try await s.step("Check \(project)") {
                let dialog = try s.ui.requireDialog(title, in: window)
                let row = try projectRow(project, in: dialog, s: s)
                if row.accessibilityValue() as? Bool != true { try s.user.press(row) }
            } expect: {
                let dialog = try s.ui.requireDialog(title, in: window)
                let row = try projectRow(project, in: dialog, s: s)
                try s.check(row.accessibilityValue() as? Bool == true, "\(project) checked", got: "not checked")
            }
        }
        try await typeBranchName(name, title: title, in: window, s: s) { dialog in
            let marks = UIProbe.subtree(dialog).filter {
                !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityLabel()?.hasPrefix("No setup") == true
            }
            try s.check(marks.isEmpty, "no “· no setup”", got: "\(marks.count) shown")
        }
    }

    /// The workspace of several repositories on the branch `name`.
    private static func groupWorkspace(named name: String, in project: ProjectStore, s: ScenarioContext) throws
        -> WorkspaceModel
    {
        try s.found(
            project.workspaces.first { model in
                guard let branch = project.groups.workspaceGroup(of: model)?.branch else { return false }
                return branch == name || branch.hasSuffix("/\(name)")
            },
            "the workspace \(name)",
            got: "workspaces: \(project.workspaces.map(\.name))"
        )
    }
}
#endif
