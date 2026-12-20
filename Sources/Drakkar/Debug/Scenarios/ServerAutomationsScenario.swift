#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// The automations of this Mac and a server of the run's own: Where to run moves one there and back, and one on the
/// server fires with this Mac away, its failure in the Inbox once the server answers again.
enum ServerAutomationsScenario {
    static let moved = "Disk watch"
    static let away = "Night check"
    /// The connection whose secret the moved automation takes.
    private static let token = "SCENARIO_DISK_TOKEN"
    /// When the app lost the server, and when it let the app in again: what the server ran between is what it did
    /// with this Mac away.
    private static let awayFile = "server-automations-away.txt"
    private static let backFile = "server-automations-back.txt"

    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Automations/AutomationsStore+Machines.swift",
            "Sources/DrakkarMachineLink/SettingsAutomationMachines.swift",
            "Sources/DrakkarMachineLink/AutomationMoveRunner.swift",
            "Sources/DrakkarProtocol/Move/AutomationMove.swift",
            "Sources/DrakkarState/MachineScreens/AutomationMachines.swift",
            "Sources/DrakkarUI/Machines/AutomationMachineStrip.swift",
            "Sources/DrakkarState/MachineScreens/MoveAutomationModel.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationGeneral.swift",
            "Sources/DrakkarState/Automations/AutomationsPageActions.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationsActions.swift",
            "Sources/DrakkarModel/Automations/AutomationTimeZone.swift",
        ),
        summary:
            "Automations of this Mac and a Docker server: Where to run moves one that takes a connection's secret to "
            + "the server, whose sync is off, through Turn on sync, then reads the line of a server without systemd, "
            + "and back through its sheet, + Add on its row there makes the new one there; one on the server fires every minute while the server refuses the app, and its failure shows "
            + "in ⌘8 once the server answers again",
        launches: 5,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        switch s.launch {
        case 1: try await ServerConnectScenario.connect(server, s: s)
        case 2: try await moveThereAndBack(server, s: s)
        case 3: try await goAway(from: server, s: s)
        case 4: try await comeBack(to: server, s: s)
        default: try await firedWhileAway(server, s: s)
        }
    }

    // MARK: - Second launch: there and back

    private static func moveThereAndBack(_ server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        var hostId: HostID?
        try await s.step("Wait for \(server.name) to answer", within: .seconds(60)) {
        } expect: {
            hostId = try s.found(store.machines.reached[server.name], "\(server.name) answering").hostId
        }
        let host = try s.found(hostId, "the host id of \(server.name)")
        let client = try s.found(store.machines.link(of: server.name)?.client, "the client of \(server.name)")
        _ = try await s.prepare("\(away) on \(server.name): every minute, its Run first fails: it runs on meanwhile") {
            let automations = HostAutomations(client: client)
            var automation = Automation(id: UUID(), name: away)
            automation.schedule = .custom(try AutomationCron(parsing: "* * * * *"))
            automation.showInInbox = .always
            let made = try await automations.create(automation, prompt: "Check the night.")
            automation = try s.found(made.automation, "\(away)'s settings")
            automation.runFirst = "check.sh"
            let edited = try await automations.edit(
                made.slug,
                shown: made.hash,
                edits: [
                    .write(path: "check.sh", data: Data("#!/bin/sh\nexit 3\n".utf8), executable: true),
                    .settings(automation),
                ]
            )
            try await automations.setEnabled(true, for: automation.id)
            return edited
        }
        let entry = try await s.prepare("\(moved) on this Mac, taking its secret from a connection") {
            try await store.connections.save(try Connection.secret(name: token), replacing: nil)
            return try await store.automations.create(
                Automation(id: UUID(), name: moved, tools: [AutomationToolName.secret(token).name]),
                prompt: "Look at the disk."
            )
        }
        let id = try s.found(entry.automation?.id, "the id of \(moved)")
        let settings = try await openAutomations(s)
        try await s.step("Click \(moved)") {
            try s.user.press(try s.ui.accessibleButton(moved, in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("Where to run", in: settings)
        }
        // The server's setup never asked for its consent: its sync is off, so the sheet waits for Turn on sync.
        try await move(to: server.name, turningOnSync: true, settings: settings, s: s) {
            store.automations.machine(ofAutomation: id) == host
                && store.machines.server(named: server.name)?.syncConnections == true
        }
        try await s.step("Look under Where to run") {
        } expect: {
            // The container has no systemd: its host lives only until a reboot or the logout.
            let note =
                AutomationMachines.withoutSystemd(on: server.name)
                + " The result comes to this Inbox when Drakkar connects."
            try s.check(s.ui.showsText(note, in: settings), note, got: "not shown")
        }
        try await s.step("\(moved) is on \(server.name) alone", within: .seconds(30)) {
        } expect: {
            let there = await HostAutomations(client: client).list().contains { $0.automation?.id == id }
            try s.check(there, "\(moved) in \(server.name)'s automations", got: "not there")
            let here = store.automations.entry(id: id).map { store.automations.machine(ofRow: $0.slug) == nil }
            try s.check(here == false, "\(moved) gone from this Mac", got: "still here")
        }
        try await s.step("\(server.name) keeps this Mac's clock, which its schedules read", within: .seconds(30)) {
        } expect: {
            let text = try await server.run(
                "cat \"$(find ~/.drakkar-host -name automation-mode.json 2>/dev/null | head -n 1)\" 2>/dev/null || true"
            )
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let kept = try? decoder.decode(AutomationModeContents.self, from: Data(text.utf8))
            try ScenarioCheckFailure.requireEqual(
                kept?.timeZone?.identifier,
                TimeZone.autoupdatingCurrent.identifier,
                "the zone \(server.name)'s scheduler keeps"
            )
        }
        await s.shot("server-automations-there", of: settings)
        // + Add makes the new automation on the machine of the row selected: the server's.
        var added: String?
        try await s.step("Click Add", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Add", in: settings))
        } expect: {
            let theirs = await HostAutomations(client: client).list().first { $0.displayName == "Untitled" }
            let slug = try s.found(theirs?.slug, "Untitled in \(server.name)'s automations")
            let row = AutomationsStore.rowKey(slug, on: host)
            try s.check(store.automations.entry(slug: row) != nil, "its row under \(server.name)", got: "none")
            let here = store.automations.entries.contains { entry in
                entry.displayName == "Untitled" && store.automations.machine(ofRow: entry.slug) == nil
            }
            try s.check(!here, "none on this Mac", got: "one here")
            added = slug
        }
        try await s.prepare("Delete Untitled on \(server.name)") {
            _ = try await HostAutomations(client: client).delete(try s.found(added, "Untitled's folder"))
        }
        try await s.step("Click \(moved)") {
            try s.user.press(try s.ui.accessibleButton(moved, in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("Where to run", in: settings)
        }
        try await move(to: "This Mac", settings: settings, s: s) {
            store.automations.machine(ofAutomation: id) == nil && store.automations.entry(id: id) != nil
        }
        try await s.step("\(moved) is back on this Mac alone", within: .seconds(30)) {
        } expect: {
            let there = await HostAutomations(client: client).list().contains { $0.automation?.id == id }
            try s.check(!there, "\(moved) gone from \(server.name)", got: "still there")
        }
        try await s.quitForNextLaunch(from: settings)
    }

    // MARK: - Third launch: away

    /// Leaves the server: it refuses the app, as with this Mac off, for as long as a launch may last.
    ///
    /// Its daemon first notes a new schedule at its first tick, a minute after it started, and fires at the next
    /// minute: the time away spans two launches, so it runs Night check at least once meanwhile.
    private static func goAway(from server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        try await s.step("Wait for \(server.name) to answer", within: .seconds(30)) {
        } expect: {
            try s.check(store.machines.reached[server.name] != nil, "\(server.name) answering", got: "not yet")
        }
        try await s.prepare("\(server.name) stops answering the app, as with this Mac off") {
            try await server.goOffline()
            try Data("\(Date().timeIntervalSince1970)".utf8).write(to: s.root.url.appending(path: awayFile))
        }
        let until = Date().addingTimeInterval(90)
        try await s.step("Stay away from \(server.name)", within: .seconds(100)) {
        } expect: {
            try s.check(Date() > until, "the time gone", got: "not yet")
        }
        try await s.quitForNextLaunch(from: try anyWindow(s))
    }

    /// Stays away a while longer, then lets the app in again; the launch ends once the app reached the server, as a
    /// quit waits for a server it reaches.
    private static func comeBack(to server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        let until = Date().addingTimeInterval(60)
        try await s.step("Stay away from \(server.name) a minute more", within: .seconds(70)) {
        } expect: {
            try s.check(Date() > until, "the time gone", got: "not yet")
        }
        try await s.prepare("\(server.name) lets the app's key in again; Reconnect") {
            try Data("\(Date().timeIntervalSince1970)".utf8).write(to: s.root.url.appending(path: backFile))
            try await server.comeBack()
            await store.machines.link(of: server.name)?.reconnectNow()
        }
        try await s.step("\(server.name) answers again", within: .seconds(30)) {
        } expect: {
            try s.check(store.machines.reached[server.name] != nil, "\(server.name) answering", got: "not yet")
        }
        try await s.quitForNextLaunch(from: try anyWindow(s))
    }

    private static func anyWindow(_ s: ScenarioContext) throws -> NSWindow {
        try s.found(NSApp.windows.first { $0.isVisible }, "a window of Drakkar")
    }

    private static func readTime(_ name: String, _ s: ScenarioContext) throws -> Date {
        let text = try String(contentsOf: s.root.url.appending(path: name), encoding: .utf8)
        return Date(timeIntervalSince1970: TimeInterval(text) ?? 0)
    }

    /// Picks `machine` in Where to run and confirms the sheet's move; `arrived` tells when the store shows it there.
    ///
    /// With `turningOnSync` the sheet first says the server gets no connections, and its Turn on sync both turns the
    /// sync on and moves.
    private static func move(
        to machine: String,
        turningOnSync: Bool = false,
        settings: NSWindow,
        s: ScenarioContext,
        arrived: @escaping @MainActor () -> Bool
    ) async throws {
        try await s.step("Open Where to run") {
            try s.user.press(try s.ui.accessibleButton("Where to run", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton(machine, in: settings)
        }
        try await s.step("Choose \(machine): the move's sheet") {
            try s.user.press(try s.ui.accessibleButton(machine, in: settings))
        } expect: {
            try s.check(s.ui.showsText("Move \(moved)", in: settings), "the sheet Move \(moved)", got: "no sheet")
        }
        if turningOnSync {
            try await s.step("Look at the sheet") {
            } expect: {
                let blocker = MoveBlocker.connectionsOffText(machine)
                try s.check(s.ui.showsText(blocker, in: settings), blocker, got: "not shown")
                let note = MoveBlocker.connectionsOffNote(machine)
                try s.check(s.ui.showsText(note, in: settings), note, got: "not shown")
                let confirm = try s.ui.accessibleButton("Move to \(machine)", in: settings)
                try s.check(!confirm.isEnabled, "Move to \(machine) off", got: "on")
            }
        }
        await s.shot("server-automations-sheet-\(machine == "This Mac" ? "back" : "there")", of: settings)
        let button = turningOnSync ? "Turn on sync" : "Move to \(machine)"
        try await s.step("Press \(button)", within: .seconds(90)) {
            try s.user.press(try s.ui.accessibleButton(button, in: settings))
        } expect: {
            try s.check(arrived(), "\(moved) on \(machine)", got: "not yet")
            try s.check(!s.ui.showsText("Move \(moved)", in: settings), "the sheet gone", got: "still up")
        }
    }

    private static func openAutomations(_ s: ScenarioContext) async throws -> NSWindow {
        var start: NSWindow?
        try await s.step("Look at the Welcome window") {
        } expect: {
            start = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is WelcomeWindowController },
                "the Welcome window"
            )
        }
        let welcome = try s.found(start, "the Welcome window")
        var shown: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: welcome)
        } expect: {
            let found = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is SettingsWindowController },
                "the Settings window"
            )
            // Its pages are SwiftUI's, laid out after the window shows.
            _ = try s.ui.accessibleButton("Automations", in: found)
            shown = found
        }
        let settings = try s.found(shown, "the Settings window")
        try await s.step("Click Automations") {
            try s.user.press(try s.ui.accessibleButton("Automations", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("Run automations", in: settings)
        }
        return settings
    }

    // MARK: - Third launch: what the server did meanwhile

    private static func firedWhileAway(_ server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        let left = try await s.prepare("When the app lost \(server.name)") { try readTime(awayFile, s) }
        let back = try await s.prepare("When it let the app in again") { try readTime(backFile, s) }
        var item: InboxItem?
        try await s.step(
            "A failure of a run while away comes to the Inbox once \(server.name) answers",
            within: .seconds(90)
        ) {
        } expect: {
            try s.check(store.machines.reached[server.name] != nil, "\(server.name) answering", got: "not yet")
            let items = store.inbox.items.filter { $0.automationName == away }
            let row = store.automations.entries.first { $0.automation?.name == away }
            var runs: [AutomationRun] = []
            if let id = row?.automation?.id { runs = await store.automations.runs(of: id) }
            item = try s.found(
                items.first { $0.createdAt > left && $0.createdAt < back },
                "an item of \(away) made while away (away \(left)…\(back); items \(items.map(\.createdAt)); "
                    + "runs \(runs.map { "\($0.startedAt) \($0.status)" }); row \(row?.status as Any))"
            )
        }
        let found = try s.found(item, "\(away)'s item")
        try await s.step("It ran while the app was away, and it is \(server.name)'s") {
        } expect: {
            try s.check(found.createdAt > left && found.createdAt < back, "made while away", got: "\(found.createdAt)")
            try s.check(store.inbox.machine(of: found.id) != nil, "the item of \(server.name)", got: "this Mac's")
            var failed = false
            if case .failure = found.kind { failed = true }
            try s.check(failed, "a failure: its Run first exits 3", got: "\(found.kind)")
        }
    }
}
#endif
