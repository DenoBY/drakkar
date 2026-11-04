import DrakkarCore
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
            missingTools: ["logs.search"],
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

    @Test("Reason rows name each tool once, refused ones first")
    func reasonRows() {
        var item = Self.item(.digest)
        item.deniedTools = ["Edit", "chats.post", "Edit"]
        item.missingTools = ["logs.search", "chats.post"]
        #expect(item.reasonRows.map(\.tool) == ["Edit", "chats.post", "logs.search"])
        #expect(item.reasonRows.first?.text == "Agent wasn't allowed to use Edit")
        #expect(item.reasonRows.map(\.isConnectionTool) == [false, true, true])
        item.missingTools = ["Shell-инструмент (Bash) для чтения времени", "the shell tool"]
        #expect(item.reasonRows.last?.tool == nil)
        #expect(item.reasonRows.last?.text == "The agent needed a tool it can't use here")
        #expect(item.reasonRows.filter { $0.tool == nil }.count == 1)
        item.deniedTools = []
        item.missingTools = []
        #expect(item.reasonRows.isEmpty)
    }

    @Test("The fields the Inbox tools write can be left out")
    func inboxMinimal() throws {
        let json = #"""
            {"id": "\#(UUID().uuidString)", "automation_id": "\#(UUID().uuidString)", "automation_name": "A",
             "created_at": "2026-11-04T08:00:00Z", "title": "T", "kind": "digest"}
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
