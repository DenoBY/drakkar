#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// Update project ⌥⌘T on a project's place on a server, whose host runs the fetch and the update.
///
/// With a commit of its own and one of a teammate on origin, Update project opens over the place with the branch, its
/// upstream and the counts read there, Update enabled; Cancel leaves it. Without a commit of its own, ⌥⌘T updates at
/// once with no window: the notice says Updated main: 1 commit, and the server's branch is at origin's.
enum ServerUpdateProjectScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/UpdateDialog.swift",
            "Sources/DrakkarUI/Git/GitFeature.swift",
            "Sources/DrakkarState/Git/UpdateStore.swift",
            "Sources/DrakkarProtocol/Git/HostGitClient.swift",
        ),
        summary:
            "On a place on a Docker server, ⌥⌘T with a commit of its own and one on origin opens Update project with "
            + "main ← origin/main and ↓1 incoming · ↑1 yours read there, Update enabled; with none of its own it "
            + "updates at once with no window, the notice says Updated main: 1 commit and the server's main is at origin's",
        launches: 2,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        switch s.launch {
        case 1: try await ServerConnectScenario.connect(server, s: s)
        default: try await update(on: server, s: s)
        }
    }

    private static let identity = "-c user.name=Scenario -c user.email=scenario@drakkar.dev"

    private static func update(on server: ScenarioServer, s: ScenarioContext) async throws {
        let folder = try await s.prepare(
            "shop on \(server.name) with origin there, a teammate's commit not fetched, one of its own"
        ) {
            try await server.run(
                "mkdir -p projects && cd projects && git init -q --bare -b main origin.git"
                    + " && git init -q -b main shop && cd shop"
                    + " && git \(identity) commit -q --allow-empty -m 'Start shop'"
                    + " && git remote add origin ../origin.git && git push -q -u origin main 2>/dev/null"
                    + " && git clone -q ../origin.git ../teammate"
                    + " && git -C ../teammate \(identity) commit -q --allow-empty -m \"Teammate's\""
                    + " && git -C ../teammate push -q origin main 2>/dev/null"
                    + " && git \(identity) commit -q --allow-empty -m 'Mine' && pwd"
            )
        }
        let (project, window) = try await openPlace(at: folder, on: server, s: s)
        let place = try s.found(project.places.stores.first, "the store of the place on \(server.name)")
        try await s.step("Click main on \(server.name)") {
            try ServerPlaceScenario.clickMain(on: server.name, in: window, s: s)
        } expect: {
            _ = try s.ui.menuItem("New shell tab", in: window)
        }
        try await s.step("Click New shell tab", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("New shell tab", in: window))
        } expect: {
            try s.check(project.shownStore === place, "the tab shows the place on \(server.name)", got: "this Mac's")
        }

        try await s.step("Press ⌥⌘T (Update project…)", within: .seconds(30)) {
            try s.user.press("t", [.command, .option], in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Update project", in: window)
            _ = try s.ui.label("main", in: window, inside: dialog)
            _ = try s.ui.label("origin/main", in: window, inside: dialog)
            _ = try s.ui.label("↓1 incoming · ↑1 yours", in: window, inside: dialog)
            let update = try s.ui.button("Update", in: window, inside: dialog)
            try s.check(update.isEnabled, "Update enabled", got: "disabled")
        }
        await s.shot("update-open", of: window)
        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Update project", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Update project", in: window) == nil, "Update project closed", got: "still open")
        }

        try await s.prepare("Drop shop's own commit on \(server.name)") {
            _ = try await server.run("cd '\(folder)' && git reset -q --hard HEAD~1")
        }
        try await s.step("Press ⌥⌘T (Update project…) again", within: .seconds(30)) {
            try s.user.press("t", [.command, .option], in: window)
        } expect: {
            _ = try s.notice("Updated main: 1 commit", in: window)
            try s.check(s.ui.dialog("Update project", in: window) == nil, "no Update project", got: "open")
            let tips = try await server.run("cd '\(folder)' && git rev-parse HEAD origin/main")
            let lines = tips.split(separator: "\n")
            try s.check(lines.count == 2 && lines[0] == lines[1], "main at origin/main", got: tips)
        }
        await s.shot("updated", of: window)
    }

    /// Opens shop on this Mac with a place at `folder` on the server, as Add to leaves it, once its branch is read.
    private static func openPlace(
        at folder: String,
        on server: ScenarioServer,
        s: ScenarioContext
    ) async throws -> (ProjectStore, NSWindow) {
        let store = s.app.store
        let repo = try await s.prepare("shop on this Mac") { try await s.disk.makeRepository("shop") }
        let window = try await s.openProject(repo)
        var hostId: HostID?
        try await s.step("Wait for \(server.name) to answer", within: .seconds(60)) {
        } expect: {
            hostId = try s.found(store.machines.reached[server.name], "\(server.name) answering").hostId
        }
        try await s.prepare("shop has a place on \(server.name), as Add to leaves it") {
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
            try s.check(place.main.branch == "main", "main read there", got: place.main.branch ?? "none")
            _ = try ServerPlaceScenario.mainRow(on: server.name, in: window)
        }
        return (project, window)
    }
}
#endif
