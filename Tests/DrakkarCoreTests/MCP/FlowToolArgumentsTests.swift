import Foundation
import Testing

@testable import DrakkarCore

@Suite("Flow tool arguments")
struct FlowToolArgumentsTests {
    private static let reviewer = FlowLine(
        id: "reviewer",
        title: "Reviewer",
        kind: .role(FlowRole(callItFor: "Reviewing the diff", instructions: "List real problems.", model: .sonnet))
    )

    private func parsed(_ arguments: [String: LSPAny]) throws -> FlowLineArguments {
        try FlowLineArguments.parse(arguments).get()
    }

    private func failure(_ arguments: [String: LSPAny]) -> String? {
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
            "text": "swiftlint", "time-limit": 30, "enabled": false,
        ])
        let line = try check.line(id: "lint", replacing: nil)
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
            try parsed(["kind": "rule", "title": "Empty"]).line(id: "empty", replacing: nil)
        }
        #expect(throws: FlowToolArgumentError("bad.md: unknown model \"opuss\"")) {
            try parsed(["kind": "role", "call-it-for": "x", "model": "opuss", "text": "Do"]).line(
                id: "bad",
                replacing: nil
            )
        }
    }

    @Test("An update keeps the fields not given; a new kind starts over; a finish check leaving hand-to drops its role")
    func update() throws {
        let opus = try parsed(["id": "reviewer", "model": "opus"]).line(id: "reviewer", replacing: Self.reviewer)
        #expect(
            opus.kind
                == .role(FlowRole(callItFor: "Reviewing the diff", instructions: "List real problems.", model: .opus))
        )
        #expect(opus.title == "Reviewer")

        let rule = try parsed(["kind": "rule", "text": "Be brief."]).line(id: "reviewer", replacing: Self.reviewer)
        #expect(rule.kind == .rule(text: "Be brief.") && rule.title == "Reviewer")

        let handTo = FlowLine(
            id: "review",
            title: "Review",
            kind: .finishCheck(FlowFinishCheck(action: .handTo(role: "reviewer", message: "Check it.")))
        )
        let command = try parsed(["action": "command", "text": "swift test"]).line(id: "review", replacing: handTo)
        #expect(command.kind == .finishCheck(FlowFinishCheck(action: .command("swift test"))))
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
        #expect(FlowMCPTools.definitions().map(\.name).count == FlowMCPTools.names.count)
        #expect(
            FlowMCPTools.definitions().allSatisfy {
                $0.name == FlowMCPTools.flowsList || $0.name == FlowMCPTools.flowGet
                    || $0.description.contains("explicitly asks")
            }
        )
    }
}
