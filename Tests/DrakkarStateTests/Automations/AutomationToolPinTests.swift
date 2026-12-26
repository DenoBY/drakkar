import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarState

/// The exact answers of the automation tools to the agents of this Mac: a project's and Scratch's, about this Mac's
/// automations and a server's.
@Suite("Automation tools' answers", .serialized, .hangGuard)
@MainActor
struct AutomationToolPinTests {
    private struct Setup {
        let fixture: AutomationsFixture
        let project: ProjectStore
        let tools: DrakkarTools
        let mainAgent: String
        let scratchAgent: String

        var root: String { AutomationToolAnswers.projectPath(of: fixture.harness.root) }
        var projectName: String { project.project.name }

        func call(_ tool: String, _ arguments: [String: JSONValue] = [:], agent: String) async -> MCPToolResult {
            await tools.call(tool: tool, arguments: arguments, agentID: agent)
        }

        func entry(named name: String) throws -> AutomationEntry {
            try #require(fixture.automations.entries.first { $0.displayName == name })
        }
    }

    private func setup() async throws -> Setup {
        let fixture = try AutomationsFixture()
        let project = await fixture.harness.open()
        let main = try #require(
            project.tabState.addTab(in: project.main.path, kind: .claude, start: nil).orderedPanes.first
        )
        let scratch = try #require(await fixture.harness.scratchAgent())
        return Setup(
            fixture: fixture,
            project: project,
            tools: DrakkarTools(app: fixture.app),
            mainAgent: main.agentID,
            scratchAgent: scratch
        )
    }

    /// Expects exactly `text`, an error or an answer.
    private func pin(
        _ result: MCPToolResult,
        _ text: String,
        error: Bool,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(result.isError == error, "\(result.text)", sourceLocation: sourceLocation)
        #expect(result.text == text, sourceLocation: sourceLocation)
    }

    private func folder(_ entry: AutomationEntry) -> String {
        entry.folder.path(percentEncoded: false)
    }

    private static let waitsNote =
        "It waits for the user's Allow and does not run until then: tell the user to click Allow in Settings › "
        + "Automations, and call automation_run when they come back to you."

    @Test("A project's agent: the guide, the list, and the refusals of a save")
    func projectReadsAndRefusals() async throws {
        let setup = try await setup()
        let fixture = setup.fixture
        let agent = setup.mainAgent
        let mine = try await fixture.create("Mine", projectPath: setup.root)
        try await fixture.create("Theirs", projectPath: "/Users/dev/Projects/other")
        try await fixture.create("Nobody's")

        pin(
            await setup.call(AutomationMCPTools.automationGuide, agent: agent),
            AutomationGuide.guide(inScratch: false, on: .mac),
            error: false
        )
        pin(
            await setup.call(AutomationMCPTools.automationGuide, ["x": 1], agent: agent),
            "`x` is not an argument: automation_guide takes none.",
            error: true
        )
        pin(
            await setup.call(AutomationMCPTools.automationList, agent: agent),
            #"{"automations":[{"agent":"claude","automation":"\#(mine.slug)","folder":"\#(folder(mine))","name":"Mine","#
                + #""project":"\#(setup.projectName)","project_folder":"\#(setup.root)","show_in_inbox":"something_to_do","#
                + #""state":"ready","tasks_at_once":3,"ticked":false,"tools":[],"when":{"kind":"manual"}}]}"#,
            error: false
        )

        let save = AutomationMCPTools.automationSave
        let refusals: [([String: JSONValue], String)] = [
            (["name": "X", "prompt": "Go.", "bogus": 1], "`bogus` isn't a field of automation_save."),
            (
                ["name": "X", "prompt": "Go.", "project": "other"],
                "An automation you, the agent, save stays in the project you work in: leave out `project`. "
                    + "Other projects' automations are for Scratch."
            ),
            (["prompt": "Go."], "`name` is required for a new automation."),
            (["name": "X"], "`prompt` is required for a new automation."),
            (["name": "  ", "prompt": "Go."], "automation.json: \"name\" must not be empty"),
            (["name": "mine", "prompt": "Go."], "Couldn’t save: there is already an automation named mine"),
            (["name": "Nobody's", "prompt": "Go."], "Couldn’t save: there is already an automation named Nobody's"),
            (
                ["automation": "Theirs", "prompt": "Go."],
                "No automation Theirs here; automation_list shows the ones you can reach."
            ),
            (
                ["name": "X", "prompt": "Go.", "files": [["path": "automation.json", "text": "{}"]]],
                "automation.json changes only through the fields of automation_save."
            ),
            (
                ["name": "X", "prompt": "Go.", "files": [["path": "x.sh"]]],
                "Each of `files` needs its `path` and `text`."
            ),
        ]
        for (arguments, text) in refusals {
            pin(await setup.call(save, arguments, agent: agent), text, error: true)
        }
        #expect(fixture.automations.entries.count == 3)
    }

    @Test("A project's agent: a tool bound to another project is refused by its name")
    func projectReach() async throws {
        let setup = try await setup()
        let config = ConnectionsConfig(folder: setup.fixture.support, keychain: setup.fixture.keychain)
        try await config.editFile(try Connection.secret(name: "ZEBRA_TOKEN"))
        try await config.bind(connection: "ZEBRA_TOKEN", to: ConnectionBinding(projects: ["/Users/dev/Projects/zebra"]))
        await setup.fixture.connections.refresh()

        pin(
            await setup.call(
                AutomationMCPTools.automationSave,
                ["name": "X", "prompt": "Go.", "tools": ["secret(ZEBRA_TOKEN)"]],
                agent: setup.mainAgent
            ),
            "ZEBRA_TOKEN can't be used by this automation: it isn't bound to the automation's project. Leave it out, "
                + "or ask the user to bind it to the project in Settings › Connections.",
            error: true
        )
        #expect(setup.fixture.automations.entries.isEmpty)
    }

    @Test("A project's agent: a save waits for Allow, a run waits for it, then starts; a running one is refused")
    func projectSavesAndRuns() async throws {
        let setup = try await setup()
        let fixture = setup.fixture
        let agent = setup.mainAgent

        let created = await setup.call(
            AutomationMCPTools.automationSave,
            ["name": "Nightly", "prompt": "Check the build."],
            agent: agent
        )
        let nightly = try setup.entry(named: "Nightly")
        pin(
            created,
            #"{"automation":"\#(nightly.slug)","created":true,"name":"Nightly","note":"It is saved in "#
                + #"\#(folder(nightly)) on this Mac, not in your branch. \#(Self.waitsNote)","waits_for_allow":true}"#,
            error: false
        )
        #expect(nightly.automation?.projectPath == setup.root)
        let changed = await setup.call(
            AutomationMCPTools.automationSave,
            ["automation": "Nightly", "prompt": "Check it twice."],
            agent: agent
        )
        pin(
            changed,
            #"{"automation":"\#(nightly.slug)","created":false,"name":"Nightly","note":"It is saved in "#
                + #"\#(folder(nightly)) on this Mac, not in your branch. \#(Self.waitsNote)","waits_for_allow":true}"#,
            error: false
        )

        let run = AutomationMCPTools.automationRun
        pin(
            await setup.call(run, ["automation": "Nightly"], agent: agent),
            "Nightly waits for the user's Allow, and nothing of it runs until then: tell the user to click Allow in "
                + "Settings › Automations, and call again when they come back to you.",
            error: true
        )
        pin(await setup.call(run, agent: agent), "`automation` is required.", error: true)
        pin(
            await setup.call(run, ["automation": "Nope"], agent: agent),
            "No automation Nope here; automation_list shows the ones you can reach.",
            error: true
        )
        #expect(fixture.requests.pending().isEmpty)

        let mine = try await fixture.create("Mine", projectPath: setup.root)
        let id = try #require(mine.automation?.id)
        pin(
            await setup.call(
                AutomationMCPTools.automationSave,
                ["automation": "Mine", "prompt": "Twice."],
                agent: agent
            ),
            #"{"automation":"\#(mine.slug)","created":false,"name":"Mine","note":"Not changed yet: the change waits "#
                + "for the user's Allow, and the automation works as it was until then. Tell the user to click Allow in "
                + #"Settings › Automations.","waits_for_allow":true}"#,
            error: false
        )
        pin(
            await setup.call(run, ["automation": "mine"], agent: agent),
            #"{"automation":"\#(mine.slug)","note":"Drakkar is starting it, which can take a moment; "#
                + #"automation_result tells how it goes. It runs as it was: your change still waits for the user's "#
                + #"Allow in Settings › Automations.","started":true}"#,
            error: false
        )
        #expect(fixture.requests.pending().map(\.action) == [.runNow(automationID: id)])

        try fixture.runs.write(AutomationRun(id: UUID(), automationID: id, status: .running, startedAt: Date()))
        await fixture.automations.refreshRuns()
        pin(
            await setup.call(run, ["automation": .string(mine.slug)], agent: agent),
            "Mine is running already; automation_result tells how it goes.",
            error: true
        )
    }

    @Test("A project's agent: the result and the runs of an automation, none and three")
    func projectResults() async throws {
        let setup = try await setup()
        let fixture = setup.fixture
        let agent = setup.mainAgent
        let entry = try await fixture.create("Morning logs", projectPath: setup.root)
        let slug = entry.slug
        let result = AutomationMCPTools.automationResult
        let runs = AutomationMCPTools.automationRuns

        pin(
            await setup.call(result, ["automation": "Morning logs"], agent: agent),
            #"{"automation":"\#(slug)","note":"It has no runs yet; one just asked for can take a moment to start.","#
                + #""runs":0}"#,
            error: false
        )
        pin(
            await setup.call(runs, ["automation": "Morning logs"], agent: agent),
            #"{"automation":"\#(slug)","runs":[]}"#,
            error: false
        )
        pin(
            await setup.call(runs, ["automation": "Morning logs", "limit": 0], agent: agent),
            "`limit` is a whole number from 1 to 100.",
            error: true
        )

        let runsMade = try await threeRuns(of: entry, in: fixture)
        let (newest, middle, oldest) = (runsMade[0], runsMade[1], runsMade[2])
        let time = AutomationToolAnswers.time
        func id(_ run: AutomationRun) -> String { run.id.uuidString.lowercased() }
        func ended(_ run: AutomationRun) -> String { run.finishedAt.map(time) ?? "" }
        pin(
            await setup.call(runs, ["automation": "Morning logs", "limit": 2], agent: agent),
            #"{"automation":"\#(slug)","runs":[{"finished_at":"\#(ended(newest))","id":"\#(id(newest))","#
                + #""started_at":"\#(time(newest.startedAt))","status":"done","task_count":0},{"finished_at":"#
                + #""\#(ended(middle))","id":"\#(id(middle))","started_at":"\#(time(middle.startedAt))","#
                + #""status":"nothing_to_do","task_count":0}]}"#,
            error: false
        )
        let oldestFields =
            #""finished_at":"\#(ended(oldest))","reason":"It fell over.","started_at":"#
            + #""\#(time(oldest.startedAt))","status":"failed","summary":"report in Inbox","tasks":[{"group":"Prod","#
            + #""severity":"urgent","title":"MySQL is open"},{"group":"Prod","severity":"normal","title":"Disk is full"}],"#
            + #""tools_refused":["logs.search"]"#
        pin(
            await setup.call(result, ["automation": "Morning logs", "run": .string(id(oldest))], agent: agent),
            #"{"automation":"\#(slug)","run":{\#(oldestFields)},"runs":3}"#,
            error: false
        )
        pin(
            await setup.call(result, ["automation": "Morning logs"], agent: agent),
            #"{"automation":"\#(slug)","last_run":{"finished_at":"\#(ended(newest))","started_at":"#
                + #""\#(time(newest.startedAt))","status":"done"},"runs":3}"#,
            error: false
        )
        pin(
            await setup.call(result, ["automation": "Morning logs", "run": "last"], agent: agent),
            "Drakkar has no run last of \(slug); automation_runs lists its runs.",
            error: true
        )
    }

    @Test("Scratch: the guide, every automation of this Mac, a project by its name, an unknown one refused")
    func scratchOnThisMac() async throws {
        let setup = try await setup()
        let fixture = setup.fixture
        let agent = setup.scratchAgent
        let mine = try await fixture.create("Mine", projectPath: setup.root)
        let theirs = try await fixture.create("Theirs", projectPath: "/Users/dev/Projects/other")

        pin(
            await setup.call(AutomationMCPTools.automationGuide, agent: agent),
            AutomationGuide.guide(inScratch: true, on: .mac),
            error: false
        )
        pin(
            await setup.call(AutomationMCPTools.automationList, agent: agent),
            #"{"automations":[{"agent":"claude","automation":"\#(mine.slug)","folder":"\#(folder(mine))","name":"Mine","#
                + #""project":"\#(setup.projectName)","project_folder":"\#(setup.root)","show_in_inbox":"something_to_do","#
                + #""state":"ready","tasks_at_once":3,"ticked":false,"tools":[],"when":{"kind":"manual"}},{"agent":"claude","automation":"\#(theirs.slug)","#
                + #""folder":"\#(folder(theirs))","name":"Theirs","project":"other","#
                + #""project_folder":"/Users/dev/Projects/other","reason":"Project not found: /Users/dev/Projects/other","#
                + #""show_in_inbox":"something_to_do","state":"broken","tasks_at_once":3,"ticked":false,"tools":[],"#
                + #""when":{"kind":"manual"}}]}"#,
            error: false
        )

        let save = AutomationMCPTools.automationSave
        pin(
            await setup.call(save, ["name": "Lost", "prompt": "Go.", "project": "nope"], agent: agent),
            "Drakkar has no project nope. The projects: \(setup.projectName).",
            error: true
        )
        let placed = await setup.call(
            save,
            ["name": "Placed", "prompt": "Go.", "project": .string(setup.projectName)],
            agent: agent
        )
        let entry = try setup.entry(named: "Placed")
        pin(
            placed,
            #"{"automation":"\#(entry.slug)","created":true,"name":"Placed","note":"It is saved in "#
                + #"\#(folder(entry)) on this Mac, not in your branch. \#(Self.waitsNote)","waits_for_allow":true}"#,
            error: false
        )
        #expect(entry.automation?.projectPath == setup.root)
        let free = await setup.call(save, ["name": "Free", "prompt": "Go.", "project": .null], agent: agent)
        let freeEntry = try setup.entry(named: "Free")
        #expect(!free.isError && freeEntry.automation?.projectPath == nil, "\(free.text)")
        pin(
            await setup.call(AutomationMCPTools.automationRun, ["automation": "Theirs"], agent: agent),
            "Project not found: /Users/dev/Projects/other",
            error: true
        )
        #expect(fixture.requests.pending().isEmpty)
    }

    @Test("Scratch reaches a server's automations: lists, runs and reads them, and is refused a change of one")
    func scratchOnAServer() async throws {
        let setup = try await setup()
        let fixture = setup.fixture
        let agent = setup.scratchAgent
        let server = try InboxMachinesTests.Server(base: fixture.base)
        let client = try await server.client()
        let site = fixture.base.appending(path: "site", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        let sitePath = AutomationToolAnswers.projectPath(of: site)
        let theirs = try await HostAutomations(client: client)
            .create(Automation(id: UUID(), name: "Disk watch", projectPath: sitePath), prompt: "Look.")
        let id = try #require(theirs.automation?.id)
        fixture.automations.syncServers(
            reached: [server.id: ("dev-1", client)],
            known: [server.id: "dev-1"],
            cached: [:]
        )
        let key = AutomationsStore.rowKey(theirs.slug, on: server.id)
        #expect(await eventually { fixture.automations.entry(slug: key) != nil })
        let mine = try await fixture.create("Mine", projectPath: setup.root)

        pin(
            await setup.call(AutomationMCPTools.automationList, agent: agent),
            #"{"automations":[{"agent":"claude","automation":"\#(mine.slug)","folder":"\#(folder(mine))","name":"Mine","#
                + #""project":"\#(setup.projectName)","project_folder":"\#(setup.root)","show_in_inbox":"something_to_do","#
                + #""state":"ready","tasks_at_once":3,"ticked":false,"tools":[],"when":{"kind":"manual"}},{"agent":"claude","automation":"\#(key)","#
                + #""folder":"\#(folder(theirs))","name":"Disk watch","project":"site","#
                + #""project_folder":"\#(sitePath)","show_in_inbox":"something_to_do","state":"ready","#
                + #""tasks_at_once":3,"ticked":false,"tools":[],"when":{"kind":"manual"}}]}"#,
            error: false
        )
        pin(
            await setup.call(AutomationMCPTools.automationResult, ["automation": "Disk watch"], agent: agent),
            #"{"automation":"\#(key)","note":"It has no runs yet; one just asked for can take a moment to start.","#
                + #""runs":0}"#,
            error: false
        )
        pin(
            await setup.call(AutomationMCPTools.automationRuns, ["automation": .string(key)], agent: agent),
            #"{"automation":"\#(key)","runs":[]}"#,
            error: false
        )
        pin(
            await setup.call(AutomationMCPTools.automationRun, ["automation": "disk watch"], agent: agent),
            #"{"automation":"\#(key)","note":"Drakkar is starting it, which can take a moment; "#
                + #"automation_result tells how it goes.","started":true}"#,
            error: false
        )
        #expect(server.requests.pending().map(\.action) == [.runNow(automationID: id)])
        #expect(fixture.requests.pending().isEmpty)

        let save = AutomationMCPTools.automationSave
        pin(
            await setup.call(save, ["automation": .string(key), "prompt": "Look harder."], agent: agent),
            "Disk watch runs on dev-1: you, the agent, can change only this Mac's automations. Ask the user to change "
                + "it in Automations, or ask an agent on dev-1.",
            error: true
        )
        pin(
            await setup.call(save, ["automation": .string(key), "bogus": 1], agent: agent),
            "`bogus` isn't a field of automation_save.",
            error: true
        )
        pin(
            await setup.call(save, ["name": "disk watch", "prompt": "Go."], agent: agent),
            "Couldn’t save: there is already an automation named disk watch",
            error: true
        )
        pin(
            await setup.call(save, ["name": "Disk Watch", "prompt": "Go."], agent: setup.mainAgent),
            "Couldn’t save: there is already an automation named Disk Watch",
            error: true
        )
        #expect(await HostAutomations(client: client).list().first?.hash == theirs.hash)
        await client.disconnect()
    }

    /// Three runs of the automation of `entry` an hour apart, newest first; the oldest failed and reported two tasks.
    private func threeRuns(of entry: AutomationEntry, in fixture: AutomationsFixture) async throws -> [AutomationRun] {
        let id = try #require(entry.automation?.id)
        let now = Date(timeIntervalSince1970: (Date().timeIntervalSince1970).rounded(.down))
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
        for run in [middle, newest, oldest] { try fixture.runs.write(run) }
        fixture.inbox.add(
            InboxItem(
                id: UUID(),
                automationID: id,
                automationName: entry.displayName,
                runID: oldest.id,
                createdAt: oldest.startedAt,
                title: "2 problems",
                kind: .report(
                    plan: [
                        InboxPlanPoint(title: "MySQL is open", group: "Prod", severity: .urgent),
                        InboxPlanPoint(title: "Disk is full", group: "Prod", severity: .normal),
                    ],
                    startedTasks: []
                )
            )
        )
        return [newest, middle, oldest]
    }
}
