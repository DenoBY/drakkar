import DrakkarModel
import Foundation
import Testing

@Suite("Automation file")
struct AutomationFileTests {
    private static let id = "6B1A4F3E-2C5D-4E7A-9F10-3D2C1B0A9E8F"

    private static func parse(_ text: String) throws(AutomationFileError) -> Automation {
        try Automation.parse(Data(text.utf8))
    }

    /// The reason a file with these members gives, on top of the required ones.
    private static func reason(_ members: String) -> String? {
        reason(ofFile: #"{"id": "\#(id)", "name": "Logs", "when": {"kind": "manual"}\#(members)}"#)
    }

    private static func reason(ofFile text: String) -> String? {
        do {
            _ = try parse(text)
            return nil
        } catch {
            return error.description
        }
    }

    @Test("An old secret_from reads as secret(<connection>) among the tools, once, and is written so")
    func secretFromMovesIntoTools() throws {
        let old = try Self.parse(
            #"{"id": "\#(Self.id)", "name": "Logs", "when": {"kind": "manual"}, "secret_from": "primrose.API_KEY", "#
                + #""tools": ["primrose.landing.exec"]}"#
        )
        #expect(old.tools == ["primrose.landing.exec", "secret(primrose.API_KEY)"])
        #expect(old.turnedOnSecrets == ["primrose.API_KEY"])
        #expect(old.connectionNames(folders: ["primrose"]) == ["primrose.landing", "primrose.API_KEY"])
        let written = String(bytes: try old.encoded(), encoding: .utf8) ?? ""
        #expect(!written.contains("secret_from"))
        let twice = try Self.parse(
            #"{"id": "\#(Self.id)", "name": "Logs", "when": {"kind": "manual"}, "secret_from": "TOKEN", "#
                + #""tools": ["secret(TOKEN)"]}"#
        )
        #expect(twice.tools == ["secret(TOKEN)"])
        #expect(AutomationToolName("secret(primrose.API_KEY)") == .secret("primrose.API_KEY"))
        #expect(AutomationToolName("secret()") == nil)
        #expect(AutomationToolName.problem(in: ["secret(TOKEN)"]) == nil)
    }

    @Test("A run's agent gets the two tools that reach connections only when it turned one on")
    func agentTools() {
        let off = Automation(id: UUID(), name: "Logs", tools: ["web-search", "secret(TOKEN)", "drakkar.start_task"])
        #expect(
            AutomationConnectionTools.agentTools(of: off, folders: [])
                == AutomationInboxTools.always + [.webSearch, .mcp(server: "drakkar", tool: "start_task")]
        )
        let on = Automation(id: UUID(), name: "Logs", tools: ["primrose.landing.exec"])
        #expect(
            AutomationConnectionTools.agentTools(of: on, folders: ["primrose"])
                == AutomationInboxTools.always + AutomationConnectionTools.calls
        )
        #expect(on.connectionServers(folders: ["primrose"]) == ["primrose.landing"])
    }

    @Test("A minimal file gets the defaults")
    func defaults() throws {
        let automation = try Self.parse(#"{"id": "\#(Self.id)", "name": " Logs ", "when": {"kind": "manual"}}"#)
        #expect(automation.id == UUID(uuidString: Self.id))
        #expect(automation.name == "Logs")
        #expect(automation.projectPath == nil)
        #expect(automation.schedule == .manual)
        #expect(automation.missedWithinHours == 12)
        #expect(automation.missedWindow == .seconds(43_200))
        #expect(automation.showInInbox == .whenSomethingToDo)
        #expect(automation.agent == .defaultAgent)
        #expect(automation.model == nil)
        #expect(automation.tools.isEmpty)
        #expect(automation.tasksAtOnce == Automation.defaultTasksAtOnce)
    }

    @Test("tasks_at_once is read from 1 to 10, and written only when it is not the default")
    func tasksAtOnce() throws {
        let base = #"{"id": "\#(Self.id)", "name": "Logs", "when": {"kind": "manual"}"#
        for count in [1, 5, 10] {
            let automation = try Self.parse(base + #", "tasks_at_once": \#(count)}"#)
            #expect(automation.tasksAtOnce == count)
            let written = try JSONDecoder().decode(JSONValue.self, from: automation.encoded())
            #expect(written["tasks_at_once"]?.intValue == (count == 3 ? nil : count))
        }
        var automation = try Self.parse(base + "}")
        #expect(try JSONDecoder().decode(JSONValue.self, from: automation.encoded())["tasks_at_once"] == nil)
        automation.tasksAtOnce = 3
        #expect(try JSONDecoder().decode(JSONValue.self, from: automation.encoded())["tasks_at_once"] == nil)
        let reason = try #require(Self.reason(#", "tasks_at_once": 11"#))
        #expect(reason.contains("how many tasks run at once") && reason.contains("from 1 to 10"), "\(reason)")
    }

    @Test("Every field survives writing and reading")
    func roundTrip() throws {
        let schedules: [AutomationSchedule] = [
            .manual, .everyTenMinutes, .everyHour,
            .daily(try #require(AutomationTime(text: "08:00"))),
            .weekdays(try #require(AutomationTime(text: "09:15"))),
            .mondays(try #require(AutomationTime(text: "23:59"))),
            .custom(try AutomationCron(parsing: "0 8 * * 1-5")),
        ]
        for schedule in schedules {
            let automation = Automation(
                id: try #require(UUID(uuidString: Self.id)),
                name: "Morning logs",
                projectPath: "/Users/me/Projects/billing",
                schedule: schedule,
                missedWithinHours: 3,
                runFirst: "scripts/new.sh",
                runAfter: "skills/send/send.sh",
                showInInbox: .always,
                agent: .claude,
                model: "sonnet",
                tools: ["logs.search", "drakkar.start_task", "secret(TELEGRAM_TOKEN)"],
                tasksAtOnce: 7
            )
            let again = try Automation.parse(try automation.encoded())
            #expect(again == automation)
            #expect(try again.encoded() == automation.encoded())
        }
    }

    @Test("What is not JSON or not an object gives a reason")
    func notJSON() throws {
        let broken = try #require(Self.reason(ofFile: #"{"id": "#))
        #expect(broken.hasPrefix("automation.json: not valid JSON"), "\(broken)")
        let empty = try #require(Self.reason(ofFile: ""))
        #expect(empty.hasPrefix("automation.json: not valid JSON"), "\(empty)")
        #expect(Self.reason(ofFile: "[1, 2]") == "automation.json: must be a JSON object")
        #expect(Self.reason(ofFile: "12") == "automation.json: must be a JSON object")
    }

    @Test(
        "A required field left out is named",
        arguments: [
            (#"{"name": "A", "when": {"kind": "manual"}}"#, "id"),
            (#"{"id": "\#(id)", "when": {"kind": "manual"}}"#, "name"),
            (#"{"id": "\#(id)", "name": "A"}"#, "when"),
            (#"{"id": "\#(id)", "name": "A", "when": {}}"#, "when.kind"),
            (#"{"id": "\#(id)", "name": "A", "when": {"kind": "day"}}"#, "when.time"),
            (#"{"id": "\#(id)", "name": "A", "when": {"kind": "custom"}}"#, "when.cron"),
        ]
    )
    func missing(text: String, key: String) {
        #expect(Self.reason(ofFile: text) == "automation.json: missing \"\(key)\"")
    }

    @Test(
        "A wrong value gives a reason, never a crash or a default",
        arguments: [
            (#", "missed_within_hours": 0"#, "missed_within_hours"),
            (#", "missed_within_hours": -2"#, "missed_within_hours"),
            (#", "missed_within_hours": 1.5"#, "missed_within_hours"),
            (#", "missed_within_hours": 1e300"#, "missed_within_hours"),
            (#", "missed_within_hours": "12""#, "missed_within_hours"),
            (#", "project": ["/a", "/b"]"#, "project"),
            (#", "project": "billing""#, "project"),
            (#", "show_in_inbox": "sometimes""#, "show_in_inbox"),
            (#", "agent": "shell""#, "agent"),
            (#", "agent": "gemini""#, "agent"),
            (#", "model": "--dangerously-skip-permissions""#, "model"),
            (#", "model": "a b""#, "model"),
            (#", "tools": "logs.search""#, "tools"),
            (#", "tools": [1]"#, "tools"),
            (#", "run_first": 5"#, "run_first"),
            (#", "secret_from": []"#, "secret_from"),
            (#", "cost_limit": 5"#, "cost_limit"),
            (#", "tasks_at_once": 0"#, "tasks_at_once"),
            (#", "tasks_at_once": 11"#, "tasks_at_once"),
            (#", "tasks_at_once": 2.5"#, "tasks_at_once"),
            (#", "tasks_at_once": "3""#, "tasks_at_once"),
        ]
    )
    func wrongValue(members: String, key: String) throws {
        let reason = try #require(Self.reason(members))
        #expect(reason.contains("\"\(key)\""), "\(reason)")
    }

    @Test("A wrong schedule gives a reason")
    func wrongSchedule() throws {
        for (when, word) in [
            (#""daily""#, "when"), (#"{"kind": "sometimes"}"#, "when.kind"),
            (#"{"kind": "day", "time": "25:00"}"#, "when.time"),
            (#"{"kind": "custom", "cron": "* *"}"#, "5 fields"),
            (#"{"kind": "manual", "time": "08:00"}"#, "when.time"),
        ] {
            let reason = try #require(Self.reason(ofFile: #"{"id": "\#(Self.id)", "name": "A", "when": \#(when)}"#))
            #expect(reason.contains(word), "\(reason)")
        }
    }

    @Test("The id and the name must mean something")
    func idAndName() {
        #expect(
            Self.reason(ofFile: #"{"id": "1", "name": "A", "when": {"kind": "manual"}}"#)
                == "automation.json: \"id\" must be a UUID"
        )
        #expect(
            Self.reason(ofFile: #"{"id": "\#(Self.id)", "name": "  ", "when": {"kind": "manual"}}"#)
                == "automation.json: \"name\" must not be empty"
        )
    }

    @Test(
        "Run first and Run after refuse what Allow does not check or what leaves the folder",
        arguments: [
            "data/x.sh", "Data/x.sh", "DATA/sub/x.sh", "/bin/sh", "~/x.sh", "../x.sh", "a/../../x.sh", "a//b.sh",
            "./x.sh", "", ".DS_Store", "scripts/.DS_Store", ".ds_store",
        ]
    )
    func refusedScripts(path: String) throws {
        #expect(Automation.scriptProblem(path) != nil)
        let first = try #require(Self.reason(#", "run_first": "\#(path)""#))
        #expect(first.contains("run_first"), "\(first)")
        let after = try #require(Self.reason(#", "run_after": "\#(path)""#))
        #expect(after.contains("run_after"), "\(after)")
    }

    @Test("A script elsewhere in the folder is fine, even one with data in its name")
    func allowedScripts() {
        for path in ["run.sh", "scripts/run.sh", "database/dump.sh", "skills/a/data/x.sh", "data.sh"] {
            #expect(Automation.scriptProblem(path) == nil, "\(path)")
        }
    }

    @Test("A failure shows at every rule; a result by the rule")
    func inboxRule() {
        for rule in AutomationInboxRule.allCases {
            #expect(rule.showsResult(failed: true, agentReported: false))
        }
        #expect(AutomationInboxRule.always.showsResult(failed: false, agentReported: false))
        #expect(AutomationInboxRule.whenSomethingToDo.showsResult(failed: false, agentReported: true))
        #expect(!AutomationInboxRule.whenSomethingToDo.showsResult(failed: false, agentReported: false))
        #expect(!AutomationInboxRule.never.showsResult(failed: false, agentReported: true))
    }

    @Test("The automation passes its own limit to the schedule")
    func usesItsLimit() throws {
        var automation = Automation(
            id: UUID(),
            name: "A",
            schedule: .daily(try #require(AutomationTime(text: "08:00"))),
            missedWithinHours: 1
        )
        var calendar = Calendar(identifier: .gregorian)
        let zone = TimeZone.gmt
        calendar.timeZone = zone
        let since = try Date("2026-06-08T08:00:30Z", strategy: .iso8601)
        let now = try Date("2026-06-09T10:00:00Z", strategy: .iso8601)
        let firing = try Date("2026-06-09T08:00:00Z", strategy: .iso8601)
        let shortLimit = automation.firing(since: since, now: now, calendar: calendar, timeZone: zone)
        #expect(shortLimit == .missed(firing: firing))
        automation.missedWithinHours = 12
        #expect(automation.firing(since: since, now: now, calendar: calendar, timeZone: zone) == .run(firing: firing))
    }
}
