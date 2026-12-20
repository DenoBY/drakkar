#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// Workspace settings and Delete of a workspace on a server's place, which the window holds through its project's tab.
///
/// `docs/`, shared, keeps the same on both by itself: a file written on this Mac reaches the server, and an edit there,
/// which its `files.watch` sees, comes back. On this Mac's place, ▾ › Workspace settings… opens on This Mac with FILES
/// beside COMMANDS and the Machine select in the title: On every machine with `docs/`, Only on This Mac with
/// `.env.testing`; a right click on it › Send to <server> puts it on the server at once with a notice. Picking the
/// server in the select shows the server's
/// setup, and Done keeps an edit on the server, this Mac's setup as it was. The server's place
/// shown, ▾ › Shell makes a workspace there with the server's setup; ▾ › Workspace settings… shows the server's
/// setup, not this Mac's, and Done keeps an edit on the server; a right click › Delete workspace… asks, and Delete
/// workspace, with the setup's file ticked away, deletes it there: the host lists it no more and its folder is gone.
enum ServerPlaceDialogsScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Window/WindowCoordinator.swift",
            "Sources/DrakkarUI/Window/ProjectWindowController.swift",
            "Sources/DrakkarUI/Review/ReviewCoordinator.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsState+Commands.swift",
            "Sources/DrakkarState/App/Preferences+Places.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsMachines.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsMachines+Copies.swift",
            "Sources/DrakkarState/Files/FileSender.swift",
            "Sources/DrakkarState/Machines/SharedFilesRunner.swift",
            "Sources/DrakkarState/App/ProjectTrash.swift",
            "Sources/DrakkarUI/Welcome/ProjectRowMenu.swift",
        ),
        summary:
            "docs/, shared, goes from this Mac to the server by itself and an edit there comes back; on this Mac's "
            + "place, Workspace settings… opens on This Mac with FILES and COMMANDS, On every machine and Only on This "
            + "Mac; a right click on .env.testing › Send to the server puts it there with a notice; the Machine select "
            + "picks the Docker server: Done keeps an edit of the server's setup there, this Mac's as it was; on the project's place "
            + "on the server, ▾ › Shell makes a workspace with the server's setup; ▾ › "
            + "Workspace settings… opens on This Mac, Machine picks the server's setup and Done keeps an edit there; "
            + "Delete workspace… asks, and Delete workspace deletes it on the server: its host lists it no more, its "
            + "folder is gone; Move to Trash… on this Mac keeps sundial as a project on the server, and Delete on the "
            + "server… erases its folder there",
        launches: 2,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        switch s.launch {
        case 1: try await ServerConnectScenario.connect(server, s: s)
        default: try await dialogs(on: server, s: s)
        }
    }

    private static let serverSetup = "touch setup-ran"
    private static let macSetup = "touch mac-setup-ran"
    /// The server's setup once edited from this Mac's place through the Machine select.
    private static let switchedSetup = serverSetup + " && echo switched"
    /// A copied file only this Mac has.
    private static let envFile = ".env.testing"

    private static func dialogs(on server: ScenarioServer, s: ScenarioContext) async throws {
        let (project, window) = try await openPlace(on: server, s: s)
        let place = try s.found(project.places.stores.first, "the store of the place on \(server.name)")
        try await syncShared(on: server, project: project, place: place, s: s)
        try await switchMachine(to: server, project: project, place: place, in: window, s: s)
        try await showPlace(place, of: project, on: server, in: window, s: s)
        let name = try await makeWorkspace(on: server, place: place, in: window, s: s)
        try await editSettings(on: server, place: place, in: window, s: s)
        try await delete(name, on: server, place: place, in: window, s: s)
        try await trashBoth(on: server, project: project, in: window, s: s)
    }

    /// Move to Trash… on this Mac takes only this Mac's folder: sundial stays listed as a project on the server; Delete
    /// on <server>… then erases its folder there once Undo is over.
    private static func trashBoth(
        on server: ScenarioServer,
        project: ProjectStore,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let store = s.app.store
        let repo = project.project.root
        let there = try s.found(
            store.knownProjects.knownProject(at: repo)?.places.first?.path,
            "sundial's place on \(server.name)"
        )
        let path = there.path(percentEncoded: false)
        try await s.prepare("Undo lasts 3 s") { store.trashUndoWindow = .seconds(3) }
        try await s.step("Click + (Open a project)") {
            let plus = s.ui.views(in: window).compactMap { $0 as? ChromeButton }
                .first { $0.toolTip?.hasPrefix("Open a project") == true && UIProbe.isOnScreen($0) }
            try s.user.press(try s.found(plus, "the + button"))
        } expect: {
            _ = try pickerRow("sundial", in: window, s: s)
        }
        try await s.step("Right-click sundial in the menu") {
            try s.user.rightClick(try pickerRow("sundial", in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Move to Trash…", in: window)
        }
        try await s.step("Click Move to Trash…") {
            try s.user.press(try s.ui.menuItem("Move to Trash…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Move sundial to the Trash on this Mac?", in: window)
            try s.ui.requireDialogFits(dialog, in: window)
            try s.check(s.ui.labels("counting…", in: window).isEmpty, "the sizes counted", got: "still counting")
        }
        await s.shot("trash-on-this-mac", of: window)
        try await s.step("Click Move to Trash", within: .seconds(60)) {
            let dialog = try s.ui.requireDialog("Move sundial to the Trash on this Mac?", in: window)
            try s.user.press(try s.ui.button("Move to Trash", in: window, inside: dialog))
        } expect: {
            try s.check(store.projectTrash.trashedProjects.isEmpty, "the purge over", got: "it waits or runs")
            try s.check(!s.disk.exists(repo), "this Mac's folder gone", got: "still there")
            let row = try s.found(
                store.knownProjects.knownProject(at: there),
                "sundial listed at its place on \(server.name)"
            )
            try s.check(row.rootHost != nil && row.name == "sundial", "a project of the server", got: "\(row)")
            let left = try await server.run("test -d '\(path)' && echo there || echo gone")
            try s.check(left.contains("there"), "the place on \(server.name) kept", got: left)
        }
        var shown: NSWindow?
        try await s.step("Look for Welcome: sundial's window closed with it") {
        } expect: {
            shown = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is WelcomeWindowController },
                "the Welcome window"
            )
        }
        let welcome = try s.found(shown, "the Welcome window")
        try await s.step("Right-click sundial on Welcome") {
            let rows = s.ui.views(in: welcome).filter { $0 is ProjectRowView && UIProbe.isOnScreen($0) }
            let row = rows.first { row in
                UIProbe.subtree(row).contains { ($0 as? NSTextField)?.stringValue == "sundial" }
            }
            try s.user.rightClick(try s.found(row, "the row of sundial"))
        } expect: {
            _ = try s.ui.menuItem("Delete on \(server.name)…", in: welcome)
            try s.check(
                (try? s.ui.menuItem("Reveal in Finder", in: welcome)) == nil,
                "no Reveal in Finder",
                got: "it is there"
            )
        }
        try await s.step("Click Delete on \(server.name)…") {
            try s.user.press(try s.ui.menuItem("Delete on \(server.name)…", in: welcome))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete sundial on \(server.name)?", in: welcome)
            try s.ui.requireDialogFits(dialog, in: welcome)
            try s.check(s.ui.labels("counting…", in: welcome).isEmpty, "the size counted", got: "still counting")
        }
        await s.shot("delete-on-server", of: welcome)
        try await s.step("Click Delete", within: .seconds(60)) {
            let dialog = try s.ui.requireDialog("Delete sundial on \(server.name)?", in: welcome)
            try s.user.press(try s.ui.button("Delete", in: welcome, inside: dialog))
        } expect: {
            try s.check(store.knownProjects.knownProject(at: there) == nil, "sundial off the list", got: "listed")
            try s.check(store.projectTrash.trashedProjects.isEmpty, "the purge over", got: "it waits or runs")
            let left = try await server.run("test -d '\(path)' && echo there || echo gone")
            try s.check(left.contains("gone"), "the folder on \(server.name) erased", got: left)
        }
    }

    /// The row of `name` in the project menu under "+".
    private static func pickerRow(_ name: String, in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let rows = s.ui.views(in: window).filter {
            String(describing: type(of: $0)) == "PickerRowView" && UIProbe.isOnScreen($0)
        }
        return try s.found(
            rows.first { row in UIProbe.subtree(row).contains { ($0 as? NSTextField)?.stringValue == name } },
            "the row of \(name) in the project menu"
        )
    }

    /// Opens sundial with a place on the server, each machine with a setup of its own; this Mac's place stays shown.
    private static func openPlace(
        on server: ScenarioServer,
        s: ScenarioContext
    ) async throws -> (ProjectStore, NSWindow) {
        let store = s.app.store
        let folder = try await s.prepare("A checkout of sundial on \(server.name)") {
            try await server.run(
                "mkdir -p projects/sundial && cd projects/sundial && git init -q -b main"
                    + " && git -c user.name=Scenario -c user.email=scenario@drakkar.dev commit -q --allow-empty"
                    + " -m 'Start sundial' && pwd"
            )
        }
        let repo = try await s.prepare("sundial on this Mac, with \(envFile) git ignores") {
            let repo = try await s.disk.makeRepository("sundial")
            try await s.disk.commit("Ignore \(envFile)", writing: [".gitignore": envFile + "\n"], in: repo)
            try s.disk.write("APP_ENV=testing\n", to: envFile, in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        var hostId: HostID?
        try await s.step("Wait for \(server.name) to answer", within: .seconds(60)) {
        } expect: {
            hostId = try s.found(store.machines.reached[server.name], "\(server.name) answering").hostId
        }
        try await s.prepare("sundial has a place on \(server.name), as Add to leaves it") {
            let id = try s.found(hostId, "the host id of \(server.name)")
            let client = try s.found(store.machines.link(of: server.name)?.client, "the client of \(server.name)")
            _ = try await HostPlaces(client: client).open(store.knownProjects.projectId(ofProjectAt: repo), at: folder)
            let place = ProjectPlace(hostId: id, path: URL(filePath: folder, directoryHint: .isDirectory))
            store.knownProjects.addPlace(place, toProjectAt: repo)
        }
        let project = try s.ui.project(at: repo)
        try await s.step("Wait for the place on \(server.name) to be read", within: .seconds(30)) {
        } expect: {
            let place = try s.found(project.places.stores.first, "the store of the place on \(server.name)")
            try s.check(place.workspaceLayout != nil, "its repository read", got: "not yet")
            _ = try ServerPlaceScenario.mainRow(on: server.name, in: window)
        }
        let place = try s.found(project.places.stores.first, "the store of the place on \(server.name)")
        try await s.prepare("Each machine sets workspaces up with a command of its own and copies \(envFile)") {
            let there = place.settings.snapshot()
            place.settings.saveWorkspaceSettings(
                setup: serverSetup,
                teardown: nil,
                copy: there.copy + [envFile],
                shown: there
            )
            let here = project.settings.snapshot()
            project.settings.saveWorkspaceSettings(
                setup: macSetup,
                teardown: nil,
                copy: here.copy + [envFile],
                shown: here
            )
        }
        return (project, window)
    }

    /// `docs/` shared on both machines: a file written on this Mac reaches the server by itself, and an edit on the
    /// server, which its `files.watch` sees, comes back with no question.
    private static func syncShared(
        on server: ScenarioServer,
        project: ProjectStore,
        place: ProjectStore,
        s: ScenarioContext
    ) async throws {
        let note = "docs/note.md"
        try await s.prepare("Share docs/ on both machines, as Share with all machines and the replica leave it") {
            for store in [project, place] { store.settings.saveSharedCopyList(SharedCopyList(sync: ["docs"])) }
        }
        let there = place.project.root.appending(path: note).path(percentEncoded: false)
        try await s.step("Write \(note) on this Mac", within: .seconds(60)) {
            try s.disk.write("from this Mac\n", to: note, in: project.project.root)
        } expect: {
            let text = try await server.run("cat '\(there)' 2>/dev/null || echo gone")
            try ScenarioCheckFailure.requireEqual(text, "from this Mac", "\(note) on \(server.name)")
        }
        try await s.step("Edit \(note) on \(server.name)", within: .seconds(60)) {
            _ = try await server.run("printf 'from the server\\n' > '\(there)'")
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try? s.disk.read(note, in: project.project.root),
                "from the server\n",
                "\(note) on this Mac"
            )
        }
    }

    /// ▾ › Workspace settings… on this Mac's place opens on This Mac; Machine › the server shows the server's setup, and
    /// an edit there with Done is kept on the server, this Mac's setup as it was.
    private static func switchMachine(
        to server: ScenarioServer,
        project: ProjectStore,
        place: ProjectStore,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await clickMore(of: project, in: window, s: s)
        try await s.step("Click Workspace settings…") {
            try s.user.press(try s.ui.menuItem("Workspace settings…", in: window))
        } expect: {
            try WorkspaceSettingsScenario.requireSheet(
                "Its own on each machine. Only you see these settings, on this Mac.",
                in: window,
                s: s
            )
            let editor = try WorkspaceSettingsScenario.setupEditor(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(editor.string, macSetup, "the Setup field: this Mac's")
            _ = try s.ui.accessibleButton("Machine", in: window)
            for head in ["FILES", "COMMANDS", "On every machine", "Only on This Mac", "docs/", envFile] {
                try s.check(s.ui.showsText(head, in: window), "“\(head)” in the sheet", got: "none")
            }
        }
        await s.shot("settings-mac", of: window)
        try await sendEnvFile(to: server, place: place, in: window, s: s)
        try await s.step("Click Machine in the title") {
            try s.user.press(try s.ui.accessibleButton("Machine", in: window))
        } expect: {
            _ = try s.ui.accessibleButton(server.name, in: window)
        }
        await s.shot("settings-machines", of: window)
        try await s.step("Click \(server.name)") {
            try s.user.press(try s.ui.accessibleButton(server.name, in: window))
        } expect: {
            try WorkspaceSettingsScenario.requireSheet(
                "Its own on each machine. Only you see these settings, on \(server.name).",
                in: window,
                s: s
            )
            let editor = try WorkspaceSettingsScenario.setupEditor(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(editor.string, serverSetup, "the Setup field: \(server.name)'s")
        }
        await s.shot("settings-server", of: window)
        try await s.step("Click the Setup field") {
            try s.user.focus(try WorkspaceSettingsScenario.setupEditor(in: window, s: s))
        } expect: {
            let editor = try WorkspaceSettingsScenario.setupEditor(in: window, s: s)
            try s.check(window.firstResponder === editor, "the Setup field focused", got: s.ui.focus(in: window))
        }
        try await s.step("Type && echo switched") {
            s.user.type(" && echo switched", in: window)
        } expect: {
            let editor = try WorkspaceSettingsScenario.setupEditor(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(editor.string, switchedSetup, "the Setup field")
        }
        try await requireDone(keeping: switchedSetup, on: server, place: place, in: window, s: s)
    }

    /// A right click on `.env.testing` › Send to <server> puts it on the server at once: a notice from Workspace
    /// settings says so, and the server has the file.
    private static func sendEnvFile(
        to server: ScenarioServer,
        place: ProjectStore,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Right-click \(envFile)") {
            let area = s.ui.views(in: window).compactMap { $0 as? MenuClickView }.first { $0.label == envFile }
            try s.user.showMenu(of: try s.found(area, "the row of \(envFile)"))
        } expect: {
            for title in ["Send to \(server.name)", "Share with all machines"] {
                _ = try s.ui.menuItem(title, in: window)
            }
        }
        try await s.step("Click Send to \(server.name)", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Send to \(server.name)", in: window))
        } expect: {
            let path = place.project.root.appending(path: envFile).path(percentEncoded: false)
            let there = try await server.run("cat '\(path)' 2>/dev/null || echo gone")
            try ScenarioCheckFailure.requireEqual(there, "APP_ENV=testing", "\(envFile) on \(server.name)")
            let notice = try s.notice("Sent \(envFile) to \(server.name)", in: window)
            let texts = UIProbe.subtree(notice).compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(
                texts.contains { $0.contains("Workspace settings") && $0.hasSuffix("1 file") },
                "the notice from Workspace settings with 1 file",
                got: texts.joined(separator: " | ")
            )
        }
        await s.shot("settings-sent", of: window)
    }

    /// Done closes the card, the place's setup is `setup` there and on its host, and this Mac's is its own.
    private static func requireDone(
        keeping setup: String,
        on server: ScenarioServer,
        place: ProjectStore,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let client = try s.found(s.app.store.machines.link(of: server.name)?.client, "the client of \(server.name)")
        try await s.step("Click Done", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Workspace settings", in: window), "the sheet closed", got: "open")
            try ScenarioCheckFailure.requireEqual(place.settings.snapshot().setup, setup, "the place's setup")
            try ScenarioCheckFailure.requireEqual(
                place.tabStore.settings.snapshot().setup,
                macSetup,
                "this Mac's setup"
            )
            let kept = await HostProjectPreferences(client: client, delay: .zero).load() ?? []
            let root = PathKey.normalized(place.project.root)
            let entry = kept.first { PathKey.normalized($0.root) == root }
            try ScenarioCheckFailure.requireEqual(entry?.setupCommand, setup, "the setup kept on \(server.name)")
        }
    }

    /// Shows the server's place: a click on its main, then New shell tab.
    private static func showPlace(
        _ place: ProjectStore,
        of project: ProjectStore,
        on server: ScenarioServer,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Click main on \(server.name)") {
            try ServerPlaceScenario.clickMain(on: server.name, in: window, s: s)
        } expect: {
            _ = try s.ui.menuItem("New shell tab", in: window)
        }
        try await s.step("Click New shell tab", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("New shell tab", in: window))
        } expect: {
            try s.check(project.shownStore === place, "the tab shows the place on \(server.name)", got: "this Mac's")
            let shown = s.ui.views(in: window).compactMap { $0 as? ProjectView }.map(\.project)
            try s.check(shown.contains { $0 === place }, "the place's view on screen", got: "\(shown.count) others")
        }
    }

    /// ▾ › Shell on the place shown: a workspace there, set up with the server's setup.
    private static func makeWorkspace(
        on server: ScenarioServer,
        place: ProjectStore,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws -> String {
        try await clickMore(of: place, in: window, s: s)
        var made: WorkspaceModel?
        try await s.step("Click Shell", within: .seconds(60)) {
            try s.user.press(try s.ui.menuItem("Shell", in: window))
        } expect: {
            let mac = place.tabStore.workspaces.map(\.name)
            let texts = s.ui.accessibleElements(in: window).map(\.name).filter { !$0.isEmpty }.suffix(12)
            let workspace = try s.found(
                place.workspaces.first,
                "a workspace on \(server.name)",
                got: "none; this Mac's: \(mac); on screen: \(texts.joined(separator: " | "))"
            )
            try s.check(!place.isPreparing(workspace), "it set up", got: "still preparing")
            _ = try row(workspace.name, in: window)
            made = workspace
        }
        let workspace = try s.found(made, "the new workspace")
        try await s.step("Read the workspace on \(server.name)", within: .seconds(30)) {
        } expect: {
            let path = workspace.path.path(percentEncoded: false)
            let ran = try await server.run("test -e '\(path)/setup-ran' && echo ran || echo no")
            try ScenarioCheckFailure.requireEqual(ran, "ran", "the setup of \(server.name) run there")
        }
        await s.shot("workspace", of: window)
        return workspace.name
    }

    /// ▾ › Workspace settings… of the server's place opens on this Mac; the server, picked in Machine, shows its setup;
    /// an edit and Done keep it on the server, not on this Mac.
    private static func editSettings(
        on server: ScenarioServer,
        place: ProjectStore,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await clickMore(of: place, in: window, s: s)
        try await s.step("Click Workspace settings…") {
            try s.user.press(try s.ui.menuItem("Workspace settings…", in: window))
        } expect: {
            try WorkspaceSettingsScenario.requireSheet(
                "Its own on each machine. Only you see these settings, on this Mac.",
                in: window,
                s: s
            )
        }
        try await s.step("Click Machine in the title") {
            try s.user.press(try s.ui.accessibleButton("Machine", in: window))
        } expect: {
            _ = try s.ui.accessibleButton(server.name, in: window)
        }
        try await s.step("Click \(server.name)") {
            try s.user.press(try s.ui.accessibleButton(server.name, in: window))
        } expect: {
            try WorkspaceSettingsScenario.requireSheet(
                "Its own on each machine. Only you see these settings, on \(server.name).",
                in: window,
                s: s
            )
            let editor = try WorkspaceSettingsScenario.setupEditor(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(editor.string, switchedSetup, "the Setup field: \(server.name)'s")
        }
        await s.shot("settings", of: window)
        try await s.step("Click the Setup field") {
            try s.user.focus(try WorkspaceSettingsScenario.setupEditor(in: window, s: s))
        } expect: {
            let editor = try WorkspaceSettingsScenario.setupEditor(in: window, s: s)
            try s.check(window.firstResponder === editor, "the Setup field focused", got: s.ui.focus(in: window))
        }
        let edited = switchedSetup + " && echo there"
        try await s.step("Type && echo there") {
            s.user.type(" && echo there", in: window)
        } expect: {
            let editor = try WorkspaceSettingsScenario.setupEditor(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(editor.string, edited, "the Setup field")
        }
        try await requireDone(keeping: edited, on: server, place: place, in: window, s: s)
    }

    /// Right click › Delete workspace… asks; Delete workspace deletes the workspace on the server.
    private static func delete(
        _ name: String,
        on server: ScenarioServer,
        place: ProjectStore,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let workspace = try s.found(place.workspaces.first { $0.name == name }, "\(name) on \(server.name)")
        let path = workspace.path
        try await s.step("Right-click \(name)") {
            try s.user.rightClick(try row(name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: window)
        }
        try await s.step("Click Delete workspace…", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            _ = try s.ui.button("Delete workspace", in: window, inside: dialog)
            // The setup's file is uncommitted work there.
            _ = try s.ui.label("2 uncommitted files in \(name): \(envFile), setup-ran", in: window, inside: dialog)
        }
        await s.shot("delete", of: window)
        let client = try s.found(s.app.store.machines.link(of: server.name)?.client, "the client of \(server.name)")
        let layout = try s.found(place.workspaceLayout, "where \(server.name) keeps sundial's workspaces")
        try await s.step("Tick Delete this work too and click Delete workspace", within: .seconds(60)) {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            try s.user.press(try s.ui.checkbox("Delete this work too", in: window, inside: dialog))
            try s.user.press(try s.ui.button("Delete workspace", in: window, inside: dialog))
        } expect: {
            if let open = s.ui.dialog("Delete workspace", in: window) {
                let texts = UIProbe.subtree(open).compactMap { ($0 as? NSTextField)?.stringValue }
                throw ScenarioCheckFailure(expected: "the dialog closed", actual: texts.joined(separator: " | "))
            }
            let key = PathKey.normalized(path)
            try s.check(
                !place.workspaces.contains { PathKey.normalized($0.path) == key },
                "no \(name) on the place",
                got: "still listed"
            )
            let listed = try await HostWorktrees(client: client).list(of: place.project.root, layout: layout)
            let paths = listed.inventory.entries.map { PathKey.normalized($0.worktree.path) }
            try s.check(!paths.contains(key), "the host of \(server.name) listing no \(name)", got: "\(paths)")
            let folder = path.path(percentEncoded: false)
            let there = try await server.run("test -e '\(folder)' && echo there || echo gone")
            try ScenarioCheckFailure.requireEqual(there, "gone", "its folder on \(server.name)")
        }
        await s.shot("deleted", of: window)
    }

    /// Clicks the ▾ next to New workspace in the view of `place`, up to its menu.
    private static func clickMore(of place: ProjectStore, in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click ▾ next to New workspace") {
            let views = UIProbe.subtree(window.contentView ?? NSView()).compactMap { $0 as? ProjectView }
            let view = views.first { $0.project === place }
            let shown = try s.found(view, "the view of the place")
            let more = UIProbe.subtree(shown).compactMap { $0 as? ChromeButton }.first { button in
                button.toolTip == "Shell or options" && UIProbe.isOnScreen(button)
            }
            try s.user.press(try s.found(more, "the ▾ of New workspace on screen"))
        } expect: {
            _ = try s.ui.menuItem("Workspace settings…", in: window)
        }
    }

    /// The sidebar row on screen whose name reads `name`: every place's sidebar lists every place's rows.
    private static func row(_ name: String, in window: NSWindow) throws(ScenarioCheckFailure) -> WorkspaceRowView {
        let rows = UIProbe.subtree(window.contentView ?? NSView()).compactMap { $0 as? WorkspaceRowView }
        let row = rows.first { row in
            UIProbe.isOnScreen(row) && UIProbe.subtree(row).contains { ($0 as? NSTextField)?.stringValue == name }
        }
        guard let row else { throw ScenarioCheckFailure(expected: "a row of \(name) on screen", actual: "none") }
        return row
    }
}
#endif
