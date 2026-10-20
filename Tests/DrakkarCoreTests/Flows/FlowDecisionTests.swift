import DrakkarCore
import Foundation
import Testing

@Suite("Flow decisions")
struct FlowDecisionTests {
    private func json(_ decision: FlowDecision, _ input: FlowHookInput) throws -> [String: Any]? {
        guard let data = decision.output(for: input) else { return nil }
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("The hook input is read leniently: missing and mistyped fields are empty")
    func input() throws {
        let body = Data(
            #"{"hook_event_name":"SubagentStop","session_id":"s-1","agent_id":"a-1","agent_type":"drakkar:reviewer","stop_hook_active":true,"cwd":"/tmp/x","tool_name":7,"tool_input":{"file_path":"/tmp/x/a.swift"},"extra":{}}"#
                .utf8
        )
        let input = try #require(FlowHookInput(json: body))
        #expect(input.event == .subagentStop)
        #expect(input.sessionID == "s-1")
        #expect(input.agentID == "a-1")
        #expect(input.agentType == "drakkar:reviewer")
        #expect(input.stopHookActive)
        #expect(input.cwd == "/tmp/x")
        #expect(input.toolName == nil)
        #expect(input.filePath == "/tmp/x/a.swift")
        #expect(FlowHookInput(json: Data(#"{"session_id":"s"}"#.utf8)) == nil)
        #expect(FlowHookInput(json: Data("[1]".utf8)) == nil)
        #expect(FlowHookInput(json: Data(#"{"hook_event_name":"Stop"}"#.utf8))?.stopHookActive == false)
    }

    @Test("Stop and SubagentStop: block with a reason, never while a stop hook is already active")
    func stop() throws {
        for event in [HookEvent.Name.stop, .subagentStop] {
            let blocked = try json(.block(reason: "Tests fail."), FlowHookInput(event: event))
            #expect(blocked?["decision"] as? String == "block")
            #expect(blocked?["reason"] as? String == "Tests fail.")
            #expect(try json(.block(reason: "Tests fail."), FlowHookInput(event: event, stopHookActive: true)) == nil)
            let context = try json(.context("Update the changelog."), FlowHookInput(event: event))
            let specific = context?["hookSpecificOutput"] as? [String: String]
            #expect(specific == ["hookEventName": event.rawName, "additionalContext": "Update the changelog."])
            #expect(try json(.context("x"), FlowHookInput(event: event, stopHookActive: true)) == nil)
        }
    }

    @Test("PreToolUse: a block denies the call with the reason")
    func preToolUse() throws {
        let output = try json(.block(reason: "No commit without tests."), FlowHookInput(event: .preToolUse))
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
        for event in [HookEvent.Name.postToolUse, .postToolUseFailure] {
            let output = try json(.block(reason: "Lint failed."), FlowHookInput(event: event))
            #expect(output?["decision"] as? String == "block")
            #expect(output?["reason"] as? String == "Lint failed.")
            let context = try json(.context("Run the formatter."), FlowHookInput(event: event))
            #expect((context?["hookSpecificOutput"] as? [String: String])?["hookEventName"] == event.rawName)
        }
    }

    @Test("UserPromptSubmit: output goes to additionalContext; the user's prompt is never blocked")
    func userPromptSubmit() throws {
        for decision in [FlowDecision.context("branch: main"), .block(reason: "branch: main")] {
            let output = try json(decision, FlowHookInput(event: .userPromptSubmit))
            #expect(output?["decision"] == nil)
            #expect(
                output?["hookSpecificOutput"] as? [String: String] == [
                    "hookEventName": "UserPromptSubmit", "additionalContext": "branch: main",
                ]
            )
        }
    }

    @Test("Proceed and events without a decision give an empty reply")
    func empty() throws {
        #expect(FlowDecision.proceed.output(for: FlowHookInput(event: .stop)) == nil)
        #expect(FlowDecision.block(reason: "x").output(for: FlowHookInput(event: .sessionEnd)) == nil)
    }

    @Test("A check passes on status 0 and blocks with the status, output or time limit otherwise, naming the line only")
    func check() {
        #expect(FlowDecision.check(title: "Tests", result: .finished(status: 0, output: "ok")) == .proceed)
        #expect(
            FlowDecision.check(title: "Tests", result: .finished(status: 1, output: "1 failed"))
                == .block(reason: "Drakkar check \u{201C}Tests\u{201D} failed (exit status 1).\n\n1 failed")
        )
        #expect(
            FlowDecision.check(title: "Tests", result: .finished(status: 2, output: ""))
                == .block(reason: "Drakkar check \u{201C}Tests\u{201D} failed (exit status 2).")
        )
        #expect(
            FlowDecision.check(title: "Tests", result: .timedOut(after: .seconds(12)))
                == .block(reason: "Drakkar check \u{201C}Tests\u{201D} timed out after 12 s.")
        )
        #expect(
            FlowDecision.check(title: "Tests", result: .notStarted(reason: "cancelled"))
                == .block(reason: "Drakkar check \u{201C}Tests\u{201D} could not run: cancelled")
        )
    }

    @Test("A command on each message adds its output and how it ended, naming the line only")
    func messageOutput() {
        #expect(FlowDecision.messageOutput(title: "Branch", result: .finished(status: 0, output: "")) == .proceed)
        #expect(
            FlowDecision.messageOutput(title: "Branch", result: .finished(status: 0, output: "main"))
                == .context("Output of Drakkar flow line \u{201C}Branch\u{201D}:\nmain")
        )
        #expect(
            FlowDecision.messageOutput(title: "Branch", result: .finished(status: 128, output: "not a repo"))
                == .context("Output of Drakkar flow line \u{201C}Branch\u{201D} (exit status 128):\nnot a repo")
        )
        #expect(
            FlowDecision.messageOutput(title: "Branch", result: .timedOut(after: .seconds(5)))
                == .context("Drakkar flow line \u{201C}Branch\u{201D} timed out after 5 s.")
        )
        #expect(
            FlowDecision.messageOutput(title: "Branch", result: .notStarted(reason: "cancelled"))
                == .context("Drakkar flow line \u{201C}Branch\u{201D} could not run: cancelled")
        )
    }

    @Test("Hand to role asks for the drakkar:<role> subagent")
    func handTo() {
        #expect(
            FlowDecision.handTo(role: "reviewer", message: "")
                == .block(
                    reason:
                        "Run the drakkar:reviewer subagent on the changes in this reply, fix what it finds, then finish."
                )
        )
        guard case .block(let reason) = FlowDecision.handTo(role: "reviewer", message: "Look for races.") else {
            Issue.record("not a block")
            return
        }
        #expect(reason.hasSuffix("then finish. Ask it: Look for races."))
    }

    @Test("The output tail keeps the last bytes and never starts inside a character")
    func tail() {
        let text = String(repeating: "a", count: 10) + "й" + "end"
        let tail = FlowCommandResult.tail(stdout: Data(text.utf8), stderr: Data(), limit: 4)
        #expect(tail == "end")
        #expect(FlowCommandResult.tail(stdout: Data("out".utf8), stderr: Data("err\n".utf8)) == "out\nerr")
        let big = Data(repeating: UInt8(ascii: "x"), count: 20_000)
        #expect(FlowCommandResult.tail(stdout: big, stderr: Data()).utf8.count == FlowCommandResult.outputLimit)
    }
}
