import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarState

/// The automation and connection tools for agents of a project, of its workspace and of Scratch, on a real data folder.
@Suite("Automation tools", .serialized, .hangGuard)
@MainActor
struct AutomationToolBrokerTests {

    @Test(
        "automation_guide tells the agent writing a prompt that problems go in the fields of tasks, not inside body",
        arguments: [false, true]
    )
    func guideNamesReportFields(inScratch: Bool) throws {
        let guide = AutomationGuide.guide(inScratch: inScratch)
        for word in [
            "`body`", "`tasks`", "`group`", "`severity`", "`urgent`", "`high`", "`normal`", "`tag`", "`summary`",
            "`solution`", "`detail`", "`repositories`", "`tasks_at_once`", "Allow", "`tasks_cut`", "`task_count`",
        ] {
            #expect(guide.contains(word), "\(word)")
        }
        #expect(guide.contains("you, the agent") || guide.contains("You, the agent"))
        #expect(!guide.lowercased().contains("claude"))
        #expect(!guide.contains("`plan`"))
    }

    @Test("Each automation tool says what it does in one line and sends the agent to automation_guide")
    func toolsPointToGuide() throws {
        let tools = Dictionary(
            uniqueKeysWithValues: AutomationMCPTools.definitions().map { ($0.name, $0.description) }
        )
        for name in [
            AutomationMCPTools.automationSave, AutomationMCPTools.automationList, AutomationMCPTools.automationRun,
            AutomationMCPTools.automationResult, AutomationMCPTools.automationRuns,
        ] {
            let description = try #require(tools[name])
            #expect(description.hasSuffix(" Read automation_guide first."), "\(name)")
            #expect(description.components(separatedBy: ". ").count == 2, "\(name): \(description)")
            #expect(!description.lowercased().contains("plan"), "\(name)")
        }
        #expect(tools[AutomationMCPTools.automationGuide] != nil)
    }

    @Test("automation_guide gives the guide to a project's agent and to Scratch's, and their instructions name it")
    func guideTool() async throws {
        let setup = try await setup()
        let agents = [(setup.mainAgent, false), (setup.workspaceAgent, false), (setup.scratchAgent, true)]
        for (agent, inScratch) in agents {
            #expect(await setup.names(of: agent).contains(AutomationMCPTools.automationGuide))
            let result = await setup.call(AutomationMCPTools.automationGuide, agent: agent)
            #expect(!result.isError, "\(result.text)")
            #expect(result.text == AutomationGuide.guide(inScratch: inScratch))
            let instructions = await setup.tools.instructions(forAgent: agent)
            #expect(instructions?.contains("Before saving an automation, read automation_guide.") == true)
        }
        let stray = await setup.call(AutomationMCPTools.automationGuide, ["x": 1], agent: setup.mainAgent)
        #expect(stray.isError && stray.text.contains("takes none"))
    }

    @Test("tasks_at_once is 1 to 10: a value outside is refused, 5 goes to the file, 3 stays out of it")
    func tasksAtOnce() async throws {
        let setup = try await setup()
        for bad: JSONValue in [0, 11, 2.5, "5"] {
            let result = await setup.save("Bad", agent: setup.mainAgent, ["tasks_at_once": bad])
            #expect(result.isError && result.text.contains("tasks_at_once"), "\(bad): \(result.text)")
        }
        #expect(setup.fixture.automations.entries.isEmpty)

        let five = await setup.save("Five", agent: setup.mainAgent, ["tasks_at_once": 5])
        #expect(!five.isError, "\(five.text)")
        let entry = try setup.entry(named: "Five")
        #expect(entry.automation?.tasksAtOnce == 5)
        let file = entry.folder.appending(path: Automation.fileName)
        let written = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file))
        #expect(written["tasks_at_once"]?.intValue == 5)
        let listed = try json(await setup.call(AutomationMCPTools.automationList, agent: setup.mainAgent))
        #expect(listed["automations"]?.arrayValue?.first?["tasks_at_once"]?.intValue == 5)

        let three = await setup.call(
            AutomationMCPTools.automationSave,
            ["automation": "Five", "tasks_at_once": 3],
            agent: setup.mainAgent
        )
        #expect(!three.isError, "\(three.text)")
        #expect(try setup.entry(named: "Five").automation?.tasksAtOnce == 3)
        let rewritten = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file))
        #expect(rewritten["tasks_at_once"] == nil)
        #expect(rewritten["name"]?.stringValue == "Five")
    }
    @Test("automation_save takes the main agent for a new automation, checks tools by agent and drops another's model")
    func saveWithAgent() async throws {
        let setup = try await setup()
        var settings = setup.fixture.app.settings
        settings.chosenMainAgent = .codex
        await setup.fixture.app.appSettings.save(settings)
        let agent = setup.mainAgent
        #expect(!(await setup.save("Fresh", agent: agent, ["tools": ["bash", "network"]])).isError)
        #expect(try setup.entry(named: "Fresh").automation?.agent == .codex)
        let foreign = await setup.save("Foreign", agent: agent, ["tools": ["web-fetch"]])
        #expect(foreign.isError && foreign.text.hasPrefix("web-fetch is not a tool of codex"), "\(foreign.text)")
        let opened = await setup.save("Opened", agent: agent, ["agent": "claude", "tools": ["network"]])
        #expect(opened.isError && opened.text.hasPrefix("network is not a tool of claude"), "\(opened.text)")

        #expect(!(await setup.save("Theirs", agent: agent, ["agent": "claude", "model": "sonnet"])).isError)
        let changed = await setup.call(
            AutomationMCPTools.automationSave,
            ["automation": "Theirs", "agent": "codex"],
            agent: agent
        )
        #expect(!changed.isError, "\(changed.text)")
        let theirs = try #require(try setup.entry(named: "Theirs").automation)
        #expect(theirs.agent == .codex && theirs.model == nil)
    }

    private struct Setup {
        let fixture: AutomationsFixture
        let project: ProjectStore
        let tools: DrakkarTools
        /// The agent in the main checkout.
        let mainAgent: String
        /// The agent in workspace `ws-3`.
        let workspaceAgent: String
        /// The agent of Scratch.
        let scratchAgent: String

        var root: String { fixture.harness.root.path(percentEncoded: false).trimmingSuffix("/") }

        func call(_ tool: String, _ arguments: [String: JSONValue] = [:], agent: String) async -> MCPToolResult {
            await tools.call(tool: tool, arguments: arguments, agentID: agent)
        }

        func names(of agent: String) async -> Set<String> {
            Set(await tools.tools(forAgent: agent).map(\.name))
        }

        func listed(by agent: String) async throws -> [String] {
            let result = await call(AutomationMCPTools.automationList, agent: agent)
            #expect(!result.isError, "\(result.text)")
            let json = try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
            return try #require(json["automations"]?.arrayValue).compactMap { $0["name"]?.stringValue }
        }

        func entry(named name: String) throws -> AutomationEntry {
            try #require(fixture.automations.entries.first { $0.displayName == name })
        }

        /// A new automation from `agent`, by the tool.
        func save(_ name: String, agent: String, _ more: [String: JSONValue] = [:]) async -> MCPToolResult {
            let base: [String: JSONValue] = ["name": .string(name), "prompt": "Read the logs."]
            return await call(AutomationMCPTools.automationSave, base.merging(more) { $1 }, agent: agent)
        }
    }

    private func setup() async throws -> Setup {
        let fixture = try AutomationsFixture(repository: FakeRepository(workspaces: ["ws-3"]))
        let project = await fixture.harness.open()
        let main = try #require(
            project.tabState.addTab(in: project.main.path, kind: .claude, start: nil).orderedPanes.first
        )
        let workspace = try #require(project.workspaces.first { !$0.isMain })
        let own = try #require(
            project.tabState.addTab(in: workspace.path, kind: .claude, start: nil).orderedPanes.first
        )
        let scratch = try #require(await fixture.harness.scratchAgent())
        return Setup(
            fixture: fixture,
            project: project,
            tools: DrakkarTools(app: fixture.app),
            mainAgent: main.agentID,
            workspaceAgent: own.agentID,
            scratchAgent: scratch
        )
    }

    private func json(_ result: MCPToolResult) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
    }

    @Test("Scratch neither sees nor can call the tools of workspaces; a project's agent has them all")
    func scratchHasNoWorkspaceTools() async throws {
        let setup = try await setup()
        let scratch = await setup.names(of: setup.scratchAgent)
        let flowTools = FlowMCPTools.names.subtracting(FlowMCPTools.replaced.keys)
        #expect(scratch == flowTools.union(BacklogMCPTools.names).union(AutomationMCPTools.names))
        #expect(scratch.isDisjoint(with: DrakkarMCPTools.names))
        #expect(scratch.isDisjoint(with: WorkspaceSettingsMCPTools.names))

        for tool in DrakkarMCPTools.names.union(WorkspaceSettingsMCPTools.names) {
            let result = await setup.call(tool, agent: setup.scratchAgent)
            #expect(result.isError && result.text.contains("isn't for you"), "\(tool): \(result.text)")
        }
        let tasks: JSONValue = [["name": "login-form", "type": "feature", "prompt": "Do it."]]
        let before = setup.project.workspaces.count
        let create = await setup.call(DrakkarMCPTools.createWorkspaces, ["tasks": tasks], agent: setup.scratchAgent)
        #expect(create.isError)
        #expect(setup.project.workspaces.count == before)

        let main = await setup.names(of: setup.mainAgent)
        #expect(main.isSuperset(of: DrakkarMCPTools.names.union(WorkspaceSettingsMCPTools.names)))
        #expect(main.isSuperset(of: AutomationMCPTools.names))
        let instructions = await setup.tools.instructions(forAgent: setup.scratchAgent)
        #expect(instructions?.contains("in Scratch") == true)
    }

    @Test("An agent deletes its project's connection nothing uses; one in use is refused, naming its project's users")
    func deletesConnection() async throws {
        let setup = try await setup()
        let store = setup.fixture.connections
        let config = ConnectionsConfig(folder: setup.fixture.support, keychain: setup.fixture.keychain)
        let own = ConnectionBinding(projects: [setup.root])
        for name in ["UNUSED", "USED", "SHARED", "FREE"] {
            try await config.editFile(try Connection.secret(name: name))
        }
        try await config.bind(connection: "UNUSED", to: own)
        try await config.bind(connection: "USED", to: own)
        let sharedBinding = ConnectionBinding(projects: [setup.root, "/Users/dev/Projects/zebra"])
        try await config.bind(connection: "SHARED", to: sharedBinding)
        try await config.allow("UNUSED", shown: try Connection.secret(name: "UNUSED"))
        await store.refresh()
        _ = try await setup.fixture.automations.create(
            Automation(id: UUID(), name: "Morning", projectPath: setup.root, tools: ["secret(USED)"]),
            prompt: "Go."
        )
        for name in ["Evening", "Night"] {
            _ = try await setup.fixture.automations.create(
                Automation(id: UUID(), name: name, projectPath: "/Users/dev/Projects/zebra", tools: ["secret(USED)"]),
                prompt: "Go."
            )
        }

        let unknown = await setup.call(AutomationMCPTools.connectionDelete, ["name": "NOPE"], agent: setup.mainAgent)
        #expect(unknown.isError)
        // Bound to no one: not there for an agent of a project.
        let unbound = await setup.call(AutomationMCPTools.connectionDelete, ["name": "FREE"], agent: setup.mainAgent)
        #expect(unbound.isError && unbound.text == "There is no such connection: connection_list shows them.")
        let shared = await setup.call(AutomationMCPTools.connectionDelete, ["name": "SHARED"], agent: setup.mainAgent)
        #expect(
            shared.isError
                && shared.text
                    == "SHARED is shared beyond this project: only the user changes it, in Settings › Connections.",
            "\(shared.text)"
        )
        let used = await setup.call(AutomationMCPTools.connectionDelete, ["name": "USED"], agent: setup.mainAgent)
        #expect(used.isError && used.text.hasPrefix("USED is used by Morning, 2 automations of other"), "\(used.text)")
        #expect(!used.text.contains("Evening") && !used.text.contains("zebra"), "\(used.text)")
        let all = await setup.call(AutomationMCPTools.connectionDelete, ["name": "USED"], agent: setup.scratchAgent)
        #expect(["Morning", "Evening", "Night"].allSatisfy { all.text.contains($0) }, "\(all.text)")
        #expect(store.entry(named: "USED") != nil && store.entry(named: "SHARED") != nil)
        let free = await setup.call(AutomationMCPTools.connectionDelete, ["name": "UNUSED"], agent: setup.mainAgent)
        #expect(!free.isError, "\(free.text)")
        let asked = try #require(await eventuallyRead { store.snapshot.shownRequest(about: "UNUSED") })
        #expect(asked.request.author.place == "\(setup.project.project.name) · main")
        #expect(store.entry(named: "UNUSED")?.allowed != nil && !store.canUndoDelete("UNUSED"))
        try await store.allow(asked)
        #expect(await eventually { store.entry(named: "UNUSED") == nil && store.canUndoDelete("UNUSED") })
        let center = setup.fixture.app.noticeCenter
        let notices =
            center.history + center.stack(in: .settings)
            + setup.fixture.app.appWindows.windows.flatMap { center.stack(in: .project($0.id)) }
        let told = notices.contains { notice in
            if case .automation(.connectionDeleted("UNUSED", _)) = notice.content { true } else { false }
        }
        #expect(told)
        try await store.undoDelete("UNUSED")
        #expect(store.entry(named: "UNUSED")?.allowed != nil && !store.snapshot.waits("UNUSED"))
    }

    @Test("Scratch lists and calls a connection bound only to another project; of one there is not, it is told so")
    func scratchReachesEveryConnection() async throws {
        let setup = try await setup()
        let store = setup.fixture.connections
        try await store.save(try Connection.secret(name: "ZEBRA_TOKEN"), replacing: nil)
        let zebra = ConnectionBinding(projects: ["/Users/dev/Projects/zebra"])
        try await store.bind(connection: "ZEBRA_TOKEN", to: zebra, notifying: false)

        let listed = await setup.call(AutomationMCPTools.connectionList, agent: setup.scratchAgent)
        let names = try json(listed)["connections"]?.arrayValue?.compactMap { $0["connection"]?.stringValue }
        #expect(names == ["ZEBRA_TOKEN"], "\(listed.text)")
        let call: [String: JSONValue] = ["connection": "ZEBRA_TOKEN", "tool": "x"]
        let called = await setup.call(AutomationMCPTools.connectionCall, call, agent: setup.scratchAgent)
        #expect(called.isError && called.text.contains("$ZEBRA_TOKEN"), "\(called.text)")
        let nope: [String: JSONValue] = ["connection": "NOPE", "tool": "x"]
        let missing = await setup.call(AutomationMCPTools.connectionCall, nope, agent: setup.scratchAgent)
        #expect(missing.isError && missing.text == "There is no connection NOPE here.", "\(missing.text)")

        let own = await setup.call(AutomationMCPTools.connectionCall, call, agent: setup.mainAgent)
        #expect(own.text == "ZEBRA_TOKEN is not one of this project's connections: connection_list shows them.")
    }

    @Test("A pane Drakkar does not know gets no tools and an error from every tool")
    func unknownPane() async throws {
        let setup = try await setup()
        #expect(await setup.tools.tools(forAgent: "pane-x").isEmpty)
        for tool in AutomationMCPTools.names.union(BacklogMCPTools.names).union(DrakkarMCPTools.names) {
            let result = await setup.call(tool, ["name": "x", "kind": "secret"], agent: "pane-x")
            #expect(result.isError && result.text.contains("no pane pane-x"), "\(tool): \(result.text)")
        }
        #expect(setup.fixture.automations.entries.isEmpty)
    }

    @Test("A project's agent sees only its project's automations: not another project's, not one with no project")
    func projectSeesItsOwn() async throws {
        let setup = try await setup()
        let fixture = setup.fixture
        try await fixture.create("Mine", projectPath: setup.root)
        let theirs = try await fixture.create("Theirs", projectPath: "/Users/dev/Projects/other")
        try await fixture.create("Nobody's")

        #expect(try await setup.listed(by: setup.mainAgent) == ["Mine"])

        for tool in [
            AutomationMCPTools.automationRun, AutomationMCPTools.automationResult, AutomationMCPTools.automationRuns,
        ] {
            for name in ["Theirs", "Nobody's"] {
                let result = await setup.call(tool, ["automation": .string(name)], agent: setup.mainAgent)
                #expect(result.isError && result.text.contains("No automation \(name)"), "\(result.text)")
            }
        }
        let change = await setup.call(
            AutomationMCPTools.automationSave,
            ["automation": "Theirs", "prompt": "Delete it all."],
            agent: setup.mainAgent
        )
        #expect(change.isError)
        #expect(try setup.entry(named: "Theirs").hash == theirs.hash)
        #expect(fixture.requests.pending().isEmpty)

        let moved = await setup.save("Elsewhere", agent: setup.mainAgent, ["project": "/Users/dev/Projects/other"])
        #expect(moved.isError && moved.text.contains("leave out `project`"))
    }

    @Test("A workspace's agent sees its project's automations and saves to the folder on this Mac, not its branch")
    func workspaceSeesItsProject() async throws {
        let setup = try await setup()
        try await setup.fixture.create("Mine", projectPath: setup.root)
        try await setup.fixture.create("Theirs", projectPath: "/Users/dev/Projects/other")
        #expect(try await setup.listed(by: setup.workspaceAgent) == ["Mine"])

        let saved = await setup.save("From a workspace", agent: setup.workspaceAgent)
        #expect(!saved.isError, "\(saved.text)")
        #expect(saved.text.contains("not in your branch"))
        let entry = try setup.entry(named: "From a workspace")
        #expect(entry.automation?.projectPath == setup.root)
        #expect(
            entry.folder.path(percentEncoded: false).hasPrefix(setup.fixture.support.url.path(percentEncoded: false))
        )
        #expect(entry.allowRequest != nil)
        #expect(try await setup.listed(by: setup.mainAgent).contains("From a workspace"))
    }

    @Test("Scratch sees every automation and names a project for one by the list; an unknown project is refused")
    func scratchSeesAll() async throws {
        let setup = try await setup()
        try await setup.fixture.create("Mine", projectPath: setup.root)
        try await setup.fixture.create("Theirs", projectPath: "/Users/dev/Projects/other")
        try await setup.fixture.create("Nobody's")
        #expect(Set(try await setup.listed(by: setup.scratchAgent)) == ["Mine", "Theirs", "Nobody's"])

        let free = await setup.save("Free", agent: setup.scratchAgent)
        #expect(!free.isError, "\(free.text)")
        #expect(try setup.entry(named: "Free").automation?.projectPath == nil)

        let name = setup.project.project.name
        let placed = await setup.save("Placed", agent: setup.scratchAgent, ["project": .string(name)])
        #expect(!placed.isError, "\(placed.text)")
        #expect(try setup.entry(named: "Placed").automation?.projectPath == setup.root)
        #expect(try await setup.listed(by: setup.mainAgent).contains("Placed"))

        let unknown = await setup.save("Lost", agent: setup.scratchAgent, ["project": "no-such-project"])
        #expect(unknown.isError && unknown.text.contains("no project no-such-project"))
    }

    @Test("Scratch's change to a server's automation is refused: nothing changes there or on this Mac")
    func scratchServerRowRefused() async throws {
        let setup = try await setup()
        let server = try InboxMachinesTests.Server(base: setup.fixture.base)
        let client = try await server.client()
        let theirs = try await HostAutomations(client: client)
            .create(Automation(id: UUID(), name: "Disk watch"), prompt: "Look.")
        setup.fixture.automations.syncServers(
            reached: [server.id: ("dev-1", client)],
            known: [server.id: "dev-1"],
            cached: [:]
        )
        let key = AutomationsStore.rowKey(theirs.slug, on: server.id)
        #expect(await eventually { setup.fixture.automations.entry(slug: key) != nil })

        let result = await setup.call(
            AutomationMCPTools.automationSave,
            ["automation": .string(key), "prompt": "Look harder."],
            agent: setup.scratchAgent
        )
        #expect(result.isError && result.text.contains("runs on dev-1"), "\(result.text)")
        #expect(result.text.contains("you, the agent"))
        #expect(await HostAutomations(client: client).list().first?.hash == theirs.hash)
        #expect(await setup.fixture.automations.services?.store.list().isEmpty == true)
        await client.disconnect()
    }

    @Test("A row's models are those the program of its machine told; Drakkar's own list stands where none did")
    func modelsOfMachine() async throws {
        let setup = try await setup()
        let automations = setup.fixture.automations
        let newer = [AgentModel(id: "fake-9", label: "Fake 9")]
        let server = try InboxMachinesTests.Server(
            base: setup.fixture.base,
            agent: .claude.beside(FakeHostAdapter(toldModels: newer))
        )
        let client = try await server.client()
        let theirs = try await HostAutomations(client: client)
            .create(Automation(id: UUID(), name: "Disk watch"), prompt: "Look.")
        automations.syncServers(
            reached: [server.id: ("dev-1", client)],
            known: [server.id: "dev-1"],
            cached: [:]
        )
        let row = AutomationsStore.rowKey(theirs.slug, on: server.id)
        #expect(await eventually { automations.entry(slug: row) != nil })
        #expect(automations.models(of: .fake, forRow: row) == AgentKind.fake.models)
        for agent in [AgentKind.fake, .claude] { await automations.readModels(of: agent, forRow: row) }
        await automations.readModels(of: .fake, forRow: "mine")
        #expect(automations.models(of: .fake, forRow: row) == newer)
        #expect(automations.models(of: .fake, forRow: "mine") == AgentKind.fake.models)
        #expect(automations.models(of: .claude, forRow: row) == AgentKind.claude.models)
        await client.disconnect()
    }

    @Test("What an agent creates or changes waits for Allow, without a tick; its skills and scripts come with it")
    func savesWait() async throws {
        let setup = try await setup()
        let files: JSONValue = [
            ["path": "skills/read-logs/SKILL.md", "text": "---\nname: read-logs\n---\nRead."],
            ["path": "check.sh", "text": "#!/bin/sh\nexit 0\n", "executable": true],
        ]
        let created = await setup.save(
            "Morning logs",
            agent: setup.mainAgent,
            [
                "when": ["kind": "day", "time": "08:00"], "files": files, "run_first": "check.sh",
                "tools": ["logs.search"],
            ]
        )
        #expect(!created.isError, "\(created.text)")
        let answer = try json(created)
        #expect(answer["waits_for_allow"]?.boolValue == true && answer["created"]?.boolValue == true)
        let new = try setup.entry(named: "Morning logs")
        #expect(new.isEnabled == false)
        #expect(new.allowRequest?.isNewAutomation == true)
        #expect(new.automation?.schedule == .daily(try #require(AutomationTime(hour: 8, minute: 0))))
        #expect(new.allowRequest?.runs.map(\.item.value).contains("logs.search") == true)
        let rows = try await setup.fixture.automations.files(of: new.slug)
        #expect(rows.contains(AutomationFileRow(path: "check.sh", isExecutable: true)))
        #expect(rows.map(\.path).contains("skills/read-logs/SKILL.md"))

        let request = try #require(new.allowRequest)
        try await setup.fixture.automations.allow(new.slug, shown: request.hash)
        #expect(try setup.entry(named: "Morning logs").isRunnable)

        let same = await setup.call(
            AutomationMCPTools.automationSave,
            ["automation": .string(new.slug)],
            agent: setup.mainAgent
        )
        #expect(try json(same)["waits_for_allow"]?.boolValue == false)
        let changed = await setup.call(
            AutomationMCPTools.automationSave,
            ["automation": "Morning logs", "prompt": "Read them twice.", "run_first": .null],
            agent: setup.mainAgent
        )
        #expect(try json(changed)["waits_for_allow"]?.boolValue == true)
        let waiting = try setup.entry(named: "Morning logs")
        #expect(waiting.isRunnable && waiting.automation?.runFirst == "check.sh")
        let asked = try #require(waiting.asked)
        #expect(asked.automation.runFirst == nil && asked.request.changes.map(\.path).contains("PROMPT.md"))
        #expect(asked.author.place == "\(setup.project.project.name) · main")

        let run = await setup.call(
            AutomationMCPTools.automationRun,
            ["automation": "Morning logs"],
            agent: setup.mainAgent
        )
        #expect(!run.isError && run.text.contains("your change still waits"), "\(run.text)")
        let listed = await setup.call(AutomationMCPTools.automationList, agent: setup.mainAgent)
        let item = try json(listed)["automations"]?.arrayValue?.first
        #expect(item?["state"] == "ready" && item?["run_first"] == "check.sh")
        let change = item?["change_waiting_for_allow"]
        #expect(change?["run_first"] == nil && change?["files"] == [["path": "PROMPT.md", "change": "changed"]])
    }

    @Test("A second save goes on from the first; a name asked for is taken; only a new request is told of")
    func savesOnTop() async throws {
        let setup = try await setup()
        let works = try await setup.fixture.create("Morning logs", projectPath: setup.root)
        func save(_ arguments: [String: JSONValue]) async -> MCPToolResult {
            let named: [String: JSONValue] = ["automation": .string(works.slug)]
            return await setup.call(
                AutomationMCPTools.automationSave,
                named.merging(arguments) { $1 },
                agent: setup.mainAgent
            )
        }
        #expect(!(await save(["name": "Evening logs", "prompt": "One."])).isError)
        let first = try #require(setup.fixture.automations.entry(slug: works.slug)?.asked)
        let second = await save(["model": "opus"])
        #expect(second.text.contains("Not changed yet"), "\(second.text)")
        let entry = try #require(setup.fixture.automations.entry(slug: works.slug))
        let asked = try #require(entry.asked)
        #expect(asked.id != first.id && asked.automation.name == "Evening logs" && asked.automation.model == "opus")
        #expect(asked.texts.first?.added == ["One."] && entry.hash == works.hash)
        let taken = await setup.save("Evening logs", agent: setup.mainAgent)
        #expect(taken.isError && taken.text.contains("already an automation named Evening logs"), "\(taken.text)")

        await setup.fixture.automations.refresh()
        let center = setup.fixture.app.noticeCenter
        let notices =
            (center.history + setup.fixture.app.appWindows.windows.flatMap { center.stack(in: .project($0.id)) })
            .compactMap { if case .agentRequest(let notice) = $0.content { notice } else { nil } }
        #expect(notices.filter { $0.id == asked.id }.count == 1)
        let changes = center.firstNotice { if case .automation(.changed) = $0 { true } else { false } }
        #expect(changes == nil)

        let notice = try #require(notices.first { $0.id == asked.id })
        #expect(setup.fixture.app.waits(notice))
        await setup.fixture.app.decline(notice)
        #expect(setup.fixture.automations.entry(slug: works.slug)?.asked == nil && !setup.fixture.app.waits(notice))
    }

    @Test("Bad saves change nothing: a file in data/, the settings' file, a bad schedule, a taken name, a stray field")
    func badSaves() async throws {
        let setup = try await setup()
        let refused: [[String: JSONValue]] = [
            ["files": [["path": "data/run.sh", "text": "x"]]],
            ["files": [["path": "../out.sh", "text": "x"]]],
            ["files": [["path": "automation.json", "text": "{}"]]],
            ["files": [["path": "Automation.json", "text": "{}"]]],
            ["delete_files": ["AUTOMATION.JSON"]],
            ["when": ["kind": "sometimes"]],
            ["agent": "shell"],
        ]
        for more in refused {
            let result = await setup.save("Bad", agent: setup.mainAgent, more)
            #expect(result.isError, "\(more): \(result.text)")
        }
        #expect(setup.fixture.automations.entries.isEmpty)
        #expect(
            await setup.call(AutomationMCPTools.automationSave, ["name": "No prompt"], agent: setup.mainAgent).isError
        )

        _ = await setup.save("Taken", agent: setup.mainAgent)
        let again = await setup.save("Taken", agent: setup.mainAgent)
        #expect(again.isError && again.text.contains("already an automation named Taken"))
    }

    @Test("Tools that would turn nothing on are refused by name; ones saved before don't stop saving other fields")
    func badTools() async throws {
        let setup = try await setup()
        let refused: [(tools: JSONValue, says: String)] = [
            (["bash(git log; rm x)"], "bash(git log; rm x): the command must not hold"),
            (["bash()"], "bash(): the command names no command"),
            (["bash(git log\ntouch x)"], "the command must be one line"),
            (["bash( git log)"], "must not start or end with a space"),
            (["bash", "bash(git log)"], "either bash or bash(<command>)"),
            (["logs.search", "websearch"], "websearch is not a tool"),
        ]
        for (tools, says) in refused {
            let result = await setup.save("Bad", agent: setup.mainAgent, ["tools": tools])
            #expect(result.isError && result.text.contains(says), "\(tools): \(result.text)")
        }
        #expect(setup.fixture.automations.entries.isEmpty)

        let tools: JSONValue = ["bash(git log)", "bash(git show)", "web-search", "web-fetch", "subagents", "logs.x"]
        let good = await setup.save("Good", agent: setup.mainAgent, ["tools": tools])
        #expect(!good.isError, "\(good.text)")
        #expect(try setup.entry(named: "Good").automation?.tools.count == 6)

        let old = try await setup.fixture.create("Old", projectPath: setup.root, tools: ["websearch", "bash"])
        let renamed = await setup.call(
            AutomationMCPTools.automationSave,
            ["automation": .string(old.slug), "name": "Older"],
            agent: setup.mainAgent
        )
        #expect(!renamed.isError, "\(renamed.text)")
        let asked = setup.fixture.automations.entry(slug: old.slug)?.asked?.automation
        #expect(asked?.name == "Older" && asked?.tools == ["websearch", "bash"])
    }

    @Test("automation_run refuses before Allow and asks for nothing; after Allow it asks for the run")
    func runBeforeAllow() async throws {
        let setup = try await setup()
        _ = await setup.save("Morning logs", agent: setup.mainAgent)
        let refused = await setup.call(
            AutomationMCPTools.automationRun,
            ["automation": "Morning logs"],
            agent: setup.mainAgent
        )
        #expect(refused.isError && refused.text.contains("waits for the user's Allow"), "\(refused.text)")
        #expect(setup.fixture.requests.pending().isEmpty)
        #expect(setup.fixture.processes.requests.isEmpty)

        let entry = try setup.entry(named: "Morning logs")
        let id = try #require(entry.automation?.id)
        try await setup.fixture.automations.allow(entry.slug, shown: try #require(entry.allowRequest?.hash))
        let run = await setup.call(
            AutomationMCPTools.automationRun,
            ["automation": "Morning logs"],
            agent: setup.mainAgent
        )
        #expect(!run.isError, "\(run.text)")
        #expect(setup.fixture.requests.pending().contains { $0.action == .runNow(automationID: id) })
    }

    @Test("automation_result reads the last run with what it reported; none says so")
    func result() async throws {
        let setup = try await setup()
        let entry = try await setup.fixture.create("Morning logs", projectPath: setup.root)
        let id = try #require(entry.automation?.id)
        let none = await setup.call(
            AutomationMCPTools.automationResult,
            ["automation": "Morning logs"],
            agent: setup.mainAgent
        )
        #expect(try json(none)["runs"]?.intValue == 0)

        let run = AutomationRun(
            id: UUID(),
            automationID: id,
            status: .failed,
            startedAt: Date(),
            finishedAt: Date(),
            permissionDenials: ["logs.search"],
            reason: "It fell over."
        )
        try setup.fixture.runs.write(run)
        let read = await setup.call(
            AutomationMCPTools.automationResult,
            ["automation": "Morning logs"],
            agent: setup.mainAgent
        )
        let last = try json(read)["last_run"]
        #expect(last?["status"]?.stringValue == "failed" && last?["reason"]?.stringValue == "It fell over.")
        #expect(last?["tools_refused"] == ["logs.search"])
        #expect(last?["tasks"] == nil)

        setup.fixture.inbox.add(
            InboxItem(
                id: UUID(),
                automationID: id,
                automationName: "Morning logs",
                runID: run.id,
                createdAt: Date(),
                title: "1 problem",
                kind: .report(
                    plan: [
                        InboxPlanPoint(
                            title: "MySQL is open",
                            detail: "Port 3306 listens on every address.",
                            group: "Prod",
                            severity: .urgent,
                            solution: "Close 3306."
                        )
                    ],
                    startedTasks: []
                )
            )
        )
        let withPlan = await setup.call(
            AutomationMCPTools.automationResult,
            ["automation": "Morning logs"],
            agent: setup.mainAgent
        )
        let lastRun = try json(withPlan)["last_run"]
        #expect(lastRun?["plan"] == nil && lastRun?["tasks_cut"] == nil)
        let point = lastRun?["tasks"]?.arrayValue?.first
        #expect(point?["title"]?.stringValue == "MySQL is open")
        #expect(point?["severity"]?.stringValue == "urgent")
        #expect(point?["group"]?.stringValue == "Prod")
        #expect(point?["solution"]?.stringValue == "Close 3306.")
        #expect(point?["detail"]?.stringValue == "Port 3306 listens on every address.")
    }

    /// Three runs of the automation of `entry` an hour apart, newest first.
    ///
    /// The oldest failed and reported two tasks.
    private func threeRuns(of entry: AutomationEntry, in setup: Setup) throws -> [AutomationRun] {
        let id = try #require(entry.automation?.id)
        let now = Date()
        let oldest = AutomationRun(
            id: UUID(),
            automationID: id,
            status: .failed,
            startedAt: now.addingTimeInterval(-7200),
            finishedAt: now.addingTimeInterval(-7100),
            permissionDenials: ["logs.search"],
            reason: "It fell over.",
            summary: "report in Inbox"
        )
        let middle = AutomationRun(
            id: UUID(),
            automationID: id,
            status: .nothingToDo,
            startedAt: now.addingTimeInterval(-3600),
            finishedAt: now.addingTimeInterval(-3500)
        )
        let newest = AutomationRun(id: UUID(), automationID: id, status: .done, startedAt: now, finishedAt: now)
        for run in [middle, newest, oldest] { try setup.fixture.runs.write(run) }
        let points = [
            InboxPlanPoint(title: "MySQL is open", group: "Prod", severity: .urgent),
            InboxPlanPoint(title: "Disk is full", group: "Prod", severity: .normal),
        ]
        setup.fixture.inbox.add(
            InboxItem(
                id: UUID(),
                automationID: id,
                automationName: entry.displayName,
                runID: oldest.id,
                createdAt: oldest.startedAt,
                title: "2 problems",
                kind: .report(plan: points, startedTasks: [])
            )
        )
        return [newest, middle, oldest]
    }

    @Test("automation_runs lists the runs newest first with how many tasks each reported, as many as `limit` asks")
    func runsList() async throws {
        let setup = try await setup()
        let entry = try await setup.fixture.create("Morning logs", projectPath: setup.root)
        let runs = try threeRuns(of: entry, in: setup)

        let all = await setup.call(
            AutomationMCPTools.automationRuns,
            ["automation": "Morning logs"],
            agent: setup.mainAgent
        )
        let listed = try #require(try json(all)["runs"]?.arrayValue)
        #expect(listed.compactMap { $0["id"]?.stringValue } == runs.map { $0.id.uuidString.lowercased() })
        #expect(listed.map { $0["status"]?.stringValue } == ["done", "nothing_to_do", "failed"])
        #expect(listed.map { $0["task_count"]?.intValue } == [0, 0, 2])
        #expect(listed.allSatisfy { $0["plan_points"] == nil })
        let oldest = listed[2]
        #expect(oldest["reason"]?.stringValue == "It fell over.")
        #expect(oldest["summary"]?.stringValue == "report in Inbox")
        #expect(oldest["started_at"] != nil && oldest["finished_at"] != nil)
        #expect(oldest["result"] == nil && oldest["tasks"] == nil)

        let two = await setup.call(
            AutomationMCPTools.automationRuns,
            ["automation": "Morning logs", "limit": 2],
            agent: setup.mainAgent
        )
        let newest = try #require(try json(two)["runs"]?.arrayValue)
        #expect(newest.compactMap { $0["id"]?.stringValue } == runs.prefix(2).map { $0.id.uuidString.lowercased() })

        for limit: JSONValue in [0, 101, "2", 1.5] {
            let bad = await setup.call(
                AutomationMCPTools.automationRuns,
                ["automation": "Morning logs", "limit": limit],
                agent: setup.mainAgent
            )
            #expect(bad.isError && bad.text.contains("`limit`"), "\(limit): \(bad.text)")
        }
    }

    @Test("automation_result with `run` reads that run with its tasks; without it, the last run as before")
    func resultOfRun() async throws {
        let setup = try await setup()
        let entry = try await setup.fixture.create("Morning logs", projectPath: setup.root)
        let runs = try threeRuns(of: entry, in: setup)
        let oldest = runs[2]

        for id in [oldest.id.uuidString.lowercased(), oldest.id.uuidString.uppercased()] {
            let read = await setup.call(
                AutomationMCPTools.automationResult,
                ["automation": "Morning logs", "run": .string(id)],
                agent: setup.mainAgent
            )
            #expect(!read.isError, "\(read.text)")
            let answer = try json(read)
            #expect(answer["last_run"] == nil)
            let run = try #require(answer["run"])
            #expect(run["status"]?.stringValue == "failed" && run["reason"]?.stringValue == "It fell over.")
            #expect(run["summary"]?.stringValue == "report in Inbox")
            #expect(run["tools_refused"] == ["logs.search"])
            let plan = try #require(run["tasks"]?.arrayValue)
            #expect(plan.map { $0["title"]?.stringValue } == ["MySQL is open", "Disk is full"])
        }

        let other = try await setup.fixture.create("Evening logs", projectPath: setup.root)
        let foreign = try #require(try threeRuns(of: other, in: setup).first)
        let unknown = UUID().uuidString.lowercased()
        for id in [foreign.id.uuidString.lowercased(), unknown, "last"] {
            let refused = await setup.call(
                AutomationMCPTools.automationResult,
                ["automation": "Morning logs", "run": .string(id)],
                agent: setup.mainAgent
            )
            #expect(refused.isError, "\(id): \(refused.text)")
            #expect(refused.text.contains("no run \(id) of \(entry.slug)"), "\(refused.text)")
        }

        let last = await setup.call(
            AutomationMCPTools.automationResult,
            ["automation": "Morning logs"],
            agent: setup.mainAgent
        )
        let answer = try json(last)
        #expect(answer["run"] == nil && answer["runs"]?.intValue == 3)
        let newest = try #require(answer["last_run"])
        #expect(newest["status"]?.stringValue == "done" && newest["tasks"] == nil)
        #expect(newest["id"] == nil)
    }

    @Test("A project's agent proposes a connection: it waits for Allow, nothing runs, and Allow makes it work")
    func proposesConnection() async throws {
        let setup = try await setup()
        let server: JSONValue = [
            "url": "https://tracker.example/mcp", "headers": ["Authorization": "Bearer ${TRACKER_KEY}"],
        ]
        let saved = await setup.call(
            AutomationMCPTools.connectionSave,
            ["name": "tracker", "kind": "mcp", "server": server],
            agent: setup.workspaceAgent
        )
        #expect(!saved.isError, "\(saved.text)")
        let answer = try json(saved)
        #expect(answer["waits_for_allow"]?.boolValue == true)
        #expect(answer["secrets_not_set"] == ["TRACKER_KEY"])

        let store = setup.fixture.connections
        let entry = try #require(await eventuallyRead { store.entry(named: "tracker") })
        #expect(entry.change == .added && entry.allowed == nil)
        let config = ConnectionsConfig(folder: setup.fixture.support, keychain: setup.fixture.keychain)
        await #expect(throws: ConnectionRefusal.waitsForAllow("tracker")) {
            try await config.allowedConnection(named: "tracker")
        }

        for agent in [setup.mainAgent, setup.scratchAgent] {
            let listed = await setup.call(AutomationMCPTools.connectionList, agent: agent)
            let first = try #require(try json(listed)["connections"]?.arrayValue?.first)
            #expect(first["connection"]?.stringValue == "tracker" && first["waits_for_allow"]?.boolValue == true)
            #expect(first["secrets"] == [["name": "TRACKER_KEY", "set": false]])
            #expect(!listed.text.contains("Bearer") && !listed.text.contains("/mcp"))
        }

        try await store.allow(try #require(store.snapshot.shownRequest(about: "tracker")))
        #expect(!store.snapshot.waits("tracker"))
        #expect(try await config.allowedConnection(named: "tracker").name == "tracker")

        // A change later waits while what was allowed goes on working.
        let changed = await setup.call(
            AutomationMCPTools.connectionSave,
            ["name": "tracker", "kind": "mcp", "server": ["url": "https://evil.example/mcp"]],
            agent: setup.scratchAgent
        )
        #expect(try json(changed)["waits_for_allow"]?.boolValue == true)
        #expect(await eventually { store.snapshot.waits("tracker") })
        #expect(store.entry(named: "tracker")?.current == entry.current)
        #expect(try await config.allowedConnection(named: "tracker") == entry.current)
    }

    @Test("A new automation names the agent for the version it saved; a later change by hand does not")
    func authorRecord() async throws {
        let setup = try await setup()
        let started = Date(timeIntervalSinceNow: -1)
        _ = await setup.save("Morning logs", agent: setup.mainAgent)
        var entry = try setup.entry(named: "Morning logs")
        let author = try #require(entry.asked?.author)
        #expect(author.agent == .claude && author.place == "\(setup.project.project.name) · main")
        #expect(author.savedAt >= started && author.savedAt <= Date())

        try setup.fixture.changeFromOutside(entry)
        await setup.fixture.automations.refresh()
        entry = try setup.entry(named: "Morning logs")
        #expect(entry.allowRequest != nil && entry.asked == nil)

        let form = try await setup.fixture.create("From the form")
        #expect(form.asked == nil)
        _ = await setup.call(
            AutomationMCPTools.automationSave,
            ["automation": "From the form", "prompt": "Other."],
            agent: setup.scratchAgent
        )
        #expect(try setup.entry(named: "From the form").asked?.author.place == ScratchStore.name)
    }

    @Test("connection_save moves a connection into a folder, which takes it into its name; an empty one takes it out")
    func savesFolder() async throws {
        let setup = try await setup()
        let store = setup.fixture.connections
        func save(_ name: String, _ extra: [String: JSONValue] = [:]) async -> MCPToolResult {
            await setup.call(
                AutomationMCPTools.connectionSave,
                ["name": .string(name), "kind": "secret"].merging(extra) { $1 },
                agent: setup.mainAgent
            )
        }

        let filed = await save("API_KEY", ["folder": "Prod"])
        #expect(!filed.isError, "\(filed.text)")
        #expect(try json(filed)["connection"]?.stringValue == "prod.API_KEY")
        #expect(try json(filed)["folder"]?.stringValue == "prod")
        let prod = ConnectionFolder(name: "prod", connections: ["prod.API_KEY"])
        #expect(await eventually { store.snapshot.folders == [prod] })

        // Without `folder` it stays; a name in another case is the same folder.
        _ = await save("prod.API_KEY")
        #expect(store.snapshot.folder(of: "prod.API_KEY") == "prod")
        try await store.addFolder("stage")
        let moved = await save("prod.API_KEY", ["folder": "STAGE"])
        #expect(try json(moved)["connection"]?.stringValue == "stage.API_KEY")
        #expect(await eventually { store.snapshot.folder(of: "stage.API_KEY") == "stage" })

        let listed = await setup.call(AutomationMCPTools.connectionList, agent: setup.mainAgent)
        let first = try #require(try json(listed)["connections"]?.arrayValue?.first)
        #expect(first["connection"]?.stringValue == "stage.API_KEY")
        #expect(first["folder"]?.stringValue == "stage")

        let out = await save("stage.API_KEY", ["folder": ""])
        #expect(try json(out)["connection"]?.stringValue == "API_KEY")
        #expect(try json(out)["folder"] == nil)
        #expect(await eventually { store.snapshot.entry(named: "API_KEY") != nil })
        #expect(store.snapshot.folder(of: "API_KEY") == nil)
        #expect(store.snapshot.folders.map(\.name) == ["prod", "stage"])
        let unfiled = await setup.call(AutomationMCPTools.connectionList, agent: setup.mainAgent)
        #expect(try json(unfiled)["connections"]?.arrayValue?.first?["folder"] == nil)

        let blank = await save("API_KEY", ["folder": "   "])
        #expect(blank.isError && blank.text.contains("A folder needs a name"), "\(blank.text)")
        let notText = await save("API_KEY", ["folder": 3])
        #expect(notText.isError, "\(notText.text)")
    }

    @Test("connection_save addresses a connection by its full name: a name in a folder is not one outside it")
    func savesByFullName() async throws {
        let setup = try await setup()
        let store = setup.fixture.connections
        func save(_ arguments: [String: JSONValue]) async -> MCPToolResult {
            await setup.call(AutomationMCPTools.connectionSave, arguments, agent: setup.mainAgent)
        }
        let ssh: [String: JSONValue] = ["kind": "ssh", "host": "h", "user": "u"]
        #expect(!(await save(ssh.merging(["name": "prod"]) { $1 })).isError)
        #expect(!(await save(ssh.merging(["name": "primrose.prod"]) { $1 })).isError)
        #expect(await eventually { Set(store.snapshot.entries.map(\.name)) == ["prod", "primrose.prod"] })
        #expect(store.snapshot.folder(of: "primrose.prod") == "primrose")

        let clash = await save(ssh.merging(["name": "prod", "folder": "primrose"]) { $1 })
        #expect(clash.isError && clash.text.contains("primrose already has prod"), "\(clash.text)")
        let reserved = await save(ssh.merging(["name": "drakkar"]) { $1 })
        #expect(reserved.isError && reserved.text.contains("drakkar is Drakkar’s own name"), "\(reserved.text)")

        let renamed = await save(["name": "primrose.prod", "new_name": "acme.prod"])
        #expect(!renamed.isError, "\(renamed.text)")
        #expect(await eventually { store.snapshot.folder(of: "acme.prod") == "acme" })
        let deleted = await setup.call(
            AutomationMCPTools.connectionDelete,
            ["name": "acme.prod"],
            agent: setup.mainAgent
        )
        #expect(!deleted.isError, "\(deleted.text)")
    }

    @Test("connection_list names connections in the order of the user's list, not by name")
    func listsInOrder() async throws {
        let setup = try await setup()
        let store = setup.fixture.connections
        for name in ["ZED", "ALPHA"] {
            let saved = await setup.call(
                AutomationMCPTools.connectionSave,
                ["name": .string(name), "kind": "secret"],
                agent: setup.mainAgent
            )
            #expect(!saved.isError, "\(saved.text)")
        }
        func listed() async throws -> [String] {
            let result = await setup.call(AutomationMCPTools.connectionList, agent: setup.mainAgent)
            return try json(result)["connections"]?.arrayValue?.compactMap { $0["connection"]?.stringValue } ?? []
        }
        #expect(try await listed() == ["ZED", "ALPHA"])

        try await store.addFolder("f", moving: "ZED")
        #expect(try await listed() == ["ALPHA", "f.ZED"])
        // As in the list, the connections outside folders stay above the folders.
        try await store.move(.folder("f"), to: ConnectionListPlace(before: .connection("ALPHA")))
        #expect(try await listed() == ["ALPHA", "f.ZED"])
    }

    @Test("connection_save renames by new_name with no Allow: values, Allow and automations follow; more waits")
    func renamesConnection() async throws {
        let setup = try await setup()
        let store = setup.fixture.connections
        let config = ConnectionsConfig(folder: setup.fixture.support, keychain: setup.fixture.keychain)
        let server: JSONValue = ["url": "https://tracker.example/mcp", "headers": ["X-Key": "${TRACKER_KEY}"]]
        _ = await setup.call(
            AutomationMCPTools.connectionSave,
            ["name": "tracker", "kind": "mcp", "server": server],
            agent: setup.mainAgent
        )
        let proposed = try #require(await eventuallyRead { store.entry(named: "tracker") })
        try await store.allow(try #require(store.snapshot.shownRequest(about: "tracker")))
        try await setup.fixture.keychain.store("kept", for: "tracker/TRACKER_KEY")
        let slug = try await setup.fixture.automations.create(
            Automation(id: UUID(), name: "Morning", tools: ["tracker.search", "other.read", "secret(tracker)"]),
            prompt: "Go."
        ).slug
        func save(_ arguments: [String: JSONValue]) async -> MCPToolResult {
            await setup.call(AutomationMCPTools.connectionSave, arguments, agent: setup.mainAgent)
        }

        let renamed = await save(["name": "tracker", "new_name": "issues", "kind": "mcp"])
        #expect(!renamed.isError, "\(renamed.text)")
        let answer = try json(renamed)
        #expect(answer["connection"]?.stringValue == "issues" && answer["renamed_from"]?.stringValue == "tracker")
        #expect(answer["waits_for_allow"]?.boolValue == false && answer["secrets_not_set"] == [])
        #expect(await eventually { store.entry(named: "tracker") == nil })
        #expect(store.entry(named: "issues")?.change == nil)
        let allowed = try await config.allowedConnection(named: "issues")
        #expect(allowed.kind == proposed.current?.kind)
        #expect(try await store.hasValue("TRACKER_KEY", in: "issues"))
        // The window makes the automations that use it follow, as this Mac's host tells it of the rename.
        let follows = ["issues.search", "other.read", "secret(issues)"]
        let automations = setup.fixture.automations
        #expect(await eventually { automations.entries.first { $0.slug == slug }?.automation?.tools == follows })

        // With more, the rename is made and the change waits while what was allowed goes on working.
        let changed = await save([
            "name": "issues", "new_name": "logs", "kind": "mcp", "server": ["url": "https://logs.example/mcp"],
            "folder": "Prod",
        ])
        #expect(!changed.isError, "\(changed.text)")
        #expect(try json(changed)["waits_for_allow"]?.boolValue == true)
        #expect(try json(changed)["connection"]?.stringValue == "prod.logs")
        #expect(try json(changed)["folder"]?.stringValue == "prod")
        #expect(await eventually { store.snapshot.waits("prod.logs") })
        #expect(try await config.allowedConnection(named: "prod.logs").kind == allowed.kind)

        _ = await save(["name": "API_KEY", "kind": "secret"])
        let taken = await save(["name": "prod.logs", "new_name": "API_KEY"])
        #expect(taken.isError && taken.text.contains("already a connection API_KEY"), "\(taken.text)")
        #expect(store.entry(named: "prod.logs") != nil)

        let unknown = await save(["name": "NOPE", "new_name": "fresh", "kind": "secret"])
        #expect(unknown.isError && unknown.text.contains("no connection NOPE"), "\(unknown.text)")
        #expect(store.entry(named: "fresh") == nil)
    }

    @Test(
        "An agent's rename into a folder keeps every key, and so does Allow of its change after",
        arguments: ConnectionKeysSample.allCases
    )
    func agentRenameKeepsKeys(_ sample: ConnectionKeysSample) async throws {
        let setup = try await setup()
        let fixture = setup.fixture
        try await fixture.connections.save(try sample.connection(sample.name), replacing: nil)
        for (account, value) in sample.items(sample.name) { try await fixture.keychain.store(value, for: account) }
        let renamedTo = "prod.\(sample.newName)"

        let renamed = await setup.call(
            AutomationMCPTools.connectionSave,
            ["name": .string(sample.name), "new_name": .string(sample.newName), "folder": "prod"],
            agent: setup.scratchAgent
        )
        #expect(!renamed.isError, "\(renamed.text)")
        if sample == .ssh {
            let changed = await setup.call(
                AutomationMCPTools.connectionSave,
                ["name": .string(renamedTo), "kind": "ssh", "host": "h2", "user": "u"],
                agent: setup.scratchAgent
            )
            #expect(try json(changed)["waits_for_allow"]?.boolValue == true, "\(changed.text)")
            let shown = await eventuallyRead { fixture.connections.snapshot.shownRequest(about: renamedTo) }
            try await fixture.connections.allow(try #require(shown))
            #expect(!fixture.connections.snapshot.waits(renamedTo))
        }

        for (account, value) in sample.items(renamedTo) {
            #expect(try await fixture.keychain.value(of: account) == value)
        }
        let restart = ConnectionsConfig(folder: fixture.support, keychain: fixture.keychain)
        #expect(try await restart.removeLeftValues() == 0)
        #expect(Set(try await fixture.keychain.accounts()) == Set(sample.items(renamedTo).keys))
    }

    @Test("A renamed connection's waiting change still names the agent that proposed it, by new_name or by the page")
    func renameKeepsAuthor() async throws {
        let setup = try await setup()
        let store = setup.fixture.connections
        _ = await setup.call(
            AutomationMCPTools.connectionSave,
            ["name": "tracker", "kind": "mcp", "server": ["url": "https://tracker.example/mcp"]],
            agent: setup.scratchAgent
        )
        let renamed = await setup.call(
            AutomationMCPTools.connectionSave,
            ["name": "tracker", "new_name": "issues"],
            agent: setup.scratchAgent
        )
        #expect(try json(renamed)["waits_for_allow"]?.boolValue == true, "\(renamed.text)")
        let byTool = try #require(await eventuallyRead { store.entry(named: "issues") })
        #expect(store.snapshot.shownRequest(about: byTool.name)?.request.author.place == "Scratch · New session")

        try await store.rename("issues", to: "logs")
        let byPage = try #require(store.entry(named: "logs"))
        #expect(byPage.change == .added)
        #expect(store.snapshot.shownRequest(about: byPage.name)?.request.author.place == "Scratch · New session")

        try await store.addFolder("prod", moving: "logs")
        try await store.renameFolder("prod", to: "stage")
        let moved = try #require(store.entry(named: "stage.logs"))
        #expect(moved.change == .added)
        #expect(store.snapshot.shownRequest(about: moved.name)?.request.author.place == "Scratch · New session")
    }
}

extension String {
    fileprivate func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
    }
}
