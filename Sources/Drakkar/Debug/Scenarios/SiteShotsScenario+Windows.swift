#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

extension SiteShotsScenario {
    static let setupQuestionId = "setup-question"
    static let newWorkspaceTitle = "New workspace"
    static let newWorkspaceName = "export-bookmarks"
    static let conflictTitle = "Can’t merge cleanly"
    static let mergedFile = "bookmarks/config.py"
    static let mergedText = """
        \"\"\"Settings of the bookmarks API.\"\"\"

        HOST = "127.0.0.1"
        PORT = 8000
        LOG_LEVEL = "info"

        # One page of GET /bookmarks.
        PAGE = 50
        MAX_PAGE = 200

        # Seconds a slow client may take.
        TIMEOUT = 10


        def address() -> str:
            return f"{HOST}:{PORT}"


        def page_size(asked: int) -> int:
            return min(asked, MAX_PAGE)


        def is_debug() -> bool:
            return LOG_LEVEL == "debug"

        """
    static let trackerJSON = """
        {
          "mcpServers": {
            "tracker": {
              "url": "https://tracker.example.com/mcp",
              "headers": { "Authorization": "Bearer ${TRACKER_KEY}" }
            }
          }
        }
        """

    static let windowShots: [Shot] = [
        Shot.still("new-workspace-options") { site, s in
            try await showNewWorkspaceForm(on: serverName(s), site, s: s)
        }
        .cropped { site, s in try dialogFrame(newWorkspaceTitle, site, s: s) }
        .tidyingUp { site, s in try await cancelDialog(newWorkspaceTitle, in: site.window, s: s) },
        Shot.still("new-tab-menu") { site, s in
            try await openNewTabMenu(site, s: s)
        }
        .cropped { site, s in try newTabMenuFrame(site, s: s) }
        .tidyingUp { site, s in try await closeNewTabMenu(site, s: s) },
        Shot.still("files-merge") { site, s in
            try await showFileMerge(site, s: s)
        }
        .cropped { site, s in try dialogFrame("Merge \(mergedFileName)", site, s: s) }
        .tidyingUp { site, s in try await takeAgentsVersion(site, s: s) },
        Shot.still("move-to-server") { site, s in
            try await showMoveSheet(site, s: s)
        }
        .cropped { site, s in try moveSheetFrame(site, s: s) }
        .tidyingUp { site, s in try await cancelMove(site, s: s) },
        Shot.still("merge-conflict") { site, s in
            try await showMergeConflict(site, s: s)
        }
        .cropped { site, s in try dialogFrame(conflictTitle, site, s: s) }
        .tidyingUp { site, s in try await cancelDialog(conflictTitle, in: site.window, s: s) },
        Shot.still("connections-add") { site, s in
            try await showAddConnection(site, s: s)
        }
        .inWindow { _, s in try s.ui.settingsWindow() }
        .cropped { _, s in
            let dialog = try s.ui.requireDialog("Add connection", in: s.ui.settingsWindow())
            return dialog.convert(dialog.bounds, to: nil)
        }
        .tidyingUp { _, s in try await cancelDialog("Add connection", in: s.ui.settingsWindow(), s: s) },
        Shot.still("settings-devices-connected") { site, s in
            try await showConnectedDevices(site, s: s)
        }
        .inWindow { _, s in try s.ui.settingsWindow() },
        otherBranchStill,
    ]

    private static var mergedFileName: String { String(mergedFile.split(separator: "/").last ?? "") }

    private static func serverName(_ s: ScenarioContext) throws -> String {
        try s.found(s.app.store.machines.servers.first?.name, "the run's server")
    }

    // MARK: - Dialogs

    private static func cancelDialog(_ title: String, in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click Cancel in “\(title)”") {
            let dialog = try s.ui.requireDialog(title, in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(title, in: window) == nil, "the dialog closed", got: "open")
        }
    }

    private static func showHealth(_ site: Site, s: ScenarioContext) async throws {
        try await closeSettings(s: s)
        try await setAskPanel(shown: false, site, s: s)
        try await showTab(of: .health, site, s: s)
    }

    // MARK: - New workspace

    static func askSetupQuestion(of project: ProjectStore, in window: NSWindow, s: ScenarioContext) async throws {
        let title = "Set up workspaces for \(project.project.name)?"
        let exclude = projectFolder.appending(path: ".git/info/exclude")
        let kept = (try? String(contentsOf: exclude, encoding: .utf8)) ?? ""
        let env = projectFolder.appending(path: ".env")
        let venv = projectFolder.appending(path: ".venv", directoryHint: .isDirectory)
        try await s.prepare("bookmarks has .env and .venv on this Mac, kept out of git") {
            try (kept + ".env\n.venv/\n").write(to: exclude, atomically: true, encoding: .utf8)
            try Data(localEnv.utf8).write(to: env)
            try FileManager.default.createDirectory(at: venv, withIntermediateDirectories: true)
            try Data(count: 46_200_000).write(to: venv.appending(path: "packages.bin"))
        }
        try await s.step("Press ⌘N (New Workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog(title, in: window)
            _ = try s.ui.button("Nothing to set up", in: window, inside: dialog)
        }
        let dialog = try s.ui.requireDialog(title, in: window)
        await cutPicture(setupQuestionId, of: window, to: dialog.convert(dialog.bounds, to: nil), s: s)
        try await s.step("Press Esc: no workspace is made") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.dialog(title, in: window) == nil, "the question closed", got: "open")
            try s.check(project.workspaces.isEmpty, "no workspace", got: "\(project.workspaces.count)")
        }
        try await s.prepare("bookmarks as it was") {
            try FileManager.default.removeItem(at: env)
            try FileManager.default.removeItem(at: venv)
            try kept.write(to: exclude, atomically: true, encoding: .utf8)
        }
    }

    private static func showNewWorkspaceForm(on machine: String, _ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        try await showHealth(site, s: s)
        try await s.step("Press ⇧⌘N (New Workspace with Options…)") {
            try s.user.press("N", .command, in: window)
        } expect: {
            _ = try select("Machine", in: s.ui.requireDialog(newWorkspaceTitle, in: window), s: s)
        }
        try await s.step("Type \(newWorkspaceName) as the branch name") {
            s.user.type(newWorkspaceName, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog(newWorkspaceTitle, in: window)
            let create = try s.ui.button("Create workspace", in: window, inside: dialog)
            try s.check(create.isEnabled, "Create workspace enabled", got: "disabled")
        }
        try await choose(machine, in: "Machine", window, s: s)
        try await choose("feature", in: "Branch type", window, s: s)
        try await s.step("Look at Create workspace", within: .seconds(30)) {
        } expect: {
            let dialog = try s.ui.requireDialog(newWorkspaceTitle, in: window)
            let create = try s.ui.button("Create workspace", in: window, inside: dialog)
            try s.check(create.isEnabled, "Create workspace enabled", got: "disabled")
        }
    }

    private static func choose(_ item: String, in name: String, _ window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click \(name)") {
            try s.user.press(try select(name, in: s.ui.requireDialog(newWorkspaceTitle, in: window), s: s))
        } expect: {
            _ = try s.ui.menuItem(item, in: window)
        }
        try await s.step("Click \(item)") {
            try s.user.press(try s.ui.menuItem(item, in: window))
        } expect: {
            let dialog = try s.ui.requireDialog(newWorkspaceTitle, in: window)
            let chosen = try select(name, in: dialog, s: s).accessibilityValue() as? String
            try ScenarioCheckFailure.requireEqual(chosen, item, name)
        }
    }

    private static func select(_ name: String, in dialog: NSView, s: ScenarioContext) throws -> NSView {
        let select = UIProbe.subtree(dialog).first {
            $0.accessibilityRole() == .popUpButton && $0.accessibilityLabel() == name && UIProbe.isOnScreen($0)
        }
        return try s.found(select, "the select \(name)")
    }

    // MARK: - The + menu

    private static func openNewTabMenu(_ site: Site, s: ScenarioContext) async throws {
        try await showHealth(site, s: s)
        try await s.step("Click + of the tab strip") {
            try s.user.press(try s.ui.tabStrip(in: site.window).newTab)
        } expect: {
            let headers = NewTabMachinesScenario.menuHeaders(in: site.window, s: s)
            let server = try serverName(s).uppercased()
            try s.check(
                headers.contains { $0.hasPrefix("THIS MAC") } && headers.contains { $0.hasPrefix(server) },
                "THIS MAC and \(server)",
                got: headers.joined(separator: " | ")
            )
        }
    }

    private static func newTabMenuFrame(_ site: Site, s: ScenarioContext) throws -> NSRect {
        let menu = try s.found(s.ui.views(in: site.window).first { $0 is PopupMenu }, "the + menu")
        return menu.convert(menu.bounds, to: nil)
    }

    private static func closeNewTabMenu(_ site: Site, s: ScenarioContext) async throws {
        try await s.step("Press Esc: the menu closes") {
            s.user.pressInFocus("\u{1b}", [], in: site.window)
        } expect: {
            let isOpen = s.ui.views(in: site.window).contains { $0 is PopupMenu }
            try s.check(!isOpen, "no menu", got: "open")
        }
    }

    // MARK: - Files

    private static func showFileMerge(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        let folder = try s.found(site.workspaces[.health], "the workspace of health-endpoint").path
        try await showHealth(site, s: s)
        try await s.prepare("health-endpoint has \(mergedFile), committed") {
            try s.disk.write(mergedText, to: mergedFile, in: folder)
            _ = try await s.disk.git(["add", mergedFile], in: folder)
            _ = try await s.disk.git(
                ["commit", "-q", "-m", "Keep the settings in one file", "--", mergedFile],
                in: folder
            )
            await site.project.refreshGit()
        }
        try await setFilesPanel(shown: true, site, s: s)
        try await s.step("Look at the Files tree", within: .seconds(30)) {
        } expect: {
            _ = try s.ui.treeRow(startingWith: "bookmarks/", in: window)
        }
        let closed = await ScenarioWait.until(within: .seconds(5)) {
            _ = try s.ui.treeRow(startingWith: mergedFile, in: window)
        }
        if closed != nil {
            try await s.step("Click bookmarks/ in the tree") {
                try s.user.press(try s.ui.treeRow(startingWith: "bookmarks/", in: window))
            } expect: {
                _ = try s.ui.treeRow(startingWith: mergedFile, in: window)
            }
        }
        try await s.step("Click \(mergedFile) in the tree") {
            try s.user.press(try s.ui.treeRow(startingWith: mergedFile, in: window))
        } expect: {
            let text = try s.ui.editorText(in: window).string
            try ScenarioCheckFailure.requireEqual(text, mergedText, "the editor's text")
        }
        try await pause(2)
        try await dismissLanguageServers(in: window, s: s)
        let theirs = mergedText.replacing("PAGE = 50", with: "PAGE = 100")
            .replacing("return min(asked, MAX_PAGE)", with: "return max(1, min(asked, MAX_PAGE))")
        try await s.pressReturnIntoEditor(in: window)
        try await s.step("Type in two places of \(mergedFileName); its claude rewrites the file before it is saved") {
            let editor = try s.ui.editorText(in: window)
            try type("debug", over: "info", in: editor, window, s: s)
            try type("25", over: "50", in: editor, window, s: s)
            try s.disk.write(theirs, to: mergedFile, in: folder)
        } expect: {
            _ = try s.ui.button("Show difference", in: window)
        }
        try await s.step("Click Show difference") {
            try s.user.press(try s.ui.button("Show difference", in: window))
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(mergedFileName)", in: window)
            _ = try s.ui.label("1 conflict left", in: window, inside: editor)
        }
    }

    private static func type(
        _ text: String,
        over piece: String,
        in editor: NSTextView,
        _ window: NSWindow,
        s: ScenarioContext
    ) throws {
        let found = (editor.string as NSString).range(of: piece)
        try s.check(found.location != NSNotFound, "“\(piece)” in the editor", got: "none")
        editor.setSelectedRange(found)
        s.user.type(text, in: window)
    }

    private static func takeAgentsVersion(_ site: Site, s: ScenarioContext) async throws {
        try await cancelDialog("Merge \(mergedFileName)", in: site.window, s: s)
        try await s.step("Look at the banner") {
        } expect: {
            _ = try s.ui.button("Take Claude's", in: site.window)
        }
        try await s.step("Click Take Claude's") {
            try s.user.press(try s.ui.button("Take Claude's", in: site.window))
        } expect: {
            let isAsked = (try? s.ui.button("Show difference", in: site.window)) != nil
            try s.check(!isAsked, "the banner gone", got: "still there")
        }
    }

    // MARK: - Move to

    private static func showMoveSheet(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        let place = site.server.place
        let server = try serverName(s)
        if !takes("notifications-history"), !takes("servers-machines") { try await finishServerSetup(s: s) }
        try await showHealth(site, s: s)
        try await s.prepare("bookmarks on \(server) has a setup of its own") {
            let shown = place.settings.snapshot()
            let isSaved = place.settings.saveWorkspaceSettings(
                setup: workspaceSetup,
                teardown: nil,
                copy: shown.copy,
                shown: shown
            )
            try s.check(isSaved, "the setup saved", got: "refused")
        }
        try await s.step("Right-click \(Agent.health.name)") {
            try s.user.rightClick(try s.ui.workspaceRow(Agent.health.name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Move to", in: window)
        }
        try await s.step("Click Move to") {
            try s.user.press(try s.ui.menuItem("Move to", in: window))
        } expect: {
            _ = try s.ui.menuItem(server, in: window)
        }
        try await s.step("Click \(server)", within: .seconds(60)) {
            try s.user.press(try s.ui.menuItem(server, in: window))
        } expect: {
            _ = try s.ui.accessibleButton("Move to \(server)", in: window)
        }
        try await pause(1)
    }

    private static func moveSheetFrame(_ site: Site, s: ScenarioContext) throws -> NSRect {
        let found = s.ui.views(in: site.window).first { $0.accessibilityIdentifier() == MachineCard.identifier }
        let card = try s.found(found, "the move sheet")
        return card.convert(card.bounds, to: nil)
    }

    private static func cancelMove(_ site: Site, s: ScenarioContext) async throws {
        try await s.step("Click Cancel") {
            try s.user.press(try s.ui.accessibleButton("Cancel", in: site.window))
        } expect: {
            try s.check(s.ui.accessibleButtons("Cancel", in: site.window).isEmpty, "the sheet gone", got: "open")
        }
    }

    // MARK: - Conflicts

    private static func showMergeConflict(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        let folder = try s.found(site.workspaces[.health], "the workspace of health-endpoint").path
        try await showHealth(site, s: s)
        try await s.prepare("health-endpoint's claude commits; main gets GET /version beside its GET /health") {
            if !(try await s.disk.git(["status", "--porcelain"], in: folder)).isEmpty {
                try await s.disk.commit(commitMessage, writing: [:], in: folder)
            }
            let app = try s.disk.read("bookmarks/app.py", in: projectFolder)
            let version =
                "        elif self.path == \"/version\":\n"
                + "            self.reply(200, {\"version\": \"1.4.0\"})\n"
                + "        else:\n            self.reply(404, {\"error\": \"not found\"})\n\n    def do_POST"
            let old = "        else:\n            self.reply(404, {\"error\": \"not found\"})\n\n    def do_POST"
            try s.disk.write(app.replacing(old, with: version), to: "bookmarks/app.py", in: projectFolder)
            _ = try await s.disk.git(
                ["commit", "-q", "-m", "Add GET /version", "--", "bookmarks/app.py"],
                in: projectFolder
            )
            await site.project.refreshGit()
        }
        try await openMerge(site, s: s)
        try await s.step("Click Squash and merge", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Squash and merge", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog(conflictTitle, in: window)
            _ = try s.ui.button("Resolve myself", in: window, inside: dialog)
        }
    }

    // MARK: - Settings

    private static func showAddConnection(_ site: Site, s: ScenarioContext) async throws {
        try await openSettings(at: "Connections", site, s: s)
        let settings = try s.ui.settingsWindow()
        if s.ui.accessibleButtons("Add connection", in: settings).isEmpty {
            try await ConnectionsSettingsScenario.chooseAdd("Add connection", s, settings: settings)
        } else {
            try await s.step("Click Add connection") {
                try s.user.press(try s.ui.accessibleButton("Add connection", in: settings))
            } expect: {
                _ = try s.ui.requireDialog("Add connection", in: settings)
            }
        }
        try await s.step("Paste the JSON of a server with ${TRACKER_KEY}") {
            try ConnectionsSettingsScenario.paste(trackerJSON, s, in: settings)
        } expect: {
            _ = try ConnectionsSettingsScenario.field("Value of TRACKER_KEY", s, in: settings)
        }
        try await s.step("Type the value of TRACKER_KEY") {
            try s.user.focus(
                try ConnectionsSettingsScenario.field("Value of TRACKER_KEY", s, in: settings).field
            )
            s.user.type("stand-in-value", in: settings)
        } expect: {
            try s.check(try s.ui.button("Add", in: settings).isEnabled, "Add enabled", got: "disabled")
        }
    }

    private static func showConnectedDevices(_ site: Site, s: ScenarioContext) async throws {
        try await s.prepare("A sample iPhone and iPad are connected") {
            let devices = try s.found(DevicesHarnessFixture.store(for: "settings-devices-connected"), "the devices")
            try s.found(s.app.delegate.screens, "the app's windows").settingsModel.devices = devices
        }
        try await openSettings(at: "Devices", site, s: s)
        try await s.step("Look at the devices") {
        } expect: {
            let settings = try s.ui.settingsWindow()
            for name in ["iPhone 17", "iPad Pro"] { _ = try s.ui.accessibleButton("Remove \(name)", in: settings) }
            _ = try s.ui.accessibleButton("Add device…", in: settings)
        }
    }
}
#endif
