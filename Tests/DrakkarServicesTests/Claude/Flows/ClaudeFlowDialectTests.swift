import DrakkarModel
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Claude flow dialect")
struct ClaudeFlowDialectTests {
    private let dialect = ClaudeFlowDialect()

    private func json(_ verdict: FlowVerdict, _ moment: FlowCheckMoment, held: Bool = false) throws
        -> [String: Any]?
    {
        let input = FlowCheckInput(moment: moment, alreadyHeld: held)
        guard let data = dialect.reply(verdict, to: input) else { return nil }
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("The hook input is read leniently: missing and mistyped fields are empty")
    func input() throws {
        let body = Data(
            #"{"hook_event_name":"SubagentStop","session_id":"s-1","agent_id":"a-1","agent_type":"drakkar:reviewer","stop_hook_active":true,"cwd":"/tmp/x","tool_name":7,"tool_input":{"file_path":"/tmp/x/a.swift"},"extra":{}}"#
                .utf8
        )
        let input = try #require(dialect.checkInput(from: body))
        #expect(input.moment == .roleDone)
        #expect(input.sessionID == "s-1")
        #expect(input.subagentRole == "reviewer")
        #expect(input.alreadyHeld)
        #expect(input.tool == nil)
        #expect(input.file == "/tmp/x/a.swift")
        #expect(dialect.checkInput(from: Data(#"{"session_id":"s"}"#.utf8)) == nil)
        #expect(dialect.checkInput(from: Data("[1]".utf8)) == nil)
        #expect(dialect.checkInput(from: Data(#"{"hook_event_name":"Stop"}"#.utf8))?.alreadyHeld == false)
        #expect(dialect.checkInput(from: Data(#"{"hook_event_name":"SessionEnd"}"#.utf8)) == nil)
        let other = Data(#"{"hook_event_name":"SubagentStop","agent_type":"general-purpose"}"#.utf8)
        #expect(dialect.checkInput(from: other)?.subagentRole == nil)
    }

    @Test("Stop and SubagentStop: block with a reason, never while a stop hook is already active")
    func stop() throws {
        for (moment, event) in [(FlowCheckMoment.beforeFinish, "Stop"), (.roleDone, "SubagentStop")] {
            let blocked = try json(.block(reason: "Tests fail."), moment)
            #expect(blocked?["decision"] as? String == "block")
            #expect(blocked?["reason"] as? String == "Tests fail.")
            #expect(try json(.block(reason: "Tests fail."), moment, held: true) == nil)
            let context = try json(.context("Update the changelog."), moment)
            let specific = context?["hookSpecificOutput"] as? [String: String]
            #expect(specific == ["hookEventName": event, "additionalContext": "Update the changelog."])
            #expect(try json(.context("x"), moment, held: true) == nil)
        }
    }

    @Test("PreToolUse: a block denies the call with the reason")
    func preToolUse() throws {
        let output = try json(.block(reason: "No commit without tests."), .beforeTool)
        #expect(output?["decision"] == nil)
        #expect(
            output?["hookSpecificOutput"] as? [String: String] == [
                "hookEventName": "PreToolUse",
                "permissionDecision": "deny",
                "permissionDecisionReason": "No commit without tests.",
            ]
        )
    }

    @Test("PostToolUse and PostToolUseFailure: a block is decision block with the reason")
    func postToolUse() throws {
        for (moment, event) in [(FlowCheckMoment.afterTool, "PostToolUse"), (.afterToolFailure, "PostToolUseFailure")] {
            let output = try json(.block(reason: "Lint failed."), moment)
            #expect(output?["decision"] as? String == "block")
            #expect(output?["reason"] as? String == "Lint failed.")
            let context = try json(.context("Run the formatter."), moment)
            #expect((context?["hookSpecificOutput"] as? [String: String])?["hookEventName"] == event)
        }
    }

    @Test("UserPromptSubmit: output goes to additionalContext; the user's prompt is never blocked")
    func userPromptSubmit() throws {
        for verdict in [FlowVerdict.context("branch: main"), .block(reason: "branch: main")] {
            let output = try json(verdict, .prompt)
            #expect(output?["decision"] == nil)
            #expect(
                output?["hookSpecificOutput"] as? [String: String] == [
                    "hookEventName": "UserPromptSubmit", "additionalContext": "branch: main",
                ]
            )
        }
    }

    @Test("Proceed gives an empty reply")
    func empty() {
        #expect(dialect.reply(.proceed, to: FlowCheckInput(moment: .beforeFinish)) == nil)
    }

    @Test("Hand to role asks for the drakkar:<role> subagent")
    func handTo() {
        #expect(
            dialect.handTo(role: "reviewer", message: "")
                == .block(
                    reason:
                        "Run the drakkar:reviewer subagent on the changes in this reply, fix what it finds, then finish."
                )
        )
        guard case .block(let reason) = dialect.handTo(role: "reviewer", message: "Look for races.") else {
            Issue.record("not a block")
            return
        }
        #expect(reason.hasSuffix("then finish. Ask it: Look for races."))
    }
}
