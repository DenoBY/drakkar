#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// A project with a place on a server in its one tab.
///
/// After Connect a server, Add to <server>… of the project's YOUR BRANCH row checks a clone there with Use a folder and
/// makes it the project's place; ⇧⌘N then opens on This Mac with a Machine row that picks the server. The sidebar lists
/// the server's main checkout with its machine label under this Mac's, a click on it shows its row menu over this Mac's
/// place, which Esc closes with nothing switched, and the menu's New shell tab shows the server's place and runs a
/// shell in a session there that the pane's surface attaches to. Quit ends that shell on the server, and the next
/// launch opens the place's tab again with a new shell there. The last launch opens Logs from Settings › Machines, a
/// tab of the place that follows the host's log, then removes the machine with Stop and Delete ticked.
///
/// One strip holds the tabs of both places, this Mac's first, the server's with `· dev-1` after its name: a click on a
/// tab shows its place, Files shown on one place's tab stays shown on the other's, and the next launch lines them up
/// the same once the place's tab is back, with the place on show at quit on show again. With sundial closed, Settings › Machines still lists its place, and Logs opens a window.
///
/// Remove from <server>… of the server's YOUR BRANCH row takes the place's folder to the server's Trash with a notice
/// whose Undo brings it back; with tabs open on the place the card refuses until they are closed.
enum ServerPlaceScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/Drakkar/ServerPlaceParts.swift",
            "Sources/DrakkarState/Machines/ServerPlaces.swift",
            "Sources/DrakkarState/Review/HostDeletes+Servers.swift",
            "Sources/DrakkarState/Project/Places/TabPlaces+MachineCache.swift",
            "Sources/DrakkarServices/Persistence/MachineCacheStore.swift",
            "Sources/DrakkarState/Agents/ServerAgents.swift",
            "Sources/DrakkarState/Agents/ServerAgents+Starts.swift",
            "Sources/DrakkarState/Agents/ServerAgents+StartedAgents.swift",
            "Sources/DrakkarState/Agents/ServerAgents+MacSettings.swift",
            "Sources/DrakkarState/Machines/ServerPlaceServices.swift",
            "Sources/DrakkarState/Machines/MachineStore+Homes.swift",
            "Sources/DrakkarState/Project/Places/ProjectStore+Places.swift",
            "Sources/DrakkarState/Project/Places/ProjectStore+PlaceStrip.swift",
            "Sources/DrakkarState/Project/Places/TabPlaces.swift",
            "Sources/DrakkarState/Project/Tabs/ProjectTabs+SavedLayout.swift",
            "Sources/DrakkarUI/Tabs/TabStripView.swift",
            "Sources/DrakkarState/Project/Tabs/PanePrograms+ServerTerminals.swift",
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar+Places.swift",
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar+Machines.swift",
            "Sources/DrakkarMachineLink/PlaceMarks.swift",
            "Sources/DrakkarMachineLink/PlaceSheets+NewWorkspace.swift",
            "Sources/DrakkarMachineLink/PlaceSheets.swift",
            "Sources/DrakkarUI/Machines/AddToMachineView.swift",
            "Sources/DrakkarState/MachineScreens/AddToMachineModel.swift",
            "Sources/DrakkarMachineLink/PlaceAdder.swift",
            "Sources/DrakkarState/MachineScreens/MachinePlaceChoices.swift",
            "Sources/DrakkarState/MachineScreens/NewWorkspaceMachines.swift",
            "Sources/DrakkarMachineLink/PlaceSheets+Remove.swift",
            "Sources/DrakkarState/Machines/PlaceRemovals.swift",
            "Sources/DrakkarUI/Machines/MachinePlaceMenu.swift",
            "Sources/DrakkarState/MachineScreens/RemoveFromMachineModel.swift",
            "Sources/DrakkarUI/Machines/RemoveFromMachineView.swift",
            "Sources/DrakkarMachineLink/ServerMachines+Actions.swift",
            "Sources/DrakkarState/Machines/HostLogPanes.swift",
            "Sources/DrakkarUI/Machines/HostLogWindowController.swift",
            "Sources/DrakkarModel/Log/",
            "Sources/DrakkarRemote/Install/HostCommands.swift",
            "Sources/DrakkarHostLinux/Sessions/SessionSupervisor.swift",
        ),
        summary:
            "A project with a place on a Docker server: Add to dev-1… of main's menu, Use a folder on dev-1 checks the "
            + "clone there is sundial and Use this folder makes the place; ⇧⌘N opens on This Mac and its Machine row "
            + "picks dev-1; its main checkout there lists under this Mac's with the "
            + "machine's label, a click shows its menu over this Mac's place, its tab in front, Esc closing it with "
            + "nothing switched, and New shell tab shows that place and runs a shell in a session on the server that "
            + "the pane attaches to; after a relaunch the tab comes back with a "
            + "new shell, the old one ended at quit; Logs of Settings › Machines opens a tab there that follows the "
            + "host's log, and Remove machine with Stop and Delete stops the host and deletes ~/.drakkar-host; Remove "
            + "from dev-1… of main's row there takes the folder to the server's Trash, Undo of its notice brings it "
            + "back, and with a tab open on the place the card refuses; one strip holds this Mac's tab and the "
            + "server's with · dev-1 after its name, a click on either shows its place, Files shown on one stays shown "
            + "on the other, and the next launch lines them "
            + "up the same with the server's place on show again; with sundial closed Settings › Machines still lists "
            + "its place there and Logs opens the host's log in a window of its own",
        launches: 4,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        switch s.launch {
        case 1: try await ServerConnectScenario.connect(server, s: s)
        case 2: try await showPlace(on: server, s: s)
        case 3: try await placeTabAgain(on: server, s: s)
        default: try await logsAndRemove(server, s: s)
        }
    }

    // MARK: - Second launch

    private static func showPlace(on server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        let repo = try await s.prepare("sundial on this Mac") { try await s.disk.makeRepository("sundial") }
        try await s.prepare("A clone of sundial on \(server.name), from this Mac's") {
            let bundle = repo.deletingLastPathComponent().appending(path: "sundial.bundle")
            try await s.disk.git(["bundle", "create", "-q", bundle.path(percentEncoded: false), "--all"], in: repo)
            let bytes = try Data(contentsOf: bundle).base64EncodedString()
            _ = try await server.run(
                "mkdir -p projects && echo '\(bytes)' | base64 -d > sundial.bundle"
                    + " && git clone -q -b main sundial.bundle projects/sundial"
            )
        }
        let window = try await s.openProject(repo)
        try await s.step("Wait for \(server.name) to answer", within: .seconds(60)) {
        } expect: {
            _ = try s.found(store.machines.reached[server.name], "\(server.name) answering")
        }
        let project = try s.ui.project(at: repo)
        try await addTo(server, project: project, in: window, s: s)
        var placeRow: WorkspaceRowView?
        try await s.step("Look at the sidebar", within: .seconds(30)) {
        } expect: {
            let place = try s.found(project.places.stores.first, "the store of the place on \(server.name)")
            try s.check(
                place.main.branch == "main",
                "main read on \(server.name)",
                got: "\(place.main.branch ?? "none")"
            )
            placeRow = try mainRow(on: server.name, in: window)
        }
        await s.shot("places", of: window)
        _ = try s.found(placeRow, "the row of main on \(server.name)")
        try await newWorkspaceMachines(server, in: window, s: s)
        try await removeAndUndo(on: server, project: project, in: window, s: s)

        try await s.step("Press ⌘T") {
            try s.user.press("t", .command, in: window)
        } expect: {
            _ = try s.ui.menuItem("Shell", in: window)
        }
        try await s.step("Click Shell", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Shell", in: window))
        } expect: {
            let tab = try s.found(project.openTabs.first, "a shell tab of this Mac")
            try s.check(project.openTabs.count == 1, "one tab of this Mac", got: "\(project.openTabs.count)")
            try requireStrip([tab], selected: 0, in: window, s: s)
        }

        let macTab = try s.found(project.openTabs.first, "this Mac's tab")
        try await s.step("Click main on \(server.name)") {
            try clickMain(on: server.name, in: window, s: s)
        } expect: {
            _ = try s.ui.menuItem("New shell tab", in: window)
            try requireThisMacShown(project, tab: macTab, in: window, s: s)
        }
        await s.shot("place-menu", of: window)
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            let menus = s.ui.views(in: window).count { $0 is PopupMenu }
            try s.check(menus == 0, "the menu closed", got: "\(menus) open")
            try requireThisMacShown(project, tab: macTab, in: window, s: s)
        }
        try await s.step("Click main on \(server.name) again") {
            try clickMain(on: server.name, in: window, s: s)
        } expect: {
            _ = try s.ui.menuItem("New shell tab", in: window)
            try requireThisMacShown(project, tab: macTab, in: window, s: s)
        }

        try await s.step("Click New shell tab", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("New shell tab", in: window))
        } expect: {
            let place = try s.found(project.places.stores.first, "the store of the place")
            try s.check(project.shownStore === place, "the tab shows the place on \(server.name)", got: "this Mac's")
            let pane = try s.found(place.tabs.first?.orderedPanes.first, "a pane in the place's tab")
            try s.check(pane.serverSession != nil, "a session on \(server.name)", got: "none yet")
            let command = pane.command?.command ?? ""
            try s.check(command.contains("drakkar-remote"), "the surface attaching to it", got: command)
            try s.check(pane.exit == nil, "the pane running", got: "\(String(describing: pane.exit))")
        }
        await s.shot("server-shell", of: window)
        try await oneStrip(project: project, in: window, s: s)
        try await s.quitForNextLaunch(from: window)
    }

    /// Add to <server>… of YOUR BRANCH's menu: Use a folder on <server> checks the clone there is sundial, and Use this
    /// folder makes it the project's place there.
    private static func addTo(
        _ server: ScenarioServer,
        project: ProjectStore,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let item = "Add to \(server.name)…"
        let title = "Add sundial to \(server.name)"
        let way = "Use a folder on \(server.name)"
        try await s.step("Right-click main") {
            let row = s.ui.views(in: window).compactMap { $0 as? WorkspaceRowView }.first {
                $0.accessibilityIdentifier() == WorkspacesSidebar.mainRowIdentifier
            }
            try s.user.rightClick(try s.found(row, "the YOUR BRANCH row"))
        } expect: {
            try s.check(try s.ui.menuItem(item, in: window).isAccessibilityEnabled(), "\(item) on", got: "off")
        }
        try await s.step("Click \(item)", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem(item, in: window))
        } expect: {
            try s.check(s.ui.showsText(title, in: window), "the card \(title)", got: "not up")
            _ = try s.ui.accessibleButton(way, in: window)
            try s.ui.requireMachineCardFits(in: window)
        }
        await s.shot("add-to", of: window)
        try await s.step("Click \(way)", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton(way, in: window))
        } expect: {
            try s.check(
                s.ui.showsText(startingWith: "✓ sundial: shares the first commit", in: window),
                "the clone on \(server.name) checked to be sundial",
                got: s.ui.texts(after: "Folder", count: 3, in: window).joined(separator: " | ")
            )
            let use = try s.ui.accessibleButton("Use this folder", in: window)
            try s.check(use.isEnabled, "Use this folder on", got: "off")
        }
        try await s.step("Click Use this folder", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Use this folder", in: window))
        } expect: {
            try s.check(s.ui.showsText("sundial is on \(server.name)", in: window), "the place made", got: "not yet")
            _ = try s.found(project.places.stores.first, "the place of sundial on \(server.name)")
            _ = try s.ui.accessibleButton("Done", in: window)
        }
        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText(title, in: window), "the card closed", got: "still up")
        }
    }

    /// ⇧⌘N on a project on two machines: its Machine row opens on This Mac, whose place the window shows, and picks
    /// the server from its menu; Cancel makes nothing.
    private static func newWorkspaceMachines(
        _ server: ScenarioServer,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let form = NewWorkspaceLinksScenario.form
        try await s.step("Press ⇧⌘N (New Workspace with Options…)") {
            try s.user.press("N", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog(form, in: window)
            try ScenarioCheckFailure.requireEqual(
                try machineSelect(in: dialog, s: s).accessibilityValue() as? String,
                "This Mac",
                "the machine the form opens on"
            )
        }
        try await s.step("Click Machine") {
            let dialog = try s.ui.requireDialog(form, in: window)
            try s.user.press(try machineSelect(in: dialog, s: s))
        } expect: {
            _ = try s.ui.menuItem("This Mac", in: window)
            _ = try s.ui.menuItem(server.name, in: window)
        }
        await s.shot("new-workspace-machines", of: window)
        try await s.step("Click \(server.name)") {
            try s.user.press(try s.ui.menuItem(server.name, in: window))
        } expect: {
            let dialog = try s.ui.requireDialog(form, in: window)
            try ScenarioCheckFailure.requireEqual(
                try machineSelect(in: dialog, s: s).accessibilityValue() as? String,
                server.name,
                "the machine chosen"
            )
            _ = try s.ui.label("Setup, teardown, copy: \(server.name)", in: window, inside: dialog)
            let texts = UIProbe.subtree(dialog).compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(
                texts.contains { $0.hasPrefix("~/projects/sundial/.worktrees/") && !$0.contains("//") },
                "the folder on \(server.name) as ~/projects/sundial/.worktrees/…",
                got: texts.joined(separator: ", ")
            )
        }
        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog(form, in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(form, in: window) == nil, "the form closed", got: "still up")
        }
    }

    /// The Machine select of the New workspace form.
    private static func machineSelect(in dialog: NSView, s: ScenarioContext) throws(ScenarioCheckFailure) -> NSView {
        let selects = UIProbe.subtree(dialog).filter { $0.accessibilityRole() == .popUpButton }
        return try s.found(
            selects.first { $0.accessibilityLabel() == "Machine" && !$0.isHiddenOrHasHiddenAncestor },
            "the Machine select",
            got: "selects: \(selects.compactMap { $0.accessibilityLabel() }.joined(separator: ", "))"
        )
    }

    /// This Mac's tab and the server's in one strip: a click on either shows its place with it in front.
    private static func oneStrip(project: ProjectStore, in window: NSWindow, s: ScenarioContext) async throws {
        let place = try s.found(project.places.stores.first, "the store of the place")
        let macTab = try s.found(project.openTabs.first, "this Mac's tab")
        let placeTab = try s.found(place.openTabs.first, "the place's tab")
        try await s.step("Look at the tab strip") {
        } expect: {
            try requireStrip([macTab, placeTab], selected: 1, in: window, s: s)
        }
        await s.shot("one-strip", of: window)
        try await s.step("Click this Mac's tab") {
            try s.user.press(try s.ui.tabStrip(in: window).tabs[0])
        } expect: {
            try s.check(project.shownStore === project, "the tab shows this Mac's place", got: "the server's")
            try s.check(project.activeTab === macTab, "this Mac's tab in front", got: "another")
            try requireStrip([macTab, placeTab], selected: 0, in: window, s: s)
        }
        await s.shot("one-strip-mac", of: window)
        try await s.step("Click the tab on the server") {
            try s.user.press(try s.ui.tabStrip(in: window).tabs[1])
        } expect: {
            try s.check(project.shownStore === place, "the tab shows the server's place", got: "this Mac's")
            try s.check(place.activeTab === placeTab, "the server's tab in front", got: "another")
            try requireStrip([macTab, placeTab], selected: 1, in: window, s: s)
        }
        try await s.step("Press ⇧⌘E") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            try requireFilesShown(in: window, s: s)
        }
        // The Files panel belongs to the project's tab: this Mac's place shows it too, with its own tree.
        try await s.step("Click this Mac's tab with Files shown") {
            try s.user.press(try s.ui.tabStrip(in: window).tabs[0])
        } expect: {
            try s.check(project.shownStore === project, "the tab shows this Mac's place", got: "the server's")
            try requireStrip([macTab, placeTab], selected: 0, in: window, s: s)
            try requireFilesShown(in: window, s: s)
        }
        await s.shot("one-strip-files", of: window)
        try await s.step("Click the tab on the server again") {
            try s.user.press(try s.ui.tabStrip(in: window).tabs[1])
        } expect: {
            try s.check(project.shownStore === place, "the tab shows the server's place", got: "this Mac's")
            try requireStrip([macTab, placeTab], selected: 1, in: window, s: s)
            try requireFilesShown(in: window, s: s)
        }
    }

    /// Checks that the Files panel is on screen in `window` with its icon lit.
    private static func requireFilesShown(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) {
        let project = try s.found(s.app.store.appWindows.projects.first, "the project")
        try s.check(project.shownStore.viewState.isFilesPanelShown, "the Files panel shown", got: "hidden")
        try s.check(
            s.ui.views(in: window).contains { $0 is FilesSidebarView },
            "the Files tree on screen",
            got: s.ui.summary(of: window)
        )
        let button = try s.ui.railButton("Files", in: window)
        try s.check(button.isAccessibilitySelected(), "the Files icon lit", got: "not lit")
    }

    /// Checks that the strip on screen in `window` shows `tabs` in that order, each with its title, the one at
    /// `selected` selected.
    private static func requireStrip(
        _ tabs: [TabModel],
        selected: Int,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        let project = try s.found(s.app.store.appWindows.projects.first, "the project")
        let strip = project.strip.tabs
        try ScenarioCheckFailure.requireEqual(
            strip.map(\.tab.id),
            tabs.map(\.id),
            "the strip's order: this Mac's tab first"
        )
        let shown = try s.ui.tabStrip(in: window).tabs
        // A tab open on the server carries its machine after its name.
        let machines = s.app.store.machines
        try ScenarioCheckFailure.requireEqual(
            shown.map { $0.accessibilityLabel() ?? "" },
            strip.map { entry in
                let title = entry.store.tabState.title(of: entry.tab)
                guard entry.store.isServerPlace, let name = machines.serverName(of: entry.store.place.hostId) else {
                    return title
                }
                return "\(title) · \(name)"
            },
            "the tabs on screen"
        )
        let lit = shown.indices.filter { shown[$0].isAccessibilitySelected() }
        try ScenarioCheckFailure.requireEqual(lit, [selected], "the selected tab")
    }

    // MARK: - Third launch

    private static func placeTabAgain(on server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        try await s.step("Wait for the place's tab on \(server.name) to come back", within: .seconds(60)) {
        } expect: {
            let project = try s.found(store.appWindows.projects.first, "sundial open again")
            let place = try s.found(project.places.stores.first, "the store of the place on \(server.name)")
            let pane = try s.found(place.tabs.first?.orderedPanes.first, "the place's tab")
            try s.check(pane.serverSession != nil, "a new shell on \(server.name)", got: "none yet")
            let command = pane.command?.command ?? ""
            try s.check(command.contains("drakkar-remote"), "the surface attaching to it", got: command)
        }
        var sessions: [TerminalSessionInfo] = []
        try await s.step("List the sessions on \(server.name)", within: .seconds(30)) {
            let client = try s.found(store.machines.link(of: server.name)?.client, "the client of \(server.name)")
            sessions = try await client.call(.terminalList, Empty())
        } expect: {
            // The shell of the last launch ended at its quit: only the new one runs.
            try s.check(sessions.count == 1, "one session, the new shell", got: "\(sessions.count)")
        }
        let project = try s.found(store.appWindows.projects.first, "sundial")
        let window = try s.ui.projectWindow(of: project.project.root)
        try await s.step("Look at the tab strip") {
        } expect: {
            let macTab = try s.found(project.openTabs.first, "this Mac's tab back")
            let place = try s.found(project.places.stores.first, "the place")
            let placeTab = try s.found(place.openTabs.first, "the place's tab back")
            // The place on show at the last quit is on show again, its tab the selected one.
            try s.check(project.shownStore === place, "the server's place on show again", got: "this Mac's")
            try requireStrip([macTab, placeTab], selected: 1, in: window, s: s)
        }
        await s.shot("place-tab-again", of: window)
        try await s.quitForNextLaunch(from: window)
    }

    // MARK: - Fourth launch

    /// Logs of Settings › Machines opens a tab on the server that follows the host's log; Remove machine with Stop and
    /// Delete stops the host with its shell and deletes its folder there.
    private static func logsAndRemove(_ server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        var place: ProjectStore?
        try await s.step("Wait for sundial's place on \(server.name)", within: .seconds(60)) {
        } expect: {
            let project = try s.found(store.appWindows.projects.first, "sundial open again")
            let found = try s.found(project.places.stores.first, "the store of the place on \(server.name)")
            place = found
            try s.check(store.machines.reached[server.name] != nil, "\(server.name) answering", got: "not yet")
            // The tab of the last launch comes back once the place read the server: Logs adds one to it.
            try s.check(!found.tabs.isEmpty, "the place's tab of the last launch back", got: "no tab yet")
        }
        let window = try s.ui.projectWindow(of: try s.found(store.appWindows.projects.first, "sundial").project.root)
        try await removeRefusedForTabs(on: server, in: window, s: s)
        try await closeOtherTabs(in: window, s: s)
        let tabsBefore = place?.tabs.count ?? 0
        var shown: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: window)
        } expect: {
            let found = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is SettingsWindowController },
                "the Settings window"
            )
            // Its pages are SwiftUI's, laid out after the window shows.
            _ = try s.ui.accessibleButton("Machines", in: found)
            shown = found
        }
        let settings = try s.found(shown, "the Settings window")
        try await s.step("Click Machines", within: .seconds(45)) {
            try s.user.press(try s.ui.accessibleButton("Machines", in: settings))
        } expect: {
            let row = try s.ui.accessibleButton(server.name, in: settings)
            try ScenarioCheckFailure.requireEqual(row.value, "setup not finished", "\(server.name)'s status")
            _ = try s.ui.accessibleButton("Logs", in: settings)
        }
        await s.shot("machines-links", of: settings)

        try await s.step("Click Logs", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Logs", in: settings))
        } expect: {
            let place = try s.found(place, "the place")
            try s.check(place.tabs.count == tabsBefore + 1, "a tab of its own", got: "\(place.tabs.count) tabs")
            let pane = try s.found(place.tabs.last?.orderedPanes.first, "the Logs tab's pane")
            try s.check(pane.serverSession != nil, "a session on \(server.name)", got: "none yet")
            // The session's own process names its program too: only the program's line starts with it.
            let tail = try await server.run("ps -o args | grep -cE '^ *[^ ]*/drakkar-host log --follow' || true")
            try s.check(tail == "1", "the host's log --follow there", got: tail)
            let tab = try s.found(place.tabs.last, "the Logs tab")
            try ScenarioCheckFailure.requireEqual(
                place.tabState.title(of: tab),
                HostLogPanes.title(of: server.name),
                "the Logs tab's name"
            )
        }
        await s.shot("logs-tab", of: window)
        try await logsWithoutProject(server, settings: settings, s: s)

        try await s.step("Right-click \(server.name) in the list") {
            try s.user.showMenu(of: try ServerPlaceScenario.machineRowMenu(server.name, in: settings, s: s))
        } expect: {
            _ = try s.ui.accessibleButton("Remove machine…", in: settings)
        }
        try await s.step("Choose Remove machine…") {
            try s.user.press(try s.ui.accessibleButton("Remove machine…", in: settings))
        } expect: {
            try s.check(s.ui.showsText("Remove \(server.name)?", in: settings), "the Remove sheet", got: "not up")
            let boxes = try boxes(in: settings, s: s).map(\.value)
            try s.check(boxes == ["off", "off"], "Stop and Delete, both off", got: "\(boxes)")
            try s.ui.requireMachineCardFits(in: settings)
        }
        try await s.step("Tick Stop Drakkar, then Delete its files") {
            try s.user.press(try box(stopTitle, in: settings, s: s))
            try s.user.press(try box(deleteTitle, in: settings, s: s))
        } expect: {
            let boxes = try boxes(in: settings, s: s).map(\.value)
            try s.check(boxes == ["on", "on"], "both ticked", got: "\(boxes)")
        }
        await s.shot("remove-sheet", of: settings)

        // The stop is over in a moment: the card is looked at whenever its row shows, and held to its form once it
        // showed in two looks running, past the turn the card takes to follow.
        var stopping = (looks: 0, cut: String?.none)
        try await s.step("Click Remove", within: .seconds(60)) {
            try s.user.press(try s.ui.accessibleButton("Remove", in: settings))
        } expect: {
            if s.ui.showsText("Stopping Drakkar on the server…", in: settings) {
                do {
                    try s.ui.requireMachineCardFits(in: settings)
                    stopping.looks = 0
                } catch {
                    stopping.looks += 1
                    if stopping.looks >= 2 { stopping.cut = ScenarioOutput.describe(error) }
                }
            }
            let saved = try SavedMachines.read(in: s.root).servers
            try s.check(saved.isEmpty, "\(server.name) gone from the machine list", got: "\(saved.map(\.name))")
            let folder = try await server.run("test -e ~/.drakkar-host && echo there || echo gone")
            try ScenarioCheckFailure.requireEqual(folder, "gone", "~/.drakkar-host on \(server.name)")
            let left = try await server.run("ps -o args | grep -cE '[d]rakkar-host|[t]ail -F' || true")
            try ScenarioCheckFailure.requireEqual(left, "0", "nothing of the host running there")
            let logs = NSApp.windows.filter { $0.isVisible && $0.windowController is HostLogWindowController }
            try s.check(logs.isEmpty, "the log's window closed", got: "\(logs.count) open")
            try s.check(
                s.app.store.serverPlaces.hostLogs.pane(of: server.name) == nil,
                "no log's pane",
                got: "still there"
            )
        }
        try await s.step("Look back at the card while drakkar-host stopped") {
        } expect: {
            try s.check(
                stopping.cut == nil,
                "the card as tall as its form with the stop's row",
                got: stopping.cut ?? ""
            )
        }
        await s.shot("removed", of: settings)
    }

    /// Close other tabs of this Mac's tab closes the server's tab of the strip too.
    private static func closeOtherTabs(in window: NSWindow, s: ScenarioContext) async throws {
        let project = try s.found(s.app.store.appWindows.projects.first, "sundial")
        let macTab = try s.found(project.openTabs.first, "this Mac's tab")
        try await s.step("Right-click this Mac's tab") {
            try s.user.rightClick(try s.ui.tabStrip(in: window).tabs[0])
        } expect: {
            _ = try s.ui.menuItem("Close other tabs", in: window)
        }
        // The server's shell waits at its prompt there: the helper that shows it on this Mac is no program, so
        // nothing asks.
        try await s.step("Click Close other tabs", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Close other tabs", in: window))
        } expect: {
            let place = try s.found(project.places.stores.first, "the place")
            let dialog = project.dialog ?? place.dialog
            try s.check(dialog == nil, "no question", got: "\(String(describing: dialog))")
            try s.check(place.openTabs.isEmpty, "the server's tab closed", got: "\(place.openTabs.count) open")
            try requireStrip([macTab], selected: 0, in: window, s: s)
        }
    }

    /// With sundial closed, Settings › Machines still lists its place there, and Logs opens the host's log in a window
    /// of its own, which Logs again brings forward.
    private static func logsWithoutProject(
        _ server: ScenarioServer,
        settings: NSWindow,
        s: ScenarioContext
    ) async throws {
        let store = s.app.store
        try await s.prepare("Close sundial") {
            store.appWindows.closeProject(try s.found(store.appWindows.projects.first, "sundial"))
        }
        try await s.step("Look at \(server.name)'s projects", within: .seconds(30)) {
        } expect: {
            try s.check(
                store.appWindows.projects.isEmpty,
                "sundial closed",
                got: "\(store.appWindows.projects.count) open"
            )
            try s.check(s.ui.showsText("sundial", in: settings), "sundial listed though not open", got: "not there")
            _ = try s.ui.accessibleButton("Remove…", in: settings)
        }
        await s.shot("machines-closed-project", of: settings)
        var shown: NSWindow?
        try await s.step("Click Logs", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Logs", in: settings))
        } expect: {
            let window = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is HostLogWindowController },
                "the log's window"
            )
            try ScenarioCheckFailure.requireEqual(window.title, HostLogPanes.title(of: server.name), "its title")
            let pane = try s.found(store.serverPlaces.hostLogs.pane(of: server.name), "the log's pane")
            try s.check(pane.serverSession != nil, "a session on \(server.name)", got: "none yet")
            // The tab of the closed project ended its log --follow: one follows the log now.
            let tail = try await server.run("ps -o args | grep -cE '^ *[^ ]*/drakkar-host log --follow' || true")
            try s.check(tail == "1", "one log --follow there", got: tail)
            shown = window
        }
        await s.shot("log-window", of: try s.found(shown, "the log's window"))
        try await s.step("Click Logs again") {
            try s.user.press(try s.ui.accessibleButton("Logs", in: settings))
        } expect: {
            let windows = NSApp.windows.filter { $0.isVisible && $0.windowController is HostLogWindowController }
            try s.check(windows.count == 1, "the same window", got: "\(windows.count) windows")
        }
    }

    // MARK: - Remove from

    /// Remove from <server>… of main's row there: the folder goes to the server's Trash, Undo of the notice brings it
    /// back.
    private static func removeAndUndo(
        on server: ScenarioServer,
        project: ProjectStore,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await openRemove(on: server, in: window, s: s)
        try await s.step("Click Remove", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Remove", in: window))
        } expect: {
            try s.check(project.places.stores.isEmpty, "the place gone from the tab", got: "still there")
            let folder = try await server.run("test -e projects/sundial && echo there || echo gone")
            try ScenarioCheckFailure.requireEqual(folder, "gone", "projects/sundial on \(server.name)")
            _ = try s.ui.button(
                "Undo",
                in: window,
                inside: try s.notice("sundial removed from \(server.name)", in: window)
            )
        }
        try await s.step("Click Undo", within: .seconds(45)) {
            let notice = try s.notice("sundial removed from \(server.name)", in: window)
            try s.user.press(try s.ui.button("Undo", in: window, inside: notice))
        } expect: {
            let folder = try await server.run("test -e projects/sundial && echo there || echo gone")
            try ScenarioCheckFailure.requireEqual(folder, "there", "projects/sundial back on \(server.name)")
            let place = try s.found(project.places.stores.first, "the place back in the tab")
            try s.check(place.main.branch == "main", "its main read again", got: place.main.branch ?? "none")
            _ = try mainRow(on: server.name, in: window)
        }
    }

    /// Remove from <server>… with the place's tab open: the card says to close it, Remove stays grey, Cancel leaves.
    private static func removeRefusedForTabs(
        on server: ScenarioServer,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await openRemove(on: server, in: window, s: s)
        try await s.step("Look at the card") {
        } expect: {
            let refusal = "Close the tabs of sundial on \(server.name) first."
            try s.check(s.ui.showsText(refusal, in: window), "the tabs to close first", got: "not there")
            let remove = try s.ui.accessibleButton("Remove", in: window)
            try s.check(!remove.isEnabled, "Remove grey", got: "enabled")
        }
        await s.shot("remove-refused", of: window)
        try await s.step("Click Cancel") {
            try s.user.press(try s.ui.accessibleButton("Cancel", in: window))
        } expect: {
            try s.check(
                !s.ui.showsText("Remove sundial from \(server.name)?", in: window),
                "the card closed",
                got: "still up"
            )
        }
    }

    /// Right-clicks main's row on `server` and picks Remove from <server>…: the card comes up.
    private static func openRemove(on server: ScenarioServer, in window: NSWindow, s: ScenarioContext) async throws {
        let title = "Remove from \(server.name)…"
        try await s.step("Right-click main on \(server.name)") {
            try s.user.rightClick(try mainRow(on: server.name, in: window))
        } expect: {
            _ = try s.ui.menuItem(title, in: window)
            // The folder is on the server: Finder has nothing to show.
            try s.check(
                (try? s.ui.menuItem("Reveal in Finder", in: window)) == nil,
                "no Reveal in Finder",
                got: "there"
            )
        }
        await s.shot("place-menu", of: window)
        try await s.step("Click \(title)", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem(title, in: window))
        } expect: {
            try s.check(s.ui.showsText("Remove sundial from \(server.name)?", in: window), "the card", got: "not up")
        }
    }

    /// The area of the right click over the row of the server named `name` in Settings › Machines.
    static func machineRowMenu(_ name: String, in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure)
        -> FlowRowMenuView
    {
        let areas = s.ui.views(in: window).compactMap { $0 as? FlowRowMenuView }
        return try s.found(areas.first { $0.label == "Menu for \(name)" }, "the row of \(name)")
    }

    static let stopTitle = "Stop Drakkar on the server"
    static let deleteTitle = "Delete Drakkar's files on the server"

    /// The boxes of the Remove sheet, Stop's and Delete's.
    static func boxes(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure)
        -> [AccessibleElement]
    {
        [try box(stopTitle, in: window, s: s), try box(deleteTitle, in: window, s: s)]
    }

    /// The box of the Remove sheet named `title`: a check box that reads its line.
    static func box(_ title: String, in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure)
        -> AccessibleElement
    {
        let boxes = s.ui.accessibleElements(in: window).filter { $0.role == .checkBox }
        return try s.found(boxes.first { $0.reads(title) }, "the box of \(title)", got: "\(boxes.map(\.name))")
    }

    /// Clicks the row of main on `machine` in the sidebar on screen.
    static func clickMain(on machine: String, in window: NSWindow, s: ScenarioContext) throws {
        let row = try mainRow(on: machine, in: window)
        try s.user.click(at: row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil), in: window)
    }

    /// Checks that the tab shows this Mac's place as it was: `tab` in front and YOUR BRANCH's row of this Mac lit.
    private static func requireThisMacShown(
        _ project: ProjectStore,
        tab: TabModel,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        try s.check(project.shownStore === project, "the tab showing this Mac's place", got: "the server's")
        try s.check(project.activeTab === tab, "this Mac's tab in front", got: "another")
        let mainRow = s.ui.views(in: window).compactMap { $0 as? WorkspaceRowView }.first { row in
            row.accessibilityIdentifier() == WorkspacesSidebar.mainRowIdentifier && UIProbe.isOnScreen(row)
        }
        let row = try s.found(mainRow, "this Mac's main row on screen")
        try s.check(row.isAccessibilitySelected(), "this Mac's main row lit", got: "not lit")
    }

    /// The YOUR BRANCH row of main on the machine named `machine`: its name and its label.
    static func mainRow(on machine: String, in window: NSWindow) throws(ScenarioCheckFailure)
        -> WorkspaceRowView
    {
        let rows = UIProbe.subtree(window.contentView ?? NSView()).compactMap { $0 as? WorkspaceRowView }
        let row = rows.first { row in
            let views = UIProbe.subtree(row)
            let texts = views.compactMap { ($0 as? NSTextField)?.stringValue }
            let labels = views.compactMap { $0 as? MachineLabelView }.filter { !$0.isHidden }.map(\.name)
            return UIProbe.isOnScreen(row) && texts.contains("main") && labels.contains(machine)
        }
        guard let row else {
            throw ScenarioCheckFailure(expected: "a row of main labelled \(machine)", actual: "none on screen")
        }
        return row
    }
}
#endif
