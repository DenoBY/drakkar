#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarUI
import Foundation

/// Remove machine of a server whose home other servers share, over NFS say.
///
/// After Connect a server, the home gets another machine's folder in `machines/` and another's fresh mark, as two
/// more servers on the home leave them. Settings › Machines' Remove sheet with Stop and Delete ticked says only this
/// server's part goes and counts 2 other servers; Remove stops the host and deletes only `machines/<its key>/` and its
/// marks: the other machines' folder and mark, the shared state and the binaries stay.
enum ServerRemoveSharedScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarRemote/Install/HostCommands.swift",
            "Sources/DrakkarModel/Hosts/HostMarks.swift",
            "Sources/DrakkarUI/Settings/SettingsMachinesPage.swift",
            "Sources/DrakkarMachineLink/ServerMachines+Actions.swift",
            "Sources/DrakkarHostLinux/Folder/HostFolder.swift",
            "Sources/DrakkarHostLinux/Check/MachineFacts.swift",
            "Sources/DrakkarHostLinux/Daemon/DaemonLauncher.swift",
        ),
        summary:
            "Remove machine of a Docker server whose home holds another machine's folder and another's fresh mark: "
            + "the sheet with Stop and Delete ticked says only this server's part of ~/.drakkar-host goes, the home "
            + "shared with 2 other servers, and Remove stops the host and deletes only its machines/<key> folder "
            + "and marks, the other machines', the shared state and the binaries staying",
        launches: 2,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        if s.launch == 1 {
            try await ServerConnectScenario.connect(server, s: s)
        } else {
            try await removeOnSharedHome(server, s: s)
        }
    }

    /// The key of a machine that shares the home by its folder, and of one that shares it only by a mark of today.
    static let otherFolder = "0123abcd"
    static let otherMark = "89abcdef"

    private static func removeOnSharedHome(_ server: ScenarioServer, s: ScenarioContext) async throws {
        try await s.prepare("Two other servers on \(server.name)'s home, by a folder and by a mark") {
            _ = try await server.run(
                "mkdir -p ~/.drakkar-host/machines/\(otherFolder)/state ~/.drakkar-host/marks"
                    + " && echo [] >~/.drakkar-host/machines/\(otherFolder)/state/inbox.json"
                    + " && touch ~/.drakkar-host/marks/0.0.0@\(otherMark)"
            )
            // The host looks at its home when it comes online: a new one looks again.
            try await server.restartHost()
        }
        let welcome = try await s.prepare("Find the Welcome window") {
            try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is WelcomeWindowController },
                "the Welcome window"
            )
        }
        let settings = try await ServerConnectScenario.openMachines(from: welcome, server: server, s: s)
        let key = try await s.prepare("Read \(server.name)'s own key") {
            try await server.run("~/.drakkar-host/bin/*/drakkar-host machine-key")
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
        }
        // The host that came back looks at its home as it comes online: the note follows once it told.
        try await s.step("Tick Stop Drakkar, then Delete its files", within: .seconds(60)) {
            try s.user.press(try ServerPlaceScenario.box(ServerPlaceScenario.stopTitle, in: settings, s: s))
            try s.user.press(try ServerPlaceScenario.box(ServerPlaceScenario.deleteTitle, in: settings, s: s))
        } expect: {
            let boxes = try ServerPlaceScenario.boxes(in: settings, s: s).map(\.value)
            try s.check(boxes == ["on", "on"], "both ticked", got: "\(boxes)")
            try s.check(
                s.ui.showsText(sharedNote, in: settings),
                "the note under Delete: only this server's part",
                got: "not there"
            )
            try s.check(
                !s.ui.showsText(startingWith: "~/.drakkar-host: its agents", in: settings),
                "no note of the whole folder",
                got: "there"
            )
            try s.ui.requireMachineCardFits(in: settings)
        }
        await s.shot("remove-sheet-shared", of: settings)

        try await s.step("Click Remove", within: .seconds(60)) {
            try s.user.press(try s.ui.accessibleButton("Remove", in: settings))
        } expect: {
            let saved = try SavedMachines.read(in: s.root).servers
            try s.check(saved.isEmpty, "\(server.name) gone from the machine list", got: "\(saved.map(\.name))")
            let machines = try await server.run("ls ~/.drakkar-host/machines")
            try ScenarioCheckFailure.requireEqual(machines, otherFolder, "only the other machine's folder left")
            let marks = try await server.run("ls ~/.drakkar-host/marks")
            try ScenarioCheckFailure.requireEqual(marks, "0.0.0@\(otherMark)", "only the other machine's mark left")
            let kept = try await server.run(
                "test -f ~/.drakkar-host/state/host-id"
                    + " && test -f ~/.drakkar-host/machines/\(otherFolder)/state/inbox.json"
                    + " && ls ~/.drakkar-host/bin | wc -l | tr -d ' '"
            )
            try ScenarioCheckFailure.requireEqual(kept, "1", "the shared state and the binary kept")
            let left = try await server.run("ps -o args | grep -cE '[d]rakkar-host' || true")
            try ScenarioCheckFailure.requireEqual(left, "0", "nothing of the host running there")
        }
        try await s.step("Look at \(server.name)'s key") {
        } expect: {
            try s.check(!key.isEmpty && key != otherFolder, "a key of its own", got: key)
        }
        await s.shot("removed-shared", of: settings)
    }

    /// The note under Delete Drakkar's files on a home 2 other servers share.
    static let sharedNote =
        "Only this server's part of ~/.drakkar-host: its runs, Inbox and caches. The home is shared with 2 other "
        + "servers, so the agents' sign-in, secrets and session index stay. Only with Stop."
}
#endif
