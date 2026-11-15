#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// Send to <machine> of the Files tree: the scripts of `.drakkar/workspace/` on this Mac go to the project's place on a
/// server of the run's own.
///
/// Right-click on the folder offers Send to dev-1 after Reveal in Finder; the server lacks the scripts, so they go at
/// once, `setup.sh` executable there too, and a notice says so. A script edited on this Mac differs there: Send asks
/// Replace 1 file on dev-1?, and Replace writes it. Show on dev-1 of the notice opens the server's tree on the folder.
enum ServerSendFilesScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Files/FilesStore+Send.swift",
            "Sources/DrakkarUI/Files/SendDialog.swift",
            "Sources/DrakkarProtocol/Files/FileSend.swift",
            "Sources/DrakkarHost/Files/DiskFiles+Send.swift",
            "Sources/DrakkarModel/Files/FileSend.swift",
        ),
        summary:
            "Send to dev-1 in the Files tree's menu of .drakkar/workspace/: the scripts the server lacks go at once, "
            + "executable there too; an edited script asks Replace 1 file on dev-1? and Replace writes it; Show on "
            + "dev-1 opens the server's tree on the folder",
        launches: 2,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        if s.launch == 1 {
            try await ServerConnectScenario.connect(server, s: s)
        } else {
            try await send(to: server, s: s)
        }
    }

    private static let folder = ".drakkar/workspace"

    // MARK: - Second launch

    private static func send(to server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        let checkout = try await s.prepare("A checkout of sundial on \(server.name)") {
            try await server.run(
                "mkdir -p projects/sundial && cd projects/sundial && git init -q -b main"
                    + " && git -c user.name=Scenario -c user.email=scenario@drakkar.dev commit -q --allow-empty"
                    + " -m 'Start sundial' && pwd"
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let repo = try await s.prepare("sundial on this Mac with the scripts of \(folder)/") {
            let repo = try await s.disk.makeRepository("sundial")
            try await s.disk.commit(
                "Workspace scripts",
                writing: ["\(folder)/setup.sh": "make setup\n", "\(folder)/workspace.json": "{}\n"],
                in: repo
            )
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: repo.appending(path: "\(folder)/setup.sh").path(percentEncoded: false)
            )
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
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
        try await s.step("Press ⇧⌘E (Files)", within: .seconds(30)) {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            _ = try s.found(project.placeStores.first, "the place on \(server.name)")
            _ = try s.ui.treeRow(startingWith: ".drakkar/", in: window)
        }
        try await s.step("Click .drakkar/") {
            try s.user.press(try s.ui.treeRow(startingWith: ".drakkar/", in: window))
        } expect: {
            _ = try s.ui.treeRow(startingWith: "\(folder)/", in: window)
        }

        try await openSend(server, in: window, s: s)
        await s.shot("send-menu", of: window)
        try await s.step("Click Send to \(server.name)", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Send to \(server.name)", in: window))
        } expect: {
            _ = try s.notice("Sent \(folder)/ to \(server.name)", in: window)
            try s.check(s.noticeTells("2 files", in: window), "2 files sent", got: "another count")
            let setup = try await server.run("cat \(checkout)/\(folder)/setup.sh")
            try ScenarioCheckFailure.requireEqual(setup, "make setup", "setup.sh on \(server.name)")
            let mode = try await server.run("test -x \(checkout)/\(folder)/setup.sh && echo x || echo n")
            try ScenarioCheckFailure.requireEqual(mode, "x", "setup.sh executable on \(server.name)")
        }
        await s.shot("sent", of: window)

        try await s.prepare("setup.sh edited on this Mac") {
            try s.disk.write("make setup && make seed\n", to: "\(folder)/setup.sh", in: repo)
        }
        try await openSend(server, in: window, s: s)
        let question = "Replace 1 file on \(server.name)?"
        try await s.step("Click Send to \(server.name)", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Send to \(server.name)", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.ui.requireDialogFits(dialog, in: window)
            _ = try s.ui.label("⌘↵ replace · Esc cancel", in: window, inside: dialog)
        }
        await s.shot("replace-dialog", of: window)
        try await s.step("Click Replace", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Replace", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(question, in: window) == nil, "the dialog closed", got: "still open")
            _ = try s.notice("Sent \(folder)/ to \(server.name)", in: window)
            try s.check(s.noticeTells("1 replaced", in: window), "1 replaced", got: "another count")
            let setup = try await server.run("cat \(checkout)/\(folder)/setup.sh")
            try ScenarioCheckFailure.requireEqual(setup, "make setup && make seed", "setup.sh on \(server.name)")
        }
        await s.shot("replaced", of: window)

        try await s.step("Click Show on \(server.name)", within: .seconds(30)) {
            let notice = try s.notice("Sent \(folder)/ to \(server.name)", in: window)
            try s.user.press(try s.ui.button("Show on \(server.name)", in: window, inside: notice))
        } expect: {
            let place = try s.found(project.placeStores.first, "the place on \(server.name)")
            try s.check(project.shownStore === place, "the tab shows the place on \(server.name)", got: "this Mac's")
            _ = try s.ui.treeRow(startingWith: "\(folder)/setup.sh", in: window)
        }
        await s.shot("shown-on-server", of: window)
    }

    /// Right-clicks the folder in the tree: Send to <server> stands in a group of its own after Reveal in Finder.
    private static func openSend(_ server: ScenarioServer, in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Right-click \(folder)/") {
            try s.user.rightClick(try s.ui.treeRow(startingWith: "\(folder)/", in: window))
        } expect: {
            let send = try s.ui.menuItem("Send to \(server.name)", in: window)
            let reveal = try s.ui.menuItem("Reveal in Finder", in: window)
            let rename = try s.ui.menuItem("Rename…", in: window)
            let (sendY, revealY, renameY) = (
                send.convert(NSPoint.zero, to: nil).y,
                reveal.convert(NSPoint.zero, to: nil).y,
                rename.convert(NSPoint.zero, to: nil).y
            )
            try s.check(
                revealY > sendY && sendY > renameY,
                "Send between Reveal in Finder and Rename…",
                got: "elsewhere"
            )
        }
    }
}
#endif
