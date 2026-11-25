#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarUI
import Foundation

/// A server where Drakkar was installed again: its host answers with another id than the one the machine keeps.
///
/// With sundial placed on the server, its host folder goes with this build's binary and a new host id stays, as a
/// reinstall and another build's install leave it: Settings › Machines says Drakkar install not found with the red box at
/// once, with nothing sent there and no version of the old host, Use this server… asks what the server keeps and names
/// sundial, Esc changes nothing; Use this server takes the new install: the machine keeps its name, installs this
/// build there, connects to the new host, opens the setup again, and sundial has no place there any more.
enum ServerReinstalledScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Settings/UseServerView.swift",
            "Sources/DrakkarUI/Settings/SettingsWindowController.swift",
            "Sources/DrakkarUI/Settings/SettingsMachinesPage.swift",
            "Sources/DrakkarUI/Machines/MachineDetail.swift",
            "Sources/DrakkarUI/Machines/MachineModels.swift",
            "Sources/DrakkarUI/Machines/MachineBell.swift",
            "Sources/DrakkarMachineLink/MachineState.swift",
            "Sources/DrakkarMachineLink/ServerMachines.swift",
            "Sources/DrakkarMachineLink/ServerMachines+Actions.swift",
            "Sources/DrakkarRemote/Connection/RemoteHostClient.swift",
            "Sources/DrakkarRemote/Install/InstalledHost.swift",
            "Sources/DrakkarState/Machines/MachineStore.swift",
            "Sources/DrakkarState/Machines/AppStore+Places.swift",
        ),
        summary:
            "Drakkar installed again on a Docker server: Settings › Machines says Drakkar install not found with its box "
            + "before anything is sent there, without the old host's version; Use this server… asks what the server keeps and names the project placed there, Esc changes nothing; "
            + "Use this server takes the new install by its host id, connects to it and opens the setup again, and "
            + "the project's place there is forgotten",
        launches: 2,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        if s.launch == 1 {
            try await ServerConnectScenario.connect(server, s: s)
        } else {
            try await reinstalled(server, s: s)
        }
    }

    // MARK: - Second launch

    private static func reinstalled(_ server: ScenarioServer, s: ScenarioContext) async throws {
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
        var answered: HostID?
        try await s.step("Wait for \(server.name) to answer", within: .seconds(60)) {
        } expect: {
            answered = try s.found(store.machines.reached[server.name], "\(server.name) answering").hostId
        }
        let old = try s.found(answered, "the host id of \(server.name)")
        try await s.prepare("sundial has a place on \(server.name), as Add to leaves it") {
            let client = try s.found(store.machines.link(of: server.name)?.client, "the client of \(server.name)")
            _ = try await HostPlaces(client: client).open(store.projectId(ofProjectAt: repo), at: folder)
            let place = ProjectPlace(hostId: old, path: URL(filePath: folder, directoryHint: .isDirectory))
            store.addPlace(place, toProjectAt: repo)
        }
        let backend = try await s.prepare("A folder backend on \(server.name)") {
            try await server.run("mkdir -p projects/backend && cd projects/backend && git init -q -b main && pwd")
        }
        let backendRoot = URL(filePath: backend, directoryHint: .isDirectory)
        try await s.prepare("backend lives only on \(server.name), closed, as Open folder on a server leaves it") {
            let client = try s.found(store.machines.link(of: server.name)?.client, "the client of \(server.name)")
            let id = ProjectID(firstOpenedAt: backendRoot)
            _ = try await HostPlaces(client: client).open(id, at: backend)
            guard case .success(let opened) = store.openOnServer(backendRoot, on: old, project: id) else {
                throw ScenarioCheckFailure(expected: "backend open on \(server.name)", actual: "refused")
            }
            store.closeProject(opened)
            // Sync connections on: the sheet says the values go to the new install.
            store.machines.update(server.name) { $0.syncConnections = true }
        }
        let project = try s.ui.project(at: repo)
        try await s.step("Look at the sidebar", within: .seconds(30)) {
        } expect: {
            let place = try s.found(project.placeStores.first, "the store of the place on \(server.name)")
            try s.check(place.main.branch == "main", "main read on \(server.name)", got: place.main.branch ?? "none")
        }

        let settings = try await ServerConnectScenario.openMachines(from: window, server: server, s: s)
        try await s.step("Look at \(server.name)'s host") {
        } expect: {
            try s.check(s.ui.showsText("Drakkar host", in: settings), "the host's row", got: "not there")
        }
        let installed = try await s.prepare("Drakkar installed again on \(server.name)") {
            try await server.reinstallHost()
        }
        try await s.step("Look at \(server.name)'s panel", within: .seconds(45)) {
        } expect: {
            let row = try s.ui.accessibleButton(server.name, in: settings)
            try ScenarioCheckFailure.requireEqual(row.value, "Drakkar install not found", "\(server.name)'s status")
            try s.check(
                s.ui.showsText("Drakkar install not found on \(server.name)", in: settings),
                "the box's heading",
                got: "not there"
            )
            _ = try s.ui.accessibleButton("Use this server…", in: settings)
            _ = try s.ui.accessibleButton("Remove machine…", in: settings)
            try s.check(installed != old.rawValue, "a new host id on the server", got: installed)
            let saved = try SavedMachines.read(in: s.root).servers.first
            try ScenarioCheckFailure.requireEqual(saved?.hostId ?? "", old.rawValue, "the old host id kept so far")
            // Told before any update: no binary went there, and the old host's version and uptime are not shown.
            let sent = try await server.run("[ -e ~/.drakkar-host/bin ] && echo sent || echo none")
            try ScenarioCheckFailure.requireEqual(sent, "none", "this build's host on \(server.name) before the user")
            let names = s.ui.accessibleElements(in: settings).map(\.name)
            try s.check(!names.contains("Drakkar host"), "no row of the old host", got: "Drakkar host")
            try s.check(
                !names.contains { $0.contains(" · up ") || $0.contains("Alpine Linux") },
                "nothing the old host told",
                got: names.first { $0.contains(" · up ") || $0.contains("Alpine Linux") } ?? ""
            )
        }
        await s.shot("reinstalled", of: settings)

        try await openUseServer(server, folders: [folder, backend], in: settings, s: s)
        await s.shot("use-this-server", of: settings)
        try await s.step("Press Esc") {
            s.user.postKey("\u{1b}", [], in: settings)
        } expect: {
            try s.check(!s.ui.showsText("Use this server for \(server.name)?", in: settings), "closed", got: "up")
            let row = try s.ui.accessibleButton(server.name, in: settings)
            try ScenarioCheckFailure.requireEqual(row.value, "Drakkar install not found", "\(server.name)'s status")
            let saved = try SavedMachines.read(in: s.root).servers.first
            try ScenarioCheckFailure.requireEqual(saved?.hostId ?? "", old.rawValue, "the old host id kept")
        }

        try await openUseServer(server, folders: [folder, backend], in: settings, s: s)
        try await s.step("Click Use this server", within: .seconds(60)) {
            try s.user.press(try s.ui.accessibleButton("Use this server", in: settings))
        } expect: {
            try s.check(!s.ui.showsText("Use this server for \(server.name)?", in: settings), "closed", got: "up")
            let saved = try s.found(SavedMachines.read(in: s.root).servers.first, "\(server.name) saved")
            try ScenarioCheckFailure.requireEqual(saved.name, server.name, "the name kept")
            // This build went there only now, and its host answers with the id the new install kept.
            try ScenarioCheckFailure.requireEqual(saved.hostId ?? "", installed, "the new install's host id")
            try s.check(!saved.setupFinished, "its setup to go again", got: "finished")
            let reach = try s.found(store.machines.reached[server.name], "\(server.name) answering")
            try ScenarioCheckFailure.requireEqual(reach.hostId.rawValue, installed, "the host that answers")
            // The setup opens again, as when the server was added.
            try s.check(s.ui.showsText("Set up server", in: settings), "the setup again", got: "not up")
            try s.check(!s.ui.showsText("Loading from the server…", in: settings), "the setup loaded", got: "loading")
            let places = store.places(ofProjectAt: repo).map(\.hostId)
            try s.check(places == [store.machines.thisMac.id], "sundial only on this Mac", got: "\(places)")
            try s.check(project.placeStores.isEmpty, "no place of sundial on \(server.name)", got: "one")
            // A project that lives only there stays on Welcome with the old install, as the sheet said.
            let kept = store.knownProject(at: backendRoot)?.rootHost
            try s.check(kept == old, "backend kept on the old install", got: kept?.rawValue ?? "gone")
        }
        await s.shot("setup-again", of: settings)

        try await s.step("Press Esc") {
            s.user.postKey("\u{1b}", [], in: settings)
        } expect: {
            try s.check(!s.ui.showsText("Set up server", in: settings), "the setup closed", got: "still up")
            let row = try s.ui.accessibleButton(server.name, in: settings)
            try ScenarioCheckFailure.requireEqual(row.value, "setup not finished", "\(server.name)'s status")
            try s.check(
                !s.ui.showsText("Drakkar install not found on \(server.name)", in: settings),
                "no box of a reinstall",
                got: "still there"
            )
        }
        await s.shot("online", of: settings)
    }

    /// Use this server… of the box: the sheet says what the server keeps and what is set up again, and names the
    /// projects Drakkar knew there, at their folders as the server spells them: without an answer from it, `~` is not
    /// known. sundial's place is forgotten, backend lives only there, and Sync connections is on.
    private static func openUseServer(
        _ server: ScenarioServer,
        folders: [String],
        in settings: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Click Use this server…") {
            try s.user.press(try s.ui.accessibleButton("Use this server…", in: settings))
        } expect: {
            try s.check(s.ui.showsText("Use this server for \(server.name)?", in: settings), "the sheet", got: "not up")
            let texts =
                ["KEPT", "PROJECTS ON \(server.name.uppercased())", "sundial", "backend"] + folders + [
                    UseServerWords.placed(server.name), UseServerWords.onlyThere(server.name),
                    UseServerWords.connections,
                ]
            for text in texts {
                try s.check(s.ui.showsText(text, in: settings), text, got: "not there")
            }
            try s.check(
                s.ui.showsText(
                    "Set up again on the new install: Claude Code, its sign-in and git access. The setup opens for "
                        + "them.",
                    in: settings
                ),
                "what the setup does again",
                got: "not there"
            )
            _ = try s.ui.accessibleButton("Cancel", in: settings)
            _ = try s.ui.accessibleButton("Use this server", in: settings)
            try s.ui.requireMachineCardFits(in: settings)
        }
    }
}
#endif
