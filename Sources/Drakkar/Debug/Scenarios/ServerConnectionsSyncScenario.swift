#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// This Mac's connections on a server of the run's own, as the user agrees in Settings › Machines.
///
/// A server whose setup was left before its sync question holds none of them. Sync connections on puts the allowed
/// ones there, each value in a file only the server's user reads and an SSH key never; Settings › Connections then
/// says where they go. A connection added after comes at once; Sync connections off deletes them all there.
enum ServerConnectionsSyncScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Machines/ConnectionsSyncRunner.swift",
            "Sources/DrakkarState/Machines/KnownProjects+Places.swift",
            "Sources/DrakkarServices/Connections/ConnectionsSource.swift",
            "Sources/DrakkarMachineLink/SettingsConnectionsSync.swift",
            "Sources/DrakkarState/MachineScreens/ConnectionsSyncFacts.swift",
            "Sources/DrakkarUI/Machines/ConnectionsSyncLine.swift",
            "Sources/DrakkarState/MachineScreens/MachineKeyFiles.swift",
            "Sources/DrakkarHost/Connections/",
            "Sources/DrakkarProtocol/Connections/",
        ),
        summary:
            "Connections on a Docker server: none while its setup never asked, Sync connections on in Settings › "
            + "Machines puts the allowed ones there with each value in a 0600 file and no SSH key, Settings › "
            + "Connections reads Synced to dev-1, Key on dev-1 of the SSH server refuses a path with no file there and "
            + "keeps one that is, a connection added after follows, and Sync connections off deletes them all there",
        launches: 2,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        if s.launch == 1 {
            try await ServerConnectScenario.connect(server, s: s)
        } else {
            try await sync(to: server, s: s)
        }
    }

    /// A value no file on the server may hold but its own.
    private static let value = "scenario-sync-value-61d0"
    /// The SSH key, which never leaves this Mac.
    private static let key = "scenario-sync-key-0c94"
    /// Where the server's host keeps the copy.
    private static let folder = "~/.drakkar-host/state/connections"

    private static func sync(to server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        try await s.prepare("Two connections from an earlier launch, a token and an SSH server with its key") {
            try await store.connections.save(try Connection.secret(name: "SCENARIO_TOKEN"), replacing: nil)
            try await store.connections.setValue(value, for: "SCENARIO_TOKEN", in: "SCENARIO_TOKEN")
            let box = Connection(name: "box", kind: .ssh(SSHServer(host: "box.invalid", user: "deploy", key: .stored)))
            try await store.connections.save(box, replacing: nil)
            try await store.connections.setSSHKey(key, passphrase: "", in: "box")
        }
        let welcome = try await s.prepare("Find the Welcome window") {
            try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is WelcomeWindowController },
                "the Welcome window"
            )
        }
        let settings = try await openMachines(from: welcome, server: server, s: s)
        try await s.step("Look at the server", within: .seconds(30)) {
        } expect: {
            let toggle = try s.ui.accessibleSwitch("Sync connections", in: settings)
            try s.check(
                toggle.isOn == false,
                "Sync connections off: the setup never asked",
                got: toggle.value ?? "no value"
            )
            let held = try await server.run("find \(folder) -type f 2>/dev/null | wc -l | tr -d ' '")
            try ScenarioCheckFailure.requireEqual(held, "0", "nothing of this Mac's connections on the server")
        }
        await s.shot("sync-off", of: settings)

        try await s.step("Click Sync connections", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleSwitch("Sync connections", in: settings))
        } expect: {
            let saved = try SavedMachines.read(in: s.root).servers.first
            try s.check(saved?.syncConnections == true, "the consent saved", got: "\(String(describing: saved))")
            let names = try await server.run(
                "grep -o '\"name\" *: *\"[A-Za-z_.]*\"' \(folder)/connections.json | sort | tr '\\n' ' '"
            )
            try s.check(
                names.contains("SCENARIO_TOKEN") && names.contains("box"),
                "both connections on the server",
                got: names
            )
            let files = try await server.run("cd \(folder)/secrets && find . -type f | sort | tr '\\n' ' '")
            try ScenarioCheckFailure.requireEqual(
                files.trimmingCharacters(in: .whitespaces),
                "./SCENARIO_TOKEN/SCENARIO_TOKEN.json",
                "the token's value alone, no SSH key"
            )
            let mode = try await server.run("stat -c %a \(folder)/secrets/SCENARIO_TOKEN/SCENARIO_TOKEN.json")
            try ScenarioCheckFailure.requireEqual(mode, "600", "a file only the server's user reads")
            let holds = try await server.run(
                "grep -c '\(value)' \(folder)/secrets/SCENARIO_TOKEN/SCENARIO_TOKEN.json"
            )
            try ScenarioCheckFailure.requireEqual(holds, "1", "the value there")
            let keys = try await server.run("grep -rlF '\(key)' ~/.drakkar-host || true")
            try s.check(keys.isEmpty, "the SSH key nowhere on the server", got: keys)
            let toggle = try s.ui.accessibleSwitch("Sync connections", in: settings)
            try s.check(toggle.isOn == true, "Sync connections on", got: toggle.value ?? "no value")
            try s.check(s.ui.showsText("· 2 synced", in: settings), "the count of the server", got: "not there")
        }
        await s.shot("sync-on", of: settings)

        try await s.step("Click Connections") {
            try s.user.press(try s.ui.accessibleButton("Connections", in: settings))
        } expect: {
            try s.check(
                s.ui.accessibleElements(in: settings).contains { $0.name.hasPrefix("Synced to ") },
                "where the connections go",
                got: s.ui.texts(after: "Connections", count: 4, in: settings).joined(separator: " | ")
            )
            _ = try s.ui.accessibleButton("Manage", in: settings)
        }
        await s.shot("connections-synced", of: settings)
        try await setKey(on: server, s: s, in: settings)

        try await s.prepare("A connection added from the page") {
            try await store.connections.save(try Connection.secret(name: "LATER_TOKEN"), replacing: nil)
            try await store.connections.setValue(value, for: "LATER_TOKEN", in: "LATER_TOKEN")
        }
        try await s.step("Look at the server", within: .seconds(30)) {
        } expect: {
            _ = try await server.run("test -f \(folder)/secrets/LATER_TOKEN/LATER_TOKEN.json")
        }

        try await s.step("Click Manage") {
            try s.user.press(try s.ui.accessibleButton("Manage", in: settings))
        } expect: {
            _ = try s.ui.accessibleSwitch("Sync connections", in: settings)
        }
        try await s.step("Click Sync connections", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleSwitch("Sync connections", in: settings))
        } expect: {
            let saved = try SavedMachines.read(in: s.root).servers.first
            try s.check(saved?.syncConnections == false, "the consent off", got: "\(String(describing: saved))")
            let names = try await server.run("cat \(folder)/connections.json 2>/dev/null | grep -c '\"name\"' || true")
            try ScenarioCheckFailure.requireEqual(names, "0", "no connection on the server")
            let files = try await server.run("find \(folder)/secrets -type f 2>/dev/null | wc -l | tr -d ' '")
            try ScenarioCheckFailure.requireEqual(files, "0", "no value on the server")
        }
        await s.shot("sync-off-again", of: settings)
    }

    /// Key on <server> of the SSH server: a path with no file there is refused with the server's reason, one that is
    /// there is kept.
    private static func setKey(on server: ScenarioServer, s: ScenarioContext, in settings: NSWindow) async throws {
        let title = "Key on \(server.name)"
        let path = "~/.ssh/box_key"
        try await s.step("Click box") {
            try s.user.press(try s.ui.accessibleButton("box", in: settings))
        } expect: {
            try s.check(s.ui.showsText(title, in: settings), "the row \(title)", got: "not there")
            _ = try s.ui.accessibleButton("Set…", in: settings)
        }
        try await s.step("Click Set… of \(title)") {
            try s.user.press(try s.ui.accessibleButton("Set…", in: settings))
        } expect: {
            _ = try s.ui.requireDialog(title, in: settings)
            _ = try ConnectionsSettingsScenario.field("Path on \(server.name)", s, in: settings)
        }
        try await s.step("Type \(path), with no file there, and click Save", within: .seconds(30)) {
            let box = try ConnectionsSettingsScenario.field("Path on \(server.name)", s, in: settings)
            try s.user.focus(box.field)
            s.user.type(path, in: settings)
            let dialog = try s.ui.requireDialog(title, in: settings)
            try s.user.press(try s.ui.button("Save", in: settings, inside: dialog))
        } expect: {
            _ = try s.ui.label("There's no file at \(path) on \(server.name).", in: settings)
            _ = try s.ui.requireDialog(title, in: settings)
        }
        await s.shot("key-refused", of: settings)
        try await s.prepare("A key file at \(path) on \(server.name), only its user reads") {
            _ = try await server.run("mkdir -p ~/.ssh && printf 'key\\n' > \(path) && chmod 600 \(path)")
        }
        try await s.step("Click Save again", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog(title, in: settings)
            try s.user.press(try s.ui.button("Save", in: settings, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(title, in: settings) == nil, "the dialog closed", got: "still up")
            try s.check(s.ui.showsText(path, in: settings), "\(path) in the row \(title)", got: "not there")
        }
    }

    /// Opens Settings with ⌘, and its Machines page, with the server online.
    private static func openMachines(
        from welcome: NSWindow,
        server: ScenarioServer,
        s: ScenarioContext
    ) async throws -> NSWindow {
        var shown: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: welcome)
        } expect: {
            let found = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is SettingsWindowController },
                "the Settings window"
            )
            // Its pages are SwiftUI's, laid out after the window shows.
            _ = try s.ui.accessibleButton("Machines", in: found)
            shown = found
        }
        let settings = try s.found(shown, "the Settings window")
        try await s.step("Click Machines", within: .seconds(45)) {
            try s.user.press(try s.ui.accessibleButton("Machines", in: settings))
        } expect: {
            let row = try s.ui.accessibleButton(server.name, in: settings)
            try ScenarioCheckFailure.requireEqual(row.value, "setup not finished", "\(server.name)'s status")
        }
        return settings
    }
}
#endif
