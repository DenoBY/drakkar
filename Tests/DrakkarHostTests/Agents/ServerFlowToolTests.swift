import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

/// The flow tools of a server's agent of a project: it reaches only its project's own flow, added to the default; a
/// change of it is proposed to the Mac while no other project has it, and a flow it creates is proposed as the
/// project's own while it has none.
@Suite("Flow tools of a server's agent")
struct ServerFlowToolTests {
    private static let rule = FlowLine(FlowPlace(kind: .rule, name: "tests-first"), text: "Write tests.")

    /// Default, Mine and Strict review, `shared` other projects' too.
    private static func copy(shared: Set<String> = []) -> FlowsCopy {
        FlowsCopy(
            flows: [
                Flow(slug: "default", name: "Default", lines: [rule]),
                Flow(slug: "mine", name: "Mine", lines: [rule]),
                Flow(slug: "strict", name: "Strict review", lines: [rule]),
            ],
            awaiting: [],
            defaultFlow: nil,
            shared: shared
        )
    }

    /// A server whose project has `own` for its own flow, the Mac's flows sent.
    private static func server(own: String?, shared: Set<String> = []) async throws -> ToolServer {
        let server = try await ToolServer()
        try await HostFlows(client: server.client).sync(copy(shared: shared))
        if let own {
            let storage = HostProjectPreferences(client: server.client, delay: .zero)
            let previous = ProjectPreferences(root: server.repository)
            var chosen = previous
            chosen.flow = own
            storage.keep(chosen, previous: previous)
            await storage.flush()
        }
        return server
    }

    private static func json(_ text: String) -> JSONValue {
        (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) ?? .null
    }

    /// The changes that wait for the Mac.
    private static func proposed(on server: ToolServer) async throws -> [FlowProposalChange] {
        try await HostFlows(client: server.client).proposals().map(\.change)
    }

    @Test("Without a flow of its own the list is empty; a flow it creates goes to the Mac as the project's own")
    func noOwnFlow() async throws {
        let server = try await Self.server(own: nil)
        let list = await server.call(FlowMCPTools.flowsList)
        #expect(Self.json(list.text)["flows"]?.arrayValue?.isEmpty == true, "\(list.text)")
        #expect(Self.json(list.text)["note"]?.stringValue == FlowToolAnswers.noOwnFlow)
        let get = await server.call(FlowMCPTools.flowGet)
        #expect(get.isError && get.text == FlowToolAnswers.noOwnFlow)
        let line = await server.call(FlowMCPTools.flowFileSave, #"{"flow":"default","path":"rules/tests-first.md"}"#)
        #expect(line.isError && line.text == FlowToolAnswers.noFlow("default"))

        let created = await server.call(FlowMCPTools.flowSave, #"{"action":"create","name":"Docs"}"#)
        #expect(!created.isError, "\(created.text)")
        #expect(Self.json(created.text)["waiting_for_mac"] == true)
        let proposals = try await HostFlows(client: server.client).proposals()
        #expect(proposals.map(\.change) == [.createFlow(name: "Docs")])
        // The Mac makes it the project's own: the proposal names the project.
        #expect(proposals.first?.workspace?.project == server.repository.path(percentEncoded: false))
        await server.finish()
    }

    @Test("Its own flow: read and changed through the Mac; Default, another flow and a second flow are refused")
    func ownFlow() async throws {
        let server = try await Self.server(own: "mine")
        let list = Self.json(await server.call(FlowMCPTools.flowsList).text)
        #expect(list["flows"]?.arrayValue?.compactMap { $0["flow"]?.stringValue } == ["mine"])
        #expect(list["flows"]?.arrayValue?.first?["shared"] == false)

        let saved = await server.call(FlowMCPTools.flowFileSave, #"{"path":"rules/tests-first.md","enabled":false}"#)
        #expect(!saved.isError, "\(saved.text)")
        for (tool, arguments) in [
            (FlowMCPTools.flowGet, #"{"flow":"strict"}"#),
            (FlowMCPTools.flowFileSave, #"{"flow":"strict","path":"rules/tests-first.md","enabled":false}"#),
            (FlowMCPTools.flowFileDelete, #"{"flow":"Default","path":"rules/tests-first.md"}"#),
            (FlowMCPTools.flowGroupSave, #"{"flow":"strict","name":"Planning"}"#),
            (FlowMCPTools.flowSave, #"{"action":"rename","flow":"strict","name":"Mine too"}"#),
            (FlowMCPTools.flowSave, #"{"action":"duplicate","flow":"default","name":"Copy"}"#),
        ] {
            let refused = await server.call(tool, arguments)
            #expect(refused.isError && refused.text.hasPrefix("Drakkar has no flow "), "\(tool) \(refused.text)")
            #expect(!refused.text.contains("Strict review") && !refused.text.contains("mine"), "\(refused.text)")
        }
        let second = await server.call(FlowMCPTools.flowSave, #"{"action":"create","name":"Docs"}"#)
        #expect(second.isError && second.text == FlowToolAnswers.hasOwnFlow("Mine"), "\(second.text)")
        let renamed = await server.call(FlowMCPTools.flowSave, #"{"action":"rename","flow":"mine","name":"Mine 2"}"#)
        #expect(!renamed.isError, "\(renamed.text)")

        let off = FlowFileArguments(path: Self.rule.id, enabled: false)
        #expect(
            try await Self.proposed(on: server) == [
                .saveFile(flow: "mine", file: off), .renameFlow(flow: "mine", name: "Mine 2"),
            ]
        )
        await server.finish()
    }

    @Test("Its own flow other projects have too: read, never changed")
    func sharedFlow() async throws {
        let server = try await Self.server(own: "mine", shared: ["mine"])
        let get = Self.json(await server.call(FlowMCPTools.flowGet).text)
        #expect(get["shared"] == true && get["flow"]?.stringValue == "mine")
        for (tool, arguments) in [
            (FlowMCPTools.flowFileSave, #"{"path":"rules/tests-first.md","enabled":false}"#),
            (FlowMCPTools.flowFileDelete, #"{"path":"rules/tests-first.md"}"#),
            (FlowMCPTools.flowGroupSave, #"{"name":"Planning"}"#),
            (FlowMCPTools.flowSave, #"{"action":"rename","flow":"mine","name":"Careful"}"#),
            (FlowMCPTools.flowSave, #"{"action":"duplicate","flow":"mine","name":"Copy"}"#),
        ] {
            let refused = await server.call(tool, arguments)
            #expect(refused.isError && refused.text == FlowToolAnswers.sharedFlow("Mine"), "\(tool) \(refused.text)")
        }
        #expect(try await Self.proposed(on: server).isEmpty)
        await server.finish()
    }

    @Test(
        "A tool of the release before answers what took its place and changes nothing",
        arguments: FlowMCPTools.replaced
    )
    func replacedTools(old: String, new: String) async throws {
        let server = try await Self.server(own: "mine")
        let answer = await server.call(old, #"{"id":"tests-first","enabled":false}"#)
        #expect(answer.isError && answer.text == FlowMCPTools.replacedBy(new), "\(answer.text)")
        #expect(try await Self.proposed(on: server).isEmpty)
        await server.finish()
    }

    @Test("With the Mac away new hooks are written file by file: a script goes to hooks that wait for the Mac")
    func filesAfterWaiting() async throws {
        let server = try await Self.server(own: "mine")
        let script = #"{"path":"claude/hooks/hi/hi.sh","text":"echo hi"}"#
        let early = await server.call(FlowMCPTools.flowFileSave, script)
        #expect(early.isError && early.text.hasPrefix("Save claude/hooks/hi/hook.json first"), "\(early.text)")
        let group = await server.call(FlowMCPTools.flowGroupSave, #"{"name":"Planning"}"#)
        #expect(!group.isError, "\(group.text)")
        let hooks = await server.call(
            FlowMCPTools.flowFileSave,
            #"{"path":"claude/hooks/hi/hook.json","name":"Hi","about":"Hi","group":"planning","text":"{\"hooks\":{}}"}"#
        )
        #expect(!hooks.isError, "\(hooks.text)")
        let added = await server.call(FlowMCPTools.flowFileSave, script)
        #expect(!added.isError, "\(added.text)")
        #expect(try await Self.proposed(on: server).count == 3)
        let gone = await server.call(FlowMCPTools.flowFileDelete, #"{"path":"claude/hooks/hi"}"#)
        #expect(!gone.isError, "\(gone.text)")
        let late = await server.call(FlowMCPTools.flowFileSave, script)
        #expect(late.isError, "\(late.text)")
        await server.finish()
    }

    @Test("A script whose #! names a program the server lacks is told to the Mac")
    func missingProgram() async throws {
        let server = try await ToolServer()
        let scripts = ["#!/bin/sh\n", "#!/no/such/python3 -I\n", "#!/usr/bin/env -S no-such-node --x\n", "plain\n"]
        let line = FlowLine(
            FlowPlace(agent: .claude, kind: .hook, name: "gate"),
            text: #"{"hooks": {}}"#,
            files: scripts.enumerated().map { FlowLineFile(path: "\($0)", data: Data($1.utf8)) }
        )
        let copy = FlowsCopy(flows: [Flow(slug: "a", name: "A", lines: [line])], awaiting: [], defaultFlow: nil)
        let missing = try await HostFlows(client: server.client).sync(copy)
        #expect(missing.map(\.program) == ["/no/such/python3", "no-such-node"])
        #expect(Set(missing.map(\.line)) == [FlowLineRef(flow: "a", line: line.id)])
        await server.finish()
    }

    @Test("The outputs of its flow tools name no other flow and no other project")
    func namesNothingElse() async throws {
        let server = try await Self.server(own: "mine")
        var outputs = await server.engine.toolList(forAgent: "main", agent: .impliedAgent).tools
            .filter { FlowMCPTools.names.contains($0.name) }.map(\.description)
        for (tool, arguments) in [
            (FlowMCPTools.flowsList, "{}"), (FlowMCPTools.flowGet, "{}"), (FlowMCPTools.flowGet, #"{"flow":"x"}"#),
            (FlowMCPTools.flowSave, #"{"action":"create","name":"New"}"#),
        ] {
            outputs.append(await server.call(tool, arguments).text)
        }
        for output in outputs {
            for word in ["Strict review", "\"strict\"", "\"default\"", "chosen_by"] {
                #expect(!output.contains(word), "\(word) in \(output)")
            }
        }
        await server.finish()
    }
}

extension HostEngine {
    /// Takes the pane `agentID` for an agent of Scratch, as its clean start in the Scratch folder does.
    func placeInScratch(_ agentID: String) {
        let scratch = adapters[.claude]?.setup?.scratch.path(percentEncoded: false)
        turns.startedInScratch(agentID, folder: scratch ?? NSTemporaryDirectory())
    }
}

/// `connection_list` of a server's agent of a project: only what is bound to its project, directly or through a folder;
/// of the agent of Scratch: every connection.
@Suite("Connections of a server's agent")
struct ServerConnectionToolTests {
    @Test("Bound to its project it is listed; bound to no one or to another project it is not, nor named")
    func listsOnlyItsProjects() async throws {
        let store = ConnectionStore(folder: nil, log: DrakkarLog.silent)
        let server = try await ToolServer(connections: store)
        let root = server.repository.path(percentEncoded: false)
        let secrets: [(String, ConnectionBinding)] = [
            ("OWN", ConnectionBinding(projects: [root])),
            ("ops.DB", ConnectionBinding(projects: [root + "/"])),
            ("FREE", ConnectionBinding()),
            ("ZEBRA_BILLING", ConnectionBinding(projects: ["/srv/zebra-billing"])),
        ]
        for (name, binding) in secrets {
            try await store.put(
                SyncedConnection(name: name, definition: ["name": .string(name), "kind": "secret"], binding: binding)
            )
        }
        let listed = await server.call(AutomationMCPTools.connectionList)
        #expect(!listed.isError, "\(listed.text)")
        let json = (try? JSONDecoder().decode(JSONValue.self, from: Data(listed.text.utf8))) ?? .null
        let names = json["connections"]?.arrayValue?.compactMap { $0["connection"]?.stringValue }
        #expect(names == ["OWN", "ops.DB"], "\(listed.text)")
        #expect(!listed.text.contains("FREE") && !listed.text.contains("zebra"), "\(listed.text)")
        // The catalog of its instructions says the same.
        let catalog = await server.engine.isolated {
            await $0.tools.connections.catalog(for: .project(root), on: $0).map(\.name)
        }
        let variables = (names ?? []).map { ConnectionCatalog.name($0, kind: .secret) }
        #expect(Set(catalog) == Set(variables), "\(catalog)")
        await server.finish()
    }

    @Test("An SSH connection lists its host, user, port and folder; one this Drakkar does not read is left out")
    func listsWhatItReads() async throws {
        let store = ConnectionStore(folder: nil, log: DrakkarLog.silent)
        let server = try await ToolServer(connections: store)
        let binding = ConnectionBinding(projects: [server.repository.path(percentEncoded: false)])
        let ssh: JSONValue = ["name": "ops.web", "kind": "ssh", "host": "198.51.100.2", "user": "deploy"]
        try await store.put(SyncedConnection(name: "ops.web", definition: ssh, binding: binding))
        let unknown: JSONValue = ["name": "ftp", "kind": "ftp", "host": "198.51.100.3"]
        try await store.put(SyncedConnection(name: "ftp", definition: unknown, binding: binding))
        let listed = await server.call(AutomationMCPTools.connectionList)
        let json = (try? JSONDecoder().decode(JSONValue.self, from: Data(listed.text.utf8))) ?? .null
        let items = json["connections"]?.arrayValue ?? []
        #expect(items.count == 1, "\(listed.text)")
        let web = try #require(items.first)
        #expect(web["connection"]?.stringValue == "ops.web" && web["kind"]?.stringValue == "ssh")
        #expect(web["folder"]?.stringValue == "ops" && web["host"]?.stringValue == "198.51.100.2")
        #expect(web["user"]?.stringValue == "deploy" && web["port"]?.intValue == 22, "\(listed.text)")
        #expect(web["tools"]?.arrayValue?.isEmpty == false, "\(listed.text)")
        await server.finish()
    }

    @Test("Scratch lists and calls every connection, one bound only to a project too; of one not there, it is told")
    func scratchReachesEvery() async throws {
        let store = ConnectionStore(folder: nil, log: DrakkarLog.silent)
        let server = try await ToolServer(connections: store)
        let root = server.repository.path(percentEncoded: false)
        let secrets: [(String, ConnectionBinding)] = [
            ("OWN", ConnectionBinding(projects: [root])),
            ("FREE", ConnectionBinding()),
            ("ZEBRA_BILLING", ConnectionBinding(projects: ["/srv/zebra-billing"])),
            ("ANTHROPIC_API_KEY", ConnectionBinding()),
        ]
        for (name, binding) in secrets {
            try await store.put(
                SyncedConnection(name: name, definition: ["name": .string(name), "kind": "secret"], binding: binding)
            )
        }
        await server.engine.placeInScratch("pane-scratch")
        let listed = await server.call(AutomationMCPTools.connectionList, as: "pane-scratch")
        #expect(!listed.isError, "\(listed.text)")
        let json = (try? JSONDecoder().decode(JSONValue.self, from: Data(listed.text.utf8))) ?? .null
        let names = json["connections"]?.arrayValue?.compactMap { $0["connection"]?.stringValue } ?? []
        #expect(Set(names) == Set(secrets.map(\.0)), "\(listed.text)")
        // Its instructions name what is in its environment: not a secret of its sign-in.
        let catalog = await server.engine.isolated {
            await $0.tools.connections.catalog(for: .scratch, on: $0).map(\.name)
        }
        #expect(Set(catalog) == ["OWN", "FREE", "ZEBRA_BILLING"], "\(catalog)")

        let zebra = #"{"connection":"ZEBRA_BILLING","tool":"x"}"#
        let called = await server.call(AutomationMCPTools.connectionCall, zebra, as: "pane-scratch")
        #expect(called.isError && called.text.hasPrefix("ZEBRA_BILLING is a plain secret"), "\(called.text)")
        let nope = #"{"connection":"NOPE","tool":"x"}"#
        let missing = await server.call(AutomationMCPTools.connectionCall, nope, as: "pane-scratch")
        #expect(missing.isError && missing.text == "There is no connection NOPE here.", "\(missing.text)")
        let own = await server.call(AutomationMCPTools.connectionCall, zebra)
        #expect(own.text.hasPrefix("ZEBRA_BILLING is not one of this project's connections"), "\(own.text)")
        await server.finish()
    }
}
