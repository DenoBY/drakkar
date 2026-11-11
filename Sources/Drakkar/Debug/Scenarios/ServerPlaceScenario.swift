import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// A project with a place on a server in its one tab: after Connect a server, the project gets a checkout on the
/// server, as Add to leaves it; the sidebar lists the server's main checkout with its machine label under this Mac's,
/// a click on it shows the server's place with its branch button `main · dev-1`, and its New shell tab runs a shell in
/// a session there that the pane's surface attaches to.
enum ServerPlaceScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/Drakkar/ServerPlaces.swift",
            "Sources/DrakkarState/Machines/AppStore+PlaceStores.swift",
            "Sources/DrakkarState/Machines/ProjectStore+MachineCache.swift",
            "Sources/DrakkarServices/Persistence/MachineCacheStore.swift",
            "Sources/DrakkarState/Agents/AppStore+ServerAgents.swift",
            "Sources/DrakkarState/Machines/ServerPlaceServices.swift",
            "Sources/DrakkarState/Project/ProjectStore+Places.swift",
            "Sources/DrakkarState/Project/ProjectStore+ServerTerminals.swift",
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar+Places.swift",
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar+Machines.swift",
            "Sources/DrakkarMachineLink/PlaceMarks.swift",
            "Sources/DrakkarMachineLink/PlaceSheets+NewWorkspace.swift",
        ),
        summary:
            "A project with a place on a Docker server: its main checkout there lists under this Mac's with the "
            + "machine's label, a click shows that place with the branch button main · dev-1, and New shell tab runs "
            + "a shell in a session on the server that the pane attaches to",
        launches: 2,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        if s.launch == 1 {
            try await ServerConnectScenario.connect(server, s: s)
        } else {
            try await showPlace(on: server, s: s)
        }
    }

    // MARK: - Second launch

    private static func showPlace(on server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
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
            let reach = try s.found(store.machines.reached[server.name], "\(server.name) answering")
            hostId = reach.hostId
        }
        try await s.prepare("sundial has a place on \(server.name), as Add to leaves it") {
            let id = try s.found(hostId, "the host id of \(server.name)")
            let place = ProjectPlace(hostId: id, path: URL(filePath: folder, directoryHint: .isDirectory))
            store.addPlace(place, toProjectAt: repo)
        }
        let project = try s.ui.project(at: repo)
        var placeRow: WorkspaceRowView?
        try await s.step("Look at the sidebar", within: .seconds(30)) {
        } expect: {
            let place = try s.found(project.placeStores.first, "the store of the place on \(server.name)")
            try s.check(
                place.main.branch == "main",
                "main read on \(server.name)",
                got: "\(place.main.branch ?? "none")"
            )
            placeRow = try mainRow(on: server.name, in: window)
        }
        await s.shot("places", of: window)

        try await s.step("Click main on \(server.name)") {
            let row = try s.found(placeRow, "the row of main on \(server.name)")
            let center = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
            try s.user.click(at: center, in: window)
        } expect: {
            let place = try s.found(project.placeStores.first, "the store of the place")
            try s.check(project.shownStore === place, "the tab shows the place on \(server.name)", got: "this Mac's")
            _ = try s.ui.menuItem("New shell tab", in: window)
        }
        await s.shot("place-shown", of: window)

        try await s.step("Click New shell tab", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("New shell tab", in: window))
        } expect: {
            let place = try s.found(project.placeStores.first, "the store of the place")
            let pane = try s.found(place.tabs.first?.orderedPanes.first, "a pane in the place's tab")
            try s.check(pane.serverSession != nil, "a session on \(server.name)", got: "none yet")
            let command = pane.command?.command ?? ""
            try s.check(command.contains("drakkar-remote"), "the surface attaching to it", got: command)
            try s.check(pane.exit == nil, "the pane running", got: "\(String(describing: pane.exit))")
        }
        await s.shot("server-shell", of: window)
    }

    /// The YOUR BRANCH row of main on the machine named `machine`: its name and its label.
    private static func mainRow(on machine: String, in window: NSWindow) throws(ScenarioCheckFailure)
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
