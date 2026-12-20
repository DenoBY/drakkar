#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// The "+" menu of a project on this Mac and a server: a section per machine.
///
/// After Connect a server, sundial has a place on it on the branch `staging`. With a shell tab of this Mac in front,
/// "+" of the strip shows THIS MAC with `main` over Claude 1 and Shell 2, then the server with `staging` over Claude 3
/// and Shell 4, and no IN YOUR BRANCH; Shell under the server shows its place and runs a shell in a session there.
enum NewTabMachinesScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Tabs/NewTabMenu.swift",
            "Sources/DrakkarUI/Tabs/TabStripView.swift",
        ),
        summary:
            "The \"+\" menu of a project on this Mac and a Docker server: THIS MAC with main over Claude 1 and Shell "
            + "2, then the server with staging over Claude 3 and Shell 4, no IN YOUR BRANCH; Shell under the server "
            + "opens a tab on its place with a shell in a session there",
        launches: 2,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        switch s.launch {
        case 1: try await ServerConnectScenario.connect(server, s: s)
        default: try await openFromMenu(on: server, s: s)
        }
    }

    private static func openFromMenu(on server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        let folder = try await s.prepare("A checkout of sundial on \(server.name), on staging") {
            try await server.run(
                "mkdir -p projects/sundial && cd projects/sundial && git init -q -b staging"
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
            let place = try s.found(project.places.stores.first, "the store of the place on \(server.name)")
            try s.check(place.main.branch == "staging", "staging read on \(server.name)", got: place.mainName)
        }
        try await s.step("Choose File › New Shell Tab", within: .seconds(30)) {
            try s.user.choose("File", "New Shell Tab", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, 1, "this Mac's open tabs")
        }
        try await s.step("Click + of the tab strip") {
            try s.user.press(try s.ui.tabStrip(in: window).newTab)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                menuHeaders(in: window, s: s),
                ["THIS MAC main", "\(server.name.uppercased()) staging"],
                "the menu's sections"
            )
            let items = s.ui.menuItems(in: window)
            try ScenarioCheckFailure.requireEqual(
                items.map { $0.accessibilityLabel() ?? "" },
                ["Claude", "Shell", "Claude", "Shell"],
                "the menu's rows"
            )
            try ScenarioCheckFailure.requireEqual(
                items.map { UIProbe.subtree($0).compactMap { ($0 as? NSTextField)?.stringValue }.last ?? "" },
                ["1", "2", "3", "4"],
                "the rows' digits"
            )
        }
        await s.shot("menu", of: window)
        try await s.step("Click Shell under \(server.name.uppercased())", within: .seconds(30)) {
            let shell = try s.found(s.ui.menuItems(in: window).last, "Shell under \(server.name)")
            try s.user.press(shell)
        } expect: {
            let place = try s.found(project.places.stores.first, "the store of the place")
            try s.check(project.shownStore === place, "the tab shows the place on \(server.name)", got: "this Mac's")
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, 1, "this Mac's open tabs")
            let tab = try s.found(place.tabs.first, "a tab on \(server.name)")
            try s.check(tab.workspacePath == place.main.path, "the tab in main on \(server.name)", got: "another copy")
            let pane = try s.found(tab.orderedPanes.first, "a pane in the place's tab")
            try ScenarioCheckFailure.requireEqual(pane.kind, AgentKind.shell, "the pane's kind")
            try s.check(pane.serverSession != nil, "a session on \(server.name)", got: "none yet")
        }
        await s.shot("server-shell", of: window)
    }

    /// The sections of the open "+" menu top to bottom: each header's caps and its branch.
    private static func menuHeaders(in window: NSWindow, s: ScenarioContext) -> [String] {
        s.ui.views(in: window).compactMap { $0 as? PopupMenu }.flatMap(UIProbe.subtree)
            .filter { String(describing: type(of: $0)) == "MenuHeaderView" && !$0.isHiddenOrHasHiddenAncestor }
            .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
            .map { header in
                UIProbe.subtree(header).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " ")
            }
    }
}
#endif
