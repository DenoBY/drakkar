#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// A claude tab in the main checkout of a server's place while the server does not answer.
///
/// sundial has a place on the server; New Claude tab of its main row starts the agent there, which answers what is
/// typed, and the pane's header shows the round trip to the server before its status. The server then refuses the
/// app's key and drops its connections: the pane keeps its last screen under the grey strip naming the server, its
/// header keeps the agent's status without a word of the link or the round trip, the row of main says it in its note
/// and the status bar does not. Reconnect once the server lets the key in again takes the strip away, the round trip
/// comes back, and the agent answers again. The next launch starts with the server not answering: the place's tab shows the same
/// strip until Reconnect, after which its agent answers.
enum ServerLinkScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Tabs/PaneView.swift",
            "Sources/DrakkarState/MachineScreens/MachineMarks.swift",
            "Sources/DrakkarState/MachineScreens/RoundTrip.swift",
            "Sources/DrakkarUI/Machines/RoundTrip.swift",
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar+Machines.swift",
            "Sources/DrakkarMachineLink/PlaceMarks.swift",
        ),
        summary:
            "A claude tab on the main checkout of a Docker server's place, its header showing the round trip to the "
            + "server, while the server does not answer: the pane shows the grey strip naming the server under its "
            + "last screen, the header no word of it and no round trip, the row of main says it; Reconnect takes the "
            + "strip away, the round trip comes back and the agent answers; a launch while the server does not answer "
            + "shows the strip on the place's tab until Reconnect; Remove machine without Stop and Delete, then "
            + "Connect a server… of the same server, keeps the tab, and its agent answers through the new link",
        launches: 3,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        switch s.launch {
        case 1: try await ServerConnectScenario.connect(server, s: s)
        case 2: try await dropTheLink(on: server, s: s)
        default: try await offlineAtLaunch(server, s: s)
        }
    }

    private static func dropTheLink(on server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        try await s.prepare("Claude Code on \(server.name) as on this Mac, signed in, answering what is typed") {
            let version = try s.found(
                try await store.serverPlaces.thisMacMoveAgent(.claude)?.version(),
                "this Mac's claude version"
            )
            _ = try await server.run(ServerScratchScenario.plantedClaude(version.description))
        }
        let folder = try await s.prepare("A checkout of sundial on \(server.name)") {
            try await server.run(
                "mkdir -p projects/sundial && cd projects/sundial && git init -q -b main"
                    + " && git -c user.name=Scenario -c user.email=scenario@drakkar.dev commit -q --allow-empty"
                    + " -m 'Start sundial' && pwd"
            )
        }
        let repo = try await s.prepare("sundial on this Mac") { try await s.disk.makeRepository("sundial") }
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
        try await s.step("Look at the sidebar", within: .seconds(30)) {
        } expect: {
            _ = try ServerPlaceScenario.mainRow(on: server.name, in: window)
        }
        let newAgent = "New \(AgentKind.claude.displayName) tab"
        try await s.step("Click main on \(server.name)") {
            try ServerPlaceScenario.clickMain(on: server.name, in: window, s: s)
        } expect: {
            _ = try s.ui.menuItem(newAgent, in: window)
        }
        try await s.step("Click \(newAgent)", within: .seconds(60)) {
            try s.user.press(try s.ui.menuItem(newAgent, in: window))
        } expect: {
            let place = try s.found(project.places.stores.first, "the place")
            try s.check(project.shownStore === place, "the place on \(server.name) shown", got: "this Mac's")
            let pane = try s.found(place.tabs.first?.orderedPanes.first, "the agent's pane on \(server.name)")
            try s.check(pane.serverSession != nil, "its session on \(server.name)", got: "none yet")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(ServerScratchScenario.banner), "its banner", got: s.tail(screen))
        }
        let place = try s.found(project.places.stores.first, "the place")
        let pane = try s.found(place.tabs.first?.orderedPanes.first, "the agent's pane")
        try await s.prepare("The agent tells it started and rests, as its hooks would") {
            store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: pane.sessionID ?? "", agentID: pane.agentID))
        }
        try await answers("hello", pane: pane, in: window, s: s)
        try await requireRoundTrip(to: server.name, in: window, s: s)
        await s.shot("round-trip", of: window)

        try await s.prepare("\(server.name) stops answering: its connections drop, the app's key is refused") {
            try await server.goOffline()
        }
        try await s.step("Wait for \(server.name) to go offline", within: .seconds(60)) {
        } expect: {
            try s.check(store.machines.reached[server.name] == nil, "\(server.name) not answering", got: "answering")
            try requireStrip("Detached: \(server.name) is offline since", in: window, s: s)
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("said: hello"), "the last screen under the strip", got: s.tail(screen))
            let note = texts(of: try ServerPlaceScenario.mainRow(on: server.name, in: window))
            try s.check(note.contains { $0.hasPrefix("was ") }, "the row of main saying was …", got: "\(note)")
            let bar = s.ui.views(in: window).compactMap { $0 as? StatusBarView }.flatMap(texts(of:))
            try s.check(!bar.contains { $0.contains("offline") }, "the status bar without the link", got: "\(bar)")
            let trips = try roundTrips(in: paneView(in: window, s: s)).map(\.stringValue)
            try s.check(trips.isEmpty, "the header without the round trip", got: "\(trips)")
            // The banner comes once the server's health is offline, which may be after the pane's strip.
            _ = try s.found(reconnectLink(in: window, s: s), "Reconnect in the sidebar")
        }
        await s.shot("offline", of: window)

        try await reconnect(server, in: window, s: s)
        try await requireRoundTrip(to: server.name, in: window, s: s)
        try await answers("again", pane: pane, in: window, s: s)
        await s.shot("back", of: window)
        try await removeAndConnectAgain(server, place: place, pane: pane, in: window, s: s)
        // The next launch finds the server not answering from the start.
        try await s.prepare("\(server.name) refuses the app's key again") {
            try await server.goOffline()
        }
        try await s.quitForNextLaunch(from: window, stoppingAgentOf: "sundial · \(server.name)")
    }

    /// The server does not answer from the start: the place's tab of the last launch shows the strip until Reconnect.
    private static func offlineAtLaunch(_ server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        var shown: ProjectStore?
        try await s.step("Look at the window", within: .seconds(30)) {
        } expect: {
            let project = try s.found(store.appWindows.projects.first, "sundial open again")
            let place = try s.found(project.places.stores.first, "the place on \(server.name)")
            try s.check(project.shownStore === place, "the place on \(server.name) shown", got: "this Mac's")
            shown = project
        }
        let project = try s.found(shown, "sundial")
        let window = try s.ui.projectWindow(of: project.project.root)
        try await s.step("Look at the place's tab", within: .seconds(60)) {
        } expect: {
            try s.check(store.machines.reached[server.name] == nil, "\(server.name) not answering", got: "answering")
            // Connecting first, then offline: either way the grey strip names the server.
            let strip = try paneTexts(in: window, s: s)
            try s.check(
                strip.contains { $0 == "Reconnecting to \(server.name)…" || $0.hasPrefix("Detached: \(server.name)") },
                "the strip naming \(server.name)",
                got: "\(strip)"
            )
            _ = try s.found(reconnectLink(in: window, s: s), "Reconnect in the sidebar")
        }
        await s.shot("offline-at-launch", of: window)
        try await reconnect(server, in: window, s: s)
        let place = try s.found(project.places.stores.first, "the place")
        let pane = try s.found(place.tabs.first?.orderedPanes.first, "the agent's pane")
        // Its session has no transcript, so the agent starts anew there rather than going on.
        try await s.step("Look at the agent's pane", within: .seconds(60)) {
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(ServerScratchScenario.banner), "its banner", got: s.tail(screen))
        }
        try await answers("after launch", pane: pane, in: window, s: s)
        await s.shot("back-after-launch", of: window)
    }

    /// Types `text` to the agent and waits for its answer, the pane free of any strip.
    private static func answers(_ text: String, pane: PaneModel, in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Type “\(text)” to the agent", within: .seconds(30)) {
            s.user.type("\(text)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("said: \(text)"), "its answer", got: s.tail(screen))
        }
    }

    /// Lets the app's key in again, clicks Reconnect of the sidebar's banner and waits for the server and the pane
    /// without its strip.
    ///
    /// The key comes back only once the app's own attempts stopped for the user's sign-in: an attempt still under
    /// way, or one a network change kicks, would connect without the click. The banner is drawn again as that stop
    /// reaches the sidebar, so the click waits for its Reconnect after.
    static func reconnect(_ server: ScenarioServer, in window: NSWindow, s: ScenarioContext) async throws {
        let store = s.app.store
        try await s.step("Wait for the app's attempts to wait for the user's sign-in", within: .seconds(60)) {
        } expect: {
            let marks = try s.found(s.app.delegate.hooks.machines, "the machines' labels")
            let retry = marks.machines.servers.first { $0.name == server.name }?.retry
            try s.check(
                retry?.reason == "Sign-in needed" && retry?.attempt == nil,
                "\(server.name) waiting for the user's sign-in",
                got: retry.map { "\($0.reason ?? "no reason"), attempt \(String(describing: $0.attempt))" } ?? "nothing"
            )
        }
        try await s.prepare("\(server.name) lets the app's key in again") {
            try await server.comeBack()
        }
        try await s.step("Look at the sidebar: Reconnect", within: .seconds(30)) {
        } expect: {
            _ = try s.found(reconnectLink(in: window, s: s), "Reconnect in the sidebar")
        }
        try await s.step("Click Reconnect", within: .seconds(60)) {
            try s.user.press(try s.found(reconnectLink(in: window, s: s), "Reconnect in the sidebar"))
        } expect: {
            try s.check(store.machines.reached[server.name] != nil, "\(server.name) answering", got: "not yet")
            let strip = try paneTexts(in: window, s: s).filter { $0.contains(server.name) }
            try s.check(strip.isEmpty, "the strip gone", got: "\(strip)")
            let note = texts(of: try ServerPlaceScenario.mainRow(on: server.name, in: window))
            try s.check(!note.contains { $0.hasPrefix("was ") }, "the row of main plain again", got: "\(note)")
        }
    }

    /// Remove machine… of Settings › Machines without Stop and Delete, then Connect a server… of the same server: the
    /// place's open tab goes on through the new link, and its agent answers what is typed.
    private static func removeAndConnectAgain(
        _ server: ScenarioServer,
        place: ProjectStore,
        pane: PaneModel,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let store = s.app.store
        let hostId = try s.found(store.machines.reached[server.name]?.hostId, "the host id of \(server.name)")
        var shown: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: window)
        } expect: {
            shown = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is SettingsWindowController },
                "the Settings window"
            )
        }
        let settings = try s.found(shown, "the Settings window")
        try await s.prepare("Settings has the keyboard") { store.appWindows.isSettingsInFront = true }
        try await s.step("Click Machines", within: .seconds(45)) {
            try s.user.press(try s.ui.accessibleButton("Machines", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton(server.name, in: settings)
            _ = try ServerPlaceScenario.machineRowMenu(server.name, in: settings, s: s)
        }
        try await s.step("Right-click \(server.name) in the list") {
            try s.user.showMenu(of: try ServerPlaceScenario.machineRowMenu(server.name, in: settings, s: s))
        } expect: {
            _ = try s.ui.accessibleButton("Remove machine…", in: settings)
        }
        try await s.step("Choose Remove machine…") {
            try s.user.press(try s.ui.accessibleButton("Remove machine…", in: settings))
        } expect: {
            try s.check(s.ui.showsText("Remove \(server.name)?", in: settings), "the Remove sheet", got: "not up")
            let boxes = try ServerPlaceScenario.boxes(in: settings, s: s).map(\.value)
            try s.check(boxes == ["off", "off"], "Stop and Delete, both off", got: "\(boxes)")
        }
        try await s.step("Click Remove", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Remove", in: settings))
        } expect: {
            let saved = try SavedMachines.read(in: s.root).servers
            try s.check(saved.isEmpty, "\(server.name) gone from the machine list", got: "\(saved.map(\.name))")
            let project = try s.found(store.appWindows.projects.first, "sundial")
            try s.check(project.places.stores.first === place, "the place's store kept", got: "another")
            try s.check(place.tabs.first?.orderedPanes.first === pane, "the agent's tab kept", got: "gone")
        }
        try await s.step("Click Connect a server…", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Connect a server…", in: settings))
        } expect: {
            try s.check(s.ui.showsText("SSH HOSTS", in: settings), "the hosts of the ssh config", got: "no list")
            let connect = try s.ui.accessibleButton("Connect", in: settings)
            try s.check(connect.isEnabled, "Connect enabled for the host picked", got: "disabled")
        }
        // The host key is known since the first launch: the setup comes up at once.
        try await s.step("Click Connect", within: .seconds(60)) {
            try s.user.press(try s.ui.accessibleButton("Connect", in: settings))
        } expect: {
            try s.check(
                s.ui.showsText("Set up server", in: settings),
                "the setup",
                got: s.ui.buttonSummary(in: settings)
            )
            let install = try s.found(s.ui.accessibleButtons("Install", in: settings).last, "Install")
            try s.check(install.isEnabled, "Install enabled", got: "disabled")
        }
        try await s.step("Click Install", within: .seconds(90)) {
            try s.user.press(try s.found(s.ui.accessibleButtons("Install", in: settings).last, "Install"))
        } expect: {
            // Drakkar there goes on as it was; the setup goes on past it, to Claude Code planted there.
            let reach = try s.found(store.machines.reached[server.name], "\(server.name) answering")
            try ScenarioCheckFailure.requireEqual(reach.hostId.rawValue, hostId.rawValue, "the host answering")
            let saved = try SavedMachines.read(in: s.root).servers
            try s.check(saved.map(\.name) == [server.name], "\(server.name) saved again", got: "\(saved.map(\.name))")
            try ScenarioCheckFailure.requireEqual(saved[0].hostId ?? "", hostId.rawValue, "the same host")
        }
        try await s.step("Press Esc") {
            s.user.postKey("\u{1b}", [], in: settings)
        } expect: {
            try s.check(!s.ui.showsText("Set up server", in: settings), "the setup closed", got: "still up")
        }
        try await s.step("Wait for the agent's pane on the new link", within: .seconds(60)) {
        } expect: {
            let client = try s.found(store.machines.link(of: server.name)?.client, "the new link's client")
            try s.check(pane.serverSession?.client === client, "the pane's session on it", got: "the old one")
        }
        try await s.step("Close Settings") {
            settings.performClose(nil)
        } expect: {
            try s.check(!settings.isVisible, "Settings closed", got: "still up")
        }
        try await answers("readded", pane: pane, in: window, s: s)
        await s.shot("readded", of: window)
    }

    /// The Reconnect link of the window, shown.
    static func reconnectLink(in window: NSWindow, s: ScenarioContext) -> ChromeButton? {
        s.ui.views(in: window).compactMap { $0 as? ChromeButton }
            .first { $0.title == "Reconnect" && !$0.isHiddenOrHasHiddenAncestor }
    }

    /// Waits for the pane's header to show the round trip to `machine` before its status, its tooltip naming it.
    private static func requireRoundTrip(to machine: String, in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Look at the pane's header: the round trip to \(machine)", within: .seconds(30)) {
        } expect: {
            let pane = try paneView(in: window, s: s)
            let trip = try s.found(roundTrips(in: pane).first, "a round trip in the header, such as 42 ms")
            try ScenarioCheckFailure.requireEqual(
                trip.toolTip,
                "Round trip to \(machine): \(trip.stringValue)",
                "its tooltip"
            )
            let status = try s.found(
                UIProbe.subtree(pane).first { $0 is StatusWordView && !$0.isHiddenOrHasHiddenAncestor },
                "the header's status"
            )
            let tripEnd = trip.convert(trip.bounds, to: nil).maxX
            let statusStart = status.convert(status.bounds, to: nil).minX
            try s.check(tripEnd <= statusStart, "the round trip before the status", got: "\(tripEnd) > \(statusStart)")
        }
    }

    /// The round trips shown under `view`: `42 ms`, `1.2 s`.
    static func roundTrips(in view: NSView) -> [NSTextField] {
        UIProbe.subtree(view).compactMap { $0 as? NSTextField }.filter { label in
            !label.isHiddenOrHasHiddenAncestor
                && label.stringValue.wholeMatch(of: /\d+ ms|\d+\.\d s/) != nil
        }
    }

    /// The pane shown in the window.
    static func paneView(in window: NSWindow, s: ScenarioContext) throws -> PaneView {
        let panes = s.ui.views(in: window).compactMap { $0 as? PaneView }.filter { !$0.isHiddenOrHasHiddenAncestor }
        return try s.found(panes.first, "the pane")
    }

    /// Checks the pane's strip starts with `title`, says the agent keeps running, and the header has no link word.
    private static func requireStrip(_ title: String, in window: NSWindow, s: ScenarioContext) throws {
        let shown = try paneTexts(in: window, s: s)
        try s.check(shown.contains { $0.hasPrefix(title) }, "the strip saying \(title)…", got: "\(shown)")
        try s.check(
            shown.contains("The agent keeps running there; the pane catches up when it's back."),
            "the strip saying the agent keeps running",
            got: "\(shown)"
        )
        // The strip says it: the header keeps the agent's status, without the link's word.
        let words = ["detached", "reconnecting", "updating"]
        try s.check(!shown.contains { words.contains($0) }, "the header without the link's word", got: "\(shown)")
    }

    /// The texts on screen in the pane of the window, its header and strips.
    static func paneTexts(in window: NSWindow, s: ScenarioContext) throws -> [String] {
        texts(of: try paneView(in: window, s: s))
    }

    static func texts(of view: NSView) -> [String] {
        UIProbe.subtree(view).compactMap { $0 as? NSTextField }
            .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.stringValue.isEmpty }.map(\.stringValue)
    }
}
#endif
