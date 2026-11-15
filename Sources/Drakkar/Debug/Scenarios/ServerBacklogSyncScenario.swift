#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// One Backlog for a project on this Mac and a server of the run's own.
///
/// After Connect a server, the project gets a place there, as Add to leaves it: a task added on this Mac reaches the
/// server's backlog, both files replicas; a task an agent adds on the server shows in the Backlog (⌘3) here; a
/// task taken in a shell tab of the server's place reads that machine's label in its row.
enum ServerBacklogSyncScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Machines/ReplicaRunner.swift",
            "Sources/DrakkarState/Machines/AppStore+Replicas.swift",
            "Sources/DrakkarState/Machines/AppStore+PlacePreferences.swift",
            "Sources/DrakkarState/Backlog/ProjectStore+Backlog.swift",
            "Sources/DrakkarMachineLink/PlaceMarks.swift",
            "Sources/DrakkarProtocol/Storage/ReplicaSync.swift",
            "Sources/DrakkarModel/Replication/",
            "Sources/DrakkarHost/Storage/",
        ),
        summary:
            "One Backlog on this Mac and a Docker server: a task added on the Mac reaches the server's backlog, both "
            + "files replicas; a task an agent adds on the server shows in the Backlog (⌘3); a task taken "
            + "in a shell tab of the server's place reads dev-1 in its row",
        launches: 2,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        if s.launch == 1 {
            try await ServerConnectScenario.connect(server, s: s)
        } else {
            try await backlog(on: server, s: s)
        }
    }

    /// Where the server's host keeps the backlogs.
    private static let folder = "~/.drakkar-host/state/backlog"

    // MARK: - Second launch

    private static func backlog(on server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        let checkout = try await s.prepare("A checkout of sundial on \(server.name)") {
            try await server.run(
                "mkdir -p projects/sundial && cd projects/sundial && git init -q -b main"
                    + " && git -c user.name=Scenario -c user.email=scenario@drakkar.dev commit -q --allow-empty"
                    + " -m 'Start sundial' && pwd"
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let repo = try await s.prepare("sundial on this Mac") { try await s.disk.makeRepository("sundial") }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let backlog = try s.found(project.rootBacklog, "the backlog of sundial")
        try await s.prepare("A task added on this Mac before the project has another place") {
            await backlog.load()
            try backlog.add(title: "Written on this Mac")
            await backlog.flush()
        }
        var hostId: HostID?
        try await s.step("Wait for \(server.name) to answer", within: .seconds(60)) {
        } expect: {
            hostId = try s.found(store.machines.reached[server.name], "\(server.name) answering").hostId
        }
        try await s.prepare("sundial has a place on \(server.name), as Add to leaves it") {
            let id = try s.found(hostId, "the host id of \(server.name)")
            let place = ProjectPlace(hostId: id, path: URL(filePath: checkout, directoryHint: .isDirectory))
            store.addPlace(place, toProjectAt: repo)
        }
        try await s.step("Look at the server", within: .seconds(30)) {
        } expect: {
            let text = try await server.run("cat \(folder)/*.json 2>/dev/null || true")
            try s.check(text.contains("Written on this Mac"), "the Mac's task on \(server.name)", got: text)
            try s.check(text.contains(#""version" : 2"#), "the server's backlog a replica", got: text)
            let folder = s.root.url.appending(path: "support/backlog")
            let files = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            try s.check(files.count == 1, "this Mac's backlog one file", got: files.joined(separator: ", "))
            let mine = try String(contentsOf: folder.appending(path: files[0]), encoding: .utf8)
            try s.check(mine.contains(#""version" : 2"#), "this Mac's backlog a replica", got: mine)
        }

        try await s.prepare("An agent on \(server.name) adds a task there") {
            let client = try s.found(store.machines.link(of: server.name)?.client, "the client of \(server.name)")
            let storage = HostBacklogStorage(client: client, delay: .zero)
            let before = try s.found(await storage.load(project: checkout), "the server's backlog")
            var after = before
            try after.add(title: "Added on \(server.name)", at: Date())
            storage.keep(after, project: checkout, previous: before)
            await storage.flush()
        }
        try await s.step("Press ⌘3 (Backlog)", within: .seconds(30)) {
            try s.user.press("3", .command, in: window)
        } expect: {
            try s.check(
                backlog.tasks.contains { $0.title == "Added on \(server.name)" },
                "the server's task in this Mac's backlog",
                got: backlog.tasks.map(\.title).joined(separator: ", ")
            )
            try s.check(s.ui.showsText("Added on \(server.name)", in: window), "its row", got: "not on screen")
        }
        await s.shot("backlog-together", of: window)

        let placeRow = try await s.prepare("Show the place on \(server.name)") {
            try s.found(project.placeStores.first, "the store of the place on \(server.name)")
        }
        var mainRow: WorkspaceRowView?
        try await s.step("Press ⌘1 (Workspaces)", within: .seconds(30)) {
            try s.user.press("1", .command, in: window)
        } expect: {
            mainRow = try ServerPlaceScenario.mainRow(on: server.name, in: window)
        }
        try await s.step("Click main on \(server.name)", within: .seconds(30)) {
            let row = try s.found(mainRow, "the row of main on \(server.name)")
            let center = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
            try s.user.click(at: center, in: window)
        } expect: {
            _ = try s.ui.menuItem("New shell tab", in: window)
        }
        try await s.step("Click New shell tab", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("New shell tab", in: window))
        } expect: {
            try s.check(project.shownStore === placeRow, "the tab shows the place on \(server.name)", got: "this Mac's")
            _ = try s.found(placeRow.tabs.first?.orderedPanes.first, "a pane in the place's tab")
        }
        try await s.prepare("The Mac's task taken in that tab, as an agent there takes it") {
            let pane = try s.found(placeRow.tabs.first?.orderedPanes.first, "the place's pane")
            let task = try s.found(backlog.tasks.first { $0.title == "Written on this Mac" }, "the Mac's task")
            try backlog.take(task.number, link: placeRow.backlogLink(of: pane))
        }
        try await s.step("Press ⌘3 (Backlog)", within: .seconds(30)) {
            try s.user.press("3", .command, in: window)
        } expect: {
            let labelled = UIProbe.subtree(window.contentView ?? NSView())
                .compactMap { $0 as? MachineLabelView }
                .filter { !$0.isHidden && $0.name == server.name && UIProbe.isOnScreen($0) }
                .compactMap(\.superview)
                .filter { row in
                    UIProbe.subtree(row).contains { ($0 as? NSTextField)?.stringValue == "Written on this Mac" }
                }
            try s.check(!labelled.isEmpty, "the task's row labelled \(server.name)", got: "no such row")
            let text = try await server.run("cat \(folder)/*.json 2>/dev/null || true")
            try s.check(text.contains("inProgress"), "the task in progress on \(server.name) too", got: text)
        }
        await s.shot("task-on-server", of: window)
    }
}
#endif
