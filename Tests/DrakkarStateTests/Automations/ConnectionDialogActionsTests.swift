import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Answers the check of a key's file on a server as the test says, and remembers what it was asked.
@MainActor
private final class FakeKeyCheck: MachineKeyChecking {
    var refusal: String?
    var asked: [String] = []
    /// Runs while the check goes, as a Cancel of the dialog meanwhile.
    var whileChecking: () -> Void = {}

    func checkKey(at path: String, on machine: String) async -> String? {
        asked.append("\(machine):\(path)")
        whileChecking()
        return refusal
    }
}

@MainActor
@Suite("What the dialogs of Settings › Connections do once answered", .hangGuard)
struct ConnectionDialogActionsTests {
    private static func actions(
        _ fixture: AutomationsFixture,
        state: ConnectionsPageState,
        keys: FakeKeyCheck? = nil
    ) -> ConnectionDialogActions {
        ConnectionDialogActions(store: fixture.connections, state: state, machineKeys: { keys })
    }

    private static func started() async throws -> AutomationsFixture {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        return fixture
    }

    @Test("A secret added in a folder opens the folder, is selected by its full name, and the notice says what next")
    func addSecret() async throws {
        let fixture = try await Self.started()
        try await fixture.connections.addFolder("prod")
        let state = ConnectionsPageState()
        state.collapsedFolders = ["prod"]
        let actions = Self.actions(fixture, state: state)

        let input = ConnectionFormInput(mode: .secret, name: "API_KEY", value: "v1")
        let note = try await actions.add(input, in: "prod") { true }
        #expect(note?.title == "prod.API_KEY added")
        #expect(note?.detail == "Pick it for a script in an automation.")
        #expect(state.selected == "prod.API_KEY")
        #expect(state.collapsedFolders.isEmpty)
        #expect(fixture.connections.entry(named: "prod.API_KEY") != nil)
    }

    @Test("Add from a dialog closed meanwhile adds nothing and selects nothing; a name that can't be taken says why")
    func addRefused() async throws {
        let fixture = try await Self.started()
        let state = ConnectionsPageState()
        let actions = Self.actions(fixture, state: state)

        let note = try await actions.add(ConnectionFormInput(mode: .secret, name: "API_KEY"), in: nil) { false }
        #expect(note == nil)
        #expect(state.selected == nil)
        #expect(fixture.connections.entry(named: "API_KEY") == nil)

        await #expect(throws: AutomationActionError.self) {
            try await actions.add(ConnectionFormInput(mode: .secret, name: "two words"), in: nil) { true }
        }
        #expect(fixture.connections.entry(named: "two words") == nil)
    }

    @Test("Key on a server: a file it refuses says why, a dialog closed during the check keeps nothing, else it stays")
    func machineKey() async throws {
        let fixture = try await Self.started()
        let server = try Connection.ssh(
            name: "db",
            host: "db.example",
            user: "deploy",
            key: .file("~/.ssh/id_ed25519")
        )
        try await fixture.connections.save(server, replacing: nil)
        let keys = FakeKeyCheck()
        let actions = Self.actions(fixture, state: ConnectionsPageState(), keys: keys)
        let kept = { () -> String? in
            guard case .ssh(let server)? = fixture.connections.entry(named: "db")?.current?.kind else { return nil }
            return server.machineKeys["host-1"]
        }

        keys.refusal = "No such file on dev-1."
        let refused = await actions.saveMachineKey("~/.ssh/dev", of: "db", on: "dev-1", host: "host-1") { true }
        #expect(refused == .failed("No such file on dev-1."))
        #expect(kept() == nil)

        keys.refusal = nil
        var isShown = true
        keys.whileChecking = { isShown = false }
        let dropped = await actions.saveMachineKey("~/.ssh/dev", of: "db", on: "dev-1", host: "host-1") { isShown }
        #expect(dropped == .dropped)
        #expect(kept() == nil)

        keys.whileChecking = {}
        let done = await actions.saveMachineKey("~/.ssh/dev", of: "db", on: "dev-1", host: "host-1") { true }
        #expect(done == .done)
        #expect(kept() == "~/.ssh/dev")
        #expect(keys.asked == ["dev-1:~/.ssh/dev", "dev-1:~/.ssh/dev", "dev-1:~/.ssh/dev"])

        // An empty path takes the key away unchecked.
        #expect(await actions.saveMachineKey("", of: "db", on: "dev-1", host: "host-1") { true } == .done)
        #expect(kept() == nil)
        #expect(keys.asked.count == 3)
    }

    @Test("A value set is known to the page and clears the panel's problem; one that fails shows why in its panel")
    func setValue() async throws {
        let fixture = try await Self.started()
        try await fixture.connections.save(try Connection.secret(name: "API_KEY"), replacing: nil)
        let state = ConnectionsPageState()
        state.changeProblems["API_KEY"] = "Couldn’t save: earlier"
        let actions = Self.actions(fixture, state: state)

        await actions.setValue("v2", of: "API_KEY", in: "API_KEY")
        #expect(state.values["API_KEY"] == ["API_KEY"])
        #expect(state.changeProblems["API_KEY"] == nil)

        let bare = ConnectionsPageState()
        await ConnectionDialogActions(
            store: Harness().store.connections,
            state: bare,
            machineKeys: { nil }
        ).setValue("v", of: "API_KEY", in: "API_KEY")
        #expect(bare.changeProblems["API_KEY"] != nil)
        #expect(bare.values["API_KEY"] == nil)
    }

    @Test("Import adds what was picked, selects the first added, and the notice counts them")
    func importPicked() async throws {
        let fixture = try await Self.started()
        let state = ConnectionsPageState()
        let actions = Self.actions(fixture, state: state)
        let picked = try ["TRACKER_KEY", "DEPLOY_TOKEN"].map { name in
            ImportedConnection(connection: try Connection.secret(name: name), secrets: ConnectionSecretSet(values: [:]))
        }

        let note = await actions.importConnections(picked)
        #expect(note.title == "Imported 2")
        #expect(state.selected == "TRACKER_KEY")
        #expect(fixture.connections.entry(named: "DEPLOY_TOKEN") != nil)
    }

    @Test("A press while the first one runs does nothing; a refusal lets the action be pressed again, a success not")
    func submit() async throws {
        let submit = DialogSubmit()
        let gate = Latch()
        var runs = 0

        let first = Task {
            await submit.run {
                runs += 1
                await gate.wait()
                return .failed("Couldn’t save: refused")
            }
        }
        #expect(await eventually { submit.isRunning })
        #expect(await submit.run { .done } == nil)
        gate.open()
        #expect(await first.value == .failed("Couldn’t save: refused"))
        #expect(!submit.isRunning)

        #expect(await submit.run(failing: {}) == .done)
        #expect(submit.isRunning)
        #expect(await submit.run { .done } == nil)
        #expect(runs == 1)
    }
}
