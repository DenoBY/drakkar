#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// A workspace of this Mac moved to a server where the project has its place.
///
/// The workspace with an uncommitted file and a shell tab opens Move to › dev-1 from its row menu; the sheet lists
/// what goes along, Move to dev-1 runs the steps, and the workspace is then the server's: its folder there holds the
/// file, the folder on this Mac is gone, and its shell tab opened again in a session on the server.
enum ServerMoveScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarMachineLink/PlaceSheets+Move.swift",
            "Sources/DrakkarMachineLink/WorkspaceMoveRunner.swift",
            "Sources/DrakkarMachineLink/MoveSheetRelay.swift",
            "Sources/DrakkarState/Machines/ProjectStore+WorkspaceMove.swift",
            "Sources/DrakkarState/MachineScreens/MoveWorkspaceModel.swift",
            "Sources/DrakkarState/MachineScreens/MoveSheet.swift",
            "Sources/DrakkarUI/Machines/MoveSheetView.swift",
            "Sources/DrakkarProtocol/Move/WorkspaceMove.swift",
        ),
        summary:
            "A workspace of this Mac with an uncommitted file and a shell tab moves to a Docker server from its row "
            + "menu, Move to › dev-1: the sheet lists what goes, the move runs its steps, and the workspace is the "
            + "server's — its folder there holds the file, the one on this Mac is gone, its shell tab opens again there",
        launches: 2,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        switch s.launch {
        case 1: try await ServerConnectScenario.connect(server, s: s)
        default: try await move(to: server, s: s)
        }
    }

    private static let note = "moves along\n"

    private static func move(to server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        let repo = try await s.prepare("sundial on this Mac") { try await s.disk.makeRepository("sundial") }
        let folder = try await s.prepare("The same sundial on \(server.name), cloned from this Mac's") {
            let bundle = repo.deletingLastPathComponent().appending(path: "sundial.bundle")
            try await s.disk.git(["bundle", "create", "-q", bundle.path(percentEncoded: false), "--all"], in: repo)
            let bytes = try Data(contentsOf: bundle).base64EncodedString()
            return try await server.run(
                "mkdir -p projects && echo '\(bytes)' | base64 -d > sundial.bundle"
                    + " && git clone -q -b main sundial.bundle projects/sundial && cd projects/sundial && pwd"
            )
        }
        let window = try await s.openProject(repo)
        var hostId: HostID?
        try await s.step("Wait for \(server.name) to answer", within: .seconds(60)) {
        } expect: {
            hostId = try s.found(store.machines.reached[server.name], "\(server.name) answering").hostId
        }
        try await s.prepare("sundial has a place on \(server.name), as Add to leaves it") {
            let id = try s.found(hostId, "the host id of \(server.name)")
            store.knownProjects.addPlace(
                ProjectPlace(hostId: id, path: URL(filePath: folder, directoryHint: .isDirectory)),
                toProjectAt: repo
            )
        }
        let project = try s.ui.project(at: repo)
        try await s.step("Wait for the place on \(server.name) to be read", within: .seconds(30)) {
        } expect: {
            let place = try s.found(project.places.stores.first, "the store of the place on \(server.name)")
            try s.check(place.workspaceLayout != nil, "its repository read", got: "not yet")
        }
        try await s.prepare("\(server.name) sets workspaces up with a command of its own") {
            let place = try s.found(project.places.stores.first, "the store of the place on \(server.name)")
            let shown = place.settings.snapshot()
            place.settings.saveWorkspaceSettings(
                setup: "touch setup-ran",
                teardown: nil,
                copy: shown.copy,
                shown: shown
            )
        }
        try await s.prepare("A workspace of this Mac with a shell tab") {
            await project.creations.newWorkspace(NewWorkspaceRequest(branchName: "notes", agent: .shell))
        }
        // The project's first workspace asks about its setup first.
        let question = "Set up workspaces for sundial?"
        var made: WorkspaceModel?
        try await s.step("Look at the question") {
        } expect: {
            _ = try s.ui.requireDialog(question, in: window)
        }
        try await s.step("Click Nothing to set up", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Nothing to set up", in: window, inside: dialog))
        } expect: {
            let workspace = try s.found(project.workspaces.first, "the new workspace")
            try s.check(!project.isPreparing(workspace), "it set up", got: "still preparing")
            let row = try s.ui.workspaceRow(workspace.name, in: window)
            try s.check(UIProbe.isOnScreen(row), "the \(workspace.name) row laid out", got: "not yet")
            made = workspace
        }
        let workspace = try s.found(made, "the new workspace")
        try await s.prepare("An uncommitted file in it") {
            try Data(note.utf8).write(to: workspace.path.appending(path: "notes.txt"))
        }
        let name = workspace.name
        // The window counts the file and lays the row out again: a click before that hits a row going away.
        try await s.step("Look at \(name)") {
        } expect: {
            try s.check(
                workspace.uncommittedCount == 1,
                "1 uncommitted file",
                got: workspace.uncommittedCount.map { "\($0)" } ?? "none counted"
            )
            let row = try s.ui.workspaceRow(name, in: window)
            try s.check(UIProbe.isOnScreen(row), "the \(name) row laid out", got: "not yet")
        }

        try await s.step("Right-click \(name)") {
            try s.user.rightClick(try s.ui.workspaceRow(name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Move to", in: window)
        }
        try await s.step("Click Move to") {
            try s.user.press(try s.ui.menuItem("Move to", in: window))
        } expect: {
            _ = try s.ui.menuItem(server.name, in: window)
        }
        try await s.step("Click \(server.name)", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem(server.name, in: window))
        } expect: {
            _ = try s.ui.accessibleButton("Move to \(server.name)", in: window)
            _ = try s.ui.accessibleButton("Cancel", in: window)
        }
        await s.shot("move-sheet", of: window)

        try await s.step("Click Move to \(server.name)", within: .seconds(120)) {
            try s.user.press(try s.ui.accessibleButton("Move to \(server.name)", in: window))
        } expect: {
            // Done with nothing more to say: the sheet goes, a notice tells the move; a failure keeps Retry.
            let texts = s.ui.accessibleElements(in: window).map(\.name).joined(separator: " | ")
            try s.check(s.ui.accessibleButtons("Retry", in: window).isEmpty, "no failure", got: texts)
            try s.check(s.ui.accessibleButtons("Cancel", in: window).isEmpty, "the sheet gone", got: texts)
            _ = try s.notice("\(name) moved to \(server.name)", saying: "Setup ran: touch setup-ran.", in: window)
        }
        await s.shot("moved", of: window)

        let place = try s.found(project.places.stores.first, "the store of the place on \(server.name)")
        var moved: WorkspaceModel?
        try await s.step("Look at both machines", within: .seconds(30)) {
        } expect: {
            moved = try s.found(place.workspaces.first { $0.name == name }, "\(name) listed on \(server.name)")
            try s.check(!s.disk.exists(workspace.path), "the folder on this Mac gone", got: "still there")
            let tab = try s.found(place.tabs.first { $0.workspacePath == moved?.path }, "its tab on \(server.name)")
            let pane = try s.found(tab.orderedPanes.first, "the tab's pane")
            try s.check(pane.serverSession != nil, "a shell in a session on \(server.name)", got: "none yet")
            // The setup after the move starts no agent of its own: the workspace keeps the tabs it had.
            let tabs = place.tabs.filter { $0.workspacePath == moved?.path }
            try s.check(tabs.count == 1, "one tab, its shell", got: "\(tabs.count)")
        }
        try await s.step("Read the file on \(server.name)", within: .seconds(30)) {
        } expect: {
            let path = try s.found(moved?.path, "the workspace on \(server.name)").path(percentEncoded: false)
            let text = try await server.run("cat '\(path)/notes.txt'")
            try ScenarioCheckFailure.requireEqual(text, "moves along", "the uncommitted file there")
            let ran = try await server.run("test -e '\(path)/setup-ran' && echo ran || echo no")
            try ScenarioCheckFailure.requireEqual(ran, "ran", "the setup of \(server.name) run there")
        }
        try await s.step("Click Show on the notice") {
            let notice = try s.notice("\(name) moved to \(server.name)", in: window)
            try s.user.press(try s.ui.button("Show", in: window, inside: notice))
        } expect: {
            try s.check(project.shownStore === place, "the tab shows \(server.name)'s place", got: "this Mac's")
            let active = try s.found(place.activeTab, "a tab shown on \(server.name)")
            let shown = active.workspacePath.lastPathComponent
            try s.check(active.workspacePath == moved?.path, "the moved workspace's tab", got: shown)
        }
        await s.shot("after-move", of: window)
    }
}
#endif
