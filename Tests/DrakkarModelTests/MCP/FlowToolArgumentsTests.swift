import Foundation
import Testing

@testable import DrakkarModel

@Suite("Flow tool arguments")
struct FlowToolArgumentsTests {
    private static let reviewer = FlowLine(
        id: "reviewer",
        title: "Reviewer",
        kind: .role(FlowRole(callItFor: "Reviewing the diff", instructions: "List real problems.", model: .sonnet))
    )

    private func parsed(_ arguments: [String: JSONValue]) throws -> FlowLineArguments {
        try FlowLineArguments.parse(arguments).get()
    }

    private func failure(_ arguments: [String: JSONValue]) -> String? {
        if case .failure(let error) = FlowLineArguments.parse(arguments) { return error.message }
        return nil
    }

    @Test("Shape errors name the field")
    func shapeErrors() {
        #expect(failure(["colour": "red"]) == "`colour` is not a field of a flow line.")
        #expect(failure(["title": 3]) == "`title` must be a string.")
        #expect(failure(["enabled": "maybe"]) == "`enabled` must be true or false.")
        #expect(failure(["time-limit": "soon"]) == "`time-limit` must be whole seconds, 1 to 3600.")
        #expect(failure(["kind": "plugin"])?.contains("Import") == true)
        if case .failure(let error) = FlowSaveArguments.parse(["action": "rename", "name": "X"]) {
            #expect(error.message == "`flow` is required to rename a flow.")
        } else {
            Issue.record("rename without a flow parsed")
        }
        #expect((try? FlowSaveArguments.parse(["action": "create", "name": " Docs "]).get())?.name == "Docs")
    }

    @Test("A new line is built and checked as its file would be")
    func newLine() throws {
        let check = try parsed([
            "kind": "tool-check", "title": "Lint", "timing": "after", "tools": "Edit, Write", "action": "command",
            "text": "swiftlint", "time-limit": 30, "enabled": false, "about": "Lints each edited file",
        ])
        let line = try check.line(id: "lint", replacing: nil, reserved: reservedFlowNames)
        #expect(!line.enabled && line.title == "Lint")
        #expect(
            line.kind
                == .toolCheck(
                    FlowToolCheck(
                        timing: .after,
                        tools: "Edit, Write",
                        action: .command("swiftlint"),
                        timeLimit: .seconds(30)
                    )
                )
        )
        #expect(throws: FlowToolArgumentError("`text` is required for a new line.")) {
            try parsed(["kind": "rule", "title": "Empty"]).line(
                id: "empty",
                replacing: nil,
                reserved: reservedFlowNames
            )
        }
        #expect(throws: FlowToolArgumentError("bad.md: unknown model \"opuss\"")) {
            try parsed(["kind": "role", "call-it-for": "x", "model": "opuss", "text": "Do"]).line(
                id: "bad",
                replacing: nil,
                reserved: reservedFlowNames
            )
        }
    }

    @Test("An update keeps the fields not given; a new kind starts over; a finish check leaving hand-to drops its role")
    func update() throws {
        let opus = try parsed(["id": "reviewer", "model": "opus"]).line(
            id: "reviewer",
            replacing: Self.reviewer,
            reserved: reservedFlowNames
        )
        #expect(
            opus.kind
                == .role(FlowRole(callItFor: "Reviewing the diff", instructions: "List real problems.", model: .opus))
        )
        #expect(opus.title == "Reviewer")

        let rule = try parsed(["kind": "rule", "text": "Be brief."]).line(
            id: "reviewer",
            replacing: Self.reviewer,
            reserved: reservedFlowNames
        )
        #expect(rule.kind == .rule(text: "Be brief.") && rule.title == "Reviewer")

        let handTo = FlowLine(
            id: "review",
            title: "Review",
            kind: .finishCheck(FlowFinishCheck(action: .handTo(role: "reviewer", message: "Check it.")))
        )
        let command = try parsed(["action": "command", "text": "swift test", "about": "Runs the tests"])
            .line(id: "review", replacing: handTo, reserved: reservedFlowNames)
        #expect(command.kind == .finishCheck(FlowFinishCheck(action: .command("swift test"))))
        // One that has it already may be renamed.
        #expect(
            try parsed(["title": "Look again"]).line(id: "review", replacing: handTo, reserved: reservedFlowNames).title
                == "Look again"
        )
    }

    @Test(
        "A setting no agent has is refused with what to use instead",
        arguments: [["block": "once"], ["condition": "files-changed"], ["action": "hand-to", "role": "reviewer"]]
    )
    func retiredSettings(fields: [String: JSONValue]) throws {
        let check = FlowLine(id: "t", title: "T", kind: .finishCheck(FlowFinishCheck(action: .command("make"))))
        let arguments = try parsed(fields.merging(["about": "Builds"]) { own, _ in own })
        #expect {
            try arguments.line(id: "t", replacing: check, reserved: reservedFlowNames)
        } throws: {
            ($0 as? FlowToolArgumentError)?.message.contains("no longer works") == true
        }
    }

    @Test("A line's About: written to the file, kept on a new kind (role-done too), \"\" clears it")
    func lineAbout() throws {
        let rule = try parsed(["kind": "rule", "text": "Plan.", "about": "Plans first"]).line(
            id: "plan",
            replacing: nil,
            reserved: reservedFlowNames
        )
        #expect(rule.about == "Plans first")
        #expect(FlowFile.serialize(rule).contains("\nabout: Plans first\n"))
        let skill = try parsed(["kind": "skill", "when": "Before work", "text": "Plan."])
            .line(id: "plan", replacing: rule, reserved: reservedFlowNames)
        #expect(skill.about == "Plans first")
        let done = try parsed(["kind": "role-done", "role": "reviewer", "text": "swift build"])
            .line(id: "plan", replacing: rule, reserved: reservedFlowNames)
        #expect(done.about == "Plans first")
        let cleared = try parsed(["about": ""]).line(id: "plan", replacing: rule, reserved: reservedFlowNames)
        #expect(cleared.about.isEmpty)
        #expect(!FlowFile.serialize(cleared).contains("about"))
    }

    @Test("A line that starts running a command or a check needs `about`; one kept as it was does not")
    func aboutRequired() throws {
        let required = FlowToolArgumentError(
            "`about` is required for a line that runs a command or a check: one line on what it does."
        )
        #expect(throws: required) {
            try parsed(["kind": "message-command", "text": "date"]).line(
                id: "date",
                replacing: nil,
                reserved: reservedFlowNames
            )
        }
        #expect(throws: required) {
            try parsed(["kind": "message-command", "text": "date", "about": "   "]).line(
                id: "date",
                replacing: nil,
                reserved: reservedFlowNames
            )
        }
        let date = try parsed(["kind": "message-command", "text": "date", "about": "Adds the date"])
            .line(id: "date", replacing: nil, reserved: reservedFlowNames)
        #expect(date.about == "Adds the date")

        let rule = FlowLine(id: "plan", title: "Plan", kind: .rule(text: "Plan."))
        #expect(throws: required) {
            try parsed(["kind": "message-command", "text": "date"]).line(
                id: "plan",
                replacing: rule,
                reserved: reservedFlowNames
            )
        }
        let reminder = FlowLine(
            id: "nudge",
            title: "Nudge",
            kind: .finishCheck(FlowFinishCheck(action: .reminder("Run the tests.")))
        )
        #expect(throws: required) {
            try parsed(["action": "command", "text": "swift test"]).line(
                id: "nudge",
                replacing: reminder,
                reserved: reservedFlowNames
            )
        }
        let old = FlowLine(id: "date", title: "Date", kind: .messageCommand(FlowCommand(command: "date")))
        let edited = try parsed(["text": "date -u"]).line(id: "date", replacing: old, reserved: reservedFlowNames)
        #expect(edited.kind == .messageCommand(FlowCommand(command: "date -u")))
        #expect(
            try parsed(["kind": "rule", "text": "Be brief."]).line(
                id: "brief",
                replacing: nil,
                reserved: reservedFlowNames
            ).about.isEmpty
        )
    }

    @Test("A line's set: kept on a new kind, dropped for role-done, \"\" takes the line out")
    func lineSet() throws {
        var rule = FlowLine(id: "plan", title: "Plan", kind: .rule(text: "Plan."))
        rule.set = "planning"
        let skill = try parsed(["kind": "skill", "when": "Before work", "text": "Plan."])
            .line(id: "plan", replacing: rule, reserved: reservedFlowNames)
        #expect(skill.set == "planning")
        let done = try parsed(["kind": "role-done", "role": "reviewer", "text": "swift build", "about": "Builds"])
            .line(id: "plan", replacing: rule, reserved: reservedFlowNames)
        #expect(done.set == nil)
        #expect(try parsed(["set": ""]).line(id: "plan", replacing: rule, reserved: reservedFlowNames).set == nil)
        #expect(
            try parsed(["set": "review"]).line(id: "plan", replacing: rule, reserved: reservedFlowNames).set == "review"
        )
        let added = try parsed(["kind": "rule", "text": "Plan.", "set": "planning"]).line(
            id: "new",
            replacing: nil,
            reserved: reservedFlowNames
        )
        #expect(added.set == "planning")
    }

    @Test("flow_set_save: a new set needs a name; fields are checked for shape")
    func setArguments() throws {
        func failure(_ arguments: [String: JSONValue]) -> String? {
            if case .failure(let error) = FlowSetArguments.parse(arguments) { return error.message }
            return nil
        }
        #expect(failure([:])?.contains("`name` is required for a new set") == true)
        #expect(failure(["set": "x", "colour": "red"]) == "`colour` is not a field of a set.")
        #expect(failure(["set": "x", "enabled": "maybe"]) == "`enabled` must be true or false.")
        #expect(failure(["set": 3]) == "`set` must be a string.")
        let parsed = try FlowSetArguments.parse(["set": " planning ", "about": " Plan. ", "enabled": false]).get()
        #expect(parsed == FlowSetArguments(set: "planning", about: "Plan.", enabled: false))
    }

    @Test("The MCP server accepts the flow tool names")
    func knownNames() throws {
        let body = Data(
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"flow_line_save","arguments":{}}}"#.utf8
        )
        guard case .callTool(_, let name, _) = MCPProtocol.step(for: body) else {
            Issue.record("flow_line_save was not accepted")
            return
        }
        #expect(name == FlowMCPTools.flowLineSave)
        #expect(FlowMCPTools.definitions(for: .defaultAgent).map(\.name).count == FlowMCPTools.names.count)
        let save = FlowMCPTools.definitions(for: .defaultAgent).first { $0.name == FlowMCPTools.flowLineSave }
        #expect(save?.inputSchema["properties"]?["about"]?["type"]?.stringValue == "string")
        #expect(save?.description.contains("`about`") == true)
        #expect(
            FlowMCPTools.definitions(for: .defaultAgent).allSatisfy {
                $0.name == FlowMCPTools.flowsList || $0.name == FlowMCPTools.flowGet
                    || $0.description.contains("explicitly asks")
            }
        )
    }
}
