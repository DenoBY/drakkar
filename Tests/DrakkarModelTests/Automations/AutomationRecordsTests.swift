import DrakkarModel
import Foundation
import Testing

@Suite("Automation run records and Inbox items")
struct AutomationRecordsTests {
    private static let when = Date(timeIntervalSince1970: 1_800_000_000)
    private static let later = Date(timeIntervalSince1970: 1_800_000_192)
    private static let automationID = UUID()
    private static let runID = UUID()

    private static func item(_ kind: InboxItem.Kind) -> InboxItem {
        InboxItem(
            id: UUID(),
            automationID: automationID,
            automationName: "Morning logs",
            projectPath: "/Users/me/Projects/billing",
            runID: runID,
            sessionID: "session-1",
            createdAt: when,
            title: "3 errors in the night logs",
            body: "Three new errors.",
            kind: kind,
            deniedTools: ["Edit"],
            durationSeconds: 192,
            tokens: AutomationTokens(input: 18_000, output: 400)
        )
    }

    private static func reason<Record>(_ parse: () throws(AutomationFileError) -> Record) -> String? {
        do {
            _ = try parse()
            return nil
        } catch {
            return error.description
        }
    }

    @Test("A report written before problems had fields reads as it did: only its plain points")
    func oldReportReads() throws {
        let text = """
            {"id": "\(UUID().uuidString)", "automation_id": "\(UUID().uuidString)", "automation_name": "Logs",
             "created_at": "2026-11-04T14:26:31Z", "title": "Errors", "body": "See.", "kind": "report",
             "plan": [{"title": "Fix", "detail": "It fails", "repositories": []}, {"title": "Retry"}],
             "started_tasks": [], "denied_tools": [], "seen": true}
            """
        let item = try InboxItem.parse(Data(text.utf8))
        guard case .report(let plan, _) = item.kind else {
            Issue.record("Not a report")
            return
        }
        #expect(plan == [InboxPlanPoint(title: "Fix", detail: "It fails"), InboxPlanPoint(title: "Retry")])
        #expect(plan.allSatisfy { !$0.isProblem })
        let layout = InboxPlanLayout(plan: plan)
        #expect(layout.groups.isEmpty)
        #expect(layout.plain == [0, 1])
        #expect(layout.counts == nil)
    }

    @Test("A point is a problem with any of the new fields filled in; title, detail and repositories don't make one")
    func whatIsAProblem() {
        #expect(!InboxPlanPoint(title: "A", detail: "B", suggestedProject: "C", repositories: ["D"]).isProblem)
        #expect(!InboxPlanPoint(title: "A", group: "", summary: "").isProblem)
        #expect(InboxPlanPoint(title: "A", group: "B").isProblem)
        #expect(InboxPlanPoint(title: "A", severity: .normal).isProblem)
        #expect(InboxPlanPoint(title: "A", tag: "B").isProblem)
        #expect(InboxPlanPoint(title: "A", summary: "B").isProblem)
        #expect(InboxPlanPoint(title: "A", solution: "B").isProblem)
    }

    @Test("Problems with no group come first, groups in the report's order, urgent first in each, plain ones apart")
    func planLayout() {
        let plan = [
            InboxPlanPoint(title: "plain"),
            InboxPlanPoint(title: "b1", group: "B", severity: .normal),
            InboxPlanPoint(title: "a1", group: "A"),
            InboxPlanPoint(title: "b2", group: "B", severity: .urgent),
            InboxPlanPoint(title: "none1", summary: "s"),
            InboxPlanPoint(title: "none2", severity: .urgent),
            InboxPlanPoint(title: "plain2", detail: "d"),
            InboxPlanPoint(title: "a2", group: "A", severity: .urgent),
        ]
        let layout = InboxPlanLayout(plan: plan)
        #expect(
            layout.groups == [
                .init(name: nil, points: [5, 4]),
                .init(name: "B", points: [3, 1]),
                .init(name: "A", points: [7, 2]),
            ]
        )
        #expect(layout.plain == [0, 6])
        #expect(layout.counts == .init(urgent: 3, high: 0, normal: 3))
    }

    @Test("In a group high comes after urgent and before normal, each in the report's order, and is counted apart")
    func highSeverity() {
        let plan = [
            InboxPlanPoint(title: "n1", group: "A", severity: .normal),
            InboxPlanPoint(title: "h1", group: "A", severity: .high),
            InboxPlanPoint(title: "none", group: "A"),
            InboxPlanPoint(title: "u1", group: "A", severity: .urgent),
            InboxPlanPoint(title: "h2", group: "A", severity: .high),
        ]
        let layout = InboxPlanLayout(plan: plan)
        #expect(layout.groups == [.init(name: "A", points: [3, 1, 4, 0, 2])])
        #expect(layout.counts == .init(urgent: 1, high: 2, normal: 2))
    }

    @Test("Counts show only when a point has a severity, count what has none as normal, and don't move when taken")
    func planCounts() {
        #expect(InboxPlanLayout(plan: [InboxPlanPoint(title: "A", summary: "B")]).counts == nil)
        let plan = [
            InboxPlanPoint(title: "A", summary: "B"),
            InboxPlanPoint(title: "C", severity: .normal),
            InboxPlanPoint(title: "plain"),
        ]
        #expect(InboxPlanLayout(plan: plan).counts == .init(urgent: 0, high: 0, normal: 2))
        var taken = plan
        taken[1].taken = .init(project: "billing")
        #expect(InboxPlanLayout(plan: taken).counts == .init(urgent: 0, high: 0, normal: 2))
    }

    @Test(
        "Every kind survives writing and reading",
        arguments: [
            InboxItem.Kind.report(
                plan: [
                    InboxPlanPoint(
                        title: "Fix the 500",
                        detail: "41 times",
                        suggestedProject: "billing",
                        repositories: ["api", "web"]
                    ),
                    InboxPlanPoint(title: "Retry", taken: .init(project: "billing")),
                    InboxPlanPoint(title: "Quiet", taken: .init(project: "billing", workspace: "quiet-it")),
                    InboxPlanPoint(
                        title: "MySQL is open",
                        detail: "Full analysis",
                        group: "Prod",
                        severity: .urgent,
                        tag: "server",
                        summary: "**Open** to the internet.",
                        solution: "Close the port."
                    ),
                ],
                startedTasks: [
                    InboxStartedTask(title: "Fix", workspace: "fix-it", status: .needsYou),
                    InboxStartedTask(title: "Add an index", status: .queued),
                ]
            ),
            .report(plan: [], startedTasks: []),
            .question(options: [InboxOption(label: "billing", outcome: "Creates a task")], answer: nil),
            .question(options: [InboxOption(label: "billing", outcome: "Creates a task")], answer: "billing"),
            .digest,
            .failure(reason: "No result after 1 hour", lastOutput: "page 39 of 60"),
            .failure(reason: "Can't start: the setup of billing is not allowed", lastOutput: nil),
            .failure(reason: "API Error: 403", lastOutput: "{}", errorCode: "network_edge_blocked"),
            .started(InboxStartedTask(title: "Fix", workspace: "fix-it", status: .working)),
        ]
    )
    func inboxRoundTrip(kind: InboxItem.Kind) throws {
        let item = Self.item(kind)
        #expect(try InboxItem.parse(try item.encoded()) == item)
    }

    @Test("A seen, archived item stays so")
    func inboxState() throws {
        var item = Self.item(.digest)
        item.isSeen = true
        item.archivedAt = Self.later
        let again = try InboxItem.parse(try item.encoded())
        #expect(again.isSeen)
        #expect(again.archivedAt == Self.later)
    }

    @Test("Reason rows name each refused tool once")
    func reasonRows() {
        var item = Self.item(.digest)
        item.deniedTools = ["Edit", "chats.post", "Edit", "bash"]
        #expect(item.reasonRows.map(\.tool) == ["Edit", "chats.post", "bash"])
        #expect(item.reasonRows.first?.text == "Agent wasn't allowed to use Edit")
        #expect(item.reasonRows.map(\.hasToolsRow) == [false, true, true])
        item.deniedTools = []
        #expect(item.reasonRows.isEmpty)
    }

    @Test("The fields the Inbox tools write can be left out")
    func inboxMinimal() throws {
        let json = #"""
            {"id": "\#(UUID().uuidString)", "automation_id": "\#(UUID().uuidString)", "automation_name": "A",
             "created_at": "2026-11-04T08:00:00Z", "title": "T", "kind": "digest", "missing_tools": ["zabbix"]}
            """#
        let item = try InboxItem.parse(Data(json.utf8))
        #expect(item.body.isEmpty)
        #expect(item.kind == .digest)
        #expect(item.reasonRows.isEmpty)
        #expect(!item.isSeen)
    }

    @Test("A wrong item gives a reason")
    func inboxWrong() throws {
        let ids = #""id": "\#(UUID().uuidString)", "automation_id": "\#(UUID().uuidString)""#
        let start = #"\#(ids), "automation_name": "A", "created_at": "2026-11-04T08:00:00Z", "title": "T""#
        for (json, word) in [
            ("{", "not valid JSON"),
            ("[]", "must be a JSON object"),
            (#"{"title": "T"}"#, "missing"),
            (#"{\#(start)}"#, "missing \"kind\""),
            (#"{\#(start), "kind": "alert"}"#, "kind"),
            (#"{\#(start), "kind": "question"}"#, "missing \"options\""),
            (#"{\#(start), "kind": "failure"}"#, "missing \"reason\""),
            (#"{\#(start), "kind": "started"}"#, "missing \"task\""),
            (#"{\#(start), "kind": "started", "task": {"title": "A", "status": "lost"}}"#, "task.status"),
            (#"{\#(start), "kind": "report", "plan": "fix it"}"#, "plan"),
        ] {
            let reason = try #require(
                Self.reason { () throws(AutomationFileError) in try InboxItem.parse(Data(json.utf8)) }
            )
            #expect(reason.contains(word), "\(reason)")
        }
    }

    @Test("A run record survives writing and reading")
    func runRoundTrip() throws {
        for status in AutomationRun.Status.allCases {
            let run = AutomationRun(
                id: Self.runID,
                automationID: Self.automationID,
                agent: .claude,
                status: status,
                startedAt: Self.when,
                finishedAt: Self.later,
                tokens: AutomationTokens(input: 18_000, output: 400),
                isError: status == .failed,
                permissionDenials: ["Edit", "Edit", "chats.post"],
                sessionID: "session-1",
                reason: "The folder changed",
                summary: "report in Inbox"
            )
            #expect(try AutomationRun.parse(try run.encoded()) == run)
        }
    }

    @Test("An Inbox item keeps the agent of its run; one written before the field is Claude's")
    func itemAgent() throws {
        let item = InboxItem(
            id: UUID(),
            automationID: UUID(),
            automationName: "Logs",
            agent: .codex,
            createdAt: Date(timeIntervalSince1970: 0),
            title: "Done",
            kind: .digest
        )
        let data = try item.encoded()
        #expect(try InboxItem.parse(data).agent == .codex)
        var earlier = item
        earlier.agent = .claude
        #expect(try JSONDecoder().decode(JSONValue.self, from: earlier.encoded())["agent"] == nil)
        #expect(try InboxItem.parse(earlier.encoded()).agent == .claude)
    }

    @Test(
        "A session of the agent before keeps the automation's tools, but no commands where they would open the network"
    )
    func continuedByEarlierAgent() {
        var automation = Automation(
            id: UUID(),
            name: "Logs",
            agent: .codex,
            model: "gpt",
            tools: ["bash", "web-search"]
        )
        #expect(automation.continued(by: .claude).tools == ["web-search"])
        #expect(automation.continued(by: .claude).model == nil && automation.continued(by: .codex) == automation)
        automation.tools.append("network")
        #expect(automation.continued(by: .claude).tools == automation.tools)
        automation = Automation(id: UUID(), name: "Logs", agent: .claude, tools: ["bash(git log)"])
        #expect(automation.continued(by: .codex).tools == ["bash(git log)"])
    }

    @Test("A run an older host tells of without an agent reads, its agent unknown")
    func runOfOlderHost() throws {
        let run = AutomationRun(id: Self.runID, automationID: Self.automationID, status: .done, startedAt: Self.when)
        #expect(try JSONDecoder().decode(JSONValue.self, from: run.encoded())["agent"] == nil)
        #expect(try AutomationRun.parse(try run.encoded()).agent == nil)
    }

    @Test("A run that is still going keeps its empty fields empty")
    func runningRun() throws {
        let run = AutomationRun(id: Self.runID, automationID: Self.automationID, status: .running, startedAt: Self.when)
        let again = try AutomationRun.parse(try run.encoded())
        #expect(again.finishedAt == nil)
        #expect(again.tokens == nil)
        #expect(again.sessionID == nil)
        #expect(!again.isError)
    }

    @Test("A run record's file uses the agreed names and has no cost")
    func runFile() throws {
        let run = AutomationRun(
            id: Self.runID,
            automationID: Self.automationID,
            status: .failed,
            startedAt: Self.when,
            isError: true,
            permissionDenials: ["Edit"],
            sessionID: "s"
        )
        let object = try #require(try JSONSerialization.jsonObject(with: try run.encoded()) as? [String: Any])
        #expect(object["is_error"] as? Bool == true)
        #expect(object["permission_denials"] as? [String] == ["Edit"])
        #expect(object["session_id"] as? String == "s")
        #expect(object["status"] as? String == "failed")
        #expect(!object.keys.contains { $0.lowercased().contains("cost") })
    }

    @Test("Tokens add up")
    func tokens() {
        #expect(AutomationTokens(input: 18_000, output: 400).total == 18_400)
    }

    @Test("A wrong run record gives a reason")
    func runWrong() throws {
        for (json, word) in [
            ("nope", "run.json: not valid JSON"),
            ("[]", "run.json: must be a JSON object"),
            ("{}", "run.json: missing"),
            (
                #"{"id": "\#(UUID().uuidString)", "automation_id": "\#(UUID().uuidString)", "status": "lost", "started_at": "2026-11-04T08:00:00Z", "is_error": false, "permission_denials": []}"#,
                "\"status\""
            ),
            (
                #"{"id": "\#(UUID().uuidString)", "automation_id": "\#(UUID().uuidString)", "status": "done", "started_at": "yesterday", "is_error": false, "permission_denials": []}"#,
                "\"started_at\""
            ),
        ] {
            let reason = try #require(
                Self.reason { () throws(AutomationFileError) in try AutomationRun.parse(Data(json.utf8)) }
            )
            #expect(reason.contains(word), "\(reason)")
        }
    }
}
