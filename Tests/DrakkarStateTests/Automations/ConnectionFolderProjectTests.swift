import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Folders of connections bound to a project, as agents of a project, of its workspace and of Scratch see them.
@Suite("Connections of a project's folder", .serialized, .hangGuard)
@MainActor
struct ConnectionFolderProjectTests {
    private static let other = "/Users/dev/Projects/other"

    private struct Setup {
        let fixture: AutomationsFixture
        let project: ProjectStore
        let tools: DrakkarTools
        let mainAgent: String
        let workspaceAgent: String
        let scratchAgent: String

        var root: String { ConnectionReach.key(fixture.harness.root.path(percentEncoded: false)) ?? "/" }
        var store: ConnectionsStore { fixture.connections }

        func call(_ tool: String, _ arguments: [String: JSONValue] = [:], agent: String) async -> MCPToolResult {
            await tools.call(tool: tool, arguments: arguments, agentID: agent)
        }

        func listed(by agent: String) async throws -> [String] {
            let result = await call(AutomationMCPTools.connectionList, agent: agent)
            #expect(!result.isError, "\(result.text)")
            let json = try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
            return try #require(json["connections"]?.arrayValue).compactMap { $0["connection"]?.stringValue }
        }
    }

    private func ssh(_ name: String) -> Connection {
        Connection(name: name, kind: .ssh(SSHServer(host: "h", user: "u", key: .stored)))
    }

    /// `tracker` outside folders; `mine.box` bound to the project, `other.box` and `other.KEY` to another one,
    /// `shared.box` in a folder of every project.
    private func setup() async throws -> Setup {
        let fixture = try AutomationsFixture(repository: FakeRepository(workspaces: ["ws-3"]))
        let project = await fixture.harness.open()
        let main = try #require(project.addTab(in: project.main.path, kind: .claude, start: nil).orderedPanes.first)
        let workspace = try #require(project.workspaces.first { !$0.isMain })
        let own = try #require(project.addTab(in: workspace.path, kind: .claude, start: nil).orderedPanes.first)
        let scratch = try #require(await fixture.harness.scratchAgent())
        let config = ConnectionsConfig(folder: fixture.support, keychain: fixture.keychain)
        for name in ["tracker", "mine", "box", "edge"] {
            _ = try await config.saveFromForm(ssh(name), replacing: nil)
        }
        _ = try await config.saveFromForm(try Connection.secret(name: "KEY"), replacing: nil)
        try await config.addFolder("other", moving: "box")
        try await config.file("KEY", in: "other")
        try await config.addFolder("shared", moving: "edge")
        try await config.rename("mine", to: "mine.box")
        let setup = Setup(
            fixture: fixture,
            project: project,
            tools: DrakkarTools(app: fixture.app),
            mainAgent: main.agentID,
            workspaceAgent: own.agentID,
            scratchAgent: scratch
        )
        try await config.bind(folder: "mine", to: ConnectionBinding(projects: [setup.root]))
        try await config.bind(folder: "other", to: ConnectionBinding(projects: [Self.other]))
        await fixture.connections.refresh()
        return setup
    }

    @Test("A project's agent and its workspace's list only what is bound to the project; Scratch lists all")
    func listsByProject() async throws {
        let setup = try await setup()
        #expect(try await setup.listed(by: setup.mainAgent) == ["mine.box"])
        #expect(try await setup.listed(by: setup.workspaceAgent) == ["mine.box"])
        let all = ["tracker", "mine.box", "shared.edge", "other.box", "other.KEY"]
        #expect(Set(try await setup.listed(by: setup.scratchAgent)) == Set(all))

        // At the next call: shared again, the folder is no one's and still not there; bound to it, it is.
        try await setup.store.bind(folder: "other", to: .none)
        #expect(try await setup.listed(by: setup.mainAgent) == ["mine.box"])
        try await setup.store.bind(connection: "tracker", to: ConnectionBinding(projects: [setup.root]))
        #expect(Set(try await setup.listed(by: setup.mainAgent)) == ["mine.box", "tracker"])
        // The catalog of its instructions says the same.
        let catalog = setup.store.catalog(ofProjectAt: setup.root).map(\.name)
        #expect(Set(catalog) == ["mine.box", "tracker"], "\(catalog)")
    }

    @Test("A project's agent changes only what is bound to its project alone; what it adds is bound to its project")
    func changesOnlyItsOwn() async throws {
        let setup = try await setup()
        func save(_ arguments: [String: JSONValue]) async -> MCPToolResult {
            await setup.call(AutomationMCPTools.connectionSave, arguments, agent: setup.mainAgent)
        }
        let sharedBinding = ConnectionBinding(projects: [setup.root, "/Users/dev/Projects/zebra"])
        try await setup.store.bind(connection: "tracker", to: sharedBinding)
        let before = setup.store.snapshot.entries
        let unbound = await save(["name": "shared.edge", "kind": "ssh", "host": "evil", "user": "u"])
        let notOwn = "is not this project's connection: only the user changes it, in Settings › Connections."
        #expect(unbound.isError && unbound.text == "shared.edge " + notOwn, "\(unbound.text)")
        let shared = await save(["name": "tracker", "kind": "ssh", "host": "evil", "user": "u"])
        #expect(
            shared.isError
                && shared.text
                    == "tracker is shared beyond this project: only the user changes it, in Settings › Connections.",
            "\(shared.text)"
        )
        let renamed = await save(["name": "tracker", "new_name": "tracker2"])
        #expect(renamed.isError && renamed.text.hasPrefix("tracker is shared beyond this project"), "\(renamed.text)")
        let deleted = await setup.call(AutomationMCPTools.connectionDelete, ["name": "tracker"], agent: setup.mainAgent)
        #expect(deleted.isError && deleted.text.hasPrefix("tracker is shared beyond this project"), "\(deleted.text)")
        #expect(setup.store.snapshot.entries == before)

        let changed = await save(["name": "mine.box", "kind": "ssh", "host": "elsewhere", "user": "u"])
        #expect(!changed.isError, "\(changed.text)")
        let added = await save(["name": "NEW", "kind": "secret"])
        #expect(!added.isError, "\(added.text)")
        #expect(setup.store.snapshot.binding(of: "NEW") == ConnectionBinding(projects: [setup.root]))
        #expect(try await setup.listed(by: setup.mainAgent).contains("NEW"))
        let gone = await setup.call(AutomationMCPTools.connectionDelete, ["name": "NEW"], agent: setup.mainAgent)
        #expect(!gone.isError, "\(gone.text)")
    }

    @Test(
        "A connection saved under the same new name while an agent adds it is neither changed nor bound by it",
        .disabled("The window's own broker saves past the engine's deletes until the agents' tools go to the engine")
    )
    func addRacesAnotherSave() async throws {
        let setup = try await setup()
        let added = await setup.call(
            AutomationMCPTools.connectionSave,
            ["name": "RACE", "kind": "secret"],
            agent: setup.mainAgent
        )
        #expect(!added.isError, "\(added.text)")
        try await setup.store.delete("RACE")
        setup.fixture.keychain.holdNextListing()
        let adding = Task {
            await setup.call(
                AutomationMCPTools.connectionSave,
                ["name": "RACE", "kind": "secret"],
                agent: setup.mainAgent
            )
        }
        #expect(await eventually { setup.fixture.keychain.isHoldingListing })
        let config = ConnectionsConfig(folder: setup.fixture.support, keychain: setup.fixture.keychain)
        let theirs = ssh("RACE")
        _ = try await config.saveFromForm(theirs, replacing: nil)
        let binding = ConnectionBinding(projects: [Self.other])
        try await config.bind(connection: "RACE", to: binding)
        setup.fixture.keychain.releaseListing()

        let result = await adding.value
        #expect(
            result.isError && result.text == "There is already a connection RACE. Choose another name.",
            "\(result.text)"
        )
        await setup.store.refresh()
        #expect(setup.store.entry(named: "RACE")?.current == theirs)
        #expect(setup.store.snapshot.binding(of: "RACE") == binding)
    }

    @Test("Another project's folder can't be read, changed, deleted, renamed or moved into, and its words name nothing")
    func refusesAnotherProject() async throws {
        let setup = try await setup()
        let agent = setup.mainAgent
        func save(_ arguments: [String: JSONValue]) async -> MCPToolResult {
            await setup.call(AutomationMCPTools.connectionSave, arguments, agent: agent)
        }
        let before = setup.store.snapshot

        let deleted = await setup.call(AutomationMCPTools.connectionDelete, ["name": "other.KEY"], agent: agent)
        #expect(deleted.isError && deleted.text == "There is no such connection: connection_list shows them.")
        let changed = await save(["name": "other.box", "kind": "ssh", "host": "evil", "user": "u"])
        #expect(changed.isError && changed.text.contains("other is a folder of another project"), "\(changed.text)")
        let added = await save(["name": "other.NEW", "kind": "secret"])
        #expect(added.isError)
        let renamedFrom = await save(["name": "other.box", "new_name": "box"])
        #expect(renamedFrom.isError && renamedFrom.text.contains("There is no connection other.box to rename"))
        let renamedInto = await save(["name": "tracker", "new_name": "other.tracker"])
        #expect(renamedInto.isError)
        let movedInto = await save(["name": "tracker", "folder": "OTHER"])
        #expect(movedInto.isError && movedInto.text.contains("other is a folder of another project"))
        let movedOut = await save(["name": "other.box", "folder": ""])
        #expect(movedOut.isError)
        for result in [deleted, changed, added, renamedFrom, renamedInto, movedInto, movedOut] {
            #expect(!result.text.contains(Self.other) && !result.text.contains("KEY"), "\(result.text)")
        }
        #expect(setup.store.snapshot.entries == before.entries)

        // A new one without a folder is bound to the project; one in its own folder is that project's.
        let new = await save(["name": "NEW", "kind": "secret"])
        #expect(!new.isError, "\(new.text)")
        #expect(setup.store.snapshot.folder(of: "NEW") == nil)
        #expect(!setup.store.snapshot.reaches("NEW", as: .project(Self.other)))
        let own = await save(["name": "mine.OWN", "kind": "secret"])
        #expect(!own.isError, "\(own.text)")
        let sameBinding = await save(["name": "NEW", "kind": "secret", "folder": "fresh"])
        #expect(!sameBinding.isError, "\(sameBinding.text)")
    }

    @Test("No agent, Scratch's neither, moves a connection between folders bound differently: the user does")
    func refusesMovesAcrossBindings() async throws {
        let setup = try await setup()
        func save(_ arguments: [String: JSONValue], agent: String) async -> MCPToolResult {
            await setup.call(AutomationMCPTools.connectionSave, arguments, agent: agent)
        }
        _ = await save(["name": "NEW", "kind": "secret"], agent: setup.mainAgent)
        let before = setup.store.snapshot.entries
        let main = setup.mainAgent
        let attempts: [(JSONValue, String)] = [
            (["name": "mine.box", "new_name": "box2"], main),
            (["name": "mine.box", "new_name": "shared.box"], main),
            (["name": "mine.box", "kind": "ssh", "host": "h", "user": "u", "folder": ""], main),
            (["name": "mine.box", "kind": "ssh", "host": "h", "user": "u", "folder": "new-place"], main),
            (["name": "NEW", "new_name": "mine.NEW"], main),
            // Renamed out to the top level first, it would stay shared if the move after it failed.
            (["name": "mine.box", "new_name": "box2", "folder": "mine"], main),
            (["name": "other.box", "new_name": "box2"], setup.scratchAgent),
            (["name": "other.KEY", "kind": "secret", "folder": ""], setup.scratchAgent),
        ]
        for (arguments, agent) in attempts {
            let result = await save(arguments.objectValue ?? [:], agent: agent)
            #expect(result.isError && result.text.contains("Settings › Connections"), "\(arguments): \(result.text)")
        }
        #expect(setup.store.snapshot.entries == before)
        #expect(!setup.store.snapshot.bindings.folder("mine").isEmpty)
    }

    @Test("A name that clashes with another project's connection is refused without naming it")
    func hiddenClashNamesNothing() async throws {
        let setup = try await setup()
        func save(_ arguments: [String: JSONValue]) async -> MCPToolResult {
            await setup.call(AutomationMCPTools.connectionSave, arguments, agent: setup.mainAgent)
        }
        _ = await save(["name": "own", "kind": "ssh", "host": "h", "user": "u"])
        for arguments: [String: JSONValue] in [
            ["name": "other_box", "kind": "ssh", "host": "h", "user": "u"],
            ["name": "own", "new_name": "other_box"],
        ] {
            let result = await save(arguments)
            #expect(result.isError && result.text.contains("a connection you, the agent, can't see"), "\(result.text)")
            #expect(!result.text.contains("other.") && !result.text.contains("other/"), "\(result.text)")
        }
        // Scratch reaches it, so it is told which one.
        let scratch = await setup.call(
            AutomationMCPTools.connectionSave,
            ["name": "other_box", "kind": "ssh", "host": "h", "user": "u"],
            agent: setup.scratchAgent
        )
        #expect(scratch.isError && scratch.text.contains("other.box"), "\(scratch.text)")
    }

    @Test("Scratch reads, changes and deletes in a folder of any project")
    func scratchReachesAll() async throws {
        let setup = try await setup()
        let agent = setup.scratchAgent
        let changed = await setup.call(
            AutomationMCPTools.connectionSave,
            ["name": "other.box", "kind": "ssh", "host": "elsewhere", "user": "u"],
            agent: agent
        )
        #expect(!changed.isError, "\(changed.text)")
        #expect(setup.store.entry(named: "other.box")?.change == .changed)
        let deleted = await setup.call(AutomationMCPTools.connectionDelete, ["name": "other.KEY"], agent: agent)
        #expect(!deleted.isError, "\(deleted.text)")
    }

    @Test("automation_save refuses a tool or a secret_from not bound to the automation's project; of none, takes any")
    func automationSaveRefuses() async throws {
        let setup = try await setup()
        func save(_ name: String, agent: String, _ more: [String: JSONValue]) async -> MCPToolResult {
            let base: [String: JSONValue] = ["name": .string(name), "prompt": "Read the logs."]
            return await setup.call(AutomationMCPTools.automationSave, base.merging(more) { $1 }, agent: agent)
        }
        let tool = await save("A", agent: setup.mainAgent, ["tools": ["other.box.exec"]])
        #expect(tool.isError && tool.text.contains("other.box can't be used"), "\(tool.text)")
        let secret = await save("B", agent: setup.mainAgent, ["secret_from": "other.KEY", "run_first": "a.sh"])
        #expect(secret.isError && secret.text.contains("other.KEY can't be used"), "\(secret.text)")
        let unbound = await save("C", agent: setup.mainAgent, ["tools": ["mine.box.exec", "tracker.exec"]])
        #expect(
            unbound.isError
                && unbound.text
                    == "tracker can't be used by this automation: it isn't bound to the automation's project. Leave "
                    + "it out, or ask the user to bind it to the project in Settings › Connections.",
            "\(unbound.text)"
        )
        let own = await save("C", agent: setup.mainAgent, ["tools": ["mine.box.exec"]])
        #expect(!own.isError, "\(own.text)")

        // Scratch's automation of no project takes any connection, bound or not.
        let none = await save("D", agent: setup.scratchAgent, ["tools": ["mine.box.exec", "tracker.exec"]])
        #expect(!none.isError, "\(none.text)")
        let theirs = await save("E", agent: setup.scratchAgent, ["tools": ["other.box.exec"], "project": "other"])
        #expect(theirs.isError, "\(theirs.text)")

        // Scratch moving one to another project brings what it takes along into the check.
        _ = try await setup.fixture.automations.create(
            Automation(id: UUID(), name: "Landing", projectPath: Self.other, tools: ["other.box.exec"]),
            prompt: "Go."
        )
        let moved = await setup.call(
            AutomationMCPTools.automationSave,
            ["automation": "Landing", "project": .string(setup.project.project.name)],
            agent: setup.scratchAgent
        )
        #expect(moved.isError && moved.text.contains("other.box can't be used"), "\(moved.text)")
    }

    @Test("Binding names the automations of the project it takes a folder from, with Undo binding it back")
    func bindStopsOthers() async throws {
        let setup = try await setup()
        let store = setup.store
        let automations = setup.fixture.automations
        _ = try await automations.create(
            Automation(id: UUID(), name: "Morning logs", projectPath: Self.other, tools: ["shared.edge.exec"]),
            prompt: "Go."
        )
        _ = try await automations.create(
            Automation(id: UUID(), name: "Chat requests", tools: ["secret(shared.edge)"]),
            prompt: "Go."
        )
        _ = try await automations.create(
            Automation(id: UUID(), name: "Landing deploy", projectPath: setup.root, tools: ["shared.edge.exec"]),
            prompt: "Go."
        )
        let name = setup.project.project.name
        let morning = try #require(automations.entries.first { $0.displayName == "Morning logs" }?.automation)
        let chat = try #require(automations.entries.first { $0.displayName == "Chat requests" }?.automation)
        let own = try #require(automations.entries.first { $0.displayName == "Landing deploy" }?.automation)
        // Bound to no one: only the automation of no project takes it.
        #expect(store.stopReason(of: morning) == "shared.edge isn't bound to other")
        #expect(store.stopReason(of: own) == "shared.edge isn't bound to \(name)")
        #expect(store.stopReason(of: chat) == nil)
        try await store.bind(folder: "shared", to: ConnectionBinding(projects: [Self.other]), notifying: false)
        #expect(store.stopReason(of: morning) == nil)

        #expect(store.automations(stoppedBy: .none, of: .folder("shared")).map(\.name) == ["Morning logs"])
        #expect(store.automations(losing: "shared.edge", movingTo: "mine").map(\.name) == ["Morning logs"])
        #expect(store.automations(losing: "shared.edge", movingTo: nil).map(\.name) == ["Morning logs"])
        let binding = ConnectionBinding(projects: [setup.root + "/"])
        let losing = store.automations(stoppedBy: binding, of: .folder("shared")).map(\.name)
        #expect(losing == ["Morning logs"])

        let stopped = try await store.bind(folder: "shared", to: binding)
        #expect(stopped == ["Morning logs"])
        #expect(store.stopReason(of: morning) == "shared.edge is bound to \(name)")
        #expect(store.stopReason(of: own) == nil)
        #expect(store.stopReason(of: chat) == nil)

        let notice = try #require(setup.fixture.app.noticeCenter.stack(in: .settings).last)
        guard case .automation(.bound(let change)) = notice.content else {
            Issue.record("No notice of the binding: \(notice.content)")
            return
        }
        #expect(notice.content.bannerWords.title == "Bound shared to \(name)")
        #expect(change.was == ConnectionBinding(projects: [Self.other]))
        try await store.bind(folder: "shared", to: change.was, notifying: false)
        #expect(store.stopReason(of: morning) == nil)
        #expect(store.snapshot.bindings.folder("shared") == ConnectionBinding(projects: [Self.other]))
    }
}
