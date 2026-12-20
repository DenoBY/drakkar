#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// A claude tab on a server's place keeps its terminal while another project of the window is in front.
///
/// After Connect a server, sundial has a place on it and shares a window with harbor. New claude tab of the server's
/// main row starts the agent there, and a click on harbor's project tab hides it at once, before it drew; harbor opens
/// a shell tab meanwhile. Back on sundial, the agent's terminal is in the window with what the agent printed, at the
/// pane's size, and answers what is typed. Its turn that ends while its tab is in front leaves no unseen ring on the
/// row of main on the server; one that ends while harbor is in front rings sundial's project tab, and the ring goes
/// when sundial is shown again.
enum ServerTabSwitchScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Tabs/TerminalPool.swift",
            "Sources/DrakkarRemote/Attach/AttachBroker.swift",
            "Sources/DrakkarRemote/Attach/AttachHelper.swift",
            "Sources/DrakkarState/App/AppStore+Unseen.swift",
        ),
        summary:
            "A claude tab on a Docker server's place, hidden right after New claude tab by a click on another "
            + "project's tab, where a shell tab opens: back on it, its terminal shows what the agent printed, at the "
            + "pane's size, and answers what is typed; its turn ending in front leaves no unseen ring on the row of "
            + "main on the server, one ending behind harbor rings sundial's project tab until sundial is shown",
        launches: 2,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        switch s.launch {
        case 1: try await ServerConnectScenario.connect(server, s: s)
        default: try await switchProjects(on: server, s: s)
        }
    }

    private static func switchProjects(on server: ScenarioServer, s: ScenarioContext) async throws {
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
        let harborRepo = try await s.prepare("harbor on this Mac") { try await s.disk.makeRepository("harbor") }
        let window = try await s.openProject(harborRepo)
        let sundialWindow = try await s.openProject(repo)
        try s.check(sundialWindow === window, "sundial opened in the window of harbor", got: sundialWindow.title)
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
        let harbor = try s.ui.project(at: harborRepo)
        try await s.step("Look at the sidebar", within: .seconds(30)) {
        } expect: {
            _ = try ServerPlaceScenario.mainRow(on: server.name, in: window)
        }
        let newAgent = "New \(AgentKind.defaultAgent.name) tab"
        try await s.step("Click main on \(server.name)") {
            try ServerPlaceScenario.clickMain(on: server.name, in: window, s: s)
        } expect: {
            _ = try s.ui.menuItem(newAgent, in: window)
        }
        try await s.step("Click \(newAgent), then the project tab harbor at once", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem(newAgent, in: window))
            try s.user.clickTracked(at: try ProjectSwitchFocusScenario.tabSpot("harbor", in: window, s: s), in: window)
        } expect: {
            let shown = (window.windowController as? ProjectWindowController)?.project
            try s.check(shown === harbor, "harbor shown in the window", got: window.title)
        }
        let place = try s.found(project.places.stores.first, "the place")
        let pane = try s.found(place.tabs.first?.orderedPanes.first, "the agent's pane on \(server.name)")
        try await s.step("Wait, harbor in front, for the agent to start on \(server.name)", within: .seconds(60)) {
        } expect: {
            try s.check(pane.serverSession != nil, "its session on \(server.name)", got: "none yet")
        }
        try await s.step("Choose File › New Shell Tab in harbor", within: .seconds(30)) {
            try s.user.choose("File", "New Shell Tab", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(harbor.openTabs.count, 1, "harbor's open tabs")
        }
        await s.shot("harbor", of: window)
        try await s.step("Click the project tab sundial in the title bar") {
            try s.user.clickTracked(at: try ProjectSwitchFocusScenario.tabSpot("sundial", in: window, s: s), in: window)
        } expect: {
            let shown = (window.windowController as? ProjectWindowController)?.project
            try s.check(shown === place, "sundial's place shown in the window", got: window.title)
            let terminal = try s.ui.terminal(of: pane)
            try s.check(terminal.window === window, "the agent's terminal in the window", got: "out of it")
            try s.check(!terminal.isHiddenOrHasHiddenAncestor, "the agent's terminal shown", got: "hidden")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(ServerScratchScenario.banner), "its banner", got: s.tail(screen))
        }
        await s.shot("back", of: window)
        try await s.step("Type “size” to it: it runs at the pane's size") {
            s.user.type("size\n", in: window)
        } expect: {
            let grid = try s.found(pane.terminalGrid, "the pane's grid")
            let screen = try s.ui.screen(of: pane)
            try s.check(
                screen.contains("size: \(grid.rows) \(grid.columns)"),
                "its size \(grid.rows) \(grid.columns)",
                got: s.tail(screen)
            )
        }
        try await s.step("Type “hello” to it") {
            s.user.type("hello\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("said: hello"), "its answer", got: s.tail(screen))
        }
        await s.shot("typed", of: window)
        try await seeTurnsEnd(on: server.name, place: place, harbor: harbor, in: window, s: s)
    }

    /// The agent on the server ends a turn with its tab in front, which the user sees at once, and one with harbor in
    /// front, which rings until sundial is shown again.
    private static func seeTurnsEnd(
        on server: String,
        place: ProjectStore,
        harbor: ProjectStore,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let project = place.tabStore
        let tab = try s.found(place.tabs.first, "the agent's tab on \(server)")
        let pane = try s.found(tab.agentPane, "the agent's pane on \(server)")
        try await s.prepare("The user looks at the window: a scenario's app never becomes active by itself") {
            AgentStatusScenario.look(at: place, s: s)
        }
        try await s.prepare("The agent on \(server) starts, takes a prompt and ends its turn, as its hooks would") {
            send(.sessionStart, from: pane, s: s)
            endTurn(of: pane, s: s)
        }
        try await s.step("Look at the row of main on \(server)") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(pane.displayStatus, AgentStatus.done, "the agent's status")
            try ScenarioCheckFailure.requireEqual(place.unseenEvent(of: tab), nil, "the unseen event of its tab")
            try requireMainDot(on: server, ringed: false, in: window, s: s)
            try AgentStatusScenario.requireRings(0, in: window, s: s)
        }
        await s.shot("done-in-front", of: window)
        try await s.step("Click the project tab harbor in the title bar") {
            try s.user.clickTracked(at: try ProjectSwitchFocusScenario.tabSpot("harbor", in: window, s: s), in: window)
        } expect: {
            let shown = (window.windowController as? ProjectWindowController)?.project
            try s.check(shown === harbor, "harbor shown in the window", got: window.title)
        }
        try await s.prepare("The agent on \(server) takes another prompt and ends its turn") {
            endTurn(of: pane, s: s)
        }
        try await s.step("Look at the project tabs") {
        } expect: {
            let unseen = place.unseenEvent(of: tab)
            try ScenarioCheckFailure.requireEqual(unseen, AgentStatus.done, "the unseen event of its tab")
            try ScenarioCheckFailure.requireEqual(project.stripUnseenEvent, AgentStatus.done, "sundial's tab's ring")
            try AgentStatusScenario.requireRings(1, in: window, s: s)
        }
        await s.shot("done-behind", of: window)
        try await s.step("Click the project tab sundial in the title bar") {
            try s.user.clickTracked(at: try ProjectSwitchFocusScenario.tabSpot("sundial", in: window, s: s), in: window)
        } expect: {
            let shown = (window.windowController as? ProjectWindowController)?.project
            try s.check(shown === place, "sundial's place shown in the window", got: window.title)
            try ScenarioCheckFailure.requireEqual(place.unseenEvent(of: tab), nil, "the unseen event of its tab")
            try requireMainDot(on: server, ringed: false, in: window, s: s)
            try AgentStatusScenario.requireRings(0, in: window, s: s)
        }
        await s.shot("seen", of: window)
    }

    /// Fails unless the dot of the row of main on `machine` is done, with or without the unseen ring.
    private static func requireMainDot(
        on machine: String,
        ringed: Bool,
        in window: NSWindow,
        s: ScenarioContext
    ) throws {
        let row = try ServerPlaceScenario.mainRow(on: machine, in: window)
        let dot = try s.found(
            UIProbe.subtree(row).compactMap { $0 as? StatusDotView }.first { !$0.isHiddenOrHasHiddenAncestor },
            "a status dot on the row of main on \(machine)"
        )
        try ScenarioCheckFailure.requireEqual(dot.style, DotStyle.done, "the dot of the row")
        try ScenarioCheckFailure.requireEqual(dot.showsUnseenRing, ringed, "the ring on the row")
    }

    /// Plays a prompt and the end of the turn of the agent in `pane`, as its hooks would.
    private static func endTurn(of pane: PaneModel, s: ScenarioContext) {
        send(.userPromptSubmit, from: pane, s: s)
        send(.stop, from: pane, s: s)
    }

    private static func send(_ name: ClaudeHookEvent.Name, from pane: PaneModel, s: ScenarioContext) {
        s.app.store.handle(ClaudeHookEvent(name: name, sessionID: pane.sessionID ?? "", agentID: pane.agentID))
    }
}
#endif
