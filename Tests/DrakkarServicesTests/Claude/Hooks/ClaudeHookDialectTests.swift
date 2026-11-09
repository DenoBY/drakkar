import DrakkarModel
import Foundation
import Testing

@testable import DrakkarServices

private let testSession = "1b6e0002-4c2d-4e8f-9a1b-2c3d4e5f6a7b"

@Suite("Claude hook dialect")
struct ClaudeHookDialectTests {
    @Test("The SessionStart output is the documented hookSpecificOutput object")
    func sessionStartOutput() {
        let output = ClaudeHookDialect().contextOutput("Also \"here\"/there", at: .sessionStart)
        #expect(
            String(bytes: output, encoding: .utf8)
                == #"{"hookSpecificOutput":{"additionalContext":"Also \"here\"/there","hookEventName":"SessionStart"}}"#
        )
    }

    @Test("Session and subagent starts ask for context, a PreToolUse of a file edit for a check, the rest for nothing")
    func replies() throws {
        func reply(_ json: String) throws -> AgentHookReply {
            let hook = try ClaudeHookTranslator.read(Data(json.utf8), agentID: "pane-1", receivedAt: Date())
            return ClaudeHookTranslator.reply(to: hook)
        }
        #expect(
            try reply(#"{"hook_event_name":"SessionStart","session_id":"\#(testSession)","source":"clear"}"#)
                == .context
        )
        #expect(
            try reply(#"{"hook_event_name":"SubagentStart","session_id":"\#(testSession)","agent_id":"a"}"#) == .context
        )
        #expect(
            try reply(
                #"{"hook_event_name":"PreToolUse","session_id":"\#(testSession)","tool_name":"Edit","tool_input":{}}"#
            )
                == .editCheck
        )
        #expect(
            try reply(
                #"{"hook_event_name":"PreToolUse","session_id":"\#(testSession)","tool_name":"Bash","tool_input":{}}"#
            )
                == .empty
        )
        #expect(try reply(#"{"hook_event_name":"Stop","session_id":"\#(testSession)"}"#) == .empty)
    }
}
