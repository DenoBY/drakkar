import DrakkarCore
import DrakkarModel
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("The MCP server of a run")
struct AutomationRunnerMCPTests {
    /// A running automation with its server.
    private final class Server: Sendable {
        let fixture: AutomationRunnerFixture
        let entry: AutomationEntry
        let run: AutomationRun
        let wakes = Mutex(0)
        let settings = Mutex(Settings())

        init(fixture: AutomationRunnerFixture, change: (inout Automation) -> Void = { _ in }) async throws {
            self.fixture = fixture
            entry = try await fixture.make(ticked: false, change: change)
            run = AutomationRun(
                id: UUID(),
                automationID: try fixture.id(of: entry),
                status: .running,
                startedAt: fixture.clock.now,
                sessionID: "session-1"
            )
            try fixture.runs.write(run)
        }

        var responder: MCPStdioResponder {
            AutomationRunServer(
                runID: run.id,
                parts: fixture.parts(),
                machine: AutomationRunServer.Machine(
                    projects: { ["Billing", "Site"] },
                    canCreateWorkspaces: { [self] in settings.withLock { $0.agentsCanCreateWorkspaces } },
                    wakeApp: { [self] in wakes.withLock { $0 += 1 } },
                    serverVersion: "1.2.3"
                )
            )
            .responder
        }

        func send(_ method: String, _ params: JSONValue = [:]) async throws -> JSONValue {
            let message: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": .string(method), "params": params]
            let answer = try #require(await responder.reply(to: try JSONEncoder().encode(message)))
            return try JSONDecoder().decode(JSONValue.self, from: answer)
        }

        func call(_ tool: String, _ arguments: JSONValue) async throws -> (text: String, isError: Bool) {
            let answer = try await send("tools/call", ["name": .string(tool), "arguments": arguments])
            let result = try #require(answer["result"])
            let text = try #require(result["content"]?.arrayValue?.first?["text"]?.stringValue)
            return (text, result["isError"]?.boolValue == true)
        }

        func toolNames() async throws -> [String] {
            let answer = try await send("tools/list")
            return (answer["result"]?["tools"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
        }
    }

    @Test("Its name makes drakkar.start_task its tool, as an automation names it")
    func serverName() async throws {
        let tool = try #require(AgentHeadlessTool(name: AutomationInboxTools.startTaskName, folders: []))
        #expect(tool == .mcp(server: AutomationInboxTools.serverName, tool: AutomationInboxTools.startTask))
        let server = try await Server(fixture: try AutomationRunnerFixture())
        let answer = try await server.send("initialize", ["protocolVersion": "2025-06-18"])
        #expect(answer["result"]?["serverInfo"]?["name"]?.stringValue == AutomationInboxTools.serverName)
        #expect(answer["result"]?["serverInfo"]?["version"]?.stringValue == "1.2.3")
    }

    @Test("Instructions name the connections turned off, only their names, and none when there are none")
    func instructions() async throws {
        let fixture = try AutomationRunnerFixture()
        let empty = try await Server(fixture: fixture) { $0.tools = [] }
        #expect(try await empty.send("initialize")["result"]?["instructions"] == nil)

        _ = try await fixture.connections.saveFromForm(
            Connection(name: "logs", kind: .mcpStdio(MCPStdioServer(command: "logs-server"))),
            replacing: nil
        )
        _ = try await fixture.connections.saveFromForm(
            Connection(name: "jira", kind: .mcpHTTP(MCPHTTPServer(url: "https://jira.example/secret-part"))),
            replacing: nil
        )
        _ = try await fixture.connections.saveFromForm(try Connection.secret(name: "PLAIN_SECRET"), replacing: nil)
        let server = try await Server(fixture: fixture) { $0.tools = ["logs.search"] }
        let text = try #require(try await server.send("initialize")["result"]?["instructions"]?.stringValue)
        #expect(text.contains("jira"))
        #expect(text.contains("Call the tools of logs with connection_call"))
        #expect(!text.contains("use them: logs"))
        #expect(!text.contains("PLAIN_SECRET"))
        #expect(!text.contains("secret-part"))
    }

    @Test("A point can name its repositories, and suggest a project only when the automation has none")
    func reportSchema() async throws {
        let schema: @Sendable (Server) async throws -> JSONValue? = { server in
            let answer = try await server.send("tools/list")
            let tools = answer["result"]?["tools"]?.arrayValue ?? []
            let report = tools.first { $0["name"]?.stringValue == AutomationInboxTools.report }
            return report?["inputSchema"]?["properties"]?["tasks"]?["items"]?["properties"]
        }
        let fixture = try AutomationRunnerFixture()
        let noProject = try await schema(try await Server(fixture: fixture))
        #expect(noProject?["repositories"] != nil)
        #expect(noProject?["suggested_project"]?["enum"]?.arrayValue?.compactMap(\.stringValue) == ["Billing", "Site"])

        let other = try AutomationRunnerFixture()
        let withProject = try await schema(try await Server(fixture: other) { $0.projectPath = "/Projects/billing" })
        #expect(withProject?["repositories"] != nil)
        #expect(withProject?["suggested_project"] == nil)
    }

    @Test("inbox_report writes an item the Inbox reads, with the run, the session and the missing tools")
    func report() async throws {
        let fixture = try AutomationRunnerFixture()
        let server = try await Server(fixture: fixture)
        let answer = try await server.call(
            AutomationInboxTools.report,
            [
                "title": "Errors in billing",
                "body": "See below.",
                "tasks": [
                    [
                        "title": "Fix the job",
                        "detail": "It fails at 3am.",
                        "suggested_project": "billing",
                        "repositories": ["api", "web", ""],
                    ],
                    ["no": "title"],
                ],
            ]
        )
        #expect(!answer.isError)
        let item = try #require(try fixture.items(of: server.entry).first)
        #expect(item.runID == server.run.id)
        #expect(item.sessionID == "session-1")
        #expect(item.title == "Errors in billing")
        #expect(item.body == "See below.")
        #expect(
            item.kind
                == .report(
                    plan: [
                        InboxPlanPoint(
                            title: "Fix the job",
                            detail: "It fails at 3am.",
                            suggestedProject: "billing",
                            repositories: ["api", "web"]
                        )
                    ],
                    startedTasks: []
                )
        )
        #expect(fixture.runs.wasReported(server.run))
        let result = try String(contentsOf: fixture.runs.resultFile(of: server.run), encoding: .utf8)
        #expect(result.contains("Errors in billing"))
    }

    @Test("A point of a report carries its problem's fields, trimmed; empty ones are left out")
    func reportProblem() async throws {
        let fixture = try AutomationRunnerFixture()
        let server = try await Server(fixture: fixture)
        let answer = try await server.call(
            AutomationInboxTools.report,
            [
                "title": "Prod",
                "tasks": [
                    [
                        "title": "MySQL is open",
                        "detail": "All of it.",
                        "group": " Prod ",
                        "severity": "urgent",
                        "tag": "server",
                        "summary": "Open to the **internet**.",
                        "solution": "Close the port.",
                    ],
                    ["title": "Plain", "detail": "Step", "group": "  ", "summary": ""],
                ],
            ]
        )
        #expect(!answer.isError)
        let item = try #require(try fixture.items(of: server.entry).first)
        #expect(
            item.kind
                == .report(
                    plan: [
                        InboxPlanPoint(
                            title: "MySQL is open",
                            detail: "All of it.",
                            group: "Prod",
                            severity: .urgent,
                            tag: "server",
                            summary: "Open to the **internet**.",
                            solution: "Close the port."
                        ),
                        InboxPlanPoint(title: "Plain", detail: "Step"),
                    ],
                    startedTasks: []
                )
        )
    }

    @Test(
        "A severity outside the list is refused by name and leaves nothing in the Inbox",
        arguments: [JSONValue.string("critical"), .string("URGENT"), .string(""), .number(1)]
    )
    func reportBadSeverity(severity: JSONValue) async throws {
        let fixture = try AutomationRunnerFixture()
        let server = try await Server(fixture: fixture)
        let answer = try await server.call(
            AutomationInboxTools.report,
            ["title": "Prod", "tasks": [["title": "MySQL is open", "severity": severity]]]
        )
        #expect(answer.isError)
        #expect(answer.text.contains("severity"))
        #expect(answer.text.contains("must be urgent, high or normal"))
        #expect(try fixture.items(of: server.entry).isEmpty)
        #expect(!fixture.runs.wasReported(server.run))
    }

    @Test("A report from before `tasks` sends them as `plan`, and they come out the same; `tasks` wins over it")
    func reportOldPlan() async throws {
        let fixture = try AutomationRunnerFixture()
        let server = try await Server(fixture: fixture)
        let points: JSONValue = [["title": "Fix the job", "detail": "It fails at 3am.", "severity": "high"]]
        _ = try await server.call(AutomationInboxTools.report, ["title": "Old", "plan": points])
        _ = try await server.call(
            AutomationInboxTools.report,
            ["title": "Both", "tasks": [["title": "New one"]], "plan": points]
        )
        let items = try fixture.items(of: server.entry)
        let old = try #require(items.first { $0.title == "Old" })
        #expect(
            old.kind
                == .report(
                    plan: [InboxPlanPoint(title: "Fix the job", detail: "It fails at 3am.", severity: .high)],
                    startedTasks: []
                )
        )
        #expect(items.first { $0.title == "Both" }?.planPoints.map(\.title) == ["New one"])
    }

    @Test("Markdown sent with escaped line breaks reaches the Inbox and Runs with real ones; code spans keep theirs")
    func reportEscapedBreaks() async throws {
        let fixture = try AutomationRunnerFixture()
        let server = try await Server(fixture: fixture)
        _ = try await server.call(
            AutomationInboxTools.report,
            [
                "title": "Prod",
                "body": #"**No data.**\n\nPeriod: 02.12\n- P1 `split("\n")`"#,
                "tasks": [["title": "P9", "detail": #"## Cause\nREST"#, "summary": #"Fails\nnow"#]],
            ]
        )
        let result = try String(contentsOf: fixture.runs.resultFile(of: server.run), encoding: .utf8)
        #expect(result.contains("**No data.**\n\nPeriod: 02.12\n"))
        _ = try await server.call(
            AutomationInboxTools.ask,
            ["title": "Restart?", "context": #"It hung.\n\nTwice."#, "options": [["label": "Yes", "outcome": "I do"]]]
        )
        let items = try fixture.items(of: server.entry)
        let report = try #require(items.first { $0.title == "Prod" })
        #expect(report.body == "**No data.**\n\nPeriod: 02.12\n- P1 `split(\"\\n\")`")
        #expect(report.planPoints.first?.detail == "## Cause\nREST")
        #expect(report.planPoints.first?.summary == "Fails\nnow")
        #expect(items.first { $0.title == "Restart?" }?.body == "It hung.\n\nTwice.")
    }

    @Test("The tool tells the agent what each field is for, with no agent's name in it")
    func reportDescribesFields() async throws {
        let fixture = try AutomationRunnerFixture()
        let server = try await Server(fixture: fixture)
        let answer = try await server.send("tools/list")
        let tools = answer["result"]?["tools"]?.arrayValue ?? []
        let report = try #require(tools.first { $0["name"]?.stringValue == AutomationInboxTools.report })
        let properties = try #require(report["inputSchema"]?["properties"])
        let point = try #require(properties["tasks"]?["items"]?["properties"])
        for field in ["group", "severity", "tag", "summary", "solution", "detail", "title", "repositories"] {
            let description = point[field]?["description"]?.stringValue ?? ""
            #expect(!description.isEmpty && !description.contains("\n"), "\(field)")
        }
        for field in ["title", "body", "tasks", "kind"] {
            #expect(properties[field]?["description"]?.stringValue?.contains("\n") == false, "\(field)")
        }
        #expect(properties["plan"] == nil)
        #expect(point["severity"]?["enum"]?.arrayValue?.compactMap(\.stringValue) == ["urgent", "high", "normal"])
        #expect(report["inputSchema"]?["required"]?.arrayValue?.compactMap(\.stringValue) == ["title"])
        #expect(report["description"]?.stringValue?.lowercased().contains("plan") == false)
        let everything = "\(report)".lowercased()
        #expect(!everything.contains("claude"))
    }

    @Test("A digest is a digest; a report needs a title")
    func digest() async throws {
        let fixture = try AutomationRunnerFixture()
        let server = try await Server(fixture: fixture)
        _ = try await server.call(AutomationInboxTools.report, ["title": "Quiet night", "kind": "digest"])
        #expect(try fixture.items(of: server.entry).first?.kind == .digest)
        #expect(try await server.call(AutomationInboxTools.report, ["body": "No title"]).isError)
    }

    @Test("inbox_ask writes a question with its options; no options is refused")
    func ask() async throws {
        let fixture = try AutomationRunnerFixture()
        let server = try await Server(fixture: fixture)
        #expect(try await server.call(AutomationInboxTools.ask, ["title": "Which?", "options": []]).isError)
        let answer = try await server.call(
            AutomationInboxTools.ask,
            [
                "title": "Restart it?",
                "context": "It hung twice.",
                "options": [["label": "Yes", "outcome": "I restart it"], ["label": "No", "outcome": "I leave it"]],
            ]
        )
        #expect(!answer.isError)
        let item = try #require(try fixture.items(of: server.entry).first)
        #expect(
            item.kind
                == .question(
                    options: [
                        InboxOption(label: "Yes", outcome: "I restart it"),
                        InboxOption(label: "No", outcome: "I leave it"),
                    ],
                    answer: nil
                )
        )
        #expect(item.body == "It hung twice.")
    }

    @Test("With Never a report stays in Runs and the agent is told; nothing goes to the Inbox")
    func neverRule() async throws {
        let fixture = try AutomationRunnerFixture()
        let server = try await Server(fixture: fixture) { $0.showInInbox = .never }
        let answer = try await server.call(AutomationInboxTools.report, ["title": "Quiet"])
        #expect(!answer.isError)
        #expect(answer.text.contains("Runs"))
        #expect(try fixture.items(of: server.entry).isEmpty)
        #expect(fixture.runs.wasReported(server.run))
    }

    @Test("A run that ended takes no more reports")
    func endedRun() async throws {
        let fixture = try AutomationRunnerFixture()
        let server = try await Server(fixture: fixture)
        var ended = server.run
        ended.status = .done
        try fixture.runs.write(ended)
        #expect(try await server.call(AutomationInboxTools.report, ["title": "Late"]).isError)
        #expect(try fixture.items(of: server.entry).isEmpty)
    }

    @Test("A tool outside the list is an error of the protocol; a notification gets no answer")
    func protocolEdges() async throws {
        let server = try await Server(fixture: try AutomationRunnerFixture())
        let answer = try await server.send("tools/call", ["name": "merge_workspace"])
        #expect(answer["error"] != nil)
        let note = try JSONEncoder().encode(["jsonrpc": "2.0", "method": "notifications/initialized"] as JSONValue)
        #expect(await server.responder.reply(to: note) == nil)
    }

    // MARK: - start_task

    @Test("start_task with the tool off isn't listed and is refused, and no request is written")
    func startTaskOff() async throws {
        let fixture = try AutomationRunnerFixture()
        let server = try await Server(fixture: fixture)
        #expect(try await server.toolNames() == [AutomationInboxTools.report, AutomationInboxTools.ask])
        let answer = try await server.call(AutomationInboxTools.startTask, ["title": "Fix", "prompt": "Fix it"])
        #expect(answer.isError)
        #expect(answer.text.contains(AutomationInboxTools.startTaskName))
        #expect(fixture.requests.pending().isEmpty)
    }

    @Test("start_task with the tool on writes a request and wakes a closed app, in Always but not While open")
    func startTaskOn() async throws {
        let fixture = try AutomationRunnerFixture()
        let server = try await Server(fixture: fixture) {
            $0.tools = [AutomationInboxTools.startTaskName]
            $0.projectPath = fixture.temp.url.path(percentEncoded: false)
        }
        #expect(try await server.toolNames().contains(AutomationInboxTools.startTask))

        let answer = try await server.call(AutomationInboxTools.startTask, ["title": "Fix", "prompt": "Fix it"])
        #expect(!answer.isError)
        let request = try #require(fixture.requests.pending().first)
        #expect(
            request.action == .startTask(AutomationTaskRequest(runID: server.run.id, title: "Fix", prompt: "Fix it"))
        )
        #expect(!request.action.isForBackgroundProgram)
        #expect(server.wakes.withLock { $0 } == 1)

        try fixture.modes.write(.whileOpen)
        _ = try await server.call(AutomationInboxTools.startTask, ["title": "More", "prompt": "More"])
        #expect(server.wakes.withLock { $0 } == 1)

        try fixture.modes.write(.always)
        fixture.isAppRunning = true
        _ = try await server.call(AutomationInboxTools.startTask, ["title": "More", "prompt": "More"])
        #expect(server.wakes.withLock { $0 } == 1)
    }

    @Test("start_task respects the setting that lets agents create workspaces")
    func startTaskSetting() async throws {
        let fixture = try AutomationRunnerFixture()
        let server = try await Server(fixture: fixture) {
            $0.tools = [AutomationInboxTools.startTaskName]
            $0.projectPath = fixture.temp.url.path(percentEncoded: false)
        }
        server.settings.withLock { $0.agentsCanCreateWorkspaces = false }
        #expect(try await server.call(AutomationInboxTools.startTask, ["title": "F", "prompt": "F"]).isError)
        #expect(fixture.requests.pending().isEmpty)
    }

    /// The app's check of a task's request, over the fixture's runs.
    private func checker(_ fixture: AutomationRunnerFixture) -> AutomationTaskChecker {
        AutomationTaskChecker(catalog: fixture.catalog) { [support = fixture.support] in
            AutomationRunStore(folder: support.url).find($0)
        }
    }

    private func check(
        _ fixture: AutomationRunnerFixture,
        _ run: UUID,
        canCreateWorkspaces: Bool = true
    ) async -> AutomationTaskCheck {
        await checker(fixture).check(
            AutomationTaskRequest(runID: run, title: "Fix", prompt: "Fix it"),
            projects: [],
            canCreateWorkspaces: canCreateWorkspaces,
            now: fixture.clock.now
        )
    }

    @Test("start_task with no project of its own: the agent names one of Drakkar's list")
    func startTaskNamesProject() async throws {
        let fixture = try AutomationRunnerFixture()
        let server = try await Server(fixture: fixture) { $0.tools = [AutomationInboxTools.startTaskName] }

        let none = try await server.call(AutomationInboxTools.startTask, ["title": "Fix", "prompt": "Fix it"])
        #expect(none.isError)
        #expect(none.text.contains("Billing, Site"))
        let unknown = try await server.call(
            AutomationInboxTools.startTask,
            ["title": "Fix", "prompt": "Fix it", "project": "Other"]
        )
        #expect(unknown.isError)
        #expect(fixture.requests.pending().isEmpty)

        let named = try await server.call(
            AutomationInboxTools.startTask,
            ["title": "Fix", "prompt": "Fix it", "project": "billing"]
        )
        #expect(!named.isError)
        let request = try #require(fixture.requests.pending().first)
        #expect(
            request.action
                == .startTask(
                    AutomationTaskRequest(runID: server.run.id, title: "Fix", prompt: "Fix it", project: "Billing")
                )
        )
    }

    @Test("A request's project counts only for an automation with none, and only from Drakkar's list")
    func taskCheckProject() async throws {
        let fixture = try AutomationRunnerFixture()
        let server = try await Server(fixture: fixture) { $0.tools = [AutomationInboxTools.startTaskName] }
        let checker = checker(fixture)
        let list = [
            AutomationTaskProject(name: "Billing", path: "/p/billing"),
            AutomationTaskProject(name: "Twin", path: "/p/a"),
            AutomationTaskProject(name: "Twin", path: "/p/b"),
        ]
        func result(_ project: String?) async -> AutomationTaskCheck {
            await checker.check(
                AutomationTaskRequest(runID: server.run.id, title: "Fix", prompt: "Fix it", project: project),
                projects: list,
                canCreateWorkspaces: true,
                now: fixture.clock.now
            )
        }
        guard case .accepted(_, let path) = await result("billing") else {
            Issue.record("A listed project is accepted")
            return
        }
        #expect(path == "/p/billing")
        for project in [nil, "Other", "Twin", "/p/billing"] {
            guard case .refused = await result(project) else {
                Issue.record("\(project ?? "no project") is refused")
                return
            }
        }

        let project = fixture.temp.url.path(percentEncoded: false)
        let own = try await Server(fixture: fixture) {
            $0.tools = [AutomationInboxTools.startTaskName]
            $0.projectPath = project
        }
        let check = await checker.check(
            AutomationTaskRequest(runID: own.run.id, title: "Fix", prompt: "Fix it", project: "Billing"),
            projects: list,
            canCreateWorkspaces: true,
            now: fixture.clock.now
        )
        guard case .accepted(_, let ownPath) = check else {
            Issue.record("Its own project is accepted")
            return
        }
        #expect(ownPath == project)
    }

    @Test("A request to start a task with the tool off is refused, whoever wrote it")
    func taskCheckToolOff() async throws {
        let fixture = try AutomationRunnerFixture()
        let server = try await Server(fixture: fixture)
        guard case .refused(let reason) = await check(fixture, server.run.id) else {
            Issue.record("The tool is off")
            return
        }
        #expect(reason.contains(AutomationInboxTools.startTaskName))
    }

    @Test("A request is checked: run, Allow, project, setting; an ended run only for a while")
    func taskChecks() async throws {
        let fixture = try AutomationRunnerFixture()
        let project = fixture.temp.url.path(percentEncoded: false)
        let server = try await Server(fixture: fixture) {
            $0.tools = [AutomationInboxTools.startTaskName]
            $0.projectPath = project
        }
        guard case .accepted(_, let path) = await check(fixture, server.run.id) else {
            Issue.record("A live run with the tool on is accepted")
            return
        }
        #expect(path == project)

        guard case .refused = await check(fixture, UUID()) else {
            Issue.record("No such run")
            return
        }
        guard case .refused = await check(fixture, server.run.id, canCreateWorkspaces: false) else {
            Issue.record("Agents can't create workspaces")
            return
        }

        var ended = server.run
        ended.status = .done
        ended.finishedAt = fixture.clock.now
        try fixture.runs.write(ended)
        guard case .accepted = await check(fixture, server.run.id) else {
            Issue.record("The app needs time to start after the run's last step")
            return
        }
        fixture.clock.move(by: AutomationTaskChecker.graceAfterRun + 1)
        guard case .refused = await check(fixture, server.run.id) else {
            Issue.record("Long after the run")
            return
        }

        fixture.clock.move(by: -(AutomationTaskChecker.graceAfterRun + 1))
        try fixture.changeOutside(server.entry)
        guard case .refused(let reason) = await check(fixture, server.run.id) else {
            Issue.record("Changed: waits for Allow")
            return
        }
        #expect(reason.contains("Allow"))
    }

    @Test("A report made through the server during a run ends as an Inbox item with the run's numbers")
    func wholeRun() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        let id = try fixture.id(of: entry)
        let parts = fixture.parts()
        let runs = fixture.runs
        let session = UUID().uuidString
        fixture.agent.plan { _, events in
            events.yield(.started(sessionID: session))
            let run = try #require(runs.running().first { $0.automationID == id })
            let machine = AutomationRunServer.Machine(
                projects: { [] },
                canCreateWorkspaces: { true },
                wakeApp: {},
                serverVersion: "1"
            )
            let responder = AutomationRunServer(runID: run.id, parts: parts, machine: machine).responder
            let call: JSONValue = [
                "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": ["name": "inbox_report", "arguments": ["title": "Found it"]],
            ]
            _ = await responder.reply(to: try JSONEncoder().encode(call))
            events.yield(
                .finished(
                    AgentHeadlessResult(
                        sessionID: session,
                        isError: false,
                        permissionDenials: ["logs.search"],
                        tokens: AutomationTokens(input: 1, output: 2),
                        exitStatus: 0
                    )
                )
            )
        }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        let item = try #require(try fixture.items(of: entry).first)
        #expect(item.title == "Found it")
        #expect(item.sessionID == session)
        #expect(item.deniedTools == ["logs.search"])
        #expect(item.tokens?.total == 3)
        #expect(item.durationSeconds != nil)
        #expect(item.reasonRows.first?.text == "Agent wasn't allowed to use logs.search")
        #expect(try fixture.records(of: entry).first?.summary == "report in Inbox")
        #expect(fixture.banners.banners.first?.notice == item.id)
    }
}
